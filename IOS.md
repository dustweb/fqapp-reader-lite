# iOS 版：构建与已知限制

iOS 核心以静态库随仓分发，App 版本为 `1.0.207+213`。三份原始 `.a` 来自 novel-core CI run `48646171343`，取包后已使用私仓原有 `build_core.py assemble` 在本地逐一校验来源、iOS 运行记录、SHA256 与大小（远端组装 job 受账户计费限制未启动）。原始成品统一放在 `prebuilt/core/`；构建前校验并分发到按 SDK 区分的 `ios/Frameworks/`，不需要私仓权限或 Rust 工具链。三份库共 46,212,520 字节（46.21 MB / 44.07 MiB），Git 压缩后的实际体积另受压缩与历史影响。

## 构建环境

| 组件 | 版本 | 备注 |
|---|---|---|
| macOS | GitHub `macos-15` runner 或本地 Mac | Windows 不执行 Apple 编译 |
| Xcode | CI 26.2 | `/Applications/Xcode_26.2.app/Contents/Developer`，与 macOS CI 一致 |
| Flutter | **3.50.0** | 与 `pubspec.lock`、Android / Windows / Linux CI 保持一致 |
| CocoaPods | 1.17.0 | `brew install cocoapods`（系统 Ruby 太旧，别用 gem 装） |
| 预编译 iOS 核心 | `1.0.207+213` 三份 `.a` | 真机 ARM64；模拟器 ARM64 / x86_64；最低 iOS 15.0 |

## 构建

```bash
flutter config --no-enable-swift-package-manager
flutter pub get --enforce-lockfile
bash scripts/build_ios.sh
python3 scripts/smoke_ios_launch.py
```

构建入口先执行 `scripts/prepare_ios_core.sh` 校验原始库。真机库复制为 `ios/Frameworks/iphoneos/libfqapi_core.a`；两份模拟器库仅彼此 `lipo -create`，生成 `ios/Frameworks/iphonesimulator/libfqapi_core.a`。完整映射见 [Frameworks 说明](ios/Frameworks/README.md)。SHA256 期望值统一维护在准备脚本中，来源为上述组装记录。

原先 Runner 的 `Run Script` 阶段无条件打印“本批没有 iOS 核心”并 `exit 1`，现在恢复为校验与分发后调用 Flutter `xcode_backend.sh build`。原先仅限 `iphoneos` 的支持平台设置同时允许 `iphonesimulator`。加载契约、FRB 绑定、`-force_load`、符号导出与系统链接依赖均保留。

未签名真机 Release App 打入 `Payload/Runner.app` 后压成 `dist/fqapp-1.0.207+213-ios-unsigned.ipa`，旁附 SHA256。它需要自行签名才能安装到 iPhone；构建不读取签名密钥、不发 Release、不打 tag。

## 没有 Mac 或 iPhone 时

`.github/workflows/ios.yml` 在 PR、master 相关改动和手动触发时使用 `macos-15` 构建，单独上传 `fqapp-ios-unsigned` 与 `ios-validation` artifact，不接入正式或预览发布流程。

模拟器使用同一份源码的完整 App Debug 构建，在 runner 已有 iPhone 模拟器上安装并启动。仅模拟器构建启用 `FQAPP_IOS_SMOKE` 诊断：正常 `ExternalLibrary.process()` / FRB 初始化和真实 `version()` 调用成功、后端健康、主界面 RootShell 挂载并渲染后才报告。脚本核对版本 `fqapi_core 0.1.0`、FRB hash、健康与渲染标记，并保留启动日志、设备信息和主界面截图。IPA 使用普通 Release 构建，不启用该诊断。

验收以当前提交 CI 的 `validation.json`、启动日志和实际截图为准；工作流文件本身不代表已通过。**真机仅编译与链接通过，运行验证为模拟器** 是成功运行本作业后的验证边界，不代表已在 iPhone 安装或运行。

模拟器启动证据只代表冷启动，不代表搜索、播放、登录、分享或 TTS 交互已经验收；
锁屏后台音频、来电和蓝牙中断仍需真机。生产上游媒体源、实际声音、登录及分享仍需单独验收；
原生媒体快照接口仅编译进 Debug，正式 Release 包不包含。

## 签名

`DEVELOPMENT_TEAM` 不入库。首次构建前把它放进本地文件：

```bash
cp ios/Flutter/Signing.xcconfig.example ios/Flutter/Signing.xcconfig
# 把 DEVELOPMENT_TEAM 改成自己的 Team ID；该文件已被 ios/.gitignore 忽略
```

