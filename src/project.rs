//! A private project is a directory of numbered, inspectable snapshots.
//! Desktop turns produce proposals. Only owner edits and adoption advance the desktop base.
use crate::{Limits, Model, Session, Workspace};
use serde_json::{Value, json};
use std::{
    fs::{self, DirBuilder, File},
    io::{self, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt},
    path::{Path, PathBuf},
};

pub(crate) fn mkdir(path: &Path) -> io::Result<()> {
    DirBuilder::new().mode(0o700).create(path)
}

pub(crate) fn directory(path: &Path) -> io::Result<()> {
    if !path.symlink_metadata()?.is_dir() {
        return Err(io::Error::other(format!(
            "expected directory without symlink: {}",
            path.display()
        )));
    }
    Ok(())
}

// Only regular, independently owned files. Preserve executable bits, never set-id or links.
pub(crate) fn snapshot(src: &Path, dst: &Path) -> io::Result<()> {
    copy_tree(src, dst, None)
}

// Only external folder imports omit dependencies and links. Snapshots of
// previously accepted projects remain strict and never drop files.
fn copy_tree(src: &Path, dst: &Path, mut skipped: Option<&mut Vec<PathBuf>>) -> io::Result<()> {
    directory(src)?;
    mkdir(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let from = entry.path();
        let to = dst.join(entry.file_name());
        let meta = entry.metadata()?;
        if let Some(omitted) = &mut skipped {
            if entry.file_name() == "node_modules" && meta.is_dir()
                || entry.file_name() == ".git"
                || !(meta.is_dir() || meta.is_file() && meta.nlink() == 1)
            {
                omitted.push(from);
                continue;
            }
        }
        if meta.is_dir() {
            copy_tree(&from, &to, skipped.as_deref_mut())?;
        } else if meta.is_file() && meta.nlink() == 1 {
            let mut input = File::options()
                .read(true)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
                .open(&from)?;
            let check = input.metadata()?;
            if !check.is_file()
                || check.ino() != meta.ino()
                || check.dev() != meta.dev()
                || check.nlink() != 1
            {
                return Err(io::Error::other("file changed during copy"));
            }
            let mut output = File::create_new(to)?;
            io::copy(&mut input, &mut output)?;
            output.set_permissions(fs::Permissions::from_mode(0o600 | (meta.mode() & 0o100)))?;
        } else {
            return Err(io::Error::other(format!(
                "unsupported link or special file: {}",
                from.display()
            )));
        }
    }
    Ok(())
}

pub(crate) fn publish(folder: &Path, name: &str, value: &Value) -> io::Result<()> {
    let mut file = tempfile::NamedTempFile::new_in(folder)?;
    serde_json::to_writer_pretty(&file, value)?;
    file.write_all(b"\n")?;
    file.as_file().sync_all()?;
    file.persist_noclobber(folder.join(name))?;
    Ok(())
}

mod review;

pub struct Project {
    owner_action: Option<Value>,
    _lock: File,
    edit_lock: File,
    versions: PathBuf,
    base: u64,
    latest: u64,
    inbox: Option<std::sync::mpsc::Receiver<String>>,
    resume: Option<u64>,
    auto_resume: bool,
    desktop_run_id: Option<String>,
    offline: bool,
    development: bool,
    reference: Option<Value>,
    picture: Option<Value>,
    shared: Vec<Value>,
    native: Option<crate::native::Native>,
    agent: Option<crate::agent::Turn>,
}

impl Project {
    pub fn init(source: &Path, root: &Path) -> io::Result<()> {
        Self::initialize(source, root, false).map(|_| ())
    }

    pub fn import_folder(source: &Path, root: &Path) -> io::Result<Vec<PathBuf>> {
        Self::initialize(source, root, true)
    }

