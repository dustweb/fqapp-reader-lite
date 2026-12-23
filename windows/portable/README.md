# Windows x64 便携 ZIP 更新

这是可选的独立发行方式。默认构建保留原来的 Windows 目录、数据迁移和手动检查更新。普通构建任务不接触项目签名密钥：`windows.yml` 在 master/tag 构建时只暂存未签名的便携应用目录，签名由手动触发的 `windows-portable-sign.yml` 在受保护环境里完成（见下「发布流程」）。

## 用户操作

便携包内的 [使用说明](USER_GUIDE.md) 随程序放在 `versions/A/使用说明.md`，更新后另一份程序在 `versions/B/`。请先备份整个目录，删除便携版目录会一并删除 `profile/` 中的书架和进度。

首次使用需将完整便携包解压到空的、本地可写的短路径。仅运行根目录 `fqapp.exe`。请勿覆盖普通版或将旧版的 Hive 目录复制进来。便携版的 `profile/` 单独保存数据，系统加密的凭据不保证能在另一台机器上使用。

支持首次导入的启动器会在创建 `profile/` 前检查当前 Windows 用户的普通版数据。请先退出普通版。选择「导入已有数据」会复制书架、进度、书签、划线、阅读时长、离线章节和配图，以及字号、主题等常用设置。普通版数据保持原样，两边后续进度各自保存。选择「全新开始」会创建独立书架。想稍后再选，直接关闭询问窗口。已有 `profile/`（包括空目录）时不会再导入或合并。

只支持已完成普通版数据目录迁移的明文数据。启用应用锁、仍有旧加密数据或文件被占用时，请先回普通版处理。不会导入账号凭据、插件、设备专属设置、本地图书文件或音视频文件。本地图书需重新导入。旧版根启动器不会随应用更新，要使用首次导入功能，请将含新启动器的完整便携包解压到新目录。

启动器在同一磁盘的 `import-*` 临时目录复制并核对文件，校验通过后才整体改名为 `profile/`。中断后从原入口重开即可。若尚未完成，可重新选择导入。强制结束进程可能留下含阅读数据的临时目录，不会把它当作正式数据使用，请勿对外分享。

在「关于 → 检查更新」查看当前频道。只有正式版或预览版找到同频道的后续提交、GitHub 资产符合预期、启动器验签通过且当前构建在兼容名单内，才会出现「更新并重启」。不满足条件时仍可打开发布页。点击确认后才下载 ZIP，下载或校验时可以取消。下载意外中断后，重新检查并确认同一份更新即可续传。服务器忽略区间请求时会重新下载，切换前仍会校验完整 ZIP。

根目录的启动器保持不变。程序放在 `versions/A` 或 `versions/B`，下载断点按签名清单摘要保存在 `state/`，校验和解压使用其中的临时子目录。需要给现用程序、另一份程序、下载文件和临时解压留出空间。发生中断时确保旧进程已退出，再从原快捷方式打开。不要手动编辑状态或删除数据。若两个程序目录或已确认版本的记录损坏，保留目录和 `state/events.log` 以便排查。

## 构建和发布边界

1. 对官方仓库的同一份 Windows 源码，独立生成普通包和便携版应用目录。便携版沿用 Windows 的 x64 Release 构建、许可证和依赖收集流程，额外传入 `--dart-define=FQAPP_WINDOWS_PORTABLE=true`。同时传入 `FQAPP_BUILD_CHANNEL`（`release` 或 `preview`）、`FQAPP_BUILD_REPOSITORY=ch6vip/novel-sound` 和 `FQAPP_BUILD_SHA`（Windows 实际编译提交的 40 位小写 SHA）。不能用普通版 EXE 代替便携版。
2. 在隔离的受保护环境用审核过的工具构建启动器和签名工具。运行 `build.ps1 -PublicKey $publicXml -OutDir $newToolsDir`，传入 RSA-3072 公开参数。启动器只有公钥。签名工具从标准输入接收对应的私钥 XML，不能将私钥放进参数、代码、普通构建任务、日志或产物。禁止在持有密钥的任务里运行待签程序或来自 PR 的脚本。
3. 调用 `Signer.exe pack <频道> <Windows提交> <三段版本号> <普通ZIP路径> <便携程序目录> <新输出目录>`。它签署程序目录内的 `slot.signed`，再生成最终的 `fqapp-windows-portable-v<版本>.zip`。包中只有根启动器和 `versions/A/`。记录输出的清单和 ZIP 摘要。首次分发或未经兼容验证时，只提供手动安装。
4. 在无签名权限的隔离环境测试源版本和目标版本。至少验证下节的数据往返和实际 Windows 启动、阅读、升级、失败恢复。不能据版本号自动批准。对照构建记录检查普通 ZIP、便携 ZIP 和 Windows 提交，确认内容对应。
5. 由受保护的发布任务调用 `Signer.exe approve <最终便携ZIP> <ZIP摘要> <目标清单摘要> <已测试的旧程序目录> <旧清单摘要>`。可追加多组经验证的旧目录和摘要。目录应直接包含 `slot.signed`，均使用隔离的发布产物副本。摘要为小写 SHA-256，清单摘要包含签名行。批准仅生成外层 `.zip.signed`，不再改动 ZIP。
6. 同一 GitHub Release 保留 `fqapp-windows-v<版本>.zip` 和原更新检查需要的报告，另上传便携 ZIP 和同名附加 `.signed` 的清单。发布时复核三个资产的摘要，客户端也会核对。滚动预览复用旧构建时必须保留原始文件和签名，不能用新的标签或发布基准重标旧包。

