//! Owner-to-agent dialogue. No Project, project snapshot, peer roster or project history.
use crate::{agent, native::Native, peer, Limits, Model, Session, Workspace};
use serde_json::{Value, json};
use std::{io, path::Path, sync::mpsc::Receiver};

pub async fn run(
    log: &Path, data: &Value, mut recipient: Value, native: Option<Native>,
    inbox: Receiver<String>, model: &mut impl Model, cancel: impl Future<Output=()>,
) -> io::Result<Value> {
    let goal=data["goal"].as_str().ok_or_else(||io::Error::other("missing direct input"))?;
    let mut workspace=Workspace::new()?;
    workspace.development=data["development"]==true && data["background"]!=true && data["temporary"]!=true;
    let mut session=Session::default();
    let turn=if let Some(space)=data.get("agent_space") {
        if data["temporary"] == true || data["background"] == true {
            return Err(io::Error::other("当前对话不能使用自主空间"));
        }
        let path=space["path"].as_str().ok_or_else(||io::Error::other("missing space"))?;
        let grant=space["grant"].as_str().filter(|s|!s.is_empty()).ok_or_else(||io::Error::other("missing grant"))?;
        if !recipient["account"].is_string() {return Err(io::Error::other("missing account"))}
        recipient["agent_grant"]=json!(grant);
        let turn=agent::Turn::start(Path::new(path),space["charter"].as_str().unwrap_or(""),log,space["identity"].as_str())?;
        workspace.agent=Some(turn.path());
        turn.introduce(&mut session)?;
        Some(turn)
    }else{None};
    if let Some(previous)=data["dialogue"].as_array(){
        for item in previous {
            if let (Some(role @ ("user"|"assistant")),Some(text))=(item["role"].as_str(),item["content"].as_str()) {
                session.recall(json!({"role":role,"content":text}));
            }
        }
    }
    session.inbox=Some(inbox);
    let mut tools=peer::Connected{workspace:&mut workspace,native,desktop:false,shared:vec![],read_saved:vec![],peers:Default::default()};
    let limits=Limits {
        calls:data["max_calls"].as_u64().map(|n|n as usize),
        duration:data["max_seconds"].as_u64().map(std::time::Duration::from_secs),
    };
    let started=std::time::Instant::now();
    let start=session.history().len();
    let result=session.run(goal,model,&mut tools,limits,cancel).await;
    let mut receipt=json!({"state":if result.is_ok(){"conversation"}else{"stopped"},
        "observed":session.activity.observed(started.elapsed().as_millis()),
        "run_id":data["run_id"],"usage":session.usage(),"reviews":session.reviews,"answer":result.as_ref().ok(),
        "stop":result.as_ref().err().map(|e|format!("{e:?}"))});
    receipt["progress"]=session.inputs.progress(result.as_ref().err());
    if result.is_ok() {
        let dialogue: Vec<_> = session.history()[start..].iter().flatten()
            .filter(|m| crate::dialogue_message(m)).collect();
        receipt["dialogue"]=json!(dialogue);
    }
    if result.is_ok() && let Some(turn)=turn {
        receipt["agent_space"]=turn.finish(&recipient).unwrap_or_else(|e|json!({"state":"unsaved","error":e.to_string()}));
    }
    crate::project::publish(log,"receipt.json",&receipt)?;
    Ok(receipt)
}
