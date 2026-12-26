// Only this explicit tool accepts the expanded build profile. Ordinary shell
// commands and their descendants always retain workspace.sb.
impl Workspace {
    async fn verify_local(&mut self, args:Value)->io::Result<Value>{
        use std::os::unix::fs::{MetadataExt,OpenOptionsExt};
        let command=args["command"].as_str().filter(|s|!s.trim().is_empty())
            .ok_or_else(||io::Error::other("missing command"))?;
        let dev=Path::new("/Library/Developer/CommandLineTools");
        let kit=std::env::var_os("ORDINX_DEV_KIT").map(PathBuf::from)
            .ok_or_else(||io::Error::other("请先配置本机开发工具"))?.canonicalize()?;
        let stage=tempfile::tempdir()?;
        let lab=stage.path().canonicalize()?;
        let work=lab.join("work");
        let source=self.path().canonicalize()?;
        if source!=self.root || source.starts_with(&lab) || lab.starts_with(&source) {
            return Err(io::Error::other("工作目录已改变"));
        }
        crate::project::snapshot(&source,&work)?;
        for name in ["home","tmp","storage","cargo","modules"] {crate::project::mkdir(&lab.join(name))?;}
        // Copy only the dependency registry, never Cargo credentials or settings.
        if kit.join("registry").is_dir() {
            crate::project::snapshot(&kit.join("registry"),&lab.join("cargo/registry"))?;
        }
        let mut cmd=Command::new("/usr/bin/sandbox-exec");
        cmd.env_clear();
        let mut profile=include_str!("development.sb").to_string();
        for (tag,path) in [("KIT",&kit),("LAB",&lab)] {
            cmd.arg("-D").arg(format!("{tag}={}",path.display()));
            for (n,parent) in path.ancestors().skip(1).enumerate(){
                let key=format!("{tag}{n}");
                cmd.arg("-D").arg(format!("{key}={}",parent.display()));
                profile.push_str(&format!("\n(allow file-read-metadata (literal (param \"{key}\")))"));
            }
        }
        let file=tempfile::tempfile()?;
        let mut child=cmd
            .env("HOME",lab.join("home")).env("CFFIXED_USER_HOME",lab.join("home"))
            .env("TMPDIR",format!("{}/tmp/",lab.display()))
            .env("ORDINX_TEST_STORAGE",lab.join("storage"))
            .env("CARGO_HOME",lab.join("cargo")).env("CARGO_NET_OFFLINE","true")
            .env("SWIFT_MODULECACHE_PATH",lab.join("modules"))
            .env("CLANG_MODULE_CACHE_PATH",lab.join("modules"))
            .env("SDKROOT",dev.join("SDKs/MacOSX.sdk")).env("DEVELOPER_DIR",dev)
            .env("PYTHONNOUSERSITE","1").env("PYTHONDONTWRITEBYTECODE","1")
            .env("PATH",format!("{}/bin:{}/usr/bin:{}/Versions/Current/bin:/usr/bin:/bin",kit.display(),dev.display(),PYTHON_FRAMEWORK))
            .args(["-p",&profile,"/bin/bash","--noprofile","--norc","-c",command])
            .current_dir(&work).process_group(0).kill_on_drop(true).stdin(Stdio::null())
            .stdout(file.try_clone()?).stderr(file.try_clone()?).spawn()?;
        let group=ProcessGroup(child.id().ok_or_else(||io::Error::other("no process"))? as i32);
        let status=tokio::time::timeout(Duration::from_secs(300),child.wait()).await.ok().transpose()?;
        drop(group);
        if status.is_none(){child.wait().await?;}
        let mut result=self.record_output(file,status)?;
        if result["success"]==true && let Some(name)=args["artifact"].as_str(){
            let path=Path::new(name);
            if path.components().count()!=1 || !matches!(path.components().next(),Some(std::path::Component::Normal(_))){
                return Err(io::Error::other("artifact must be a single top-level filename"));
            }
            let mut input=File::options().read(true).custom_flags(libc::O_NOFOLLOW|libc::O_NONBLOCK).open(work.join(name))?;
            let meta=input.metadata()?;
            if !meta.is_file() || meta.nlink()!=1 || meta.len()>128*1024*1024 {
                return Err(io::Error::other("expected ordinary file up to 128 MiB"));
            }
            let mut output=tempfile::Builder::new().prefix("Verified-").suffix(&format!("-{name}")).tempfile_in(&source)?;
            io::copy(&mut input,&mut output)?;
            let (_,saved)=output.keep()?;
            result["artifact"]=json!(saved.file_name().and_then(|n|n.to_str()));
        }
        Ok(result)
    }
}
