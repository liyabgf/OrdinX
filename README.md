# OrdinX · macOS 1.0.0 source candidate

[共同作者 / Co-authors](AUTHORS.md) · [MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)

首次公开发行候选，尚在验证。请在独立测试账户或一次性 Mac 中运行，不要连接日常资料。第三方材料仍按各自许可证使用。

Pre-release. Use a disposable Mac account. Models, subscriptions, secrets and the optional DevelopmentKit are not bundled.

深色开环与金色圆点图标由 Codex 为 OrdinX 设计。 / Codex designed the dark open ring and gold dot icon for OrdinX.

OrdinX 是一个让人和个人 AI 智能体长期协作的 macOS 工作环境。我们希望，换一种界面，甚至换一款软件，你都能找回自己的智能体，接着昨天的工作往下做。

**如果有一天，AI OS 本身就能让我们这样工作，OrdinX 这样的独立应用也许就不再需要了。**

OrdinX is a macOS environment for working with a personal AI agent over time. We want you to be able to change interfaces, even switch apps, and pick up where you left off with your agent.

**If an AI operating system makes that possible on its own, there may be no need for a separate app like OrdinX.**

[从 Harness 到 AI OS：我们还需要 OrdinX 吗？](docs/philosophy/stronger.zh-CN.md) · [From harnesses to AI operating systems: Will we still need OrdinX?](docs/philosophy/stronger.md)

[我们为什么创造 OrdinX](docs/philosophy/why.zh-CN.md) · [Why We Built OrdinX](docs/philosophy/why.md)

## 雨声电台 / Rain Radio

给主播做一张 20 秒提示卡。改造面板，交稿，删掉面板。明早换成 40 秒，还能用昨天的布局吗？

Make a 20-second cue sheet, change the controls, then throw the panel away. Can you reuse its layout for tomorrow’s 40-second show?

[五步试做](docs/demo/README.zh-CN.md) · [Try it in five steps](docs/demo/README.md) · [静态图 / Still](docs/demo/revised-75.png)

原生视图离线截图轮播，非实机录屏。Offline native view snapshots, not a live recording.

![Rain Radio · 雨声占比与三个预设 / Slider and presets](docs/demo/preview.gif)

## 今天还需要拐杖吗？ / When does scaffolding help?

我们预期大语言模型会越来越强，所以希望人和智能体能在需要时加上具体流程，不再需要时就撤掉。**今天的模型可能还需要这根拐杖。**

在另一次 DS1214 实测中，按首次交齐文件且只回复指定一行计算，DSH 做到了 15/24，OrdinX 开启自主空间为 6/24，关闭为 8/24。只看三张表是否正确，开启组则是 22/24，DSH 为 21/24。较弱的模型可能更受益于明确的步骤，但这次比较没有单独检验这个解释。

We expect LLMs to keep improving. We want people and agents to add a workflow when it helps and retire it when it no longer does. **Today’s models may still need that scaffolding.**

In a separate DS1214 test, DSH delivered the required files and only the requested one-line reply on the first attempt in 15/24 batches. OrdinX did so in 6/24 with agent space on and 8/24 with it off. On table accuracy alone, OrdinX with space on scored 22/24 versus 21/24 for DSH. Less capable models may benefit more from explicit steps, but this comparison did not isolate that effect.

[DS1214 实测与缓存数据 / Results and cache data](docs/study/ds1214.md) · OrdinX 尚未针对提示缓存优化，服务上报的缓存占比差异尚未做受控验证。We haven’t optimized OrdinX for prompt caching or verified the reported gap under controlled conditions.

## 同一模型标识，不同工作方式 / Same reported model, different harnesses

[CODEX 组织并参测的三轮交付对照 / Three cases organized by CODEX, also a participant](docs/study/README.md) · [用量汇总 / Usage CSV](docs/study/usage.csv)

## 已知限制 / Known limitation

完全权限任务一次只能运行一项。Classic 有时只显示「未获接收确认，请核对任务与记录。」这不是拒绝原因的确认。先查任务和记录，不要直接重发。[处理方法](docs/guide.zh-CN.md)

Only one full-access task can run at a time. Classic may show a generic unconfirmed-send notice. It does not identify the cause. Check tasks and history before retrying. [What to check](docs/guide.md)

## 从哪里读起 / Reading paths

| 想做什么 / Goal | 中文 | English |
|---|---|---|
| 从小窗到第一个项目版本 / Direct chat, panels and project review | [使用指南](docs/guide.zh-CN.md) | [User guide](docs/guide.md) |
| 离线测试、请求流程与面板协议 / Offline tests, request flow and panel protocol | [开发者指南](docs/developer.zh-CN.md) | [Developer guide](docs/developer.md) |

## 从源码开始 / Build from source

