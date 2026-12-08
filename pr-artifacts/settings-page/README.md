# 应用设置分类与搜索重构

> 本文记录 #612 的分类与搜索基线。后续手机呈现修整及最新 MuMu 改前／改后对照见 [设置呈现验收报告](../settings-polish/README.md)。

## 变更摘要

应用设置首页统一为标题栏、实时搜索和十个平铺分类。经典、档案外观共用浅底图标块、分类名、右箭头和发丝分隔线；Windows 保留双栏，左栏复用同一列表。搜索当前可见入口的标题、副标题，进入对应分类后复用 SettingsScrollAnchor 的稳定行键定位并高亮，返回或清空恢复分类列表。

源码提交：`89f77dc77e737240fef81a6211f88d784dc13b3b`。`pubspec.yaml` 保持 `1.0.207+212`。主要改动为 SettingsPage、SettingsCategoryPage、DesktopSettingsBody，新增 SettingsHomeList 和 ProxySettingsPage；ApiServicePage 仅移出原代理面板。

### 新旧归属逐项对账

基线：`cbd4014d9c17be1c8f0845e57fbfffcc84bcc9c5`。按 SettingsPage 的设置行、直达子页入口，以及原接口服务页内的代理面板计数；子页内部的字段和控件不重复计数。原「主题」入口现在标为「主题风格」，原「服务」入口现在标为「接口服务」，原「清空历史」「振动反馈」名称保留。

| # | 原设置项或入口 | 原归属 | 新归属 | 原显示条件（保持） |
| --- | --- | --- | --- | --- |
| 1 | 主题模式 | 外观 | 外观设置 | 全平台 |
| 2 | 主题 → 主题风格 | 一级分类 | 外观设置 | 全平台；原 ThemePage |
| 3 | 主题切换动画 | 外观 | 外观设置 | 全平台；墨水屏时仍显示但禁用 |
| 4 | 平板模式 | 外观 | 外观设置 | 非 isMediaDesktop |
| 5 | OLED 纯黑 | 外观 | 外观设置 | 仅深色外观；墨水屏不显示 |
| 6 | 播放页布局 | 外观 | 外观设置 | 非 isMediaDesktop 且短剧开启 |
| 7 | 小说阅读器 | 阅读 | 阅读设置 | 全平台 |
| 8 | 书架点书直接进入阅读 | 阅读 | 阅读设置 | 全平台 |
| 9 | 首页与搜索点书直接进入阅读 | 阅读 | 阅读设置 | 全平台 |
| 10 | 正文替换 | 阅读 | 阅读设置 | 全平台 |
| 11 | AI 阅读优化 | 阅读 | 阅读设置 | 全平台 |
| 12 | 默认音色 | 听书 | 听书设置 | 全平台 |
| 13 | 默认倍速 | 听书 | 听书设置 | 全平台 |
| 14 | 后台听书与保活 | 听书 | 听书设置 | 全平台 |
| 15 | 听书变速引擎 | 听书 | 听书设置 | 非 isMediaDesktop |
| 16 | 系统朗读 | 听书 | 听书设置 | supportsSystemTts（Windows 排除） |
| 17 | 开启应用时默认静音 | 短剧 | 短剧设置 | 非 Linux 且短剧开启 |
| 18 | 视频解码器 | 短剧 | 短剧设置 | 非 Linux、非 isMediaDesktop 且短剧开启 |
| 19 | 核心网络代理 → 代理设置 | 服务 → 本地接口页内 | 网络设置 | 仅 Windows / Linux |
| 20 | 服务 → 接口服务 | 一级分类 | 网络设置 | 全平台；原 ApiServicePage，移出代理面板 |
| 21 | 短剧功能 | 外观 | 功能设置 | 全平台；关闭时开关自身仍可见 |
| 22 | 振动反馈 | 外观 | 功能设置 | HapticPreferences.supported（Android） |
| 23 | 老板键 | 一级分类 | 功能设置 | isMediaDesktop |
| 24 | 全局播放快捷键 | 一级分类 | 功能设置 | isMediaDesktop |
| 25 | 备份与导入 | 数据 | 数据管理 | 全平台 |
| 26 | 小说离线缓存 | 数据 | 数据管理 | 全平台 |
| 27 | 短剧离线缓存 | 数据 | 数据管理 | 短剧开启；Linux 保持原说明 |
| 28 | 清空历史 | 数据 | 数据管理 | 全平台；原确认框与清除逻辑 |
| 29 | 多端同步 | 数据 | 同步设置 | 全平台；原 MultiDeviceSyncPage |
| 30 | 核心库 | 一级分类 | 核心库 | 原直达页；iOS 保持原说明 |
| 31 | 关于 | 一级分类 | 关于 | 原直达页 |

对账合计：外观 6、阅读 5、听书 5、短剧 2、网络 2、功能 4、数据 4、同步 1、核心库 1、关于 1，**合计 31 → 31，遗漏 0、新增设置功能 0**。其中 16 个既有 SettingsItem 构建函数和所有偏好保存处理保留；新增的分类行只承接既有入口，代理编辑器复用原 CoreProxySettingsPanel。

Android 浅色、短剧开启：5 + 5 + 5 + 2 + 1 + 2 + 4 + 1 + 1 + 1 = **27**；深色增加 OLED 为 **28**。Android 关闭短剧后，隐藏播放页布局、短剧分类内 2 项、短剧缓存，共减少 4 项，浅色为 **23**、深色为 **24**。代理、老板键和全局播放快捷键仍不出现在 Android。

