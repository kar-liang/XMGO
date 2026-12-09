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

## 当前进度（第三批：登录 + 极验 + 账号会话 + Keychain，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译验证**；
> 真编译以首次 CI 结果为准。本批未用任何真实账号凭据做测试（也没有）。

已完成：

1. **LoginService.swift**：移植 `xmly_login.dart`（737 行）全流程——
   sendSms/verifySms（nonce → 发码 → 验码取 smsKey → quick login 三段式）、
   签名（排序 canonical + salt 的 SHA-1，CommonCrypto）、手机号
   RSA/ECB/PKCS1Padding 加密（手写 BigUInt 模幂，1024 位模数/65537）、
   180 秒发码冷却与 600 秒 lot 防重放、挑战 600 秒过期/5 次尝试作废、
   以及原版 `_request` 的重试策略（只重放被拒的 429 与 GET 传输失败，
   POST 结果未知绝不自动重发）。登录端点在 passport.ximalaya.com、
   请求头/UA/Cookie 与 XmlyClient 是两套，原版如此，故自带 URLSession
   而非硬套 XmlyClient（模型层与哈希工具复用）。两处有意偏离：deviceId
   改为生成一次并持久化到 UserDefaults（原版每进程随机，登录设备身份
   跨启动稳定）；25 秒总超时与 512 KiB 流式截断映射为 URLSession 超时
   + Content-Length 预检 + 落地字节数检查。
2. **对拍样本（真对拍）**：`tools/login-harness/` 真跑原版
   xmly_login.dart（逐字节拷贝，stub 依据见 Tests/README），产出
   `Tests/login-vectors.json`：signature 3 组、RSA 固定填充加密 3 组、
   config 1 组；两段均已用 Python 独立实现（hashlib.sha1 / pow）
   交叉重算，全等。`_encryptMobile` 本体是随机填充 + 私有函数，无金
   标准，靠固定填充样本锁算术、填充组装逐行对照，真机登录兜底。
3. **GeetestSheet.swift**：极验 v4 的 WKWebView 弹层。HTML 与原版逐字
   对齐（同一 CSP、gt4.js 地址、initGeetest4 配置与回调流），仅 JS 桥
   由 flutter 的 callHandler('xmlyCaptcha', nonce, kind, value) 改为
   webkit.messageHandlers 字典投递（语义不变）；五字段结果校验、45 秒
   超时、一次性 nonce 绑定、主框架导航锁定、nonPersistent 数据存储
   （无痕、不接触账号凭据）均照原版。**把握程度：中**——存疑点见下。
4. **AccountStore.swift**：account_service 的单账号子集 + Keychain
   凭据（kSecClassGenericPassword、AfterFirstUnlockThisDeviceOnly，对齐
   原版 flutter_secure_storage 选项）。load 恢复并校验 identity/uid
   一致、commit 先写密文再回读逐字节比对才换活凭据、登出清挑战+删
   凭据；实现 CredentialsProvider（登录后 XmlyClient 即带账号，未登录
   返回 nil 保留匿名模式）。Cookie 不另存罐：两边都只存 Credentials
   JSON，Cookie 头由 XmlyClient 每次从凭据现拼。**砍掉 commit 里的
   queryQuota 校验**（额度系统不移植，候选凭据靠 Credentials 格式校验
   + 首次资料刷新暴露失效）。XmlyClient 配套新增 `userProfile`
   （移植 XmlyProfile 的 homePage 资料：昵称/头像）及白名单条目。
5. **LoginView 占位接入**：首页右上角账号入口 → 最小登录页（手机号 +
   验证码 + 极验弹层挂载点），「发码 →（极验）→ 验码 → commit → 资料
   刷新」界面流程已接通；登录后显示昵称/UID/会员状态与退出登录。
   视觉细节后置。

**待真机验证清单**（对应精简移植清单第四节验证项 1、2）：

- [ ] 登录全链路：真实账号短信登录走通（发码 → 极验 → 验码 →
      quick login），凭据落 Keychain、重启 App 后免登录恢复。
- [ ] 极验触发与回填：sendSms 前极验是否如原版触发、gt4.js 在
      WKWebView 内能否正常加载与出题。存疑点：① WKWebView 无法像
      flutter_inappwebview 那样逐资源拦截，原版的资源白名单
      （geetest/geevisit/gsensebot 三域、443、https）只靠文档内 CSP
      执行，拦截粒度不同；② loadHTMLString(baseURL: about:blank) 后
      webView.url 的实际值（预期 about:blank，桥校验已放行 nil 或该
      值，靠 nonce 兜底）；③ 平台就绪门控的等价改写是否影响 gt4.js
      初始化时序。
- [ ] 会员状态显示：**原版根本没有会员状态接口**（账号页展示的是
      额度，已砍），userProfile 目前只对 homePage 响应做 isVip/vip
      字段的保守探测、大概率为空。需在真机登录后抓一份 homePage
      完整响应，确认会员字段的真实位置与名称再定实现；在此之前
      登录页会员状态显示「待验证」。
- [ ] 登录后签名播放：用登录态播一集付费会员声音，走通 baseInfo
      签名（AES 加密 + x-tk）+ paidMediaUrl 全集播放（验证项 2）。

## 当前进度（第四批：播放器，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译验证**；
> 真编译以首次 CI 结果为准。本批未做任何真机/真实账号播放测试。

已完成：

1. **PlaybackSettings.swift**（349 行）：移植 playback_policy.dart 的
   设置模型——倍速（0.5–3）、跳过片头/片尾（0–3600 秒，支持专辑级
   覆盖与服务器推荐值，优先级 专辑覆盖 > 推荐 > 全局）、快进/快退
   步长（默认 15 秒）、循环模式（off/single/all/shuffle，字符串值与
   原版一致）、autoNext、disableLocalResume；UserDefaults JSON 持久
   化（原版校验抛错改为钳制）。`AlbumSkipRecommendation` 数据结构与
   `SkipRecommendationProviding` 协议只留接口（默认空实现，真实抓取
   需 XmlyExperience.albumSkipRecommendation，随书架/发现服务批移
   植）；PlaybackShuffle 逐行移植（不立即重复 + 历史回溯）；Sleep
   Request 只保留 pause 动作（原版 exit 动作 iOS 不允许，已砍）。
   **未移**：volume/masterVolume/masterMuted（用系统音量）、
   listenAndDownload（下载已砍）、disableCloudResume（官方进度同步
   后置）。
2. **PlayerEngine.swift**（1088 行，含同文件内的 PlaybackPolicy 运行
   时、PlaybackQueue 与 ProgressSink 定义；引擎本体约 750 行）：
   AVPlayer 封装——play(专辑/列表上下文)/单集/队列跳转/增删（下一首
   播放、追加、删除当前集自动接续）、播停、seek（精确容差，手动
   seek 后本集停用自动跳过，与原版一致）、倍速实时生效（设置在他处
   改动时 tick 内同步）、跳过片头片尾在起播/切集/设置变更时生效且
   片头+片尾 ≥ 时长时自动停用、结束语义按原版顺序（先消费定时 →
   单曲循环 → 随机/列表循环 → 顺序下一集 → 末集暂停并提示「已听到
   最新一集」）、本地断点续播（每集进度存 UserDefaults，存到结尾再
   播自动从 0 开始）、队列+光标持久化并在启动时以暂停态恢复（音频
   懒加载）、定时关闭（倒计时/播完本集/到期等本集结束，触发即暂
   停）、AVAudioSession 按 IosAudio.swift 策略（.playback/
   .spokenAudio、播放时激活、暂停时 deactivate 并通知其他 App、
   打断开始暂停并放弃会话、打断结束仅在 shouldResume 时恢复、旧
   设备拔出即暂停）。音频地址一律经 XmlyClient.resolve()，不自拼
   URL；客户端经闭包注入并绑定 AccountStore（登录态变化自动跟
   随）。**ProgressSink 协议已留**（started/progress/paused/
   finished 四事件 + NullProgressSink 空实现）：official_progress
   官方进度同步后置，本批只保证本地续播正确。
3. **NowPlaying.swift**：MPNowPlayingInfoCenter（标题/主播/专辑/时
   长/进度/播放速率，封面异步加载回填）+ MPRemoteCommandCenter
   （播停/切换、下/上一集、seek、快进快退——间隔取设置步长、倍速
   切换 0.5–3 档位）。
4. **PlayerView.swift + MiniPlayer 转正**：全屏播放页（封面、标题、
   可拖进度条、快退/上一集/玻璃主按钮/下一集/快进、循环模式菜单、
   倍速/定时/跳过片头片尾/队列四个玻璃入口及对应面板；队列面板支
   持点选跳转与滑动删除），RootTabView 的 MiniPlayer 占位已换成真
   实迷你条（封面/标题/播停/下一集/细进度条，点开上滑出播放页，
   无当前集时不显示）；PlayerEngine 以 @Observable 单例经
   environment 注入全局。

