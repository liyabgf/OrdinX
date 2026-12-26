//! Immutable template revisions in this turn's authorized checkout only.
//! No startup hook, global index, session ID, or owner-supplied file paths.
use serde_json::{Value, json};
use std::{
    fs,
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::Path,
};

const PREFIX: &str = "ox-panel-";
const BAD: &str = "Invalid or unavailable template; try another revision";
fn key(name: &str) -> Result<String, String> {
    if name.trim().is_empty() || name.len() > 80 || name.chars().any(char::is_control) {
        return Err("Expected a template name up to 80 UTF-8 bytes".into());
    }
    Ok(name.as_bytes().iter().map(|b| format!("{b:02x}")).collect())
}
fn filename(name: &str, version: u64) -> Result<String, String> {
    Ok(format!("{PREFIX}{}-{version}.json", key(name)?))
}
fn load(root: &Path, file: &str) -> Result<Value, String> {
    let input = fs::File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(root.join(file))
        .map_err(|_| BAD)?;
    let meta = input.metadata().map_err(|_| BAD)?;
    if !meta.is_file() || meta.nlink() != 1 || meta.len() > 24576 {
        return Err(BAD.into());
    }
    let mut bytes = Vec::new();
    input.take(24577).read_to_end(&mut bytes).map_err(|_| BAD)?;
    let item: Value = serde_json::from_slice(&bytes).map_err(|_| BAD)?;
    let name = item["name"].as_str().ok_or(BAD)?;
    let version = item["version"].as_u64().ok_or(BAD)?;
    if item["format"] != 1
        || version == 0
        || filename(name, version)? != file
        || !item["layout"].is_object()
        || !item["purpose"].as_str().is_some_and(|s| s.len() <= 360)
    {
        return Err(BAD.into());
    }
    Ok(item)
}
fn list(root: &Path, args: &Value) -> Result<Value, String> {
    let query = args["title"].as_str().unwrap_or_default().to_lowercase();
    let offset = args["offset"].as_u64().unwrap_or_default() as usize;
    let mut files = vec![];
    for entry in fs::read_dir(root).map_err(|_| BAD)? {
        let file = entry
            .map_err(|_| BAD)?
            .file_name()
            .to_string_lossy()
            .into_owned();
        if file.starts_with(PREFIX) && file.ends_with(".json") {
            if files.len() >= 2048 {
                return Err("Too many template revisions; organize the checkout first".into());
            }
            files.push(file);
        }
    }
    let mut rows = vec![];
    let mut invalid = 0;
    for file in files {
        let Ok(item) = load(root, &file) else {
            invalid += 1;
            continue;
        };
        let name = item["name"].as_str().unwrap();
        let purpose = item["purpose"].as_str().unwrap();
        if name.to_lowercase().contains(&query) || purpose.to_lowercase().contains(&query) {
            rows.push((
                name.to_owned(),
                std::cmp::Reverse(item["version"].as_u64().unwrap()),
                purpose.to_owned(),
            ));
        }
    }
    rows.sort();
    let total = rows.len();
    let items: Vec<_> = rows
        .into_iter()
        .skip(offset)
        .take(16)
        .map(|(title, v, purpose)| json!({"title":title,"version":v.0,"purpose":purpose}))
        .collect();
    Ok(
        json!({"items":items,"invalid":invalid,"total":total,"next":(offset.saturating_add(16)<total).then(||offset+16)}),
    )
}

pub(crate) async fn run(
    native: &mut crate::native::Native,
    work: &crate::Workspace,
    args: Value,
) -> Result<Value, String> {
    let root = work.agent.as_deref().ok_or("No agent space grant")?;
    if root.canonicalize().map_err(|_| BAD)? != root {
        return Err(BAD.into());
    }
    if args["op"] == "panel_list" {
        return list(root, &args);
    }
    let title = args["title"].as_str().ok_or("Missing template name")?;
    let input = &args["input"];
    let version = input["version"]
        .as_u64()
        .filter(|v| *v > 0)
        .ok_or("Supply a positive version")?;
    let file = filename(title, version)?;
    if args["op"] == "panel_forget" {
        if input["confirm"] != true {
            return Err("Confirm an exact saved version first".into());
        }
        load(root, &file)?;
        fs::remove_file(root.join(file)).map_err(|_| BAD)?;
        return Ok(json!({"staged":true,"removed":version,"title":title}));
    }
    if args["op"] == "panel_restore" {
        let item = load(root, &file)?;
        let mut request = json!({"op":"panel_restore","input":item["layout"]});
        if let Some(slot) = args.get("slot") {
            request["slot"] = slot.clone();
        }
        if let Some(id) = args.get("id") {
            request["id"] = id.clone()
        }
        return native.exchange("display", &request).await;
    }
    let purpose = args["body"].as_str().unwrap_or_default();
    if native.inspected_panel.as_deref() != args["id"].as_str()
        || purpose.len() > 360
        || args["id"].as_str().is_none()
        || input["reviewed"] != true
    {
        return Err("Review panel_read for private/static text first; provide id, reviewed:true and a short purpose".into());
    }
    let mut request = json!({"op":"panel_export","id":args["id"],"values":input["values"]==true});
    if let Some(slot) = args.get("slot") {
        request["slot"] = slot.clone();
    }
    let layout = native.exchange("display", &request).await?;
    let item = json!({"format":1,"name":title,"version":version,"purpose":purpose,"layout":layout});
    let bytes = serde_json::to_vec(&item).map_err(|_| BAD)?;
    if bytes.len() > 24576 || root.canonicalize().map_err(|_| BAD)? != root {
        return Err(BAD.into());
    }
    let mut tmp = tempfile::NamedTempFile::new_in(root).map_err(|_| BAD)?;
    tmp.write_all(&bytes).map_err(|_| BAD)?;
    tmp.persist_noclobber(root.join(file))
        .map_err(|_| "Cannot stage template; use a fresh version and check storage")?;
    Ok(
        json!({"staged":true,"title":title,"version":version,"persistent":"only after successful agent space commit; verify with panel_list next turn"}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_independent_records() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let name = "../阅读";
        for version in 1..=17 {
            let file = filename(name, version).unwrap();
            assert!(!file.contains('/'));
            let data =
                json!({"format":1,"name":name,"purpose":"Read","version":version,"layout":{}});
            fs::write(root.join(file), data.to_string()).unwrap();
        }
        for (v, data) in [
            (18, "{".to_string()),
            (19, "x".repeat(25000)),
            (
                20,
                json!({"format":2,"name":name,"purpose":"Read","version":20,"layout":{}})
                    .to_string(),
            ),
        ] {
            fs::write(root.join(filename(name, v).unwrap()), data).unwrap();
        }
        let first = list(root, &json!({"title":"read"})).unwrap();
        assert_eq!(first["invalid"], 3);
        assert_eq!(first["total"], 17);
        assert_eq!(first["next"], 16);
        assert_eq!(first["items"][0]["version"], 17);
        let last = list(root, &json!({"offset":16})).unwrap();
        assert_eq!(last["items"][0]["version"], 1);
        assert!(last["next"].is_null());
    }
}
