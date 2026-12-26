use ordinx::{Call, Limits, Model, Reply, Session, Stop, Tools};
use serde_json::{Value, json};
use std::{collections::VecDeque, future::pending, time::Duration};

#[derive(Default)]
struct Counter(usize);
impl Tools for Counter {
    fn schemas(&self) -> Vec<Value> {
        vec![json!({"type":"function","function":{"name":"count"}})]
    }
    async fn run(&mut self, name: &str, args: Value) -> Result<Value, String> {
        assert_eq!(name, "count");
        self.0 += 1;
        if args["wait"] == true {
            pending().await
        } else {
            Ok(json!(self.0))
        }
    }
}
#[derive(Default)]
struct Script {
    replies: VecDeque<Reply>,
    received: Vec<Vec<Value>>,
}
impl Model for Script {
    async fn reply(&mut self, m: &[Value], _: &[Value]) -> Result<Reply, String> {
        self.received.push(m.to_vec());
        self.replies.pop_front().ok_or("model unavailable".into())
    }
}
fn call(id: &str, name: &str, args: Value) -> Call {
    Call {
        id: id.into(),
        name: name.into(),
        arguments: args.to_string(),
    }
}
fn actions(calls: Vec<Call>) -> Reply {
    Reply {
        calls,
        ..Reply::default()
    }
}
fn answer(s: &str) -> Reply {
    Reply {
        text: s.into(),
        ..Reply::default()
    }
}
fn content(message: &Value) -> Value {
    serde_json::from_str(message["content"].as_str().unwrap()).unwrap()
}

