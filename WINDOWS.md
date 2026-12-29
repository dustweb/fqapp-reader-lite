# novel-sound 电脑版

基于 ch6vip/novel-sound 的 `762f0b2`，保留 GPL-3.0 许可证和原作者署名。

## 使用

在「设置 → 通用与安全 → 启动与交互 → 启动默认页」选择「沉浸首页」，下次启动生效。也可以从侧栏随时打开，原有启动选择保持不变。
使用默认书源时，沉浸首页左侧展示小说，右侧展示短剧。隐藏短剧入口后，右侧改为漫画。页面会根据最近 30 条历史记录中已有的作者信息，在本机优先展示同作者的作品。
切换到插件或 Legado 书源后，海报和快捷入口随当前书源切换。仅支持搜索的书源不会加载默认源的海报。
点击侧栏「短剧」直接进入短剧频道。使用默认书源时，小说、听书、漫剧和漫画快捷入口会打开首页对应分类。

Windows 10/11 x64：解压完整目录后运行 `fqapp.exe`，不要单独移动 EXE。
也可运行 `fqapp-desktop-<版本>-windows-x64-setup.exe` 安装：支持选择安装目录、
开始菜单/桌面快捷方式及卸载，无需管理员权限。卸载保留当前用户的书架、进度和缓存。
首次启动需联网初始化；已下载的书籍及媒体可从应用内离线入口打开。
数据保存在当前用户的应用数据目录，不依赖解压目录。备份使用原版 JSON 格式。
Windows 首次升级时会把「文档」根目录内本应用的 Hive 数据盒迁移到
`getApplicationSupportDirectory()` 对应应用目录的 `hive` 子目录。
迁移先复制并校验，再切换目录，最后清理校验一致的旧文件；复制中断会保留原数据，后续启动重试。
若提示迁移或清理未完成，请勿手动删除文档根目录的这些文件，以免丢失书架、进度、设置或缓存；
先关闭其他旧版窗口，再重启应用。目录不可读时会显示可重试的启动失败页。
其他应用的数据文件和用户自己的文档不会迁移。
官方网页导入需要 Microsoft Edge WebView2 Runtime，并由用户在官方网页完成登录。
Windows 版暂不支持系统朗读，请使用智能朗读。原有系统朗读偏好会自动改为智能朗读；
本地书没有智能朗读资源，暂不支持听书。Windows 构建不注册或打包 flutter_tts 原生插件（#581）。

播放器：空格播放/暂停，左右键快退/快进 10 秒，上下键音量，C 清屏观看，M 迷你窗（置顶小窗，支持拖边调整尺寸并记忆位置），F 全屏，Esc 逐级退出全屏 / 清屏 / 迷你窗。

推荐流 Page Up/Page Down 切换上一条/下一条。竖片完整显示，两侧留边。
阅读器使用滚轮、空格 / `Shift + 空格`、方向键或 Page Up/Page Down 翻页；宽窗口提供可搜索的侧边目录（`Ctrl + B` 折叠/展开，`Ctrl + M` 迷你窗阅读，`F11` 全屏）。
主窗口会自动记忆上次的大小、位置与最大化状态并在重启后恢复；迷你窗的尺寸与位置独立记忆，不覆盖常规窗口状态。

部分小说正文插图和评论配图使用 HEIC（HEVC 编码的 HEIF）。Windows 版使用系统的图像解码组件显示这类图片。
如果应用提示系统缺少 HEIF 或 HEVC 解码支持，可在 Microsoft Store 检查「HEIF 图像扩展」和
「HEVC 视频扩展」。安装后重新打开应用，即可从仍在缓存中的原图重试。

最小化后按后台播放设置继续播放，关闭窗口保存进度并退出。

设置 → 老板键：自定义全局隐藏/恢复快捷键；「隐藏时」可选暂停播放（默认）或继续后台播放。
设置 → 听书：「默认倍速」与默认音色作用于同一听书链路，新会话优先沿用该书已保存倍速，再使用全局默认。
设置 → 全局播放快捷键：默认关闭，开启后默认 `Ctrl + Alt + P`，可自定义；在应用内外切换当前听书或视频的播放/暂停。与老板键、阅读器保留键或其他应用注册冲突时提示并保留原设置。

## 播放器音量与增强

鼠标悬停在喇叭上或长按喇叭即可查看音量百分比。单击喇叭切换静音，恢复时沿用上次的非零音量。首次有声播放默认为 100%。视频与听书分开记忆，升级会保留原先保存的档位。

旧版可能在首次解除静音时保存 50%。如果升级时恰好是这个档位，桌面端会在有声播放视频时提示一次。选择「保留 50%」或忽略提示，音量保持不变。选择「恢复到 100%」会立即提高约 18 dB 并记住新档位，建议先调低系统音量。

