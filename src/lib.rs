//! One model-driven loop. Keep a session inside a single host-approved scope.
pub mod agent;
mod context;
mod delegate;
pub mod direct;
pub mod local;
pub mod native;
mod panels;
pub mod peer;
mod project;
mod workspace;
pub use context::Session;
pub use project::Project;
use serde_json::{Value, json};
use std::time::Duration;
use tokio::time::{Instant, timeout_at};
pub use workspace::Workspace;

/// Opaque outside the host; never expose the writable file descriptor.
pub struct OutputHandle(std::sync::Arc<std::fs::File>);

/// Only the host grants tools. The model can choose any, including none.
pub trait Tools {
    /// Trusted host adapter only. Never resolve a path supplied by a model.
    fn output_handle(&self, _id: usize) -> Option<crate::OutputHandle> { None }
    fn schemas(&self) -> Vec<Value>;
    fn run(
        &mut self,
        name: &str,
        input: Value,
    ) -> impl Future<Output = Result<Value, String>> + Send;
}

/// One transport per approved turn. Only the desktop adapter owns the wire format.
pub struct ReviewPort {
    pub rx: tokio::sync::mpsc::UnboundedReceiver<Value>,
    pub parse: fn(Value) -> Result<Reply,String>,
    pub emit: fn(Value),
}

pub trait Model {
    /// Transport metadata, never a message or a model-controlled acknowledgment.
    fn input_prefix(&mut self, _count: usize) {}
    fn review_port(&mut self) -> Option<ReviewPort> {
        None
    }
    fn reply(
        &mut self,
        messages: &[Value],
        tools: &[Value],
    ) -> impl Future<Output = Result<Reply, String>> + Send;
}

#[derive(Debug, Clone)]
pub struct Call {
    pub id: String,
    pub name: String,
    pub arguments: String,
}

#[derive(Debug, Default)]
pub struct Reply {
    pub text: String,
    pub calls: Vec<Call>,
    pub usage: Option<Value>,
}

#[derive(Debug, PartialEq)]
pub enum Stop {
    Cancelled,
    Deadline,
    CallBudget,
    Model(String),
    Storage(String),
    Protocol(String),
}

// Ordinals start at one (the goal), relative to the current run, not the
// entire history. A valid reply to a tool request says nothing about effects.
#[derive(Default)]
pub(crate) struct Inputs {
    recorded: usize,
    answered: usize,
}
impl Inputs {
    pub(crate) fn progress(&self, stop: Option<&Stop>) -> Value {
        let kind = stop.map(|reason| match reason {
            Stop::Cancelled => "Cancelled",
            Stop::Deadline => "Deadline",
            Stop::CallBudget => "CallBudget",
            Stop::Protocol(_) => "Protocol",
            Stop::Model(_) => "Model",
            Stop::Storage(_) => "Storage",
        });
        let detail = match stop {
            Some(Stop::Model(s) | Stop::Storage(s) | Stop::Protocol(s)) => Some(s),
            _ => None,
        };
        json!({"recorded":self.recorded,"answered":self.answered,"stop_kind":kind,"detail":detail})
    }
}

fn dialogue_message(m: &Value) -> bool {
    m["role"] == "user" || (m["role"] == "assistant" && m.get("tool_calls").is_none())
}

#[derive(Default)]
pub struct Limits {
    pub duration: Option<Duration>,
    pub calls: Option<usize>,
}

