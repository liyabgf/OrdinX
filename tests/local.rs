//! Drive the shipping binary against a local HTTP peer. No credentials or external service.
#![cfg(target_os = "macos")]
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    process::Command,
    thread,
    time::Duration,
};

fn request(conn: &mut TcpStream) -> Value {
    conn.set_nonblocking(false).unwrap();
    conn.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let mut reader = BufReader::new(conn);
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    assert_eq!(line, "POST /v1/chat/completions HTTP/1.1\r\n");
    let mut size = None;
    loop {
        line.clear();
        assert_ne!(reader.read_line(&mut line).unwrap(), 0);
        if line == "\r\n" {
            break;
        }
        if let Some(n) = line.to_lowercase().strip_prefix("content-length:") {
            size = Some(n.trim().parse::<usize>().unwrap());
        }
    }
    let mut buf = vec![0; size.unwrap()];
    reader.read_exact(&mut buf).unwrap();
    serde_json::from_slice(&buf).unwrap()
}

fn exercise(peer: impl FnOnce(&TcpListener) + Send + 'static) -> (bool, Value) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = listener.local_addr().unwrap().port().to_string();
    let wake = listener.local_addr().unwrap();
    let handle = thread::spawn(move || peer(&listener));
    let output = Command::new(env!("CARGO_BIN_EXE_ordinx"))
        .args([&port, "fixture", "8", "只计算，不发送。"])
        .output()
        .unwrap();
    // Wake a fixture still waiting for an expected request if the child stopped early.
    drop(TcpStream::connect(wake));
    assert!(!output.stdout.is_empty(), "{:?}", output);
    handle.join().unwrap();
    (
        output.status.success(),
        serde_json::from_slice(&output.stdout).unwrap(),
    )
}
fn respond(conn: &mut TcpStream, reason: &str, msg: Value) {
    let data =
        json!({"choices":[{"finish_reason":reason,"message":msg}],"usage":{"total_tokens":19}})
            .to_string();
    write!(conn,"HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",data.len(),data).unwrap();
}

