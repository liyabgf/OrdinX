//! A replaceable loopback-only Chat Completions adapter.
use crate::{Call, Model, Reply};
use serde::Deserialize;
use serde_json::{Value, json};

pub struct LocalModel {
    port: u16,
    model: String,
    client: reqwest::Client,
}

pub(crate) fn client() -> Result<reqwest::Client, reqwest::Error> {
    reqwest::Client::builder()
        .no_proxy()
        .retry(reqwest::retry::never())
        .redirect(reqwest::redirect::Policy::none())
        .build()
}

impl LocalModel {
    pub fn new(port: u16, model: String) -> Result<Self, reqwest::Error> {
        let client = client()?;
        Ok(Self {
            port,
            model,
            client,
        })
    }
}

#[derive(Deserialize)]
struct Completion {
    choices: Vec<Choice>,
    usage: Option<Value>,
}
#[derive(Deserialize)]
struct Choice {
    finish_reason: String,
    message: Answer,
}
#[derive(Deserialize)]
struct Answer {
    content: Option<String>,
    tool_calls: Option<Vec<WireCall>>,
}
#[derive(Deserialize)]
struct WireCall {
    id: String,
    function: Function,
}
#[derive(Deserialize)]
struct Function {
    name: String,
    arguments: String,
}

impl Model for LocalModel {
    async fn reply(&mut self, messages: &[Value], tools: &[Value]) -> Result<Reply, String> {
        let url = format!("http://127.0.0.1:{}/v1/chat/completions", self.port);
        let mut body = json!({"model":self.model,"messages":messages,"stream":false});
        if !tools.is_empty() {
            body["tools"] = json!(tools);
        }
        let response = self
            .client
            .post(url)
            .json(&body)
            .send()
            .await
            .map_err(|e| e.to_string())?;
        if !response.status().is_success() {
            return Err(format!("model returned HTTP {}", response.status()));
        }
        let completion: Completion = response.json().await.map_err(|e| e.to_string())?;
        decode(completion)
    }
}

pub fn parse_completion(data: Value) -> Result<Reply, String> {
    decode(serde_json::from_value(data).map_err(|e| e.to_string())?)
}

fn decode(completion: Completion) -> Result<Reply, String> {
    let choice = completion
        .choices
        .into_iter()
        .next()
        .ok_or("missing choice")?;
    let calls = choice.message.tool_calls.unwrap_or_default();
    match (choice.finish_reason.as_str(), calls.is_empty()) {
        ("stop", true) | ("tool_calls", false) => {}
        (reason, _) => return Err(format!("incomplete or inconsistent model reply: {reason}")),
    }
    Ok(Reply {
        text: choice.message.content.unwrap_or_default(),
        usage: completion.usage,
        calls: calls
            .into_iter()
            .map(|c| Call {
                id: c.id,
                name: c.function.name,
                arguments: c.function.arguments,
            })
            .collect(),
    })
}
