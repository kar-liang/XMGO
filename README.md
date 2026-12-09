# XMGO（SwiftUI 重写版）

把 [juzinailao/XMGO](https://github.com/juzinailao/XMGO)（Flutter 版第三方喜马拉雅
客户端）用 **SwiftUI + iOS 26 Liquid Glass** 重写的个人项目。定位与原版不同：
作者本人持有喜马拉雅会员，重写版**只用自己的会员账号登录播放**，不做跳广告 /
免费听，也不移植原版从 XMPlus 沿用的免费额度（做活动赚听时）系统——播放走官方
接口在会员登录态下返回的直链与付费媒体地址。

- Bundle ID：`com.karliang.xmgo`，显示名 XMGO，最低 iOS 26
- 构建：XcodeGen 生成工程，GitHub Actions（macos-26）出**未签名 IPA**，用 LcSign 自签安装
- 图标：沿用原项目 `XMGO-1024.png`（见许可）
- 移植范围与取舍：见同目录 `XMGO-SwiftUI-精简移植清单.md`

## 许可

原项目为 **AGPL-3.0-or-later**，本重写版派生自其协议实现（尤其
`XmlyCrypto.swift` 为 `xmly_crypto.dart` 的逐行移植），同样以 AGPL-3.0-or-later
发布；原项目的 LICENSE / NOTICE 在 `upstream-ref/` 参考克隆中保留。仅自签自用、
不分发时无额外义务，公开发布须遵守 AGPL 条款。

## 当前进度（第一批：脚手架 + 加密层，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译验证**；
> 真编译以首次 CI 结果为准。

已完成：

1. **工程脚手架**：`project.yml`（XcodeGen）、`.github/workflows/build.yml`
   （macos-26、解码 `icon-1024.b64` 图标、未签名打包 IPA + Release）、
   `Assets.xcassets`、最小 SwiftUI 入口：三 Tab（首页 / 发现 / 书架，
   iOS 26 原生玻璃 TabBar）+ 底部悬浮玻璃 MiniPlayer 占位，页面均为占位。
2. **XmlyCrypto.swift**：移植 upstream `lib/api/xmly_crypto.dart`（241 行）中
   播放相关的全部逻辑——
   - AES-ECB（PKCS7）encrypt/decrypt（playKey / durationKey；CryptoKit 无 ECB，
     走 CommonCrypto CCCrypt），含 76 字符换行 base64url 输出与 normalize 解码；
   - `paidMediaUrl` 逐条对译（含 RC4 变体、全部入参校验、Dart
     `Uri.replace` 的查询编码语义与参数顺序）——会员付费专辑拼真实地址靠它；
   - `freshTicket`（含 md5 / SHA-256 / ticketMaterial）；
   - md5 工具与 `xmlyIdentifier`（paidMediaUrl 的依赖，原在 xmly_models.dart）。
   - **跳过 `activitySignature`**：grep 确认其唯一调用点是
     `XmlyClient._activity`（xmly_client.dart:1478），属砍掉的免费额度系统。
   - **`freshTicket` 照移不误**：它虽与额度代码同文件，但 grep 显示它是
     `XmlyClient._attempt`（xmly_client.dart:678）给**每个签名请求**加的
     `x-tk` 头（含 baseInfo 播放信息请求），是播放链路必需品。
3. **对拍样本（真对拍）**：Dart SDK 3.14.3 装在 `tools/dart-sdk/`，
   `tools/crypto-harness/` 用 upstream 两个源文件的**逐字节原样拷贝**真跑
   原码（仅 app_log 因 Flutter 插件依赖换 trace stub，依据见 Tests/README），
   产出 `Tests/crypto-vectors.json`：AES 加解密 4 组（harness 内已回验
   round-trip）、paidMediaUrl 3 组、freshTicket 2 组（随机+时间无金标准，
   改为独立结构验证：重算 sha256 摘要、md5 身份块、suffix 原文，全过）、
   md5 3 组。重跑命令见 `Tests/README.md`。

参考源码：`upstream-ref/` 为 upstream 完整克隆，固定在
commit `3a283388765967ee7a4f45c1bcce1dd880aec9ff`（main，2026-12-09 拉取），
仅作移植对照，不进打包。

## 当前进度（第二批：模型层 + 网络核心 + 匿名活体验证，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译验证**；
> 真编译以首次 CI 结果为准。

已完成：

1. **Models.swift**：移植 `xmly_models.dart` 的 Album、Track、SearchPage、
   AlbumPage、Credentials、ResolvedAudio、AnchorSearchResult（砍 Quota）。
   Dart 的手写解析语义（`_text` / `_count` / `_flag` / `xmlyPositive` /
   `_publicRaw` 白名单 / `_cover` 选图规则）用一个 `JSONValue` 动态层逐一
   等价复现；Codable 对应原版 toJson/fromJson 的持久化格式，API 解析走
   `fromApi` 工厂。拿不准的字段在文件末尾 `UNCERTAIN` 段集中标注，主要是：
   Dart 区分 int/double 而 JSONValue 只存 Double（影响 xmlyPositive、
   count_comment、likes 等 `is int` 判断）、数字 `_text` 的打印格式、
   Credentials.parse 的 Cookie 正则在 ICU 与 Dart 正则间的边缘差异、
   持久化重载时封面丢失这一原版行为（照原样复现）。
2. **XmlyClient.swift**：移植 `xmly_client.dart` 核心子集——
   `request/_attempt`（端点白名单子集、Cookie、签名请求的
   `x-tk = freshTicket`、专辑概览的 Lite UA、2 MiB 响应上限、不跟随
   重定向、HTTP/API 错误码映射、只读请求的限流冷却 + 指数退避重试）、
   search / searchAlbum、albumOverview / album（目录分页含稀疏页递归
   补齐）、track()（登录态走 baseInfo 签名+AES 加密、匿名走
   `/mobile/track`）、精简版 resolve()（playUrl64/32 与加密 playUrlList
   直链优先、paidMediaUrl 付费接口兜底、内存 URL 缓存带过期）。
   凭据经 `CredentialsProvider` 协议注入，本批只有匿名/静态实现。
   砍掉与简化项（免费额度全套、预付费租约磁盘缓存、媒体探测、
   withReadPolicy 等）在文件头注释逐项列明；其中一处行为变更：付费未
   授权声音不再查额度，直接走付费接口（会员前提）。
3. **匿名活体验证（全通）**：`tools/api-probe/probe.py` 按原版逻辑复刻
   请求层真实调用官方接口，三条匿名链路均成功（详见
   `tools/api-probe/RESULTS.md`，原始输出 `results.json`）：
   - 搜索：`GET www.ximalaya.com/revision/search`（kw=三体, core=album）
     HTTP 200、ret=200、numFound=1994、本页 20 条；
   - 专辑目录：专辑 40121646 先 info（isRecordDesc=false）后 track/v2，
     HTTP 200、ret=0、totalCount=313、本页 20 集、maxPageId=16 与总数自洽；
   - 播放直链：该付费专辑前 10 集均为 isPaid=true（符合预期），改用搜索
     结果中的免费专辑 71762301 首集 577684673，匿名 track 接口给出
     playUrl64 直链（aod.cos.tx.xmcdn.com、.mp3），Range 抽查回
     206 + audio/mpeg，真实可播。
   - 探针侧发现：站点 WAF 对 python-requests 默认 UA 返回空响应，换成
     Dart HttpClient 的 UA（原版 Dio 默认值）即正常，与接口/签名无关。

## 下一批计划

1. 登录 + 极验 + 账号：`XmlyLogin` 短信登录全流程、Geetest WKWebView
   弹层、Credentials 进 Keychain（实现真实的 CredentialsProvider），
   并用真实账号验证签名链路（baseInfo 加密 + x-tk）与会员付费专辑的
   paidMediaUrl 全集播放——即移植清单第四节的 3 项动工前验证中剩余的
   第 1、2 项（第 3 项加密对拍已在第一批完成）。
2. 首次 CI 出包验证脚手架、加密层与本批代码的编译。
