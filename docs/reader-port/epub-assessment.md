# EPUB 原书排版评估与 Android 接线状态

历史评估日期：2026-12-07。项目基线 `a7994e27`，评估起始阅读器移植 WIP `3a556178`，分支 `reader-port-wip`；评估文档及首轮修复后来保存于 `691977ce`。第 1–6 节保留该阶段的结论、估算和证据归属；其中“未接通”“待确认”不代表后续实现状态，原行号仅属于当时读取，不统一作为 `3a556178` 的精确源码快照。当前接线核对以 `1ba9eb7c` 为准，见第 0 节。

**历史结论（`3a556178` 阶段）：8 个开关已有设置界面与按书保存，真实原书渲染消费者当时尚未接入。新增 EPUB 专用 DOM/WebView 排版管线达到先报工作量、等用户确认的边界。** 后续用户已批准 Android 先行、保留主要阅读能力的 **17–29 人日**方案；其他平台不在本轮，不再以等待该批准作为当前阻塞。

历史评估只读取源码与指定 NG 快照，当时没有实际导入 EPUB，没有运行原书渲染、翻页、位置恢复、AI、朗读或选择操作，也没有执行测试。当前源码接线及本轮初步渲染证据分别列于下文，不能把二者扩大为全部功能已验收。版本冻结为 `1.0.207+212`，不新增、修改或运行测试，本轮不开任何 PR（含草稿）。

## 0. 当前接线与初步证据（`1ba9eb7c`）

