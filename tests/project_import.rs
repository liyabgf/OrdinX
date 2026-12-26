use ordinx::Project;
use std::{fs, os::unix::fs::symlink};

#[test]
fn import_project_with_dependencies_and_existing_destination() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path();
    let source = root.join("StoryOS");
    fs::create_dir_all(source.join("node_modules/.bin")).unwrap();
    fs::create_dir_all(source.join(".git")).unwrap();
    fs::create_dir_all(source.join("src")).unwrap();
    fs::write(source.join("src/index.html"), "hello").unwrap();
    fs::write(source.join("package-lock.json"), "{}").unwrap();
    symlink(
        "../typescript/bin/tsserver",
        source.join("node_modules/.bin/tsserver"),
    )
    .unwrap();
    symlink(root, source.join("outside")).unwrap();
    let prev = root.join("StoryOS · OrdinX");
    fs::create_dir(&prev).unwrap();
    assert!(Project::import_folder(&source, &prev).is_err());
    assert_eq!(fs::read_dir(&prev).unwrap().count(), 0);
    fs::write(prev.join("keep"), "original").unwrap();
    assert!(Project::init(&source, &prev).is_err());
    assert_eq!(fs::read_to_string(prev.join("keep")).unwrap(), "original");
    let dest = root.join("StoryOS · OrdinX 2");
    assert!(Project::init(&source, &dest).is_err());
    assert!(!dest.exists());
    let mut omitted = Project::import_folder(&source, &dest).unwrap();
    omitted.sort();
    assert_eq!(
        omitted,
        [".git", "node_modules", "outside"].map(std::path::PathBuf::from)
    );
    let files = dest.join("versions/0/files");
    assert_eq!(
        fs::read_to_string(files.join("src/index.html")).unwrap(),
        "hello"
    );
    assert!(files.join("package-lock.json").exists());
    for path in &omitted {
        assert!(!files.join(path).exists());
    }
    assert!(source.join("node_modules/.bin/tsserver").is_symlink());
    assert_eq!(Project::open(&dest).unwrap().status()["base"], 0);
}

#[test]
fn no_empty_project_after_refusal() {
    let temp = tempfile::tempdir().unwrap();
    let source = temp.path().join("src");
    let dest = temp.path().join("copy");
    fs::create_dir_all(source.join("node_modules")).unwrap();
    assert!(Project::import_folder(&source, &dest).is_err());
    assert!(!dest.exists());
    assert!(Project::import_folder(&source, &source.join("recursive")).is_err());
    assert!(!source.join("recursive").exists());
    assert_eq!(fs::read_dir(temp.path()).unwrap().count(), 1);
}

#[test]
fn project_binding_rejects_replacement_and_unseen_candidate() {
    use serde_json::json;
    use std::{os::unix::fs::MetadataExt, path::Path};
    let tmp = tempfile::tempdir().unwrap();
    let source = tmp.path().join("input");
    let root = tmp.path().join("project");
    fs::create_dir(&source).unwrap();
    Project::init(&source, &root).unwrap();
    let dir = root.metadata().unwrap();
    let lock = root.join("ordinx.lock").metadata().unwrap();
    let id = format!("{}:{}:{}", dir.dev() as u32, dir.ino(), lock.ino());
    let binding = json!({"expected_project":id,"expected_latest":0});
    let commit = || Project::commit_checked(&root, 0, Path::new("file"), b"new", false, None, &binding);
    Project::open(&root).unwrap().check_binding(&binding).unwrap();
    let original = tmp.path().join("original");
    fs::rename(&root, &original).unwrap();
    Project::init(&source, &root).unwrap();
    assert!(commit().is_err());
    assert!(!root.join("versions/1").exists());
    fs::rename(&root, tmp.path().join("replacement")).unwrap();
    fs::rename(original, &root).unwrap();
    fs::create_dir(root.join("versions/1")).unwrap();
    fs::write(root.join("versions/1/receipt.json"), br#"{"state":"conversation"}"#).unwrap();
    assert_eq!(Project::open(&root).unwrap().status()["base"], 0);
    assert!(commit().is_err());
    assert!(!root.join("versions/2").exists());
    fs::remove_dir_all(root.join("versions/1")).unwrap();
    assert_eq!(commit().unwrap(), 1);
}