当前只信任启动器内的单个公钥，公钥公开在 `windows/portable/public-key.xml`。没有在线换钥或启动器自更新。更换密钥或更新启动器协议需要重新下发经核实的启动器，旧版校验失败时保留手动入口。

## 发布流程

1. `windows.yml` 仅在推送到 `master` 或打 `v*` tag（`push` 事件）时，额外构建便携变体（`FQAPP_WINDOWS_PORTABLE=true` 及频道/仓库/提交 defines），把未签名应用目录和来源元数据（频道、Windows 提交、版本号、普通 ZIP 摘要）作为 artifact `novel-sound-windows-portable-app` 暂存 30 天，同时把该次构建的普通包 `novel-sound-windows-x64-preview` 保留期同步设为 30 天。PR 和手动 `workflow_dispatch` 不跑这一步，普通任务不接触私钥；PR CI 会校验 `windows/portable/public-key.xml` 格式并冒烟编译启动器/签名工具。
2. 发布新的 Windows 预览构建后，维护者在 `windows-signing` 审批对应 Windows run 的 `pack` 申请。正式版和手动补签仍需在发布完成后手动触发 `windows-portable-sign.yml`，选择 `pack`，填写目标 Release（`preview` 或 `v<版本>`）、三段版本号和 `windows.yml` push run id，留空 `preview_normal_sha256`。手动重新打包会移除旧许可并覆盖便携 ZIP。
   签包任务从受审查的 `master` 或 `v*` tag 提交构建启动器和工具，复核 Windows 构建来源、暂存元数据及发布页上普通 ZIP 的摘要后，经标准输入向 `Signer.exe pack` 提供私钥。上传的便携 ZIP 同时存为 30 天 artifact `windows-portable-packed`，供后续比对和升级批准引用。此时仅支持手动安装。
3. 源版本到目标版本的数据兼容验证通过后，手动触发 `approve` 模式，填目标 ZIP 摘要、目标清单摘要（pack 输出的 Inventory）和 `sources`（多项用分号 `;` 或换行分隔，每项格式为 `<v<版本>|run:<pack_run_id>> <源清单摘要>`：不可变正式版直接填 `v<版本>`，滚动预览版填旧次 `pack` 摘要里输出的 `run:<pack_run_id>`，不能直接填可变的 `preview`）。它会复核目标 Release 上普通 ZIP 与便携 ZIP 摘要，从对应源 Release 或 `windows-portable-packed` artifact 取 `versions/A` 作为已测试旧目录，调用 `Signer.exe approve` 生成清单并在二次核对清单内普通包摘要与 tag 提交后上传 `.zip.signed`，自动更新才对这些源版本开放。

首次运行前必须由维护者在 GitHub 仓库设置里建好 Environment `windows-signing`：开启 required reviewers、部署分支只允许 `master` 和 `v*` tag，并把 RSA-3072 私钥 XML **仅**存为该 Environment 的 secret `WINDOWS_PORTABLE_SIGNING_KEY`。该 secret 名刻意区别于仓库级旧 secret `WINDOWS_UPDATE_SIGNING_KEY` 以免误读旧密钥；因为 GitHub Actions 在 Environment 缺少同名 secret 时会回退到仓库/组织级同名 secret，所以严禁在仓库级或组织级创建 `WINDOWS_PORTABLE_SIGNING_KEY`。私钥迁入 Environment 后应删除仓库级旧 secret `WINDOWS_UPDATE_SIGNING_KEY`。注意：Environment 不存在时首次运行会被 GitHub 自动创建且无保护规则，所以必须先建好再触发。

### 预览版刷新

官方仓库从 `master` 刷新预览时，只有确认普通 Windows ZIP 的 SHA-256 发生变化，才会在普通发布成功后单独申请一次 `pack`。申请任务只读仓库内容，使用 Actions 写权限调度任务。它先检查审批规则、Windows 构建和两份暂存产物。申请绑定普通 ZIP 摘要和 Windows run。自动申请按普通 ZIP 摘要分组，重跑旧任务不会取消新构建的申请，同一摘要的重复请求也不会打断进行中的签包。