**与原版播放语义的有意偏离**（引擎文件头有完整清单）：

- 直接播远程直链，不经原版 media pipeline 的本地文件/回环播放
  （预缓存/下载已砍）；不预取下一集 URL、不做 rememberFinalUri
  的最终地址收紧（第二批客户端已砍媒体探测）。
- 队列边界不自动拉专辑相邻页：原版 next/previous 越界时会拉目录
  页、随机/列表循环会先补全整本专辑；本批队列以调用方传入为准，
  跨页补全随下一批专辑页一起接。
- 倍速面板改的是全局倍速；专辑级倍速覆盖只在数据模型里保留，
  播放器暂不写。

**待真机验证清单**（新增，播放器部分）：

- [ ] 后台播放：锁屏/切到其他 App 后继续播放， UIBackgroundModes
      audio 与 .playback 会话配合正常。
- [ ] 锁屏控制：锁屏与耳机/AirPods 的播停、下/上一集、拖动进度、
      快进快退间隔、倍速切换均生效；锁屏封面/标题/进度正确回填。
- [ ] 打断恢复：来电/其他 App 抢占音频后，按 shouldResume 语义恢
      复或保持暂停；拔耳机即暂停。
- [ ] 跳过片头片尾准确性：起播跳片头、片尾阈值触发下一集、手动
      拖动后本集停用自动跳过、片头+片尾 ≥ 时长时不跳。
- [ ] 定时关闭：倒计时到期暂停、waitForEnd 等本集结束、播完本集
      模式、手动下一集时已到期倒计时的抢占。
- [ ] 断点续播：杀掉 App 重进，队列/光标恢复为暂停态，上次集的
      进度从本地记录续上；播完的集重播从片头开始。
- [ ] 倍速实时生效与锁屏倍速切换；随机模式不立即重复、上一集走
      历史回溯。

## 当前进度（第五批（上）：内容接口层，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译验证**；
> 真编译以首次 CI 结果为准。本批未用任何真实账号凭据做测试（也没有）。

已完成：

1. **XmlyExperience.swift**（560 行）：移植 xmly_experience.dart 的
   `channels`、`home`（pageTab / rankingLists 仅默认榜 / feedStream /
   contentPool 四类模块，分区构建时按 `adInfo` 标记过滤推广卡——与
   原版 albumSimilar 的标记检查一致）、`subscriptions`、`favorites`
   （含原版「全零分页 = 空收藏库」特判）、`isFavorite` / `isSubscribed`
   （收藏全量扫描 / 订阅增量扫描，部分扫描只能确认有、不能确认无）、
   `setFavorite` / `setSubscribed` / `setLiked`、`trackCounts`
   （签名 playpage 取 likes/likeCount），以及
   `albumSkipRecommendation` 真实实现，并以 extension 接上第四批
   `SkipRecommendationProviding`（失败即 nil）。简化项：会员缓存由
   原版 Expando 改实例状态、订阅分页的 HMAC 诊断标记砍掉（分页守卫
   本身保留）。albumSimilar / albumIntroduction / updates 订阅动态
   后置二期，文件头已注明。
2. **XmlyDiscovery.swift**（592 行）：xmly_discovery 的分类频道流
   （`categoryGroups` / `categoryChannels` / `categoryInfo` /
   `categoryAlbums`，含 CategoryChannelInfo 的维度选择图三件套
   reachableDimensions / pruneSelections / selectValue）、xmly_browse
   的 `categories` / `albums`、xmly_ranking 的 `hot`（完整榜单校验，
   条数对不上即报错不冒充全榜）。rankTabs / rankElements（依赖
   xmly_anchor 的 AnchorProfile）与 hotWords 后置二期。
3. **XmlyHistory.swift**（405 行）：xmly_history 的 `records`（nyx
   历史全量拉取：100/页、≤50 页、按 track 去重取最新、倒序）、
   `list` 分页、`progress`（云端续播点）、`sync`（MD5 签名的 merge
   写回，暂无调用方，等 ProgressSink 接线批）、`locateTrack`
   （专辑内定位某集）。两处与批次简报的出入已核实：locateTrack 原
   版在 xmly_discovery.dart（PC /play/v1/show），不在
   xmly_catalogue.dart——后者是中文集数解析/选集工具，本批未移；
   history 的 `sync` 在原版是写回、拉取是 records/list，一并移了。
   Dart 的 ArgumentError 在本文件统一映射为 XmlyException。
4. **Models.swift 纯新增**：HomeChannel / HomeTab / HomeAlbumStats /
   HomeSection / HomeContent、SubscriptionItem / SubscriptionPage /
   FavoritePage、DiscoveryPageResult（泛型）、CategoryChannel /
   CategoryGroup / CategoryDimension / CategoryValue /
   CategoryChannelInfo、BrowseCategory / BrowseAlbumPage、
   HistoryRecord / HistoryListPage、CatalogueLocationHint，均注明
   来源文件，未改已有字段语义。
5. **XmlyClient.swift 纯新增扩展**（无签名变更）：白名单补上本批端点
   （lite index / 订阅 rank / user-likes / skipsegment / 五个库写接口
   POST、PC metadata/rank/play 七条、web 分类/榜单四条、nyx 历史两
   条，均与原版 `_endpoint` 对照）；attempt 补 collector 源的
   `Accept: */*` + Lite UA，以及原版库写接口的响应码语义（缺 ret
   不默认成功、favorite 的 111/-1 与订阅的 791 视为已生效）。
6. **匿名活体验证（五条全通）**：`tools/api-probe/probe5.py`（原始
   输出 `results5.json`，结论追加在 `tools/api-probe/RESULTS.md`）：
   - 首页流：subPages 11 页 → 首频道（推荐，pageId=2）modules 解析
     出《精彩推荐》1 分区 15 本专辑（匿名样本模块较少，登录态待
     真机核对；本样本无 adInfo 卡，过滤未被触发）；
   - 发现：分组 26 个 → 小说组 11 频道 → channel/info 一致性校验
     过 → 分类专辑本页 60 本 / total 3000；
   - 热播榜：cluster 定位 typeId=12/clusterId=593/rankId=47，
     count=97 与实际条数一致；
   - 分类浏览：本页 20 本 / total 3000；
   - locateTrack：免费专辑 71762301 首集定位 page 1、index 0。
   - 账号接口匿名探测（如实记录）：收藏返 HTTP 200 + 全零分页空库
     形状（服务端不报错，但移植层与原版一致在本地先拦）、订阅
     HTTP 401（ret=50「请登录」）、历史 HTTP 401。

**待真机验证清单**（新增，内容接口部分）：

- [ ] 登录态首页流：modules 构成与分区/榜单是否比匿名样本丰富，
      adInfo 推广卡过滤在真实 feed 中生效。
- [ ] 登录态书架：subscriptions / favorites / history 三列表数据与
      官方 App 一致；isFavorite / isSubscribed 扫描结果正确。
- [ ] 写接口：setFavorite / setSubscribed / setLiked 在官方 App 侧
      可见生效；重复操作命中 111/-1/791 已生效码时不报错。
- [ ] history sync 写回：播一集后官方 App 历史/续播点更新（随
      ProgressSink 接线批一起验）。

## 当前进度（第五批（下）：UI 主线接线，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译
> 验证**；真编译以 CI 结果为准。本批未用任何真实账号凭据做测试。

已完成（占位页全部换成真实页面，MVP 主线收尾）：

1. **AppServices.swift**（新增）：全 App 共享一份 XmlyClient +
   Experience/Discovery/Browse/Ranking/History，按账号 identity 缓存、
   登录/登出自动重建；`ServicesSkipProvider` 把 XmlyExperience 的
   SkipRecommendationProviding 适配给 PlayerEngine（RootTabView 启动
   时注入）；HistoryProgressSink 在 RootTabView 构造引擎时注入。
2. **HomeView**：channels 玻璃胶囊频道条 + 频道内 Tab 条 →
   home(pageId:tabId:) 分区分组列表（榜单分区带「榜单」标），下拉
   刷新，登录态变化自动刷新；右上角账号入口（未登录开 LoginView、
   已登录开 AccountView）。
3. **DiscoveryView**：顶部全站热播榜横滑（AlbumCardView 带名次）；
   categoryGroups 分组频道列表 → ChannelAlbumsView（categoryInfo
   维度筛选条由 reachableDimensions/selectValue 驱动 +
   categoryAlbums 分页）；XmlyBrowse「全部分类」兜底 →
   BrowseAlbumsView 分页。
4. **SearchView**：独立搜索 Tab（iOS 26 `.search` 角色）；专辑/声音/
   主播分段（工具栏 Picker），声音点播、专辑跳 AlbumView；最近搜索
   本地存 UserDefaults（12 条）；AlbumSearchView 为专辑内搜索
   （searchAlbum，AlbumView 右上角入口）。
