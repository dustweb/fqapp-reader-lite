# #521 / #665 验收记录

2026-12-11，功能代码提交 `7805014e78eaa93df2571850608f45849a0f7439`。

## 实际运行环境

- MuMu 实例 Reader-Panels-20261209，Android 12，540×1200。
- 独立验收包 `com.fqapp.fqapp.mod`，Profile APK，版本 `1.0.207+213`，覆盖安装保留数据。
- APK 中 Android ARM64 核心库 SHA256：`845202c54a269363fbe741d2ea9d3007133ccebfb2e4004599c48f8be95466f6`，与已发布核心产物一致。
- 联网打开《我不是戏神》第 1 章首段的实际段评，未用本地假接口替代本节的 UI 验收。

## 设置、首屏和持久化

1. 设置「段评预加载条数」为 2、「回复单次展开条数」为 2，重新打开段评面板，实际首屏显示 2 条评论和「加载更多评论」。
2. 将预加载改为 3，再次打开面板，实际首屏显示 3 条评论和「加载更多评论」。面板拖高只改变展示高度，没有点击加载更多。
3. 通过 Android 最近任务界面划掉验收包。`pidof com.fqapp.fqapp.mod` 不再返回进程；从桌面图标重新启动后 PID 由 2963 变为 3820。再次进入设置，预加载 3、回复每批 2 均保留。没有清除应用数据。

| 两项设置：2 / 2 | 预加载改为 3 | 关闭进程重新打开：3 / 2 |
| --- | --- | --- |
| ![设置 2/2](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-settings.png) | ![设置 3/2](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-settings-3.png) | ![重启持久化](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-settings-restart-3.png) |

| 首屏 2 条 | 首屏 3 条 |
| --- | --- |
| ![首屏 2 条](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-first-2.png) | ![首屏 3 条](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-first-3.png) |

## 回复续页、末页、头像和回复对象

第一条段评共有 10 条回复，每批 2 条，实际点击「继续展开」依次加载 2 → 4 → 6 → 8 → 10。末页只剩「收起」，没有「继续展开」；仍可滚动并正常返回。

| 首批 2 条 | 继续展开后 4 条 | 10 条末页 |
| --- | --- | --- |
| ![回复 2 条](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-replies-2.png) | ![回复 4 条](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-replies-4.png) | ![10 条末页](https://raw.githubusercontent.com/ch6vip/novel-sound/2dc71470f5fe4efd9a6341b920530620c2d661c6/.github/screenshots/issue-521-replies-final.png) |

最终 APK 的持久化日志同时记录了结果应用、组件构建和帧完成。下表只摘录计数与时序，不公开接口原始用户数据。

| 时间（Asia/Shanghai） | 输入游标 | 输出游标 | 原有 / 解析 / 新增 / 最终 | hasMore | post-frame |
| --- | --- | --- | --- | --- | --- |
| 07:00:04 | 首批 | 2 | 0 / 2 / 2 / 2 | true | 07:00:04.741 |
| 07:00:26 | 2 | 4 | 2 / 2 / 2 / 4 | true | 07:00:26.107 |
| 07:00:46 | 4 | 6 | 4 / 2 / 2 / 6 | true | 07:00:46.506 |
| 07:01:06 | 6 | 8 | 6 / 2 / 2 / 8 | true | 07:01:06.226 |
| 07:02:02 | 8 | 10 | 8 / 2 / 2 / 10 | false | 07:02:02.451 |

所有帧记录均为 `framesEnabled=true lifecycle=resumed`；每页构建记录的 loaded 与最终计数一致。

头像调查确认上游返回非空的带签名 HTTP HEIC 地址。客户端将协议升级为 HTTPS，保留路径和签名参数；强行改扩展名的请求曾返回 403，未采用。截图中的评论及回复头像已实际渲染；下载失败仍保留默认图标。

「回复对象未知」有独立且可确认的原因：该线程 7 条嵌套回复提供了目标回复/用户 ID，但目标用户信息中的昵称为空。目标回复实际已在同一线程返回，旧客户端没有用 ID 回查。现保留并使用这些 ID，在已加载回复和楼主中解析目标作者；后续批次到达后重新解析。显式昵称优先，确实找不到时仍显示兜底文案。首批第二条现在能显示其实际回复对象，末页其他嵌套回复也显示对应昵称。

## 自动验证与独立复审

- 新增回复对象解析及相关集成回归：四个既有测试文件共 47 项通过；8 个改动 Dart 文件 analyze 通过，格式与 diff check 通过。
- CI 修复定向验证：Host FFI / About 15 项、Node 构建脚本 20 项通过；静态 FFI 断言由 10 同步为 11。
- 先前功能验证：79 项相关测试、实际 Windows DLL 的 Dart → ApiClient → FRB → 核心 → 本地上游游标测试、核心游标契约测试通过。未在本地运行全量套件，全量以 PR CI 为准。
- 功能、核心产物与本轮回复对象修复完成独立复审。本轮发现普通书评楼主用户 ID 未保留，补齐后复审无剩余 Critical / Important / Minor 问题。
- PR 中的 APK、Windows 构建、四个 Dart 分片及其他平台检查以最终提交的 GitHub Checks 为准，不用较早提交的绿色结果代替。

## 已知边界

05:51 的旧会话曾在画面显示 6 条后点按和滚动不再更新。旧日志证实随后 cursor=6 和 cursor=8 请求仍分别约 227ms、491ms 返回且组件仍 mounted；但日志位于去重和 setState 之前，不能证明当时已新增 8 条或 10 条。旧证据不足以区分重复数据、结果应用或渲染层问题，也没有现场原生线程/帧证据。FrameTiming 日志并非心跳，不能因其停止就断言渲染死锁。

后续两轮实际会话均完成 2 → 10，最终一轮还补齐每页 apply/build/post-frame 记录。本次未复现旧卡顿，不能宣称已查明或修复其根因。新增诊断便于复发时区分请求、去重追加、构建和帧完成；诊断不主动触发刷新。

06:19 MuMu 被退出是另一工作区 AI 收尾操作，用户已确认；它与上述 05:51 旧卡顿不能等同，也不计为应用崩溃。已向相邻工作区协调共享实例，验收结束后通知释放，保持 MuMu 运行。

最终 APK 首次覆盖安装启动曾出现后端 startup timeout，点击重试成功；随后关闭进程再打开直接进入首页。本次不据此推断与回复功能存在因果关系。

核心 `core-v1.0.207+213` 的远端 run `48646171343` 中 Rust 和九平台产物构建通过，但组装 job 因 GitHub 付款/额度限制未启动，Release job skipped，run 总状态为 failure。下载同次构建产物后，原 `build_core.py assemble/publish` 在本地校验并发布成功；六个既有平台库和三个 iOS 库的 hash/size 已核对。该记录不等同于核心远端 CI 全绿。iOS 实体设备未验。

PR 保持 Draft，不合并。