自动申请在进入审批前先由只读任务复查当前普通 ZIP、Windows 构建和两份产物。普通包已变化或已有便携资产时跳过审批。等待审批期间普通预览可照常刷新，已进入审批的旧申请可能仍在列表中。审批通过后，签包任务核对当前预览，记录发布页 ID 和签出的 ZIP 摘要。独立上传任务只取本次签包的存档，和预览页重建排队执行。若页面被重建、普通包变化、已有便携资产、审批规则撤掉或存档摘要不符，上传停止。自动申请不能覆盖文件、撤销许可或执行 `approve`。

首次发布、旧普通包无法确认、申请失败或暂存产物过期时，普通发布不受影响。若普通 ZIP 已发布，但新推送取消了尚未发出的申请，请先查看签包工作流有无对应的 Windows run，再按需手动补签。后续刷新若沿用同一个普通包，不会因缺少便携包或升级许可自动补签。

滚动预览仍会重建 `preview` Release。普通 Windows ZIP 摘要不变时，`release.yml` 只从刷新前的当前预览页取便携包，核对公钥签名、预览频道、实际 Windows 提交、版本和普通包摘要。已有 `.zip.signed` 必须同时匹配清单、整个 ZIP 的摘要和大小，才会原样保留。撤销许可时删除预览页上的 `.zip.signed` 即可。刷新不会从历史任务找回许可，也不会新增升级来源。

只剩手动安装包时，内层清单不覆盖根启动器，因此还要用最近一次成功的 master 签包任务的 `windows-portable-packed` 核对整个 ZIP。历史产物只作比对，过期、缺失或不匹配就跳过。普通包按原清单发布并通过核验后才上传可选资产，先 ZIP 后许可。核验失败、发布中断或上传失败可能需要重新手动 `pack`，如需升级仍须单独 `approve`。正式发布不走复用流程。

## 验收

在 Windows x64、PowerShell 7、.NET Framework 4.8、Python 3 和项目 Flutter 工具链下执行。所有测试只用临时目录和合成数据。

- `package_test.ps1` 验证签名、频道、提交、确认后换包、文件路径、大小和架构。
- 从仓库根目录运行 `windows/portable/profile_import_test.ps1`，用合成书架测试导入中断、已有目录保护、凭据过滤、离线阅读和两边进度独立。
- `launcher_test.ps1` 用独立小程序和快捷方式验证连续更新、中断、互斥、健康检查和回滚。超时后等待试启进程真正退出。试启未成功时上一个版本仍是已确认版本。
- `release_test.ps1` 在内存中生成临时密钥并签发三个测试构建，通过回环 HTTP 验证下载、断点续传、错误区间、取消、验签、两次切换、损坏恢复和重试。另用模拟发布页和构建产物检查复用、撤销、自动申请、旧任务重跑、不同摘要的并发分组、审批规则变化和签包存档被替换等情形。测试网络入口只编进独立测试工具，发行启动器固定使用官方 GitHub Release。
- 将同一份 `compatibility_test.dart` 放入待测的两个隔离源码副本的 `windows/portable/`。各自运行 `flutter pub get --enforce-lockfile`，共用同一临时根目录和新的 32 位小写十六进制运行标识。依次在旧版、新版、旧版执行以下命令，阶段分别用 `seed`、`write`、`verify`。每次都用新进程。测试会保留临时目录中的 `fq-profile-<运行标识>` 供复查。

```powershell
flutter test --no-pub --dart-define=FQAPP_COMPAT_RUN=$runId --dart-define=FQAPP_COMPAT_PHASE=$phase windows/portable/compatibility_test.dart
```

该测试覆盖书架、进度、书签、划线、设置、离线章节和插图。它验证两份源码的数据读写，不能代替对最终 ZIP 的验收。涉及未经验证的启动迁移时，请勿签发升级许可。

## 更新失败时

在「关于 → 检查更新」查看失败原因或上次启动恢复结果。点击「复制诊断」可复制版本、频道、短提交号、失败阶段、错误码和固定提示，有空间测量结果时也会附上字节数。诊断不包含目录、网址、原始日志或阅读数据，也不会自动发送。已安装的根启动器不会随应用升级，详细错误分类、空间检查和残留清理需要包含这些功能的启动器。

下载前按剩余下载量加一份 ZIP 大小估算空间。服务器不支持续传时按重新下载整包计算。校验 ZIP 后，解压前再按实际需要写出的文件总量检查。每次额外预留 16 MiB，不预支删除旧版本能腾出的空间。提示空间不足时，可释放便携版所在磁盘的空间后重试。已完整下载并通过校验的包可复用。

确认更新后，或检查时发现空间不足，启动器会在持有更新锁、验证当前版本及更新清单后，尝试清理 `state/transfer-*` 中可通过签名清单核实的临时文件。遇到无法核实的内容、链接或旧版本目录会跳过整个目录。清理不按时间删除下载断点，也不清理 `versions/`、`profile/` 或回滚凭据。