5. **AlbumView**：album() 目录分页（200/页、正/倒序切换、上拉续
   页）、头部订阅按钮（isSubscribed/setSubscribed）、每集点播组队
   列、「播放全集」、单集左滑收藏（isFavorite 扫描填充心标）；云端
   续播：progress 取上次记录，头部出现「继续收听」，点击经
   locateTrack 定位页码后组队列起播并 seek 到 position（失败降级
   单集播放）。**队列跨页补全已接**：PlayerEngine 纯新增
   `queueExtender`/`appendToQueue`——next/自动连播越界时回调
   AlbumQueuePager 拉下一页目录（按 track ID 去重），拉空才落回
   原「已听到最新一集」语义；新队列起播时引擎自动清掉旧 extender。
6. **LibraryView（书架）**：未登录显示登录引导；登录后订阅/收藏/
   历史三分段，各自分页与下拉刷新（订阅刷新先 invalidateLibrary）；
   订阅未读数角标；收藏点播 + 左滑取消收藏；历史带续播进度条，
   点击经 locateTrack 组专辑队列续播（失败降级单集 + seek）。
7. **PlayerView 补接**：当前声音的收藏/点赞行（isFavorite 初始态 +
   trackCounts 计数，点按乐观更新、失败回滚；setLiked 的初始已赞
   态接口不提供、从未赞起算，见下方存疑）；**ProgressSink 真实
   实现 HistoryProgressSink**：started/paused/finished 即时上报，
   progress 节流（≥30 秒或跨分钟，叠加引擎侧 15 秒合并），全部走
   XmlyHistory.sync、失败静默、匿名跳过。
8. **AccountView**：头像/昵称/UID、会员状态如实显示（isVip 探测为
   nil 时显示「会员状态待确认」，不编造）、刷新资料、播放设置入口、
   登出（logout + invalidateLibrary）；**PlaybackSettingsFormView**：
   默认倍速、全局片头/片尾秒数、快进/快退步长、循环模式、自动下一
   集，全部经 PlaybackSettingsStore.updateGlobal 落盘。
9. **RootTabView**：三占位页换真实页 + 新增搜索 Tab；environment
   注入 services（AppServices）与 environmentObject(accountStore)；
   MiniPlayer 仍走 tabViewBottomAccessory（未改回）。

### MVP 功能清单（逐项状态）

- [x] 短信登录 + 极验 + Keychain 会话（第三批，真机已验登录）
- [x] 首页推荐流/频道/榜单分区（匿名可看）
- [x] 发现：热播榜、分类频道+维度筛选、分类浏览兜底
- [x] 搜索：专辑/声音/主播 + 专辑内搜索 + 搜索历史
- [x] 专辑页：目录分页/正倒序/订阅/单集收藏/云端续播定位
- [x] 播放：队列/倍速/定时/跳过片头片尾/锁屏控制/断点续播
- [x] 队列跨页补全（专辑页与历史续播两处接入）
- [x] 书架：订阅/收藏/历史三分段（登录态）
- [x] 官方历史进度同步（ProgressSink → XmlyHistory.sync）
- [x] 播放页收藏/点赞与计数
- [x] 账号页 + 播放设置表单
- [x] 底栏 MiniPlayer（tabViewBottomAccessory，不再重叠）

### 待真机验证清单（本批新增/汇总）

- [ ] **付费会员专辑播全集**：登录后打开付费专辑，播非试听集，
      确认 paidMediaUrl 路径拿到完整音频（清单第四节验证项 2）。
- [ ] **底栏不再重叠**：播放中 MiniPlayer 位于 TabBar 上方、内容
      不被遮挡（v1.0-3 重叠问题的复验）。
- [ ] 后台播放 / 锁屏与耳机控制 / 来电打断恢复（第四批清单）。
- [ ] 队列跨页：长专辑（>200 集）播到页边界自动续下一页；手动
      下一集在边界同样续页；拉空后停在「已听到最新一集」。
- [ ] 登录态首页流、书架三列表与官方 App 对照；收藏/订阅/点赞写
      接口在官方 App 侧可见生效。
- [ ] 历史同步：本 App 播一集后，官方 App 历史/续播点更新；从
      书架历史、专辑页「继续收听」两处续播位置正确。
- [ ] 跳过片头片尾：服务器推荐值（skipRecommendation）在专辑播放
      时生效。
- [ ] 搜索 Tab 与工具栏分段 Picker 的呈现（iOS 26 search 角色
      Tab 的具体样式以真机为准）。

### 已知未做（二期项）

- 专辑相似推荐与长简介（albumSimilar/albumIntroduction）、订阅
  动态 updates。（评论与主播已在二期第一批完成，见下。）
- 完整下载体系（批量/自动下载/转码），一期只有在线播放。
- 配置备份导入导出、自定义主题色、多账号、听时统计页。
- setLiked 初始已赞状态（playpage 不回该字段，播放页点赞从未赞
  起算）；会员状态确切字段（等真机抓 homePage 响应后定）。
- locateTrack 的 sort 与 album() ascending 的对应关系按
  「0=正序」假设接入，待真机用倒序专辑验证。

## 当前进度（第六批 / 二期第一批：评论 + 主播，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译
> 验证**；真编译以 CI 结果为准。本批未用任何真实账号凭据做测试。

已完成：

1. **XmlyComments.swift**（新增）：移植 xmly_comments.dart（866 行）
   ——声音评论列表/回复列表（两套响应形状与分页/行校验全量照搬，
   含评论数上限 250 页）、发评论（仅顶级评论：原版 create 无 parent
   参数，回复只读，与原版一致）、点赞/取消、删自己的评论（本地先
   验 uid）、专辑评价列表与评价回复（评分汇总、推荐比例、用户徽章、
   第一页置顶评论、预览回复的引用形特判均照搬）。简化：原版的失败
   诊断字段转储（日志系统）砍掉，错误码/文案不变；评论表情只显示
   纯文本——原版把 `[呵呵]` 类括号 token 换成 CDN gif 图、加载失败
   时回退为括号原文，本批直接用原文形态，表情名→文件映射未移植。
2. **XmlyAnchor.swift**（新增）：移植 xmly_anchor.dart（756 行）
   全量——albumAnchor/trackAnchor、profile（登录走移动端主播主页
   卡片、匿名走 web basic，与原版分流一致）、isFollowing/
   setFollowing（签名 POST /fans/follow）、albums（登录走移动端
   12 槽步进卡片、匿名走 web/PC pub 列表）、tracks（welfare 公开
   接口、总数截断 5000）、following 关注列表，以及 allAlbums/
   allTracks 全量遍历（_all 的总量一致/去重守卫照搬）。简化：
   _withAlbumDates 改顺序补日期（原版 4 并发），结果与失败行为
   不变。
3. **Models.swift 纯新增**：TrackComment / TrackCommentPage、
   AlbumReview（+Badge/Reply/Page/RepliesPage）、AnchorProfile /
   AnchorAlbum / AnchorContentPage（泛型），均为纯数据形状，解析
   校验在服务文件内（与原版 fromApi 放在 api 文件一致）；未改已有
   模型语义。
4. **XmlyClient.swift 白名单纯新增**（无既有条目/签名变更）：
   - mobile GET：`^/comment-mobile/v1/track/comment/[0-9]+$`、
     `^/album-comment-mobile/album/comment/list/query/[0-9]+$`、
     `^/album-comment-mobile/ipad/album/comment/reply/list/query/[0-9]+$`、
     `^/mobile-user/v3/artist/(?:homepage|album)/ts-[0-9]+$`；
   - mobile POST：`/comment-mobile/like`、`/comment-mobile/v1/create`、
     `^/mobile/comment/delete/[0-9]+$`，以及 `/fans/follow`（同时进
     POST 白名单、signed 允许集、libraryMutationPaths 三处，与原版
     对该端点的分类完全一致）；
   - searchOrigin GET：`/revision/track/simple`、
     `/revision/comment/queryReplies`、`/revision/user/basic`、
     `/revision/user/pub`、`/revision/user/following`、
     `/revision/album/v1/simple`；
   - pcOrigin GET：`/simple-revision-for-pc/user/pub`；
   - welfare GET：`/m-revision/common/anchor/queryAnchorTracksByPage`。