#[tokio::test]
async fn direct_answer_keeps_user_text_and_never_interprets_business_json() {
    let mut model = Script::default();
    let mut tools = Counter::default();
    let text = r#"{"actions":[{"type":"create_task"}]}"#;
    model.replies.push_back(answer(text));
    let goal = format!("{} 不要发送。", "甲".repeat(32_000));
    let mut s = Session::default();
    assert_eq!(
        s.run(&goal, &mut model, &mut tools, Limits::default(), pending())
            .await
            .unwrap(),
        text
    );
    assert_eq!(tools.0, 0);
    assert_eq!(model.received.len(), 1);
    assert_eq!(model.received[0][1]["content"], goal);
    assert_eq!(s.usage(), &[None]);
}
#[tokio::test]
async fn model_prunes_reads_restores_and_never_edits_original() {
    let mut model = Script::default();
    let mut s = Session::default();
    let mut tools = Counter::default();
    model.replies.push_back(answer("已记录"));
    s.run(
        "OLD-123",
        &mut model,
        &mut tools,
        Limits::default(),
        pending(),
    )
    .await
    .unwrap();
    let mut second = Script::default();
    for (i, args) in [
        json!({"op":"list"}),
        json!({"op":"replace","id":0,"note":"SHORT"}),
        json!({"op":"read","id":0}),
        json!({"op":"replace","id":0,"note":""}),
        json!({"op":"restore","id":0}),
        json!({"op":"replace","id":2,"note":""}),
    ]
    .into_iter()
    .enumerate()
    {
        second
            .replies
            .push_back(actions(vec![call(&i.to_string(), "context", args)]));
    }
    second.replies.push_back(answer("done"));
    s.run(
        "continue",
        &mut second,
        &mut tools,
        Limits::default(),
        pending(),
    )
    .await
    .unwrap();
    let at = |i: usize| content(second.received[i].last().unwrap());
    assert_eq!(at(1)["result"][2]["current"], true);
    assert!(!json!(second.received[2]).to_string().contains("OLD-123"));
    assert!(json!(second.received[2]).to_string().contains("SHORT"));
    assert_eq!(at(3)["result"][0]["content"], "OLD-123");
    assert_eq!(second.received[4][1]["content"], "已记录");
    assert_eq!(second.received[5][1]["content"], "OLD-123");
    assert!(at(6)["error"].is_string());
    assert_eq!(s.history()[0][0]["content"], "OLD-123");
    assert_eq!(tools.0, 0);
}
#[tokio::test]
async fn exact_tool_ids_feedback_budget_and_no_implicit_retry() {
    let mut model = Script::default();
    let mut s = Session::default();
    let mut tools = Counter::default();
    let mut bad = call("bad", "count", json!({}));
    bad.arguments = "{".into();
    model.replies.push_back(Reply {
        usage: Some(json!({"total_tokens":17})),
        ..actions(vec![
            bad,
            call("absent", "no_tool", json!({})),
            call("real", "count", json!({})),
        ])
    });
    model
        .replies
        .push_back(actions(vec![call("again", "count", json!({}))]));
    let stop = s
        .run(
            "test",
            &mut model,
            &mut tools,
            Limits {
                calls: Some(2),
                duration: None,
            },
            pending(),
        )
        .await;
    assert_eq!(stop, Err(Stop::CallBudget));
    assert_eq!(tools.0, 2);
    assert_eq!(model.received.len(), 2);
    let m = &model.received[1];
    let facts = content(&m[0]);
    assert_eq!(facts["calls"], 1);
    assert_eq!(facts["remaining_calls"], 1);
    assert_eq!(facts["reported_tokens"], 17);
    assert_eq!(facts["calls_with_usage"], 1);
    assert_eq!(s.usage()[1], None);
    assert!(content(&m[3])["error"].is_string());
    assert_eq!(content(&m[4])["error"], "tool unavailable");
    assert_eq!(m[5]["tool_call_id"], "real");
    assert_eq!(content(&m[5])["result"], 1);
    assert_eq!(
        content(s.history().last().unwrap().last().unwrap())["result"],
        2
    );
}
#[tokio::test]
async fn duplicate_id_rejected_before_any_action() {
    let mut model = Script::default();
    let mut tools = Counter::default();
    let c = call("same", "count", json!({}));
    model.replies.push_back(actions(vec![c.clone(), c]));
    assert!(matches!(
        Session::default()
            .run("go", &mut model, &mut tools, Limits::default(), pending())
            .await,
        Err(Stop::Protocol(_))
    ));
    assert_eq!(tools.0, 0);
}
#[tokio::test]
async fn cancellation_preserves_partial_receipts_and_blocks_subsequent_calls() {
    let mut model = Script::default();
    let mut s = Session::default();
    let mut tools = Counter::default();
    model.replies.push_back(actions(vec![
        call("one", "count", json!({})),
        call("wait", "count", json!({"wait":true})),
        call("third", "count", json!({})),
    ]));
    let result = s
        .run(
            "go",
            &mut model,
            &mut tools,
            Limits::default(),
            tokio::time::sleep(Duration::from_millis(20)),
        )
        .await;
    assert_eq!(result, Err(Stop::Cancelled));
    assert_eq!(tools.0, 2);
    let b = &s.history()[1];
    assert_eq!(content(&b[1])["result"], 1);
    assert_eq!(content(&b[2])["effects"], "unknown");
    assert_eq!(content(&b[3])["state"], "not_started");
}
#[tokio::test]
async fn deadline_or_model_failure_cannot_be_a_completion() {
    let mut model = Script::default();
    let mut tools = Counter::default();
    let limits = Limits {
        duration: Some(Duration::ZERO),
        calls: None,
    };
    assert_eq!(
        Session::default()
            .run("wait", &mut model, &mut tools, limits, pending())
            .await,
        Err(Stop::Deadline)
    );
    assert!(model.received.is_empty());
    assert!(matches!(
        Session::default()
            .run("wait", &mut model, &mut tools, Limits::default(), pending())
            .await,
        Err(Stop::Model(_))
    ));
    assert_eq!(model.received.len(), 1);
}

#[tokio::test]
async fn no_forced_last_round_and_no_fabricated_usage() {
    let mut s = Session::default();
    let mut m = Script::default();
    let mut t = Counter::default();
    for i in 0..33 {
        m.replies
            .push_back(actions(vec![call(&i.to_string(), "count", json!({}))]));
    }
    m.replies.push_back(answer("done"));
    assert_eq!(
        s.run("continue", &mut m, &mut t, Limits::default(), pending())
            .await
            .unwrap(),
        "done"
    );
    assert_eq!(t.0, 33);
    let facts = content(&m.received[33][0]);
    assert_eq!(facts["calls"], 33);
    assert!(facts["reported_tokens"].is_null());
    assert!(facts["remaining_calls"].is_null());
    assert!(facts["message_bytes"].as_u64().unwrap() > 0);
}

