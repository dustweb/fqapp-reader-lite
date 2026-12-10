# 阅读菜单与排版移植

规格：joestar817/legado_NG `53a8aa68740d5078a812e29f34019584d61b6b49`。
基线：novel-sound `a7994e27761d6c4d4598d9db3eb6296749cc7618`。
版本冻结 `1.0.207+212`。不新增或修改测试；按本轮最新指令不开任何 PR（含草稿），不合并。

## 实施前固定的单位契约

| legado 原值 | 应用内部／Flutter | 编辑与导入出口 |
| --- | --- | --- |
| 正文字号 sp | 逻辑字号，交给 TextScaler 缩放 | 5–50，步1；保留用户现存字号 |
| `letterSpacing` em | em × 当前正文或标题字号 = logical px | −0.5…0.5，步0.01；现有 px 值先除以字号 |
| `paragraphSpacing` 0–20 | 测量正文字符字高 × 原值 / 10 = logical px | UI 0…2，步0.1；旧像素距转换为比例 |
| `titleSize` 相对增量 | 正文字号 + 0…20 = 绝对逻辑字号 | 旧绝对字号减正文，截到0…20；正文变更后重新求绝对值 |
| `lineSpacingExtra` 0–20 | 原值 / 10 = TextStyle.height | UI 显示 height−1；不复制原始整数 |
| `titleLineSpacingExtra` 0–100 | 原值 / 10 = 标题行高系数 | UI 0…10，步0.1 |
| dp 边距／下划线 | logical px | 按原范围步1；不是物理屏幕像素 |
| 双页枚举0/1/2/3 | 单页／双页／横屏双页／平板或横屏双页 | 显式映射，滚动模式维持单栏 |

## 所有权与阶段

非 EPUB 正文继续在现有 Flutter 排版／锚点管线上扩展。EPUB 原书排版涉及独立渲染及位置投影；先前评估触发的停止条件已由用户批准 Android 先行、保留主要阅读能力的 17–29 人日方案解除。当前已接入 Android 原书管线，其他平台不在本轮。历史估算及当前接线见 [epub-assessment.md](epub-assessment.md)，真实设备验收状态见文末本轮记录。

1. 数据与排版：`ReaderPreferences` 的新增预设属性统一放入 `style: ReaderConfigValues`；旧能力继续通过现有强类型属性访问。预设列表及书级容器独立保存。保留主题切换共用布局、图片遮罩等现有行为。
2. 菜单与悬浮：10候选默认4格，最多8格；搜索／替换／本章校对保留独立快捷区，顶栏和档案布局保留。全局菜单对象集中存储28个全局偏好，不为单项增加SP键。
3. 高级样式：页眉页脚、整行线、全局规则文件、预设规则绑定。图片占用正文高度，走排版重算与源偏移恢复。
4. 内容／人物／AI／EPUB：书级内容对象，人物资料与独立标记对象，AI能力入口，EPUB每书hash键。
5. MuMu验收：逐阶段改前改后截屏；数值、独立标题、分段、页眉页脚图片各验分页及源锚点。只截屏，不录屏。

恢复当前预设仅恢复选中预设；恢复全部预设重建默认预设集合和选择态。均不删除人物、规则、书籍、全局偏好或本书已保存的独立样式。

不移植 `shareLayout`、旧 `Config.highlightRules` 或无有效读取的 `readFloatingFollowAppNight`。

## 验收与清理记录（实施中补全）

MuMu serial `127.0.0.1:16384`。原设置：`screen_off_timeout=60000`，`accelerometer_rotation=1`。
原安装包：`com.fqapp.fqapp.mod.debug`、`com.fqapp.fqapp.mod`。
截图目录：`%TEMP%/reader-port-evidence-20261207`。

## 2026-12-07 首轮续接记录（历史：从 `3a556178` 保存快照至 `691977ce`）

本节保留首次保存、编译及当时清理结果。下列“未接入”“等待选择”“没有安装”及 MuMu 已关闭均属于该历史阶段，不能作为后续 Android EPUB 管线或本轮设备状态的结论；当前结果见文末。

### 1. 变更摘要（分阶段）

| 阶段 | 本轮改动与当前状态 | 主要文件／定位符号 |
| --- | --- | --- |
| 先保存全部原有工作 | 已创建并推送 `reader-port-wip`，保存提交 `3a55617829ed34c7032fc8896e6083d74b721b19`；79 文件，未包含测试改动。后续修复另行提交，不把保存快照称为功能交付。 | 分支 `reader-port-wip` |
| 先跑通编译 | 修正缺失的正文编辑／前后段入口、对 void 的 await、选文动作非穷尽 switch。首个及合并 AI／插图接线后的 ARM64 debug APK 均构建成功；最后复核也无静态问题。构建结果不等于功能验收。 | `reader_page_configuration.dart`、`reader_page_selection.dart` |
| AI 请求、存储与展示 | 人物候选逐条审阅、编辑、确认保存；保留现有手工字段。场景图独立保存并接入正文、显示／隐藏、高度及图库落点。AI 朗读由应用级单例持有播放器，展示真实位置／时长，支持暂停、续播、拖动、停止及本机进度恢复。请求继续使用现有凭据、授权、预算预占／结算与账本；提供商真实请求尚未验收。 | `reader_ai_features.dart`、`reader_ai_narration.dart`、`reader_ai_features_sheet.dart`、`reader_chapter_layout.dart`、`reader_illustration.dart` |
| 数据与朗读修复 | 本地正文覆盖统一由 `ReaderStyleStore.chapterContentEdit` 解析；章节加载、搜索、迟到刷新、补图及跨章 TTS 优先消费。保存递增缓存版本，并停止同书旧 TTS。前后段复用当前 TTS，不再因导航重建引擎；目标偏移排除标题与图片，定位不依赖句高亮开关。 | `reader_style_store.dart`、`reader_page_chapter_loading.dart`、`system_tts.dart`、`audio_playback_scope.dart`、`reader_page_listening_launch.dart` |
| 插图重排一致性 | 图片只进入显示布局，源 block、源长度和段落 textId 保持稳定。场景变化保存源锚点；joined 邻章携带实际场景版本，滚入旧缓存会重建。段落划线与笔记定位统一使用稳定 ID。 | `reader_page_progress.dart`、`reader_page_joined_content.dart`、`reader_joined_scroll.dart`、`reader_page_selection.dart`、`reader_page_book_panel.dart` |
| EPUB 八开关 | 已有配置与 UI，没有真实原书渲染消费者。不可达原型不计完成；不注册插件或接通原型。Android 保留主要阅读能力估算 17–29 人日；明确缩减范围方案 8–14 人日，其他平台额外 12–25 人日。等待用户选择后才能继续。 | [EPUB 原书排版评估](epub-assessment.md) |
| 菜单、MuMu 与 PR | 选文搜索／替换／AI／浏览器／分享等入口已补穷尽分支及能力条件；字典无消费者则隐藏。完整菜单检查、逐阶段对照截图、持久化复开、分页及锚点验收未通过。验收门槛未达到，不开草稿 PR。 | `reader_page_selection.dart`、`reader_page_full_search.dart`、`reader_full_search_panel.dart` |

