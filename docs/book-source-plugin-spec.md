# ZIP 书源插件规格文档（v1.0 Draft）

> 状态：规格设计与运行时验证阶段（供确认，不含安装 UI 与正式业务插件）  
> 适用范围：什锦铺（`fqapp`）Android / iOS / Windows / macOS / Linux 全平台书源插件宿主与第三方插件开发。

---

## 1. 设计目标与安全口径

1. **允许第三方插件**：用户阅读安全警告并明确确认后，可安装任意符合本规格的第三方 ZIP 书源插件。
2. **官方签名仅作出品标识**：
   - 官方使用内置 Ed25519 公钥校验 `manifest.sig`，通过则标记为「官方出品（`official`）」；
   - 未签名或非官方签名的插件标记为「第三方插件（`third_party`）」，**不禁止安装**，但安装前必须展示风险警告；
   - 无论官方还是第三方，均必须通过 ZIP 结构校验、`plugin.wasm` SHA-256 完整性校验、Manifest 字段校验与沙箱资源限制。
3. **第三方插件可使用核心代签请求能力**：
   - 插件可在 `manifest.json` 的 `permissions.signedRequestHosts` 中声明需要核心代签的域名；
   - 核心（`fqapi_core`）代为注入签名头与设备参数，**绝不向插件暴露签名算法、密钥、原始设备标识或账号凭证**；
   - 代签请求强制执行**域名白名单 + 独立限频（令牌桶）**；
   - 凡声明 `signedRequestHosts` 非空的插件，安装警告界面**必须单独高亮标明**「该插件将通过核心代签访问以下域名：…」。
4. **全平台无 JIT 运行**：iOS 禁止动态申请可写可执行内存（W^X / JIT），宿主统一采用纯解释执行的 WASM 运行时（选定 **`wasmi`**），保证同一份 `.wasm` 插件包在 Android、iOS 及桌面端原样运行。

---

## 2. ZIP 包结构规范

插件分发格式为标准 ZIP 归档（扩展名建议 `.fqsrc.zip` 或 `.zip`），采用 Store 或 Deflate 压缩。

### 2.1 目录布局

```text
<plugin-package>.zip
├── manifest.json        # [必填] UTF-8 编码的插件清单（无 BOM）
├── plugin.wasm          # [必填] 编译目标为 wasm32-unknown-unknown 或 wasm32-wasip1 的 WASM 模块
├── manifest.sig         # [可选] 官方/发布者对 manifest.json 原始字节的 Ed25519 签名（64 字节原始二进制或 Base64 文本，见 2.3）
└── icon.png             # [可选] 插件图标（PNG 或 WebP，建议 128x128，最大 128 KiB；文件名由 manifest.icon 指定）
```

### 2.2 归档安全约束（解包前强制校验）