只要改 `Signing.xcconfig` 就够了，别在 Xcode 的 Signing 页里再选一次 Team——那样
Xcode 会把 `DEVELOPMENT_TEAM` 写回 `ios/Runner.xcodeproj/project.pbxproj`，让工程文件变脏。
`CODE_SIGN_STYLE` 仍是 Automatic，Team 由 xcconfig 供值。

装到真机可以走自签（免费 Apple ID 7 天有效，过期后 App 闪退，重新签一次即可）。
下面的命令按你自己的签名脚本替换：

```bash
BUNDLE_ID=com.fqapp.fqapp IPA=dist/fqapp-1.0.207+213-ios-unsigned.ipa ./your-sign-script.sh
```

## iOS 专用改动（为什么需要）

1. **Rust 核心以静态库链接**。iOS 不允许从 App 包内 dlopen 共享库，所以：
   - 按 SDK 分目录的 `libfqapi_core.a` 由仓内三份原始成品生成，不恢复公开仓 Rust 源码构建；
   - `ios/Flutter/{Debug,Release}.xcconfig` 共用 `Core.xcconfig` 的三个必需设置：
     - `-force_load` 把静态库目标文件全部装进来；
     - `DEAD_CODE_STRIPPING = NO`，否则「只在运行时 dlsym」的符号会被 dead_strip 删掉；
     - `-Wl,-export_dynamic`，主可执行文件默认不导出全局符号，dlsym 会找不到 Rust 入口；
   - `lib/services/rust_bootstrap_io.dart` 在 iOS 上改用 `ExternalLibrary.process()`（接缝在 `lib/services/backend_transport.dart` 的 `runtimeInitializer`）。
2. **桌面专用依赖**（`webview_windows` / `smtc_windows` / `window_manager` / `screen_retriever`）不需要条件导入：它们都能在 iOS 上编译，运行时只在 `isWindowsDesktop` 分支调用。
3. **进程内播放适配**：`IosPlatform` 将播放器通道接到 `DesktopPlatform` 的 `media_kit` 播放器，视频页面使用 `VideoController` 表面。加密音视频经 Rust 的本机会话解密；原生入口通过进程导出符号读取。亮屏锁使用 `wakelock_plus`，不会调用 Windows 系统 API。
4. **图标与应用名**：`scripts/generate_ios_app_icon.py` 从 `assets/branding/app_icon_source.png` 生成 1024 无 alpha 图标（复用 Android 生成器的「去纸张外框」逻辑），`CFBundleDisplayName` 设为「什锦铺」。
5. **使用 CocoaPods**：构建前执行 `flutter config --no-enable-swift-package-manager`，与当前 Podfile 和锁文件保持一致。
6. **文件与网页登录**：TXT/EPUB 和 JSON 导入传入 iOS UTI；文件导出通过系统分享面板，取消不算成功。番茄登录使用 `WKWebView`，成功或取消都结束原登录请求。
7. **系统朗读与后台音频**：朗读使用 `AVSpeechSynthesizer`，`SystemTtsBridge` 为每个原生 utterance 保存 ID，转发开始、字符范围和完成事件；取消先清除旧 ID，避免回调串句。听书、视频及朗读通过同一 `AudioSessionBridge` 管理会话，在播放前配置 `playback` 并激活，停止后释放；冷启动不抢占音频。`Info.plist` 声明后台音频。系统语音设置入口显示手动前往设置的说明。媒体卡片、系统控制键与中断恢复的所有权和验收范围见 [IOS_MEDIA_SESSION.md](IOS_MEDIA_SESSION.md)。

核心库设置在 iOS 隐藏“导入核心库”操作，并说明静态核心随 App 更新；仍可查看内置核心版本。导入管理器原有平台检查也拒绝 iOS，其他平台行为不变。

## 已知限制

- 视频、音频、系统朗读、文件选择和网页登录的 iOS 适配已接入源码；仍需完成 Mac 签名构建与真机验证，不能以 Windows 宿主检查代替。
- 画中画和悬浮窗尚未接入。锁屏媒体卡片与控制键已接入；后台音频、锁屏、来电恢复、蓝牙路由和播放器相互接管的实际行为需在 iPhone 上验证。
- 分享成功返回的是应用临时文件路径；文件是否已存入「文件」或发送到其他应用由用户选择的分享操作决定。
- 阅读亮度、墨水屏和其他 Android 专有能力继续按平台支持情况降级；LAN 分享与番茄接口兼容性需要单独验证。
- 免费 Apple ID 签名 7 天过期，过期后 App 闪退，重跑一次自签脚本即可。

## 与 Android 构建的关系

当前仓库统一使用 Flutter 3.50.0 / Dart 3.14.0；Android、Windows 和 Linux CI 使用同一工具链。
iOS 通过独立 macOS runner 作业产出 artifact；不改变 Android 或桌面发布流程。
