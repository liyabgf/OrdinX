//! Synthetic model, real shell and on-disk readback. No service, credentials or network.
use ordinx::{Call, Limits, Model, Reply, Session, Workspace};
use serde_json::{Value, json};
use std::{fs, future::pending, time::Duration};

struct Fixture;
impl Model for Fixture {
    async fn reply(&mut self, messages: &[Value], _: &[Value]) -> Result<Reply, String> {
        let last = messages.last().unwrap();
        let shell = |id: &str, command: &str| Reply {
            calls: vec![Call {
                id: id.into(),
                name: "shell".into(),
                arguments: json!({"command":command,"timeout_ms":2000}).to_string(),
            }],
            ..Reply::default()
        };
        if last["role"] == "user" {
            return Ok(shell("lookup", "cat budget.txt"));
        }
        let receipt: Value = serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
        let result = &receipt["result"];
        println!("  {} → {}", last["tool_call_id"], result);
        if last["tool_call_id"] == "lookup" && result["exit"] == 1 {
            return Ok(shell("inspect", "ls *.csv"));
        }
        if last["tool_call_id"] == "inspect" && result["text"] == "data.csv\n" {
            return Ok(shell(
                "compute",
                r#"awk -F, 'NR>1{s+=$2} END{print s}' data.csv > total.txt && cat total.txt"#,
            ));
        }
        if result["success"] == true {
            return Ok(Reply {
                text: format!("合计 {} 元。", result["text"].as_str().unwrap().trim()),
                ..Reply::default()
            });
        }
        Err(format!("unexpected tool result: {receipt}"))
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let mut workspace = Workspace::new().unwrap();
    let original = "item,amount\nvenue,320\ntravel,87\nprinting,29\n";
    fs::write(workspace.path().join("data.csv"), original).unwrap();
    let mut session = Session::default();
    let goal = "合计工作目录里的费用，写入 total.txt，保留原件。";
    println!("OrdinX · 合成模型 / 本机真实执行\n{goal}");
    let result = session
        .run(
            goal,
            &mut Fixture,
            &mut workspace,
            Limits {
                duration: Some(Duration::from_secs(15)),
                calls: Some(8),
            },
            pending(),
        )
        .await
        .unwrap();
    let total = fs::read_to_string(workspace.path().join("total.txt")).unwrap();
    assert_eq!(total.trim(), "436");
    assert!(result.contains(total.trim()));
    assert_eq!(
        fs::read_to_string(workspace.path().join("data.csv")).unwrap(),
        original
    );
    println!("{result} 已独立读回 total.txt，原件未变。");
}
