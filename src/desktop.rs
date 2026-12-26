//! The native window owns transport and secrets. The Rust session owns decisions and files.
use ordinx::{Limits, Model, Project, Reply, local::parse_completion};
use serde_json::{Value, json};
use std::{
    io::{self, BufRead},
    path::Path,
    sync::mpsc,
};
use tokio::sync::{mpsc as channel, oneshot};

struct Window(channel::UnboundedReceiver<Value>, u64, Option<channel::UnboundedReceiver<Value>>, usize);
impl Model for Window {
    fn input_prefix(&mut self, count: usize) { self.3 = count; }
    fn review_port(&mut self)->Option<ordinx::ReviewPort> {
        Some(ordinx::ReviewPort {rx:self.2.take()?, parse:parse_completion, emit:|event|println!("{event}")})
    }
    async fn reply(&mut self, messages: &[Value], tools: &[Value]) -> Result<Reply, String> {
        let results: Vec<_> = messages
            .iter()
            .rev()
            .skip_while(|m| m["role"] == "user")
            .take_while(|m| m["role"] == "tool")
            .map(|m| &m["content"])
            .collect();
        if !results.is_empty() {
            println!(
                "{}",
                json!({"event":"results","version":self.1,"contents":results.into_iter().rev().collect::<Vec<_>>() })
            );
        }
        println!(
            "{}",
            json!({"event":"request","recorded":self.3,"messages":messages,"tools":tools})
        );
        let response = self.0.recv().await.ok_or("window closed")?;
        if let Some(reason) = response["failure"].as_str() {
            return Err(reason.into());
        }
        let reply = parse_completion(response)?;
        if !reply.calls.is_empty() {
            let calls: Vec<_> = reply
                .calls
                .iter()
                .map(|c| json!({"name":c.name,"arguments":c.arguments}))
                .collect();
            println!(
                "{}",
                json!({"event":"actions","calls":calls,"text":reply.text})
            );
        }
        Ok(reply)
    }
}
// Restricted I/O adapter: only the host can operate on the assistant's
// local copy. A transport failure invalidates the entire checkpoint.
#[derive(Default)]
struct PrivateWorkspace { failed: bool }
impl ordinx::Tools for PrivateWorkspace {
    fn schemas(&self) -> Vec<Value> { vec![json!({"function":{"name":"workspace"}})] }
    async fn run(&mut self, name: &str, args: Value) -> Result<Value, String> {
        if self.failed || name != "workspace" { return Err("closed".into()); }
        self.failed = true;
        println!("{}", json!({"event":"workspace","input":args}));
        let mut line = String::new();
        io::stdin().read_line(&mut line).map_err(|e|e.to_string())?;
        let response: Value = serde_json::from_str(&line).map_err(|e|e.to_string())?;
        if let Some(result) = response.get("result") {
            self.failed = false;
            return Ok(result.clone());
        }
        if let Some(error) = response["error"].as_str() {
            self.failed = false;
            return Err(error.into());
        }
        Err("workspace disconnected".into())
    }
}

