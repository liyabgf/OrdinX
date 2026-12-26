# Developer guide · trace a turn, then change a panel

[中文](developer.zh-CN.md) · [Build prerequisites](../README.md) · [User walkthrough](guide.md)

Run from the checkout containing `Cargo.lock` and `ox`, in a disposable macOS account. The walkthrough targets this source candidate, not a stable extension API.

## Choose the evidence you need

After fetching dependencies as described in the README, run each command separately. No model account is required for these checks.

| Command | What to check | Not established |
|---|---|---|
| `sh tools/check-build` | Current OS, tools and locked offline metadata | Successful compilation |
| `sh ox test --test loop` | Synthetic model and counter tool in [loop.rs](../tests/loop.rs); look for a passing test summary | Real shell isolation or provider behavior |
| `sh ox demo` | Synthetic model, real shell, temporary CSV, independent readback of `436` and original unchanged | Desktop integration |
| `sh ox test` | Broader Rust suite; inspect failures individually | Swift UI or complete release acceptance |
| `sh desktop/build` | Successful exit and a newly built `OrdinX.app` | Notarization, installation or cold-start recovery |

In [demo.rs](../examples/demo.rs), the first lookup of the absent `budget.txt` **should fail with exit 1**. The fixture then discovers `data.csv` and sums 320 + 87 + 29. Exit 71 with `sandbox_apply: Operation not permitted` instead means the sandbox could not start; a subsequent fixture panic is not a CSV diagnosis. Stop there and retry on an independent Mac that permits sandbox execution. Do not remove isolation or count an execution denial as a passing isolation test.

The [wrapper](../ox) uses `.local/target`; the [app build](../desktop/build) uses a deployment-specific target and bundles the Rust binary as `ox-core`. Rebuilding tests does not refresh an existing app. Record OS, architecture, tool versions, revision, command, exit status and first relevant error. Redact paths, prompts, account IDs and credentials.

## Follow one request

1. **Launch and routing.** [Host.swift](../desktop/Host.swift) sets up OX and chooses normal, deferred or paused startup. [ProjectWire.swift](../desktop/ProjectWire.swift) and [client](../desktop/client) connect project views to the host. A rendered button is not authority to act. [ProjectRoutes.swift](../desktop/ProjectRoutes.swift) resolves issued choices and checks the location again.
2. **Start a turn.** [AgentTurn.swift](../desktop/AgentTurn.swift) selects a direct run directory or project root and starts the core. [Continuity.swift](../desktop/Continuity.swift) initializes an empty project for a new ordinary chat. [Core.swift](../desktop/Core.swift) handles provider requests; [ModelKeys.swift](../desktop/ModelKeys.swift) manages local keys outside project snapshots. Never put a key in a fixture or tool argument.
3. **Run the loop.** In [lib.rs](../src/lib.rs), `Model` returns replies, `Tools` supplies schemas and executes calls, and `Session` keeps context. Keep one session in one approved scope. Trace the duplicate-ID and cancellation tests before changing dispatch. Missing final text is not evidence that no tool ran.
4. **Check the result.** [project.rs](../src/project.rs) records numbered snapshots. For an ordinary desktop proposal distinguish latest number, candidate and current base. Inspect `versions/N/files/` and `receipt.json` in that version when present. A `draft/` alone does not prove completion. Do not patch store files by hand. [ProjectBrowser.swift](../desktop/ProjectBrowser.swift) checks eligibility; [ProjectReview.swift](../desktop/ProjectReview.swift) presents confirmation. Direct recovery uses [Recovery.swift](../desktop/Recovery.swift), not project adoption.

## First change without rebuilding

Ask the agent in direct chat to use these `display` arguments in an unused slot. This is a tool payload, not a shell command. The [tool description](../src/native.rs) and [Swift validator](../desktop/PanelWire.swift) are the references.

```json
{"op":"panel_show","slot":"rain","input":{"title":"Writing today","body":[{"type":"picker","id":"style","text":"Sentence length","options":["Short","Long"]}],"values":{"style":"Short"}}}
```

Select `Long`, then ask for `panel_read` on `rain`. Expect `style` to be `Long`. To rename it, use `panel_show` with the same slot, the fresh revision `id` at the top level and only `{"title":"Rainy day"}` as `input`. Read again: the choice should survive. Re-read after any conflict. Values are strings; field IDs must be unique. A picker accepts one of its exact options. Keep secrets out of both labels and values.

Use a fresh ID for each operation on an existing slot. `panel_close` parks, `panel_focus` reopens, `panel_restart` restarts that slot and `panel_delete` forgets the runtime slot. None is a request to erase conversation history. Shared templates are separate: save only by request after reviewing static text and options that turn, omit values by default, and verify after successful turn commit. See [panels.rs](../src/panels.rs).

## Before claiming success

Repeat the [walkthrough](guide.md) with synthetic material. Record independently: direct response, panel readback, project comparison, host receipt, reopened current file, safe launch after a full quit. A normal safe launch does not prove recovery when Classic hangs during initialization. Recovery under faults and regeneration after removing all optional interfaces remain separate acceptance scenarios.