5. **UI 接线**：CommentsView.swift（新增）含 TrackCommentsView
   （列表分页/点赞/发评论/删自己的，回复页 TrackCommentRepliesView
   只读+点赞+删除；未登录时输入区换成登录引导）、AlbumReviewsView
   （评分头+热门/最新排序+分页）、AlbumReviewRepliesView；
   AnchorView.swift（新增）含 AnchorView（资料头/关注按钮/专辑与
   声音分段）与 AnchorFollowingView。入口：PlayerView 播放页加
   「评论」入口（匿名可见）；AlbumView 单集行左滑「评论」、控制
   区加「评价」按钮、头部主播名在 album.anchorUid 存在时可点进
   AnchorView（专辑详情接口是否稳定带 uid 待真机核对，缺失时为
   纯文本，与原设计一致）；SearchView 主播结果行改 NavigationLink
   进 AnchorView；关注列表入口放 LibraryView 顶部（书架三分段是
   成熟的分页列表区，关注列表是独立整页，挂在顶部做一行入口比
   塞进 AccountView 设置 sheet 更顺，也不用动三分段状态机）。
   AppServices 纯新增 comments()/anchor() 两个访问器。

**待真机验证清单**（新增，评论+主播部分）：

- [ ] 发评论是否触发额外风控验证（极验/滑块）：原版 create 只带
      uid+token，若服务端对第三方客户端发评论另有验证，表现为
      rejected/permission_denied，需真机发一条确认。
- [ ] 评论点赞/删除：setLiked 状态回读（liked/likeStatus 字段）、
      删除后官方 App 侧同步消失；回复列表（web queryReplies）的
      createAt 字段与分页形状与原版假设一致。
- [ ] 专辑评价：评分汇总与置顶评论只在第一页出现、热门/最新排序
      切换、评价回复页 RootComment 回填。
- [ ] 关注状态回读：isFollowing 的 interact.isFollowed 在移动端
      主页卡片中的位置与原版一致；setFollowing 后官方 App 侧关注
      列表可见变化；关注自己的拦截。
- [ ] 主播页两条资料路径：登录态（移动端卡片）与匿名（web
      basic）的字段完整度差异；登录态专辑列表 12 槽 offset 分页
      在长专辑列表主播处不触发 repeated_page。
- [ ] 专辑页主播入口：album() 返回的 Album.raw 是否带 uid（决定
      主播名可点与否），不带时需另走 albumAnchor 补查（本批未接，
      先核对）。

## 当前进度（第七批：播放页 MeloX 式重做 + 文稿页，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号/语法自检，**未编译
> 验证**；真编译以 CI 结果为准。本批未用任何真实账号凭据做测试。

已完成：

1. **PlayerView 全屏页重做**（MiniPlayerView 功能与现状不动）：设计
   语言借 Apple Music（iOS 26）播放器（MeloX 同款语言），全部代码
   自行实现、未复制 MeloX 代码。自上而下：全屏氛围背景（封面平均色
   模糊渐变 + 深色罩，`CoverColorExtractor` 用 1×1 位图绘制取平均色、
   按 track id 缓存、取不到回退深灰，切集交叉淡入）→ 顶部拖拽指示
   条 → 大封面（圆角 12、大阴影，播放 scale 1.0 / 暂停约 0.86 弹簧
   过渡）→ 标题行（集标题粗白左对齐、主播/专辑半透副行、右侧玻璃
   「···」菜单收纳收藏/点赞+计数、倍速、定时、片头片尾、循环模式
   四档 Picker）→ 细进度条（白色填充 + 半透明轨道，拖动 seek 沿用
   引擎接口，左已播 / 右「-剩余」/ 中间音质胶囊或定时余量）→ 大号
   白色控制区（快退 15s 步长 / 上一集 / 播放暂停 / 下一集 / 快进）
   → 系统音量行（MPVolumeView 包装）→ 底部图标行（文稿 / 评论 /
   AirPlay（AVRoutePickerView 包装）/ 队列，当前页图标为白色实心
   圆，与 MeloX 的激活态一致）。评论由 NavigationLink 改为
   navigationDestination 呈现，目标页不变。
2. **引擎纯新增（唯一一处）**：PlayerEngine 新增只读
   `currentQuality`——在既有 `apply(audio:)` 里赋
   `ResolvedAudio.actualQuality`、新集加载时清零，供音质徽标显示
   （m4a_128→「高品质」等映射在 View 层）；无任何行为/语义变更。
   NowPlaying / PlaybackSettings 零改动。
3. **文稿接口 XmlyManuscript.swift（新增）**：移植 upstream
   `fetchManuscript`——GET searchOrigin `/revision/track/simple`
   （account: false，query trackId）→ `data.trackInfo`，lyric 非空
   用 lyric、否则 draft、都空为无文稿；响应 id 校验与类型校验照
   原版。该端点第六批已在白名单中（主播 trackAnchor 用），**本批
   白名单零新增**。结果按 track id 内存缓存（含「无文稿」负缓存），
   AppServices 纯新增 `manuscript()` 访问器。
4. **文稿渲染（选型）**：不用 NSAttributedString 的 HTML 导入（慢、
   须主线程、样式不可控），手写轻量 `HTMLManuscriptParser`：去
   script/style 整段、块级标签转段落断行、去其余标签、命名/数字
   实体解码、段落内空白折叠；`<img>` 按原版阅读器的图片政策
   （https、xmcdn.com/ximalaya.com 及子域、无 userinfo、443）提取
   为图片块、按文档顺序与段落交错（纯图片文稿即纵向图片流），
   不合规图片丢弃。原版是 WebView 渲染 HTML 本体，本批改原生块
   渲染，版式（17pt / 行距 9 的白字段落）按原版纯文本模式的
   17px/1.9 口径对齐。
5. **文稿页（页面 2）**：同一氛围背景；顶部封面缩为 56 小图 + 标
   题/主播两行；下方文稿全文滚动；底部保留进度条、控制区与图标
   行（文稿图标 toggle 回封面页）。四态齐全：加载中（转圈+文案）、
   无文稿（空状态）、失败（文案+重试）、有文稿。页面切换用状态
   动画（opacity 过渡）而非 matchedGeometry——稳妥优先，封面缩
   小上移的连续形变未做。文稿随切集经 `.task(id:)` 预加载（与
   原版播放面板的上下文加载一致），不必等用户点开文稿页。

**待真机验证清单**（新增，播放页重做 + 文稿部分）：

- [ ] 氛围取色观感：不同封面（深色/浅色/高饱和）下平均色背景与
      白字可读性；切集时背景交叉淡入是否平滑；取色失败回退深灰。
- [ ] 暂停缩放：播放/暂停时大封面 1.0 ↔ 0.86 弹簧动画无跳变；
      缓冲中（isBuffering）不误触发缩放。
- [ ] 进度拖动：细进度条拖动跟手、松手 seek 落点准；拖动中圆点
      指示与时间读数（已播/-剩余）同步；定时余量/音质徽标在中间
      槽位切换正常（音质徽标需等 resolve 完成才出现）。
- [ ] 音量滑杆：MPVolumeView 在真机上可拖动调系统音量、图标行
      不溢出；AirPlay 按钮可点、能列出设备。
- [ ] 「···」菜单：收藏/点赞（登录态）计数与回滚、倍速/定时/跳过
      面板打开、循环模式四档切换生效。
- [ ] 文稿有/无两种集：有文稿的集自动加载、切集换新文稿；无文
      稿的集显示空状态不报错；断网时失败态 + 重试可恢复。
- [ ] HTML 文稿与图片文稿渲染：带段落/换行的官方或 AI 文稿断行
      正确、实体不露原文；纯图片文稿纵向加载显示；图文混排顺序
      与原文一致；超长文稿滚动流畅。

## 当前进度（第八批：导航结构重组 + 删发现页 + 收藏功能整体下线，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检，**未编译
> 验证**；真编译以下一批 CI 结果为准。

按用户要求重组导航与功能面：

1. **底栏三 Tab**：只留「首页」（house.fill）/「我的」
   （person.crop.circle.fill）/「搜索」（role: .search），value 重排
   为 0/1/2。原「发现」Tab 下线。
2. **发现页代码删除**：`Sources/DiscoveryView.swift` 整文件删除
   （含 DiscoveryView / ChannelAlbumsView / BrowseAlbumsView；删前
   grep 确认无其他文件引用，仅 RootTabView 一处注释提及、已同步
   更新）。服务层 `XmlyDiscovery.swift` 保留不动。
3. **首页只剩推荐**：HomeView 删除频道条（channelBar）与频道内
   tab 条（tabBar）及 selectedChannel/selectedTabId 状态；打开即
   加载默认频道（channels().first）且 tabId 恒为 nil 的单一推荐
   流，小说/相声/儿童等频道入口在 UI 上不再出现、不可切换。分区/
   榜单标渲染、下拉刷新、右上角账号入口与登录 sheet 保留。
4. **书架改名「我的」+ 分段重组**（LibraryView 整文件重写）：
   navigationTitle 与未登录引导文案改「我的」口径；分段改为
   订阅 / 历史 / 关注的主播 三个并行分段；原顶部「我关注的主播」
   入口行删除，关注列表内嵌为第三分段（行渲染与分页逻辑自原
   AnchorFollowingView 迁入），AnchorView.swift 中的
   AnchorFollowingView 定义随之删除。未登录时三段统一走登录引导。