遇到声音偏小的视频，可在音量条下方点击「增强」。按钮显示「+6 dB」时增强已开启，再次点击关闭。键盘聚焦喇叭后也可按 `B` 切换。增强为固定增益，建议先调低音量再试，出现破音时请关闭。它只作用于当前视频播放器，静音仍然有效。切换到新播放器或重启后，增强默认关闭。返回信息流中仍在缓存的同一播放器时会保留开关状态。增强不会改变系统音量、听书或朗读音量。

## 短剧或漫剧闪退后如何导出日志

1. 记下发生时间、剧名、集数和最后一个操作（比如切集或进入全屏）。重新打开应用，如看到「上次未正常退出」，点「查看日志」。也可以进「设置 → 运行日志」，或在设置中搜索「闪退」。
2. 点击「导出诊断」，选择 TXT 的保存位置。应用只在本机保存文件。请先检查内容，移除个人信息后再分享。
3. 用「播放诊断」筛选切集、全屏、首帧、播放器释放和解码错误等记录。导出诊断不受当前筛选影响，文件分开列出上次可用的应用日志与本次记录。核心日志不可用时会标注「未获取」。

合并导出时会附上导出当时的 Windows 和应用版本、显卡型号、解码偏好及可用的播放器配置。重启后没有活动视频时只能提供默认配置，不能据此确定闪退前实际使用的解码器。

日志目录中的 `previous.log` 单独保留上次可用的最多 1000 条应用日志，不随当前 `app.log` 轮换。请尽量在第一次重启后导出，下一次有新记录的启动会替换旧快照。清空日志视图不会删除磁盘文件。进程突然退出时末尾记录可能丢失，强制结束任务、断电也可能触发未正常退出提示。

使用 1.0.208 时，请从「设置 → 网络与服务 → 线路与接口」滚动到底部，打开「运行日志」，点击右上角「日志操作 → 导出应用 + 核心」。无需清空应用数据或运行外部脚本。

## 声音过小时如何采集诊断

1. 保持出现问题时的音量和输出设备。在有对白的片段，让播放器获得焦点，按 `Ctrl+Shift+D`，保持播放约两秒。起播、恢复播放、播放中调节音量或拖动进度后也会自动采集。
2. 进入「设置 → 运行日志」，在应用日志搜索 `windows-audio`。手动采集的记录含 `reason=manual`，可复制或导出。请同时注明剧名、集数和播放位置。
3. 对照 `slider`（手动采集时的界面档位）、`requested`（请求档位）和 `volume`（mpv 实际档位），三者满档均为 100。`boostDb` 记录独立的增强开关，0 表示关闭，6 表示开启。`aid` 是选中音轨，`audio-params/channels` 和 `audio-out-params/channels` 是输入和输出声道。

`device` 是活动输出设备的驱动描述。`master` 是系统主音量，`sessionGain` 是应用会话线性增益（1 为满档），`masterMute` 和 `sessionMute` 为 1 表示对应层静音。`peak` 是约 300 毫秒内会话电平的最大读数，可能包含同进程其他声音。静音片段也可能读到 0，不能据此判断全片响度。`activeSessions=0` 表示当时没有找到活动会话，`?` 表示该值不可用。诊断不录音、不修改音量。

## 构建和验证

Windows CI 通过 `flutter test --no-pub scripts/verify_windows_volume_test.dart` 验证音量。在本地运行时，将 `LIBMPV_LIBRARY_PATH` 指向发布包的 `libmpv-2.dll` 并确保 FFmpeg 在 PATH 中。测试合成双声道 AAC，分别在 1 倍速、2 倍速测量基准音量、增强、关闭增强、静音和 50% 档的 PCM 输出。测量点在 Windows 混音器之前，不需要声卡。

`flutter test --no-pub test/windows_hive_data_migration_test.dart` 会在临时中文/空格路径下
写入真实的旧版加密 Hive 盒，迁移、解密并重启后核对书架、进度、缓存、书签与 AI 记录。
设置环境变量 `FQAPP_MIGRATION_EVIDENCE_DIR` 可保存迁移前后文件清单、字节数和 SHA-256。
Windows CI 会运行该验证并上传 `windows-hive-migration-inventory` artifact；
清单也写入该任务的 Summary。夹具不读取真实用户资料，测试密钥由内存存储提供。

