<p align="center">
<img src="assets/images/app_logo.webp" width="120" alt="什锦铺">
</p>

<h1 align="center">什锦铺</h1>

<p align="center">
<strong>让阅读和追剧，简单一点。</strong><br>
小说 · 听书 · 短剧 · 漫剧 · 漫画
</p>

<p align="center">
<a href="https://github.com/ch6vip/novel-sound/releases/latest"><img src="https://img.shields.io/github/v/release/ch6vip/novel-sound?label=Release&color=E89B35" alt="最新版本"></a>
<img src="https://img.shields.io/badge/Android%20%7C%20Windows%20%7C%20macOS-087E8B" alt="支持 Android、Windows 和 macOS">
<a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-blue" alt="GPL-3.0 开源协议"></a>
</p>

<p align="center">
<a href="#-介绍">介绍</a> ·
<a href="#-特性">特性</a> ·
<a href="#-常见问题">常见问题</a> ·
<a href="DEVELOPMENT.md">开发文档</a> ·
<a href="https://novel.tttq.de">官网</a>
</p>

---

## 📖 介绍

**什锦铺**是一款免费开源的内容聚合客户端，小说、短剧、漫剧、听书、漫画一站搞定，无广告。

在线看故事，也能导入自己的电子书；把喜欢的作品和进度留在书架里，下载后没网也能慢慢看。界面基于 Flutter，核心为进程内 Rust 库。

---

## ✨ 特性

* **五频道聚合：** 小说、听书、短剧、漫剧、漫画集中浏览与搜索，进度自动保存，下次打开接着看。
* **阅读体验：** 字体、字号、行距、翻页方式随心调，支持深色、纯黑与墨水屏模式，段评、划线、书签、净化替换一应俱全。
* **听书：** 真人有声书与系统朗读双引擎，可调倍速、定时停止，支持后台播放。
* **内容源与扩展** 支持导入 Legado（开源阅读）社区 JSON 书源和 ZIP 内容源插件。安装第三方插件前会提示风险。
* **主题自定义：** 自定义主题与社区主题包导入，浅色、深色、OLED、墨水屏四种外观。
* **离线与同步：** 章节与剧集提前下载离线看；书架分组整理，本地备份导出恢复，WebDAV 多端同步。
* **本地书：** 导入 TXT / EPUB 等本地电子书，与在线作品同架管理。

---

## 🛠️ 核心功能

1. **找作品：** 首页推荐、排行榜、分类浏览，或按作品名、作者名、编号搜索。
2. **读与听：** 在线阅读、听书、追剧、看漫画，阅读与播放进度自动记录。
3. **整理书架：** 收藏、分组、更新提醒，导入官方书架与历史（只读，不碰账号登录）。
4. **离线慢慢看：** 批量下载章节与剧集，没网继续阅读或播放。
5. **完全开源：** App 本体 GPL-3.0 开源，无广告，持续迭代。

---


---

## ❓ 常见问题

<details>
<summary><b>Android 怎么检查更新？</b></summary>

官方签名的新版应用在启动时按渠道检查更新，正式版间隔 24 小时，预览版间隔 6 小时。网络异常时，30 分钟后再次启动可重试，遇到限流可能需要等更久。在「设置 → 关于 → 应用更新」点「检查更新」，检查结果和上次检查时间会显示在原处。手动检查成功后，当前渠道的启动检查会重新计时。发现可安装的新版本时才会弹窗。

在「应用更新」里可以关闭启动检查、切换是否接收预览版，也可以恢复当前渠道的更新提醒。这些操作无需联网。启动提醒弹出时，点「稍后」跳过本次提醒，或在「更新详情」中点「忽略此版本」，直到同一渠道换了新安装包再提醒。恢复提醒不会缩短服务器要求的等待时间。

在「更新详情」可手动选择官方直连或默认加速线路。下载前如遇按流量计费的网络，应用会请你确认。切到其他应用后下载可以继续，允许通知后可在通知栏查看进度。关闭下载弹窗会取消下载。网络中断后点重试，服务器支持时会续传，否则重新下载。系统终止应用后不会自行重启下载。

下载和安装都需要你确认。首次安装更新时，系统可能要求允许本应用安装未知应用。授权返回后，应用会重新校验安装包并打开系统安装确认页。如果系统在授权时重启了应用，本次启动会优先恢复安装，跳过自动续读。

点「安装更新」后，在安装前校验时切到后台会中止本次校验，已下载的文件会保留。回到应用后，点「安装更新」重新校验。开启应用锁时，请先解锁。如果系统重启应用后，授权结果在你切换页面或退到后台时才返回，请回到首页点「安装更新」继续。