搜索范围是这份入口清单当前可见的标题与副标题；不会把隐藏项展示出来。搜索结果进入所属分类并滚动定位、高亮目标；核心库和关于保持原直达页面。子页内部的设置继续从原入口访问。

## 清理项

移除设置首页的 ArchiveMasthead、FeatureEntry 和旧经典分类卡片分支，移除独立的旧主题、老板键、播放快捷键、服务入口。原代理面板从接口服务页的经典、档案两处布局移出，统一复用到代理设置页；原代理地址编辑与重启核心逻辑保持。没有删除设置功能、偏好键或既有测试。

## 真实路径验证记录

2026-12-07，在 MuMu Android 12 实例 `QA-PR503`（`127.0.0.1:16384`）实际安装并操作。常规截屏为 900×1600、240dpi；另临时改为 900×700 验证短视口定位，结束后已恢复原尺寸。

安装包由上述源码提交构建：`flutter build apk --release --target-platform android-arm64 --split-per-abi`，采用本地 Android Debug 证书签名和项目既有 `FQAPP_COEXIST=true` 共存构建。包名 `com.fqapp.fqapp.mod`，Android versionName `1.0.207`、共存包 versionCode `2212`（项目原有 +2000 偏移）；应用内关于页仍显示 **1.0.207 (212)**。APK SHA-256：`6fc49274f05404eded795484495198ea982c830312efb25cb205a2f5978205ea`。该 APK 用于本地验收，未作为正式安装包发布。

实际操作与结果：

1. 从「我的」进入应用设置，经典和档案均显示同一十类平铺列表，两套首页均无档案抬头或 FeatureEntry 卡片。
2. 经典外观逐个打开全部十类，按页面实况核对 Android 浅色入口：外观 5、阅读 5、听书 5、短剧 2、网络 1、功能 2、数据 4、同步 1、核心库 1、关于 1，合计 **27**。代理及两项桌面快捷键不显示，OLED 在浅色下不显示。
3. 输入 `TTS`，通过副标题命中深层项「系统朗读」；点击后在听书分类中高亮目标，继续点击进入原系统朗读页。经典、档案及档案短视口均可见目标行；返回后搜索清空并恢复分类。搜索状态下使用系统返回键、点击清空按钮均可回到分类列表。
4. 外观页即时切换深色后出现 OLED；按标题搜索 `OLED` 能找到并定位高亮。切回跟随系统（本机浅色）后 OLED 行立即消失，搜索 OLED 显示无结果。
5. 功能页关闭短剧，首页短剧分类消失；外观页播放布局和数据页短剧缓存消失，浅色可见入口变为 **23**。再开启短剧恢复十类及对应入口。
6. 结束时已恢复：经典主题、跟随系统、短剧开启、原 900×1600 尺寸；未执行清空历史、备份恢复、核心导入或远程同步写入。

截图索引（全部为 MuMu 实际截屏，无录屏）：

| 路径 | 截屏 |
| --- | --- |
| 两套首页全貌 | [经典](home-classic.png) / [档案](home-archive.png) |
| 深层项搜索 | [TTS 副标题命中系统朗读](search-tts.png) |
| 点击定位与高亮 | [经典](search-target-classic.png) / [档案](search-target-archive.png) / [档案短视口](search-target-archive-short.png) |
| 后续子页与返回 | [系统朗读原页](system-tts-page.png) / [返回恢复分类列表](search-return-list.png) |
| 外观、阅读、听书 | [外观 5 项](category-appearance.png) / [阅读 5 项](category-reading.png) / [听书 5 项](category-listening.png) |
| 短剧、网络、功能 | [短剧 2 项](category-drama.png) / [网络 1 项](category-network.png) / [功能 2 项](category-features.png) |
| 数据、同步、核心、关于 | [数据 4 项](category-data.png) / [同步 1 项](category-sync.png) / [核心原页](category-core.png) / [关于与版本](category-about.png) |
| OLED 条件显示及搜索 | [深色出现](appearance-dark-oled.png) / [标题搜索](search-oled-dark.png) / [定位高亮](search-target-oled.png) / [浅色消失](appearance-light-no-oled.png) / [浅色搜索无结果](search-oled-light-hidden.png) |
| 短剧条件显示 | [分类隐藏](home-drama-disabled.png) / [播放页布局隐藏](appearance-drama-disabled.png) / [短剧缓存隐藏](data-drama-disabled.png) |

辅助检查：六个改动的 Dart 文件已格式化；聚焦 `flutter analyze --no-pub` 返回 No issues found；release APK 构建完成。首次使用旧插件生成文件构建时，开发依赖 integration_test 的残留注册导致 Java 编译失败，重新生成 Flutter 构建元数据后恢复。未新增、修改或运行测试；这些静态和构建检查不替代上述实际操作证据。

## 遗留风险与阻塞

- Windows 双栏及 Windows/Linux 专属入口做了源码和平台条件对账，未在桌面应用运行验收；iOS、Linux、物理 Android 设备未运行。
- MuMu 未安装系统 TTS 引擎，因此验证到系统朗读设置页的原空状态，未验证实际语音输出。此重构未改该子页或朗读实现。
- 子页内的偏好处理及保存逻辑通过源码对照保留；没有逐项执行备份导入、清空历史、核心替换、外部同步等有数据影响的动作。
- 提交为独立草稿 PR，不合并。
