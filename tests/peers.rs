//! Run the actual CLI with three independent loopback recipients.
#![cfg(target_os = "macos")]
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    path::Path,
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant},
};

fn cli(dir: &Path, args: &[&str]) -> Value {
    let out = Command::new(env!("CARGO_BIN_EXE_ordinx"))
        .current_dir(dir)
        .args(args)
        .output()
        .unwrap();
    assert!(out.status.success(), "{out:?}");
    serde_json::from_slice(&out.stdout).unwrap()
}
struct Server(TcpListener);
impl Server {
    fn new() -> Self {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.set_nonblocking(true).unwrap();
        Self(l)
    }
    fn port(&self) -> String {
        self.0.local_addr().unwrap().port().to_string()
    }
    fn silent(&self) {
        assert_eq!(
            self.0.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
    fn receive(&self, path: &str) -> (TcpStream, String, Value) {
        let now = Instant::now();
        let mut socket = loop {
            if let Ok((conn, _)) = self.0.accept() {
                break conn;
            }
            assert!(
                now.elapsed() < Duration::from_secs(5),
                "no request for {path}"
            );
            thread::sleep(Duration::from_millis(5));
        };
        socket.set_nonblocking(false).unwrap();
        socket
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let mut reader = BufReader::new(&mut socket);
        let mut head = String::new();
        while !head.ends_with("\r\n\r\n") {
            assert_ne!(reader.read_line(&mut head).unwrap(), 0);
        }
        assert!(head.starts_with(&format!("POST {path} HTTP/1.1")));
        let head = head.to_lowercase();
        let n = head
            .lines()
            .find_map(|s| s.strip_prefix("content-length: "))
            .unwrap()
            .parse::<usize>()
            .unwrap();
        let mut buf = vec![0; n];
        reader.read_exact(&mut buf).unwrap();
        (socket, head, serde_json::from_slice(&buf).unwrap())
    }
    fn chat(&self) -> (TcpStream, Value) {
        let (s, _, body) = self.receive("/v1/chat/completions");
        (s, body)
    }
    fn run(&self, dir: &Path) -> Child {
        Command::new(env!("CARGO_BIN_EXE_ordinx"))
            .current_dir(dir)
            .args(["run", "p", &self.port(), "primary", "15", "private goal"])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap()
    }
}
fn send(mut socket: TcpStream, body: Value, head: &str) {
    let data = body.to_string();
    write!(socket,"HTTP/1.1 200 OK\r\nConnection: close\r\n{head}Content-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",data.len(),data).unwrap();
}
fn action(socket: TcpStream, args: Value) {
    send(
        socket,
        json!({"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[{"id":"x","function":{"name":"peer","arguments":args.to_string()}}]}}]}),
        "",
    );
}
fn answer(socket: TcpStream, text: &str) {
    send(
        socket,
        json!({"choices":[{"finish_reason":"stop","message":{"content":text}}]}),
        "",
    );
}
fn last(req: &Value) -> Value {
    let v = req["messages"].as_array().unwrap().last().unwrap();
    assert_eq!(v["role"], "tool");
    serde_json::from_str(v["content"].as_str().unwrap()).unwrap()
}
fn done(child: Child) {
    let out = child.wait_with_output().unwrap();
    assert!(out.status.success(), "{out:?}");
}
fn project() -> tempfile::TempDir {
    let tmp = tempfile::tempdir().unwrap();
    std::fs::create_dir(tmp.path().join("src")).unwrap();
    cli(tmp.path(), &["init", "src", "p"]);
    tmp
}

#[test]
fn discover_call_consult_then_reuse_after_restart() {
    let tmp = project();
    let d = tmp.path();
    let primary = Server::new();
    let mcp = Server::new();
    let agent = Server::new();
    cli(d, &["link", "p", "lab", "mcp", &mcp.port()]);
    cli(
        d,
        &["link", "p", "editor", "agent", &agent.port(), "reviewer"],
    );
    let child = primary.run(d);
    let (s, req) = primary.chat();
    let schemas = req["tools"].to_string();
    assert!(
        schemas.contains("editor") && schemas.contains("lab") && !schemas.contains("measure_78")
    );
    mcp.silent();
    agent.silent();
    action(s, json!({"op":"list","target":"lab"}));
    let (s, _, hello) = mcp.receive("/mcp");
    assert_eq!(hello["method"], "initialize");
    send(
        s,
        json!({"jsonrpc":"2.0","id":hello["id"],"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"lab","version":"1"}}}),
        "Mcp-Session-Id: test-id\r\n",
    );
    let (mut s, head, msg) = mcp.receive("/mcp");
    assert!(head.contains("mcp-session-id: test-id"));
    assert_eq!(msg["method"], "notifications/initialized");
    assert!(msg.get("id").is_none());
    write!(
        s,
        "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    )
    .unwrap();
    let (s, _, list) = mcp.receive("/mcp");
    assert_eq!(list["method"], "tools/list");
    send(
        s,
        json!({"jsonrpc":"2.0","id":list["id"],"result":{"tools":[{"name":"measure_78","inputSchema":{"type":"object"}}]}}),
        "",
    );
    let (s, req) = primary.chat();
    let name = last(&req)["result"]["tools"][0]["name"].clone();
    assert_eq!(name, "measure_78");
    action(
        s,
        json!({"op":"call","target":"lab","name":name,"arguments":{"sample":7}}),
    );
    let (s, head, call) = mcp.receive("/mcp");
    assert!(head.contains("mcp-session-id: test-id"));
    assert_eq!(call["method"], "tools/call");
    assert_eq!(
        call["params"],
        json!({"name":"measure_78","arguments":{"sample":7}})
    );
    send(
        s,
        json!({"jsonrpc":"2.0","id":call["id"],"result":{"content":[{"type":"text","text":"21"}]}}),
        "",
    );
    let (s, req) = primary.chat();
    let value = last(&req)["result"]["content"][0]["text"].clone();
    assert_eq!(value, "21");
    for (idx, (child, s)) in std::iter::once((child, s))
        .chain(std::iter::once_with(|| {
            let child = primary.run(d);
            (child, primary.chat().0)
        }))
        .enumerate()
    {
        action(s, json!({"op":"ask","target":"editor","message":value}));
        let (s, body) = agent.chat();
        assert_eq!(
            body,
            json!({"model":"reviewer","messages":[{"role":"user","content":"21"}],"stream":false})
        );
        answer(s, "checked");
        let (s, req) = primary.chat();
        assert_eq!(last(&req)["result"]["text"], "checked");
        answer(s, "ok");
        done(child);
        let history =
            std::fs::read_to_string(d.join(format!("p/versions/{}/history.jsonl", idx + 1)))
                .unwrap();
        assert!(history.contains("checked") && history.contains("editor"));
    }
    mcp.silent();
}

#[test]
fn revoked_alias_cannot_redirect_calls_or_return_on_restore() {
    let tmp = project();
    let d = tmp.path();
    let primary = Server::new();
    let original = Server::new();
    let other = Server::new();
    cli(d, &["link", "p", "a", "agent", &original.port(), "x"]);
    let child = primary.run(d);
    let (s, _) = primary.chat();
    cli(d, &["unlink", "p", "a"]);
    cli(d, &["link", "p", "a", "agent", &other.port(), "y"]);
    action(s, json!({"op":"ask","target":"a","message":"test"}));
    let (s, req) = primary.chat();
    assert!(last(&req)["error"].as_str().unwrap().contains("revoked"));
    action(
        s,
        json!({"op":"ask","target":"b","message":"test","port":other.port()}),
    );
    let (s, req) = primary.chat();
    assert!(last(&req)["error"].is_string());
    answer(s, "ok");
    done(child);
    cli(d, &["unlink", "p", "a"]);
    cli(d, &["restore", "p", "1"]);
    let child = primary.run(d);
    let (s, req) = primary.chat();
    assert!(
        !req["tools"]
            .as_array()
            .unwrap()
            .iter()
            .any(|t| t["function"]["name"] == "peer")
    );
    answer(s, "ok");
    done(child);
    original.silent();
    other.silent();
}

#[test]
fn agent_redirect_is_reported_without_forwarding_or_retry() {
    let tmp = project();
    let d = tmp.path();
    let primary = Server::new();
    let agent = Server::new();
    let other = Server::new();
    cli(d, &["link", "p", "review", "agent", &agent.port(), "x"]);
    let child = primary.run(d);
    let (s, _) = primary.chat();
    action(s, json!({"op":"ask","target":"review","message":"inspect"}));
    let (mut s, _) = agent.chat();
    write!(s,"HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:{}/other\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",other.port()).unwrap();
    let (s, req) = primary.chat();
    assert!(last(&req)["error"].as_str().unwrap().contains("307"));
    answer(s, "无法取得复核结果");
    done(child);
    agent.silent();
    other.silent();
}