pub async fn serve(root: &Path) -> Result<(), String> {
    let mut line = String::new();
    io::stdin()
        .read_line(&mut line)
        .map_err(|e| e.to_string())?;
    let data: Value = serde_json::from_str(&line).map_err(|e| e.to_string())?;
    let field = |key: &str| data[key].as_str().ok_or_else(|| format!("missing {key}"));
    if field("op")? == "private_step" {
        let mut tools = PrivateWorkspace::default();
        let checkpoint = ordinx::private_step(data["packet"].clone(), &mut tools).await
            .map_err(|e|format!("{e:?}"))?;
        if tools.failed { return Err("workspace disconnected".into()); }
        println!("{}", json!({"event":"checkpoint","value":checkpoint}));
        return Ok(());
    }
    if field("op")? == "agent" {
        let value = ordinx::agent::control(root,&data).map_err(|e| e.to_string())?;
        println!("{value}");
        return Ok(());
    }
    if data.get("action_id").is_none() && matches!(field("op")?, "edit" | "create") {
        let version = Project::commit_checked(
            root,
            data["base"].as_u64().ok_or("missing base")?,
            Path::new(field("name")?),
            field("text")?.as_bytes(),
            data["op"] == "edit",
            data.get("excerpt"),
            &data,
        )
        .map_err(|e| e.to_string())?;
        println!("{}", json!({"version":version}));
        return Ok(());
    }
    let direct = field("op")? == "direct";
    let project = if direct {None} else {
        let p = Project::open(root).map_err(|e| e.to_string())?;
        p.check_binding(&data).map_err(|e| e.to_string())?;
        if data["base"] != p.status()["base"] {
            return Err("项目版本已改变，请重新打开项目".into());
        }
        Some(p)
    };
    match field("op")? {
        "compare" => {
            let diff=project.unwrap().review(data["from"].as_u64().ok_or("missing version")?).map_err(|e| e.to_string())?;
            println!("{diff}");
        }
        "edit" | "restore" | "adopt" if data.get("action_id").is_some() => {
            let version=project.unwrap().reviewed_commit(&data).map_err(|e|e.to_string())?;
            println!("{}", json!({"version":version}));
        }
        "add" | "replace-file" => {
            let p=project.unwrap();
            let file = Path::new(field("source")?);
            if !file.symlink_metadata().is_ok_and(|m| m.is_file()) {
                return Err("请选择普通文件".into());
            }
            let bytes = std::fs::read(file).map_err(|e| e.to_string())?;
            let version = p
                .edit(
                    Path::new(field("name")?),
                    &bytes,
                    data["op"] == "replace-file",
                )
                .map_err(|e| e.to_string())?;
            println!("{}", json!({"version":version}));
        }
        "restore" | "adopt" => {
            let p=project.unwrap();
            let from = data["from"].as_u64().ok_or("missing version")?;
            let version = if data["op"] == "adopt" {
                p.adopt(from)
            } else {
                p.restore(from)
            }
            .map_err(|e| e.to_string())?;
            println!("{}", json!({"version":version}));
        }
        "run" | "direct" => {
            let mut checked = project;
            if let Some(id)=data.get("run_id") {
                let id=id.as_str().filter(|s|s.len()==36).ok_or("invalid run id")?;
                checked=checked.map(|p|p.with_desktop_run_id(id.into()));
            }
            let (tx, rx) = channel::unbounded_channel();
            let (review_tx, review_rx)=channel::unbounded_channel();
            let reviews=(data["reviews"]==true && data["background"]!=true && data["temporary"]!=true).then_some(review_rx);
            let (native_tx, native_rx) = channel::unbounded_channel();
            let (peer_gate, peer_state) = tokio::sync::watch::channel(true);
            let native = if data["web"] == true || data["personal"] == true || data["display"] == true || data["computer"] == true {
                Some(ordinx::native::Native::new(
                    native_rx,
                    data["web_write"] == true,
                    data["web"] == true,
                    data["display"] == true,
                    data["personal"] == true,
                    data["computer"] == true && data["background"] != true && data["temporary"] != true,
                ).with_panels(data["background"] != true && data["temporary"] != true).with_peer_gate(peer_state))
            } else {
                None
            };
            let (stop, stopped) = oneshot::channel::<()>();
            let (notes, inbox) = mpsc::channel();
            // The initial batch is also a deterministic transport barrier for
            // callers which already have several owner inputs at launch.
            let mut next = 2u64;
            if let Some(batch) = data["initial_notes"].as_array() {
                for note in batch {
                    notes.send(note.as_str().ok_or("invalid initial note")?.to_owned()).map_err(|_|"closed")?;
                    next += 1;
                }
            }
            let run = data["run_id"].clone();
            std::thread::spawn(move || {
                for line in io::stdin().lock().lines().map_while(Result::ok) {
                    let Ok(msg) = serde_json::from_str::<Value>(&line) else {
                        break;
                    };
                    if msg["cancel"] == true {
                        break;
                    }
                    if msg["revoke_peers"] == true {
                        peer_gate.send_replace(false);
                        continue;
                    }
                    if msg.get("review_id").is_some(){
                        let _=review_tx.send(msg);
                        continue;
                    }
                    if let Some(note) = msg["note"].as_str() {
                        if (!run.is_null() || msg.get("ordinal").is_some()) && (msg["ordinal"].as_u64()!=Some(next) || msg["run_id"]!=run) {
                            break;
                        }
                        next += 1;
                        if notes.send(note.into()).is_err() {
                            break;
                        }
                    } else if msg.get("native_id").is_some() {
                        if native_tx.send(msg).is_err() {
                            break;
                        }
                    } else if tx.send(msg).is_err() {
                        break;
                    }
                }
                let _ = stop.send(());
            });
            let mut recipient = json!({"model":field("model")?,"endpoint":field("endpoint")?});
            if let Some(account) = data.get("account") {
                recipient["account"] = account.clone();
            }
            if let Some(access) = data.get("access_id") {
                recipient["access_id"] = access.clone();
            }
            if data["computer"] == true && data["background"] != true && data["temporary"] != true
                && let Some(id) = data["full_access_id"].as_str()
            {
                recipient["full_access_id"] = json!(id);
            }
            if direct {
                let receipt=ordinx::direct::run(root, &data, recipient, native, inbox,
                    &mut Window(rx,0,reviews,0), async {let _=stopped.await;})
                    .await.map_err(|e|e.to_string())?;
                println!("{}",json!({"event":"receipt","value":receipt}));
                return Ok(());
            }
            let p=checked.unwrap();
            let p=if data["offline"]==true {p.offline()}else{p};
            let p=if data["development"]==true && data["background"]!=true && data["temporary"]!=true {p.with_development()}else{p};
            let p=if let Some(n)=native {p.with_native(n)}else{p};
            let p = if let Some(space) = data.get("agent_space") {
                let id = space["grant"].as_str().filter(|x| !x.is_empty()).ok_or("missing grant")?;
                if data["temporary"] == true || data["background"] == true || !data["account"].is_string() {
                    return Err("当前对话不能使用自主空间".into());
                }
                recipient["agent_grant"] = json!(id);
                p.with_bound_agent(Path::new(space["path"].as_str().ok_or("missing space")?),
                    space["charter"].as_str().ok_or("missing charter")?, space["identity"].as_str()).map_err(|e|e.to_string())?
            } else { p };
            let version = p.status()["latest"].as_u64().ok_or("missing version")? + 1;
            let p = if let Some(from) = data["working_copy"].as_u64() {
                p.resume_work(from, &recipient).map_err(|e| e.to_string())?
            } else if let Some(from) = data["checked_draft"].as_u64() {
                p.resume_stopped(from, &recipient).map_err(|e| e.to_string())?
            } else if let Some(from) = data["from"].as_u64() {
                p.continue_draft(from).map_err(|e| e.to_string())?
            } else {
                p
            };
            let p = p.with_shared(data["shared"].as_array().cloned().unwrap_or_default());
            let p = p.with_material(data.get("reference").cloned(), data.get("picture").cloned());
            let receipt = p
                .interactive(inbox)
                .run(
                    field("goal")?,
                    recipient,
                    &mut Window(rx, version,reviews,0),
                    Limits {
                        calls: data["max_calls"].as_u64().map(|n| n as usize),
                        duration: data["max_seconds"]
                            .as_u64()
                            .map(std::time::Duration::from_secs),
                    },
                    async {
                        let _ = stopped.await;
                    },
                )
                .await
                .map_err(|e| e.to_string())?;
            println!("{}", json!({"event":"receipt","value":receipt}));
        }
        _ => return Err("invalid operation".into()),
    }
    Ok(())
}