| 约束项 | 限制值 | 说明 |
| --- | --- | --- |
| ZIP 压缩包总大小 | `<= 8 MiB` | 防止恶意超大包 |
| 解压后总大小 | `<= 24 MiB` | 防止 Zip Bomb |
| 单文件压缩比上限 | `<= 20 : 1` | 超过直接拒绝 |
| 条目数量上限 | `<= 16` | 仅允许清单声明的必要文件 |
| 路径规范 | 仅允许相对路径、无 `..`、无前导 `/`、无反斜杠 `\`、无符号链接 | 防止路径穿越（Zip Slip） |
| `plugin.wasm` 大小 | `<= 16 MiB` | 解压后大小 |
| `manifest.json` 大小 | `<= 64 KiB` | 解压后大小 |

### 2.3 签名与信任等级

- 签名对象：`manifest.json` 的原始 UTF-8 字节流（因为 `manifest.json` 内包含 `sha256` 字段锁定 `plugin.wasm` 的哈希，签名 `manifest.json` 即间接锁定整个执行体）。
- 签名算法：Ed25519，`manifest.sig` 存 64 字节裸签名或单行标准 Base64（88 字符）。
- 信任等级判定：
  - `official`：存在 `manifest.sig` 且通过宿主内置官方公钥验签。
  - `signed_third_party`：存在 `manifest.sig` 与 `manifest.publisher.publicKey` 且自洽验签通过（用于同发布者升级校验，UI 仍按第三方展示警告）。
  - `unsigned_third_party`：无签名，UI 按第三方展示警告。

---

## 3. `manifest.json` 字段规格

### 3.1 字段定义

| 字段 | 必填 | 类型 | 约束与说明 |
| --- | --- | --- | --- |
| `manifestVersion` | 是 | `integer` | 清单格式版本，当前固定为 `1` |
| `apiVersion` | 是 | `string` | 插件实现的书源接口版本，格式 `major.minor`，当前为 `"1.0"` |
| `id` | 是 | `string` | 全局唯一书源 ID，匹配 `^[a-z0-9][a-z0-9._-]{2,63}$`（如 `com.example.demo_source`） |
| `name` | 是 | `string` | 展示名称，1~32 字符 |
| `version` | 是 | `string` | 插件自身版本号，严格 SemVer（`major.minor.patch`，如 `"1.0.0"`） |
| `description` | 否 | `string` | 简介，最多 200 字符 |
| `author` | 是 | `string` | 作者或组织名，1~64 字符 |
| `homepage` | 否 | `string` | 主页或源码仓库 HTTPS URL |
| `license` | 否 | `string` | SPDX 许可证标识（如 `"MIT"`、`"GPL-3.0"`） |
| `icon` | 否 | `string` | 包内相对路径（如 `"icon.png"`），仅允许 `.png` / `.webp` |
| `entry` | 是 | `string` | WASM 入口文件包内路径，默认 `"plugin.wasm"` |
| `sha256` | 是 | `string` | `entry` 文件的小写十六进制 SHA-256（64 字符） |
| `minHostVersion` | 否 | `string` | 最低宿主版本（SemVer），低于此版本提示升级 App |
| `capabilities` | 是 | `string[]` | 声明支持的接口能力，枚举：`discover`、`search`、`detail`、`chapters`、`content`（至少包含 `search`、`detail`、`chapters`、`content` 或 `discover`） |
| `permissions` | 是 | `object` | 权限声明对象，见 3.2 |
| `publisher` | 否 | `object` | `{ "id": string, "publicKey": string (Base64 Ed25519) }`，用于发布者标识与升级一致性校验 |

### 3.2 `permissions` 对象

| 字段 | 必填 | 类型 | 说明 |
| --- | --- | --- | --- |
| `httpHosts` | 是 | `string[]` | 普通 HTTP/HTTPS 请求允许的域名白名单（精确主机名如 `"api.example.com"` 或单级通配 `"*.example.com"`，禁止 `"*"`、IP 字面量与内网地址） |
| `signedRequestHosts` | 否 | `string[]` | 申请使用**核心代签请求**的域名白名单（默认 `[]`）。仅允许精确主机名，禁止通配符。非空时安装警告单独标明 |
| `storage` | 否 | `boolean` | 是否申请私有 KV 存储，默认 `false` |

### 3.3 示例 `manifest.json`

```json
{
  "manifestVersion": 1,
  "apiVersion": "1.0",
  "id": "org.demo.minimal_books",
  "name": "示例书源",
  "version": "1.0.0",
  "description": "用于验证 WASM 运行时与标准书源接口的最小插件",
  "author": "Demo Author",
  "license": "MIT",
  "entry": "plugin.wasm",
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "capabilities": ["discover", "search", "detail", "chapters", "content"],
  "permissions": {
    "httpHosts": ["api.example.com"],
    "signedRequestHosts": [],
    "storage": true
  }
}
```

---

## 4. 标准书源接口规格（ABI 与统一数据格式）

### 4.1 WASM 导出 ABI

为避免多语言工具链差异，插件与宿主之间采用**极简线性内存 + UTF-8 JSON** 协议：

插件必须导出以下符号：

| 导出符号 | 签名 | 说明 |
| --- | --- | --- |
| `memory` | `Memory` | 插件线性内存 |
| `alloc` | `(len: i32) -> i32` | 在插件线性内存中分配 `len` 字节，返回指针（失败返回 `0`） |
| `dealloc` | `(ptr: i32, len: i32)` | 释放由 `alloc` 分配的内存 |
| `invoke` | `(op_ptr: i32, op_len: i32, req_ptr: i32, req_len: i32) -> i64` | 执行标准书源操作；返回值高 32 位为响应 `ptr`，低 32 位为响应 `len`（`((ptr as u64) << 32) | (len as u64)`）。宿主读取完毕后调用 `dealloc(ptr, len)` 释放 |

### 4.2 统一响应信封与错误码

每次 `invoke` 返回的 JSON 必须符合统一信封：

```json
{
  "ok": true,
  "data": { ... },
  "error": null
}
```

失败时：

```json
{
  "ok": false,
  "data": null,
  "error": {
    "code": "NOT_FOUND",
    "message": "Book not found",
    "retryable": false
  }
}
```

标准错误码：`INVALID_ARGUMENT`、`UNSUPPORTED_OP`、`NOT_FOUND`、`UPSTREAM_ERROR`、`RATE_LIMITED`、`AUTH_REQUIRED`、`PARSE_ERROR`、`INTERNAL_ERROR`。

### 4.3 通用数据结构

#### `BookItem`（列表项，用于发现/搜索）

```json
{
  "bookId": "string (必填，源内唯一)",
  "title": "string (必填)",
  "author": "string (可选，默认空串)",
  "coverUrl": "string (可选，HTTPS URL)",
  "intro": "string (可选，纯文本简介)",
  "category": "string (可选)",
  "tags": ["string"],
  "status": "ongoing | completed | unknown",
  "wordCount": 123456,
  "latestChapter": "string (可选)",
  "updatedAt": 1700000000
}
```

### 4.4 五大标准书源接口 + 元信息探测

#### 1) `meta`（元信息与能力探测）
- **输入**：`{}`
- **输出**：
```json
{
  "id": "org.demo.minimal_books",
  "apiVersion": "1.0",
  "capabilities": ["discover", "search", "detail", "chapters", "content"],
  "discoverChannels": [
    { "id": "featured", "name": "精选" },
    { "id": "rank", "name": "榜单" }
  ]
}
```

#### 2) `discover`（发现 / 分类 / 榜单）
- **输入**：
```json
{
  "channel": "featured",
  "category": "string (可选)",
  "filters": { "status": "all" },
  "cursor": "string | null (首页传 null)",
  "limit": 20
}
```
- **输出**：
```json
{
  "items": [ /* BookItem[] */ ],
  "nextCursor": "string | null (无下一页时为 null)",
  "hasMore": true
}
```

#### 3) `search`（搜索）
- **输入**：
```json
{
  "query": "关键词 (必填，非空)",
  "filters": {},
  "cursor": "string | null",
  "limit": 20
}
```
- **输出**：
```json
{
  "items": [ /* BookItem[] */ ],
  "nextCursor": "string | null",
  "hasMore": false,
  "total": 1
}
```

#### 4) `detail`（书籍详情）
- **输入**：
```json
{
  "bookId": "string (必填)"
}
```
- **输出**：
```json
{
  "bookId": "string",
  "title": "string",
  "author": "string",
  "coverUrl": "string",
  "intro": "string",
  "category": "string",
  "tags": ["string"],
  "status": "ongoing | completed | unknown",
  "wordCount": 123456,
  "chapterCount": 100,
  "latestChapter": "string",
  "updatedAt": 1700000000,
  "extra": {}
}
```

#### 5) `chapters`（目录）
- **输入**：
```json
{
  "bookId": "string (必填)",
  "cursor": "string | null (可选，支持全量返回或分页)",
  "limit": 200
}
```
- **输出**：
```json
{
  "bookId": "string",
  "chapters": [
    {
      "chapterId": "string (必填，源内唯一)",
      "title": "string (必填)",
      "index": 0,
      "volume": "string (可选，卷名)",
      "wordCount": 2500,
      "isVip": false,
      "updatedAt": 1700000000
    }
  ],
  "nextCursor": "string | null",
  "hasMore": false
}
```

#### 6) `content`（正文）
- **输入**：
```json
{
  "bookId": "string (必填)",
  "chapterId": "string (必填)"
}
```
- **输出**：
```json
{
  "bookId": "string",
  "chapterId": "string",
  "title": "string",
  "blocks": [
    { "type": "heading", "text": "第一章 启程" },
    { "type": "paragraph", "text": "正文段落内容……" },
    { "type": "image", "url": "https://img.example.com/1.webp", "alt": "插图" }
  ]
}
```
- `blocks[].type` 枚举：`paragraph`、`heading`、`image`、`divider`。

---

## 5. 宿主能力清单（Host Imports）

所有宿主函数统一位于 WASM 导入命名空间 `"fq_host"` 下，采用与 `invoke` 相同的 `(ptr, len)` 线性内存 JSON 传递方式。

| 导入函数 | 签名 | 对应权限 | 说明 |
| --- | --- | --- | --- |
| `http_request` | `(req_ptr: i32, req_len: i32) -> i64` | `permissions.httpHosts` | 发起普通 HTTP/HTTPS 请求（支持 GET/POST/PUT/DELETE，自定义非敏感 Header 与 Body） |
| `signed_http_request` | `(req_ptr: i32, req_len: i32) -> i64` | `permissions.signedRequestHosts` | **核心代签请求**：插件仅传入 `method`、`url`、`query`、`headers`、`body`，由宿主核心代为注入签名与设备参数并发送；返回仅包含业务响应（`status`、`headers` 过滤敏感项、`body`），不泄露任何签名算法、密钥或设备标识 |
| `storage_get` | `(key_ptr: i32, key_len: i32) -> i64` | `permissions.storage` | 读取当前插件私有 KV（按 `plugin.id` 强隔离） |
| `storage_set` | `(key_ptr: i32, key_len: i32, val_ptr: i32, val_len: i32) -> i32` | `permissions.storage` | 写入当前插件私有 KV（返回 `0` 成功，非 `0` 为配额/权限错误） |
| `storage_delete` | `(key_ptr: i32, key_len: i32) -> i32` | `permissions.storage` | 删除当前插件私有 KV |
| `log` | `(level: i32, msg_ptr: i32, msg_len: i32)` | 无（默认开放） | 输出结构化日志（`0=debug, 1=info, 2=warn, 3=error`），单条截断 `1 KiB`，限频 `20 条/秒` |

### 5.1 核心代签请求（`signed_http_request`）安全细则

1. **域名白名单**：仅允许请求 `manifest.permissions.signedRequestHosts` 中精确声明的 HTTPS 域名，且宿主内核可维护一份**禁止代签黑名单**（如账号提现、修改密码等高危路径）。
2. **重定向防护**：`signed_http_request` **禁止自动跟随跨域名重定向**（3xx 若跳转至白名单外域名直接报错），防止签名头被诱导转发至第三方服务器。
3. **独立限频**：按 `plugin.id` 维度实施令牌桶限频，默认 **5 req/s、突发 10、每分钟上限 120 次**；超限直接返回 `RATE_LIMITED`，不触发真实网络请求。
4. **响应头清洗**：回传给插件的响应头自动剥离 `Set-Cookie` 中与宿主全局会话冲突的敏感项，仅保留业务所需头。
5. **安装警告**：UI 在安装确认弹窗中对 `signedRequestHosts` 单独列出红/橙色提示条，明确告知用户该插件将借助核心代签访问指定域名。

### 5.2 明确禁止的能力

- 禁止直接访问本地文件系统、任意 TCP/UDP Socket、剪贴板、系统环境变量、进程执行。
- 禁止访问私网/回环地址（`127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`169.254.0.0/16`、`::1`、`fc00::/7`），防 SSRF。
- 禁止读取宿主其他插件的存储或全局设备指纹。