| 当前源码位置 | 已有接线及边界 |
| --- | --- |
| [imported_book_store.dart:298–315](../../lib/services/imported_book_store.dart#L298)、[reader_epub_document.dart:246–278、330–331](../../lib/services/reader_epub_document.dart#L246) | 新导入复用同一解析结果保存 publication 与原书资源；旧书资源重建也复用现有导入器，并校验章节数和内容 hash。已不再使用历史原型的独立 spine 扫描器；不匹配时明确报错，不静默改写旧缓存坐标。 |
| [reader_page_epub.dart:25–54](../../lib/pages/reader/reader_page_epub.dart#L25)、[reader_page_content.dart:86–90](../../lib/pages/reader/reader_page_content.dart#L86)、[MainActivity.kt:57](../../android/app/src/main/kotlin/com/fqapp/fqapp/MainActivity.kt#L57) | Android 阅读页准备原书文档并选择 EPUB 表面，插件已注册。原文件缺失或准备失败时提示继续使用已保存正文；其他平台不进入本分支。 |
| [reader_page_configuration.dart:362–368](../../lib/pages/reader/reader_page_configuration.dart#L362)、[reader_page_epub.dart:459–505](../../lib/pages/reader/reader_page_epub.dart#L459)、[reader_epub_surface.dart:214–225](../../lib/widgets/reader/reader_epub_surface.dart#L214) | 设置刷新会重载八开关，阅读页将原书 HTML、投影和 features 传入真实表面，不再只是保存偏好。 |
| [reader_epub_projection.dart:115–137、337–350、729–752](../../lib/services/reader_epub_projection.dart#L115)、[reader_epub_surface.dart:353–364](../../lib/widgets/reader/reader_epub_surface.dart#L353) | 已生成 DOM／源坐标五元 runs，并按文档、内容及布局版本过滤迟到事件。存在映射实现不等于所有书籍与重排场景已验证。 |
| [reader_page_epub.dart:291–358、679–705](../../lib/pages/reader/reader_page_epub.dart#L291)、[reader_page_listening.dart:289–290](../../lib/pages/reader/reader_page_listening.dart#L289)、[reader_page_progress.dart:629–650](../../lib/pages/reader/reader_page_progress.dart#L629) | 已接应用选择栏、划线／朗读装饰、朗读跟随和翻页边界；各用户路径的真实验收结果另见本轮实施记录。 |

当前 UI 位于“内容设置 → EPUB 原书排版”（[reader_content_settings_sheet.dart:177–202](../../lib/widgets/reader/reader_content_settings_sheet.dart#L177)）。八项仍默认 `true`、按书 SHA-256 键保存；“恢复本书EPUB默认”删除本书键（[reader_content_config.dart:129–141](../../lib/services/reader_content_config.dart#L129)）。

| 键／当前 UI 名称 | 关闭时的当前行为与验收观察点 |
| --- | --- |
| `publisher`／原书排版优先 | 总开关关闭使其余七类都进入应用覆盖分支，但不重写七项保存值；观察原书风格与应用排版对照。[reader_epub.js:422](../../android/app/src/main/assets/reader_epub.js#L422) |
| `font`／字体 | 应用字体、字重及正常字体样式覆盖原书；用内嵌字体和斜体样本对照。[reader_epub.js:435、441](../../android/app/src/main/assets/reader_epub.js#L435) |
| `size`／字号 | 使用应用正文字号；标题另受标题开关组合影响。[reader_epub.js:436、442](../../android/app/src/main/assets/reader_epub.js#L436) |
| `color`／颜色 | 使用应用文字颜色，链接使用应用强调色；DOM 元素覆盖不等于重置首字伪元素，后者由 `initial` 控制，与下文精确 NG 消费者的职责划分一致。[reader_epub.js:437、443、464](../../android/app/src/main/assets/reader_epub.js#L437) |
| `decoration`／背景与装饰 | 覆盖普通元素的背景图／色、阴影、边框和文字装饰；样书中伪元素彩色背景仍保留，不据此认定该项移植缺口，精确目标策略及静态差异见下文。[reader_epub.js:444](../../android/app/src/main/assets/reader_epub.js#L444) |
| `paragraph`／段落样式 | 覆盖受支持块元素的段距、padding、行高、字距、对齐和缩进。[reader_epub.js:438、445–448](../../android/app/src/main/assets/reader_epub.js#L438) |
| `title`／标题样式 | 覆盖 h1–h6，并消费投影标题 metadata，接应用独立标题及分段；共享正文容器等无法精确映射的情况仍会明确报错。[reader_epub.js:104–132、451–455](../../android/app/src/main/assets/reader_epub.js#L104)、[reader_epub_projection.dart:945–957](../../lib/services/reader_epub_projection.dart#L945) |
| `initial`／首字效果 | 覆盖 `::first-letter`，并启发式处理 dropcap／initial 类；观察首字回归正常，不承诺覆盖所有书籍自定义实现。[reader_epub.js:457–461](../../android/app/src/main/assets/reader_epub.js#L457) |

单项开／关对照应保持 `publisher=true`、其他项为 `true`，只切目标项；总开关另行对照。“开”表示不施加该类别的应用覆盖，仍受其他开关及阅读器视口／图片约束影响。每项对照、持久化复开和恢复默认的通过情况须由实际操作记录证明。

本轮主代理已确认的初步真实路径证据：旧 APK（691）样书正文为纯文本；新版 APK 已安装，重新导入样书后，实际渲染了内嵌字体、紫色正文、背景 SVG、标题装饰和首字效果。关闭 `publisher` 后实际转为应用排版，页数由 20 变为 5。这证明该样书的原书渲染与总开关已有真实消费者，不等于八项开关分别验收通过，也未证明位置恢复、全部交互或 AI 路径已通过。

装饰批次 session `3478` 的结果已取回：装饰关闭时仅 `decoration=false`，其余七项均为 `true`。两张正文截图 `epub-decoration-on.png`、`epub-decoration-off.png` 确实存在，且主代理已看图，确认背景、边框、阴影去掉，伪元素彩色背景仍保留。这记录了该样书的装饰效果与单项覆盖范围；伪元素保留符合下述目标消费者的职责划分，不计为此项移植缺口，也不能把该对照写成完整清除原书装饰或全面验收。

主代理确认八项开关的开／关 **16 张正文对照图已全部拍齐**，其中段落、标题、首字关闭状态的图已由主代理看图。此处只记录已取得对照及已完成的看图范围，不代表复开、位置恢复、标题／图片组合或 AI 等全链路验收通过；这些设备结果及截图归档以 [implementation.md 本轮记录](implementation.md) 为准。

末轮补验仍未全量通过：标题分段和本次独立标题字号变化后的保存源偏移均为 `3282`；页眉／页脚图片实际压缩视口并改变页数，但图片重排后的页首偏移为 `3144/3125`，尚未证明严格目标锚点可见性。纯图章往返、预览及重试启动后的媒体恢复保持源偏移 `4`；反向从纯图章进入第 6 文字章却落章首 `1/56`。AI 连接检查被缺失 API Key 拦住，人物、场景图、朗读路由均未配置，请求／播放／取消结算未执行。被测 APK hash、相关 JS／Dart 内容比对、失败复现和清理记录见 [实施记录末轮](implementation.md#2026-12-07-末轮续接验收1ba9eb7c仍未全量通过)；本次文档保存没有修复反向跨章代码，不开 PR。

### 精确 NG 消费者核对与静态差异

本轮已读取目标提交 `53a8aa68740d5078a812e29f34019584d61b6b49` 的精确本地快照 `%TEMP%/legado-epub-53a8aa68740d-audit-20261207-c9b59fb3/reader.js` 第 **1589–1667** 行，并复核 SHA-256 为 `C5399E1D29E450C3F09345428FE651624C7B52E4E363EA6EC100BEAD000126BA`。以下为该快照与 `1ba9eb7c` 当前消费者的有限静态比较，不代表运行时等价或完整验收。

| 精确目标消费者 | 结论及已观察行为的归属 |
| --- | --- |
| `reader.js:1602–1609` | `color=false` 遍历筛选后的 DOM 元素并设置 `color`，没有在该分支重置 `::first-letter`。 |
| `reader.js:1615–1620` | `decoration=false` 处理 DOM 元素的 border、shadow 与 background，没有在该分支重置伪元素。 |
| `reader.js:1662–1667` | `initial=false` 才添加 `p::first-letter`／`div::first-letter` 重置规则，包含首字颜色和背景。设备上仅 `color=false` 时初字仍红／蓝，以及装饰关闭后伪元素彩色背景保留，均与这项职责划分一致，不能算作 color／decoration 单项移植缺口。 |

| 已确认的静态差异 | 精确依据及比较边界 |
| --- | --- |
| 首字伪元素选择器范围更宽 | 目标 `reader.js:1664` 为 `html body p::first-letter,html body div::first-letter`；当前为 `body *::first-letter`（[reader_epub.js:458](../../android/app/src/main/assets/reader_epub.js#L458)）。 |
| 总开关在当前消费者内联动全部分项 | 当前 `off(key)` 为 `publisher === false || features[key] === false`（[reader_epub.js:94、422](../../android/app/src/main/assets/reader_epub.js#L422)）；目标 `applyFeaturePolicy` 在 `1608–1662` 逐项判断 `features.xxx === false`，此函数内没有相同 publisher OR 条件。仅凭该函数不推断其上游下发是否已做归一化。 |
| 当前装饰分支额外清理文字装饰 | 当前 `decoration` 分支含 `text-decoration: none`（[reader_epub.js:444](../../android/app/src/main/assets/reader_epub.js#L444)）；目标 `reader.js:1615–1620` 的该分支未设置 text-decoration。 |
| 行内首字候选算法不同 | 目标 `reader.js:1595–1600` 在 `p>span/p>b/p>strong/p>em/p>i/div>span` 中按位于父元素文本起始、最多 4 字符、字号至少父级 1.4 倍及 float／initial-letter 筛选，`1654–1660` 再处理候选；当前按 `dropcap`／`drop-cap`／`initial` 类名子串处理元素（[reader_epub.js:459–460](../../android/app/src/main/assets/reader_epub.js#L459)），不使用同一判定。 |

上述差异是后续逐项对齐和真实路径核对的依据，不自动等于全部功能缺陷或已验收结果。

## 1. 历史变更摘要与当时可达性（`3a556178` 阶段）

EPUB 静态评估阶段只产出本评估文档。随后该阶段续接移除了阅读页无消费者的 `_epubLayout` 字段及读取，当时没有接通 EPUB 渲染管线；其他 AI／正文改动另见 [实施记录](implementation.md)。以下路径、源码事实和行号保留历史归属，当前实现以第 0 节为准：

```text
当时已在使用：导入 EPUB → 解析为 ChapterContent → 保存章节文本缓存
        → ReaderPage 加载缓存 → AI/替换组合 → Flutter 排版与阅读交互

当时尚未接通：保留的 source.epub → ReaderEpubDocumentStore 解包资源
        → ReaderEpubSurface → Android ReaderEpubPlugin → reader_epub.js
```

“章节文本缓存”可包含段落、表格、图片等结构化块，并非只剩纯文本；但这一模型没有保留可供原样重放的完整原书 DOM/CSS 排版。

| 历史位置 | 当时的静态事实与影响 |
| --- | --- |
| [imported_book_store.dart:270–280、293–296](../../lib/services/imported_book_store.dart#L270) | 导入结果保存为 `chapter_00000.txt` 等章节缓存；EPUB 还保留 `source.epub`。原文件保留不等于页面已渲染原书。 |
| [imported_book_store.dart:650–685](../../lib/services/imported_book_store.dart#L650) | 按 spine 读取 HTML/XHTML，解析为 `ChapterContent`，随后 `toCacheText()`；原书 CSS 排版未成为该 Flutter 布局的输入。 |
| [reader_page_content.dart:75–78、144–153](../../lib/pages/reader/reader_page_content.dart#L75) | 当时正文执行 `_prepareLayout`，随后创建 `ReaderPagedView` 等 Flutter 正文组件，没有 EPUB 原书表面的选择分支。 |
| [reader_page_configuration.dart:318、358](../../lib/pages/reader/reader_page_configuration.dart#L318) | 当时阅读页向内容设置面板传 `epub: _isEpub`，面板自行读取、保存八开关；刷新复用 `_onReplacementChanged()`，仍只重做内容替换及 Flutter 布局。原来只读无消费者的 `_epubLayout` 字段与读取已移除，当时没有把配置送入原书表面。 |
| [reader_epub_surface.dart:43、60](../../lib/widgets/reader/reader_epub_surface.dart#L43) | 当时的全树引用检查中，`ReaderEpubController`、`ReaderEpubSurface` 仅有自身定义和内部引用，没有页面创建者。 |
| [reader_epub_document.dart:45–46](../../lib/services/reader_epub_document.dart#L45)、[imported_book_store.dart:362–374](../../lib/services/imported_book_store.dart#L362) | 当时解包入口存在，但未被阅读页面调用；历史导入若没有原文件，当时只能继续使用现有文本引擎。 |
| [ReaderEpubPlugin.kt:27–33](../../android/app/src/main/kotlin/com/fqapp/fqapp/ReaderEpubPlugin.kt#L27)、[MainActivity.kt:54–78](../../android/app/src/main/kotlin/com/fqapp/fqapp/MainActivity.kt#L54) | 插件类内部定义了平台视图工厂注册；`MainActivity` 当时没有向引擎添加 `ReaderEpubPlugin`。即使单独创建 Dart 表面，当时的引擎也尚未具备这一注册路径。 |

因此，在该历史阶段的用户路径中，8 个开关全部只有保存与重读，当时不能报告为已经影响原书排版。

## 2. 历史八开关原义与实验消费者

本地配置在 [reader_content_config.dart:129–141](../../lib/services/reader_content_config.dart#L129)：`publisher/font/size/color/decoration/paragraph/title/initial` 全部默认 `true`，使用 `epubLayout.` 加书 URL 的 SHA-256 保存，恢复默认删除本书键。这部分与指定 NG 快照的数据形状相符。

当时的设置界面在 [reader_content_settings_sheet.dart:59–63](../../lib/widgets/reader/reader_content_settings_sheet.dart#L59)。实验表面会将 8 键打包为 `features`，见 [reader_epub_surface.dart:136–147](../../lib/widgets/reader/reader_epub_surface.dart#L136)，但该表面当时不可达。

| 键 | NG 数据原义 | 实验 JS 的静态消费者与局限 |
| --- | --- | --- |
| `publisher` | 原书排版优先，总开关 | [reader_epub.js:76–77](../../android/app/src/main/assets/reader_epub.js#L76)：关闭后令其余 7 类全部进入覆盖分支；代码并未覆盖所有作者 CSS 属性，不能据此认定已完整切换为应用排版。 |
| `font` | 原书字体 | [第 95 行](../../android/app/src/main/assets/reader_epub.js#L95)：覆盖元素 `font-family`、`font-weight`、`font-style`。 |
| `size` | 原书字号 | [第 96 行](../../android/app/src/main/assets/reader_epub.js#L96)：给元素施加正文绝对字号；与保留标题层级、标题开关的组合行为仍需实际验证。 |
| `color` | 原书文字颜色 | [第 97 行](../../android/app/src/main/assets/reader_epub.js#L97)：覆盖文字颜色。 |
| `decoration` | 原书背景与装饰 | [第 98–101 行](../../android/app/src/main/assets/reader_epub.js#L98)：清理背景、背景图、阴影、边框和文字装饰。当时 UI“文字装饰”窄于 NG 原义。 |
| `paragraph` | 原书段落格式 | [第 102–106 行](../../android/app/src/main/assets/reader_epub.js#L102)：覆盖部分块元素的间距、行高、字距、对齐、缩进和 padding；不等于覆盖全部段落排版 CSS。 |
| `title` | 标题特殊样式 | [第 109–116 行](../../android/app/src/main/assets/reader_epub.js#L109)：只识别 `h1`–`h6`，不能覆盖所有用 class、div、span 表达的书内标题。 |
| `initial` | 首字特殊样式 | [第 118–122 行](../../android/app/src/main/assets/reader_epub.js#L118)：通用 `::first-letter` 覆盖与类名启发式。当时 UI“首字下沉”窄于 NG 原义。 |

此表说明的是当时的代码意图及 UI 文案，不能代表第 0 节的当前 UI 或消费者。当时实际阅读路径没有调用这些 JS 消费者，任何一项均未计为已生效。

### 指定 NG 快照证据

本地快照根目录：`C:\Users\ch6vip\AppData\Local\Temp\reader-gap-audit-20261207\app\src\main\java\io\legado\app`。下列路径均相对于该根目录，行号来自本次读取，未用外部网页替代证据：

| 快照文件与行号 | 支持的判断 |
| --- | --- |
| `help\config\EpubLayoutPreferences.kt:13–35` | 8 键名称、原义、默认值、书级 SHA-256 键和恢复默认行为。 |
| `ui\book\read\config\EpubLayoutSheet.kt:71–86` | 总开关与 7 个原书样式开关；设置改变调用样式刷新。 |
| `ui\book\read\epub\EpubLayoutController.kt:1060–1103、1131–1137` | 原生阅读样式、原书 `features`、`readerDefaults` 和 `readerStyle` 被送入 EPUB 排版链，而非只保存设置。 |
| `ui\book\read\epub\EpubPreparedContent.kt:138–147` | NG 组合缓存源位置与已处理内容映射，再建立 `EpubContentProjection`，绑定原生正文段落和行。 |
| `ui\book\read\epub\EpubProjectionJson.kt:8–36` | DOM 节点、文本与原文字符范围以 runs 传送，包含排除元素与媒体位置。 |

该历史阶段在上述快照目录中没有检索到 JS/HTML 资产，因此当时未逐条核验 NG 脚本内部的 CSS 覆盖算法。本轮已补读并按 SHA-256 核对目标 `reader.js`，精确消费者及当前静态差异见第 0 节；仍不声称当前实现与 NG 完整运行时等价。

## 3. 历史清理项与当时待统一的契约

该阶段续接已移除阅读页无消费者的 `_epubLayout` 字段与读取；书级存储、设置面板及当时不可达原型保留为 WIP。以下为当时提出的实施约束和缺口；后续批准与接线状态见第 0 节，不能继续据此认定当前仍有两条独立解析路径。

### 章节、目录与资源

当时现有导入器按 spine 构造应用章节；实验解包器又独立扫描 spine，并按索引套用原有章节标题，见 [reader_epub_document.dart:116–123、188–243](../../lib/services/reader_epub_document.dart#L116)。当时两者对编码和 manifest media-type 的处理不同：现有导入器调用 `_decodeXmlBytes` 并筛选 HTML/XHTML，实验路径使用 UTF-8 容错解码且未使用相同 media-type 筛选。当时不能假设所有 EPUB 都会产生完全相同的章节列表。

当时 `ReaderEpubSection` 仅有 `path/title`，见 [reader_epub_document.dart:13–17](../../lib/services/reader_epub_document.dart#L13)。当时现有章节目录与完整 EPUB 的 nav/NCX 层级、片段及同文件多个目录项不是一个契约。当时建议最小方案先承诺现有章节目录，完整 EPUB 原目录另行确认范围；后续已批准范围见第 6 节。

### 源偏移与显示偏移

当时实验 JS 在 [reader_epub.js:8–17](../../android/app/src/main/assets/reader_epub.js#L8) 直接拼接 DOM TextNode；现有 `ChapterContent` 会组织段落、换行并归一化文本，见 [chapter_text_formatter.dart:442–476、613–625](../../lib/services/chapter_text_formatter.dart#L442)。当时两者即使都用 UTF-16 长度，仍不是同一坐标系。

现有阅读历史以 `positionVersion: 2` 保存映射后的源偏移，见 [reader_page_progress.dart:405–410](../../lib/pages/reader/reader_page_progress.dart#L405)。不能直接把 DOM 偏移写入该字段。字体切换、隐藏标题、图片加载、旋转、AI 改文、简繁转换和重新分段都要求稳定映射。NG 的专用 projection 与字符 runs 说明这是一块实质工程。

### 实验分页验证边界

[reader_epub.js:148–152](../../android/app/src/main/assets/reader_epub.js#L148) 的下一页边界条件使用：

```javascript
scrollX + viewportWidth >= (pages - 1) * viewportWidth + .5
```

例如 3 页章节在第二页时左侧为 `2 * viewportWidth`，右侧为 `2 * viewportWidth + .5`，此刻尚不会跨章。不能删去 `.5` 后推导“必定跳过末页”。该历史评估阶段没有运行这一行为，没有确认分页缺陷；该公式也不代表当前分页实现，仍需核对页数、最后一页、实际滚动位置与跨章边界的真实输入输出。

## 4. 历史阶段的真实路径验证记录与风险

**该历史评估阶段没有实际 EPUB 验证记录。** 当时仅确认实验组件静态上具备资源解包、Android 本地资源代理、JS 注入、基础多栏/滚动、点击翻页、选择事件和图片点击事件。下表保留当时的管线缺口，不作为当前未接线的结论；本轮初步证据见第 0 节。

| 用户路径 | 当时的依赖与新增管线风险 | 历史源码证据 |
| --- | --- | --- |
| 进度、书签、恢复位置 | Flutter source/display 映射与 DOM 文本位置不同；重排时必须双向恢复，不能共用未经转换的整数。 | [reader_page_progress.dart:405–410](../../lib/pages/reader/reader_page_progress.dart#L405)、[reader_epub.js:8–17、35–73](../../android/app/src/main/assets/reader_epub.js#L8) |
| 目录、内部链接 | 当时实验表面支持按 section 换文档，缺少完整目录层级/fragment 模型；两个解析器还可能产生不同索引。 | [reader_epub_document.dart:13–17、116–123](../../lib/services/reader_epub_document.dart#L13)、[ReaderEpubPlugin.kt:99–109](../../android/app/src/main/kotlin/com/fqapp/fqapp/ReaderEpubPlugin.kt#L99) |
| AI、替换、简繁与分段 | 当时正文先由 `AiReadingController` 等生成组合结果；原型渲染的是解包 XHTML，没有把处理结果投影回 DOM。当时直接接入会导致设置或校对结果与显示正文分离。 | [reader_page_chapter_loading.dart:21–57](../../lib/pages/reader/reader_page_chapter_loading.dart#L21)、[reader_epub_document.dart:232–243](../../lib/services/reader_epub_document.dart#L232) |
| 系统朗读、从本段听、句子跟随 | 当时 TTS 以组合后的块文本、段落 ID 和累计偏移启动；高亮和跟随依赖 `ReaderChapterLayout`。实验通道当时没有对应 DOM 范围绘制和现有音频坐标桥接。 | [reader_page_listening_launch.dart:98–141](../../lib/pages/reader/reader_page_listening_launch.dart#L98)、[reader_page_listening.dart:80–83、279–292](../../lib/pages/reader/reader_page_listening.dart#L80) |
| 长按、选择、划线、搜索落点 | 当时 Flutter 生成选择几何并保存源偏移；JS 只报告选中文本范围，当时未接应用工具栏、划线持久化及跨页选择。 | [reader_page_selection_overlay.dart:8–57](../../lib/pages/reader/reader_page_selection_overlay.dart#L8)、[reader_page_selection.dart:673–687](../../lib/pages/reader/reader_page_selection.dart#L673)、[reader_epub.js:164–168](../../android/app/src/main/assets/reader_epub.js#L164) |
| 自动翻页、动画、墨水屏 | 当时既有分页/自动阅读接口无法直接驱动 WebView；实验只有基础滚动与边界事件，需确定受支持行为和输入优先级。 | [reader_page_content.dart:144–174](../../lib/pages/reader/reader_page_content.dart#L144)、[reader_epub.js:148–156](../../android/app/src/main/assets/reader_epub.js#L148) |
| 跨平台 | 当时实验仅 Android；其他平台直接显示说明文字。Windows 已有 `webview_windows` 依赖，但当时没有 EPUB 消费者；依赖存在不构成适配。 | [reader_epub_surface.dart:253–255](../../lib/widgets/reader/reader_epub_surface.dart#L253)、[pubspec.yaml:71–72](../../pubspec.yaml#L71) |

## 5. 历史范围与工期估算（Android 17–29 人日方案已批准）

建议最小可靠范围是：Android、本地无 DRM 的可重排 EPUB、原书 CSS/图片/内嵌字体、8 个开关、现有章节目录、翻页/滚动、位置恢复、应用内选择与划线；当前已提供的 AI/替换/朗读用户路径须明确保留并完成映射，不能默默降级。

固定版式、RTL/竖排、完整 nav/NCX 原目录与其他平台应分别确认。上述最小范围不能被表述为完整 NG EPUB 阅读器移植，也不承诺所有 EPUB 格式特性。

以下为一名熟悉本项目的工程师、可持续使用真实 Android 设备的粗估人日，包含真实用户路径验收，不包含编写或维护测试。是范围评估，不是交付日期承诺。

| 工作项 | 人日范围 |
| --- | ---: |
| 章节、文档、目录与源锚点契约统一 | 2–4 |
| 资源与编码处理、8 开关真实 CSS 消费及样式重排 | 3–5 |
| 页面接入、生命周期、分页边界、历史与书签恢复 | 3–5 |
| AI/替换/简繁投影、朗读跟随、应用选择与划线适配 | 6–10 |
| 真实 EPUB 样本与真机用户路径验收、修复 | 3–5 |
| **Android 保留现有主要用户路径合计** | **17–29** |
| 其他平台适配与各平台真实路径验证 | **额外 12–25** |

当时另行估算的缩减方案为“Android 原书显示、8 开关、基本翻页与恢复”，显式暂缓 AI/替换、朗读跟随和完整应用选择交互，约 **8–14 人日**。该方案是功能范围缩减，不能作为现有阅读器的等价替换交付，也不能由实施者默认选用；后续用户未采用该方案，已批准的是 **17–29 人日**方案。

## 6. 历史待确认边界与后续决策

该评估阶段曾停止接线并提出以下确认事项，后续决策已明确：

1. 用户已批准新增 EPUB 专用渲染管线并由 Android 先行。
2. 用户已选择保留主要阅读能力的 **17–29 人日**方案，未采用 **8–14 人日**功能缩减方案。上述估算仍是历史范围估算，不是已投入工时或交付日期。
3. 其他平台不在本轮；完整原目录、固定版式与 RTL/竖排不能因本次接线而被宣称已支持，新增范围仍须单独确认和估算。

当时未验证项包括真实 EPUB 的 CSS/字体加载、页面末尾与跨章、图片异步重排、旋转恢复、原有阅读位置迁移、AI/替换显示一致性、朗读跟随、选择与划线，以及非 Android 平台。本轮第 0 节分别记录样书初步渲染、开关截图取得情况及有限静态比较，其余结果以实施记录为准；不以截图拍齐、接线、构建或静态检查替代真实用户路径全链路验收。