#[tokio::test]
async fn an_in_flight_model_can_be_stopped() {
    struct Waiting;
    impl Model for Waiting {
        async fn reply(&mut self, _: &[Value], _: &[Value]) -> Result<Reply, String> {
            pending().await
        }
    }
    let mut s = Session::default();
    let mut t = Counter::default();
    let limits = Limits {
        duration: Some(Duration::from_millis(20)),
        calls: None,
    };
    assert_eq!(
        s.run("wait", &mut Waiting, &mut t, limits, pending()).await,
        Err(Stop::Deadline)
    );
    assert_eq!(s.history().len(), 1);
    assert_eq!(t.0, 0);
}

#[tokio::test]
async fn user_followups_do_not_duplicate_model_usage_in_the_journal() {
    use std::{fs, sync::mpsc};
    struct WithNote(Option<mpsc::Sender<String>>);
    impl Model for WithNote {
        async fn reply(&mut self, messages: &[Value], _: &[Value]) -> Result<Reply, String> {
            let tokens = if let Some(tx) = self.0.take() {
                tx.send("one more thing".to_string()).unwrap();
                17
            } else {
                assert_eq!(messages.last().unwrap()["content"], "one more thing");
                9
            };
            Ok(Reply {
                usage: Some(json!({"total_tokens":tokens})),
                ..answer("ok")
            })
        }
    }
    let temp = tempfile::tempdir().unwrap();
    let input = temp.path().join("input");
    let root = temp.path().join("project");
    fs::create_dir(&input).unwrap();
    ordinx::Project::init(&input, &root).unwrap();
    let (tx, rx) = mpsc::channel();
    let receipt = ordinx::Project::open(&root)
        .unwrap()
        .interactive(rx)
        .run(
            "first request",
            json!({}),
            &mut WithNote(Some(tx)),
            Limits::default(),
            pending(),
        )
        .await
        .unwrap();
    let log = fs::read_to_string(root.join("versions/1/history.jsonl")).unwrap();
    let usage: Vec<Value> = log
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).unwrap()["usage"].clone())
        .collect();
    assert_eq!(
        json!(usage),
        json!([null,{"total_tokens":17},null,{"total_tokens":9}])
    );
    assert_eq!(
        receipt["usage"],
        json!([{"total_tokens":17},{"total_tokens":9}])
    );
}

#[tokio::test]
async fn private_checkpoint_matches_continuous_session_without_replaying_the_goal() {
    #[derive(Default)]
    struct Workspace(usize);
    impl Tools for Workspace {
        fn schemas(&self) -> Vec<Value> {
            vec![json!({"function":{"name":"workspace"}})]
        }
        async fn run(&mut self, name: &str, args: Value) -> Result<Value, String> {
            assert_eq!(name, "workspace");
            self.0 += 1;
            Ok(args)
        }
    }
    let tool = json!({"id":"a","function":{"name":"workspace","arguments":"{\"op\":\"list\"}"}});
    let packet = |calls: Value| json!({"choices":[{"finish_reason":"tool_calls","message":{"content":"preface","tool_calls":calls}}]});
    let step = packet(json!([tool]));
    let done = json!({"choices":[{"finish_reason":"stop","message":{"content":"done"}}]});
    let mut model = Script::default();
    for p in [&step, &done] {
        model.replies.push_back(ordinx::local::parse_completion(p.clone()).unwrap());
    }
    let mut normal = Workspace::default();
    let answer = Session::default().run("goal", &mut model, &mut normal, Limits::default(), pending()).await.unwrap();
    let mut private = Workspace::default();
    for (id,name,args) in [("a","workspace","{}"),("b","context","{}"),("c","workspace","{")] {
        let bad = json!({"id":id,"function":{"name":name,"arguments":args}});
        assert!(ordinx::private_step(packet(json!([tool,bad])), &mut private).await.is_err());
        assert_eq!(private.0, 0);
    }
    let saved = ordinx::private_step(step, &mut private).await.unwrap();
    let mut resumed = vec![json!({"role":"user","content":"goal"})];
    resumed.extend_from_slice(saved["block"].as_array().unwrap());
    assert_eq!(resumed, model.received[1][1..]);
    assert_eq!(ordinx::private_step(done, &mut private).await.unwrap()["answer"], answer);
    assert_eq!((normal.0, private.0), (1, 1));
}