---

## 6. 沙箱限制（Sandbox Limits）

| 限制维度 | 默认硬上限 | 实现机制 | 超限行为 |
| --- | --- | --- | --- |
| **指令预算（Fuel）** | `50_000_000` fuel / 单次调用（`meta` 限 `5_000_000`） | `wasmi::Config::consume_fuel(true)` + `Store::set_fuel` | 立即 trap，返回 `TIMEOUT_OR_BUDGET_EXCEEDED` |
| **线性内存上限** | `16 MiB`（256 页 × 64 KiB） | `wasmi::StoreLimiter` 拦截 `memory.grow` | 拒绝增长，触发 OOM trap |
| **表元素上限** | `10_000` 个 | `wasmi::StoreLimiter` | 拒绝增长 |
| **调用栈深度** | `wasmi` 默认安全栈深（防止无限递归） | `wasmi::Config::set_stack_limits` | 触发栈溢出 trap |
| **墙钟超时（Wall Timeout）** | 纯计算 `3s`；含网络请求单次 `invoke` 总计 `15s`（单次 HTTP 请求 `10s`） | 宿主异步/工作线程超时控制 + HTTP client timeout | 中止调用并返回 `TIMEOUT` |
| **单次 HTTP 响应体** | `4 MiB` | 流式读取计字节，超限即断开 | 返回 `RESPONSE_TOO_LARGE` |
| **单次 `invoke` 返回值** | `4 MiB` | 宿主读取 `len` 前先校验 | 拒绝读取并返回 `RESPONSE_TOO_LARGE` |
| **单次 `invoke` 内 HTTP 次数** | 最多 `8` 次 | 宿主调用计数器 | 返回 `RATE_LIMITED` |
| **私有存储配额** | 单 key `<= 128 B`，单 value `<= 64 KiB`，单插件总计 `<= 1 MiB` | 宿主存储层校验 | 返回 `STORAGE_QUOTA_EXCEEDED` |