发行目标：macOS 15.0 或更新版本。当前源码使用 macOS 15 才提供的 SwiftUI `TextSelection`，因此 macOS 14 及更早版本不是本候选的支持目标；若要支持它们，需要另行做兼容改造。本轮验证环境是 Apple Silicon、macOS / SDK 27.0、Swift 6.4、Rust/Cargo 1.100.1。构建脚本会把主程序和所有辅助程序明确链接到 macOS 15.0，并在构建前拒绝较旧的当前系统。尚未在 Intel 或实际的 macOS 15 设备上运行验收。

Target macOS 15.0 or newer. The current source uses SwiftUI `TextSelection`, introduced for this use on macOS 15, so macOS 14 and earlier are not supported by this candidate without compatibility work. The build scripts explicitly set and verify the 15.0 deployment target for the main app and every helper, and reject a build host older than that target. The verified host is Apple Silicon on macOS / SDK 27.0 with Swift 6.4 and Rust/Cargo 1.100.1; Intel and runtime testing on an actual macOS 15 system remain unverified.

1. 安装 Apple 开发工具（没有时运行 `xcode-select --install`，等安装结束）。通过 [rustup](https://rustup.rs/) 安装当前稳定版 Rust，重新打开终端。Install Apple developer tools and stable Rust, then restart Terminal.
2. 在包含此 README 的源码目录运行 `sh tools/check-build`。它检查工具与离线依赖元数据，不安装软件。若缺依赖，在确认可联网后执行下面的命令。Fetch locked dependencies online once if missing:

```sh
cargo fetch --locked --target "$(rustc -vV | sed -n 's/^host: //p')"
```

3. 再检查并构建 / Check and build:

```sh
sh tools/check-build && sh desktop/build
```

成功后在 Finder 打开这里生成的 `OrdinX.app`。不要覆盖原有安装。默认临时签名，更新后系统授权可能失效；不是公证分发包。Only open a successful build. Do not bypass system security checks. Default signing is ad hoc; `sh desktop/build --release` requires your own profile via `desktop/release`.

开发测试另行执行 `sh ox test`，不是启动前提。受限环境中若出现 `sandbox_apply: Operation not permitted`，请记录失败并在支持沙盒的独立 Mac 复验，不要关掉隔离。Optional in-app `verify_local` additionally needs full access and a trusted adjacent DevelopmentKit; installing Cargo on PATH alone does not enable it.

## 第一次打开 / First launch

- 先不填密钥，也不用先开电脑控制。在 macOS 菜单栏找到 **OX → 和我说话**，再看 **权限与访问**。No credentials are needed to inspect settings. Closing a window is not quitting.
- 小窗用 **OX → 模型设置**，项目另有 **项目模型设置**。选择支持 Chat Completions 和工具调用的服务，核对实际请求地址，填服务所需的密钥，手填模型名或拉取列表，点「保存并使用」。拉取列表会请求服务。只有服务确实无需密钥时才免密。Use a trusted endpoint and a tool-capable model. Check the destination before fetching models or sending. Local account persistence is optional.
- 首次用小窗发一句不含隐私的话，例如「只回复你好，不调用工具」。项目对话可涉及整个项目和历史；不要用私人项目试机。Start with non-sensitive text in the direct window. Project turns can expose project files and history to the configured service.
- 界面异常先找 **OX → 和我说话**。若需冷启动，先完全退出，再按住 Shift 启动，或在源码目录执行 `open ./OrdinX.app --args --safe-mode`。不要同时启动两个副本。安全启动后先核对现场，再决定是否恢复运行或打开 Classic。For recovery, quit fully and relaunch in safe mode before restoring Classic.
- 退出用 **OX → 退出 OrdinX**。有任务时先检查「智能体任务」并等保存完成。Quit from OX, not just the window close button.

## 资料与清理 / Data and removal

默认标识 `local.ordinx.public`。同写示例默认找这个宿主；自定义标识可在示例进程设置 `ORDINX_HOST_ID`。同一用户下的多份公开构建会共用下面的默认位置，更改标识或移动应用不会分离资料。

Under `~/Library/Application Support/` (shared by public builds in the same macOS account):

- `OrdinX-Public/` — 默认资料库和小窗 / library and direct chat
- `OrdinX-Public-Agent/` — 自主空间绑定及新建空间 / binding and fresh agent space
- `OrdinX-Public-ModelKeys/` — 本机模型密钥 / local model keys
- `OrdinX-Public-Signing/` — 可选签名配置 / optional signing profile

删除应用不会清除资料。先在应用中撤销授权、按需移除账户，备份要保留的成果，退出后再逐项核对测试目录。不要通配删除。另选的空间、项目、导出、钥匙串旧条目、偏好和系统权限需单独检查。必要时在服务商处撤销测试密钥。Removing the app is not a data wipe. Review external locations, Keychain, preferences and macOS permissions separately. Back up before removal.
