<p align="center">
  <img src="Terebi/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" alt="Terebi 粉色小电视图标" width="96" height="96">
</p>

<h1 align="center">Terebi</h1>

<p align="center">
  基于 SwiftUI 与 AVFoundation 的非官方哔哩哔哩客户端<br>
  iPhone · iPad · Mac Catalyst · <a href="LICENSE">GPL-3.0-only</a>
</p>

> [!CAUTION]
> **Terebi 免费开源，不提供付费版、代签或激活码。** 预编译产物仅在本仓库 [Releases](https://github.com/ChongxiSama/terebi/releases) 发布（未签名 IPA / 未公证 DMG），请勿从闲鱼等第三方渠道购买或使用来历不明的安装包。请勿在哔哩哔哩平台宣传本项目。

<p align="center">
  <a href="#主要特性">主要特性</a> ·
  <a href="#源码导读">源码导读</a> ·
  <a href="#下载与构建">下载与构建</a> ·
  <a href="#隐私与边界">隐私与边界</a> ·
  <a href="#反馈与授权">反馈与授权</a>
</p>

## 关于本项目

Terebi 是个人业余发起的技术实验，探索用 Swift 处理分离的音视频流，让弹幕在拖动进度条、切换倍速后仍与画面同步，并在弹幕密集时给字幕留出空间。

> [!WARNING]
> **本项目与哔哩哔哩无隶属或合作关系。** 使用第三方客户端可能违反平台协议并影响账号状态。实现代码主要由 AI 生成，未经完整人工审查与安全审计，请自行评估风险后再使用或登录个人账号。

## 预览

<p align="center">
  <img src="docs/screenshots/home.jpg" alt="首页推荐" width="240">
  &nbsp;&nbsp;
  <img src="docs/screenshots/player.jpg" alt="视频播放" width="240">
  &nbsp;&nbsp;
  <img src="docs/screenshots/dynamics.jpg" alt="动态页" width="240">
</p>

## 主要特性

| 模块 | 功能 |
| --- | --- |
| 视频播放 | 本地代理（DASH / Live HLS）+ 原生 `AVPlayer`，支持 HDR、杜比、Hi-Res 识别，画中画、AirPlay、后台音频与锁屏控制 |
| 播放辅助 | 进度条缩略图与高能曲线、CC 字幕、章节、AI 总结、片段标记与自动跳过、定时关闭 |
| 播放队列 | 播完暂停、单集循环、列表连播、相关推荐连播 |
| 视频弹幕 | 分段加载、轨道避让、字幕保护、合并重复弹幕、权重与关键词过滤、发送/点赞/屏蔽 |
| 直播 | 线路与清晰度切换、横屏播放、实时弹幕、表情、醒目留言与聊天滚动 |
| 内容发现 | 网页和 App 推荐流、热门、排行、番剧索引与追番时间表，支持多类型搜索与直开链接 |
| 动态与空间 | 发布/转发动态、屏蔽带货、专栏与 Opus 阅读，浏览 UP 主投稿、合集、动态与收藏夹 |
| 评论与消息 | 表情与带图评论、楼中楼、点踩、评论可见性检测、私信、回复与系统通知 |
| 个人管理 | 稍后再看、批量收藏管理、黑名单、无痕模式、应用内离线缓存 |
| 设备适配 | iPad 分栏、Mac Catalyst 窗口与键盘快捷键、系统分享扩展 |

### 离线缓存

视频加载完成后，在播放页右上角「…」菜单选择 **缓存视频**，保持应用在前台等待完成，可在 **我的 → 离线缓存** 观看或删除。缓存文件仅保存在应用内部目录，不提供导出或分享。

## 源码导读

| 想了解的问题 | 入口 |
| --- | --- |
| DASH 和直播 HLS 如何接入原生播放器？ | [本地代理](Terebi/Features/Player/Engine/DASHProxyServer.swift) · [播放引擎](Terebi/Features/Player/Engine/AVPlaybackEngine.swift) |
| 拖动进度条后如何调度分段弹幕？ | [播放状态与调度](Terebi/Features/Player/PlayerViewModel.swift) · [弹幕请求](Terebi/Networking/BiliAPI+Danmaku.swift) |
| 弹幕轨道分配与播放时钟同步 | [Protobuf 解析与规划](Terebi/Features/Player/Danmaku/DanmakuParser.swift) · [Core Animation 渲染](Terebi/Features/Player/Danmaku/DanmakuCanvasView.swift) |
| 直播弹幕接收与解压 | [WebSocket 与 zlib/Brotli 解码](Terebi/Features/Media/LiveDanmakuClient.swift) |
| 离线音视频轨道组合播放 | [缓存任务管理](Terebi/Features/Downloads/DownloadStore.swift) · [离线播放器](Terebi/Features/Downloads/OfflinePlayerView.swift) |

## 下载与构建

### 方案一：从 Releases 下载预编译产物

前往 [Releases](https://github.com/ChongxiSama/terebi/releases)（首个 Release tag：`v27.0.0`）下载对应平台的产物，并可使用随附的 `.sha256` 文件校验完整性：

- `Terebi-unsigned.ipa` / `Terebi-unsigned.ipa.sha256`：**未签名** iOS IPA，需自行使用 AltStore、SideStore、TrollStore 或 Xcode 等工具签名安装。
- `Terebi-macOS.dmg` / `Terebi-macOS.dmg.sha256`：Mac Catalyst 版本（仅 ad-hoc 签名、**未公证**）。首次打开若被拦截，可在 **系统设置 → 隐私与安全性 → 仍要打开** 放行，或执行 `xattr -cr /Applications/Terebi.app`。
- 若需使用系统分享扩展，重签名时需保证主应用与分享扩展使用同一个已注册的 App Group。
- 本项目不提供任何代签或第三方安装服务。

### 方案二：Mac 本地构建

要求 **Xcode 26.1+**（部署目标 iOS / iPadOS 26.1 与 macOS 26.1 Mac Catalyst），仅依赖系统框架，无需第三方 SDK 或 XcodeGen。

```bash
git clone https://github.com/ChongxiSama/terebi.git
cd terebi
cp -n Config/Local.xcconfig.example Config/Local.xcconfig
```

编辑 `Config/Local.xcconfig`，填入你的签名信息与 App Group：

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.terebi
TEREBI_APP_GROUP = group.com.yourname.terebi
```

打开 `Terebi.xcodeproj`，选择 **Terebi** scheme，按 **⌘R** 运行，**⌘U** 运行[单元测试](Tests)。本地播放代理可单独测试：

```bash
python3 Tests/run_playback.py
```

### 可选接口配置

以下字段已有默认值，通常无需修改；旧配置中的空值会覆盖默认值，删除对应行即可恢复。

| 配置字段 | 用途 |
| --- | --- |
| `TEREBI_RECOMMEND_KEY`、`TEREBI_RECOMMEND_SECRET` | App 推荐与推荐反馈 |
| `TEREBI_SHOP_KEY`、`TEREBI_SHOP_SECRET` | 空间商品接口 |
| `TEREBI_TICKET_KEY` | 申请临时 Web Ticket |

`Config/Local.xcconfig` 已被 Git 忽略，但构建时会写入应用 `Info.plist`，请勿公开包含私有参数的构建产物或日志。

## 隐私与边界

- **凭证存储**：登录 Cookie 存于系统钥匙串；退出时清除本地 Cookie 并尝试撤销会话。
- **推荐源**：默认使用网页推荐，可在 **设置 → 首页与通用** 切换为 App 推荐。
- **跳过片段**：默认关闭。开启后向第三方 `bsbsb.top` 发送当前视频 BV 号查询；关闭后仍显示平台自带标记。
- **无痕模式**：停止新增本地观看历史、上报观看进度和查询第三方片段；不会清除已有历史、缓存或最近 10 条本地搜索记录。
- **风险与免责**：请勿向他人泄露 Cookie、二维码或验证码。本项目按现状提供，不保证稳定性、数据安全或接口可用性，维护者仅在业余时间有限跟进。详见 [GPLv3 第 15–17 条](LICENSE#L589-L619)。

接口地址、参数及签名规则均来自社区公开资料。请勿绕过付费/会员/地区限制或滥用接口。

## 反馈与授权

- **功能反馈**：提交 [Issue](https://github.com/ChongxiSama/terebi/issues) 并注明设备、系统版本、应用版本和复现步骤。
- **安全问题**：请按 [SECURITY.md](SECURITY.md) 私下报告，切勿公开上传凭证或未脱敏日志。
- **权利人联系**：如认为仓库内容侵犯权益，请附路径与说明发邮件至 [chongxi3555@proton.me](mailto:chongxi3555@proton.me)。

源码按 [GPL-3.0-only](LICENSE) 发布。再分发时请保留许可声明、标明修改并提供对应源码，且避免让人误以为与哔哩哔哩或原维护者有关。

- 字体 [Noto Sans SC](https://github.com/notofonts/noto-cjk) 与 [Noto Emoji](https://github.com/googlefonts/noto-emoji) 按 [SIL OFL 1.1](Terebi/Resources/Fonts/OFL.txt) 分发，见 [sbom.cdx.xml](sbom.cdx.xml)。
- 感谢 [BilibiliSponsorBlock](https://github.com/hanydd/BilibiliSponsorBlock) 提供片段查询接口。