### 6.1 预算实测校准依据（MuMu Android 12，`wasmi 0.40` 无 JIT）

基于真实解析负载（8 个筛选键拼接 + 50 条上游短剧题材目录 JSON 反序列化 + 20.4 KiB 标准化 JSON 序列化，`plugin.wasm` 99 KiB / ZIP 42 KiB）：
- **单次 `discover` 真实解析**：首次冷调用 `44.96 ms` / `2,296,116` fuel；50 次热调用 **avg `30.70 ms`、p50 `30.86 ms`、p99 `38.09 ms`**，稳定消耗 **`2,294,008` fuel**（占 `50M` 预算的 **4.6%**）。
- **峰值线性内存**：`1,216 KiB`（约 `1.19 MiB`，占 `16 MiB` 上限的 **7.4%**）。
- **沙箱拦截验证**：不可折叠循环在 `100,000` fuel 预算下真实触发 `all fuel consumed by WebAssembly` trap；32 MiB 分配真实触发 `StoreLimiter` OOM trap。
- **结论**：`50M` fuel、`16 MiB` 内存、`3s` 纯计算 / `15s` 含网络超时预算为正常插件留出 13×~20× 安全余量，同时能毫秒级截断死循环与内存炸弹，无需上调。

---

## 7. API 版本兼容规则

