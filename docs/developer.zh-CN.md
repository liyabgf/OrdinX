# 开发者指南 · 跟踪一轮请求，改一个面板

[English](developer.md) · [构建前提](../README.md) · [使用练习](guide.zh-CN.md)

在独立 macOS 测试账户里，从含 `Cargo.lock` 和 `ox` 的源码根目录执行。以下针对本候选，不是稳定的扩展 API 承诺。

## 按要验证的问题选命令

按 README 备好依赖后，分别执行。下列检查不需要模型账户。

| 命令 | 检查什么 | 不能证明什么 |
|---|---|---|
| `sh tools/check-build` | 当前系统、工具链及锁定依赖的离线元数据 | 编译成功 |
| `sh ox test --test loop` | [loop.rs](../tests/loop.rs) 的合成模型和计数工具，看测试汇总 | 真实 shell 隔离或模型服务行为 |
| `sh ox demo` | 合成模型、真实 shell、临时 CSV、独立读回 `436` 且原件不变 | 桌面端集成 |
| `sh ox test` | 更广的 Rust 测试，逐项看失败原因 | Swift 界面或完整发行验收 |
| `sh desktop/build` | 成功退出且新生成 `OrdinX.app` | 公证、安装或冷启动恢复 |

[demo.rs](../examples/demo.rs) 第一次找不到 `budget.txt`，**预期退出码是 1**。合成模型随后找到 `data.csv`，计算 320 + 87 + 29。若实际是退出码 71 且提示 `sandbox_apply: Operation not permitted`，沙盒没有启动；随后示例报错不说明 CSV 有问题。停在这里，换支持沙盒运行的独立 Mac 复验。不要关闭隔离，也不要把命令没能执行算作隔离测试通过。

[命令包装脚本](../ox) 使用 `.local/target`；[桌面构建](../desktop/build) 按部署目标另设目录，将 Rust 二进制打包为 `ox-core`。重编测试不会更新已有应用。报错时记录系统、架构、工具版本、源码版本、命令、退出码与首个相关错误。隐去本机路径、对话、账户标识和凭据。

## 跟踪一轮请求

1. **启动与导航**：[Host.swift](../desktop/Host.swift) 初始化 OX，决定正常启动、延后载入或暂停。[ProjectWire.swift](../desktop/ProjectWire.swift) 与 [client](../desktop/client) 连接项目界面和宿主。显示按钮不代表获准操作。[ProjectRoutes.swift](../desktop/ProjectRoutes.swift) 解析宿主发出的选项，并再次检查位置。
2. **开始一轮**：[AgentTurn.swift](../desktop/AgentTurn.swift) 区分小窗运行目录与项目根目录，启动核心。[Continuity.swift](../desktop/Continuity.swift) 为新的普通对话初始化空项目。[Core.swift](../desktop/Core.swift) 处理服务请求；[ModelKeys.swift](../desktop/ModelKeys.swift) 在项目快照之外管理本机密钥。测试样本和工具参数都不要放密钥。
3. **执行循环**：[lib.rs](../src/lib.rs) 中 `Model` 返回响应，`Tools` 提供工具描述并执行调用，`Session` 保留上下文。一个会话只用于一个已授权范围。修改调用逻辑前，先跟读重复 ID 和取消测试。没有最终答复不等于工具从未执行。
4. **检查结果**：[project.rs](../src/project.rs) 记录编号快照。普通桌面项目要分清最新编号、候选和当前稿。查看 `versions/N/files/` 和同版存在的 `receipt.json`。只有 `draft/` 不能证明成功。不要手改存储文件。[ProjectBrowser.swift](../desktop/ProjectBrowser.swift) 判断能否采用或恢复，[ProjectReview.swift](../desktop/ProjectReview.swift) 展示确认。小窗恢复走 [Recovery.swift](../desktop/Recovery.swift)，不走项目采用流程。

## 第一次改造，不用重新编译

在小窗请智能体用以下参数调用 `display`，先确认 `rain` 这个面板位置空闲。这是工具参数，不是终端命令。参照[工具说明](../src/native.rs)和 [Swift 校验逻辑](../desktop/PanelWire.swift)。

```json
{"op":"panel_show","slot":"rain","input":{"title":"Writing today","body":[{"type":"picker","id":"style","text":"Sentence length","options":["Short","Long"]}],"values":{"style":"Short"}}}
```

选 `Long`，再请智能体对 `rain` 调用 `panel_read`。预期 `style` 为 `Long`。改标题时用相同位置调用 `panel_show`，顶层 `id` 填最新修订标识，`input` 只传 `{"title":"Rainy day"}`。再读一次，选择应保留。发生冲突先重读。值是字符串，字段标识不能重复，下拉框的值必须和一个选项完全相同。标签和值都不要包含秘密。

对已有位置每次操作都取最新标识。`panel_close` 收起，`panel_focus` 找回，`panel_restart` 单独重启，`panel_delete` 删除运行时位置。它们都不是删除对话历史的请求。共享模板另算：只在明确要求时保存，当轮先检查静态文字和选项，默认不保存值，等该轮成功提交后再验证。见 [panels.rs](../src/panels.rs)。

## 什么时候可以说成功

用虚构材料重做[使用练习](guide.zh-CN.md)。分别记录：小窗响应、面板读回、项目对照、宿主回执、重新打开当前稿、完全退出后安全启动。正常安全启动不能证明 Classic 初始化卡死时仍可恢复。故障恢复和舍弃全部可选界面后再生，仍需单独验收。
