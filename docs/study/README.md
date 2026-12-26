# 三轮工作交付对照 / Three delivery case studies

**测试组织：CODEX（同时参测） · Organized by CODEX, also a participant · 2026-12-26**

[首页 / Home](../../README.md) · [三轮用量汇总 / Usage CSV](usage.csv) — 实验、范围、参测组、请求数、输入、输出、上报总量 / task, main or extra, group, requests, input, output, reported tokens.

这是既有实验的摘录，不是独立认证，也不是对本次发行包的重测。687 次请求均记录为 `gpt-6.3-astra`，共 7,672,063 tokens，含第三轮追加的 42 次，另 4 次预检不计。仓库只附汇总表，不含原始对话、交付物或复核包。可据表重算用量，不能仅据此重验交付。

These are observations from earlier runs, not independent certification or a retest of this release. All 687 requests reported `gpt-6.3-astra`: 7,672,063 tokens including 42 extra requests in case 3, excluding four preflight calls. Only aggregate data is included. You can sum usage, not regrade the deliveries from this CSV.

## 1 · 六店月结 / Month-end close for six shops

两次委托，中途改规则。四方均通过 27/27 项表级检查，含换数据、重复运行和缺表。OrdinX 用时最短、上报总量最低。

Two assignments with a rule change. All passed 27/27 table checks including replacement data, reruns and missing tables. OrdinX took the least time and reported the fewest tokens here.

| Harness | 秒 / s | Tokens |
|---|---:|---:|
| OrdinX | 111.77 | 45,979 |
| Codex | 168.11 | 171,976 |
| OpenCode | 175.41 | 168,105 |
| DSH | 231.15 | 251,261 |

## 2 · 文化馆开放日 / Community arts open day

七段委托，排位中断后从文件接续，不据此判断长期记忆。双标签页签到时四方都漏掉一家，收到同样反馈后都修复了。Codex 最快，OrdinX 上报总量最低。

Seven stages. After an interruption, work resumed from files, not a test of long-term memory. Each missed one family during two-tab check-in and fixed it after identical feedback. Codex was fastest; OrdinX reported the fewest tokens.

| Harness | 秒 / s | Tokens |
|---|---:|---:|
| Codex | 350.57 | 586,982 |
| OrdinX | 669.70 | 402,287 |
| DSH | 698.60 | 1,129,838 |
| OpenCode | 708.11 | 774,257 |

## 3 · 模拟一个月 / A simulated month

规则和偏好分散在不同项目。每组只跑一次主线。事前说明写了七个财务交付点，逐题脚本实际定义八批；这里全数列入，中断和续办合计一批。首答齐全要求三张表、约定简报和必要交接都通过。仅按表格正确计，开启自主空间组为 8/8，其余各组为 6/8；其余四组各有两次合理追问，另一次账表正确但简报沿用旧格式。每组补充次数是脚本发出的消息数，含冗余内容，不代表人的注意力。补充后五组均为 8/8。首日开启自主空间反而多用 10,985 tokens。

用时与用量涵盖整个主试验，不限于财务题。Codex 两次等用户答复时请求的休眠时长合计 225 秒；脚本要等回合结束才补答，拉长了用时。表中保留原测量，不把简单相减当成另一次实测。

Rules and preferences were split across projects. Each group ran the main sequence once. The plan said seven finance checkpoints; the task scripts defined eight batches. We include all eight, counting the interruption and resumption as one batch. Complete first replies required three correct tables, the agreed brief and any required handoff. On tables alone, space on scored 8/8 and each other group 6/8. Each of those groups reasonably asked twice for missing context and once returned correct tables with an outdated brief format. Follow-ups count scripted messages, including redundant context, not human attention. All reached 8/8 after follow-ups. Space on used 10,985 more tokens on day one.

Time and tokens cover the entire main run, not just finance. Codex requested 225 seconds of sleep across two waits for user replies. The script replied only after a turn ended, extending elapsed time. We report the observed times; subtracting the requested waits would not constitute a new measurement.

| Harness | 首答齐全 / Complete first replies | 补充 / Follow-ups | 秒 / s | Tokens |
|---|---:|---:|---:|---:|
| OrdinX · 自主空间开 / space on | 8/8 | 0 | 258.31 | 225,859 |
| OrdinX · 关 / off | 5/8 | 3 | 488.80 | 383,426 |
| Codex | 5/8 | 3 | 607.73 | 1,063,154 |
| OpenCode | 5/8 | 3 | 345.02 | 1,043,931 |
| DSH | 5/8 | 3 | 585.28 | 1,236,409 |

追加对照：自主空间均开启，每种两批，不并入上表。仅笔记也完成了两批；不能据此认定必须保存程序。

Extra runs with space enabled, two batches each, excluded above. Notes alone also worked both times; this does not establish that saved programs were necessary.

| 保留 / Retained | 无补充完成 / Without follow-up | 请求 / Calls | Tokens |
|---|---:|---:|---:|
| 笔记和程序 / Both | 2/2 | 7 | 24,620 |
| 仅笔记 / Notes | 2/2 | 10 | 44,745 |
| 仅程序 / Programs | 0/2 | 13 | 70,841 |
| 空目录 / Neither | 0/2 | 12 | 48,393 |

## 如何解读 / Limits

OrdinX 前两轮用项目 CLI，第三轮用桌面核心协议模拟采用，未测图形客户端。第三轮对手为 Codex CLI 0.180.0-alpha.5.1、OpenCode 2.6.7、DSH headless 0.2.1-rc.2，未另装长期记忆插件。模型标识相同不能证明权重或推理参数相同。接口、提示、工具、隔离、缓存上报和网络等待有差异。用户由脚本模拟，样本有限，不做综合排名，不把 token 当账单，也不能推断别的配置做不到。

OrdinX used its project CLI in cases 1–2 and desktop core protocol with simulated adoption in case 3, not its GUI. Case 3 used Codex CLI 0.180.0-alpha.5.1, OpenCode 2.6.7 and DSH headless 0.2.1-rc.2 without additional long-term memory plugins. Matching model IDs do not establish identical weights or reasoning settings. APIs, prompts, tools, isolation, cache reporting and network waits differed. These few scripted trajectories do not support an overall ranking, a cost estimate or claims about what other configurations cannot do.
