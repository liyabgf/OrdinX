//! Synthetic gate through the real registry, Session and team driver.
use super::*;
use crate::{Call, Reply, ReviewPort, Session};
use crate::delegate::Team;
use tokio::time::{timeout, Duration};
use std::cell::RefCell;

thread_local! { static EVENTS: RefCell<Vec<Value>> = const { RefCell::new(Vec::new()) }; }
fn last_request() -> Value {
    EVENTS.with(|events| events.borrow().iter().rev().find(|e| e["event"] == "review").unwrap().clone())
}
fn release(r: &Resource) {
    let Resource::Gate(gate) = r else { panic!() };
    gate.notify_one();
}
async fn advance(team: &mut Team) {
    timeout(Duration::from_secs(2), async {
        while team.jobs[0].step == 1 { team.next().await; }
    }).await.unwrap();
}
async fn scenario(mode: &str) {
    let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
    let port = ReviewPort {rx, emit: |e| EVENTS.with(|events| events.borrow_mut().push(e)),
        parse: |v| Ok(if v == "read" { Reply { calls: vec![Call {
            id:"slow".into(), name:"read_material".into(), arguments:"{}".into()
        }], ..Reply::default() } } else { Reply {text:"done".into(), ..Reply::default()} })};
    let mut team = Team::new(Some(port), None);
    let mut session = Session::default();
    team.command(json!({"tasks":["slow","fast","source"],"wait":"none"}), &mut session).await.unwrap();
    let op = Operation::ReadMaterial;
    let gate = {
        let mut l = team.authority.0.lock().unwrap();
        l.issue(op,3,Resource::Gate(tokio::sync::Notify::new()),true);
        l.derive(op,3,1,false).unwrap();
        l.lease(op,1).unwrap().0
    };
    team.accept(json!({"review_id":1,"response":"read"}));
    assert_eq!(team.jobs[0].value["operation"]["effects"],"unknown");
    team.accept(json!({"review_id":1,"step":1,"response":"duplicate"}));
    tx.send(json!({"review_id":2,"response":"done"})).unwrap();
    team.command(json!({"wait":"first"}), &mut session).await.unwrap();
    assert_eq!(session.reviews[1]["state"],"completed");
    assert_eq!(team.calls(),3);
    // Drain any model-channel wake before testing genuine tool wakeups.
    while !team.ready.is_empty() { team.next().await; }
    match mode {
        "wake" => release(&gate),
        "pause" | "rebind" => {
            team.command(json!({"update":{"id":1,"paused":true}}), &mut session).await.unwrap();
            release(&gate);
            team.next().await;
            assert_eq!(team.calls(),3);
            if mode == "rebind" {
                team.authority.material(1,&json!({"from":3})).unwrap();
            }
            team.command(json!({"update":{"id":1,"paused":false}}), &mut session).await.unwrap();
        }
        "cascade" => team.accept(json!({"review_id":3,"response":"done"})),
        "stop" => {
            let old = team.jobs[0].instance.as_ref().unwrap().signal.clone();
            team.command(json!({"stop":1,"tasks":["replacement"],"wait":"none"}), &mut session).await.unwrap();
            release(&gate);
            std::task::Wake::wake(old);
            team.next().await;
            assert_eq!(session.reviews[0]["operation"]["phase"],"interrupted");
            assert_eq!(session.reviews[0]["operation"]["effects"],"unknown");
            assert_eq!(team.calls(),4);
            assert_eq!(last_request()["id"],4);
            assert!(!last_request().to_string().contains("fixture-result"));
            return;
        }
        _ => unreachable!(),
    }
    advance(&mut team).await;
    let request = last_request();
    assert_eq!(request["id"],1);
    assert_eq!(team.calls(),4);
    let success = matches!(mode,"wake" | "pause");
    assert_eq!(request.to_string().contains("fixture-result"), success);
    assert_eq!(request.to_string().contains("operation revoked"), !success);
    assert_eq!(team.jobs[0].value["operation"]["effects"], if success {"committed"} else {"unknown"});
}
#[tokio::test]
async fn independent_wakeup() { scenario("wake").await; }
#[tokio::test]
async fn hold_and_resume() { scenario("pause").await; }
#[tokio::test]
async fn identical_regrant_cannot_resurrect_ready_result() { scenario("rebind").await; }
#[tokio::test]
async fn retirement_wakes_blocked_descendant() { scenario("cascade").await; }
#[tokio::test]
async fn late_wake_after_replacement() { scenario("stop").await; }

#[tokio::test]
async fn output_range_and_one_shot_share() {
    use std::io::Write;
    let mut file = tempfile::tempfile().unwrap();
    write!(file,"hidden{}好endprivate", "x".repeat(16383)).unwrap();
    let file=Arc::new(file);
    let auth=Authority::default();
    let mut a=auth.bind(1);
    let mut b=auth.bind(2);
    let range=json!({"id":0,"start":6,"end":6+16383+6,"forward":true});
    let route=json!({"slot":"output","to":2});
    assert!(auth.update(1,"output",&range,None).is_err());
    auth.update(1,"output",&range,Some((0,file.clone()))).unwrap();
    assert!(auth.update(1,"output",&json!({"id":0,"start":1,"end":u64::MAX}),Some((0,file.clone()))).is_err());
    assert!(a.run("share_grant",route.clone()).await.is_err());
    auth.update(1,"permit",&route,None).unwrap();
    assert!(a.run("share_grant",json!({"slot":"output","to":3})).await.is_err());
    a.run("share_grant",route.clone()).await.unwrap();
    assert!(auth.update(2,"permit",&json!({"slot":"output","to":3}),None).is_err());
    auth.material(2,&json!("keep")).unwrap();
    let (one,two)=tokio::join!(a.run("read_output",json!({})),b.run("read_output",json!({"offset":16383})));
    let one=one.unwrap();
    assert_eq!(one["text"],"x".repeat(16383));
    assert_eq!(one["next"],16383);
    assert_eq!(two.unwrap(),json!({"text":"好end","bytes":16389,"offset":16383,"next":null}));
    for bad in [json!({"offset":16390}),json!({"offset":-1}),json!({"id":0}),json!({"path":"x"})] {
        assert!(b.run("read_output",bad).await.is_err());
    }
    auth.update(2,"output",&Value::Null,None).unwrap();
    assert!(a.run("share_grant",route.clone()).await.is_err());
    auth.update(1,"permit",&route,None).unwrap();
    a.run("share_grant",route).await.unwrap();
    auth.update(1,"output",&range,Some((0,file))).unwrap();
    assert!(b.run("read_output",json!({})).await.is_err());
    assert_eq!(b.run("read_material",json!({})).await.unwrap(),"keep");
}

#[test]
fn permits_do_not_survive_target_or_source_changes() {
    let mut l=Ledger::default();
    l.issue(0,1,42,true);
    for mode in 0..5 {
        l.permit(0,1,Some(2)).unwrap();
        match mode {
            0 => l.retire(2),
            1 => l.revoke(0,2),
            2 => l.issue(0,1,42,true),
            3 => l.permit(0,1,None).unwrap(),
            _ => l.issue(0,2,7,false),
        }
        assert!(l.transfer(0,1,2).is_err());
    }
    assert_eq!(l.lookup(0,2),Some(&7));
}