5. **收藏功能整体下线（仅 UI）**：
   - LibraryView：删除「收藏」分段及其 favTracks 状态、分页与
     removeFavorite 逻辑；
   - AlbumView：删除单集左滑「收藏」动作、favoriteIds 状态、
     toggleFavorite 与 loadAccountState 中的收藏成员扫描；
     TrackRowView 不再传 isFavorite；订阅按钮保留；
   - PlayerView：删除「···」菜单中的收藏项、isFavorite /
     favoriteCount 状态、favoriteMenuTitle 与 toggleFavorite；
     loadEngagement 只再取点赞计数；**点赞保留不动**；播放页其他
     逻辑与布局未动；
   - 服务层 XmlyExperience 的 favorites / isFavorite / setFavorite
     接口保留不动（UI 不再调用）；CommonViews 的
     TrackRowView.isFavorite 参数保留（默认 false，无调用方传值）。

待真机验证：

- [ ] 底栏只剩三 Tab、「我的」Tab 图标与标题正确，搜索 Tab 行为
      与之前一致；MiniPlayer accessory 不受 Tab 增减影响。
- [ ] 首页打开直接是推荐流、无任何频道入口；下拉刷新与分区/
      榜单标渲染正常。
- [ ] 「我的」三段（订阅/历史/关注的主播）数据与分页正常；关注
      分段点行进主播页；未登录引导文案为「我的」口径。
- [ ] 专辑页左滑只剩「评论」、播放页「···」菜单只剩点赞（计数与
      回滚正常），全 App 无收藏入口残留。

已知遗留（未在本批处理）：PlayerView 空状态文案仍写「从首页、
发现或书架选一集开始听。」，其中的「发现」「书架」已不存在——
本批对 PlayerView 仅解禁删收藏，未顺手改文案，待后续批次或用户
确认后修正。

## 当前进度（第九批：专辑页 MeloX 式重做，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（单遍
> 扫描器，正确处理字符串插值与注释），**未编译验证**；真编译以
> CI 结果为准。本批未用任何真实账号凭据做测试。

专辑页（AlbumView）按 Apple Music / MeloX 专辑页语言重做，只换
布局与视觉，功能逻辑零改动：

1. **氛围背景**：专辑封面取色铺满全页、白字体系。取色复用播放页
   的 `CoverColorExtractor`（同一实现、同一静态缓存）——它按
   track id 取 `coverUrl`，故专辑封面经一个轻量 Track 壳喂入
   （id = 专辑 id）。渐变组合与播放页 `AmbientBackground` 同参数：
   该视图是 PlayerView.swift 的 file-private 类型、且本批约束
   PlayerView 零改动，故约 10 行渐变在 AlbumView 内以
   `AlbumAmbientBackground` 镜像，**取色实现只有一份**。列表
   `.scrollContentBackground(.hidden)` + 行背景透明 + 局部强制
   dark 配色，加载/错误态同样落在氛围背景上。
2. **顶部**：导航栏去掉行内标题（专辑名只在头部居中出现）；
   系统返回钮保留——iOS 26 下它本身就是玻璃圆钮，配合
   `toolbarColorScheme(.dark)` 在深色背景上可读，属任务书允许的
   「toolbar 改造、稳妥优先」路径，未隐藏默认返回另造按钮。
   右上单个工具栏项内并排 ShareLink + 「···」菜单（iOS 26 玻璃
   胶囊组形态）：分享文案为「专辑名 + https://www.ximalaya.com/
   album/<id>」（代码库此前无分享链接惯例，按任务书给定式拼）；
   「···」菜单收纳订阅/取消订阅、评价、正序/倒序切换。工具栏
   下方是专辑内搜索胶囊条（放大镜 +「在专辑中搜索」），点击走
   既有 AlbumSearchView 流程。
3. **头部**：大封面居中（屏宽 58%、上限 300，圆角随 CoverImage
   既有规则，大阴影）；专辑名居中粗白（两行）；主播名居中半透，
   anchorUid 存在时可点进 AnchorView（沿用既有条件）；元信息行
   居中：`共 N 集 · 播放 X`——播放量按 upstream catalogue_page
   的口径取：登录态总览（albumOverview）`playTimes` 优先、专辑
   payload 白名单 raw 的 `play` 回退，两者都没有就不显示，绝不
   编造。总览接口需登录且为签名请求，失败静默（try?）。
4. **按钮行三件套**：左玻璃圆钮 = 正序/倒序切换（箭头图标随
   当前状态）；中间白色大胶囊 = 播放——有云端续播点时文案
   「继续收听」、点击走既有 resumeFromCloud，下方说明行注明
   「第 X 集（已加载目录中的序号，找不到不写）· 集标题 · 上次
   听到 M:SS」；无续播点时文案「播放」、从当前排序第一集起播
   （即原「播放全集」语义）。右玻璃圆钮 = 订阅切换（bookmark /
   bookmark.fill，状态回读沿用 loadAccountState；未登录点按给
   「登录后可订阅」提示，状态未回读时半透明占位保持三件套
   对称）。**原独立「继续收听」横幅行取消**，信息并入按钮；
   原控制区的「评价」按钮取消，入口只在「···」菜单。
5. **简介**：按钮行下方半透白正文；长简介（>80 字）默认折叠
   4 行、带「展开/收起」，短简介直显全文；intro 为空整段不显示。
6. **目录列表**：自定义行 = 小封面（单集封面，模型层已回退专辑
   封面）+ 序号（当前排序下的序号）+ 标题 + 次行「时长 ·
   VIP/付费标」——VIP 按 upstream 口径取 track raw 的 vipType
   ∈ {1,2}，否则 isPaid 时显示「付费」。当前播放集标题 accent
   高亮 + 封面波形标（与 TrackRowView 既有视觉一致）；云端续播
   集保留进度条；点击播放、左滑「评论」、上拉分页、行分隔线
   淡白，均沿用既有状态机。列表区不再有评价按钮。
7. **功能保留自检**：目录分页（200/页 + 稀疏页补齐在服务层）、
   正倒序（圆钮与菜单双入口）、订阅回读与切换、单集左滑评论、
   专辑评价（菜单）、专辑内搜索（胶囊条）、云端续播定位
   （locateTrack 组队列 + seek，失败降级单集）、队列跨页补全
   （AlbumQueuePager + queueExtender）——逐项对照旧实现保留。
   PlayerView / PlayerEngine / 服务层零改动；未引入新依赖。

**待真机验证清单**（新增，专辑页重做部分）：

- [ ] 取色观感：深/浅/高饱和封面下氛围背景与白字可读性；封面
      取色完成前后的底色变化是否突兀；无封面专辑回退深灰。
- [ ] 续播按钮：有云端续播点时中间按钮显示「继续收听」、说明
      行的集序号/标题/上次位置正确，点击定位与 seek 准确；无
      续播点时显示「播放」并从第一集起播。
- [ ] 分享链接可用性：系统分享面板可打开，分享出的
      ximalaya.com/album/<id> 链接能打开网页版对应专辑页。
- [ ] 工具栏形态：分享与「···」在真机上是否呈同一玻璃胶囊组
      （若渲染成两个独立圆钮，功能不受影响，仅观感差异）；菜单
      内订阅/评价/排序三项齐全可用；系统返回钮在深色背景上
      清晰可读、侧滑返回不受影响。
- [ ] 三件套圆钮：排序切换图标与实际顺序一致；订阅圆钮在状态
      回读前后的透明度/图标变化不闪烁；长专辑名两行居中不溢出。
- [ ] 简介折叠：长简介默认 4 行 + 展开/收起动画正常；短简介
      无多余按钮；播放量在登录/匿名两种状态下的显示口径（登录
      优先总览 playTimes、匿名仅当 payload 带 play 才有）。

## 当前进度（第十批：播放 Live Activity（灵动岛 + 锁屏实时活动），2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检、
> project.yml 过了 YAML 语法校验，**未编译验证**；真编译以 CI
> 结果为准。本批未用任何真实账号凭据做测试。**预期内风险点**：
> 新增 Widget 扩展 target 是本批最大的不确定项——XcodeGen 的
> app-extension / info 生成、扩展嵌入与 CI 无签名打包链路此前从
> 未在本工程跑过，CI 首跑若在扩展配置处报错，按报错修
> project.yml 即可，App 本体代码不受影响。

此前只有 MPNowPlayingInfoCenter 系统媒体控制：点灵动岛只能展开
系统播放控制，进不了 App。本批加 ActivityKit 实时活动：

