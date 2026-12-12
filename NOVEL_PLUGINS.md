# 书源插件开发与构建指南

> 致谢：ZIP 书源插件体系的形态设计源自 [@CoCo-1114](https://github.com/CoCo-1114) 的方案与参考实现（#648）。

本文档说明如何构建、验证与分发什锦铺（novel-sound）的 ZIP 书源插件。官方示例插件完整开源在分发仓库 [ch6vip/novel-sound-plugins](https://github.com/ch6vip/novel-sound-plugins)。

## 信任模型（去强制签名）

- **官方插件**：可附带 Ed25519 签名（`manifest.sig`）作为官方身份标识，客户端展示「官方签名」徽章。
- **第三方插件**：**不强制要求签名**。未签名或第三方签名 ZIP 在安装前向用户展示风险提示与权限清单（域名白名单、私有存储），用户确认后即可安装。
- **沙箱与隔离**：所有插件运行于 `wasmi` 解释执行沙箱（支持 Android / iOS / Windows / macOS / Linux），按 `(plugin_id, publisher)` 隔离私有 KV 存储与会话，绝不接触宿主真实账号登录态，不向插件暴露签名算法或设备标识。

## 插件能力矩阵

在 `manifest.json` 的 `capabilities` 中按实际实现声明能力，客户端首页/搜索/分类/榜单/详情/评论与多媒体频道按能力取数，能力缺失时明确降级：

| 能力 | 用途 |
| --- | --- |
| `home` / `discover` | 书城首页推荐流 |
| `search` | 关键词搜索 |
| `categories` | 分类浏览 |
| `rankings` | 榜单浏览 |
| `detail` / `chapters` / `content` | 作品详情、目录与正文 |
| `bookReviews` / `chapterReviews` / `commentReplies` | 书评、段评与回复 |
| `audio` | 听书频道与音频流 |
| `drama` | 短剧频道与剧集播放 |
| `motion_comic` | 漫剧频道与播放 |
| `comic` | 漫画频道与图集阅读 |

## 构建与打包

在 [ch6vip/novel-sound-plugins](https://github.com/ch6vip/novel-sound-plugins) 仓库根目录执行：

```bash
rustup target add wasm32-wasip1
python scripts/build_all.py
```

输出 ZIP 位于 `dist/<plugin_id>.zip`，同时生成 `index.json`（含 SHA-256 校验值）与 `revoked.json`。客户端支持：

1. **应用内插件商店**：从分发仓库拉取 `index.json` / `revoked.json`，校验 SHA-256 后一键安装或更新。
2. **手动导入 ZIP**：在「设置 → 书源插件 → 导入 ZIP」选择本地 ZIP 文件，核对权限与风险提示后安装。
