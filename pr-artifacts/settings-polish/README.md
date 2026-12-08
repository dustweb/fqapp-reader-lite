# #612 手机设置呈现修整验收

## 变更摘要

在 #612 已定的十类、31 项清单上，只修手机设置首页、直接分类页及其选择器的呈现。版本保持 **1.0.207+212**；PR 保持草稿，不合并。本轮开始前已阅读 [审计清单](AUDIT.md)、原 [#612 归属报告与截图](../settings-page/README.md)，并补齐同配置的改前原图。

审计源码基线 `76c0f8c1503e85173b9a255280a7819ee47f1a84`。改前 APK 来自 `89f77dc77e737240fef81a6211f88d784dc13b3b`；两提交之间 `lib` 与 `pubspec.yaml` 无差异。改后 APK 由本轮最终 Dart 工作树构建，未混入其他分支。

| 审计项 | 可见违规及修整 | 代表性同屏对照 |
| --- | --- | --- |
| A1 | 首页多色图标块改为 `HomePalette.accentText` 的同一强调色；搜索、分类和箭头统一 Lucide。浅色、深色、OLED 从当前主题解析；墨水屏解析为黑白。手机路径没有新增固定 hex。 | [经典首页](compare/classic-light/home.png)、[档案首页](compare/archive-dark/home.png) |
| A2 | 档案分类去掉外框、页头装饰线、背景网格、`SYSTEM / …` 编号；普通分类只保留行间发丝分隔。核心库保留原单层分组，关于支持区为单层中性块。 | [档案外观](compare/archive-light/appearance.png)、[档案阅读](compare/archive-dark/reading.png) |
| A3 | 直接分类的行图标、箭头、下拉与选中标记统一 Lucide，行内统一中心线；无必须保留的非 Lucide 例外。Logo、赞赏码是原图片资产。 | [听书](compare/archive-light/listening.png)、[核心库](compare/classic-light/core.png) |
| A4 | 「主题风格」删除「经典主题、档案主题」概述，保留当前风格值。搜索仍使用原副标题元数据。 | [外观](compare/classic-light/appearance.png) |
| A5 | 关于支持区使用中性底、同主题强调色按钮，去 logo 彩色阴影、重复介绍和档案编号；保留完整本地签名解密说明、版本与全部操作。 | [浅色关于](compare/archive-light/about.png)、[深色关于](compare/classic-dark/about.png) |
| A6 | 对照实际截图修正本轮可见的 14/10/7/6/5/2dp 间距或圆角：手机列表左右16、顶部12；图标间距12/16、小圆角8、搜索内边距12；返回触控区域48；选择器长值有宽度约束。字体大小、行高系数、发丝线宽不当作间距批量改写。 | [外观密度](compare/archive-light/appearance.png)、[关于间距](compare/classic-light/about.png) |

涉及文件：`settings_page.dart`、`settings_category_page.dart`、`about_page.dart`、`core_library_page.dart`，以及设置首页、共享行、档案开关、选择器和菜单的六个组件文件。新增 `SettingsPresentation` 标记仅选择手机设置首页和直接分类；共享组件的原默认呈现仍保留给其他页面及 Windows。