1. **共享属性**（`Sources/PlaybackActivityAttributes.swift`）：app
   与扩展双 target 编译。ContentState = 标题 / 主播 / isPlaying /
   position / duration / updatedAt / qualityLabel；静态属性 =
   专辑名 + 封面 URL（字符串）。进度模型选**快照 + 视图层自走**：
   state 只存 updatedAt 时刻的位置，扩展内播放中用
   timerInterval 进度条（start = updatedAt − position、end =
   start + duration）自动走字，暂停用静态条——App 侧只在切集与
   播放/暂停变化时 update，绝不逐秒推送。
2. **Widget 扩展**（`Widgets/`，bundle id
   `com.karliang.xmgo.activity`）：`XMGOActivityWidget.swift` 为
   @main WidgetBundle（只含实时活动，无桌面小组件）；
   `PlaybackLiveActivity.swift` 为 ActivityConfiguration——锁屏
   横幅（封面 + 标题/主播/专辑 + 播放态图标 + 进度条），灵动岛
   expanded（leading 封面 / trailing 音质胶囊或播放态 / center
   标题+主播 / bottom 进度 + 专辑名 + 播放状态）、compact
   （封面 + 波形/暂停标）、minimal（封面）。封面用 AsyncImage 直
   拉 URL（扩展进不了 App 的图片缓存），失败回退波形占位。全区
   域 `.widgetURL(xmgo://player)`，点任意处进 App 打开播放页。
3. **工程配置**（project.yml）：新增 `XMGOActivityWidget`
   target（type: app-extension，Info 由 XcodeGen 按 properties
   生成、含 NSExtensionPointIdentifier =
   com.apple.widgetkit-extension）；XMGO app target 加
   `dependencies: - target: XMGOActivityWidget, embed: true`，
   扩展随 .app/PlugIns 自动打包，**workflow 未改**。App 的 Info
   改为 XcodeGen `info:` 显式生成（原 INFOPLIST_KEY_* 无法表达
   CFBundleURLTypes）：旧键全量平移（显示名 / 场景清单 / 方向 /
   UIBackgroundModes=audio 等），新增 `NSSupportsLiveActivities:
   true` 与 `xmgo` URL scheme；app 与扩展两 target 均显式
   GENERATE_INFOPLIST_FILE: NO 走文件 plist。
4. **App 侧管理**（`Sources/PlaybackActivity.swift`）：
   `PlaybackActivityController.shared`，PlayerEngine 只加一行钩子
   ——apply（新集载入完成 → 新集 request / 同集 update）、play、
   pause、fireSleep（定时关闭暂停）→ sync；stop、队列播完
   （concludeAtQueueEnd）→ end。切集换 activity（专辑/封面是静态
   属性）；end 用 dismissalPolicy .after(30s)（卡片多留 30 秒，
   期间新播放立即顶替）；进程重启后首个 sync 先清掉上个进程的
   残留 activity；带 generation 令牌防乱序 Task 覆盖新状态；
   playing 且时长已知时设 staleDate = 预计播完 + 60s。
   ActivityAuthorizationInfo 未启用或请求失败一律静默，播放与
   锁屏系统控制不受影响。App 退后台不结束 activity。NowPlaying
   .swift 零改动，PlayerEngine 除六处一行钩子外逻辑零改动。
5. **深链**：XMGOApp 加 `.onOpenURL`——`xmgo://player` 到达时发
   `Notification.Name.xmgoOpenPlayer` 通知；RootTabView 用
   onReceive 订阅，复用既有 `showPlayer` 状态拉起播放页 sheet
   （与点 MiniPlayer 同一条路；无当前曲目时不弹）。

**待真机验证清单**（新增，Live Activity 部分）：

- [ ] 灵动岛：播放后岛上出现 compact 态（封面 + 波形）；长按
      展开为 expanded 态（封面/音质胶囊/标题主播/进度条齐全，
      进度自行走字与实际播放对齐）；**点岛任意区域进 App 并
      拉起播放页**（本批核心目标）；暂停后岛上状态变暂停标、
      进度停住。
- [ ] 锁屏横幅：卡片出现且封面加载成功（AsyncImage 直拉），
      标题/主播/专辑/进度正确；点卡片同样进 App 拉起播放页。
- [ ] 生命周期：切集后卡片换成新集（封面/专辑随之更新）；队列
      播完 / 手动 stop 后卡片约 30 秒内消失；杀 App 重开不残留
      旧卡片；退后台继续播放时卡片不消失。
- [ ] **LcSign 自签可用性**：签名店证书重签后实时活动能否正常
      request（描述文件是否影响 Live Activities 授权 /
      areActivitiesEnabled 是否为 true）——若被禁，表现为播放一
      切正常但岛上/锁屏无卡片（App 侧静默设计），需真机确认；
      同时确认系统设置 → XMGO → 实时活动开关存在且已开。
- [ ] 深链边界：App 被杀时点卡片冷启动，是否也能拉起播放页
      （onOpenURL 时序）；无当前曲目时点卡片不弹空播放页。
- [ ] Info 平移回归：改走显式 Info.plist 后，图标、显示名、
      后台音频（UIBackgroundModes 由 CI PlistBuddy 步骤复核）、
      竖屏锁定与既往版本一致，无启动异常。

## 当前进度（第十一批：播放页细节六条 + 启动页，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。本批未用
> 任何真实账号凭据做测试（音质查证用的是匿名免费集，见第 4 条）。

用户逐条确认的播放页细节定案，逐条落实：

1. **播放页全屏铺满**：RootTabView 的呈现由 `.sheet` 改为
   `.fullScreenCover`（MiniPlayer 点击与灵动岛深链两条打开路径共用
   同一 `showPlayer` 状态，一并生效），氛围背景铺到屏幕边缘；删
   左上角 chevron 关闭钮（连同工具栏一并去掉）。关闭靠下拉手势：
   `DragGesture` 只挂在封面与队列头部区域（竖直方向占优才计入，
   与进度条 scrub、队列列表滚动互不抢），整个内容随手指下移，
   过 110pt 阈值 dismiss、否则弹簧回弹；顶部 grabber 小横条保留
   作提示。
2. **文稿下线 + 去掉 15 秒快进快退**：播放页文稿切换钮与文稿页
   整段删除，`Sources/XmlyManuscript.swift` 文件删除，
   AppServices.manuscript() 访问器删除（第七批的文稿功能就此下
   线）。快进/快退：删播放页两个旋转箭头钮与引擎的
   skipForward/skipBackward；NowPlaying 注销 skipForward/
   skipBackward 远程命令（显式 isEnabled=false），锁屏只剩播放/
   暂停/上一集/下一集/seek/倍速；PlaybackSettings 的
   seekForwardSeconds/seekBackwardSeconds 字段与账号页设置表单的
   步长一节一并清除。控制行只剩上一集/播放暂停/下一集三键居中。
3. **底部图标行三件套**：顺序固定 评论（左）/ AirPlay（中）/
   队列（右），统一裸图标（白色 glyph、19pt medium、无圆圈底，
   44pt 点击区）。唯一例外是队列激活态（第 6 条）的白色实心圆。
   标题行「···」菜单钮保持玻璃圆钮不动。
4. **音质胶囊做成真切换（条件项，先验后做）**。查证结论：**接口
   返回多档**。证据：① upstream 原版 `_resolveOnce` 的候选收集
   本就是多档——playUrl64（mp3_64)/playUrl32（mp3_32）直链 +
   登录态才读的加密 playUrlList（按 `_qualities =
   [m4a_128, m4a_64, mp3_64, mp3_32, m4a_24]` 过滤），原版
   resolve 本带 requestedQuality 参数；② 匿名探针实测（免费专辑
   71762301 首集 577684673 的 `/mobile/track` 响应）：playUrl64
   与 playUrl32 是两条不同的真实直链（64k/32k 两档），playUrlList
   匿名为 null——该字段只在登录态 baseInfo 响应里出现（含
   m4a_128 等更高档）。实现：PlaybackSettings 新增
   `preferredQuality`（持久化，nil=自动）；引擎每次 resolve 带上
   偏好（偏好档不存在时 resolve 既有逻辑自动回退最佳档，徽标显
   示实际档）；XmlyClient 新增 `availableQualities(trackId:)`
   （与 resolve 同口径提取候选档名，不含付费接口兜底档）；胶囊
   改为按钮，点开 QualityPanel 列「自动 + 本集实际可用档位」，
   选中即持久化并按偏好从当前进度重新 resolve 续播
   （manualReplay 起播，不重跑片头跳过/续播点规则），切集沿用
   偏好。**该位置不再显示定时倒计时胶囊**（用户明确不要），定
   时状态只在「···」菜单的定时项（进行中）体现。
