//! Local review of immutable snapshots. Stamps detect ordinary external file
//! replacement; they are not authentication or protection against hostile disk access.
use super::*;
use std::hash::{DefaultHasher, Hash, Hasher};

fn stamp(root: &Path) -> io::Result<String> {
    fn walk(
        root: &Path,
        depth: usize,
        left: &mut usize,
        hash: &mut DefaultHasher,
    ) -> io::Result<()> {
        directory(root)?;
        if depth > 96 {
            return Err(io::Error::other("too deep"));
        }
        let mut entries = Vec::new();
        for item in fs::read_dir(root)? {
            *left = left
                .checked_sub(1)
                .ok_or_else(|| io::Error::other("too many entries"))?;
            entries.push(item?.path());
        }
        entries.sort();
        for path in entries {
            let m = path.symlink_metadata()?;
            if path.to_str().is_none() || !(m.is_dir() || m.is_file() && m.nlink() == 1) {
                return Err(io::Error::other("unsupported entry"));
            }
            (
                path.as_os_str(),
                m.mode(),
                m.dev(),
                m.ino(),
                m.len(),
                m.ctime(),
                m.ctime_nsec(),
                m.mtime(),
                m.mtime_nsec(),
            )
                .hash(hash);
            if m.is_dir() {
                walk(&path, depth + 1, left, hash)?;
            }
        }
        Ok(())
    }
    let mut h = DefaultHasher::new();
    walk(root, 0, &mut 20000, &mut h)?;
    Ok(format!("{:016x}", h.finish()))
}
impl Project {
    fn reviewed_files(&self, n: u64) -> io::Result<PathBuf> {
        let dir = self.versions.join(n.to_string());
        directory(&dir)?;
        let files = dir.join("files");
        directory(&files)?;
        Ok(files)
    }
    pub fn review(&self, n: u64) -> io::Result<Value> {
        let a = self.reviewed_files(self.base)?;
        let b = self.reviewed_files(n)?;
        let tags = [stamp(&a)?, stamp(&b)?];
        let diff = changes(&a, &b)?;
        if tags != [stamp(&a)?, stamp(&b)?] {
            return Err(io::Error::other("snapshot changed"));
        }
        let rows: Vec<_> = diff
            .into_iter()
            .map(|(name, state)| json!([name, state]))
            .collect();
        Ok(json!({"rows":rows,"tags":tags}))
    }
    pub fn reviewed_commit(mut self, data: &Value) -> io::Result<u64> {
        let bad = || io::Error::other("请重新核对版本");
        let id = data["action_id"]
            .as_str()
            .filter(|s| s.len() == 36)
            .ok_or_else(bad)?;
        let op = data["op"].as_str().ok_or_else(bad)?;
        self.owner_action = Some(json!({"id":id,"op":op,"base":self.base}));
        let base = self.reviewed_files(self.base)?;
        if op == "edit" {
            let name = Path::new(data["name"].as_str().ok_or_else(bad)?);
            let text = data["text"].as_str().ok_or_else(bad)?;
            let old = data["original"].as_str().ok_or_else(bad)?;
            if !name
                .components()
                .all(|c| matches!(c, std::path::Component::Normal(_)))
                || text.len() > 256 * 1024
                || old.len() > 256 * 1024
                || old == text
            {
                return Err(bad());
            }
            let mut path = base;
            for component in name.components() {
                directory(&path)?;
                path.push(component);
            }
            let m = path.symlink_metadata()?;
            if !m.is_file()
                || m.nlink() != 1
                || m.len() != old.len() as u64
                || fs::read(path)? != old.as_bytes()
            {
                return Err(bad());
            }
            return self.edit(name, text.as_bytes(), true);
        }
        let n = data["from"].as_u64().ok_or_else(bad)?;
        let b = self.reviewed_files(n)?;
        if data["tags"] != json!([stamp(&base)?, stamp(&b)?]) {
            return Err(bad());
        }
        match op {
            "adopt" if n > self.base => self.adopt(n),
            "restore" if n < self.base => self.restore(n),
            _ => Err(bad()),
        }
    }
    pub(super) fn owner_receipt(&self, folder: &Path, mut receipt: Value) -> io::Result<()> {
        if let Some(action) = &self.owner_action {
            receipt["owner_action"] = action.clone();
        }
        publish(folder, "receipt.json", &receipt)
    }
}
