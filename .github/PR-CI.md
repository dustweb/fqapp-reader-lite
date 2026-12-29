# PR 检查范围

在 Actions 的 **PR validation → plan** 摘要中查看本次选择。计划基于 GitHub 合并后的文件差异，重命名同时考虑新旧路径。混合修改取并集，未知文件、无法确认差异、依赖、打包资源、分流器或 Gate 变动和合并队列走全量。

| 变更 | 自动检查 |
| --- | --- |
| 已识别的文档、工作流测试、MuMu 测量脚本、独立专项工作流 | 格式与工作流契约，保留独立专项各自的触发规则 |
| 已识别的 Flutter 组件测试 | 上述检查、静态分析与完整 Dart 六分片 |
| 白名单内的书架、首页等界面 | 上述检查、Android APK 和运行时、iOS 模拟器 |
| 平台目录、对应的构建工作流和专用构建脚本 | 格式、Dart 全量及对应平台。iOS 同时构建模拟器与真机包 |
| 桌面专用组件 | 格式、Dart 全量及 Windows、macOS、Linux |
| 其他 | 格式、Dart 全量及五个平台 |

设置页和经典书架标题栏会追加 Windows 和 Linux。书架同步工具栏会追加 Windows 和 macOS。共享 Apple PR 准备动作由 macOS 构建使用，`scripts/ci_plugin_host.sh` 同时触发 Android 和 macOS。只有明确列入 `scripts/ci_changes.py` 的工具和工作流可以缩小范围。

涉及 HEIF 解码的封面和插图组件还会运行 Windows 检查。根目录 LICENSE 会打包进桌面应用，走全量检查。

修改 PR 目标分支会重新规划。只修改标题、正文或无关标签（包括未支持的 `ci:*` 标签）不会取消进行中的验证。添加或移除下列标签会按当前标签和完整差异重新规划，旧的 PR 验证会取消。

- `ci:full` 运行全部五个平台。
- `ci:android`、`ci:ios`、`ci:windows`、`ci:macos`、`ci:linux` 添加对应平台。标签无法关闭自动选中的任务。

PR 产物在 **PR validation** 运行页下载。Dart 分片由 Android 工作流承载，因此只有 Dart 测试时也能看到 Android 任务组，APK 和运行时会跳过。iOS 任务组可以只编译模拟器。

**CI Gate** 汇总格式和五个平台工作流。要求 Dart 时，分片 0 到 5 必须分别报告测试成功。计划不完整，或计划内工作流及其 Dart、APK、Android 运行时、iOS 模拟器和真机任务失败、取消或意外跳过均不通过。PR 历史、EPUB、原生、插件和更新等专项工作流仍独立触发，合并前也要查看其结果。仓库的分支保护未自动修改。

iOS 真机未签名 IPA 和模拟器 App 均由 Linux ARM64 上的 iDroid 构建。手动运行时可勾选额外编译模拟器 App。WASM 插件专项仍在 macOS 上启动模拟器。

平台 push、标签和 Release 继续按各自原规则执行。PR 对资源文件的全量验证不会改变 master 的产物复用范围。需要回退时整体回退第二阶段提交，即可恢复各平台原有的 PR 入口和第一阶段的报告模式。