31 项归属逐项沿用 [原完整对账表](../settings-page/README.md#新旧归属逐项对账)：外观6、阅读5、听书5、短剧2、网络2、功能4、数据4、同步1、核心库1、关于1，**31 → 31，丢失0、新增设置功能0**。本轮 `settings_page.dart` 差异只有 import 和手机壳包装，分类清单、条件、偏好键、保存与路由回调未变。

以下每个链接均为原始 MuMu 截图左右拼接，左改前、右改后；未改动屏幕内容。每侧原图分别保存在 `before/`、`after/` 的同名路径。四组完整11屏，加四组 OLED/墨水屏各2屏，共 **52 张改前 + 52 张改后 + 52 张同屏对照**。

| 页面 | 经典浅色 | 经典深色 | 档案浅色 | 档案深色 |
| --- | --- | --- | --- | --- |
| 首页 | [改前／改后](compare/classic-light/home.png) | [改前／改后](compare/classic-dark/home.png) | [改前／改后](compare/archive-light/home.png) | [改前／改后](compare/archive-dark/home.png) |
| 外观 | [改前／改后](compare/classic-light/appearance.png) | [改前／改后](compare/classic-dark/appearance.png) | [改前／改后](compare/archive-light/appearance.png) | [改前／改后](compare/archive-dark/appearance.png) |
| 阅读 | [改前／改后](compare/classic-light/reading.png) | [改前／改后](compare/classic-dark/reading.png) | [改前／改后](compare/archive-light/reading.png) | [改前／改后](compare/archive-dark/reading.png) |
| 听书 | [改前／改后](compare/classic-light/listening.png) | [改前／改后](compare/classic-dark/listening.png) | [改前／改后](compare/archive-light/listening.png) | [改前／改后](compare/archive-dark/listening.png) |
| 短剧 | [改前／改后](compare/classic-light/drama.png) | [改前／改后](compare/classic-dark/drama.png) | [改前／改后](compare/archive-light/drama.png) | [改前／改后](compare/archive-dark/drama.png) |
| 网络 | [改前／改后](compare/classic-light/network.png) | [改前／改后](compare/classic-dark/network.png) | [改前／改后](compare/archive-light/network.png) | [改前／改后](compare/archive-dark/network.png) |
| 功能 | [改前／改后](compare/classic-light/features.png) | [改前／改后](compare/classic-dark/features.png) | [改前／改后](compare/archive-light/features.png) | [改前／改后](compare/archive-dark/features.png) |
| 数据 | [改前／改后](compare/classic-light/data.png) | [改前／改后](compare/classic-dark/data.png) | [改前／改后](compare/archive-light/data.png) | [改前／改后](compare/archive-dark/data.png) |
| 同步 | [改前／改后](compare/classic-light/sync.png) | [改前／改后](compare/classic-dark/sync.png) | [改前／改后](compare/archive-light/sync.png) | [改前／改后](compare/archive-dark/sync.png) |
| 核心库 | [改前／改后](compare/classic-light/core.png) | [改前／改后](compare/classic-dark/core.png) | [改前／改后](compare/archive-light/core.png) | [改前／改后](compare/archive-dark/core.png) |
| 关于 | [改前／改后](compare/classic-light/about.png) | [改前／改后](compare/classic-dark/about.png) | [改前／改后](compare/archive-light/about.png) | [改前／改后](compare/archive-dark/about.png) |

| 抽查 | 首页 | 外观分类 |
| --- | --- | --- |
| 经典 OLED | [对照](compare/classic-oled/home.png) | [对照](compare/classic-oled/appearance.png) |
| 档案 OLED | [对照](compare/archive-oled/home.png) | [对照](compare/archive-oled/appearance.png) |
| 经典墨水屏 | [对照](compare/classic-eink/home.png) | [对照](compare/classic-eink/appearance.png) |
| 档案墨水屏 | [对照](compare/archive-eink/home.png) | [对照](compare/archive-eink/appearance.png) |

## 清理项

移除手机路径中的分类多色分支、档案分类外框及装饰编号、关于独立紫色与重复介绍，移除本轮可见的非网格间距。Windows 的原配色、双栏与原组件默认值保留；直接分类之外的子页不继承本轮标记。没有删除设置入口或修改测试、版本、依赖与锁文件。

MuMu 中枚举出的 `com.fqapp.fqapp.mod.debug`、`com.fqapp.fqapp.mod` 均已卸载，复查 `pm list packages fqapp` 无输出。删除本轮设备临时布局文件 `/sdcard/settings-polish-window.xml`，移除仓库中的诊断截屏 `current-diagnostic.png`；短视口的两张旧异常截图已由无重影原图替换，不保留失败截图作为验收证据。

还原原 MuMu 分辨率预设 `tablet.1`（1600×900、240dpi，原自定义字段也恢复），清除 Android 尺寸与密度覆盖；重启后实测物理画布 **900×1600、240dpi**、无覆盖。自动旋转恢复1、用户旋转恢复0，窗口/转场动画恢复0.5，动画时长与字体倍率恢复原未设值。最终关闭实例，并核验 Android 与播放器进程均已停止。命令及回读见 [清理记录](paths/cleanup.txt)。未修改宿主机显示缩放。

## 真实路径验证记录

2026-12-07，MuMu Android 12 实例 `QA-PR503`（`127.0.0.1:16384`），正常显示900×1600、240dpi。经典浅色使用跟随系统（系统浅色），档案浅色显式浅色；深色矩阵 OLED 关闭，OLED 抽查开启；墨水屏独立选择。每套完整矩阵均从「我的→应用设置」进入，逐一打开十类。

- Android 短剧开启时，浅色可见入口 **27**，深色为 **28**（多 OLED）；截图核对外观5/6、阅读5、听书5、短剧2、网络1、功能2、数据4、同步1、核心库1、关于1。代理与两项桌面快捷键仍不出现在 Android。全部功能副标题、状态及当前值保留。
- 两套首页均为搜索＋十类平铺行；设置控件与分类图标只使用当前主题强调色与中性色，Logo、赞赏码保留原图片资产。四套关于均无裁切、独立紫色块或重复概述。档案去外壳后，开关、当前值与说明仍对齐。OLED 画布为纯黑；墨水屏黑白且切换动画禁用、OLED 隐藏。
- 经典、档案浅色均实际执行「功能设置→关闭短剧→返回首页→外观→数据→再开启短剧」：首页十类变九类，外观5项变4项（播放页布局隐藏），数据4项变3项（短剧离线缓存隐藏），短剧分类的2项同时隐藏；其余入口保持，故 **27→23→27**。振动反馈仍为开启。下表为这三个状态各页面的原图，未用静态计数替代点击验证。

| 外观 / 状态 | 首页 | 外观设置 | 数据管理 | 功能开关 |
| --- | --- | --- | --- | --- |
| 经典 / 开启 | [十类](paths/drama-classic-on-home.png) | [5项](paths/drama-classic-on-appearance.png) | [4项](paths/drama-classic-on-data.png) | [开启](paths/drama-classic-on-features.png) |
| 经典 / 关闭 | [九类](paths/drama-classic-off-home.png) | [4项](paths/drama-classic-off-appearance.png) | [3项](paths/drama-classic-off-data.png) | [关闭](paths/drama-classic-off-features.png) |
| 经典 / 恢复开启 | [十类恢复](paths/drama-classic-restored-home.png) | [5项恢复](paths/drama-classic-restored-appearance.png) | [4项恢复](paths/drama-classic-restored-data.png) | [恢复开启](paths/drama-classic-restored-features.png) |
| 档案 / 开启 | [十类](paths/drama-archive-on-home.png) | [5项](paths/drama-archive-on-appearance.png) | [4项](paths/drama-archive-on-data.png) | [开启](paths/drama-archive-on-features.png) |
| 档案 / 关闭 | [九类](paths/drama-archive-off-home.png) | [4项](paths/drama-archive-off-appearance.png) | [3项](paths/drama-archive-off-data.png) | [关闭](paths/drama-archive-off-features.png) |
| 档案 / 恢复开启 | [十类恢复](paths/drama-archive-restored-home.png) | [5项恢复](paths/drama-archive-restored-appearance.png) | [4项恢复](paths/drama-archive-restored-data.png) | [恢复开启](paths/drama-archive-restored-features.png) |

短视口重新使用 MuMu 原生分辨率与 Android 横向画布 **900×600、320dpi** 拍摄，不使用窗口缩放或图片缩放；直接保存 ADB 原始 PNG。进入普通听书分类时「系统朗读」在屏外；返回首页输入副标题关键词 `TTS`，点击结果后未手动滚动分类页，页面自动滚动到完整目标行并出现强调色填充与描边。再点击目标进入原系统朗读页，返回及清空均恢复分类列表。旧的缩放重复画面已替换，以下六张均为900×600无重影原图。

| 短视口真实路径 | 截图 |
| --- | --- |
| 普通打开听书分类，目标在屏外 | [未定位状态](paths/search-unscrolled-archive-short.png) |
| 副标题搜索命中系统朗读 | [TTS 搜索结果](paths/search-tts-archive-short.png) |
| 点击结果后自动滚动并高亮 | [目标完整可见](paths/search-target-archive-short.png) |
| 点击目标进入原子页 | [系统朗读无引擎空状态](paths/system-tts-short.png) |
| 返回后恢复分类 | [返回列表](paths/search-return-list-archive-short.png) |
| 重新搜索并清空后恢复分类 | [清空列表](paths/search-cleared-archive-short.png) |

| 其他条件与搜索路径 | 截图 |
| --- | --- |
| 墨水屏搜索与可见高亮 | [搜索](paths/search-tts-archive-eink.png) / [定位](paths/search-target-archive-eink.png) |
| 常规视口原子页、返回与清空 | [原系统朗读页](paths/system-tts-original.png) / [返回](paths/search-return-list-archive.png) / [清空](paths/search-cleared-archive.png) |
| OLED 仅深色可见且可搜索定位 | [深色搜索](paths/oled-search-dark.png) / [定位高亮](paths/oled-target-dark.png) / [浅色无结果](paths/oled-hidden-light.png) |
| 主题选择器当前值及菜单 | [档案浅色菜单](paths/archive-theme-menu-light.png) |

短剧、搜索与条件显示验证完成后，执行上述全部卸载、还原、重启回读与关闭；最终状态记录见 [清理日志末尾](paths/cleanup.txt)。

辅助检查：聚焦本轮10个 Dart 文件的 `flutter analyze --no-pub` 无问题；release APK 构建完成。未新增、修改或运行测试。上述检查不替代本报告的真实点击和渲染证据。

本地验收 APK：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`，24.6MB，SHA-256 `2899a919218657f8981f1b731184224168d0c91b30753be25ceeef6d1ebf96ef`。使用项目既有 `FQAPP_COEXIST=true` 和本地 Android Debug 证书；包名 `com.fqapp.fqapp.mod`，versionName `1.0.207`、versionCode `2212`（共存构建原有+2000偏移）。关于实际显示 **1.0.207 (212)**。未发布正式安装包。

## 遗留风险与阻塞

- Windows 两栏不纳入本轮；仅通过差异隔离核对未改其路径。未在 iOS、Linux 或物理 Android 设备验收。
- MuMu 没有 TTS 引擎，验证到原系统朗读页空状态，不代表实际语音输出已验证。
- 未执行清空历史、备份恢复、核心替换、远程同步写入或付款；这些处理函数与目标地址保留，子页内部未修整。
- 仅覆盖列明的常规竖屏与横向短视口；极端字体、其他横屏尺寸、刘海和全部屏幕尺寸未穷举。本报告以列明配置的 MuMu 实际渲染为边界。