### 2. 清理项

- 删除阅读页只读取、没有消费者的 `_epubLayout` 字段和两处读取；不删除 EPUB 书级存储或设置界面。
- 移除 AI 面板独占播放器及关闭面板即销毁的路径；人物生成不再自动批量写库。
- 删除正文覆盖的重复 map 解析；搜索、刷新、TTS 共同使用 store getter。
- 划线保存／定位不再把插入图片后的显示序号当源段落身份。
- 移除 Flutter 自动加入、与任务无关的 `analysis_options.yaml` 排除项。版本声明仍为 `1.0.207+212`，测试资产未修改，未运行本地测试或全量套件。
- MuMu 收尾重新完整枚举 51 个已安装包，fqapp 为 0 项，无需再次执行卸载；再次核验灭屏 `60000`、自动旋转 `1`，无需写设置。关闭虚拟机及主界面后，Manager 返回 Android／进程均未启动。完整日志与包清单见下表。

### 3. 真实路径验证记录

**构建与静态检查只证明工程可编译或接线可分析，不作为功能验收证据。**

| 检查 | 记录与结论 |
| --- | --- |
| 首次成功构建 | `FQAPP_COEXIST=true`、`FQAPP_DEBUG_APPLICATION_ID_SUFFIX=.debug`；`flutter build apk --debug --no-pub --target-platform android-arm64 --split-per-abi` 返回 0。日志 `%TEMP%/reader-port-build-retry-20261207.log`，工具返回产物 `build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk`。该记录早于最终 AI 合并，不冒充最终复建。 |
| 首次合并静态检查 | `%TEMP%/reader-port-integrated-analyze-20261207.log`：1 unused-import warning、1 null-aware info；已去除无用 import，并继续修复与复核。 |
| 最终合并检查与复建 | 最终两处 info 已修复；`dart analyze lib/pages/reader_page.dart lib/services/reader_ai_features.dart lib/widgets/reader/reader_joined_scroll.dart` 返回 `No issues found!`。同一会话随后复建 APK，exit 0，Gradle 99.7 秒。日志 `%TEMP%/reader-port-reviewed-analyze-20261207.log`、`%TEMP%/reader-port-reviewed-build-20261207.log`。仅剩既有插件 KGP 迁移警告，没有编译错误。 |
| 版本及产物核对 | 基线和当前 `pubspec.yaml` 都为 `1.0.207+212`，`android/local.properties` 为 `flutter.versionCode=212`。`aapt dump badging` 得到 `com.fqapp.fqapp.mod.debug`、`versionName=1.0.207`、`versionCode=2212`；ARM64 split 使用 Flutter 的 ABI×1000+基础构建号规则，未改源码版本。最终产物仍为 `build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk`。没有安装此次新 APK。 |
| MuMu 真实状态 | ADB 曾显示 `offline`，后续连接失败或设备消失；Manager 返回过 `is_android_started=false`。曾恢复至启动完成，但后续会话仍不稳定，原因未确认。 |
| 截图与验收样本 | 已准备 6 章、每章 64 段、带唯一“锚点N-NNN”的本地 TXT，放在 Download。文件选择未成功完成，不计导入通过。`stage0-before.png` 是应用设置页，不是阅读页基线；没有合格的阅读页改前／改后截图。 |
| MuMu 最终清理（15:48） | ADB 完整枚举与复查均返回 51 个包、fqapp 0 项；`screen_off_timeout=60000`、`accelerometer_rotation=1` 各重复读取确认。`shutdown` 与 `main close` 均 exit 0；随后 `info --vmindex all` 的 `is_android_started/is_process_started/is_main` 均为 false。日志 `%TEMP%/reader-port-evidence-20261207/cleanup-confirmed-20261207.log`，完整清单 `packages-before-cleanup.txt`、`packages-after-cleanup.txt`。未改 VM CPU／内存设置，未录屏。 |
| 未执行的真实用户路径 | 未证实人物请求／候选保存、图像请求／正文展示、AI 音频实际播放／恢复、取消账本结算；未证实预设复开、独立标题、标题分段、页眉页脚图片占高、分页及源锚点保持。 |

### 4. 遗留风险与阻塞

1. **EPUB 渲染及源位置投影是最大移植量。** 按用户第 3 步要求，达到重写管线门槛即停下，先给工作量估算并等待确认。建议 Android、本地无 DRM 的可重排 EPUB 先行，保留 AI／替换／朗读／选择主路径；不默认采用有功能损失的缩减方案。
2. **AI 真实提供商与播放器路径仍需设备验收。** 静态上已接现有授权／预算／账本，但未确认实际服务商响应与取消后记账。图片和语音无对应费率时费用保持“未知”，不能宣称准确金额封顶。AI 语音不伪造句子或角色时间轴。
3. **排版与锚点验收尚未完成。** 独立标题、分段及页眉页脚图片会改可用高度；joined 缓存、正文图片与替换还会改变显示坐标，必须分别用源锚点、复开和真实截图验证。本轮仍是 WIP，未达到全量严格移植完成或开草稿 PR 的门槛。