1. **版本字段职责**：
   - `manifestVersion`（整型，当前 `1`）：仅在 ZIP/清单结构发生破坏性变更时递增。
   - `apiVersion`（`major.minor`，当前 `"1.0"`）：约束 `invoke` ABI、标准书源接口与 `fq_host` 导入函数。
   - `version`（SemVer，如 `"1.2.3"`）：插件自身发布版本。
2. **兼容矩阵**：
   - **Major 不同**（如宿主支持 `1.x`，插件声明 `2.0`）：**拒绝加载**，返回 `UNSUPPORTED_API_VERSION` 并提示升级 App 或更换插件。
   - **Major 相同，插件 Minor <= 宿主 Minor**（如宿主 `1.2`，插件 `1.0`）：**完全兼容**，宿主保持 `1.0` 所有接口与字段语义。
   - **Major 相同，插件 Minor > 宿主 Minor**（如宿主 `1.0`，插件 `1.1`）：**拒绝加载**（避免插件调用宿主尚不存在的 `1.1` 导入函数导致链接失败）。
3. **演进原则**：
   - 同一个 Major 内**只增不删、不改既有字段类型**；
   - 插件与宿主双方对 JSON 中的**未知字段必须忽略**（forward-compatible parsing）；
   - 新增可选接口通过 `capabilities` 声明协商，不强制旧插件实现。
4. **同 ID 插件升级规则**：
   - 新包 `version` 必须严格大于已安装版本（开发调试模式可允许同版本覆盖）；
   - 若已安装版本为 `official` 或带有 `publisher.publicKey`，新包若公钥变化或降级为无签名，UI 必须二次确认并提示是否重置私有存储。

---

## 8. WASM 运行时选型结论（含 iOS 无 JIT 约束）

| 候选运行时 | 语言/形态 | iOS 无 JIT 支持 | Fuel / 内存限额 | 包体积增量（估算） | 结论 |
| --- | --- | --- | --- | --- | --- |
| **`wasmi`** | 纯 Rust 寄存器字节码解释器 | **原生支持（零 JIT、纯解释）** | 原生 `consume_fuel` + `StoreLimiter` | 极小（~0.5–1.5 MiB） | **选定** |
| `wasmtime` | Rust（Cranelift JIT / Pulley / AOT） | Cranelift JIT 在 iOS 不可用；AOT 无法加载用户任意 `.wasm`；Pulley 体积与复杂度高于 `wasmi` | 支持 | 较大（数 MiB~十余 MiB） | 不选 |
| `wasm3` | C 解释器 | 支持 | 无原生 Fuel，上游已归档停更 | 极小 | 不选 |

**选型结论**：采用 **`wasmi`**（纯 Rust、无 JIT、内置 Fuel 计费与 `StoreLimiter` 内存硬限制），直接集成到 Rust 宿主库中，Android（`.so`）、iOS（静态库 `.a`）、桌面端共用同一套代码与沙箱行为。
