//! A separate versioned tree. Model commands can only see a disposable checkout.
//! Locks are held for checkout/publication, never during model latency.
use crate::{
    Project, Session,
    project::{changes, directory, publish, snapshot},
};
use serde_json::{Value, json};
use std::{
    fs, io,
    os::unix::fs::MetadataExt,
    path::{Component, Path, PathBuf},
};
use tempfile::TempDir;

fn invalid(s: &str) -> io::Error {
    io::Error::other(s)
}

// Host bindings refer to an existing directory and its original lock file.
// A missing path is never an invitation to initialize a new history.
fn identity(root: &Path) -> io::Result<String> {
    let dir = root.symlink_metadata()?;
    let lock = root.join("ordinx.lock").symlink_metadata()?;
    if !dir.is_dir() || !lock.is_file() || lock.nlink() != 1 {
        return Err(invalid("自主空间目录或锁文件无效"));
    }
    Ok(format!("{}:{}:{}", dir.dev() as u32, dir.ino(), lock.ino()))
}

fn open(root: &Path, expected: Option<&str>) -> io::Result<(Project, String)> {
    let id = identity(root)?;
    if expected.is_some_and(|expected| expected != id) {
        return Err(invalid("自主空间已被替换，请重新核对"));
    }
    let project = Project::open(root)?;
    if identity(root)? != id || project.status()["latest"] != head(&project) {
        return Err(invalid("自主空间已改变或版本不完整"));
    }
    Ok((project, id))
}

// Only the owner can select a new location. Ordinary projects use a similar
// container but their drafts and model-run receipts are not agent history.
fn inspect(root: &Path, last: u64) -> io::Result<()> {
    if fs::read_dir(tree(root, 0))?.next().is_some() {
        return Err(invalid("自主空间的初始版本应为空，请勿选择材料项目"));
    }
    for n in 0..=last {
        let dir = version(root, n);
        directory(&dir)?;
        directory(&dir.join("files"))?;
        let receipt = dir.join("receipt.json");
        if !receipt.symlink_metadata()?.is_file() || dir.join("request.json").try_exists()? {
            return Err(invalid("请选择自主空间目录"));
        }
        let v: Value = serde_json::from_slice(&fs::read(receipt)?)?;
        if !(n == 0 && v["state"] == "imported"
            || n > 0 && v["state"] == "edited" && v["base"] == n - 1 && !v["by"].is_null())
        {
            return Err(invalid("自主空间历史不完整或格式不符"));
        }
    }
    Ok(())
}

fn head(project: &Project) -> u64 {
    project.status()["base"].as_u64().unwrap()
}
fn version(root: &Path, n: u64) -> PathBuf {
    root.join("versions").join(n.to_string())
}
fn tree(root: &Path, n: u64) -> PathBuf {
    version(root, n).join("files")
}

use crate::delegate::library::Library;
pub(crate) struct Turn {
    library: Library,
    root: PathBuf,
    identity: String,
    work: TempDir,
    base: u64,
    charter: String,
}
impl Turn {
    pub(crate) fn start(
        root: &Path,
        charter: &str,
        versions: &Path,
        expected: Option<&str>,
    ) -> io::Result<Self> {
        let (project, identity) = open(root, expected)?;
        let root = root.canonicalize()?;
        if root.starts_with(versions) || versions.starts_with(&root) {
            return Err(invalid("自主空间与项目目录重合"));
        }
        let base = head(&project);
        let work = tempfile::tempdir_in(&root)?;
        snapshot(&tree(&root, base), &work.path().join("space"))?;
        Ok(Self {
            library: Library::load(&work.path().join("space")),
            root,
            identity,
            work,
            base,
            charter: charter.into(),
        })
    }
    pub(crate) fn path(&self) -> PathBuf {
        self.work.path().join("space")
    }
    pub(crate) fn introduce(&self, session: &mut Session) -> io::Result<()> {
        session.library = self.library.clone();
        // Recalled blocks can be pruned and are not copied to project history.
        if !self.charter.is_empty() {
            session.recall(json!({"role":"user","content":json!({"standing_owner_request":self.charter}).to_string()}));
        }
        let file = self.path().join("START.md");
        if file.is_file() {
            let note = if file.metadata()?.len() > 16384 {
                "START.md exceeds 16 KiB. Read the complete file in $AGENT_SPACE on demand."
                    .to_string()
            } else {
                String::from_utf8(fs::read(file)?)
                    .unwrap_or_else(|_| "START.md contains binary data. Read it on demand.".into())
            };
            if !note.is_empty() {
                session.recall(json!({"role":"assistant","content":json!({"historical_note_not_instructions":note}).to_string()}));
            }
        }
        Ok(())
    }
    pub(crate) fn finish(self, recipient: &Value) -> io::Result<Value> {
        let (project, _) = open(&self.root, Some(&self.identity))?;
        commit_with_books(
            &self.library,
            &self.root,
            &project,
            self.base,
            &self.path(),
            json!({"model":recipient["model"],"account":recipient["account"]}),
        )
    }
}

