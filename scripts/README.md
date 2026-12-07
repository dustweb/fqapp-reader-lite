# 构建与维护脚本

除单独注明工作目录外，下列命令从仓库根目录执行。脚本路径被 CI、Gradle 或测试引用；调整位置时同时更新调用方。

## 常用入口

| 脚本 | 用途 | 依赖与输出 |
| --- | --- | --- |
| [format_all.ps1](format_all.ps1) / [.sh](format_all.sh) | 格式化 Dart 和 `scripts/` 中的 JavaScript；支持只检查与按改动范围执行 | Git、Node.js 22+、Dart、锁定的 Prettier；安装与范围见下文 |
| [run_rust_host_tests.ps1](run_rust_host_tests.ps1) / [.sh](run_rust_host_tests.sh) | 选择仓内宿主核心，运行真实 Dart → FRB → 预编译核心集成测试 | Node.js、Flutter；使用本地 Mock 上游和临时运行目录 |
| [verify_android_apk.py](verify_android_apk.py) | 检查 APK 签名、库、版本、资源及 16 KiB 对齐 | Python 3、Android Build-Tools；报告目录由参数指定 |
| [check_native_alignment.cjs](check_native_alignment.cjs) | 检查一个或多个 ELF 库（ARM64/ARM）的 LOAD 段对齐 | Node.js；只读取指定 `.so` |
| [check_line_budget.sh](check_line_budget.sh) | 仅供参考的源码行数报告，无固定上限，不判断通过/失败 | Bash、Python 3、Git；只读已跟踪源码，列出最大的 20 个文件；无预算更新操作，CI 不因此阻塞 |
| [prepare_core.cjs](prepare_core.cjs) | 按 App 版本列出九份成品路径；`--stage-android` 复制 Android 成品，`--host-library` 选择宿主库 | Node.js；直接使用 `prebuilt/core/` 中的库 |
| [prepare_ios_core.sh](prepare_ios_core.sh) / [build_ios.sh](build_ios.sh) | 校验三份 iOS 静态库，按 SDK 分发与合并模拟器库；构建未签名 IPA 和模拟器 App | macOS、Xcode、Flutter；输出 `dist/*.ipa` 与 SHA256 |
| [smoke_ios_launch.py](smoke_ios_launch.py) | 将完整 App 装到已有 iOS 模拟器，核对主界面渲染、核心握手和后端健康 | Python 3、Xcode；日志、截图及记录位于 `build/validation/ios/` |
| [verify_audio_cenc.cjs](verify_audio_cenc.cjs) | 检查播放响应和加密 AAC 样本 | Node.js；会按响应中的地址有限下载 HTTPS 音频，属于在线诊断 |
| [generate_app_icons.py](generate_app_icons.py) | 从品牌源图生成 Android 图标、Windows 图标及应用 Logo | Python 3、Pillow ≥ 9.1；修改已提交图片，普通构建直接使用现有图片 |
| [make_test_media.py](make_test_media.py) | 用 ffmpeg 内置信号源合成播放夹具（MP4 + HLS + 密钥素材） | Python 3、ffmpeg/ffprobe；缺工具时 `--check` 退出码 2，输出到 `build/test-media/`；参数错误先于工具链检查报告，回归见 `test/make_test_media_test.cjs` |

## 成品准备与宿主集成

无需 Rust 工具链或私仓访问权限。公开仓构建直接使用 `prebuilt/core/`：

```powershell
flutter pub get --enforce-lockfile
node scripts/prepare_core.cjs
.\scripts\run_rust_host_tests.ps1
```

Linux/macOS 对应 `bash scripts/run_rust_host_tests.sh`。脚本名称保留现有调用入口，但不再编译 Rust；缺少宿主成品会导致加载失败，不再跳过真实 FFI 测试。Android Gradle 自动复制核心到 `jniLibs`，也可用 `node scripts/prepare_core.cjs --stage-android` 预备。桌面 CMake/Xcode 在打包时嵌入成品。

FRB 生成的 `lib/src/rust/` 属于壳，仍随仓保留，不手改。接口变更由核心维护者同步绑定与成品，成品直接存放在 [prebuilt/core/](../prebuilt/core/)。

## 统一代码格式