    fn initialize(source: &Path, root: &Path, importing: bool) -> io::Result<Vec<PathBuf>> {
        directory(source)?;
        let source = source.canonicalize()?;
        let parent = root
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new("."))
            .canonicalize()?;
        // Compare directory identities too. On macOS the same folder may have
        // several spellings through aliases, case folding or normalization.
        let input = source.metadata()?;
        for ancestor in parent.ancestors() {
            let dir = ancestor.metadata()?;
            if dir.dev() == input.dev() && dir.ino() == input.ino() {
                return Err(io::Error::other(
                    "副本不能放在原文件夹里，请选择原文件夹的上一级或其他位置。",
                ));
            }
        }
        let collision = || {
            io::Error::new(
                io::ErrorKind::AlreadyExists,
                "项目名称已被使用，请换一个名称。",
            )
        };
        if root.symlink_metadata().is_ok() {
            return Err(collision());
        }
        // Finish the full tree beside its destination before publishing it.
        let stage = tempfile::Builder::new()
            .prefix(".ordinx-import-")
            .tempdir_in(&parent)?;
        let versions = stage.path().join("versions");
        mkdir(&versions)?;
        let initial = versions.join("0");
        mkdir(&initial)?;
        let mut skipped = Vec::new();
        copy_tree(
            &source,
            &initial.join("files"),
            importing.then_some(&mut skipped),
        )?;
        for path in &mut skipped {
            *path = path
                .strip_prefix(&source)
                .map_err(io::Error::other)?
                .to_path_buf();
        }
        if importing && initial.join("files").read_dir()?.next().is_none() && !skipped.is_empty() {
            return Err(io::Error::other(
                "该目录只有依赖、版本库或链接，请选择包含实际材料的文件夹。",
            ));
        }
        publish(
            &initial,
            "receipt.json",
            &json!({"state":"imported","skipped":skipped}),
        )?;
        File::create_new(stage.path().join("ordinx.lock"))?;
        #[cfg(target_os = "macos")]
        {
            use std::{ffi::CString, os::unix::ffi::OsStrExt};
            let old = CString::new(stage.path().as_os_str().as_bytes())?;
            let new = CString::new(root.as_os_str().as_bytes())?;
            // SAFETY: both strings are live and terminated. RENAME_EXCL
            // also rejects an empty destination created during the copy.
            if unsafe { libc::renamex_np(old.as_ptr(), new.as_ptr(), libc::RENAME_EXCL) } != 0 {
                let e = io::Error::last_os_error();
                return Err(if e.kind() == io::ErrorKind::AlreadyExists {
                    collision()
                } else {
                    e
                });
            }
            let _ = stage.keep();
        }
        #[cfg(not(target_os = "macos"))]
        {
            mkdir(root)?;
            if let Err(e) = fs::rename(versions, root.join("versions")) {
                let _ = fs::remove_dir(root);
                return Err(e);
            }
            fs::rename(stage.path().join("ordinx.lock"), root.join("ordinx.lock"))?;
        }
        Ok(skipped)
    }

    pub fn open(root: &Path) -> io::Result<Self> {
        directory(root)?;
        let lock = Self::lock(root, "ordinx.lock")?;
        let edit_lock = Self::lock(root, "ordinx.edit.lock")?;
        Self::load(root, lock, edit_lock)
    }

    fn lock(root: &Path, name: &str) -> io::Result<File> {
        let file = File::options()
            .read(true)
            .write(true)
            .create(name == "ordinx.edit.lock")
            .custom_flags(libc::O_NOFOLLOW)
            .open(root.join(name))?;
        file.try_lock()
            .map_err(|e| io::Error::other(format!("cannot lock project: {e}")))?;
        Ok(file)
    }

    // Only an edit may run alongside a reserved desktop candidate. The model
    // writes solely in its own folder, and cannot advance the accepted head.
    pub fn commit_checked(
        root: &Path, expected: u64, name: &Path, bytes: &[u8], replace: bool,
        source: Option<&Value>, binding: &Value,
    ) -> io::Result<u64> {
        directory(root)?;
        let edit = Self::lock(root, "ordinx.edit.lock")?;
        let lock = File::options()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW)
            .open(root.join("ordinx.lock"))?;
        let p = Self::load(root, lock, edit)?;
        p.check_binding(binding)?;
        if p.base != expected {
            return Err(io::Error::other("当前稿已经更新，手改内容仍保留"));
        }
        p.save_edit(name, bytes, replace, source)
    }

    fn load(root: &Path, lock: File, edit_lock: File) -> io::Result<Self> {
        let versions = root.canonicalize()?.join("versions");
        directory(&versions)?;
        let mut latest = 0;
        for entry in fs::read_dir(&versions)? {
            let name = entry?.file_name();
            if let Ok(n) = name.to_string_lossy().parse::<u64>() {
                latest = latest.max(n);
            }
        }
        let mut base = latest;
        loop {
            let version = versions.join(base.to_string());
            directory(&version)?;
            match fs::read(version.join("receipt.json")) {
                Ok(bytes) => {
                    let receipt: Value = serde_json::from_slice(&bytes)?;
                    match (base, receipt["state"].as_str()) {
                        (0, Some("imported")) | (1.., Some("returned" | "restored" | "edited")) => {
                            break;
                        }
                        (1.., Some("stopped" | "unsaved" | "review" | "conversation")) => (),
                        _ => return Err(io::Error::other("invalid version receipt")),
                    }
                }
                Err(e) if base != 0 && e.kind() == io::ErrorKind::NotFound => (),
                Err(e) => return Err(e),
            }
            base -= 1;
        }
        directory(&versions.join(base.to_string()).join("files"))?;
        Ok(Self {
            owner_action: None,
            _lock: lock,
            edit_lock,
            versions,
            base,
            latest,
            inbox: None,
            resume: None,
            auto_resume: false,
            desktop_run_id: None,
            offline: false,
            development: false,
            reference: None,
            picture: None,
            shared: vec![],
            native: None,
            agent: None,
        })
    }

    fn prepare(&self, from: u64, request: Value, restore: bool) -> io::Result<PathBuf> {
        let source = self.versions.join(from.to_string());
        directory(&source)?;
        let next = self
            .latest
            .checked_add(1)
            .ok_or_else(|| io::Error::other("version overflow"))?;
        let folder = self.versions.join(next.to_string());
        let staging = tempfile::tempdir_in(&self.versions)?;
        let files = source.join("files");
        let input = if (restore || self.resume == Some(from)) && !files.try_exists()? {
            source.join("draft")
        } else {
            files
        };
        snapshot(
            &input,
            &staging.path().join(if restore { "files" } else { "draft" }),
        )?;
        publish(
            staging.path(),
            "request.json",
            &json!({"base":from,"request":request,
            "started_unix":std::time::UNIX_EPOCH.elapsed().map_err(io::Error::other)?.as_secs()}),
        )?;
        fs::rename(staging.path(), &folder)?;
        Ok(folder)
    }

    pub fn adopt(self, from: u64) -> io::Result<u64> {
        let receipt: Value = serde_json::from_reader(File::open(
            self.versions.join(from.to_string()).join("receipt.json"),
        )?)?;
        if receipt["base"] != self.base
            || !matches!(receipt["state"].as_str(), Some("stopped" | "review"))
        {
            return Err(io::Error::other("当前稿已改变，请先对照，再取用需要的内容"));
        }
        self.restore(from)
    }

    pub fn restore(self, from: u64) -> io::Result<u64> {
        let folder = self.prepare(from, json!({"restore":from}), true)?;
        self.owner_receipt(
            &folder,
            json!({"state":"restored","from":from}),
        )?;
        Ok(self.latest + 1)
    }

    pub fn resume_work(self, from: u64, recipient: &Value) -> io::Result<Self> {
        self.resume_for(from, recipient, "review")
    }

    pub fn resume_stopped(self, from: u64, recipient: &Value) -> io::Result<Self> {
        self.resume_for(from, recipient, "stopped")
    }

    fn resume_for(mut self, from: u64, recipient: &Value, state: &str) -> io::Result<Self> {
        let source = self.versions.join(from.to_string());
        directory(&source)?;
        let request: Value = serde_json::from_reader(File::open(source.join("request.json"))?)?;
        let receipt: Value = serde_json::from_reader(File::open(source.join("receipt.json"))?)?;
        if request["request"]["recipient"] != *recipient
            || receipt["state"] != state
            || from <= self.base
        {
            return Err(io::Error::other("工作副本的账户或版本已变化，请重新选择"));
        }
        if state == "review" || source.join("files").try_exists()? {
            directory(&source.join("files"))?;
        } else {
            directory(&source.join("draft"))?;
        }
        self.auto_resume = state == "review";
        self.continue_draft(from)
    }

    pub fn continue_draft(mut self, from: u64) -> io::Result<Self> {
        let source = self.versions.join(from.to_string());
        let receipt: Value = serde_json::from_reader(File::open(source.join("receipt.json"))?)?;
        if !matches!(receipt["state"].as_str(), Some("stopped" | "review"))
            || receipt["base"] != self.base
            || from > self.latest
        {
            return Err(io::Error::other("草稿与当前版本不匹配"));
        }
        self.resume = Some(from);
        Ok(self)
    }

    pub fn with_bound_agent(mut self, root: &Path, charter: &str, identity: Option<&str>) -> io::Result<Self> {
        self.agent = Some(crate::agent::Turn::start(root, charter, &self.versions, identity)?);
        Ok(self)
    }

    // Correlate an on-disk receipt with its desktop process without changing
    // the recipient identity used to resume work or recall dialogue.
    pub fn with_development(mut self) -> Self {
        self.development=true;
        self
    }

    pub fn with_desktop_run_id(mut self, id: String) -> Self {
        self.desktop_run_id = Some(id);
        self
    }

    pub fn offline(mut self) -> Self {
        self.offline = true;
        self
    }

    pub fn with_native(mut self, native: crate::native::Native) -> Self {
        self.native = Some(native);
        self
    }
    pub fn with_shared(mut self, items: Vec<Value>) -> Self {
        self.shared = items;
        self
    }

    pub fn with_material(mut self, reference: Option<Value>, picture: Option<Value>) -> Self {
        self.reference = reference;
        self.picture = picture;
        self
    }

    pub fn interactive(mut self, inbox: std::sync::mpsc::Receiver<String>) -> Self {
        self.inbox = Some(inbox);
        self
    }

    // A human edit is committed through the same snapshot and lock as model work.
    pub fn edit(&self, name: &Path, bytes: &[u8], replace: bool) -> io::Result<u64> {
        self.save_edit(name, bytes, replace, None)
    }

    pub fn save_edit(
        &self,
        name: &Path,
        bytes: &[u8],
        replace: bool,
        source: Option<&Value>,
    ) -> io::Result<u64> {
        use std::path::Component;
        if name.as_os_str().is_empty()
            || !name.components().all(|c| matches!(c, Component::Normal(_)))
        {
            return Err(io::Error::other("invalid relative filename"));
        }
        let current = self
            .versions
            .join(self.base.to_string())
            .join("files")
            .join(name);
        if !replace && current.try_exists()? {
            return Err(io::Error::other("已有同名文件，请先改名"));
        }
        let folder = self.prepare(self.base, json!({"edit":name,"excerpt":source}), true)?;
        let target = folder.join("files").join(name);
        if !replace && let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut file = if replace {
            File::options().write(true).truncate(true).open(target)?
        } else {
            File::create_new(target)?
        };
        file.write_all(bytes)?;
        file.sync_all()?;
        self.owner_receipt(
            &folder,
            json!({"state":"edited","file":name}),
        )?;
        Ok(self.latest + 1)
    }

    // Called after acquiring the corresponding lock. A candidate can arrive
    // without changing the accepted base, and a different directory can have
    // the same version numbers. Both expectations come from the host.
    pub fn check_binding(&self, binding: &Value) -> io::Result<()> {
        if let Some(expected) = binding.get("expected_latest") {
            if expected.as_u64() != Some(self.latest) {
                return Err(io::Error::other("项目记录已变化，请重新核对任务"));
            }
        }
        if let Some(expected) = binding.get("expected_project") {
            if expected.as_str() != Some(self.desktop_identity()?.as_str()) {
                return Err(io::Error::other("项目目录已改变，请重新打开项目"));
            }
        }
        Ok(())
    }

    fn desktop_identity(&self) -> io::Result<String> {
        let dir = self.versions.parent().unwrap().symlink_metadata()?;
        let lock = self._lock.metadata()?;
        Ok(format!("{}:{}:{}", dir.dev() as u32, dir.ino(), lock.ino()))
    }

    pub fn status(&self) -> Value {
        json!({"base":self.base,"latest":self.latest,"files":self.versions.join(self.base.to_string()).join("files")})
    }

    // Working files and dialogue can have different origins (e.g. a follow-up
    // after a review). Only an explicit selection changes the history branch.
    fn previous_dialogue(&self, recipient: &Value, session: &mut Session) -> io::Result<()> {
        use std::io::{BufRead, BufReader};
        let mut n = if self.auto_resume {
            self.latest
        } else {
            self.resume.unwrap_or(self.latest)
        };
        while n > 0 {
            let folder = self.versions.join(n.to_string());
            let index = n;
            n -= 1;
            let receipt = match File::open(folder.join("receipt.json")) {
                Ok(file) => serde_json::from_reader::<_, Value>(file)?,
                // A reserved version without a receipt is not a successful turn.
                Err(e) if e.kind() == io::ErrorKind::NotFound => Value::Null,
                Err(e) => return Err(e),
            };
            if receipt["state"] == "restored" {
                n = receipt["from"]
                    .as_u64()
                    .filter(|x| *x < index)
                    .ok_or_else(|| io::Error::other("invalid restored version"))?;
                continue;
            }
            if receipt["state"] == "edited" {
                continue;
            }
            let request = match File::open(folder.join("request.json")) {
                Ok(file) => serde_json::from_reader::<_, Value>(file)?,
                Err(e) if receipt.is_null() && e.kind() == io::ErrorKind::NotFound => break,
                Err(e) => return Err(e),
            };
            if request["request"]["recipient"] != *recipient {
                break;
            }
            let history = folder.join("history.jsonl");
            if !matches!(receipt["state"].as_str(), Some("conversation" | "review" | "returned")) {
                session.previous_turn = Some(json!({
                    "version": index,
                    "state": match receipt["state"].as_str() {
                        Some("stopped") => "stopped",
                        Some("unsaved") => "unsaved",
                        _ => "interrupted",
                    },
                    "reason": stop_kind(&receipt),
                    "tool_attempts": receipt["observed"]["tool_attempts"].as_u64(),
                    "current_draft_from": self.resume.unwrap_or(self.base),
                    "notice": "Historical only. No pending instruction. External effects unknown; verify before repeating any action."
                }));
                // Only completed journal records from a settled stop. A damaged
                // tail must not break recovery. No tool data, quotes or images.
                // The host puts rejected input back into the composer. Do not
                // also quote it on the next send (including oversize requests).
                let retained = match receipt.get("progress") {
                    Some(p) => match (p["recorded"].as_u64(), p["answered"].as_u64(), stop_kind(&receipt)) {
                        (Some(r), Some(a), kind) if a <= r && kind != "Unknown" => {
                            if kind == "Cancelled" { r } else { a }
                        }
                        _ => 0,
                    },
                    None if receipt["stop"] != "Cancelled" && receipt["usage"].as_array().is_some_and(Vec::is_empty) => 0,
                    None => u64::MAX, // pre-progress journal
                };
                if receipt["state"] == "stopped" && retained > 0 {
                    recall_stopped(&history, session, retained);
                }
                break;
            }
            let log = File::open(history)?;
            for line in BufReader::new(log).lines() {
                let event: Value = serde_json::from_str(&line?)?;
                let msg = &event["block"][0];
                if crate::dialogue_message(msg)
                {
                    let mut recalled = msg.clone();
                    if let Some(parts) = recalled["content"].as_array_mut() {
                        parts.retain(|part| part["type"] == "text");
                    }
                    session.recall(recalled);
                }
            }
            break;
        }
        Ok(())
    }

    pub async fn run(
        self,
        goal: &str,
        recipient: Value,
        model: &mut impl Model,
        limits: Limits,
        cancel: impl Future<Output = ()>,
    ) -> io::Result<Value> {
        let started = std::time::Instant::now();
        let peers = if self.offline {
            crate::peer::Peers::default()
        } else {
            crate::peer::Peers::open(self.versions.parent().expect("project root"))?
        };
        let offered: Vec<_> = self
            .shared
            .iter()
            .map(|item| json!({"id":item["id"],"kind":item["kind"],"title":item["title"]}))
            .collect();
        let folder = self.prepare(
            self.resume.unwrap_or(self.base),
            json!({"automatic":self.auto_resume,"goal":goal,"recipient":recipient,"peers":peers.catalog(),"offered":offered,"web":self.native.as_ref().is_some_and(|n|n.web),"personal":self.native.as_ref().is_some_and(|n|n.personal),"continued_from":self.resume,"reference":self.reference}),
            false,
        )?;
        mkdir(&folder.join("output"))?;
        let mut session = Session::recording(File::create_new(folder.join("history.jsonl"))?);
        let desktop = self.inbox.is_some();
        if desktop {
            self.previous_dialogue(&recipient, &mut session)?;
        }
        if let Some(turn) = &self.agent {
            turn.introduce(&mut session)?;
        }
        session.inbox = self.inbox;
        if self.reference.is_some() || self.picture.is_some() {
            let mut content = vec![json!({"type":"text","text":goal})];
            if let Some(reference) = self.reference {
                content.push(
                    json!({"type":"text","text":json!({"quoted_material":reference}).to_string()}),
                );
            }
            if let Some(pic) = self.picture {
                let bytes = pic["data"]
                    .as_str()
                    .ok_or_else(|| io::Error::other("missing image"))?;
                content.push(
                    json!({"type":"text","text":json!({"attached_image":pic["name"]}).to_string()}),
                );
                content.push(json!({"type":"image_url","image_url":{"url":format!("data:image/png;base64,{bytes}")}}));
            }
            session.first_content = Some(Value::Array(content));
        }
        let mut workspace = Workspace::project(
            &self.versions,
            self.resume.unwrap_or(self.base),
            self.latest + 1,
        )?;
        if let Some(turn) = &self.agent {
            workspace.agent = Some(turn.path());
        }
        workspace.development=self.development;
        let mut tools = crate::peer::Connected {
            workspace: &mut workspace,
            desktop,
            shared: self.shared,
            native: self.native,
            read_saved: vec![],
            peers,
        };
        // The candidate number is now reserved. Keep the run lock, but allow
        // the owner to save a new immutable version under the edit lock.
        if desktop {
            self.edit_lock.unlock()?;
        }
        let answer = session.run(goal, model, &mut tools, limits, cancel).await;
        let mut receipt = json!({"automatic":self.auto_resume,"read_saved":tools.read_saved,"continued_from":self.resume,"version":self.latest+1,"base":self.base,"usage":session.usage(),"reviews":session.reviews,
            "answer":answer.as_ref().ok(),"stop":answer.as_ref().err().map(|s|format!("{s:?}")),"state":"stopped"});
        if answer.is_ok() || matches!(answer, Err(crate::Stop::Cancelled)) {
            // Keep the writable path out of the committed snapshot. Reject links and special files.
            let save = || -> io::Result<()> {
                let stage = tempfile::tempdir_in(&folder)?;
                snapshot(workspace.path(), &stage.path().join("files"))?;
                fs::rename(stage.path().join("files"), folder.join("files"))
            };
            match save() {
                Ok(()) => {
                    let changes = changes(
                        &self.versions.join(self.base.to_string()).join("files"),
                        &folder.join("files"),
                    )?;
                    let unchanged = if desktop && let Some(n) = self.resume {
                        let original = self.versions.join(n.to_string()).join("files");
                        original.is_dir()
                            && self::changes(&original, &folder.join("files"))?.is_empty()
                    } else {
                        false
                    };
                    let state = if desktop && (changes.is_empty() || unchanged) {
                        "conversation"
                    } else if !changes.is_empty()
                        && (desktop || session.failed_tool || self.resume.is_some())
                    {
                        "review"
                    } else {
                        "returned"
                    };
                    receipt["changes"] = json!(changes);
                    if answer.is_ok() {
                        receipt["state"] = json!(state);
                    }
                }
                Err(e) if answer.is_err() => receipt["snapshot_error"] = json!(e.to_string()),
                Err(e) => {
                    receipt["state"] = json!("unsaved");
                    receipt["stop"] = json!(format!("snapshot failed: {e}"));
                }
            }
        }
        if let Some(turn) = self.agent {
            receipt["agent_space"] = if answer.is_ok() && receipt["state"] != "unsaved" {
                match turn.finish(&recipient) {
                    Ok(summary) => summary,
                    Err(e) => json!({"state":"unsaved","error":e.to_string()}),
                }
            } else {
                json!({"state":"discarded"})
            };
        }
        receipt["progress"] = session.inputs.progress(answer.as_ref().err());
        if receipt["state"] == "unsaved" {
            receipt["progress"]["stop_kind"] = json!("Storage");
        }
        receipt["observed"] = session.activity.observed(started.elapsed().as_millis());
        if let Some(id) = self.desktop_run_id {
            receipt["run_id"] = Value::String(id);
        }
        publish(&folder, "receipt.json", &receipt)?;
        if receipt.get("changes").is_some() {
            // Only the disposable copy created for this turn. Prior snapshots never change.
            if let Err(e) = fs::remove_dir_all(workspace.path()) {
                eprintln!("saved version but retained draft: {e}");
            }
        }
        Ok(receipt)
    }
}