5. **播放模式全删 + 点赞去掉**：删「···」菜单的循环模式组；
   PlayerEngine 固定顺序播放（播完自动下一集、跨页补全、队尾停
   止），删除 advanceOrder、PlaybackShuffle（类本体一并删）、
   PlaybackSettings.loopMode 与 autoNext 字段、账号页「播放方
   式」一节；autoNext 语义并入固定行为。删播放页点赞（菜单项、
   isLiked/likeCount、loadEngagement、toggleLiked 全删，不再调
   trackCounts)；服务层 XmlyExperience.setLiked 保留不动，评论
   区内部的评论点赞未动。删后「···」菜单只剩：跳过片头片尾 /
   定时关闭 / 倍速。
6. **队列改 MeloX 式原地变形**：删 QueuePanel 弹层；改为
   PlayerView 内部状态——点队列钮后，大封面经
   matchedGeometryEffect 缩到左上角 60pt 小封面，标题/主播移到
   其右侧（紧凑版式）、右侧保留「···」钮，下方浮现队列列表
   （opacity + 上移过渡，弹簧 response 0.45），进度条/控制行/
   音量行/底部图标行保持原位，队列钮变白色实心圆激活态；再点
   队列钮反向变回。列表：分区标题「播放队列（N)」；行 = 小封
   面 + 集标题 + 主播名，右侧当前集波形标（播放中动效）、其他
   集时长；打开自动滚到当前集、切集跟随滚动；点行跳播且队列保
   持打开。**用户追加修正**：新队列行不挂左滑删集、不做拖拽把
   手——行只做点播跳播；引擎的 removeFromQueue 能力保留，只不
   在此 UI 暴露。
7. **启动页**：素材 SplashCat.imageset（1320×2868 猫图）+
   SplashOrange.colorset（#EA552D）已在工程内。XMGOApp 用 App
   级 @State 在 RootTabView 之上盖 ZStack overlay：橙色打底 +
   猫图 scaledToFill 铺满忽略安全区，停留 1.0 秒后 0.35s 淡出
   移除；只在进程冷启动出现（无 scenePhase 参与，后台切回不重
   现）；overlay 设 allowsHitTesting(false）不拦截下层，首页在
   底下照常加载，深链逻辑不经 overlay。系统启动屏打底：
   project.yml 的 app Info properties 新增 `UILaunchScreen:
   {UIColorName: SplashOrange}`（XcodeGen 嵌套字典表达，YAML 已
   校验），避免应用内启动页出现前闪白/闪黑。

改动文件：PlayerView.swift（重构）、PlayerEngine.swift、
PlaybackSettings.swift、NowPlaying.swift、XmlyClient.swift（新增
availableQualities)、AccountView.swift（设置表单删两节）、
AppServices.swift、RootTabView.swift、XMGOApp.swift、project.yml;
删除：Sources/XmlyManuscript.swift、PlayerView 内的 QueuePanel。

**待真机验证清单**（新增，第十一批）：

- [ ] 全屏下滑关闭手势：封面/队列头部下拉跟手、过阈值关闭、
      未过阈值回弹；与进度条拖动、队列列表滚动不冲突；深链从灵
      动岛拉起的也是全屏页。
- [ ] 队列变形动画手感：封面缩放位移平滑（matchedGeometry 无
      跳帧/闪烁）、列表淡入上移与控制区不动的层次感；队列打开时
      自动定位当前集、切集跟随滚动；点行跳播后队列保持打开。
- [ ] 音质切换续播对齐：登录态打开音质面板，档位列表与该集实
      际提供的档一致（付费集应出现 m4a_128 等高档）；切换后从当
      前进度续播、无明显跳变；所选档不存在的集自动回退最佳档且
      徽标显示实际档；重启 App 后偏好仍在。
- [ ] 锁屏控制只剩播放/暂停/上一集/下一集（无快进快退钮）；
      耳机线控同理。
- [ ] 启动页：冷启动停留约 1 秒的观感、淡出与首页的衔接是否顺
      滑；系统启动屏橙色打底生效（猫图出现前不见白/黑闪）；从
      后台切回不重现启动页。
- [ ] 回归项：固定顺序播放——播完自动下一集、长专辑跨页补
      全、队尾停在「已听到最新一集」；「···」菜单只剩三项；旧
      版本持久化的设置 JSON（含已删字段）读入不崩。

## 当前进度（第十二批：0.3.1 修复批——音量行对齐 + 移除 Live Activity，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。本批未用
> 任何真实账号凭据做测试。

0.3.0 真机反馈后的两项修复：

1. **音量行对齐 MeloX**（PlayerView）：此前音量行两个喇叭图标用
   `.caption` 字号、行高不固定，MPVolumeView 的 frame 由 SwiftUI
   独立测算，图标与滑杆不在同一中线（图标偏低）。改为严格居中
   一行：整行与每个子项同为固定 30pt 高、HStack
   `alignment: .center`——左 `speaker.fill` 14pt、右
   `speaker.wave.3.fill` 18pt（图标带固定宽高 frame），颜色改
   半透白 `white.opacity(0.55)`，与 MeloX 一致；滑杆本体仍是
   MPVolumeView 原生呈现（大白胶囊滑块 + 细轨道）。AirPlay 不在
   此行（仍在底部图标行中位，第十一批定案不动）。
2. **移除 Live Activity，灵动岛改走系统 Now Playing**：第十批的
   自有 Live Activity 在真机上与系统 Now Playing **双份并存**——
   回桌面后主岛是系统 Now Playing（App 图标 + 波形，正常），
   自有活动被挤成右侧一个独立小圆（封面），呈分裂显示。MeloX
   没有自有实时活动、灵动岛完全走系统呈现且正常，故本批整体
   拆除自有实现，灵动岛与锁屏统一由 MPNowPlayingInfoCenter 呈现
   （NowPlaying.swift 本来就正常，零改动）。拆除清单：
   - project.yml：删 `XMGOActivityWidget` target、app target 对
     它的 dependencies、app Info 的 `NSSupportsLiveActivities`；
     工程回到单 target。MARKETING_VERSION（0.3.1）与版本键绑定
     （`$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`）
     未动；
   - 删 `Widgets/` 整目录、`Sources/PlaybackActivity.swift`、
     `Sources/PlaybackActivityAttributes.swift`；
   - PlayerEngine：删全部 6 处 `PlaybackActivityController` 钩子
     （stop 的 end、play/pause/fireSleep 的 sync、apply 的 sync
     及其注释、concludeAtQueueEnd 的 end），引擎其余逻辑零改动；
   - 深链 `xmgo://player` 与 onOpenURL 处理保留（无害，日后可
     用），XMGOApp / RootTabView 中仅改注释去掉 Live Activity
     措辞。全仓 grep 确认无 PlaybackActivity / ActivityKit /
   WidgetKit 代码残留（仅 project.yml 与两处注释保留一句历史
   说明）。

**待真机验证清单**（新增，第十二批）：

- [ ] 音量行：左右喇叭图标与滑杆轨道在同一水平中线（对照
      MeloX 截图）；拖动滑块调音量正常，行高无跳动。
- [ ] 灵动岛回归系统呈现：回桌面后岛内只有系统 Now Playing
      一套（左 App/封面 + 右波形），不再出现右侧独立小圆；锁屏
      为系统播放卡片，播停/上下集/进度拖动照常。
- [ ] 回归项：播放/暂停/切集/定时关闭/队尾停止行为与 0.3.0 一
      致（摘钩子未伤引擎）；冷启动启动页、队列变形、音质切换
      不受影响。

## 当前进度（第十三批：0.4.0 界面批——音质菜单 / 首页方块 / 账号页 / 间距标尺，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。本批未用
> 任何真实账号凭据做测试。

用户五条界面调整，逐条落实：

1. **音质菜单改原生菜单样式**（PlayerView）：删掉第十一批的自定义
   QualityPanel 弹层（视图本体、Panel.quality 呈现状态一并删除），
   音质胶囊本身改为 SwiftUI `Menu`——与标题行「···」同款原生弹出
   菜单。菜单内嵌 inline Picker：选项 = 自动（最佳可用）+ 本集实际
   可用档位（文案带码率，如「高品质 · 128k」），系统 checkmark 标
   当前偏好；选中即走第十一批既有切换路径（持久化
   preferredQuality + 按当前进度重新 resolve 续播，
   PlayerEngine.setPreferredQuality，引擎零改动）。胶囊外观保持
   （波形小图标 + 音质文案 + 玻璃胶囊）。档位列表的刷新时机从原
   面板的 .task 挪到 PlayerView 的 onAppear 与切集 onChange
   （refreshAvailableQualities，引擎既有接口）。
