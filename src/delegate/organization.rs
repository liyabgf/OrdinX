//! Requests cross a local one-shot, never a second model port or scheduler.
use super::*;
use tokio::sync::oneshot;

pub(super) type Answer = oneshot::Sender<Result<Value, String>>;
pub(super) type Request = (Value, Answer);
#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Spawn {
    task: String,
    #[serde(default)]
    allocate: usize,
    #[serde(default)]
    wait: bool,
    #[serde(default)]
    material: Option<String>,
}

pub(super) fn schema() -> Value {
    json!({"type":"function","function":{"name":"spawn",
        "description":"Only with a creation allowance. Start a dependent helper. One unit plus allocate (passed down, not copied). Optional new material text; no inherited grants. wait:true receives its final untrusted result; otherwise the coordinator collects it. Exiting stops dependents unless coordinator detaches them.",
        "parameters":{"type":"object","properties":{"task":{"type":"string"},"material":{"type":"string"},"allocate":{"type":"integer","minimum":0},"wait":{"type":"boolean"}},"required":["task"],"additionalProperties":false}}})
}

#[derive(Default)]
pub(super) struct Links {
    pub creator: Option<usize>,
    pub depends: Option<usize>,
    pub remaining: usize,
    pub return_to: Option<(usize, Answer)>,
    pub book: Option<String>,
    pub checkout: Option<library::Home>,
}
impl Links {
    pub fn describe(&self, v: &mut Value) {
        if let Some(from) = self.creator {
            v["creator"] = json!(from);
            v["depends"] = json!(self.depends);
        }
        if self.remaining > 0 {
            v["creation_left"] = json!(self.remaining);
        } else if let Some(o) = v.as_object_mut() {
            o.remove("creation_left");
        }
        if let Some(name) = &self.book {
            v["home"] = json!(name);
        }
    }
}
impl Team {
    pub(super) fn launch(
        &mut self,
        task: String,
        mut links: Links,
        material: Option<String>,
    ) -> usize {
        let id = self.jobs.len() + 1;
        let mut tools = self.authority.bind(id);
        let (tx, spawn) = mpsc::channel();
        tools.spawn = Some(tx);
        tools.home = links.book.as_ref().map(|key| self.library.open(key));
        if let Some(text) = material {
            self.authority
                .update(id, "material", &json!(text), None)
                .expect("literal grant");
        }
        links.checkout = tools.home.clone();
        let mut value = json!({"id":id,"state":"running"});
        links.describe(&mut value);
        self.jobs.push(Job {
            links,
            spawn,
            instance: Some(Instance::new(
                task,
                tools,
                Arc::new(Signal {
                    id,
                    queued: AtomicBool::new(false),
                    tx: self.wake.clone(),
                }),
            )),
            value,
            delivered: false,
            slot: 0,
            step: 0,
        });
        self.advance(id);
        id
    }
    pub(super) fn spawn(&mut self, from: usize, (args, reply): Request) {
        let budget = self.jobs[from - 1].links.remaining;
        let check = || -> Result<Spawn, String> {
            if !args.is_object() {
                return Err("expected object".into());
            }
            let spec: Spawn = serde_json::from_value(args).map_err(|_| "invalid spawn")?;
            if spec.task.trim().is_empty() || spec.allocate >= budget {
                return Err("empty task or insufficient creation allowance".into());
            }
            if !self.room(1) {
                return Err("reserve one call for synthesis".into());
            }
            Ok(spec)
        };
        let spec = match check() {
            Ok(s) => s,
            Err(e) => {
                let _ = reply.send(Err(e));
                return;
            }
        };
        let j = &mut self.jobs[from - 1];
        j.links.remaining -= 1 + spec.allocate;
        j.links.describe(&mut j.value);
        let mut links = Links {
            creator: Some(from),
            depends: Some(from),
            remaining: spec.allocate,
            ..Links::default()
        };
        let child = self.jobs.len() + 1;
        if spec.wait {
            links.return_to = Some((from, reply));
        } else {
            let _ = reply.send(Ok(json!({"started":child})));
        }
        self.launch(spec.task, links, spec.material);
    }
    pub(super) fn release_wait(&mut self, id: usize) {
        let j = &mut self.jobs[id - 1];
        if let Some((_, tx)) = j.links.return_to.take() {
            let _ = tx.send(Ok(
                json!({"id":id,"state":j.value["state"],"text":j.value["text"]}),
            ));
        }
    }
    // Dependencies point strictly backwards. Never recurse on settlement.
    pub(super) fn settle(&mut self, id: usize, value: Value) {
        self.settle_one(id, value);
        for child in id + 1..=self.jobs.len() {
            if !self.pending(child) {
                continue;
            }
            let links = &mut self.jobs[child - 1].links;
            if links
                .return_to
                .as_ref()
                .is_some_and(|(parent, _)| *parent == id)
            {
                links.return_to = None;
            }
            let depends = links.depends;
            if depends.is_some_and(|p| !self.pending(p)) {
                self.emit(json!({"event":"review_stop","id":child}));
                self.settle_one(
                    child,
                    json!({"state":"dependency_ended","remote":"unknown"}),
                );
            }
        }
    }
}
