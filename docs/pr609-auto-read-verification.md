# PR #609 自动阅读交付记录

## 变更摘要

按 legado_NG 提交 `53a8aa68740d5078a812e29f34019584d61b6b49` 的 `AutoPager.kt`、`AutoReadDialog.kt` 及 `ReadView.kt` / `ReadBookActivity.kt` 自动阅读调用点调整实现，使用 Dart 独立编写。行为与入口对照见 [自动阅读说明](reader-auto-read.md)。

- 会话提供 start / stop / pause / resume / reset；暂停保留进度，恢复重建时钟基准，页面变化清进度、余量及下一页预览。下一页未准备好时不推进。墨水屏状态在启动时记录，整场使用离散延时翻页。
- 覆盖模式从顶部裁剪完整下一页背景及文字，边缘绘制一物理像素主题色线；滚动模式改用实际 ScrollController 推进，背景固定，停止后恢复手动阅读模式及文字锚点。
- 唯一自动阅读浮层包含标题与停止、九档速度滑杆、滚动 / 覆盖选择。正文中央打开浮层，外部点击关闭后恢复；透明 barrier 不调暗正文，已有底部面板时拒绝叠加。
- 会话内禁止文字选择并保留段评长按入口；返回键先处理弹层，再停止自动阅读并保留阅读页；自动到书末提示「没有下一页」。手势 / 动画及菜单的暂停恢复接入现有阅读路径。自动阅读的过期异步章节提交由自动阅读 revision 与现有导航 generation 共同拦截，停止自动阅读不再修改普通查找使用的导航 generation。
- 速度沿用 `reader_auto_turn_seconds`，默认 10，九档为 120 / 90 / 60 / 40 / 30 / 20 / 10 / 5 / 1 秒，旧值吸附最近档；拖动预览即时更新，松手存储。
- 版本保持 `1.0.207+212`；未改 Rust、听书引擎或漫画阅读器。PR 保持草稿，不合并。