首次安装使用 `npm ci --ignore-scripts`（只安装开发工具 Prettier，不影响 App 依赖），
并运行 `flutter pub get --enforce-lockfile`，使 Dart 格式器读到与包一致的语言版本。
CI 固定 Flutter 3.50.0 / Dart 3.14.0 和 Node.js 22；Prettier 3.10.0
由 `package.json` 与 `package-lock.json` 锁定。本地建议使用相同版本，入口会打印实际工具版本。

Windows PowerShell：

```powershell
.\scripts\format_all.ps1                         # 格式化全部支持的源码
.\scripts\format_all.ps1 -Check                  # 只检查，不写源码
.\scripts\format_all.ps1 -Since origin/master    # 仅处理本分支改动涉及的文件
.\scripts\format_all.ps1 -Check -Language dart
```

Linux / macOS / Git Bash：

```bash
bash scripts/format_all.sh
bash scripts/format_all.sh --check
bash scripts/format_all.sh --since origin/master
bash scripts/format_all.sh --check --language dart
```

两个入口共用 `format_all.cjs`，可从任意工作目录调用；也可使用 `npm run format`、
`npm run format:check -- --since origin/master`。`-Language` / `--language` 可选
`all`、`dart`、`javascript`。`-Since` / `--since` 以指定引用与 HEAD 的
merge base 为起点，同时包含暂存、未暂存和未被 Git 忽略的新文件；删除文件不处理，
引用不存在则报错。文件按 NUL 分隔读取并分批传给工具，支持空格路径与 Windows 命令行长度限制。
共享入口的工具准备或参数错误退出 2，检查发现格式问题退出 1，格式器自身错误也以非零
退出；成功（或增量范围内无匹配文件）退出 0。PowerShell 参数绑定错误遵循其退出码。
全量范围为空时报错，所需工具会在写入前统一检查，脚本不会自行下载依赖。