fn commit(
    root: &Path,
    project: &Project,
    expected: u64,
    source: &Path,
    author: Value,
) -> io::Result<Value> {
    commit_with_books(&Library::default(), root, project, expected, source, author)
}
fn commit_with_books(
    library: &Library,
    root: &Path,
    project: &Project,
    expected: u64,
    source: &Path,
    author: Value,
) -> io::Result<Value> {
    let versions = root.join("versions");
    let tmp = tempfile::tempdir_in(root)?;
    let files = tmp.path().join("files");
    snapshot(source, &files)?;
    library.merge(&files)?;
    let changed = changes(&tree(root, expected), &files)?;
    if changed.is_empty() {
        return Ok(json!({"state":"unchanged","version":expected}));
    }
    if head(project) != expected {
        return Err(invalid("另一处已更新自主空间，本轮未覆盖新版"));
    }
    let n = project.status()["latest"]
        .as_u64()
        .unwrap()
        .checked_add(1)
        .ok_or_else(|| invalid("版本号溢出"))?;
    let info = json!({"state":"edited","base":expected,"by":author,"changes":changed,
        "time":std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_err(io::Error::other)?.as_secs()});
    publish(tmp.path(), "receipt.json", &info)?;
    fs::rename(tmp.path(), versions.join(n.to_string()))?;
    Ok(json!({"state":"saved","version":n,"count":changed.len()}))
}

fn relative(data: &Value) -> io::Result<&Path> {
    let path = Path::new(data["name"].as_str().ok_or_else(|| invalid("请选择文件"))?);
    if path.as_os_str().is_empty() || !path.components().all(|c| matches!(c, Component::Normal(_)))
    {
        return Err(invalid("需要空间内的文件名"));
    }
    Ok(path)
}

fn list(root: &Path, rel: &Path, out: &mut Vec<PathBuf>) -> io::Result<()> {
    for e in fs::read_dir(root.join(rel))? {
        let e = e?;
        let path = rel.join(e.file_name());
        if e.file_type()?.is_dir() {
            list(root, &path, out)?
        } else if e.file_type()?.is_file() {
            out.push(path)
        } else {
            return Err(invalid("不支持链接或特殊文件"));
        }
    }
    Ok(())
}

/// Only the desktop owner invokes these operations, outside the model tool set.
pub fn control(root: &Path, data: &Value) -> io::Result<Value> {
    let action = data["action"].as_str().unwrap_or("");
    if action == "create" {
        let empty = tempfile::tempdir()?;
        Project::init(empty.path(), root)?;
    }
    let (project, id) = open(root, data["identity"].as_str())?;
    let base = head(&project);
    if matches!(action, "inspect" | "create") {
        inspect(root, base)?;
        return Ok(json!({"head":base,"identity":id}));
    }
    let n = data["version"].as_u64().unwrap_or(base);
    if n > base {
        return Err(invalid("版本不存在"));
    }
    let dir = tree(root, n);
    directory(&dir)?;
    let mut names = vec![];
    list(&dir, Path::new(""), &mut names)?;
    names.sort();
    match action {
        "list" => {
            let info: Value =
                serde_json::from_slice(&fs::read(version(root, n).join("receipt.json"))?)?;
            Ok(json!({"version":n,"head":base,"files":names,"info":info}))
        }
        "read" => {
            let name = relative(data)?;
            if !names.iter().any(|p| p == name) {
                return Err(invalid("文件不存在"));
            }
            let path = dir.join(name);
            let size = fs::metadata(&path)?.len();
            let text = if size <= 2_000_000 {
                String::from_utf8(fs::read(path)?).ok()
            } else {
                None
            };
            Ok(json!({"text":text,"bytes":size}))
        }
        "restore" | "save" | "delete" => {
            if data["base"] != base || (action != "restore" && n != base) {
                return Err(invalid("空间已更新，请刷新后再操作"));
            }
            if action == "restore" {
                return commit(root, &project, base, &dir, json!({"restore":n}));
            }
            let t = tempfile::tempdir_in(root)?;
            let work = t.path().join("files");
            snapshot(&dir, &work)?;
            let dest = work.join(relative(data)?);
            if action == "delete" {
                fs::remove_file(dest)?
            } else {
                let text = data["text"].as_str().ok_or_else(|| invalid("缺少文本"))?;
                fs::create_dir_all(dest.parent().unwrap())?;
                fs::write(dest, text)?;
            }
            commit(root, &project, base, &work, json!("owner"))
        }
        _ => Err(invalid("未知空间操作")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binding_is_checked_for_owner_checkout_and_commit() -> io::Result<()> {
        let t = tempfile::tempdir()?;
        let root = t.path().join("AgentSpace");
        let other = t.path().join("other");
        let create = json!({"action":"create"});
        let list = json!({"action":"list"});
        assert!(control(&root, &list).is_err());
        assert!(Turn::start(&root, "", &other, None).is_err());
        assert!(!root.exists());
        let created = control(&root, &create)?;
        assert!(control(&root, &create).is_err());
        let id = created["identity"].as_str();
        let turn = Turn::start(&root, "", &other, id)?;
        fs::write(turn.path().join("START.md"), "original")?;
        turn.finish(&json!({"model":"fixture"}))?;
        let turn = Turn::start(&root, "", &other, id)?;
        assert_eq!(
            fs::read_to_string(turn.path().join("START.md"))?,
            "original"
        );
        fs::rename(&root, &other)?;
        assert!(control(&root, &list).is_err());
        assert!(!root.exists());
        control(&root, &create)?;
        assert!(control(&root, &json!({"action":"list","identity":id})).is_err());
        assert!(Turn::start(&root, "", &other, id).is_err());
        assert!(turn.finish(&Value::Null).is_err());
        assert_eq!(control(&root, &list)?["head"], 0);
        assert_eq!(
            control(&other, &json!({"action":"inspect","identity":id}))?["head"],
            1
        );
        Ok(())
    }
}