2026-12-07 CI 回归跟进：针对 `b45886e4` 的 [dart-gate job 146236159841](https://github.com/ch6vip/novel-sound/actions/runs/47698272995/job/146236159841) 十条失败，生产修改仅涉及 `reader_page_auto_read.dart` 与 `reader_page_progress.dart`。停止操作不再无条件作废普通导航；自动跨章持久化后的取消检查及其书末判断 / 进度重置改用自动阅读 revision，避免取消中的旧回调误停或重置当前会话。文字选择闸门、高亮坐标和搜索落点算法未改。

随后按用户明确批准，仅在 `reader_experience_test.dart` 与 `reader_classic_chrome_test.dart` 调整三条既有用例：45 秒吸附结果改为 40；Ticker 用例等待设置浮层退出并构建启动后的帧，以有限帧推进，再从新自动浮层停止；经典用例通过新浮层检查激活与停止，检查停止前后阅读页码不变。本次批准后的修改不涉及生产代码。

## 清理项

- 删除常驻 `ReaderAutoReadBar`、暂停 / 继续按钮、状态行与秒数大字，改为 `ReaderAutoReadSheet` 单一浮层。
- 退场经典旧自动面板及重复速度入口；手动阅读布局、普通翻页动画及其他设置保留。
- 删除分页模式中平移两张页面模拟滚动的路径，自动滚动使用既有实际滚动及续章机制。
- 移除普通屏幕定时整页推进路径；Timer 仅用于启动时判定为墨水屏的离散调度。
- 最初严格移植时，仅修改当时获准的三条既有用例：`reader_more_settings_form_test.dart` 两条移除旧控件断言，`ui_review_regressions_test.dart` 一条改为有限 Ticker 驱动观察。未新增测试。
- 无关的 `analysis_options.yaml` 本地改动未纳入提交。
- 本轮移除 `_stopAutoTurn()` 对共享 `_readerNavigationGeneration` 的递增，非活动会话的停止直接返回；取消自动翻页仍由已有 `_autoReadRevision` 完成，不新增存储键或状态字段。
- 搜索生产修复提交 `e6422c86` 未修改测试。随后仅按最新批准调整下表三条自动阅读既有用例，范围与九档映射、连续推进、整页提交、停止后位置冻结的行为断言保留；其他测试及公共辅助函数不变。

## 真实路径验证记录（逐项对照 legado）

用户于本轮收尾时要求停止补验。以下只记录已经实际观察的结果；未完成路径不以构建、静态分析或用例结果替代验收。

验收设备为 MuMu Android 12（900×1600，x86_64 / ARM 转译），安装本轮最终 APK 后操作。ARM64 目标 release 构建完成，安装用 QA 签名副本 SHA-256 为 `52A5DEE12BB057E41C7CED0F6447E13028C92BD160FA58494414FA6F182353AB`。截图与录屏保留于本机 `C:\Users\ch6vip\AppData\Local\Temp\novel-auto-read-609-strict\`，未上传为仓库附件。

| 对照项目 | 已有实际观察与结论 | 证据 |
| --- | --- | --- |
| 分页覆盖裁剪、背景与完整落页 | 与 legado 的覆盖表现一致（已观察范围）：浅色预设背景的中间帧，揭开区只有下一页文字，未见旧页穿透或重影；随后完成落页并开始下一轮。自定义背景图、水墨纹理尚未做设备验收。 | `cover.mp4`、`cover-mid.png`、`cover-completed.png` |
| 无 dim 的三段底部浮层，收起继续 | 与 legado 一致（已观察范围）：浮层内容为标题 / 停止、速度、方式三段，无常驻控制条，背后正文未压暗。浮层打开时相隔两秒的截图完全相同，点外部收起后继续推进。九档全部持久化及已有其他底部弹层时的拒绝叠加尚未逐项设备确认。 | `auto-sheet.png`、`cover-paused1.png`、`cover-paused2.png`、`cover.mp4` |
| 自动中系统返回 | 与 legado 一致：返回后揭幕消失，仍在当前阅读页，恢复手动阅读，没有退出阅读器。所有弹层组合的返回顺序未穷举。 | `cover-back-stopped.png`、`cover.mp4` |
| 滚动推进、甩动后自动恢复 | 与 legado 一致（已观察范围）：快速甩动停稳后，没有再次触摸，约三秒后的画面由第 3 章段落 7 移到段落 9，自动推进继续。 | `scroll.mp4`、`scroll-before-fling.png`、`scroll-settled.png`、`scroll-resumed.png` |
| 无下一页时停止与提示 | 按本次明确规格一致：录屏中到书末停止并出现「没有下一页」，随后菜单中的自动入口为未激活状态。NG 并非所有停止调用点都统一显示该提示，详见下节差异。 | `scroll.mp4`（约 9 秒处）、`scroll-sequence.png`、`scroll-bookend.png` |
| 浮层停止、恢复文字选择 | 与 legado 一致（已观察范围）：点击停止后浮层 / 揭幕消失，阅读页保留；随后长按出现选区手柄及复制等菜单。会话内长按禁止选字、同时长按有评论段落仍能打开段评的完整组合尚未完成最终包验收。 | `button-stopped.png`、`selection-restored.png` |
| **自动跨章（无手势干预）** | **未验。已开始采集材料，但未完成独立逐帧核对；按用户要求停止，不认定通过。** | 有 `auto-cross.mp4` 等候选材料，不能作为已验收结论。 |
| **分页手动翻页后自动恢复** | **未验。已开始采集材料，但未完成完整路径验收；按用户要求停止，不认定通过。** | 有 `manual-resume.mp4` 等候选材料，不能作为已验收结论。 |
| 墨水屏启动快照、全场离散调度、手动无动画 | 未做本轮最终包设备验收，仅实现及静态核对，不认定与 legado 的设备行为已经一致。 | 无最终包验收结论。 |
| 全部 reset 场景、等待下一页、后台停止及取消延迟翻页 | 代码已接入；横竖屏、排版变化、延迟加载、后台与停止竞态未逐项设备验收。 | 无完整设备验收结论。 |

此前交付已完成改动文件定向 analyze（无诊断）及上述获准三条用例的定向运行。这些检查不作为功能验收依据。

本轮未恢复设备补验。以下是 CI 合并版本的回归复现、实际诊断日志和定向用例记录，不能代替 MuMu / 真机用户路径验收：

- CI 实际测试版本为 `c3082f1e7cd20b0763aa5a10e9196de89302d36d`（将 `b45886e4` 合入 `cbd4014d`）。该版本的 `_showFind()` 先记录导航 generation，再调用 `_stopAutoTurn()`；旧停止逻辑递增同一 generation，导致查找自行失效。目标章节加载失败的 catch 也调用停止，吞掉同样受 generation 检查约束的错误提示。
- 在独立、detached 的临时 worktree 重现该确切 CI 合并版本：原代码的七条搜索用例为 **0 通过 / 7 失败**；仅复制上述生产修复后为 **7 通过 / 0 失败**，测试文件逐字未改。临时 worktree 不用于合并或改变 PR 分支历史。
- 搜索生产修复提交 `e6422c86` 的 PR 分支仅运行当时失败涉及的六个文件：`reader_find_replacement_test.dart`、`reader_search_busy_navigation_test.dart`、`reader_classic_chrome_test.dart`、`reader_wenku_port_test.dart`、`reader_classic_panels_test.dart`、`reader_experience_test.dart`。当时结果为 **113 通过 / 3 失败**，剩余为下表三条自动阅读用例。分支尚未包含上游新增的快捷键双变体，因此其通过证据以上述确切 CI 合并版本为准。
- 最终两个改动生产文件的定向 `flutter analyze` 无诊断；`dart format` 无改动，`git diff --check` 无空白错误。
- 批准调整三条自动阅读用例后，本地仅运行 `flutter test test/reader_experience_test.dart test/reader_classic_chrome_test.dart --reporter expanded`：**47 通过 / 0 失败**。三条获准用例均通过；未运行本地全量，也未重跑其他文件。格式与空白检查通过。
- 前一生产修复提交 `e6422c86` 的 [dart-gate](https://github.com/ch6vip/novel-sound/actions/runs/47704579804/job/146256061849) 已结束：**红，4745 通过 / 9 跳过 / 3 失败**，失败仅为随后获准调整的三条自动阅读用例。
- 三用例调整提交 `c5029cf8b183e78f8364ebf8816f9e3869a66e60` 的 [dart-gate](https://github.com/ch6vip/novel-sound/actions/runs/47706724070/job/146262842241) 于北京时间 2026-12-07 06:04 完成：**最终绿（success），4748 通过 / 9 跳过 / 0 失败**。原十条失败均未再失败。本报告的后续提交仅补记 CI 结果，生产代码与测试文件保持该已验证版本。

| CI 失败用例 | 归因与处理 | 定向结果 / 获准调整 |
| --- | --- | --- |
| `reader_find_replacement`：expanded paragraph 精确显示坐标 | 真实回归：查找 generation 被停止逻辑作废，未执行落点；不是替换文本坐标算法变化。 | 生产修复后通过，测试未改。 |
| `reader_search_busy_navigation`：目标章节 eviction 后重载失败提示 | 真实回归：失败清理触发停止并作废导航 generation，导致「目标章节加载失败，请重试」被丢弃。 | 生产修复后通过，测试未改。 |
| `reader_classic_chrome`：Windows 章内查找快捷键 | 真实回归：`_showFind()` 自行作废导航 generation，跳转未提交。 | 确切 CI 合并版本修复后通过，测试未改。 |
| `reader_classic_chrome`：macOS 章内查找快捷键 | 同上。 | 确切 CI 合并版本修复后通过，测试未改。 |
| `reader_wenku_port`：IME / viewport relayout 后查找 | 真实回归：结果未通过 generation 校验；不是 viewport 高亮坐标计算变化。 | 生产修复后通过，测试未改。 |
| `reader_wenku_port`：搜索落页及书签返回 | 真实回归：初次查找跳转被作废，后续书签没有正确起点。 | 生产修复后通过，测试未改。 |
| `reader_classic_panels`：classic find 替换文本精确落点 | 真实回归：同一查找 generation 作废路径。 | 生产修复后通过，测试未改。 |
| `reader_experience`：interval clamps | 旧断言要求 `45 → 45`，与九档最近值吸附冲突。 | 已按批准仅将期望改为 40；1 / 120 范围和九档双向映射断言保留。 |
| `reader_experience`：Ticker 连续推进及停止 | 测试混用了旧时序 / 交互：设置路由 `completed` 后才启动，读取进度早于下一帧构建；其后直接点击已退场的常驻停止入口。 | 已按批准有限等待会话启动，有限帧推进并从新自动浮层停止；原连续推进、整页提交、停止后位置冻结断言逐字保留。保留原存量速度 3（吸附为 1），第二次中间帧间隔改为 250ms，避免跨过完整页周期。 |
| `reader_classic_chrome`：经典自动翻页菜单高亮与关闭 | 旧断言要求启动后经典菜单继续留屏；新规格及 NG `showActionMenu()` 的自动分支均走自动浮层。 | 已按批准从新浮层检查激活与停止，停止后菜单入口恢复非激活态，阅读页码与启动前相同。 |

本机日志位于 `C:\Users\ch6vip\AppData\Local\Temp\`：`pr609-ci-search-before.log`、`pr609-ci-search-after.log`、`pr609-branch-six-files.log`、`pr609-ticker-trace.log`、`pr609-regression-analyze.log`，以及本次批准后两个文件的 `pr609-approved-auto-tests.log`。用于调用时序的临时生产日志仅在隔离 worktree 中使用，结束后恢复，未纳入提交。

## 遗留风险与阻塞

- 自动跨章、分页手动翻页后自动恢复按本次收尾要求标记未验；上表其余未覆盖项同样不能宣称完成。没有物理 ARM64 真机验收。本报告不宣称已完成严格 1:1 全项设备验收。
- 七条搜索回归已完成生产修复；三条自动阅读用例已按批准调整，代码提交 `c5029cf8` 的最终 dart-gate 为绿。本地未跑全量，CI 结果不代替前述未完成的设备验收。
- 只读复核另发现既有生命周期风险：设置浮层退出期间排队的自动启动没有后台取消令牌，可能在进入后台后才执行启动。本轮未扩展修改该生命周期路径，也未做设备复现。
- 用户明确要求的两点与 NG 源码原行为存在差异：统一书末提示，以及旧非档位速度吸附最近档（NG 保留中间速度并插值定位滑块）。本实现遵循本次规格，并明确记录差异。
- NG 启动自动阅读会停听书；本项目遵循不改听书的边界，保留现有听书跟随导航闸门，没有添加强制停听行为。
- Flutter 的异步加载、预排版和路由通过 revision / generation 及就绪检查适配；墨水屏等待内容就绪时会再等一个完整间隔。NG 对应实现并非相同异步模型。三组参考中的菜单调用及浮层计数可以核对，但其余计数 setter 接线不在限定参考文件范围内，不能据此宣称全部弹层与 NG 完全等价。
- 已保存的截图、录屏只在本机临时证据目录，未上传到 GitHub。MuMu 的本轮临时验收配置仍保留为 DX 渲染、竖屏锁定，自动阅读速度为 5 秒；停止补验后未继续操作设备恢复这些设置。
