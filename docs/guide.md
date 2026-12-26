# Your first session with OrdinX

[中文](guide.zh-CN.md) · [Build, storage and removal](../README.md) · [Developer guide](developer.md)

Build the macOS candidate in a disposable account using the README. Keep real projects out and run only one copy. The exercises need neither computer control nor full access nor personal files. Without a provider you can inspect settings or run the offline tests in the developer guide. Chinese labels below match the app.

## Find the agent

1. Open the successfully built `OrdinX.app` in Finder. Choose **OX → 和我说话** (talk to me) in the macOS menu bar. This direct window is not attached to a project. Inspect **OX → 权限与访问 → 已授予的权限** (granted access). Do not enable everything to clear an error.
2. Under **OX → 模型设置** (model settings), enter a trusted service URL or full Chat Completions URL. Check the host and path under **实际请求地址** before putting a test key in the dedicated field. Use anonymous access only if supported. Never paste a key into chat.
3. Type a tool-capable model ID or choose **拉取模型** (fetch models; contacts the service), then **保存并使用** (save and use). A missing list endpoint need not prevent chat. Requests may incur charges.
4. Send “Reply only with hello. Use no tools.” A reply tests that exchange, not tools, isolation or saving. For a 404 check the resolved URL, model name and API type first.

## Make a disposable interface

Try this in the direct window. Use fictional data: the agent can read control values.

> Make a temporary native panel titled Writing today. Give it one picker: Short sentences or Long sentences. Start with Short sentences. No script or saved template.

Select Long sentences. **Changing a control does not send a message.** In the panel composer send “Read my selection and write one sentence about rain in that style.” Check which option the agent read. Try “Keep the selection and rename the panel Rainy day”, then “Park this panel.” If nothing appears, ask whether the panel tool was available and what it returned. Computer control is not the fix.

You can ask to reopen a parked panel. Deleting a runtime panel is distinct from deleting a saved template. Save any writing you want separately and reopen it to check. A panel is not a manuscript backup.

## Review a real project change

1. Return to Classic chat. In agent-only mode look for Classic under OX; if paused, review tasks first as described below. Start in a blank ordinary chat. From an existing project choose **新对话** (new chat) in the Classic sidebar or under **切换项目** in the independent project window. Preserve unsent input first. Check **OX → 项目模型设置** (project model settings) and the destination again. This menu appears only once the project environment loads.
2. Send “Create only `rain.txt` in the project draft containing ‘The rain stopped.’ Read it back and report. Change nothing else.” The first run in a blank chat initializes a project. Its files and history may reach the model service. Do not assume direct settings or grants apply here.
3. Wait for work and draft saving to finish. Open **文件与版本 → 最近候选** (files and versions → recent candidate), or find the numbered version in the catalogue. Read the file. From that version’s root choose **与当前稿对照…** (compare). Minus means current; plus means selected. Expect exactly one added file. A chat reply without the file does not complete the exercise.
4. Leave comparison to keep the current version unchanged. To accept, inspect all differences, choose **采用整版** (adopt entire version), then **确认生成新版本** in OrdinX. **This takes the whole snapshot**, not just the file you read. Current-only files can disappear from the new version. Check the receipt, new current number and `rain.txt` in the catalogue.
5. To undo the exercise, compare an eligible earlier snapshot and choose **恢复整版** (restore entire version) after review. This creates another version, retaining history. **仅对照** means comparison only; the candidate may no longer be based on the current version. Check the base rather than forcing a replacement.

To edit a supported text file yourself, open it in the current version and choose **编辑当前稿…**. A file draft is not a commit. **提交修改…** still needs host confirmation. Compare both copies on conflict. For a separate manuscript try **同写** (writing together). Check the selection and destination before **引用选段** (quote selection). Save the manuscript separately.

## Permissions, interruptions and exit

- **Scope:** In the direct window, **小窗权限** lets you review, adjust or revoke data grants. Long-lived Classic account grants can span projects in one library. A new chat is not a separate account. The agent space has its own binding; changing projects does not change it. If missing, check the original location before creating anything new.
- **Stop:** Use **OX → 暂停全部** (pause all) and inspect **智能体任务** (agent tasks). Pausing or revoking access cannot recall data or reverse external actions. After a disconnect check the catalogue and receipts first. Do not blindly resend an unconfirmed direct request either. A model response does not establish an external outcome.
- **Broken interface:** Try the OX direct window first. If a restart is necessary, quit fully, then hold Shift at launch or run the following from the build directory. Check accounts, permissions, tasks and unsaved work before **恢复运行** (resume). If the last project is suspect, prefer the Classic option that skips it. Safe mode is not a backup and has not been validated against every cold-start failure.

```sh
open ./OrdinX.app --args --safe-mode
```

- **Finish:** Save and read back work, revoke test grants, check tasks and choose **OX → 退出 OrdinX**. Closing a window does not quit. Deleting the app leaves data behind. Follow the README to review the library, projects, manuscripts, agent space, keys and system permissions separately. Revoke test keys at the provider if needed. Never attach a whole data directory to a bug report.

## What if Classic says “未获接收确认” (send unconfirmed)?

In one host, a running full-access task in another conversation blocks starting a second full-access task. Switching to direct chat does not free the slot. This is not a blanket rule for ordinary tasks.

The host can report “请先停止另一项完全权限任务。” (stop the other full-access task first), but Classic may only say “未获接收确认，请核对任务与记录。” That alone cannot tell you whether the request ran. Check **OX → 智能体任务**, both histories, receipts and external effects. Let the first task finish or review its progress before deliberately stopping it. Retry only if the new request did not execute and is still needed. Do not grant more access to resolve this.
