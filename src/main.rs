mod desktop;
use ordinx::peer::{self, Endpoint};
use ordinx::{Limits, Project, Session, Workspace, local::LocalModel};
use serde_json::json;
use std::time::Duration;

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), String> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if let [cmd, root] = args.as_slice()
        && cmd == "desktop"
    {
        return desktop::serve(root.as_ref()).await;
    }
    let open = |path: &String| Project::open(path.as_ref()).map_err(|e| e.to_string());
    const USAGE: &str = "usage: ox init SOURCE PROJECT | status PROJECT | restore PROJECT N | [run PROJECT] PORT MODEL SECONDS GOAL";
    let (project, port, name, seconds, goal) = match args.as_slice() {
        [op, root, rest @ ..] if matches!(op.as_str(), "link" | "unlink" | "peers") => {
            let root = std::path::Path::new(root);
            const LINKS: &str = "usage: ox link PROJECT NAME (mcp PORT | agent PORT MODEL) | unlink PROJECT NAME | peers PROJECT";
            let port = |value: &String| value.parse().map_err(|_| "invalid port");
            match (op.as_str(), rest) {
                ("link", [alias, kind, value]) if kind == "mcp" => {
                    peer::link(root, alias, Endpoint::Mcp { port: port(value)? })
                }
                ("link", [alias, kind, value, model])
                    if kind == "agent" && !model.trim().is_empty() =>
                {
                    let agent = Endpoint::Agent {
                        port: port(value)?,
                        model: model.clone(),
                    };
                    peer::link(root, alias, agent)
                }
                ("unlink", [alias]) => peer::unlink(root, alias),
                ("peers", []) => Ok(()),
                _ => return Err(LINKS.into()),
            }
            .map_err(|e| e.to_string())?;
            println!("{}", peer::list(root).map_err(|e| e.to_string())?);
            return Ok(());
        }
        [op, source, root] if op == "import" => {
            let skipped = Project::import_folder(source.as_ref(), root.as_ref())
                .map_err(|e| e.to_string())?;
            println!("{}", json!({"skipped":skipped}));
            return Ok(());
        }
        [op, source, root] if op == "init" => {
            Project::init(source.as_ref(), root.as_ref()).map_err(|e| e.to_string())?;
            println!("{}", open(root)?.status());
            return Ok(());
        }
        [op, root] if op == "status" => {
            println!("{}", open(root)?.status());
            return Ok(());
        }
        [op, root, n] if op == "restore" => {
            let version = open(root)?
                .restore(n.parse().map_err(|_| "invalid version")?)
                .map_err(|e| e.to_string())?;
            println!("{}", json!({"version":version,"from":n}));
            return Ok(());
        }
        [op, root, port, name, seconds, goal] if op == "run" => {
            (Some(open(root)?), port, name, seconds, goal)
        }
        [port, name, seconds, goal] => (None, port, name, seconds, goal),
        _ => return Err(USAGE.into()),
    };
    let mut model = LocalModel::new(port.parse().map_err(|_| "invalid port")?, name.clone())
        .map_err(|e| e.to_string())?;
    let limits = Limits {
        duration: Some(Duration::from_secs(
            seconds.parse().map_err(|_| "invalid time limit")?,
        )),
        calls: None,
    };
    let cancel = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    if let Some(project) = project {
        let receipt = project
            .run(
                goal,
                json!({"model":name,"port":port}),
                &mut model,
                limits,
                cancel,
            )
            .await
            .map_err(|e| e.to_string())?;
        println!("{receipt}");
        if receipt["state"] == "review" {
            return Err(
                "tool failure with changes: inspect the saved version before restoring".into(),
            );
        }
        return if receipt["state"] == "returned" {
            Ok(())
        } else {
            Err(receipt["stop"].as_str().unwrap_or("project stopped").into())
        };
    }
    let mut workspace = Workspace::new().map_err(|e| e.to_string())?;
    let mut session = Session::default();
    let answer = session
        .run(goal, &mut model, &mut workspace, limits, cancel)
        .await;
    println!(
        "{}",
        serde_json::json!({"history":session.history(),"usage":session.usage(),"answer":answer.as_ref().ok(),"stop":answer.as_ref().err().map(|s|format!("{s:?}"))})
    );
    answer.map(|_| ()).map_err(|s| format!("{s:?}"))
}