构建协调：最后一轮构建结束后已通知 noble-sheep；其 #612 定向测试／二分也已报告结束。15:52–15:53 的全机进程检查未见活动 Flutter／Gradle／native 构建；仅有本工作区已于 15:43 标记 idle 的 Gradle daemon，以及前一天启动、父进程已不存在且无 CPU 增长的 shrewd-dingo 遗留 flutter_tester。未终止其他工作区进程，未改其工作树。检查记录 `%TEMP%/reader-port-prepush-process-check-20261207.json`；本轮不再启动构建。

## 2026-12-07 末轮续接验收（`1ba9eb7c`，仍未全量通过）

### 1. 变更摘要（分阶段）

- **状态续接。** 本会话从 `unique-jellyfish`／`reader-port-wip` 继续，开始时本地及远端头均为 `1ba9eb7cf5b30c543cd196d7c26090a105918dfe`，仅本目录三份文档有未提交修改。MuMu 当时仍在运行，ADB `127.0.0.1:16384` 在线，安装包为 `com.fqapp.fqapp.mod.debug`；样书仍在书架上。没有活动 Flutter／Gradle／native 构建，本轮未启动构建，也未终止另一工作区的遗留 `flutter_tester`。
- **标题与图片。** 旧会话批次 `75644` 返回 `Unknown process id`，未取回原会话输出；改用落盘截图、当前设置及 CRC 校验过的 Hive 快照核实。补做独立标题字号变化、页眉／页脚系统图片选择、正文视口及分页观察。
- **纯图与边界。** 补做纯图章显示、图片预览、媒体章往返和冷启动复开；另确认了反向进入文字章落在章首的失败，未把局部媒体章通过扩大为跨章边界全部通过。
- **AI 前置检查。** 应用“测试连接”实际提示“请先填写 API Key”；人物、场景图和朗读路由均未配置。未发起人物／图片／音频生成，真实播放和取消记账仍阻塞。
- **文档保存。** 同步修正历史阶段与当前接线的归属，保留 NG 精确消费者的有限静态比较。本次只修改三份文档；版本仍为 `1.0.207+212`，未新增、修改或运行测试，不开任何 PR（含草稿），未推送。

### 2. 清理项

- 将首轮记录的历史范围明确为 `3a556178` 保存快照至 `691977ce`，不再把后续编译／AI 修复全部归入保存快照。
- 历史“尚未接通／等待批准／没有安装／MuMu 已关闭”均保留阶段限定；当前 Android 接线、设备观察与未通过项分别记录。
- 本轮取证只输出提供商名称、host、凭据是否存在及请求／用量文件大小，没有输出或保存 API Key 明文。未改动其他工作区。
- **设备收尾已完成。** 三份文档先保存为本地提交 `3e989573`，随后于终端时间 `2026-12-07 21:27–21:28（UTC+08:00）` 重新枚举全部用户及完整包列表。仅用户 0，唯一 fqapp 包 `com.fqapp.fqapp.mod.debug` 卸载返回 `Success`；卸载后完整包列表无 fqapp。没有沿用 15:48 的旧清理结论。
- **临时设置已复核。** 收尾前后 `screen_off_timeout=60000`、`accelerometer_rotation=1` 均与原值一致，无需重复写入。本轮没有修改 MuMu CPU／内存配置。
- **MuMu 已关闭。** `shutdown` 仅执行一次，首次观察为 `stopping`，随后确认停止，再执行 `main close`。最终 `is_android_started=false`、`is_process_started=false`、`is_main=false`，MuMu 主窗口、设备和 VM 进程均消失；ADB 残留项为 `offline`。保留宿主后台服务，未终止其他工作区遗留的 `flutter_tester`。最终进程检查未见活动 Flutter／Gradle／native 构建，本轮没有启动构建。
- 本轮收尾证据为 `cleanup-device-20261207-212718-610.json`、`cleanup-shutdown-20261207-212746-692.json`、`cleanup-confirmed-20261207-212827-389.json`；包含卸载前后完整包列表、原设置复核、单次关机结果及最终进程状态。未覆盖此前清理证据或删除其他工作区文件。

### 3. 真实路径验证记录

所有文件名均相对于 `%TEMP%/reader-port-evidence-20261207`；这是本机临时取证目录，未把 APK、截图或 Hive 数据提交到仓库。Hive 读数来自固定目标书 ID `local_1796642152728967_bc5bcaee` 的最后一帧，相关快照均完整扫描且 CRC 有效；它们证明保存的输入输出，不等于全部渲染语义正确。

