#![cfg(target_os = "macos")]
use ordinx::{Tools, Workspace};
use serde_json::json;
use std::{fs, time::Duration};
#[tokio::test]
async fn private_working_copy_and_real_files() {
    let peer = tempfile::tempdir().unwrap();
    let path = peer.path().canonicalize().unwrap().join("other");
    fs::write(&path, "OUTSIDE").unwrap();
    let mut w = Workspace::new().unwrap();
    let denied = w
        .run(
            "shell",
            json!({"command":format!("cat '{}' || echo read-denied; echo nope > '{}' || echo write-denied",path.display(),path.display())}),
        )
        .await
        .unwrap();
    let log = denied["text"].as_str().unwrap();
    assert!(log.contains("read-denied") && log.contains("write-denied"), "{denied}");
    assert!(!denied["text"].as_str().unwrap().contains("OUTSIDE"));
    assert_eq!(fs::read_to_string(&path).unwrap(), "OUTSIDE");
    let result=w.run("shell",json!({"command":"printf 'echo $((6 * 7))\\n' > compute.sh && bash compute.sh > result && cat result"})).await.unwrap();
    assert_eq!(result["exit"], 0);
    assert_eq!(fs::read_to_string(w.path().join("result")).unwrap(), "42\n");
    let folder = w.path().to_owned();
    drop(w);
    assert!(!folder.exists());
}
#[tokio::test]
async fn long_output_is_recoverable_with_no_split_character() {
    let mut w = Workspace::new().unwrap();
    let text = "中".repeat(6100);
    fs::write(w.path().join("long.txt"), &text).unwrap();
    let page = w
        .run("shell", json!({"command":"cat long.txt"}))
        .await
        .unwrap();
    assert_eq!(page["success"], true, "{page}");
    assert!(page["next"].is_number());
    let tail = w
        .run(
            "shell",
            json!({"output":page["output"],"offset":page["next"]}),
        )
        .await
        .unwrap();
    assert!(tail["next"].is_null());
    assert_eq!(
        format!(
            "{}{}",
            page["text"].as_str().unwrap(),
            tail["text"].as_str().unwrap()
        ),
        text
    );
}
#[tokio::test]
async fn timeout_and_cancellation_stop_delayed_write() {
    let mut w = Workspace::new().unwrap();
    let result = w
        .run(
            "shell",
            json!({"command":"echo start > timed; sleep 1; echo done > late","timeout_ms":300}),
        )
        .await
        .unwrap();
    assert_eq!(result["timed_out"], true, "{result}");
    let interrupted = tokio::time::timeout(
        Duration::from_millis(300),
        w.run(
            "shell",
            json!({"command":"(echo start > cancelled; sleep 1; echo done > later) & wait"}),
        ),
    )
    .await;
    assert!(interrupted.is_err());
    tokio::time::sleep(Duration::from_millis(1150)).await;
    for file in ["timed", "cancelled"] {
        assert_eq!(fs::read_to_string(w.path().join(file)).unwrap(), "start\n");
    }
    for file in ["late", "later"] {
        assert!(!w.path().join(file).exists());
    }
}

#[tokio::test]
async fn shell_cannot_connect_to_local_fixture() {
    use std::net::TcpListener;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    // Positive control: the same binary and loopback endpoint work outside Workspace.
    let address = listener.local_addr().unwrap();
    let args = format!("-vz -G 1 127.0.0.1 {}", address.port());
    let control = std::process::Command::new("/usr/bin/nc")
        .args(args.split_whitespace()).output().unwrap();
    assert!(control.status.success(), "{control:?}");
    listener.set_nonblocking(true).unwrap();
    drop(listener.accept().unwrap());
    let mut w = Workspace::new().unwrap();
    let r = w
        .run(
            "shell",
            json!({"command":format!("LC_ALL=C /usr/bin/nc {args}"),"timeout_ms":2000}),
        )
        .await
        .unwrap();
    assert_eq!(r["success"], false);
    assert_eq!(r["exit"], 1, "nc must run and report denial: {r}");
    let text = r["text"].as_str().unwrap();
    assert!(text.contains("nc:") && text.contains("Operation not permitted"), "{r}");
    assert_eq!(
        listener.accept().unwrap_err().kind(),
        std::io::ErrorKind::WouldBlock
    );
}

#[tokio::test]
async fn shell_runs_sh_without_launcher_diagnostics() {
    let mut w = Workspace::new().unwrap();
    let result = w
        .run("shell", json!({"command":"sh -c 'printf ok'"}))
        .await
        .unwrap();
    assert_eq!(result["success"], true, "{result}");
    assert_eq!(result["text"], "ok");
}