2. **首页改方块图展示**（HomeView，对照 MeloX 首页）：推荐流由
   全宽列表行改为「分区标题 + 横向滚动方块卡片行」：卡片 = 1:1
   方形封面（圆角 12）+ 标题（最多 2 行、固定高度保证同排对齐）
   + 副行 1 行（主播名优先，为空时回退 stats 的集数/播放/订阅，
   都没有则留空占位）。榜单分区同样用方块卡（分区头保留橙色
   「榜单」标），全页统一。旧 AlbumRowView 列表行渲染从首页删除
   （该组件本身保留，搜索/主播页仍在用）。保留：下拉刷新、整流
   一次加载现状（首页本来就没有分页）、右上角账号入口与登录
   sheet、点卡进专辑页。**没有**仿 MeloX 的「每日推荐/热歌榜」
   渐变大卡——推荐流里没有对应内容，不编造。
3. **账号页 MeloX 风格 + 头像核对**（AccountView）：先核对了服务
   层——任务书设想的 profile(uid:) **已存在**，即第三批的
   `XmlyClient.userProfile`，它就是 upstream `XmlyProfile.load`
   的逐条移植：GET mobile `/fmobile-user/homePage/ts-<毫秒>`、
   query {device: android, uid}、端点早已在白名单内；uid 正则
   `^[1-9][0-9]{0,19}$` 先验、request() 强制 ret=0、回显 uid 必须
   与请求一致才认；nickname 直读（trim 后非空才用）；头像按
   mobileMiddleLogo → mobileSmallLogo → mobileLargeLogo 顺序取，
   每条按上游规则校验（字符串、长度 ≤16384、无 ≤0x20 字符、
   `//` 开头补 https:、scheme 须 http/https、host 非空、无
   userinfo）。AccountStore.refreshProfile 已用凭据里的 uid 调它
   （load/commit 后自动刷新、进账号页 .task 再刷），**本批服务层
   零新增、零改动**，头像本来就能读到，缺的只是页面呈现。页面
   重做：浅灰底（systemGroupedBackground）+ 白色大圆角卡片
   （22pt）：① 资料卡——圆形头像 64（AsyncImage，失败/无资料回
   退 person.crop.circle.fill 占位）+ 昵称（title3 粗）+「UID
   <uid>」次行 + 会员状态小字（仍按既有保守口径：isVip 探测有
   值才显示结论、无值显示「会员状态待确认」，不编造），过期提示
   保留在卡内；② 设置分组——分组标题「设置」+ 白卡两行（刷新
   资料 / 播放设置，红图标 + 右箭头，播放设置仍跳既有
   PlaybackSettingsFormView，表单与绑定零改动）；③ 退出登录独
   立白卡（红图标 + 红字），点按走既有登出流程（logout +
   invalidateLibrary + dismiss，无新增确认步骤，与此前一致）。
   未登录态（理论上不可达，入口只在登录后出现）给同风格引导卡
   +「去登录」按钮开 LoginView。
4. **我的页删刷新钮**（LibraryView）：删右上角 toolbar 按钮
   （登录态是刷新、未登录是登录入口的那个复合按钮）。三段各自
   的下拉刷新保留；未登录引导里的「去登录」按钮保留，登录入口
   不丢。
5. **播放页间距统一**（PlayerView）：普通态与队列态共用一张间
   距标尺（PlayerView.Layout 常量），灵活留白只保留一处（普通
   态封面→标题之间的弹性 Spacer；队列态的弹性元素是列表本
   身）。标尺表（pt）：
   - grabber → 封面 / 队列头部：8（固定小值）
   - 封面 → 标题：弹性，min 24（唯一的灵活留白）
   - 标题区 → 进度条：24
   - 进度条内：滑杆 → 时间行 6（区内微距）
   - 时间行 → 控制行：16
   - 控制行 → 音量行：20
   - 音量行 → 底部图标行：20（固定，原为弹性 Spacer）
   - 底部图标行 → 屏幕底边：12
   - 队列头部 → 列表分区标题：16
   此前的不一致（封面下 22、进度上 20、控制上 12、音量上 16、
   底部弹性 10 等多套数值）全部收编；整页不再有多处弹性空白互
   相挤压，底部区按同一节奏落位。

改动文件：PlayerView.swift（音质 Menu + Layout 标尺，删
QualityPanel）、HomeView.swift（方块卡片重写）、AccountView
.swift（卡片化重做，PlaybackSettingsFormView 未动）、
LibraryView.swift（删 toolbar）。PlayerEngine / XmlyClient /
服务层零改动（第 3 条核对结论：profile 已存在）。

**待真机验证清单**（新增，第十三批）：

- [ ] 头像读取：登录后进账号页，圆形头像显示官方头像（而非占
      位图）、昵称与 UID 正确；换头像后刷新资料能更新；断网时
      回退占位不崩。会员状态仍为探测口径，若显示「待确认」需
      抓 homePage 响应定字段（老待办）。
- [ ] 首页方块横滑：各分区横滑流畅、卡片同排对齐（两行标题占
      位生效）、点卡进专辑页；榜单分区方块卡 + 橙色标正常；下
      拉刷新与登录态切换后重拉正常；封面缺失时占位图不塌高。
- [ ] 音质菜单：点胶囊弹出原生菜单（与「···」菜单观感一致）、
      当前偏好带 checkmark、档位与该集实际提供一致；切换后从
      当前进度续播；菜单里只有「自动」一档时（档位未拉到）不
      报错，切集后重新打开档位补齐。
- [ ] 间距观感：播放页各行距按标尺表均匀落位、无大块空白；小
      屏机型上弹性留白压缩到 min 24 后不溢出；队列态头部/列表/
      底部区与普通态节奏一致，变形动画不受间距调整影响。
- [ ] 回归项：我的页无右上按钮、三段下拉刷新照常；账号页退出
      登录流程与此前一致；播放设置表单各项绑定照常落盘。

## 下一批计划（第五批（下）：UI 主线接线，页面级）【已完成，见上】

数据层已就位（XmlyClient + Experience/Discovery/History +
PlayerEngine），本批把占位页逐个换成真实页面，服务实例由 App 层
统一构造并绑定 AccountStore（登录态变化时重建/失效缓存）：

1. **HomeView（首页）**：channels 横向频道条（玻璃胶囊）→ 选中频道
   home(pageId:tabId:) 分区列表（推荐流专辑卡片行 + 榜单分区样式
   区分 isRanking）；pageTab 频道内 Tab 切换；下拉刷新；点专辑卡
   跳 AlbumView；右上角账号入口保留（接已有 LoginView）。
   空/未登录态：匿名可看（home 不要求登录），不拦。
2. **DiscoveryView（发现）**：顶部 XmlyRanking.hot 全站热播榜横滑
   区；分类区二选一主线——PC 频道流（categoryGroups 分组 →
   categoryChannels 频道 → categoryInfo 维度筛选条
   （selectValue/pruneSelections 驱动）→ categoryAlbums 分页网格）
   为主，XmlyBrowse.categories/albums 作为「全部分类」兜底列表；
   上拉加载下一页（DiscoveryPageResult.hasMore 驱动）。
3. **SearchView（搜索）**：接已有 XmlyClient.search/searchAlbum
   （第二批已备），专辑/声音/主播分段结果，点声音直接播放、点
   专辑跳 AlbumView。
4. **AlbumView（专辑页）**：封面/标题/主播/简介摘要头 +
   album() 目录分页（200/页，升降序切换）+ 上拉续页；头部收藏
   （isFavorite 语义在声音级，专辑级用 isSubscribed +
   setSubscribed 订阅按钮）；每集行点播（把当前已加载列表交给
   PlayerEngine.play 并标明专辑上下文）、「播放全集」从第一集起
   播；**队列跨页补全**：播放器 next 越界时按 AlbumView 提供的
   页加载回调拉下一页目录（补第四批留的口子）；续播定位：进页时
   用 XmlyHistory.progress / locateTrack 把上次听到的一集高亮并
   滚到该行（云端进度，登录态才有）。
5. **LibraryView（书架）**：未登录显示登录引导（账号接口本地即
   拦）；登录后三分段——订阅（subscriptions 分页 + 未读数角标，
   点入 AlbumView）、收藏（favorites 分页，点播）、历史
   （XmlyHistory.list 分页，显示每集续播进度条，点播时从
   HistoryRecord.position 续播）；下拉刷新各自失效
   invalidateLibrary。
6. **PlayerView 补接**：打开专辑时经 SkipRecommendationProviding
   注入 XmlyExperience（recommendation 已就绪）；播放页声音的
   收藏按钮接 setFavorite/isFavorite + trackCounts 显示计数；
   ProgressSink 真实实现接 XmlyHistory.sync（started/progress/
   paused/finished 四事件节流上报），同时完成第四批播放器待验
   清单中依赖进度的项。
7. **AccountView（账号页）**：在现有 LoginView 基础上补订阅/收藏
   计数与登出后书架缓存清理（invalidateLibrary + 历史状态复位）。
8. 首次 CI 出包验证脚手架与前五批代码的编译（仍欠账，UI 批动工
   前先跑一次，避免错误累积）。