| 检查 | 实际输入／输出及结论 | 主要证据 |
| --- | --- | --- |
| 被测产物身份 | 已安装 `base.apk` 与留存 `reader-after-android-epub-f99132ff-wip.apk` 的 SHA-256 均为 `ac2f080ab40ecea3ef599f5b62a46cd1b01ba3ffc15126e592466fba2fc22667`。文件名中的 `f99132ff-wip` 不能单独作为代码版本证明；另核实包内 `assets/reader_epub.js` 与当前源码一致，且 `1ba9eb7c` 所改的全部 11 个 Dart 文件完整源文本均存在于该 debug APK 的 `kernel_blob.bin`（仅统一 CRLF／LF）。这确认了相关 JS／Dart 内容；未以此声称 Kotlin 字节码逐文件相等或构建可复现。 | `apk-source-comparison.json`；包内 JS SHA-256 `e51b3dd4af26baeea5996c6f05055845525b9dccf92b4e6cdf1c342937b22c23` |
| 样书与 publication | 书架有同名旧 7 章样书和重导入的 8 章样书，本轮始终使用上述目标 ID 的 8 章书。私有目录保留 `source.epub`、8 个章节缓存及 `epub-document-v2`；publication 为 version 2、8 sections、20 resources。 | `sample-still-on-shelf.png`、`epub-catalog-eight-spine.png`、`publication-verification.json` |
| 八开关对照及普通复开（前轮留存） | 16 张正文开／关对照已取得，不能据此宣布全链路通过。普通复开前后记录均为 chapter 0、`positionVersion=2`、`textOffset=499`、`position=1200`、`maxScroll=11380`；对应截图与持久化结果保留。 | `epub-*-on/off.png`、`position-before-reopen.json`、`position-after-reopen.json`、`epub-position-before-reopen.png`、`epub-position-after-reopen-ready.png` |
| 标题分段批次恢复 | `titleSegType=1` 已保存于本书独立样式。分段前后 chapter 0、`positionVersion=2`、`textOffset=3282`、`position=6600`、`maxScroll=11380` 一致，续接画面仍显示 `锚点1-028/1-029`。通过的是本样本此切换的位置保持；旧 session 原始输出未恢复。 | `history-before-segment.hive`、`history-after-segment.hive`、`epub-segment-mid-after.png`、`resume-new-session-current.png` |
| 独立标题字号与锚点 | 本书已启用独立样式，先前 `title=false` 的设置与章首对照留存。本轮从相对 `+10 pt` 改为 `+11 pt`（正文 18、绝对标题 28→29），再次离开设置后记录仍为 chapter 0、源偏移 `3282`、滚动 `6600`。之后从私有配置确认独立标题 29、默认预设标题仍 22。通过的是这次字号修改的保存与中段位置保持；未覆盖所有标题分段／隐藏／图片组合。 | `epub-independent-title-override-setting.png`、`epub-independent-title-top.png`、`independent-title-reflow-mid.png`、`history-after-independent-title.hive` |
| 页眉／页脚图片占高 | 分别通过系统文件选择器选择 `reader-port-tip-image.png`，原始尺寸 `720×420`，私有文件路径及 enabled、宽高均已保存。Android UI 层级的正文视口从 `[0,36][900,1526]`（高 1490）变为页眉图后的 `[0,516][900,1554]`（高 1038），再变为双图后的 `[0,516][900,1074]`（高 558）；本章总页数为 `20→29→56`，主代理看图确认两张图实际位于正文外。图片占高、分页变化与持久化生效。 | `header-image-selected-state.png`、`header-image-outer-settings.png`、`header-footer-images-reader.png`、`header-footer-images-no-menu.png` |
| 图片重排后的源位置 | 加页眉图后保存的页首源偏移 `3282→3144`、滚动 `6600→9600`、maxScroll `11380→16780`；双图后源偏移为 `3125`、滚动 `18600`、maxScroll `32980`。可见分页起点发生变化；尚未证明原目标源字符仍完整可见，不能报告“图片重排源锚点完全未变”或该项严格锚点验收通过。 | `history-header-image.hive`、`history-both-images.hive`、`images-middle-anchor-before-navigation.png` |
| 纯图章与媒体锚点 | 从目录进入第 7 章（canonical 仅一个 `image` block，另有应用合成标题），第一页显示标题，下一页 `2/2` 实际显示原图；保存为 chapter 6、`positionVersion=2`、`textOffset=4`、`position=maxScroll=580`。向后跨到第 8 章 `1/2`，反向回第 7 章仍为 `2/2` 和源偏移 `4`。图片点击能打开原图预览，关闭后源偏移仍为 `4`。该媒体章往返及预览路径通过。 | `pure-image-last-page.png`、`boundary-image-to-svg.png`、`boundary-back-to-image-last.png`、`pure-image-tap-action.png`、`history-pure-image.hive`、`history-media-return.hive`、`history-media-reopened.hive` |
| 双图设置及媒体冷启动复开 | force-stop 后冷启动出现 `backend failed to start (startup timeout)`；“离线阅读”进入离线缓存页，没有直接恢复本地导入样书。返回并执行一次“重试”后首页恢复，从书架打开目标书，仍显示纯图章 `2/2`、双图片和源偏移 `4`。只计重试成功后的媒体恢复，不能计无障碍冷启动通过。 | `media-restart-ready.png`、`media-reopen-retry-state.png`、`media-anchor-after-cold-reopen.png`、`media-preview-return.png`、`history-media-reopened.hive` |
| 反向进入文字章（失败） | 在第 7 章 `1/2` 向前一章滑动，实际进入第 6 章 `1/56`，显示 `锚点6-001`；预期连续反向翻章应落第 6 章末页。这项未通过，代码尚未修改。 | `boundary-pure-image-to-text-last-ready.png`、`text-chapter-backward-boundary-confirmed.png` |
| AI 凭据及路由前置检查（阻塞） | 设置中有一个 DeepSeek／`api.deepseek.com` profile、模型 `deepseek-flash`、0 个费率 profile；三个安全存储文件均未发现对应凭据槽。更直接的应用真实路径证据是点击“测试连接”后 UI 提示“请先填写 API Key”，在发请求前返回。AI 功能面板的人物、场景图、朗读均显示“尚未配置”，本书图库 0 张。 | `ai-provider-preflight.json`、`ai-credential-preflight.json`、`ai-features-preflight.png`、`ai-connection-preflight-no-key.xml` |
| AI 请求／播放／取消账本 | 前置条件不成立，未发起真实生成，未播放 AI 音频，也没有可执行的在途取消。`ai_requests_v1.hive` 和 `ai_usage_aggregate_v1.hive` 均为 0 字节，不能把空账本写成“取消结算通过”。未承诺未知费率下的金额上限。 | 本轮设备文件大小读数、`ai-ledger-preflight.json` |

