use serde_json::{Value, json};
use std::collections::BTreeMap;

// Per-run facts, independent of history pruning and journal writes.
#[derive(Default)]
pub(crate) struct ToolActivity {
    attempted: usize,
    interrupted: usize,
    errors: usize,
}

impl ToolActivity {
    pub(crate) fn record(&mut self, output: &Value) {
        if output["state"] == "not_started" {
            return;
        }
        self.attempted += 1;
        if output["state"] == "interrupted" {
            self.interrupted += 1;
        }
        if output.get("error").is_some()
            || output["result"]["success"] == false
            || output["result"]["status"].as_u64().is_some_and(|s| s >= 400)
        {
            self.errors += 1;
        }
    }

    pub(crate) fn observed(&self, elapsed_ms: u128) -> Value {
        json!({"elapsed_ms":elapsed_ms,"tool_attempts":self.attempted,
            "tool_errors":self.errors,"tool_interrupted":self.interrupted})
    }
}

/// A model/tool exchange is indivisible, so pruning never leaves an orphaned tool result.
#[derive(Default)]
pub struct Session {
    pub(crate) library: crate::delegate::library::Library,
    pub(crate) activity: ToolActivity,
    pub(crate) inputs: crate::Inputs,
    pub(crate) previous_turn: Option<Value>,
    pub(crate) first_content: Option<Value>,
    pub(crate) failed_tool: bool,
    pub(crate) inbox: Option<std::sync::mpsc::Receiver<String>>,
    journal: Option<std::fs::File>,
    original: Vec<Vec<Value>>,
    pub(crate) usage: Vec<Option<Value>>,
    pub(crate) parent_index: usize,
    pub(crate) reviews: Vec<Value>,
    edits: BTreeMap<usize, String>,
}
impl Session {
    /// Reported usage of each reply (including reserved assistant slots) in the most recent turn. Missing is unknown.
    pub fn usage(&self) -> &[Option<Value>] {
        &self.usage
    }

    pub fn history(&self) -> &[Vec<Value>] {
        &self.original
    }
    pub(crate) fn recall(&mut self, msg: Value) {
        self.original.push(vec![msg]);
    }
    pub(crate) fn recording(journal: std::fs::File) -> Self {
        Self {
            journal: Some(journal),
            ..Self::default()
        }
    }
    pub(crate) fn push(&mut self, block: Vec<Value>) -> Result<usize, crate::Stop> {
        use std::io::Write;
        if let Some(file) = &mut self.journal {
            // A note arriving mid-turn is a new user block, not another billed reply.
            let usage = block
                .first()
                .filter(|m| m["role"] == "assistant")
                .and(self.usage.get(self.parent_index));
            writeln!(file, "{}", json!({"block":block,"usage":usage}))
                .and_then(|_| file.sync_data())
                .map_err(|e| crate::Stop::Storage(e.to_string()))?;
        }
        let id = self.original.len();
        self.original.push(block);
        Ok(id)
    }
    pub(crate) fn view(&self) -> Vec<Value> {
        self.original
            .iter()
            .enumerate()
            .flat_map(|(id, block)| match self.edits.get(&id) {
                None => block.clone(),
                Some(note) if note.is_empty() => vec![],
                Some(note) => vec![
                    json!({"role":"assistant","content":format!("[working note {id}] {note}")}),
                ],
            })
            .collect()
    }
    pub(crate) fn context(&mut self, current: usize, args: Value) -> Result<Value, String> {
        let op = args["op"].as_str().ok_or("missing op")?;
        if op == "list" {
            return Ok(Value::Array(self.original.iter().enumerate().map(|(id,block)| json!({
                "id":id,"role":block[0]["role"],"bytes":serde_json::to_vec(block).unwrap().len(),
                "edited":self.edits.contains_key(&id),"current":id==current
            })).collect()));
        }
        let id = args["id"]
            .as_u64()
            .and_then(|n| usize::try_from(n).ok())
            .ok_or("missing id")?;
        let original = self.original.get(id).ok_or("unknown id")?;
        match op {
            "read" => return Ok(Value::Array(original.clone())),
            "restore" => {
                self.edits.remove(&id);
            }
            "replace" if id != current => {
                self.edits
                    .insert(id, args["note"].as_str().ok_or("missing note")?.into());
            }
            _ => return Err("invalid operation or protected current request".into()),
        }
        Ok(json!({"id":id,"op":op}))
    }
}

pub(crate) fn schema() -> Value {
    json!({"type":"function","function":{"name":"context",
        "description":"Manage your working context. List blocks, read an original, replace with your note (empty hides), or restore. Originals remain available. Current user request stays visible.",
        "parameters":{"type":"object","properties":{
            "op":{"type":"string","enum":["list","read","replace","restore"]},
            "id":{"type":"integer","minimum":0},"note":{"type":"string"}},"required":["op"]}}})
}