impl Session {
    /// One user turn, including all subsequent tool results. No implicit retries.
    /// The caller supplies a cancellation future; dropping a tool must stop its work.
    pub async fn run(
        &mut self,
        input: &str,
        model: &mut impl Model,
        tools: &mut impl Tools,
        limits: Limits,
        cancel: impl Future<Output = ()>,
    ) -> Result<String, Stop> {
        let start = Instant::now();
        let until = limits
            .duration
            .map(|d| {
                start
                    .checked_add(d)
                    .ok_or_else(|| Stop::Protocol("duration overflow".into()))
            })
            .transpose()?;
        let mut cancel = std::pin::pin!(cancel);
        self.inputs = Inputs::default();
        self.usage.clear();
        self.activity = Default::default();
        self.reviews.clear();
        self.failed_tool = false;
        let content = self.first_content.take().unwrap_or_else(|| json!(input));
        let mut request = self.push(vec![json!({"role":"user","content":content})])?;
        self.inputs.recorded = 1;
        let mut team = delegate::Team::new(model.review_port(),limits.calls);
        team.library=self.library.clone();
        let mut schemas = tools.schemas();
        schemas.push(context::schema());
        let enabled = team.enabled();
        if enabled {
            schemas.push(delegate::schema())
        }
        let tool_bytes = serde_json::to_vec(&schemas).unwrap().len();
        let result = async { loop {
            team.sync(self);
            let calls=team.calls();
            if limits.calls.is_some_and(|n| calls >= n) {
                return Err(Stop::CallBudget);
            }
            while let Some(note) = self.inbox.as_ref().and_then(|q| q.try_recv().ok()) {
                request = self.push_note(note)?;
            }
            let mut messages = self.view();
            let bytes = serde_json::to_vec(&messages).unwrap().len();
            let (reported,tokens)=self.usage.iter().flatten()
                .filter_map(|u|u["total_tokens"].as_u64())
                .fold((0usize,0u64),|(count,sum),n|(count+1,sum.saturating_add(n)));
            let mut facts = json!({"calls":calls,"remaining_calls":limits.calls.map(|n|n-calls),
                "elapsed_ms":start.elapsed().as_millis(),
                "remaining_ms":until.map(|d|d.saturating_duration_since(Instant::now()).as_millis()),
                 "message_bytes":bytes,"tools_bytes":tool_bytes,
                "reported_tokens":if reported==0{None}else{Some(tokens)},"calls_with_usage":reported});
            if let Some(previous) = &self.previous_turn {
                facts["previous_turn"] = previous.clone();
            }
            if !self.reviews.is_empty() {facts["review_states"]=team.states();}
            messages.insert(0, json!({"role":"system","content":facts.to_string()}));
            model.input_prefix(self.inputs.recorded);
            team.begin_parent();
            let mut reply = guarded(team.drive(model.reply(&messages, &schemas)), until, &mut cancel)
                .await?
                .map_err(Stop::Model)?;
            team.end_parent();
            self.parent_index=calls;
            self.usage.resize(team.calls(),None);
            self.usage[calls]=reply.usage.take();
            if let Some(answer) = self.advance(reply, request, tools, &schemas, &mut team,
                                               until, &mut cancel, Policy::Session).await? {
                if let Some(note) = self.inbox.as_ref().and_then(|q| q.try_recv().ok()) {
                    request = self.push_note(note)?;
                    continue;
                }
                return Ok(answer);
            }
        }}.await;
        team.finish(self, &result);
        result
    }

    fn push_note(&mut self, note: String) -> Result<usize, Stop> {
        let index = self.push(vec![json!({"role":"user","content":note})])?;
        self.inputs.recorded += 1;
        Ok(index)
    }