需要 Flutter 3.50.0 / Dart 3.14.0、Visual Studio C++ 桌面工具、NuGet CLI、Node.js 和 FFmpeg，不需要 Rust 工具链或私仓权限。
执行 `pwsh -File scripts/build_windows.ps1 -FlutterRoot <Flutter SDK 路径>`。
Windows CMake 直接使用 `prebuilt/core/` 的 Windows x64 成品并按 `fqapi_core.dll` 安装到可执行文件旁；C 解密核心已包含在该成品中。
构建脚本对中文工作区使用临时英文目录联接，不移动源码。
Flutter 插件需要开发者模式或符号链接权限；本机 `.tools/flutter` 已使用仅限该工具副本的目录联接兼容处理。
普通构建和 Windows CI 使用官方 Flutter SDK，不要求修改 SDK。
Windows CMake 配置会执行 `scripts/prepare_windows_plugins.ps1`，把固定版本的
`media_kit_libs_windows_video 1.0.11` 和 `smtc_windows 1.1.0` 复制到当前构建目录的
`fqapp_plugins/` 后修复 CMake 命令及 cargokit 的隐藏目录解析；共享 Pub 缓存保持原样。
这同时适用于直接运行 `flutter build windows` 和 CI。脚本校验版本及待改文件内容，
依赖升级或内容变化会停止配置并要求重新审查补丁；路径解析失败也会停止构建。
若复现 Flutter 3.44.6 在路由/提示层切换时的 Windows 无障碍树崩溃，
可对专用 SDK 显式使用 `-ApplySemanticsBackport`，或单独运行
`scripts/prepare_flutter_windows.ps1`；出处和回归用例见 `scripts/patches/README.md`。
该可选补丁不会关闭无障碍功能，也不会自动修改共享 SDK。
需要安装版时，在 release 构建和许可证收集完成后执行
`pwsh -File scripts/build_windows_installer.ps1 -IsccPath <Inno Setup 的 ISCC.exe 路径>`。

`python scripts/verify_windows_media.py` 使用真实 Windows DLL、FFmpeg 生成的 CENC 夹具，
核对视频和音频逐帧哈希、在线/离线随机 Range、访问限制和会话关闭。
这些离线测试不代表上游在线内容或用户账号导入已通过真实验收。

缓存路径的原生回归在生成上述夹具后运行：

```powershell
$env:FQAPP_TEST_ENCRYPTED_MEDIA = (Resolve-Path build/validation/windows-media/encrypted.mp4).Path
$env:FQAPP_TEST_DECRYPTED_MEDIA = (Resolve-Path build/validation/windows-media/decoded.mp4).Path
flutter test --no-pub test/desktop_cached_media_test.dart
```

该测试从 `CachedEpisode.toSource()` 进入真实 Rust/C 解密链路，核对 6 集缓存的
乱序打开、重开和 Range 拖动，并覆盖含中文、空格、`#`、`%` 的 Windows 路径。
Windows 缓存取流必须使用标准文件 URI，不能直接把盘符路径拼在 `file://` 后。

`dart compile exe scripts/verify_windows_player.dart -o build/verify_windows_player.exe`
后运行 `build/verify_windows_player.exe`，使用与产品一致的 AOT 模式和随包 libmpv，核对加密媒体的 H264 解码尺寸、
播放/暂停/拖动/续播、倍速和静音；该测试不显示视频窗口，窗口及 GPU 呈现需另行实机验收。

`flutter test integration_test/windows_playback_test.dart -d windows --no-pub --dart-define=FQAPP_TEST_MEDIA=<encrypted.mp4 绝对路径>`
会运行真实 Windows 播放页，验证无键盘焦点时的自动起播、连续推进、暂停、进度条拖动与续播。
夹具由上一条原生播放器校验脚本生成；测试不会读取用户的书架进度作为测试数据。

Windows 适配修复可见但未聚焦的窗口被误判为后台、导致只显示首帧的问题，
并保护窗口销毁时的原生回调，避免退出时再次访问已销毁的 Flutter 视图。
`scripts/verify_windows_shutdown.dart` 是独立的退出回归入口，可用
`flutter build windows --debug --target scripts/verify_windows_shutdown.dart --no-pub`
构建后从工作区启动 Debug 程序；它会自动执行正常关闭回调并退出。
退出检查完成后，交付版本须重新使用默认 `lib/main.dart` 入口构建 release。

Android 保留 ExoPlayer；只引用 `media_kit_libs_windows_video`，不打包 Android
libmpv/FFmpeg 原生库。执行 Flutter 测试后构建 Android release 时，须保留 pub
步骤（不要给 `flutter build apk` 加 `--no-pub`），以清除 dev-only 集成测试注册项。
`.github/workflows/windows.yml` 会在相关 PR 中使用未修改的 SDK 构建并验证
桌面布局与原生媒体解密接口；程序包仅作为 Actions artifact 保存。
额外的无界面 libmpv 诊断由手动参数 `verify_player` 显式启用：
目前托管 Windows Server 2025 在释放播放器时持续出现 `0xC0000005`，尚未解决，
不计为通过。本机交互桌面的播放/销毁及窗口集成检查通过，服务端诊断结果单独记录。

## 第三方组件

沿用 Flutter/Rust/C 架构。Windows 播放采用 media_kit/libmpv，系统媒体控制采用 smtc_windows，
文件选择采用 file_selector，窗口管理采用 window_manager。flutter_tts 的固定源码副本仅用于其他平台，
Windows 平台声明已移除；来源与更新方法见 `third_party/flutter_tts/VENDORED.md`。
WebView2 适配器基于 webview_windows 0.4.0，其 MIT 许可和修改说明保存在 third_party/webview_windows。
原项目及第三方许可证随源码/程序一并保留；Flutter 的许可证页面可查看 Dart 依赖许可。