通过应用安装后，首次启动匹配的官方构建时会展示更新说明。「更新记录」可查看最近 12 条本机更新记录，也可前往 GitHub 查看历史版本。「查看更新缓存」可查看占用并清理安装包及未完成的下载，正在安装的文件受保护。

检查或下载失败时可复制诊断信息，不含下载链接、文件路径和原始错误。下载遇到网络问题时，可在原线路重试，或手动选择官方直连。安装包有变化或文件校验失败时，请先直连重新检查。旧版应用或缺少更新清单的发布，请从 [GitHub 发布页](https://github.com/ch6vip/novel-sound/releases) 手动下载。

</details>

<details>
<summary><b>听书时如何在本机识别字幕？</b></summary>

在支持的 Android 设备上，打开听书播放器的「更多 → 离线识别字幕」，按提示安装中文模型。已有官方字幕时优先使用官方字幕。识别只处理非加密音频，不使用麦克风，也不上传音频。

- 在线播放时可点「边听边识别」。应用只识别正在播放的片段，结果可能稍有延迟。识别跟不上时会跳过积压片段，不阻塞播放。
- 已下载音频可点「识别本章」。应用优先处理当前播放位置附近的片段，再补齐其他片段。重新开始时复用本机缓存里已完成的片段。清理系统缓存或更换音源后可能需要重新识别。
- 自动识别默认关闭。开启后，暂停播放会停止自动任务，切章或切到后台会停止当前识别。回到前台播放时可自动继续。32 位 ARM 安装包不支持本机语音识别。

</details>

<details>
<summary><b>没网也能用吗？</b></summary>

可以看已导入的电子书、读已缓存的章节、播放已下载的媒体。只有已下载完成的内容才能离线使用，搜索和获取新内容仍需要联网。启动时可选择「离线阅读」。

</details>

<details>
<summary><b>一直加载、搜索失败或播放不了，怎么办？</b></summary>

先检查网络，换个网络或重启应用再试。在线内容依赖第三方服务，对方调整或网络波动可能导致暂时不可用。

持续失败请[反馈问题](https://github.com/ch6vip/novel-sound/issues)，附上应用版本、设备型号、作品名称或编号，以及错误截图。

</details>

<details>
<summary><b>使用代理或广告过滤时提示设备注册连接失败，重试无效？</b></summary>

首次使用在线内容时，应用需要通过 HTTPS 连接 `log.snssdk.com:443` 完成上游设备注册。部分广告过滤规则会把该域名归为日志服务并拒绝连接；在规则未改变时，重复点击重试仍会失败。

无需关闭代理、TUN/VPN 或全部广告过滤。在代理／DNS 过滤工具中仅为 **`log.snssdk.com`** 添加允许例外，优先于拒绝规则，并继续使用你选择的出口。不要放行整个 `snssdk.com` 域名族。对于 Clash / Mihomo，将精确域名规则插入现有 `rules` 列表并置于广告拒绝规则之前，策略选用你已有的适用出口；仅在你希望该域名直连时使用 `DIRECT`：

```yaml
prepend:
- DOMAIN,log.snssdk.com,DIRECT
```

保存并应用配置后，回应用点击重试。已导入／缓存的内容仍可离线阅读。

</details>

<details>
<summary><b>换设备怎么搬书架和进度？</b></summary>

在「我的 → 备份与导入」导出备份文件，传到新设备后选择「从备份文件恢复」，预览并确认。

也可以在「我的 → 备份与导入 → 多端同步」选择 WebDAV，填写 HTTPS 地址和凭据，选择目录并预览后保存，其他设备选择同一个目录。坚果云等缺少强 ETag 的服务请选择「WebDAV 兼容模式」，并让所有设备使用同一模式和目录。坚果云请使用第三方应用密码，保留 HTTPS 证书验证，并选择独立的可写文件夹。预览只读取数据，保存并启用前会通过临时文件检查写入、回读和删除权限。

本地备份文件包含收藏、书架分组、阅读和播放进度、已看剧集、书签和划线。本地电子书文件请单独保留，下载缓存、阅读时长和设置不在备份内。

</details>

<details>
<summary><b>系统朗读没有声音？</b></summary>

检查媒体音量，并确认设备安装了语音引擎和中文音色。在「设置 → 听书 → 系统朗读」选择可用语音；Windows 用户可在系统语音设置中安装中文音色。

</details>

---

## 🔨 从源码构建

App 本体为 Flutter 项目，核心以预编译二进制随仓分发，本地构建直接使用仓内成品库，不需要 Rust 工具链或私仓权限。构建步骤、平台说明与贡献方式见[开发文档](DEVELOPMENT.md)与[贡献指南](CONTRIBUTING.md)。

---

## 💬 交流

使用中遇到问题，或有想要的功能，欢迎[提交反馈](https://github.com/ch6vip/novel-sound/issues)。

### 🤝 QQ 交流群

欢迎加入 **什锦铺** 交流群，分享使用心得、交流问题。用 QQ 扫码，或搜索群号 **726870896** 加入。

<p align="center">
<a href=".github/qq-group.jpg">
<img src=".github/qq-group.jpg" width="320" alt="QQ 交流群：什锦铺，群号 726870896">
</a>
</p>

### ❤️ 赞助

如果什锦铺让你的阅读和追剧更方便，欢迎点个 [⭐ Star](https://github.com/ch6vip/novel-sound/stargazers)。也可以通过[爱发电](https://afdian.com/a/ch6vip)、微信或支付宝请作者喝杯咖啡，支持后续更新。

<p align="center">
<a href=".github/wechat.png">
<img src=".github/wechat.png" width="640" alt="赞助什锦铺：微信支付和支付宝收款码">
</a>
</p>

点击图片可查看原图，方便扫码。

---

## 👥 贡献者

<p align="center">感谢每一位参与改进什锦铺的朋友。</p>

<p align="center">
<a href="https://github.com/ch6vip/novel-sound/graphs/contributors">
<picture>
<source media="(max-width: 600px)" srcset=".github/contributors-mobile.svg">
<img src=".github/contributors.svg" alt="什锦铺贡献者头像墙，点击查看贡献统计">
</picture>
</a>
</p>

<p align="center">
<a href="https://github.com/ch6vip/novel-sound/graphs/contributors">查看贡献统计</a> · <a href="CONTRIBUTING.md">参与贡献</a>
</p>

## Star History

<a href="https://www.star-history.com/?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&theme=dark&legend=top-left">
<source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left">
<img src="https://api.star-history.com/chart?repos=ch6vip%2Fnovel-sound&type=date&legend=top-left" alt="什锦铺 Star History">
</picture>
</a>

---

## ❤️ 致谢

感谢 [Wenku8 界面项目](assets/licenses/wenku8/PORTING.md)与 [LINUX DO](https://linux.do/) 社区。ZIP 内容源插件体系的形态设计源自 [@CoCo-1114](https://github.com/CoCo-1114) 的方案与参考实现（#648），在此致谢。legado 书源格式兼容参考开源阅读的公开格式规范实现。

以及所有提交代码、反馈问题、参与测试的朋友。

---

## ⚠️ 免责声明

> ****
> 在下载、安装或使用本软件前，请您仔细阅读并理解本声明。您一旦下载、安装或使用本软件，即视为已阅读、理解并同意接受本声明的全部内容。

### 一、软件性质

1. 本软件是一款免费开源的内容聚合客户端，提供内容浏览、阅读排版、播放与数据管理等技术功能，不提供任何内容运营、存储、发布或传播服务。
2. 在线内容来自第三方，版权归各自权利人所有。本项目与内容提供方无隶属关系，不托管作品，不绕过付费或访问权限；付费章节与会员权益请回官方应用查看。
3. 用户自行导入的书源、插件与本地文件，其来源、合法性与适用性由用户自行判断并承担责任。

### 二、用户行为

1. 用户应遵守所在地法律法规、网络安全要求以及相关网站的服务协议与版权规范，不得利用本软件从事侵犯知识产权、非法传播、未授权数据获取或其他违法违规行为。
2. 本软件不登录、不操作用户的第三方账号；书架与历史导入为只读操作。
3. 第三方书源、插件与社区均由其各自维护者独立运营，与本项目开发者无隶属关系，开发者不对其内容承担审查义务。

### 三、隐私与数据

1. 书架、进度和缓存保存在用户设备上，本软件不设立用于提供内容服务的自有内容服务器，不主动收集、上传或存储用户的阅读内容与个人隐私数据。
2. 如开启 AI 校对、WebDAV 同步等功能，相关内容会发送到用户自行选择的服务，使用前请阅读应用内说明。
3. 部分网络、存储权限仅用于实现用户主动启用的下载、备份、同步等功能。

### 四、知识产权

1. 开发者尊重并保护知识产权权利人的合法权益，反对任何侵犯著作权、商标权或其他合法权益的行为。
2. 权利人认为相关内容涉嫌侵权的，可依法向内容实际托管方主张权利，或向开发者提交包含身份证明、权属证明与具体说明的有效通知，开发者将在合理技术能力范围内配合处理。

### 五、许可

App 本体采用 [GPL-3.0](LICENSE) 开源协议，Copyright © 2026 ch6vip。核心以预编译二进制随仓分发，源码不公开；九份成品库（含 iOS 真机与两种模拟器架构）存放在 [prebuilt/core](prebuilt/core/)，文件名中的版本对应 App 版本。今后的代码贡献限于 App 壳与本仓公开的原生适配，见[贡献指南](CONTRIBUTING.md)。第三方组件仍按各自许可与署名分发。