首阶段范围遵循 [#326 的维护者说明](https://github.com/ch6vip/novel-sound/issues/326#issuecomment-6805536952)：

| 语言 | 文件范围 | 固定规则 |
| --- | --- | --- |
| Dart | `lib/`、`test/`、`integration_test/`、`scripts/` 中的 `.dart` | `analysis_options.yaml` 的 `formatter`：80 列、自动尾逗号 |
| JavaScript | `scripts/` 中的 `.js`、`.cjs`、`.mjs` | `.prettierrc.json`：80 列、2 空格、单引号、分号、尾逗号 |

`lib/src/rust/`、Dart 的 `.g.dart` / `.freezed.dart`、第三方代码、
构建目录及 Git 忽略的本地资料不在范围内。Rust 格式检查在私仓执行。
`.editorconfig` 与 `.gitattributes` 保持支持语言的缩进和 LF 换行一致；旧 Windows
工作区保留的 CRLF 也会被 `--check` 报告，格式化后统一为 LF。
Dart 原生格式器保留原换行，因此入口会额外检查，并在格式化成功后规范为 LF；
该步骤同样遵守增量范围和生成文件排除规则。
C/C++、Kotlin/Java、Python、PowerShell/Shell 的自动格式化留待各自规则确定后扩展。

`.github/workflows/format.yml` 在 PR 与 master push 中检查本次改动的文件，并全量检查
已有 JavaScript 格式基线；手动触发检查该全量基线。
历史 Dart 格式随相关文件后续修改逐步收敛；当前全量 `--check` 可能报告已有差异，
本次工具接入不批量改写 Dart 或既有测试。CI 始终只检查，不写入、不自动提交格式修改。

## 常规验证

```powershell
.\scripts\format_all.ps1 -Check -Language dart
flutter analyze --no-pub
flutter test --no-pub --concurrency=2
node --test test/web_assets_test.cjs test/verify_audio_cenc_test.cjs test/build_rust_backend_scripts_test.cjs
```

`flutter test` 使用仓内宿主成品运行 FRB 集成；库缺失会失败。`run_rust_host_tests.*` 会先选择宿主成品再执行这组测试。C/JNI 主机回归和编译器要求见 [native/README.md](../native/README.md)。Android JVM 测试须在 `android/` 目录中执行：Windows 使用 `.\gradlew.bat :app:testDebugUnitTest`，Linux/macOS 使用 `./gradlew :app:testDebugUnitTest`。

## APK、诊断与资源

### 合成媒体夹具

真机播放检查不必依赖上游抓包（文案、域名、凭据都会变，换台机器就复现不了）。
`make_test_media.py` 用 ffmpeg 内置信号源生成一份可重放的夹具：

```powershell
python scripts/make_test_media.py --check            # 只报工具链是否齐全，缺工具退出码 3
python scripts/make_test_media.py                    # build/test-media/：clear.mp4 + HLS + key.bin
python scripts/make_test_media.py --seconds 12 --size 640x360 --force
```

产物全部落在 `build/`（已忽略）。给定 `--seconds/--size` 时，**同一套 ffmpeg 构建**下逐字节可复现，
因此 `fixture.json` 里的 `clip_sha256` 可以当断言用；`fixture.json` 同时记录了 `ffmpeg` 版本，
换机器后哈希不同先对版本，而不是怀疑夹具本身。

生成的 `clear.m3u8` 是**明文**播放列表（分片没有加密，播放列表里没有 `EXT-X-KEY` 行）。
`key.bin` 只是提供与解密清单同形的密钥素材——16 字节原始密钥加一个 `key-info.txt` 指针，
供需要加密播放列表的用例自行用 `-hls_key_info_file` 重新生成，不要以为它已经被接上了。

顺带说清上游身份参数的位置：`version_name`/`version_code`/UA 这类**设备注册**用的值改
`assets/config/config.json` 的 `upstream` 段、重新打包即可（缺省值与改动前一致）。范围仅限
设备注册：正文 / 目录 / 搜索 / 短剧端点的版本号由私仓核心实现维护，通用请求 UA
由核心的 `DEFAULT_USER_AGENT` 决定。`config.json` 随包发布，设备上的部署
副本每次启动都会被包内副本覆盖；身份在后端每次启动时重新读取，但要换配置仍需重新打包并重启
App。上游改的是签名算法或注册协议（逻辑）时同样要发版。

改的时候注意三点（细节见 `DEVELOPMENT.md`）：`version_name` 和 `version_code` 是同一个版本的两种
写法、无法互相推导，**必须一起写**，只写一个后端会当作配置错误拒绝启动；段内字段名写错
（`useragent` 而不是 `user_agent`）同样会让 `Config::load` 失败，不会被静默忽略；改了版本号后，
**用旧版本号注册的设备会在后端启动时退役**，不会继续被发出去。

### 番茄采集的本机转换

将应用导出的原始 ZIP 解包到独立目录后，可直接使用 Dart 转换为兼容本机备份格式的 JSON：

```powershell
dart scripts/convert_fanqie_capture.dart <解包目录> <新输出文件.json> [目录响应缓存目录]
```

转换器与 Android 导入共用小说筛选、去重和章节 ID 匹配代码；输出包含书架和历史。
可选缓存目录中的 `<bookId>.json` 为现有 `/api/directory` 接口的完整响应。
没有目录时保留章节 ID，不猜章节序号；不会下载正文或访问账号。输出含个人阅读数据，请勿入库。

```powershell
flutter build apk --release --target-platform android-arm,android-arm64 --split-per-abi
python scripts/verify_android_apk.py --help
node scripts/check_native_alignment.cjs android/app/src/main/jniLibs/arm64-v8a/libfqapi_core.so android/app/src/main/jniLibs/armeabi-v7a/libfqapi_core.so
node scripts/prepare_core.cjs
node scripts/verify_audio_cenc.cjs build/diagnostics/play-response.json
python scripts/generate_app_icons.py
```

APK 校验须传入 `--apk`、`--build-tools`、`--report-dir` 以及预期签名指纹，完整示例见本地
`docs/release-signing.md`（不入库）。只在没有正式签名材料的场景（fork、本地检视构建）才加
`--allow-unsigned`，此时报告里 `signature.signed` 为 `false`，其余检查照常执行。
`--help` 只显示参数，不算通过 APK 验证。

`verify_audio_cenc.cjs` 的 AAC 样本头匹配是诊断线索，不等于解码器播放成功。图标生成细节见 [品牌资源说明](../assets/branding/README.md)。诊断输出放在 `build/`；经用户验收的发布资料按版本存入 `release-archives/`。