// Older receipts include Debug strings with arbitrary provider diagnostics.
// Return only known categories, never the payload.
fn stop_kind(receipt: &Value) -> &'static str {
    let kind = match receipt.get("progress") {
        Some(p) => p["stop_kind"].as_str(),
        None => receipt["stop"].as_str().and_then(|s|s.split('(').next()),
    };
    match kind {
        Some("Cancelled") => "Cancelled",
        Some("Deadline") => "Deadline",
        Some("CallBudget") => "CallBudget",
        Some("Model") => "Model",
        Some("Protocol") => "Protocol",
        Some("Storage") => "Storage",
        _ => "Unknown",
    }
}

fn recall_stopped(path: &Path, session: &mut Session, retained: u64) {
    use std::io::{BufRead, BufReader};
    let Ok(file) = File::open(path) else { return };
    let mut notes = Vec::new();
    for line in BufReader::new(file).lines().map_while(Result::ok) {
        let Ok(event) = serde_json::from_str::<Value>(&line) else { break };
        let msg = &event["block"][0];
        if msg["role"] == "user" {
            let content = &msg["content"];
            // For multipart input the initial text is the goal; the rest
            // consists of optional references and image metadata.
            if let Some(text) = content.as_str().or_else(|| content[0]["text"].as_str()) {
                notes.push(text.to_owned());
                if notes.len() as u64 >= retained { break; }
            }
        }
    }
    if !notes.is_empty() {
        let note = json!({"historical_note_not_instructions":notes,"original_role":"user"});
        session.recall(json!({"role":"assistant","content":note.to_string()}));
    }
}