    // Exactly one normalized model reply. Both lifetimes finish here, at
    // either a final answer or the boundary of a complete tool block.
    #[allow(clippy::too_many_arguments)]
    async fn advance(&mut self, reply: Reply, request: usize, tools: &mut impl Tools,
                     schemas: &[Value], team: &mut delegate::Team, until: Option<Instant>,
                     mut cancel: impl Future<Output = ()> + Unpin, policy: Policy)
                     -> Result<Option<String>, Stop> {
        if reply.calls.is_empty() {
            if reply.text.trim().is_empty() {
                return Err(Stop::Protocol("empty model reply".into()));
            }
            self.inputs.answered = self.inputs.recorded;
            self.push(vec![json!({"role":"assistant","content":reply.text})])?;
            return Ok(Some(reply.text));
        }
        let mut ids = std::collections::HashSet::new();
        if reply
            .calls
            .iter()
            .any(|c| c.id.is_empty() || c.name.is_empty() || !ids.insert(&c.id))
        {
            return Err(Stop::Protocol(
                "invalid or duplicate call id in a reply".into(),
            ));
        }
        if let Policy::Private = policy {
            // Whole-batch preflight. A private checkpoint has no capability
            // other than workspace; there is no implicit context tool.
            if reply.calls.len() > 16 || reply.calls.iter().any(|c| {
                c.name != "workspace" || !serde_json::from_str::<Value>(&c.arguments).is_ok_and(|v|v.is_object())
            }) {
                return Err(Stop::Protocol("invalid private workspace batch".into()));
            }
        }
        self.inputs.answered = self.inputs.recorded;
        let enabled = team.enabled();
        let specs = reply
            .calls
            .iter()
            .map(|c| {
                json!({"id":c.id,"type":"function",
            "function":{"name":c.name,"arguments":c.arguments}})
            })
            .collect::<Vec<_>>();
        let mut block =
            vec![json!({"role":"assistant","content":reply.text,"tool_calls":specs})];
        let mut stopped = None;
        for c in reply.calls {
            let outcome = if stopped.is_some() {
                json!({"state":"not_started"})
            } else if enabled && c.name=="delegate" {
                match serde_json::from_str::<Value>(&c.arguments) {
                    Err(e)=>json!({"error":format!("{e}")}),
                    Ok(args)=>{
                        let op=team.dispatch(args,self,tools);
                        match guarded(op,until,&mut cancel).await {
                            Ok(Ok(v))=>json!({"result":v}),
                            Ok(Err(e))=>json!({"error":e}),
                            Err(reason)=>{stopped=Some(reason);json!({"state":"interrupted"})}
                        }
                    }
                }
            } else {
                let action = async {
                    let args = serde_json::from_str::<Value>(&c.arguments)
                        .map_err(|e| e.to_string())?;
                    if matches!(policy, Policy::Session) && c.name == "context" {
                        return self.context(request, args);
                    }
                    if !schemas.iter().any(|s| s["function"]["name"] == c.name) {
                        return Err("tool unavailable".into());
                    }
                    tools.run(&c.name, args).await
                };
                match guarded(team.drive(action), until, &mut cancel).await {
                    Ok(Ok(v)) => json!({"result":v}),
                    Ok(Err(e)) => json!({"error":e}),
                    Err(reason) => {
                        stopped = Some(reason);
                        json!({"state":"interrupted","effects":"unknown"})
                    }
                }
            };
            self.activity.record(&outcome);
            self.failed_tool |= outcome.get("error").is_some()
                || (c.name == "shell" && outcome["result"]["success"] == false);
            block
                .push(json!({"role":"tool","tool_call_id":c.id,"content":outcome.to_string()}));
        }
        self.push(block)?;
        if let Some(reason) = stopped {
            return Err(reason);
        }
        Ok(None)
    }
}

enum Policy { Session, Private }

/// Step an already debited independent reply. The caller owns its checkpoint;
/// this adapter cannot issue a model request, reinsert the goal or open files.
pub async fn private_step(packet: Value, tools: &mut impl Tools) -> Result<Value, Stop> {
    let reply = local::parse_completion(packet).map_err(Stop::Model)?;
    let mut session = Session::default();
    let schemas = tools.schemas();
    let result = session.advance(reply, 0, tools, &schemas, &mut delegate::Team::new(None, None),
                                 None, std::future::pending(), Policy::Private).await?;
    Ok(match result {
        Some(answer) => json!({"answer":answer}),
        None => json!({"block":session.history()[0]}),
    })
}

async fn guarded<T>(
    work: impl Future<Output = T>,
    until: Option<Instant>,
    cancel: impl Future<Output = ()>,
) -> Result<T, Stop> {
    if until.is_some_and(|d| Instant::now() >= d) {
        return Err(Stop::Deadline);
    }
    tokio::select! {
        biased;
        _=cancel=>Err(Stop::Cancelled),
        result=async {match until {
            Some(d)=>timeout_at(d,work).await.map_err(|_|Stop::Deadline),
            None=>Ok(work.await)
        }}=>result,
    }
}