#[test]
fn local_call_roundtrip_uses_observed_tool_result() {
    let (success, record) = exercise(|peer| {
        let (mut first, _) = peer.accept().unwrap();
        let req = request(&mut first);
        assert_eq!(req["messages"][1]["content"], "只计算，不发送。");
        assert_eq!(req["model"], "fixture");
        let names: Vec<_> = req["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|tool| tool["function"]["name"].as_str().unwrap())
            .collect();
        assert_eq!(names, ["shell", "context"]);
        respond(
            &mut first,
            "tool_calls",
            json!({
               "role":"assistant","content":null,"tool_calls":[
                 {"type":"function","id":"op","function":{"name":"shell","arguments":json!({"command":"echo $((65 * 3))"}).to_string()}}
               ]
            }),
        );
        let (mut second, _) = peer.accept().unwrap();
        let req = request(&mut second);
        let result = &req["messages"][3];
        assert_eq!(result["role"], "tool");
        assert_eq!(result["tool_call_id"], "op");
        let data: Value = serde_json::from_str(result["content"].as_str().unwrap()).unwrap();
        assert_eq!(data["result"]["exit"], 0, "{data}");
        let text = data["result"]["text"].as_str().unwrap().trim();
        respond(
            &mut second,
            "stop",
            json!({"role":"assistant","content":text}),
        );
    });
    assert!(success);
    assert_eq!(record["answer"], "195");
    assert_eq!(record["usage"].as_array().unwrap().len(), 2);
    assert!(record["stop"].is_null());
}
#[test]
fn truncated_model_reply_is_not_a_finished_turn() {
    let (success, record) = exercise(|peer| {
        let (mut conn, _) = peer.accept().unwrap();
        request(&mut conn);
        respond(
            &mut conn,
            "length",
            json!({"role":"assistant","content":"partial"}),
        );
    });
    assert!(!success);
    assert!(record["answer"].is_null());
    assert!(record["stop"].as_str().unwrap().contains("length"));
}

fn project_fixture() -> tempfile::TempDir {
    use std::fs;
    let tmp = tempfile::tempdir().unwrap();
    let src = tmp.path().join("input");
    fs::create_dir_all(src.join("old")).unwrap();
    fs::create_dir_all(src.join("new")).unwrap();
    fs::write(src.join("old/measure"), "90\n").unwrap();
    fs::write(src.join("new/measure"), "13\n19\n").unwrap();
    fs::write(src.join("plan"), "original").unwrap();
    cli(tmp.path(), &["init", "input", "project"]);
    tmp
}
fn cli(dir: &std::path::Path, args: &[&str]) -> Value {
    let out = Command::new(env!("CARGO_BIN_EXE_ordinx"))
        .current_dir(dir)
        .args(args)
        .output()
        .unwrap();
    assert!(out.status.success(), "{out:?}");
    serde_json::from_slice(&out.stdout).unwrap()
}

fn first_call(
    dir: &std::path::Path,
    name: &str,
    goal: &str,
    command: &str,
) -> (std::process::Child, TcpStream, Value) {
    let peer = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = peer.local_addr().unwrap().port().to_string();
    let mut child = Command::new(env!("CARGO_BIN_EXE_ordinx"))
        .current_dir(dir)
        .args(["run", "project", &port, name, "10", goal])
        .stderr(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    peer.set_nonblocking(true).unwrap();
    let start = std::time::Instant::now();
    let mut connection = || loop {
        if let Ok((conn, _)) = peer.accept() {
            break conn;
        }
        assert!(
            child.try_wait().unwrap().is_none() && start.elapsed() < Duration::from_secs(12),
            "missing model request"
        );
        thread::sleep(Duration::from_millis(10));
    };
    let mut first = connection();
    let data = request(&mut first);
    assert_eq!(data["model"], name);
    assert_eq!(data["messages"].as_array().unwrap().len(), 2);
    assert_eq!(data["messages"][1]["content"], goal);
    assert!(!data.to_string().contains("secret-from-yesterday"));
    respond(
        &mut first,
        "tool_calls",
        json!({"content":null,"tool_calls":[
        {"id":"one","function":{"name":"shell","arguments":json!({"command":command}).to_string()}}]}),
    );
    let mut second = connection();
    let next = request(&mut second);
    let result: Value =
        serde_json::from_str(next["messages"][3]["content"].as_str().unwrap()).unwrap();
    assert_eq!(result["result"]["success"], true, "{result}");
    (child, second, result["result"].clone())
}
fn finish(child: std::process::Child, mut conn: TcpStream, text: &str, ok: bool) -> Value {
    respond(&mut conn, "stop", json!({"content":text}));
    let out = child.wait_with_output().unwrap();
    assert_eq!(out.status.success(), ok, "{out:?}");
    serde_json::from_slice(&out.stdout).unwrap()
}

#[test]
fn project_handoff_after_restart() {
    use std::fs::read_to_string;
    let tmp = project_fixture();
    let dir = tmp.path();
    let (child, conn, result) = first_call(
        dir,
        "first",
        "只更新新一批的方案",
        r#"
        cat > calc.sh <<'SCRIPT'
awk '{s+=$1} END {print s}' new/measure > plan
SCRIPT
        bash calc.sh && cat plan && printf '%020000dsecret-from-yesterday' 0
    "#,
    );
    assert!(result["next"].is_number());
    assert!(result["text"].as_str().unwrap().starts_with("32\n"));
    assert_eq!(finish(child, conn, "已留好脚本", true)["version"], 1);
    let (child, conn, result) = first_call(
        dir,
        "replacement",
        "接着昨天做",
        r#"
        set -e
        cat "$VERSIONS/1/request.json" "$VERSIONS/1/receipt.json"
        tail -c 21 "$VERSIONS/1/output/0"
        if echo bad > "$VERSIONS/0/files/plan" 2>/dev/null; then exit 5; fi
        if echo bad > "$VERSIONS/1/files/plan" 2>/dev/null; then exit 6; fi
        echo 10 >> new/measure
        bash calc.sh && cat plan
    "#,
    );
    let text = result["text"].as_str().unwrap();
    for piece in [
        "只更新新一批的方案",
        "已留好脚本",
        "secret-from-yesterday",
        "42\n",
    ] {
        assert!(text.contains(piece), "{text}");
    }
    assert_eq!(finish(child, conn, "42", true)["base"], 1);
    let file = |path: &str| read_to_string(dir.join(path)).unwrap();
    assert_eq!(file("input/plan"), "original");
    assert_eq!(file("project/versions/0/files/plan"), "original");
    assert_eq!(file("project/versions/1/files/plan"), "32\n");
    assert_eq!(file("project/versions/2/files/plan"), "42\n");
    assert_eq!(file("project/versions/2/files/old/measure"), "90\n");
    cli(dir, &["restore", "project", "0"]);
    assert_eq!(file("project/versions/3/files/plan"), "original");
    assert_eq!(file("project/versions/2/files/plan"), "42\n");
}

#[test]
fn interrupted_project_preserves_partial_work_without_advancing() {
    let tmp = project_fixture();
    let dir = tmp.path();
    let (mut child, _conn, _) = first_call(dir, "first", "试算", "echo partial > plan");
    assert!(ordinx::Project::open(&dir.join("project")).is_err());
    child.kill().unwrap();
    child.wait().unwrap();
    let status = cli(dir, &["status", "project"]);
    assert_eq!(status["base"], 0);
    assert_eq!(status["latest"], 1);
    let history = std::fs::read_to_string(dir.join("project/versions/1/history.jsonl")).unwrap();
    assert!(history.contains("试算") && history.contains("echo partial"));
    let (child, conn, result) = first_call(dir, "second", "检查", "cat plan");
    assert_eq!(result["text"], "original");
    drop(conn);
    let out = child.wait_with_output().unwrap();
    assert!(!out.status.success());
    let receipt: Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(receipt["state"], "stopped");
    assert_eq!(cli(dir, &["status", "project"])["base"], 0);
    cli(dir, &["restore", "project", "1"]);
    assert_eq!(
        std::fs::read_to_string(dir.join("project/versions/3/files/plan")).unwrap(),
        "partial\n"
    );
}

#[test]
fn links_cannot_be_saved_as_regular_files() {
    let tmp = project_fixture();
    let dir = tmp.path();
    let (child, conn, _) = first_call(dir, "first", "test", "ln -s plan alias");
    assert_eq!(finish(child, conn, "done", false)["state"], "unsaved");
    assert_eq!(cli(dir, &["status", "project"])["base"], 0);
    std::os::unix::fs::symlink("plan", dir.join("input/alias")).unwrap();
    assert!(ordinx::Project::init(&dir.join("input"), &dir.join("second")).is_err());
    assert!(ordinx::Project::open(&dir.join("second")).is_err());
}

#[test]
fn python_can_publish_results_without_reading_the_originals() {
    let python = std::path::Path::new(
        "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/Current/bin/python3",
    );
    if !python.is_file() {
        use ordinx::Tools;
        let tools = ordinx::Workspace::new().unwrap().schemas();
        assert!(
            tools[0]["function"]["description"]
                .as_str()
                .unwrap()
                .contains("python3 unavailable")
        );
        return;
    }
    let tmp = project_fixture();
    let dir = tmp.path();
    let (child, conn, result) = first_call(
        dir,
        "fixture",
        "calculate",
        r#"python3 - <<'PY'
import os, sys
from pathlib import Path
assert sys.dont_write_bytecode and sys.flags.no_user_site
original = Path(os.environ['VERSIONS']).parents[1] / 'input' / 'plan'
try:
    original.read_text()
except PermissionError:
    pass
else:
    raise AssertionError('read outside workspace')
total = sum(map(int, Path('new/measure').read_text().split()))
Path('plan').write_text(str(total))
print(total)
PY"#,
    );
    assert_eq!(result["text"], "32\n");
    let receipt = finish(child, conn, "done", true);
    assert_eq!(receipt["state"], "returned");
    assert_eq!(receipt["observed"]["tool_errors"], 0);
    assert_eq!(receipt["changes"], json!({"plan":"modified"}));
    assert_eq!(cli(dir, &["status", "project"])["base"], 1);
    assert_eq!(
        std::fs::read_to_string(dir.join("project/versions/1/files/plan")).unwrap(),
        "32"
    );
    assert_eq!(
        std::fs::read_to_string(dir.join("input/plan")).unwrap(),
        "original"
    );
}
