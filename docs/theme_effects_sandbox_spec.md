# 三期主题特效扩展：沙箱规格与最小验证报告

> 状态：**规格评审中（本轮仅交付规格与纯 Dart 最小验证原型，不接入编辑器/渲染 UI，不实现特效本体，待确认后再实施三期接入）。**

## 1. 目标与范围
允许主题包在 `extensions.presentation.effects` 中声明扩展动态特效（如声明式渐变粒子参数或受限 Fragment Shader / 安全脚本表达），同时严格保证：
- **零权限泄漏**：无网络访问、无本地文件访问、无平台通道（MethodChannel / FFI）调用、无进程/环境变量访问。
- **可预测性能**：严格限制单帧计算时间与帧率，异常或掉帧立即熔断并回退到内置安全效果（`gradient` 或 `none`）。
- **既有约束不变**：墨水屏模式始终绕过、系统「减弱动态效果」绕过、应用切后台或路由被遮挡时停帧、ZIP 路径穿越/炸弹/大小防线同样生效。

## 2. 沙箱隔离边界

| 能力面 | 策略 | 拦截与校验机制 |
|---|---|---|
| 网络访问 | **完全禁止** | 静态拒绝 `http://`、`https://`、`ws://`、`wss://`、`fetch`、`XMLHttpRequest`、`HttpClient`、`Socket`、`WebSocket`；运行时不注入任何网络 API。 |
| 文件与存储 | **完全禁止** | 静态拒绝 `dart:io`、`File(`、`Directory(`、`Platform.`、`openFile`、`readAs`、`path_provider`、`SharedPreferences`；仅允许传入只读数值 Uniform（时间 `uTime`、画布尺寸 `uSize`、主题色板 `uPrimary/uSecondary/uSurface`）。 |
| 原生桥与动态代码 | **完全禁止** | 静态拒绝 `MethodChannel`、`EventChannel`、`eval`、`Function(`、`import(`、`require(`、`Process.`、`Isolate.`。 |
| 资源大小与复杂度 | **硬性上限** | 单特效载荷 ≤ **64 KB**（UTF-8 字节）；单包最多声明 **1 个**自定义特效；JSON/配置嵌套深度 ≤ 16；指令/声明条目上限 ≤ 256。 |
| 渲染隔离 | **独立 RepaintBoundary** | 未来接入渲染时，特效仅绘制于 `IgnorePointer` + `RepaintBoundary` 背景层，永不拦截手势与文字焦点。 |

## 3. 超时与帧率熔断策略

为防止低端设备发热、掉帧或死循环卡死主线程，运行态采用 **双阈值熔断器（`ThemeEffectCircuitBreaker`）**：

1. **单帧执行超时**：单次帧评估耗时超过 **4.0 ms**（60 fps 16.67 ms 预算的 ~24%）计为一次超预算；单次超过 **16.0 ms**（硬超时）**单帧直接熔断**。
2. **连续超预算 / 低帧率熔断**：
   - 连续 **3 次**单帧耗时 > 4.0 ms → 熔断；
   - 或连续 **3 个采样窗口**有效帧率 < **45 fps** → 熔断。
3. **运行异常立即熔断**：捕获任何同步/异步异常（编译失败、参数越界、渲染异常）→ 计数置满并**立即熔断**，绝不向 Flutter 框架抛未捕获异常。
4. **熔断回退目标**：熔断后自动切换到内置静态效果（优先 `gradient`，若包指定降级为无效果则回退 `none`），同一会话内不再反复重试该故障特效，并在状态对象中保留可诊断的 `fallbackReason`。
5. **环境强制绕过（不计为故障）**：
   - `einkMode == true` → 强制返回 `none`；
   - `disableAnimations == true`（系统减少动态效果）→ 强制回退静态 `gradient` 或 `none`；
   - `appBackgrounded == true` / `tickerEnabled == false` → 暂停时钟推进（0 帧消耗）。

## 4. 导入警告与用户确认交互规格

当 `ThemePackageFiles` / `LegadoThemeImporter` 检测到主题包携带自定义特效（如 `manifest.json` 含非 `material` 的 `composeEngine`、包含 `shader`/`script` 字段或自有包声明 `effects.custom`）时：
1. **单独高亮警告区**：导入确认弹窗中以醒目警示容器（`errorContainer` / 警示图标）单独列出：
   - 特效类型与大小（如「含自定义着色器/特效，12 KB」）；
   - 沙箱约束说明（「运行于受限沙箱：无网络、无文件访问；如卡顿或报错将自动回退内置效果」）。
2. **明确选择项**：提供「仅导入配色与资源（禁用特效）」与「信任并启用特效」两项操作（安全默认倾向禁用特效或显式确认后再启用）。

## 5. 最小验证原型与测试结果

本轮在 [theme_effect_sandbox.dart](file:///C:/Users/ch6vip/.paseo/worktrees/1lzucmq8/young-husky/lib/services/theme_effect_sandbox.dart) 中实现了纯 Dart 沙箱静态校验器（`ThemeEffectSandboxValidator`）与运行态熔断回退状态机（`ThemeEffectCircuitBreaker`），未接入任何 UI 或渲染器，并通过 [theme_effect_sandbox_test.dart](file:///C:/Users/ch6vip/.paseo/worktrees/1lzucmq8/young-husky/test/theme_effect_sandbox_test.dart) 完成全部 7 组最小验证：

1. **网络访问拦截**：含 `http://`、`fetch(`、`WebSocket` 的载荷全部被静态拒绝，返回可读拦截原因。
2. **文件与通道访问拦截**：含 `dart:io`、`File(`、`MethodChannel`、`eval(` 的载荷全部被静态拒绝。
3. **大小上限拦截**：超过 64 KB 的特效载荷被拒绝。
4. **合法声明通过并标记导入警告**：仅含安全声明式参数的特效通过校验，且 `requiresImportWarning == true`。
5. **单帧硬超时（> 16 ms）与连续软超时（3 次 > 4 ms）熔断**：熔断器状态切至 `tripped`，有效模式立即回退至内置 `gradient`。
6. **帧率跌落熔断（连续 3 次 < 45 fps）与异常即时回退**：捕获渲染回调异常不外泄，即时回退内置效果并记录 `fallbackReason`。
7. **墨水屏与减少动态效果绕过**：墨水屏强制回退 `none`，减弱动态效果回退静态 `gradient`。

## 6. 待确认事项（确认后启动三期 UI 与渲染接入）
1. 三期首批开放的特效格式：优先仅支持 **声明式粒子/波纹参数 JSON** + **受限 Fragment Shader（GLSL 白名单 Uniform）**，还是同时纳入受限轻量表达式脚本？
2. 导入含特效主题包时，默认按钮是否设为「仅导入并禁用特效（推荐）」，需用户主动点击「启用特效」才开启？