### 4. 遗留风险与阻塞

1. **反向文字跨章失败。** 静态追踪中 Dart、平台表面与 Kotlin 均把章末 `-1` 传给 JS；[reader_epub.js:694](../../android/app/src/main/assets/reader_epub.js#L694) 却把启动 `savedOffset` clamp 为 0。布局未完成时，[scheduleReflow:518](../../android/app/src/main/assets/reader_epub.js#L518) 可以使用这个 0 启动新 `settle`，递增 generation 并取消原 `settle(-1)`，从而落章首。该竞争路径可成立，但本次具体是 font、image、stylesheet 还是 resize 触发尚无运行时证据。最小候选是首次布局完成前保留负值章末哨兵；本次文档提交未实施该代码修复，仍需修复与 MuMu 复验。
2. **页眉／页脚图片严格锚点验收未通过。** 实际占高及分页已证明，但保存的页首偏移改变，缺少目标字符可见范围的完整核验；标题、图片、分段叠加仍需继续验收。
3. **AI 缺凭据与能力路由。** 需要在应用安全存储中配置可用凭据，并选择实际支持人物提取、图像和音频的提供商／模型，才能继续真实请求、播放和取消结算；现有 DeepSeek profile 不证明具备这三项能力。费用保持未知时不得承诺金额封顶。
4. **冷启动与验收覆盖仍有限。** 本轮首次冷启动后端超时，重试成功，原因未确认；MuMu 不等于物理真机。纯 SVG 章末页、普通文字章最后一页与双向边界、选择／划线、内部链接、替换、TTS 跟随、自动阅读及其他组合未在本轮完整验收。16 张截图、相关代码存在和历史构建均不能抵消这些缺口。

最终状态仍为 WIP；本轮不创建任何 PR，未推送。设备收尾已完成，实际结果及证据见本节“清理项”；功能未通过项仍需后续修复或补齐外部前置条件。

## 2026-12-08 正确包回归与严格锚点结论（`313b34c8`，严格锚点不通过）

### 1. 变更摘要

- **修复归属。** 已推送的修复为 `313b34c81869b05c3a8ca31718c91738bc98c0a5`，只修改 `android/app/src/main/assets/reader_epub.js`（+3/−1）：`boot()` 保留负值章末哨兵 `-1`，并将规范化后的 `savedOffset` 传给首轮 `settle()`。`ReaderEpubPlugin.kt` 未改。本次续接没有再次修改实现、重建或安装 APK，只补本文件的验收记录；分支保持 `reader-port-wip`，不动 `master`。
- **排除错包假阴性。** 先前“修复后仍进入第 6 章首屏”的回归实际使用了旧包 `com.fqapp.fqapp`，不能作为 `313b34c8` 修复失败的证据。本轮始终使用已核实的 `com.fqapp.fqapp.mod.debug`，版本 `1.0.207+212`（ARM64 split versionCode `2212`），包内 JS SHA-256 为 `932a30954afe0badcefdbbc7a7af734c8ea940a964db4fc2ed0c0fc6bdc39105`；沿用既有产物核验，没有重复构建。12 月 7 日修复前的原始失败仍保留为历史记录。
- **本轮结论。** 正确包的反向文字跨章、纯图章 `2/2`／源偏移 `4` 与媒体章往返均通过，且补验了双图设置组合。`measure(3282,3283)` 已取得完整字符矩形；先加页眉、再加页脚后原目标落在下一页，严格锚点明确**不通过**，不再记为“缺少测量／未验证”。未新增、修改或运行测试，本轮不做 AI 验收，不创建任何 PR（含草稿）。

### 2. 清理项

- 开始操作前以及收尾时只读检查本机进程，未发现其他工作区的活动构建；本次续接没有启动应用构建。其他工作区遗留 `flutter_tester.exe` PID `2544` 和 Gradle daemon PID `15396` 均保留，未终止。
- 收尾前多次查询 Paseo 当前 host `srv_gaIDzX4nRAsm`（包含后台工作区），活动代理只有本会话 `e3dbc717-35da-47bb-855a-75521cdb279d`；结合隔壁已明确释放资源的交接与进程检查，未发现其他工作区继续使用 MuMu，因此执行本轮全局清理。
- 旧 DevTools 转发仍指向已退出 PID `4916`，本轮绑定正确包进程 `6353`。通过 JDWP 临时调用 `WebView.setWebContentsDebuggingEnabled(true)`，用 CDP 条件断点记录运行事件，没有修改包内代码或注入替代修复；收尾已调用 `false`，断开捕获服务，移除本轮 `9311`、`9313`、`9314` 转发。最终 `9311–9314` 无监听，ADB 无残留转发。
- 终端时间 `2026-12-08 01:46–01:47（UTC+08:00）`，重新枚举唯一用户 `0` 及完整包列表，将灭屏超时 `1800000→60000`，读回 `60000`；自动旋转保持 `1`。`com.fqapp.fqapp.mod.debug` 与 `com.fqapp.fqapp` 分别卸载返回 `Success`，卸载后完整包列表无 fqapp。
- MuMu VM `0` 只执行一次 `control --vmindex 0 shutdown`，确认停止后执行 `main close`。最终 `is_android_started=false`、`is_process_started=false`、`is_main=false`，主界面、设备与 VM 进程均退出；ADB 残留项为 `offline`。未关闭宿主后台服务或修改 CPU／内存配置。
- 留存 `cleanup-before.json`、`cleanup-device.json`、`cleanup-shutdown.json`、`cleanup-confirmed.json`，以及卸载前的固定目标书 Hive 快照。两张过早抓取的转场截图 `dual-images-sixth-backward.png`、`dual-images-media-return-last.png` 不用于验收；采用后补的 `*-stable.png` 与对应 UI 树。

### 3. 真实路径验证记录

本节文件均位于 `%TEMP%/reader-port-evidence-20261208`；截图、原始事件、运行脚本与 Hive 快照留在本机，不提交到仓库。正确 debug 包的 8 章目标书 ID 为 `local_1796652020532619_7dc253ee`，与旧包／历史安装的书 ID 分开记录。章节 `section` 为从 0 开始的索引。原始事件为 `correct-package-runtime.jsonl`，带原始行号的摘录为 `runtime-selected-events.json`。

| 路径 | 实际结果及结论 | 证据 |
| --- | --- | --- |
| 第 7 章首页反向进入未加载的第 6 章，无页眉页脚图 | 实际滑动跨章。`boot(offset=-1,savedOffset=-1,section=5)` → `settle(-1,prepare)` → `scheduleReflow(font,savedOffset=-1,busy=true)` → `settle(-1,font)`。首轮 `prepare` 被 generation 2 替代后仍保留章末目标，没有 `settle(0)` 抢占。最终 `ready/position` 为 `pageIndex=19,pageCount=20,offset=5563,endOffset=5798,scroll=maxScroll=11380`，截图显示 `锚点6-047/6-048`。**通过。** | 原始事件；`correct-sixth-backward.png/.xml` |
| 双图组合反向文字跨章 | 从目录进入第 7 章 `1/2`，反向滑入第 6 章；`boot(-1)`、首轮 `settle(-1)` 均保留哨兵。首次 ready 后字体重排使用实际非负页首偏移 `5681`，最终仍为 `pageIndex=55,pageCount=56,offset=5681,endOffset=5798,scroll=maxScroll=32980`。稳定截图及 UI 树显示 `56/56`、`锚点6-048`。**通过。** | 原始事件；`dual-images-sixth-backward-stable.png/.xml` |
| 纯图章与媒体往返 | 实际翻到第 7 章原图页，进入第 8 章首页后反向返回。无图及双图两种设置下，返回均为 `pageIndex=1,pageCount=2,offset=4,endOffset=5,scroll=maxScroll=580`；双图稳定画面中正文原图位于页眉／页脚图片之间。**纯图 `2/2`、媒体往返与源偏移 `4` 通过。** | 原始事件；`dual-images-media-return-stable.png/.xml`；`history-before-cleanup.json` |
| 媒体持久化读数 | 复制正确包 `app_flutter/history.hive` 后只解析上述固定书 ID；完整扫描 `19557` 字节、`41` 帧且 CRC 有效。媒体返回记录保存 chapter `6`、`positionVersion=2,textOffset=4,position=maxScroll=580`；末次文字章记录为 chapter `5`、`textOffset=5681,position=maxScroll=32980`。这些是本轮真实保存结果，不扩大为冷启动恢复通过。 | `history-before-cleanup.hive/.json` |
| 严格锚点定位及图片重排 | 先调用阅读器现有 `goTo(offset=3282)` 建立基线，确认目标可见；随后通过设置及系统文件选择器依次加入同一 `720×420` 图片，加入后未重新执行 goTo。正文 CSS 视口为 `600×993→600×692→600×372`，UI 树物理视口为 `[0,36][900,1526]→[0,516][900,1554]→[0,516][900,1074]`，页数 `20→29→56`。页眉单图目标完整可见；继续加页脚后目标在下一页。**严格锚点不通过。** | 下表；`strict-anchor-conclusion.json`；`both-images-reader-final.png/.xml` |

`3282–3283` 映射到 `fq-epub-30` 文本节点中的字符“锚”（上下文“中文字与重新打开后的原文锚点”），线性源范围 `3203–3320`，节点内索引 `79`。判定采用字符的全部 `rects`，要求每个矩形四边完整位于正文视口；没有把“能映射”“纵向相交”或页首偏移本身当作通过依据。

| 状态 | `measure(3282,3283)` 完整矩形（CSS px，left/top/right/bottom） | 正文视口（CSS px） | 结论 |
| --- | --- | --- | --- |
| 无图片基线，滚动 `6600` | `(30,234.5833,57,270.5833)`，`27×36`，仅 1 个矩形 | `[0,0]–[600,993]` | 完整可见 |
| 页眉单图，滚动 `9600` | `(30,429.5833,57,465.5833)`，`27×36` | `[0,0]–[600,692]` | 完整可见 |
| 页眉＋页脚，滚动 `18600`；关闭菜单并稳定后复测 | `(630,234.5833,657,270.5833)`，`27×36` | `[0,0]–[600,372]` | **不通过：left/right 均越过视口右侧，目标在下一页** |

按 `devicePixelRatio=1.5` 和 WebView 屏幕原点 `(0,516)` 换算，失败字符完整矩形为物理坐标 `(945,867.875)–(985.5,921.875)`，正文物理视口右边界只有 `900`。运行事件同时显示：页眉后的页首为 `3144`，加入页脚后 `boot/settle` 用 `3144` 恢复，最终页首为 `3125`、可见源范围 `3125–3203`，原目标 `3282` 不在其中。这证明本轮连续两次图片重排没有保持原目标字符；不等于章末哨兵修复失败。完整测量分别见 `strict-baseline-positioned.json`、`header-only-anchor.json`、`both-images-anchor-final.json`。

### 4. 遗留风险与阻塞

1. **严格锚点已有明确失败证据，尚未修复。** 连续加入页眉、页脚图片时恢复目标随页首更新，原目标 `3282` 丢出正文视口；后续需要处理连续重排中锚点目标的保留，再在相同真实路径复验。本轮按最新步骤完成测量及结论记录，没有将其改写为通过。
2. **验收未全过，继续 WIP。** 正确包的章末与媒体回归通过不能抵消严格锚点失败；不创建草稿 PR，不做 AI 验收，不宣称全量移植完成。历史 AI 凭据／能力路由、冷启动及其他未覆盖路径的缺口仍保留，未在本轮重测。
3. **设备证据仅覆盖 MuMu。** 未运行物理真机验收。清理已完成，两个包及设备内安装数据已移除；后续复验需重新安装与准备样书、双图设置。本次文档变更留在工作树，未提交或推送。

## 2026-12-08：严格锚点修复与重验（本轮）

### 1. 变更摘要与修复阶段

- 根因已沿 JS → Dart → 下一次 boot 的真实偏移契约定位：`report()` 无条件将 `savedOffset` 替换成 `visibleBounds()[0]`；Dart `_onEpubPosition()` 保存这个页首，再传入下一轮 WebView prepare。因此页眉后目标从 `3282` 变为页首 `3144`，加入页脚时已经无法恢复原字符。
- 本轮仅修改 `reader_epub.js`：`go(offset)` 记录明确请求的目标；`report()` 在该目标仍属于当前可见源范围时保留目标，只有离开范围后才以新页首更新。嵌入式路径继续使用原页首逻辑；没有改 boot 章末哨兵、媒体投影、纯图分页或 Kotlin。分页参考仍来自 `visibleBounds()` 与现有页码／滚动位置。
- 未新增、修改或运行测试。`node --check` 与 `git diff --check` 通过；此处仅记录语法与补丁检查，功能结论待正确包的真实 MuMu 路径补齐。上节失败证据保留为修复前记录。

### 2. 修复后真实路径验证记录

以下是本轮最新结论，覆盖上节“严格锚点尚未修复／尚未通过”的当前状态；上节原始失败与错包假阴性记录仍作为历史证据保留。

- 修复提交 `b2a8862d027116df5cefe9299211c3d029658c95` 已推送并核对远端。该提交合计两个文件 `+58/−1`，其中 JS 为 `+5/−1`、本文记录为 `+53`；没有修改 Kotlin。续接收尾仅补文档与取证，没有再次改实现、构建或安装。
- 前一阶段构建前只读检查无其他工作区活动构建，本工作区串行构建一次成功，使用 `FQAPP_COEXIST=true`、`FQAPP_DEBUG_APPLICATION_ID_SUFFIX=.debug`。正确包为 `com.fqapp.fqapp.mod.debug`，版本 `1.0.207`，ARM64 split versionCode `2212`；APK 内 JS 与源文件 SHA-256 同为 `aec5d2e20b4326eb75a6cc3c6cb5ac245210464353bed03efe0a653c45d88179`。首次冷启动发生后端 startup timeout，重试后进入正常首页，随后重新导入同一份 8 章样书；未修改启动逻辑。
- 证据目录为 `%TEMP%/reader-port-anchor-fix-20261208`，原始事件为 `correct-package-runtime.jsonl`。目标书 ID 为 `local_1796666660457814_cc4accb`，与历史安装分开。全部截图、原始事件及 Hive 快照仅保存在本机，不提交仓库。

#### 严格锚点：三阶段均通过

验收采用单独留证的 `sequence2` 连续路径：无图时调用一次现有 `goTo(3282)` 建立目标，之后只通过设置和 Android 文件选择器依次加入页眉、页脚图片（`720×420`），加图后没有再次调用 goTo。第一段操作曾因沿用无图坐标误触翻页，已排除；以下不引用该段作为通过依据。

| 阶段 | `measure(3282,3283)` 完整矩形（CSS px，left/top/right/bottom） | 正文视口（CSS px） | 页码／滚动 | 结论 |
| --- | --- | --- | --- | --- |
| 无图基线 | `(30,234.5833435,57,270.5833435)`，`27×36` | `[0,0]–[600,993]` | `12/20`，`6600` | **通过** |
| 页眉单图 | `(30,429.5833435,57,465.5833435)`，`27×36` | `[0,0]–[600,692]` | `17/29`，`9600` | **通过** |
| 页眉＋页脚 | `(30,234.5833435,57,270.5833435)`，`27×36` | `[0,0]–[600,372]` | `33/56`，`19200` | **通过** |

三次测量均只有一个字符矩形，四边完整位于正文视口。UI 树物理视口依次为 `[0,36][900,1526]`、`[0,516][900,1554]`、`[0,516][900,1074]`。`strict-target-character.json` 再次核实源目标为 `fq-epub-30` 的“锚”字（节点内索引 `79`，上下文“选中文字与重新打开后的原文锚点”）。

事件逐项核对：原始第 `86–89` 行建立偏移 `3282`；页眉阶段第 `93–107` 行 resize、boot、prepare/font settle 与最终 position 均保留 `3282`（revision `6`）；页脚阶段第 `112–126` 行同样保留 `3282`（revision `7`），最终 `pageIndex=32,pageCount=56,offset=3282,endOffset=3321,scroll=19200`。没有改用页首 `3144`。测量、截图及 UI 树分别为 `sequence2-no-images.*`、`sequence2-header-only.*`、`sequence2-both-images.*`；汇总结论为 `acceptance-conclusion.json`。

#### 7→6 反向文字跨章：启动事件与稳定画面一致，通过

沿用前一阶段实际手势进入尚未打开的第 6 章，不重做该路径。此次逐项读取原始事件并保存 `cross-chapter-startup-audit.json`：

| 原始行号 | 事件与实际值 |
| --- | --- |
| `147–149` | 第 7 章 `section=6` 收到 `turnRequest(direction=-1)`，触发反向 boundary |
| `152` | 第 6 章 `section=5`：`boot(offset=-1,savedOffset=-1)` |
| `153` | `settle(target=-1,reason=prepare)` |
| `155–157` | 字体重排在 busy 时仍保存 `-1`；`settle(target=-1,reason=font)`，没有 `settle(0)` 抢占 |
| `159–160` | generation `2` 执行 `go(-1)` 并 ready，`scrollX=32980,pages=56` |
| `161–162` | `ready/position`：`pageIndex=55,pageCount=56,offset=5681,endOffset=5798,scroll=maxScroll=32980` |

`3282` 是第 1 章严格锚点目标；反向进入第 6 章请求的是章末哨兵 `-1`，不能把两条路径的目标混写。原稳定截图 `sixth-backward-dual.png/.xml` 显示 `56/56`、`锚点6-048`；续接时的只读截图 `resume-current-reader.png/.xml` 仍是同一位置。至此该次启动事件已核对，缺口关闭。

#### 新包媒体往返：截图、事件、Hive 三方一致，通过

保持页眉＋页脚图片组合，从第 6 章末页实际前翻进入第 7 章首页，再翻到纯图章末页，随后进入第 8 章首页并反向返回。所有动作均为设备实际滑动，没有通过 goTo 改写媒体恢复位置。

| 路径 | 截图／UI 树 | 运行时事件 | Hive 固定目标书记录 |
| --- | --- | --- | --- |
| 第 7 章末页 | `media-seventh-last-before.png/.xml`：`2/2` | 第 `182–185` 行：`section=6,pageIndex=1,pageCount=2,offset=4,endOffset=5,scroll=maxScroll=580` | `media-before.hive`／`media-before-hive.json`：episode `6`，`positionVersion=2,textOffset=4,position=maxScroll=580`；完整 `13717` 字节、`29` 帧，CRC 有效 |
| 进入第 8 章首页 | `media-eighth-first.png/.xml`：第 8 章 `1/2` | 第 `190–196` 行：正向 boundary，随后 `section=7,offset=0,pageIndex=0,pageCount=2,scroll=0` | `media-eighth.hive`／`media-eighth-hive.json`：episode `7`，`textOffset=0,position=0,maxScroll=580`；完整 `15136` 字节、`32` 帧，CRC 有效 |
| 第 8 章反向返回第 7 章 | `media-return-seventh-last.png/.xml`：第 7 章 `2/2`、正文原图位于双图之间 | 第 `201–211` 行：反向 boundary → `settle(-1,prepare)` → `settle(-1,font)` → `section=6,pageIndex=1,pageCount=2,offset=4,endOffset=5,scroll=maxScroll=580` | `media-return.hive`／`media-return-hive.json`：episode `6`，`positionVersion=2,textOffset=4,position=maxScroll=580,progress=0.85`；完整 `16555` 字节、`35` 帧，CRC 有效 |

最终正文 CSS 视口 `600×372`，原图矩形为 `(40,16)–(600,356)`；截图和 UI 树显示原图物理范围 `[60,540][900,1050]`，位于正文 `[0,516][900,1074]` 内。Hive 只解析上述固定书 ID，未输出其他书记录；运行事件摘录为 `media-runtime-selected-events.json`，DOM 读数为 `media-return-runtime.json`。本次三方结果证明新包纯图 `2/2`、源偏移 `4` 与第 8 章往返恢复通过，不沿用旧包结论。

### 3. 清理项（最终确认）

- 开始续接时只读核查：本机无其他工作区活动构建；Paseo 当前 host `srv_gaIDzX4nRAsm`（包含后台工作区）只有本会话 `e3dbc717-35da-47bb-855a-75521cdb279d` 活动。其他树历史 tester PID `2544` 与 Gradle daemon PID `15396` 保留，未终止。
- 此次仅复用正确包进程 `3304` 和既有捕获服务，不构建、不重装、不改测试。验收记录先提交推送为 `03ec99283a4d3d69cd6e132304d46beaee607ced`，当时将清理如实标记为待核查；以下记录随后已实际执行的清理。
- `2026-12-08 02:32（UTC+08:00）` 收尾前再次查询 Paseo（包含后台工作区及近 12 小时 running／initializing／idle 代理），只有本会话；进程检查没有其他工作区活动构建或其他设备操作，仅有本工作区捕获服务。未发现隔壁继续使用 MuMu，执行最后使用者的全局清理。
- 通过原临时 JDWP 通道调用 `WebView.setWebContentsDebuggingEnabled(false)`，返回明确为 `setWebContentsDebuggingEnabled(false) on onTouchEvent`，留证 `cleanup-webview-debug.txt`。随后 `/stop` 停止捕获服务，移除本轮 `tcp:9311`、`tcp:9314` ADB 转发；未使用 remove-all 或停止共享 ADB server。
- 枚举设备用户，仅用户 `0`；完整包列表当时只含 `com.fqapp.fqapp.mod.debug`，旧包 `com.fqapp.fqapp` 已不存在。将灭屏超时 `1800000→60000` 并读回 `60000`，自动旋转仍为 `1`。卸载正确 debug 包返回 `Success`；再次读取完整包列表已无 fqapp，两个指定包均不存在。没有将旧包的“已不存在”误写为本轮卸载成功。
- MuMu VM `0` 只执行一次 shutdown，读回 Android 与 VM 进程均停止后，再执行 `main close`。`02:34:30` 最终确认：`is_android_started=false,is_process_started=false,is_main=false`，主界面／设备／VM 进程与本轮捕获／JDI 进程均无残留；本轮 `9311–9314` 无监听，ADB 转发列表为空。其他树 tester PID `2544` 与 Gradle daemon PID `15396` 仍在，未终止；未关闭宿主后台服务或修改 CPU／内存配置。
- 清理前已保存三份目标书 Hive 快照；实际状态见 `cleanup-before.json`、`cleanup-device.json`、`cleanup-shutdown.json`、`cleanup-confirmed.json`。证据及公共 Download 样书、图片保留。此次没有因其他工作区占用而留下的全局清理待办。

### 4. 遗留风险与阻塞

- 本轮指定的严格锚点、反向文字跨章及新包媒体往返均已通过；继续保持 `reader-port-wip`，不动 `master`，不创建任何 PR（含草稿）。
- 设备证据仅覆盖 MuMu；没有物理真机、冷启动位置恢复或 AI 真实提供商验收。本轮不新增、修改或运行测试，不扩大为 EPUB 全量移植已完成。
- 本轮设备清理已完成；应用安装数据已随卸载移除，后续设备验收需要重新安装和准备应用内样书／设置，本机证据可供复查。
