use super::*;
use crate::{Call, Limits, Model, Reply, ReviewPort, Session};
use tokio::sync::mpsc::{UnboundedReceiver,UnboundedSender};

thread_local! { static TX: std::cell::OnceCell<UnboundedSender<Value>> = const {std::cell::OnceCell::new()}; }
struct Parent {
    rx: Option<UnboundedReceiver<Value>>,
    tx: UnboundedSender<Value>,
    step: usize,
}
fn call(name:&str, args:Value) -> Reply {
    Reply {calls:vec![Call{id:"r".into(),name:name.into(),arguments:args.to_string()}],..Reply::default()}
}
impl Model for Parent {
    fn review_port(&mut self) -> Option<ReviewPort> {
        Some(ReviewPort {rx:self.rx.take()?,parse:|v|Ok(if v==1 {call("read_output",json!({}))} else { Reply{text:"done".into(),..Reply::default()} }),emit:|e| {
            if e["event"]=="review" && e["step"]==2 {
                TX.with(|tx|tx.get().unwrap().send(json!({"review_id":1,"step":2,"response":2})).unwrap());
                let last=e["messages"].as_array().unwrap().last().unwrap();
                let result:Value=serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
                assert_eq!(result["result"],json!({"bytes":4,"offset":0,"text":"only","next":null}));
            }
        }})
    }
    async fn reply(&mut self,messages:&[Value],_:&[Value])->Result<Reply,String>{
        self.step+=1;
        Ok(match self.step {
            1=>call("delegate",json!({"tasks":["check"],"wait":"none"})),
            2=>call("delegate",json!({"update":{"id":1,"output":{"id":0,"start":4,"end":8}}})),
            3=>{
                self.tx.send(json!({"review_id":1,"step":1,"response":1})).unwrap();
                call("delegate",json!({"wait":"all"}))
            }
            _=>{
                let v:Value=serde_json::from_str(messages.last().unwrap()["content"].as_str().unwrap()).unwrap();
                let job=&v["result"]["proposals"][0];
                assert_eq!(job["steps"],2);
                assert_eq!(job["operation"]["phase"],"completed");
                Reply{text:"verified".into(),..Reply::default()}
            }
        })
    }
}

#[tokio::test]
async fn recorded_output_through_connected_session(){
    use std::io::Write;
    let mut w=Workspace::new().unwrap();
    let mut file=tempfile::tempfile().unwrap();
    file.write_all(b"leftonlyright").unwrap();
    assert_eq!(w.record_output(file,None).unwrap()["text"],"leftonlyright");
    let mut tools=crate::peer::Connected{workspace:&mut w,native:None,desktop:false,shared:vec![],read_saved:vec![],peers:Default::default()};
    let (tx,rx)=tokio::sync::mpsc::unbounded_channel();
    TX.with(|cell|cell.set(tx.clone()).unwrap());
    let mut parent=Parent{tx,rx:Some(rx),step:0};
    let result=Session::default().run("test",&mut parent,&mut tools,Limits{duration:Some(Duration::from_secs(2)),calls:Some(100)},std::future::pending()).await;
    assert_eq!(result.unwrap(),"verified");
}