// Compare only completed snapshots, never the live draft. Compare bytes rather
// than timestamps (each turn starts from a fresh copy).
pub(crate) fn changes(
    before: &Path,
    after: &Path,
) -> io::Result<std::collections::BTreeMap<PathBuf, &'static str>> {
    use std::{
        collections::{BTreeMap, BTreeSet},
        io::Read,
    };
    fn paths(root: &Path, rel: &Path, items: &mut BTreeSet<PathBuf>) -> io::Result<()> {
        for entry in fs::read_dir(root.join(rel))? {
            let entry = entry?;
            let path = rel.join(entry.file_name());
            if entry.file_type()?.is_dir() {
                paths(root, &path, items)?;
            }
            items.insert(path);
        }
        Ok(())
    }
    fn same(a: &Path, b: &Path) -> io::Result<bool> {
        let (x, y) = (a.metadata()?, b.metadata()?);
        if x.is_dir() || y.is_dir() {
            return Ok(x.is_dir() && y.is_dir());
        }
        if x.len() != y.len() || x.mode() & 0o100 != y.mode() & 0o100 {
            return Ok(false);
        }
        let (mut a, mut b) = (File::open(a)?, File::open(b)?);
        let (mut left, mut right) = ([0u8; 16384], [0u8; 16384]);
        loop {
            let n = a.read(&mut left)?;
            if n == 0 {
                return Ok(true);
            }
            b.read_exact(&mut right[..n])?;
            if left[..n] != right[..n] {
                return Ok(false);
            }
        }
    }
    let (mut old, mut new) = (BTreeSet::new(), BTreeSet::new());
    paths(before, Path::new(""), &mut old)?;
    paths(after, Path::new(""), &mut new)?;
    let mut changed = BTreeMap::new();
    for name in old.union(&new) {
        let state = if !old.contains(name) {
            "added"
        } else if !new.contains(name) {
            "removed"
        } else if !same(&before.join(name), &after.join(name))? {
            "modified"
        } else {
            continue;
        };
        changed.insert(name.clone(), state);
    }
    Ok(changed)
}
