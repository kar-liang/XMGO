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


## 历史批次

第一至十二批的完整记录已拆到 [HISTORY.md](HISTORY.md)。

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

## 当前进度（第十四批：0.4.1 修复批——六条真机反馈，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。本批未用
> 任何真实账号凭据做测试。

0.4.0 真机反馈六条，逐条落实：

1. **头像不显示**（昵称同响应能显示，说明 userProfile 拉取本身成
   功，坏在头像 URL 层）：喜马拉雅 CDN 的 mobileMiddleLogo 历史上
   常是 http 地址，iOS 默认拦截 http 图片，AsyncImage 永远失败、
   占位图常驻。修法两层：① XmlyClient.profileAvatar 改
   profileAvatars——校验规则照上游不变，但**全部候选统一升级
   https**（http:// 与 // 开头都转 https://），且不再只取第一
   个，middle/small/large 三个候选都带出来（AccountProfile 新增
   avatarCandidates，avatarUrl 保留为首候选的计算属性）；② 账
   号页头像换 AvatarImageView——按 middle → small → large 顺序逐
   个尝试解码，首个成功即显示，全失败回退占位。进页 .task 的
   refreshProfile 保持不变。
2. **首页只下拉刷新**：feed 状态（content/isLoading/errorText/
   channels）从 HomeView 的 @State 提升为 HomeFeedStore，挂在
   AppServices 上、进程级存活（切 Tab 时 HomeView 被拆建、.task
   重跑是此前每次回首页都刷新的原因）。loadIfNeeded() 在已有数
   据时直接 no-op，只有 .refreshable 下拉走 refresh() 强制重拉；
   进专辑返回、切 Tab 均不再刷新。唯一例外：账号 identity 变化
   （登录/登出）后首次出现会重拉一次——feed 是按账号个性化的，
   这与旧版 onChange(isLoggedIn) 的行为一致，不是切页刷新。
3. **灵动岛点击进不去 App**：查证 NowPlaying 自第一批起只写
   nowPlayingInfo 字典，**从未设置过**
   MPNowPlayingInfoCenter.playbackState——系统判定「当前正在播放
   的 App」与岛的点击路由正依赖这个状态，这是 MeloX 正常、咱们
   点不进去的最大嫌疑。本批在 NowPlayingController 内补齐：
   update() 按 isPlaying 同步 .playing/.paused，clear() 同步
   .stopped，info 字典补 MPNowPlayingInfoPropertyMediaType =
   audio。落点全在既有调用点上：引擎的播放/暂停/切集/队尾结束/
   会话恢复都汇入 updateNowPlaying()，stop() 走 clear()，**引擎
   零改动**，远程命令与信息字典其余逻辑不动。
4. **播放页封面与集名间距过大**：第十三批唯一的弹性留白在封面
   与标题之间，大屏上被拉得过开。本批把弹性留白移到 grabber 与
   封面之间（min 8），封面 → 标题改固定 28pt；其余标尺（标题→
   进度 24、时间→控制 16、控制→音量 20、音量→底部 20、底部→底
   边 12、队列头部→列表 16）不动，Layout 常量与注释已同步（原
   coverToTitleMin 更名 coverToTitle）。
5. **音质菜单只有「自动」**：根源是档位列表与实际播放不同源——
   availableQualities（第十一批）刻意跳过了付费接口兜底档，而付
   费集恰恰只有走付费接口才有候选（直链与 playUrlList 都不给），
   于是付费集的档位列表恒为空。本批同源化：resolve 的候选收集
   整段抽成 collectCandidates（直链 → 加密 playUrlList → 付费
   接口兜底，resolve 与 availableQualities 共用同一份代码）；
   resolve 每次把最终候选集按 trackId 缓存（resolvedQualities，
   preferCached 快路径也从 URL 缓存回填），availableQualities
   先读缓存、没有才走与 resolve 完全相同的请求路径现拉（含登
   录态签名 baseInfo 与付费兜底，preview/试听门与 resolve 一
   致）。视图侧再兜底：菜单档位 = 客户端列表 ∪ {当前实际在播的
   那一档}，拉取失败/竞态时至少有「自动 + 在播档」。引擎
   setPreferredQuality 语义不变；invalidate() 同步清档位缓存。
6. **音量行自绘滑杆**：MPVolumeView 内部布局抠不动，中线问题两
   轮没根治，本批换自绘 UISlider（SystemVolumeSlider）：
   UIGraphicsImageRenderer 生成轨道图（高 5、圆角，白色已播段 +
   白 30% 余段）与白色胶囊滑块图（44×26）；读系统音量走
   AVAudioSession.outputVolume + KVO 监听（硬件音量键变化自动
   跟随，拖动中不抢）；写系统音量走业界通行的隐藏 MPVolumeView
   内部 UISlider（1% alpha、铺满 bounds 垫在自绘滑杆下，布局与
   正常 MPVolumeView 一致）。旧 SystemVolumeView 包装删除；左右
   喇叭图标（14/18pt、white.opacity(0.55)）与滑杆同在 30pt 行内
   居中，中线由构造保证。AirPlay 仍在底部图标行，未动。

改动文件：XmlyClient.swift（profileAvatars、collectCandidates
抽取 + resolvedQualities 缓存、availableQualities 重写、
invalidate 配套）、AccountStore.swift（AccountProfile.
avatarCandidates）、AccountView.swift（AvatarImageView 候选链）、
AppServices.swift（homeFeed）、HomeView.swift（HomeFeedStore +
视图改读商店）、NowPlaying.swift（playbackState + MediaType）、
PlayerView.swift（Layout 标尺、qualityMenuTiers、SystemVolume-
Slider 自绘音量行）。PlayerEngine 零改动；MARKETING_VERSION
（0.4.1）未动；无新依赖。

**待真机验证清单**（新增，第十四批）：

- [ ] 头像：登录后进账号页，头像显示官方头像（而非占位）；若
      middle 尺寸的图挂了能自动落到 small/large；下拉刷新资料
      后头像可更新。
- [ ] 首页不刷新：首页加载完后切到「我的」/搜索再回来，内容不
      重拉、无转圈；下拉时才刷新；进专辑返回同样不刷新。登录/
      登出后首次回首页重拉一次属预期。
- [ ] 灵动岛点击：播放中回桌面，**轻点灵动岛能进 App**（本批核
      心验证项）；锁屏卡片点击同理。若仍进不去，playbackState
      嫌疑排除，需另查（下一嫌疑是自签描述文件/场景配置）。
- [ ] 播放页间距：封面与集名之间为固定一步、不再随屏高拉大；
      整页标尺节奏与第十三批一致，队列态不受影响。
- [ ] 音质菜单：付费会员集打开音质菜单，应列出实际可播档位
      （至少含当前在播档，如 m4a_64），不再只有「自动」；切换后
      按当前进度续播；免费集档位与此前一致。
- [ ] 音量行：喇叭图标与滑杆轨道同中线（对照 MeloX）；拖动滑
      杆系统音量跟随变化；按硬件音量键时滑杆位置自动跟随；滑
      块为白色胶囊、轨道已播段为白色。

## 当前进度（第十五批：0.4.2——播放页间距体系重排 + 首页账号入口头像，2026-12-09）

两件事：

1. **播放页间距体系重排**（PlayerView）：0.4.1 把唯一的弹性留白
   移到封面上方后，真机上顶部空出约四分之一屏、下半部各块却挤
   在一起且步距各不相同。本批把排法整个换掉：内容列就是六个块
   ——封面、标题区、进度条（含时间行）、播放控件、音量行、底部
   图标行（评论/AirPlay/队列）——块与块之间只用一个固定间距常
   量 `Layout.blockGap = 26`，全页唯一；第十三/十四批的
   topGap / coverToTitle / titleToProgress / timeToTransport /
   transportToVolume / volumeToBottom / bottomInset /
   headerToList 全部删除。剩余高度由列上下两个等权 `Spacer()`
   均分：grabber 固定在最上方（不计入），其下 Spacer 与底部行
   之下 Spacer 等权，即顶部留白 == 底部留白（原 `.padding
   (.bottom, 12)` 一并去掉）。块内部微距不动（进度滑杆→时间行
   6pt、标题→副行 4pt、状态行自带顶距等）。封面尺寸规则与播放
   1.0/暂停 0.86 缩放动画不变。队列态：列表仍是弹性高度（无
   Spacer），但 grabber→头部、头部→列表标题、列表→进度区及其
   以下各块间距同样用 blockGap。下拉关闭手势仍挂在 grabber、
   大封面、队列头部三处原视图上，布局结构未动其挂载点，无需迁
   移。功能、状态、手势、PlayerEngine 及其余文件零改动。
2. **首页右上角账号入口显示头像**（HomeView + AccountView）：
   头像在账号页已能显示，但首页入口仍是通用图标。本批：已登录
   且 profile 已拉到、且带头像候选时，入口渲染用户圆形头像
   （32pt，复用第十四批 AvatarImageView 的候选链——为此把
   AccountView 里该视图由 private 改为内部共享）；未登录、或
   已登录但资料未到/账号无头像时，保持原通用图标 Label。首页
   出现时若已登录且 profile 为空，单独触发一次
   `refreshProfile()`（其本身未登录即 no-op、失败静默）；该动
   作只动资料，**不连带刷新推荐 feed**——feed 的「只下拉刷新
   （或账号 identity 变化）」规则不变。登录成功后 AccountStore
   本就会自动刷资料，头像随 @Published 自动出现。

**待真机验证清单**（新增，第十五批）：

- [ ] 播放页间距：六个块之间步距肉眼一致（均为一步）；顶部留
      白与底部留白相等，不再头重脚轻；小屏/大屏机型上均不溢
      出、不挤压（Spacer 可压到 0）。
- [ ] 队列态：头部、列表标题、进度区之间同样是一步间距；打开/
      关闭队列的形变动画与下拉关闭手势与此前一致。
- [ ] 首页头像：登录后回首页，右上角入口显示自己的圆形头像；
      点它仍进账号页。未登录时仍是通用图标+「登录」；登出后回
      首页恢复通用图标。切 Tab 回首页不触发推荐刷新（与第十四
      批清单联动验）。

## 当前进度（第十六批：0.4.3——首页「正在播放」行，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检
> （剥离注释/字符串后代码层全平衡），**未编译验证**；真编译以
> CI 结果为准。本批未用任何真实账号凭据做测试。

首页顶部（推荐 feed 第一个分区之前）新增一行「正在播放」卡片，
只改 HomeView.swift，PlayerEngine 只读未动：

- **显示条件**：`engine.currentTrack != nil` 才渲染，与底部
  MiniPlayer 的 hasCurrentTrack 同一口径，两处永远不会对「有没
  有东西在播」给出不同答案；没选过集时整行不存在、不占位。
  引擎经 `@Environment(PlayerEngine.self)` 读（RootTabView 已在
  TabView 层注入），切集、播放/暂停、缓冲状态实时跟随
  （@Observable 自动刷新）。
- **内容**：以专辑为主体——方形封面 54pt（复用 PlayerView 的
  CoverImage，圆角 = 54 × 0.18 ≈ 10pt，与 MiniPlayer/全屏页同一
  封面来源 track.coverUrl）、主行专辑名（track.album，一行截
  断）、副行当前集标题（track.title，一行截断）；专辑名为空时
  回退：主行用集标题、副行用主播名。右侧播放/暂停钮只调
  `engine.togglePlayPause()`（缓冲时转 ProgressView，与
  MiniPlayer 同款），不跳页。
- **点行拉起播放页**：封面+文字区点按发既有通知
  `.xmgoOpenPlayer`（深链用的同一条），RootTabView 的 onReceive
  已把它汇入 showPlayer 全屏 cover 通路，HomeView 不需要也不
  能直接碰 RootTabView 的私有状态，本批未改 RootTabView。
- **与 feed 的关系**：该行是本地播放状态，插在 feed 内容的
  LazyVStack 首位（feed 未加载/加载失败时不出现，入口由底部
  MiniPlayer 兜底）；不触发 feed 加载、不受「只下拉刷新」规则
  影响，下拉刷新时它随本地状态原样保留。样式为系统背景上的普
  通行（左右 16pt 与分区标题对齐），无氛围色、无卡片底色。

**待真机验证清单**（新增，第十六批）：

- [ ] 正在播放行：随便播一集后回首页，顶部出现该行——封面、
      专辑名、当前集标题正确；切集后行内容跟着换；暂停/播放钮
      图标与实际状态一致、点它只切状态不跳页。
- [ ] 拉起播放页：点行的封面/文字区，全屏播放页拉起（与点底
      部 MiniPlayer 的效果一致）；点右侧钮不拉起。
- [ ] 消失条件：从未播过时首页无此行、不留空白。从播放页停止
      （stop，清队列）后行消失。注意：队尾自然播完时引擎不清队
      列（concludeAtQueueEnd 只置 .ended），行会与 MiniPlayer
      一致地保留最后一集（暂停态）——若想队尾播完也消失，需另
      议口径（行与 MiniPlayer 要不要分开）。
- [ ] 回归项：首页下拉刷新、只加载一次、方块卡横滑、右上角头
      像入口均与第十五批一致，不受本行影响。

## 当前进度（第十七批：0.4.3 待打包批——历史点播队列重建修复 + MiniPlayer 去蓝线，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。本批未用
> 任何真实账号凭据做测试，根因结论为代码路径级证据（见下）。

1. **历史点播队列只有一集（根因确诊）**（LibraryView.resume）：
   用户在「我的-历史」点播任意一集（如某专辑第 1282 章），能播，
   但队列里只有这一集，队列面板看不到整本、上下集跨页也没有；
   从专辑页续播则一切正常。根因 = **两套分页坐标系被混用**：
   - `locateTrack` 走 PC 端 `/simple-revision-for-pc/play/v1/show`，
     请求参数 `size=30`，返回的 hint.page / hint.indexInList /
     hint.pageSize 都是 **30 条/页**坐标系下的值；
   - `client.album(page:)` 走移动端目录接口，每页
     `xmlyAlbumPageSize = 200` 条。
   旧代码直接拿 hint.page 去请求目录的同号页、再用 hint.indexInList
   下标取集：以第 1282 集为例，hint.page = 43，而该专辑在 200/页下
   总共只有约 7~18 页，第 43 页请求直接被客户端分页校验判无效抛
   错 → 外层 catch 静默回退单集播放（集数本身是对的，所以用户听
   到的是正确的一集、只是队列里只有它）。Pager 的种子同样写的是
   30 坐标系的 nextPage/loadedCount，即使取页侥幸成功跨页补全也
   是错的。只有每本专辑的**前 30 集**因 hint.page 恒为 1、且目录
   第 1 页恰好从第 1 集开始而侥幸正确——这解释了为什么问题此前
   没被发现。对照组 AlbumView.resumeFromCloud 从不做坐标换算：它
   按目录自己的分页逐页加载、按 track ID 找集，所以专辑页续播
   一直正常。
   **修法**（与对照组等价）：hint 只取它的 `absoluteOffset`
   （模型里现成的全局偏移）推算目标集应落在目录的第几页
   （offset / 200 + 1）；从目录第 1 页起按目录自己的分页逐页加
   载累积（队列因此持有从第 1 集到目标页的整段，与专辑页续播的
   队列形状一致），按 track ID 定位起始下标；若偏移的排序假设
   不成立（没找到），继续往后翻页直到找到或整本翻完。找到后以
   累积列表起播，AlbumQueuePager 按目录坐标系播种
   （nextPage = 已加载页 + 1、loadedCount = 累积条数、
   total = 目录总数），向后跨页补全与专辑页点播完全一致。失败
   回退保留原样（定位失败仍单集播放、不报错），正常路径走通。
   引擎接口零新增，AlbumQueuePager 既有接法未动。
2. **MiniPlayer 去蓝线**（PlayerView）：删掉 MiniPlayerView 底部
   那条 accent 色进度线（overlay 胶囊条）及其专属
   progressFraction 辅助属性，整条不显示；封面/标题/播放暂停/
   下一集与点按拉起播放页的布局行为不变。全屏播放页自己的进度
   条是另一处同名属性，未动。

**待真机验证清单**（新增，第十七批）：

- [ ] 历史点播：第 30 集以后的一集（如第 1282 章）从「我的-
      历史」点播——队列面板能看到整本（至少从第 1 集到当前页
      的全部集数 + 向后翻页继续补），上一集/下一集在本页内与
      跨页边界都正常，续播进度 seek 到历史位置。
- [ ] 历史点播：第 1~30 集内的老用例不回归（此前侥幸正确的路
      径）；专辑页续播、专辑页点播的队列与跨页补全不回归。
- [ ] 定位失败回退：构造一本目录里找不到该集的情况（如已下架
      的集），仍应单集播出而不是报错或无反应。
- [ ] MiniPlayer：底部蓝线整条消失，胶囊其余元素（封面、标题、
      播放/暂停、下一集、点按拉起播放页）与此前一致。
- [ ] 存疑（老账）：locateTrack 的 sort 口径仍是「0 = 正序」的
      假设——本批修法用按 ID 查找兜底，排序假设即使错位也只会
      多翻几页、结果仍正确，但该假设本身未获活体验证（本地无
      真实账号）；若真机出现历史点播明显变慢（翻页过多），优先
      怀疑这一条。

## 当前进度（第十八批：待打包批续——倍速按专辑独立，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。

用户要求：倍速不要全局统一，每部有声书（专辑）独立记自己的倍速。
摸底发现落地成本比预想低：数据模型里专辑级覆盖
（AlbumPlaybackOverrides.speed）与 effective(albumId:) 的按专辑解析
早就存在，引擎 apply/切集时也一直走 currentSettings（按专辑解析）
刷新 effectiveSpeed——唯一还按全局写的是播放页倍速面板的写路径
（setSpeed 直接 updateGlobal）。本批只补写路径与语义文案：

1. **存储**（PlaybackSettingsStore）：新增 speed(forAlbum:) /
   setSpeed(_:forAlbum:)。按专辑值就存在既有的专辑覆盖 JSON 里
   （键 `xmgo.playback.albumOverrides.v1`，与片头片尾的专辑覆盖
   同一份），不新增存储键；查不到该专辑时回退全局 speed。全局
   speed 语义自此为「默认倍速」——老版本存下的那个全局值自动
   成为默认，**无需迁移**。
2. **引擎**（PlayerEngine.setSpeed）：改走
   settings.setSpeed(_:forAlbum: speedAlbumId)，只写当前专辑；
   即时生效（refreshEffectiveSpeed + 播放中同步 player.rate）与
   此前一致。取速时机不变：loadCurrent 与 restoreLastSession 都
   经 refreshEffectiveSpeed → currentSettings 按当前专辑解析——
   专辑内切集倍速不变、换专辑自动换成那本的值（没设过则用默认）。
   新增只读 speedAlbumId / hasAlbumSpeed 供面板区分「本专辑的值」
   与「继承的默认」。锁屏/远程改速走同一个 setSpeed，自动同语义。
3. **边缘情况**：当前曲目没有专辑上下文（队列无 sourceAlbumId
   且曲目无 albumId）时，面板改动落回全局默认，不丢弃、不崩。
4. **文案**：播放页倍速面板「常用倍速」段加 footer——有专辑时
   说明「倍速按专辑单独保存，只对本专辑生效」，且区分本专辑已
   设过 / 正在用默认两种状态；无专辑上下文时说明改的是默认。
   账号页播放设置里该行原本就叫「默认倍速」，补一句 caption：
   只对没单独设过倍速的专辑生效。片头片尾等其他设置未动（仍
   全局，用户只点了倍速）；倍速范围/步进沿用既有（面板预设与
   0.05 步进滑杆、设置页分段选项，底层钳制 0.5–3 不变）。

**待真机验证清单**（新增，第十八批）：

- [ ] 专辑 A 播放页把倍速改到 1.5×，切到专辑 B：B 按自己的倍速
      播（B 没设过则为默认倍速）；切回 A：仍是 1.5×。同一专辑内
      上一集/下一集倍速不跳变。
- [ ] 杀 App 重开、恢复上次会话：当前专辑的倍速仍在（持久化
      生效）；换一本没设过的专辑，显示与实际都是默认倍速。
- [ ] 账号页改「默认倍速」：只影响没单独设过的专辑，已设过的
      专辑（如上面的 A）仍播自己的 1.5×。
- [ ] 倍速面板 footer 文案与实际状态对得上（已设过 / 用默认 /
      无专辑上下文三种）。
- [ ] 锁屏远程改速后，该专辑的倍速被记住（与面板改速同语义）。

## 当前进度（第十九批：待打包批续——「我的」三段进程级商店，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。

用户反馈：「我的」的订阅 / 历史 / 关注的主播三段每次重进 App
（以及切 Tab 回来）都会重新加载一遍，转圈、列表闪。首页在第十四
批已用 HomeFeedStore 根治，本批把三段照同款模式提升为进程级
商店 LibraryStore（挂在 AppServices 上，与 homeFeed 并列）：

1. **商店结构**（LibraryView.swift 内定义，照 HomeFeedStore 的
   摆放惯例）：三段的条目、分页游标（页码 / hasMore / 历史 total）
   与共享的 isLoading / isPaging / errorText 全部收进商店。每段
   单独记一个 loadedIdentity——只有「已为当前账号加载过」才算
   已加载，与 HomeFeedStore 的 identity 规则一致：换账号后首次
   进入会重拉，旧数据在新数据到达前留在屏幕上（不闪空）。
2. **加载 / 刷新落点**：视图的 .task(id: 登录态)、onAppear、
   分段 onChange 全部汇入 ensureLoaded() → loadIfNeeded(当前段)：
   已加载直接 no-op，分段来回切不重拉已加载段；下拉刷新与错误
   重试走 refresh() 强制重拉第一页。分页 loadMore 迁入商店，
   语义逐条照旧（按各段稳定键去重追加、错误吞掉、单飞门）。
   转圈规则不变：只有该段为空时才 raise isLoading。订阅段实际
   拉取前仍调 invalidateLibrary()（与旧 reloadCurrent 一致）。
3. **历史段标脏**：HistoryProgressSink 的 report()（开始 / 进度 /
   暂停 / 结束四种事件的统一出口）在确认已登录后顺手
   services.library.markHistoryDirty()。LibraryView 每次出现时
   ensureLoaded() 末尾调 revalidateHistoryIfDirty()：脏且历史段
   已加载过 → 静默重拉第一页换数据——不转圈（段非空不 raise
   isLoading）、列表不闪；重拉成功即清脏。订阅 / 关注段不加脏
   逻辑，下拉即可。
4. **没动的东西**：第十七批的历史点播队列重建（resume 全文照
   搬）、订阅行已删的未读红点、未登录引导 / 空态 / 错误重试的
   呈现（改读商店状态）、statusText（续播失败提示）仍留在视图
   本地。

**待真机验证清单**（新增，第十九批）：

- [ ] 冷启动进「我的」：当前段加载一次；切到另两个段各加载
      一次；三段之间来回切不再转圈、不重拉。
- [ ] 杀 App 重进「我的」以外页面再回来：三段数据直接呈现，
      无整页加载转圈（冷启动后首次进「我的」加载一次属预期）。
- [ ] 在 App 内听完一段新内容后回「我的-历史」：顺序 / 进度
      已是最新，且出现时不转圈、列表不闪（静默换数据）。
- [ ] 三段各自下拉刷新仍可强制更新；翻页加载更多行为与此前
      一致（去重、无重复条目）。
- [ ] 退出登录再登录（同账号）：三段不无谓重拉；换另一个账号
      登录：三段重拉且不串号。

## 当前进度（第二十批：待打包批续——专辑页进程内缓存，2026-12-09）

> ⚠️ 本地无 Swift 编译器，本批 Swift 代码只做了括号平衡自检（全部
> 触碰文件通过），**未编译验证**；真编译以 CI 结果为准。

用户反馈：专辑页每次进入（含同一本专辑退出再进）都从零重拉专辑
详情与目录分页。审计结论（第十九批前）：根 Tab 页只剩这一处仍是
「数据存页面本地、一进就重拉」。本批照 HomeFeedStore / LibraryStore
的同款模式治它，但详情页语义与根 Tab 不同——不是「只加载一次」，
而是「快照秒开 + 后台静默校验」：

1. **快照与商店**（AlbumView.swift 定义、挂 AppServices.
   albumCache，与 homeFeed / library 并列）：`AlbumSnapshot` 按值
   存下专辑详情（Album）、已加载的目录条目（按当前排序的整段前
   缀）、总数、分页游标（page = 已加载到的页，hasMore 仍由
   tracks.count < total 推导）、排序方向、订阅状态、播放量
   （playCount）、以及快照所属的账号 identity。`AlbumCacheStore`
   为 @Observable 进程级商店，LRU 容量 5 本，读写都 touch 最近
   使用序，超容淘汰最久未用者。
2. **进入流程**（.task 改写）：视图状态为空且缓存命中 →
   applySnapshot 同步灌满状态渲染（不转圈、不闪空），随后
   silentRefresh 静默校验；未命中 → 走原 reload 全量加载，结果
   回填缓存；视图实例尚存活且已有内容时（.task 重跑）只做静默
   校验、绝不重置已加载分页。
3. **静默刷新的第一页一致性策略**：按快照的排序方向重拉目录第
   一页，逐个比对 track ID——第一页未变 → 已加载的整段目录（无
   论翻了几页）原样保留，只更新详情类字段（album payload、
   total、播放量，及经 loadAccountState 刷新的订阅状态与云端
   续播记录）；第一页变了（倒序新集插到最前、集被删、重排）→
   已加载集重置为新鲜第一页（排序方向保留，page 归位）。两种
   情况都不做任何程序化滚动，用户已滚动时不跳位；拉取失败静
   默，快照继续渲染。拉到空页而本地非空时按失败处理，不清空。
4. **回写点**：reload 成功、loadMore 每页成功、订阅切换成功后
   各 writeSnapshot 一次（以视图当前状态整表镜像）；行
   onAppear 单独走 updateAnchor 只写锚点字段，不整表重建。
5. **位置恢复**：锚点 = 行 onAppear 追踪的最近进入视野的集 id
   （与分页触发共用同一 onAppear）。命中缓存且锚点在快照内时，
   applySnapshot 武装 pendingRestoreTrackId；List 外包
   ScrollViewReader，onAppear 与 onChange 两路汇入同一个一次性
   restoreScrollIfNeeded——无动画 scrollTo(anchor: .top) 后立即
   解除武装，只滚一次，不与用户后续滚动打架。
6. **与云端续播的衔接**：cloudRecord **不进快照**——它仍由
   loadAccountState 在每次进入时（reload 与 silentRefresh 都调）
   现拉，续播按钮、说明行、集进度条一律以云端进度为准；缓存只
   加速目录与详情的呈现，盖不掉续播点。账号切换时快照的目录数
   据（公开数据）照常秒开，但 subscribed 只在 identity 一致时
   才采用，换号后先呈未知态、等静默刷新回填，防串号。
7. **没动的东西**：专辑内搜索、评价入口、单集左滑评论、排序切
   换与订阅切换的既有动作语义、AlbumQueuePager 与播放队列分页、
   resumeFromCloud 全文。

**待真机验证清单**（新增，第二十批）：

- [ ] 同一本专辑退出再进：目录与详情瞬间呈现（无转圈、无闪
      空），且自动滚回离开时看到的那一集附近，只滚一次、之后
      手指滚动不被抢。
- [ ] 进专辑前先在别处把该专辑的云端进度推进（或听一集）：
      再进该专辑，「继续收听」与集进度条以新的云端进度为准，
      不被缓存盖回旧值。
- [ ] 倒序专辑有新集更新后重进：第一页静默校验应发现变化、
      目录重置为含新集的第一页；正序专辑尾部上新时第一页不
      变、已加载的老分页不被冲掉（total 跟着变大、继续翻页能
      翻到新集）。
- [ ] 连进 6 本不同专辑：第 1 本被 LRU 淘汰，再进时走全量加
      载；最近 5 本仍是秒开。
- [ ] 换账号后进同一本专辑：目录秒开，但订阅钮不显示上一个
      账号的订阅态（先呈未知、静默刷新后回填本账号状态）。
- [ ] 回归项：专辑内搜索、评价、左滑评论、排序/订阅切换、
      下拉刷新、从专辑页起播与队列跨页补全均与此前一致。

## 第二十六批（0.5.5，已交付真机全验）：0.5.4 真机反馈三项 + 音量条 + 锁屏封面

## 第二十七批（0.5.7，已推送待构建）：0.5.6 真机反馈修复——播放图标退回 symbol 切换、MiniPlayer 随滚动收起、缓冲加载圈去掉（垫黑暂缓不动）

## 第二十八批（0.5.8，已推送待构建）：首页「推荐」单段条拿掉（Yuan 2026-12-10 15:45，0.5.6 顶栏带的灰条 + 白色「推荐」小胶囊，只有一个选项看着多余）。只删 HomeView 的 recommendationBar，标题与右上胶囊不动。0.5.7 Yuan 已自行装上（15:45）。

## 第二十九批（0.5.9，已交付 v0.5.9-93）：队列页标题改专辑名（Yuan 2026-12-10 16:17，圈图）。PlayerView.queueHeader 的「播放队列（N）」改成当前在播专辑名 + 集数，只显示专辑名，如「凡人修仙传之仙界篇 | 北冥有声倾情多播」，集数不要（Yuan 2026-12-10 16:17 同日追加）；专辑名取 Track.album（目录解码时由 album_title 或父专辑标题填入）；取不到时回退「播放队列」。只改 PlayerView.swift。

## 第三十批（0.5.9，已交付 v0.5.9-93）：首页加更多行（Yuan 2026-12-10 16:19）。首页接口默认流本身只有热播榜、精彩推荐两行（已核对原版，只处理 pageTab / rankingLists / feedStream / contentPool 四种模块，无漏掉的分区），更多行从别的接口拿：
- 频道合并（已做，本地未推）：HomeFeedStore.load() 默认频道先上屏，再顺序拉其余频道 home(pageId:)，分区逐个追加，标题加「频道名 · 分区名」前缀区分同名分区；单频道失败静默跳过；快照写合并后的完整内容。只改 HomeView.swift。
- 分类热门、更多榜单（已做，本地未推）：榜单 rankTabs/rankElements 已移植进 XmlyDiscovery.swift（模型在 Models.swift），新建 HomeExtraSections.swift 两个 helper——分类热门（browse.categories + albums sort 3 最多播放，前 5 个分类、一行一个分类名）、更多榜单（已移植的 XmlyRanking.hot()，一行一个分类热榜，最多 5 行，丢弃回退到全站榜的重复行）；rankTabs/rankElements 未用于首页行（上游首页榜单行本身就是 hot()，前者是发现页榜单浏览器用的，留待以后）。HomeFeedStore.load() 已接线：频道分区后追加两类行、按标题去重、快照写合并后的完整内容。 **构建修（2026-12-10 17:48）：0.5.9 第 3 次尝试 1 分 08 秒真编译失败，3 条错误全在 HomeExtraSections.swift（:23/:78/:79 调 services.browse()/ranking()），AppServices 是 @MainActor，普通 enum 调不了；修法：enum 加 @MainActor（只被已是 @MainActor 的 HomeFeedStore.load() 调用，行为不变）。前两次失败是 runner 容量不足，与代码无关。** **已交付（2026-12-10 18:21）：修后运行 #93 第 1 次尝试又因容量排队 15 分钟被取消，第 2 次尝试 18:09 重跑，18:21 成功，Release v0.5.9-93，IPA 已核验（0.5.9、「喜马 Lite」、com.karliang.xmgo、UIBackgroundModes 含 audio、无 PlugIns）并直接发聊天。Yuan 2026-12-10 19:45 真机确认三项全过：队列页标题专辑名、首页新增三类行、首页打开速度。**

## 第三十一批（0.6.0，已交付 v0.6.0-94）：设置页完善（Yuan 2026-12-10 19:52）。账号页分四组：外观 / 存储 / 账号 / 关于。构建一次成功（运行 #94，20:06 触发、约 20:18 完成），IPA 已核验（0.6.0、「喜马 Lite」、com.karliang.xmgo、UIBackgroundModes 含 audio、无 PlugIns）并直接发聊天。待真机验证：主题色切换、深色模式各页、缓存清理、账号切换（老账号自动迁移）、预加载切集速度。
- 主题色：新建 ThemeStore.swift，6 色（橙 #E9552D 默认、红 #E53935、蓝 #2E7CF6、绿 #1FA47A、紫 #7C5CFC、玫红 #E84393），存 UserDefaults（xmgo.themeColor.v1）；根视图 .tint 改读动态主题色，全仓不再引用静态 AccentColor 资源（启动图仍用自己的 SplashOrange）；设置行图标 .red 改跟主题色；「我的」页头像 1pt 圆框自动跟随。退出登录卡的红保留 destructive 语义红，未跟主题色。
- 深色模式：ThemeStore 三档（跟随系统 / 浅色 / 深色，xmgo.appearance.v1），根视图挂 .preferredColorScheme（系统档传 nil）。评论页 6 处白卡底改 secondarySystemGroupedBackground；其余写死白/黑都在播放页/专辑页深色氛围背景上，未动。深色下全 App 逐页效果待真机验证。
- 缓存清理：DiskCache / DiskImageCache 各加 totalSize() 与 clearAll()（图片缓存同时清内存 NSCache，只删各自目录文件）。账号页「存储」组两行（图片缓存 / 数据缓存），右端显示占用（ByteCountFormatter），点行弹确认框，清完重算显示 0 KB；大小页面出现时异步算。
- 账号切换：AccountStore 钥匙串改存账号列表（xmgo.accounts.v1，每项 uid + 昵称 + 凭据 JSON）+ 当前指针（xmgo.account.currentUid.v1）；load() 带一次性迁移，老单账号密钥折进列表后删旧 key。新增 switchAccount / removeAccount；commit 追加进列表（同 uid 覆盖）并切为当前账号；logout 只删当前账号，有剩余时自动切下一个，删空才回未登录态。切换账号 sheet（AccountSwitchSheet.swift）：列表打勾、点切换（换凭据 + 刷资料 + invalidateLibrary 重拉「我的」与历史）、添加账号（LoginView 加 forceLoginForm 参数，已登录态也显示短信登录表单）、左滑删除（删凭据 + 该账号个人磁盘快照，有确认框）。切号不碰播放器与播放队列；切号后旧账号个人快照按既有 refreshIfNeeded 行为删除。添加账号登录成功关 sheet：靠保存数增长或当前 UID 变化（重复登录已保存账号也能关）。
- 关于组：版本行读 Bundle 的 CFBundleShortVersionString + CFBundleVersion；许可证行进 LicenseView.swift（AGPL 简要说明 + 链到上游 LICENSE，因仓库根目录暂无 LICENSE 文件）；源码行 Link 到 https://github.com/kar-liang/XMGO。
- 退出登录二次确认：点卡先弹确认框，确认后走原流程；有剩余账号时留在账号页显示新当前账号，只有删空才 dismiss。
- 预加载下一集（Yuan 2026-12-10 19:57 追加）：播放设置加开关（xmgo.playback.preloadNext.v1，默认开）。当前集起播后后台 resolve 紧邻下一集并建好 AVPlayerItem（含 loadValuesAsynchronously 预热），只预取一集；切集时集 id + 音质一致则直接用预取 item 跳过 resolve，否则丢弃重解析；预取失败静默；切集/换队/停止/删队时丢弃。音质切换会丢弃音质不一致的预取 item。

## 第三十二批（0.6.1，已交付 v0.6.1-95）：0.6.0 两处真机反馈修复（Yuan 2026-12-10 22:19，附两张截图）。构建 #95 前 7 次尝试均因 runner 容量不足被取消，第 8 次 08:26 重跑、08:28 成功，IPA 已核验（0.6.1、「喜马 Lite」、com.karliang.xmgo、UIBackgroundModes 含 audio、无 PlugIns）并直接发聊天。Yuan 2026-12-11 09:15 真机确认两处都正常了。

- 深色模式在账号页不实时生效：.preferredColorScheme 只挂在 App 根视图上，账号页是 sheet，弹出来之后再改设置，sheet 不会跟着根视图变（截图里首页已变浅色、账号页仍深色）。修法：ThemeStore.swift 新增 .xmgoAppearance() 修饰符（读环境里的 ThemeStore、挂 .preferredColorScheme），AccountView 根 NavigationStack 上挂一份，sheet 自己带一份，改了立即生效。其他 sheet 打开时从 presenter 继承当时档位，不用动。
- 缓存清理确认框离点的行太远：三个 .confirmationDialog 原来都挂在整页 NavigationStack 上，iOS 26 的确认框按挂载视图锚定，落到了页面顶部。修法：三个确认框分别挪到触发它的按钮上（图片缓存行、数据缓存行、退出登录卡），弹出来贴着被点的行。退出登录的确认框同样处理。




- 5. 缓冲加载圈去掉（Yuan 2026-12-10 15:29）：PlayPauseMorphLabel 的外圈 ProgressView 转圈删掉，三处（MiniPlayer、播放页、首页正在播放行）只剩图标；缓冲时图标保持不动、无任何转圈提示。isBuffering/ringSize/ringTint 参数与三处调用点的多余实参一并清理。

Yuan 真机反馈（v0.5.6-89）：
- 1. 播放图标做坏了：自绘形变图标在播放态只剩一条斜杠「/」（播放页、MiniPlayer、首页正在播放行三处同坏）。修法：先查 PlayPauseMorphShape 的路径插值为何退化成单条斜线；若形变无法验明修好，退回 0.5.5 的 SF Symbol 切换（symbol replace + snappy 0.2），保留缓冲守卫与外圈转圈。 **已修（0.5.7 候选，本地未推）：算过插值——路径数学没错，p=1 时两边都是规整竖条；但真机截图逐像素量过，那条斜杠就是 p=0 三角形的下斜边、只有这一条边（斜率/角度/长度/粗细全对得上），填充全无。病根在动画 Shape 渲染层，最大嫌疑是 p=0 时右四边形退化成单点那个子路径把 CGPath 填充/描边搞坏了，本地验不明，按兜底退回 0.5.5 的 symbol 切换（play.fill ↔ pause.fill + replace.downUp + snappy 0.2），MorphingPlayPauseIcon 与 PlayPauseMorphShape 已删，缓冲守卫与外圈转圈保留。**
- 2. 垫黑没生效：先不管，影响不大，暂缓（保留 .presentationBackground(.clear) 原方案，不再追）。
- 3. 冷启动封面正常了 ✅。
- 4. 首页固定顶栏理解错了（Yuan 2026-12-10 15:23 纠正：之前描述错了，重录屏）：重点不是顶栏固定，而是 **MeloX 的 MiniPlayer 随滚动方向自动隐藏/出现——首页往下滑隐藏、往上滑回来，tab 栏一直留在原地**。新录屏 ~/workspace/user/media_library/video/30/307366d014a03071621e203bebce31c2123f01a596aff7c160ea44b30b36963a.mp4。修法：跟踪首页滚动方向，往下超阈值隐藏、往上出现，滑动 + 淡入淡出；fixedHeader 保持原样不动。 **已修（0.5.7 候选，本地未推）：逐帧确认往下滑时 MiniPlayer 收起、tab 栏缩成左下小胶囊（只剩首页图标），往上滑两者一起回来。MeloX 源码确认机制就是系统修饰符 `.tabBarMinimizeBehavior(.onScrollDown)`（iOS 26），无自定义滚动跟踪；修法：RootTabView 的 TabView 后加一行该修饰符，全 tab 通用。fixedHeader 未动。**

- 4. MeloX 首页滚动动画能不能做（Yuan 2026-12-10 14:40，附 MeloX 首页上下滑录屏）。录屏内容：首页上下滑动，顶部「首页」大标题 + 推荐/音乐/播客切换 + 右上胶囊（声波/头像）固定不动，内容（每日推荐/热歌榜大卡、各横滑卡片行）在下面滑动，底部 tab 栏与 MiniPlayer 半透明悬浮、内容从下面透过。现状：我方首页用 NavigationStack 大标题，滚动时会折叠收起，没有顶部切换栏，「正在播放」行随内容一起滚走。能做：把顶部做成固定 header（标题 + 切换栏 + 右上胶囊放在 ScrollView 外面不动），内容在 ScrollView 里滑，底部沿用现有悬浮 tab 栏 + MiniPlayer。Yuan 2026-12-10 14:42 确认加进 0.5.6，编版后他看效果。

- 3. 封面磁盘缓存没做好，首次进入 App 封面仍需重新加载（Yuan 2026-12-10 14:37，附录屏）。录屏：冷启动进首页，数据（标题/列表）是秒显的，但封面图要一张张从网上重新拉，逐个弹出。现状：0.5.4 的 DiskCache 只缓存了 JSON 数据（首页推荐流、我的订阅/历史/关注主播、专辑快照），封面图本身没落盘；全 App 封面都用系统 AsyncImage(url:) 直接拉（HomeView、PlayerView 播放页与 MiniPlayer、AccountView 头像等），冷启动后 URLSession 的内存缓存是空的，每张封面都要重新下载。修法：加一层封面图磁盘缓存（图片数据按 URL 存 Caches，内存一层 + 磁盘一层），封面视图先读缓存、没有再下载并写盘；与 0.5.4 的 JSON 快照是两层，互不替代。注意：不要动 0.5.4 的 JSON 快照逻辑；不要改封面 URL 的选取规则。 **已修（0.5.6 候选，本地未推）：新增 Sources/DiskImageCache.swift（Caches/xmgo-image-cache/，URL SHA-256 作文件名，内存 NSCache 200 张/80MB + 磁盘总量封顶 200MB、单文件 30 天过期、最久未用清理）与 CachedImage 视图；9 处图片调用点全收进缓存（CoverImage 共享组件、首页推荐卡、播放页大封面、头像三候选兜底链、底栏头像、锁屏封面、氛围取色、评论徽章、主播横幅），DiskCache.swift 的 JSON 读写一字未动，全 App 不再有直接的 AsyncImage 封面调用。**

- 2. 进入播放页铺满屏幕前约 1 秒，上下屏幕边缘有白色空隙未填充（Yuan 2026-12-10 14:34，附录屏）。录屏：0.00s 首页；1.07s 播放页正在放大过渡中，中间内容已是深色，但顶部状态栏附近与底部 tab 栏附近露出首页的白色底；2.17s 铺满后全屏深色正常。现状：播放页用 fullScreenCover + .presentationBackground(.clear) + .presentationContentInteraction(.resizes) + .navigationTransition(.zoom)，MiniPlayer 封面挂 matchedTransitionSource。疑点：zoom 过渡中被呈现视图的帧小于屏幕、背景又是透明，上下边缘透出首页白色底；且源矩形（MiniPlayer 封面）与全屏高宽比不同，左右先填满、上下最后才填满，所以空隙只在上下。修法：对照 MeloX 的呈现方式，让过渡期间上下边缘不再透白（例如过渡期间背后垫深色、或背景从过渡开始就铺满），同时不要破坏下拉关闭时透出首页的效果、不要改 zoom 过渡本身的手感。 **已修（0.5.6 候选，本地未推）：逐帧确认白空隙是 zoom 过渡中帧小于屏幕、.presentationBackground(.clear) 透出首页白底（最严重一帧卡片只占 y≈550–1330，上下全露），白空隙明显可见约 0.1s，zoom 本身约 0.3s。MeloX 没有这个问题是因它首页本身深色。修法：RootTabView 新增 playerBackdropDark，打开时 .presentationBackground 立刻变黑、600ms 后翻回透明（zoom 早已铺满，翻回不可见；下拉关闭时仍透出首页）；关闭时立刻清回透明，快速重开先取消旧任务。已知窄口子：打开后 600ms 内就手指向下拖关闭，那次周围是黑色而非首页。 Yuan 2026-12-10 14:41：编版后他看效果，垫黑不好看就回退（保留 .presentationBackground(.clear) 原方案）。**

- 1. 第一次点开始播放，播放图标的动画要优化（Yuan 2026-12-10 14:26，附录屏）。录屏：0.00s 暂停态 ▶、封面小（0.74x）、进度 0:00；1.13s 已播放 ❚❚、封面放大、进度跳到 1:36（断点续播）、下方弹出「标准音质」提示。现状：MiniPlayer 与播放页的播放/暂停钮都是 SF Symbol 切换（play.fill ↔ pause.fill）+ .symbolEffect(.replace.downUp.wholeSymbol, speed 1.6) + .snappy(0.2)，缓冲时换成 ProgressView 转圈。疑点：第一次点播要先 resolve 音频地址，图标可能经历 ▶ → 转圈 → ❚❚ 两次切换，看着跳；且同一时刻封面 0.74→1.0 放大 + 1.055 回弹 + 音质提示弹出，多处动画叠在一起，图标切换被淹没。修法：对照 MeloX 的播放/暂停钮实现（自绘形变还是 symbol 切换、参数是多少），让图标从三角到双杠有真正的形变过渡；第一次点播缓冲时不要让图标来回跳（转圈与图标切换二选一处理好）；不要改封面缩放与回弹本身。 **已修（0.5.6 候选，本地未推）：逐帧确认第一次点播图标是 ▶ → 转圈 → ▶ → 转圈 → ❚❚（两次转圈中间闪回一次三角，最后一步硬切）。根因：加载中 AVPlayer 短暂经过 .paused，syncPlayState 的 .paused 分支无条件清掉 isBuffering。修法：① PlayerEngine syncPlayState .paused 分支加守卫，加载中不再清缓冲态；② 新自绘 MorphingPlayPauseIcon（三角↔双杠路径插值原地形变，snappy 0.3，遵守减弱动态），转圈改成套在图标外圈淡入淡出、不再分支替换图标；③ 播放页、MiniPlayer、首页「正在播放」行三处统一换上。MeloX 本体查过：它没有真正形变，与原来一样是 symbol 切换，这次是超出 MeloX 的改进。**

Yuan 2026-12-10 14:24 真机确认：**六项全部生效**（底栏头像全彩圆、主题色全局生效、我的页头像主题色框、音量条弹回修、首次打开暂停态调音量、锁屏封面缓存）。Release v0.5.5-88（build 88，commit a10714e）。

- 6. 暂停后从控制中心继续播放，封面图没了（Yuan 2026-12-10 13:36，附录屏）：暂停时控制中心媒体卡片有封面；一点播放，封面立刻消失，灵动岛与控制中心、展开的播放页都没了，之后一直不回来。现有 NowPlayingController.update() 里有保封面逻辑（artworkTrackId 一致时从 infoCenter.nowPlayingInfo 读回已取的 artwork 再贴回去），但读回是脆弱环节：一旦某次读回拿不到 artwork，后续每次 update 都发无封面的 info，且 artworkTrackId 已等于当前集、不会再触发 loadArtwork，封面永久丢失。修法：把取到的 MPMediaItemArtwork 自己缓存在内存里（按 track id），update 一律用缓存的图，不再依赖从 infoCenter 读回；缓存的图在、就不重新下载。 **已修（0.5.5，本地未推）：NowPlayingController 新增 cachedArtwork 内存缓存；update 一律贴缓存的图，旧的读回写法已删；loadArtwork 完成时先写缓存再贴 info、切歌时先清缓存、clear() 同步清缓存。逐帧确认封面实际是暂停后约 0.5 秒（下一次定时更新）丢的，恢复播放只是让丢失不可逆。**

- 5. 音量条 bug 只在特定情况出现（Yuan 2026-12-10 13:15）：第一次打开 App、进播放页、暂停状态下调音量必现弹回；先播放再暂停就正常。说明与音频会话是否激活过有关：首次打开未播过，会话从未激活，outputVolume 不跟系统音量走、KVO 也不触发，条目 4 的 1 秒收敛兜底（宽限期后信任系统）在这态下仍会读回旧值。修法：用户一碰音量条就先激活会话（只在此时激活，不打断其他 App 的音频；不要在进播放页时无条件激活），再走写入；收敛逻辑保留。 **已修（0.5.5，本地未推）：PlayerEngine 新增公开方法 activateSessionForVolume()（只做 setCategory + setActive，不碰 player、不开始播放）；SystemVolumeSlider 接 engine（弱引用），sliderDragBegan 与 sliderValueChanged 里先激活再写；条目 4 的收敛逻辑保留配合。**

- 4. 播放页音量条滑动后弹回原位（Yuan 2026-12-10 12:59，附录屏）：拖音量滑杆时拇指跟过去又弹回原位，反复如此；但下拉控制中心看音量其实已经调成功了。现有实现：自绘 UISlider（SystemVolumeSliderView），读靠 AVAudioSession.outputVolume KVO，写靠隐藏 MPVolumeView 内部 UISlider；KVO 回调里 syncFromSystem 有 isDragging 保护，updateUIView 为空。疑点：写成功后 KVO 回调时机与拖拽保护的竞态（拖拽中 KVO 被丢弃、松手时读到的 outputVolume 仍是旧值），或拖拽提前结束导致保护失效。修法：让拖拽中的本地值说了算，KVO 只在非拖拽且值已确认时同步；以录屏逐帧为准。 **已修（0.5.5，本地未推）：逐帧确认弹回发生在松手瞬间（1 帧内跳回旧值 0.33，之后不再恢复）——松手时 syncFromSystem() 立即读 outputVolume，但写是异步传播、读到的仍是旧值，且拖拽中 KVO 全被丢弃、之后无回调纠正。修法：新增 lastWrittenVolume（记最后写入值）+ settleUntil（松手后 1.0s 宽限期）；sliderDragEnded 不再立即同步，1.0s 后再读系统值收敛；宽限期内与写入值差 >0.02 的系统读数视为过期忽略。**

- 1. 底栏「我的」头像是全黑圆形（Yuan 2026-12-10 12:55 截图）：预渲染的图本身没问题，问题是 tab 栏把 label 图标的 UIImage 当模板图渲染（未选中态 tint 黑色），整张照片被压成黑色剪影——SwiftUI 的 .renderingMode(.original) 没能带进 UITabBarItem。修法：renderTabAvatar 返回的图片直接 bake `.withRenderingMode(.alwaysOriginal)`（UIKit 层面的做法，tab 栏认这个）。 **已修（0.5.5，本地未推）：renderTabAvatar return 前加 .withRenderingMode(.alwaysOriginal)。**
- 2. 主题色未全局生效（Yuan 2026-12-10 12:56 两张截图）：历史页进度条、底部 tab 选中态、定时关闭选项仍是蓝色。已查明：AccentColor.colorset 已编进 Assets.car（包里有），但 project.yml 只设了 ASSETCATALOG_COMPILER_APPICON_NAME，没有 ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME——XcodeGen 不会自动把 AccentColor 设为全局 accent，系统仍用默认蓝。修法：project.yml 加该 build setting（正道）+ App 入口根视图加 .tint(Color("AccentColor"))（双保险）。 **已修（0.5.5，本地未推）：project.yml targets.XMGO.settings.base 加 ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME: AccentColor；XMGOApp.swift 根视图加 .tint(Color("AccentColor"))。**
- 3. 「我的」页右上角头像圆框改主题色（Yuan 2026-12-10 12:55）：灰框不明显，改用主题色（.accentColor，待条目 2 修好后即为橙色 #E9552D），线宽保持 1pt。 **已修（0.5.5，本地未推）：圆框改 Color.accentColor。**

## 第二十五批（0.5.4，已出包待真机验）
- 真机验证（Yuan 2026-12-10 12:55）：① 队列展开收起正常 ✅；② 底栏「我的」是全黑圆形图标 ✗（应为全彩头像）；③ 主题色未全局生效 ✗（历史页进度条、底部 tab、定时关闭选项仍是蓝色）；④ 磁盘缓存正常 ✅；⑤ AirPlay 回到底部中间 ✅；⑥ 灰框加上了但不明显，改用主题色；⑦ 历史反馈正常 ✅。②③⑥ 见第二十六批。：杀后台重开后每个页面都重新加载数据

- v0.5.4-87 已交付（2026-12-10 12:47）：IPA 1,596,738 字节，SHA256 `ef379fd291f1189ecd2bd557875019307e45513a3e0aa5b9eb8fc88107062df9`；解包核验：版本 0.5.4、build 87、显示名「喜马 Lite」、Bundle ID com.karliang.xmgo、后台音频 audio、无 PlugIns。构建 #87 一次成功。

- 4. 历史页点章节继续播放无视觉反馈（Yuan 2026-12-10 12:10）：行是 .buttonStyle(.plain) 的 Button（按下无高亮），点后 resume() 要先跑 locateTrack 再逐页拉目录（深集可能多页），这几秒内 UI 没有任何变化，不知道点上没有。修法：点下立即置 pending 态——该行行内显示菊花/变灰，播上或失败后清除；失败时给明确提示。 **已修（0.5.4，本地未推）：@State pendingTrackId + resumeTask；点下瞬间置 pending，行内最右端出现系统标准 ProgressView（默认尺寸，苹果标准转圈，无自定义动画），整行 opacity 0.6 变灰；resume() 各出口 defer 清除（只清本集）；失败用既有 statusText 提示；同集连点忽略、切集取消旧任务。**

- 3. 「我的」页右上角头像加圆框（Yuan 2026-12-10 12:08，附截图）：44×44 正圆头像外加一圈细圆框（1pt 细线，黑 12% 透明度，白色底上微 visible 的发丝圈），只加右上角这一个，底栏 28pt 小头像不加。 **已修（0.5.4，本地未推）：accountButtonLabel 头像分支加 .overlay(Circle().stroke(Color.black.opacity(0.12), lineWidth: 1))，1pt 发丝圈，同圆心同直径；未登录文字标签、底栏小头像、账号页大头像均不加。**

- 2. 播放页 AirPlay 图标挪回中间位置（Yuan 2026-12-10 12:07）：0.5.1 曾为对齐 MeloX 把 AirPlay 从底部行挪到音量行右端；Yuan 要求挪回原来位置，即底部行中间（评论左、队列右，中位）。音量行右端不再放 AirPlay。 **已修（0.5.4，本地未推）：AirPlayRoutePicker 移回底部行中间（评论左—Spacer—AirPlay—Spacer—队列右，44×44），音量行只剩滑杆；文件头与行内注释已同步。**

- Yuan 2026-12-10 12:05 报：关闭 App 后台再打开，每个页面还是会重新加载一遍数据。
- 根因：首页 HomeFeedStore、「我的」LibraryStore、专辑页 AlbumCacheStore 全是进程级内存缓存（@Observable 类，无任何 FileManager/UserDefaults 磁盘落盘），杀进程后数据全丢，冷启动只能重新拉网。AccountStore 的登录态走 Keychain/UserDefaults 所以还在。
- 修法方向：把三处缓存快照落盘（Caches 目录 JSON，带过期时间），冷启动先秒显旧数据、后台静默刷新（stale-while-revalidate）；下拉刷新仍强制重拉。范围：首页推荐流、我的订阅/历史/关注主播、专辑页快照（含目录第一页与订阅态）。 **已修（0.5.4，本地未推）：新增 Sources/DiskCache.swift（Caches/xmgo-disk-cache/<key>.json，信封带写入时间，损坏/过期静默丢弃）；Models 相关类型加 Codable；HomeFeedStore、LibraryStore 三段、AlbumCacheStore（LRU 5 写穿磁盘）接入；TTL：首页/订阅 6h、历史 1h、关注主播 12h、专辑 7 天；个人快照 key 含 identity sha256，登出/换号删旧账号快照；登录凭据/播放状态/队列/倍速未持久化。**

## 第二十四批（0.5.3，已并入 0.5.4 出包）：底栏「我的」头像把 tab 撑成大蓝块

- 2. 主题色改成启动图橙色（Yuan 2026-12-10 12:03）：启动图取色，90% 像素为同一橙色，取样均值 #E9552D（与现有 SplashOrange #EA552D 基本同一色）。修法：Assets.xcassets 新增 AccentColor.colorset（#E9552D），App 全局 accent 由系统蓝变橙；专辑页一处写死 .blue 一并改走 accent。 **已修（0.5.3，本地未推）：新增 Assets.xcassets/AccentColor.colorset（#E9552D，sRGB 0.914/0.333/0.176），XcodeGen 收录整个 xcassets 目录故无需改 project.yml；AlbumView:610 的 .tint(.blue) 改走 .accentColor；全仓写死蓝色已清零（PlayerView:205 的深灰 fallback 未动）。**

- 0.5.2 真机（Yuan 2026-12-10 11:40 截图）：底栏「我的」tab 变成一块 906×200px（约 302×67pt）的实心蓝色大矩形，盖住底栏中部，「我的」文字在蓝块下方；首页/历史/搜索 tab 本身正常。右上角头像是真圆的（第二十三批条目 2 通过）。
- 根因：`AccountTabIconView` 是带 @State 异步图的自定义视图，iOS 26 的 TabView 按图标视图的内在尺寸量 tab 宽度——头像原图几百像素，里面的 .frame(28×28) 没能约束住，tab 框被撑到约 302pt 宽，选中态 pill（蓝色）跟着填满整个框，头像照片被盖住/看不见。
- 修法：不再给 tab 塞自定义视图。把头像预先渲染成固定尺寸的圆形 UIImage（28pt，@3x 约 84×84px，UIGraphicsImageRenderer 裁圆），tab label 图标只用普通的 `Image(uiImage:)`（.renderingMode(.original) 保全彩）；异步加载与登录态回退留在 RootTabView 的状态里，头像换了就重渲染一张。未登录/加载中/加载失败仍回退通用人像。 **已修（0.5.3）：AccountTabIconView 整个删除；新增纯函数 renderTabAvatar(from:) 预渲染 28pt（84×84px @3x，aspect-fill 居中裁圆，无白描边），tab 只用普通 Image(uiImage:) + .renderingMode(.original)；@State tabAvatarImage 留在 RootTabView，.task(id: avatarCandidates) 跟随登录态与头像 URL 变化，未登录/加载中/加载失败回退通用人像。**

## 第二十三批（0.5.2，已出包待真机验）：MeloX 队列切换动画逐帧分析

- v0.5.2-86 已交付（2026-12-10 11:36）：IPA 1,532,469 字节，SHA256 `29ad18eaff6e4bb90d9b583f94405c68d9b8b31767c4a708d848c937dd1246c6`；解包核验：版本 0.5.2、build 86、显示名「喜马 Lite」、Bundle ID com.karliang.xmgo、后台音频 audio、无 PlugIns。构建 #85 曾因 renderingMode 位置报错，修复后 #86 成功。

1. 队列展开/收起不是我方第二十一批的近似做法（Yuan 2026-12-10 08:56 发 MeloX 录屏，要求逐帧看）：实测 30fps 跟踪（视频 720×1564，pt = px×440/720），封面是**单个元素沿对角线形变**，不是交叉淡入淡出。展开：点按后约 0.95s 起，封面从 293pt（暂停态）0.97s→249pt、1.00s→191pt、1.03s→161pt、1.07s→117pt，约 1.2s 落到左上标题行缩略图约 73pt（x≈29pt，y≈103pt），全程约 0.3s、先快后缓（弹簧 ease-out）；收起镜像，约 2.37s→2.67s 同样约 0.3s 回到 293pt。队列列表在封面飞行中途渐显、约 1.3s 落定。我方第二十一批是封面整体 scale 0.94 + opacity 退场、列表 scale 0.97 + opacity 浮现、0.42s spring——结构就不一样，封面没有飞向缩略图。修法：封面大图与队列标题行缩略图做共享元素形变（matchedGeometryEffect 一类），时长约 0.3s，列表入场拖后于封面飞行；先读 MeloX NowPlayingPageTransition/MotionSpec 核对弹簧参数（此前走查：MotionSpec.appleMusic26，stiffness/damping 40 系，元素时长 0.22–0.44），只借参数不抄代码。注意：/tmp/melox-src 已不在，需重新 clone 才能读源码。 **已修（0.5.2）：MeloX 源码已重 clone 核对——缩略图 matchedGeometryEffect 配对、大封面 overlay 单图；MotionSpec.appleMusic26 page：selection .smooth(0.30)，队列透明度 cubicBezier(0.42,0,0.58,1) 0.30、入场延迟 0.10、退场无延迟，空间弹簧 interpolatingSpring(mass 1, stiffness 350, damping 40)。我方实现：大封面与队列标题行 72pt 缩略图共享元素形变（.smooth(0.30) 双向），列表同曲线入场延迟 0.10；封面不挂 opacity；起止尺寸跟播放态（播放 392pt/暂停 293pt）；队列标题行置顶固定。** **真机验证（Yuan 2026-12-10 11:43 录屏，30fps 逐帧测量，播放态）：路径、方向、总时长、落点都对，但透明度错了——展开时封面 0.07–0.10s 内急缩并快速淡出，随后 0.13–0.17s 屏幕上完全没有封面，缩略图再单独淡入（「闪没→空一拍→出现」，不是一张图飞过去）；收起时封面飞行中途半透明（p95 最低 176，边长大边淡入）。无双份封面；列表晚约 0.17s 渐显（目标 0.10s）。根因：matchedGeometryEffect 配对没连成连续几何形变，源视图被移除走了透明度过渡。修法方向：按 MeloX 的 overlay 单图方案，飞行全程单张、不挂 opacity，只做几何插值。** **已修（0.5.3，本地未推）：按 MeloX overlay 单图重写——封面槽与标题行缩略图槽常驻透明占位只量帧（onGeometryChange，0.5pt 容差 guard），一张 flyingCover 渲染在顶层 overlay，按测量帧定位，帧变化由 .smooth(0.30) 驱动，全程无 opacity/transition；队列层常驻透明度驱动，入场延迟 0.10s；呼吸与回弹拆开（回弹改 .task(id: shouldBounce)，与 MeloX 同口径：播放中关队列、播放中打开播放页也会各弹一次，若真机觉得多余再收窄到只在起播边沿）。**
3. 底栏「我的」图标换成账号头像（Yuan 2026-12-10 10:25，附微信式截图对照）：像微信「设置」页那样，底栏「我的」 tab 的图标用圆形账号头像照片（全彩），下方仍是「我的」文字；选中时底色 pill 与文字变蓝，头像本身保持全彩。未登录时无头像，回退通用人像图标。约束：尽量保留系统 TabView 与 tabViewBottomAccessory（MiniPlayer 挂在它上面），不要为此重做整个底栏；头像为远程 URL 异步加载，加载完成/登录状态变化时 tab 图标要跟着换；头像圆形裁切约 28pt（与微信截图同量级）。 **已修（0.5.2）：保留系统 TabView 与 tabViewBottomAccessory，「我的」tab 改 iOS 18 label 闭包形式，图标为新增 AccountTabIconView（28×28 圆形裁切，.renderingMode(.original) 保全彩；未登录/加载中/加载失败回退通用人像；.task(id: avatarCandidates) 跟随登录态与头像 URL 变化刷新）。保留：tab 图标加载完成时是否实时刷新未经真机验证，若登录后底栏仍是人像需再处理。** **构建 #85（head 560f1df）真实编译失败：RootTabView.swift:151，`.renderingMode(.original)` 写在 `.clipShape(Circle())` 之后，`some View` 没有该成员。已修复：移到 `Image(uiImage:)` 之后、`.resizable()` 之前，只推 RootTabView.swift，新 head 32596f8，约 11:35 查构建。**

2. 「我的」页头像按钮仍是椭圆（0.5.1 真机复核，Yuan 2026-12-10 10:23 截图）：第二十二批的 plain 修法无效，工具栏玻璃胶囊仍在（实测约 53×44pt）。修法：不再跟工具栏较劲——把头像按钮移出 ToolbarItem，改放页面右上 overlay 固定位置，44×44 圆形裁切 + 圆形热区，几何上保证真圆；位置对齐原工具栏按钮处（右上，导航栏高度内），点按行为（已登录进账号页/未登录进登录页）与无障碍文案不变。 **已修（0.5.2）：头像按钮彻底移出 ToolbarItem，改放 NavigationStack 右上 overlay（trailing 16pt，top = safeAreaInsets.top，44pt 高正好居中在导航栏内），44×44 圆形裁切 + 圆形热区；大标题折叠时位置不动，不遮挡标题与分段。**

播放态补充（Yuan 2026-12-10 08:59 另发播放态录屏，30fps 跟踪）：播放态封面 392pt、顶约 147pt；展开约 1.87s 起、2.20s 落定（约 0.33s），路径 392→323→235→176→132→117→103→88→73pt，落点与暂停态同一缩略图（约 73pt，x≈29pt，y≈103pt）；收起约 2.90s→3.13s（约 0.3s）回到 392pt，末段封面中心由左上回正到页面中央。封面全程不淡出（蓝色强度全程约 106–115，采样图里看似半透明只是飞行中的封面与列表重叠），纯几何形变。

## 第二十二批（0.5.1，已修待真机验）：0.5.0 真机反馈
1. 播放页纵向分布与 MeloX 播放态仍对不齐（Yuan 2026-12-10 07:34，两张播放态截图对照）：封面大小本身已对齐（播放态两边约 392pt——此前暂停截图封面小是 MeloX 暂停 ×0.74 的行为，我方也有），差在位置：MeloX 封面顶约 150pt、封面→标题约 108pt、标题顶约 600pt、控制键顶约 731pt、音量顶约 833pt、底部行顶约 887pt、行底离屏底 52pt；我方封面顶约 165pt、封面→标题约 76pt、标题顶约 626pt、控制键顶约 746pt、底部行顶约 859pt、行底离屏底 77pt。底部行 MeloX 三图标（评论/歌词切换/队列），我方两图标（中位无歌词功能，留空）。修法：对照 MeloX NowPlayingArtworkPage/NowPlayingBottomControls 的几何结构查我方 coverZone 纵向分配错在哪（疑似 spacer 分配或控制块锚定与之不等价），按上述播放态实测值对齐。 **已修（0.5.1）：根因三点——控制块 19/31/3 间隔被固定 frame 吞掉（块实高仅 229 非 279）、整列被居中、控制块未锚定底部；修为真实 spacer + 顶部对齐 + topInset 10，标题/控制键/音量/底部行与 MeloX 对到 1–3pt。**
2. 下拉关闭在 0.5.0-82 上仍抽搐（Yuan 2026-12-10 07:41 发录屏实证）：录屏里慢速下拉时标题/进度/控制键几行出现**重影——同一行内容以约 30px 错位双份渲染**，不是单纯掉帧；第二十一批的 PullDragState/PullOffsetContainer 隔离未见效。疑点（待查）：pageContent 是计算属性、PlayerView body 随 engine 进度刷新每次重建，所谓「存储值只建一次」并不成立；或位移路径存在双份。修法：查清重影来源后真隔离——位移必须不依赖 PlayerView body 的重建（必要时把位移层移到 body 之外或用稳定视图身份），并以录屏复核。 **已修（0.5.1）：录屏逐帧比对无双份图像——重影是 120Hz 真机上人眼所见，根因是进度 0.5s tick 每次重建整页、拖动时位置约 30pt 一跳；修法把进度区抽成独立 ProgressSectionView，tick 只重绘该子树；下拉露出白条处补黑底。**
4. 暂停时无法调音量（Yuan 2026-12-10 07:52）：已定位根因——pause() 里调 deactivateSession() 把 AVAudioSession 置 inactive，而音量滑杆的写入走隐藏 MPVolumeView 内部 UISlider，该写法只在音频会话 active 时生效；暂停后拖动滑杆写不进去（KVO 还会把滑杆值同步回未变的系统音量，看起来像完全失灵）。修法：暂停时不再立即停用会话，改为播放页关闭或 App 进后台时再停用（播放中行为不变）；暂停期间会话保持 active，音量可调，离开播放页/后台后仍会让出音频焦点。 **已修（0.5.1）：pause()/睡眠触发不再立即停用会话，新增 deactivateSessionIfPaused()，在播放页 onDisappear 与 App 进后台时才停用。** **真机通过（Yuan 2026-12-10 10:23）：暂停时可调音量。**
5. 下拉解散动画与 MeloX 不同（Yuan 2026-12-10 07:57，两张同位置截图对照）：MeloX 下拉时整页缩成圆角卡片（左右留边约 26/18pt、圆角、卡片下移，首页从四周露出），我方是内容全宽平移、顶部露白条（实测白条高约 225pt、页面仍满宽无圆角）。根因：我方是手动 offset（PullOffsetContainer），cover 本体从不动，系统解散过渡根本没跑；MeloX 同样是系统 fullScreenCover，但走的是系统交互式解散的卡片缩放过渡。修法：查 MeloX 呈现方式确认后，改走系统交互式解散（或在手动拖动中同步驱动缩放+圆角+透出底下首页），使同位置下拉与 MeloX 一致；若走系统解散，手动 offset/阈值/弹簧逻辑与白条兜底随之清理，队列列表滚动与进度 scrub 不得被拖动抢占。 **已修（0.5.1）：查证 MeloX 为系统 fullScreenCover + navigationTransition(.zoom) + presentationBackground(.clear)，小播放器封面为过渡源，无自定义拖动手势；我方改走同一机制，去掉手动 offset/阈值/弹簧与白条黑底，grabber 改为点按关闭。** **真机通过（Yuan 2026-12-10 10:23）：下拉正常，跟 MeloX 一样。**
3. 「我的」页头像按钮成椭圆形（Yuan 2026-12-10 07:50，附截图）：头像本身已放大（实测照片约 35pt），但工具栏玻璃底是横椭圆（约 57×37pt）——iOS 26 工具栏按钮的玻璃胶囊是固定高度的横 pill，label 放大到 44 只加宽不加高，照片也被迫缩进胶囊高度。修法：按钮必须真圆——头像 44×44 圆形裁切，并去掉/覆盖该处的系统玻璃椭圆（具体手段实现时定：plain 按钮样式、显式圆形容器或移出工具栏），不得再靠放大 label 撑圆。 **已修（0.5.1）：按钮改 .buttonStyle(.plain) 去玻璃胶囊，44×44 帧 + 圆形裁切 + 圆形热区，显示与点按皆真圆。** **未通过（Yuan 2026-12-10 10:23 截图复核）：仍是椭圆。实测：灰色玻璃底 160×131px（约 53×44pt）还在——.buttonStyle(.plain) 只去掉按钮自身底，iOS 26 工具栏是给 ToolbarItem 本身套玻璃胶囊，plain 够不着它。照片饱和部分 107×75px，胶囊就是椭圆的来源。修法见第二十三批条目 2。**

## 第二十一批（0.5.0-82，已交付待真机验）：0.4.3 真机反馈

1. 播放页下拉回主页（关闭全屏播放页）的动画抽搐、不流畅（Yuan 2026-12-09 21:51，机型 iPhone 16 Pro Max，播放《宿命之环》第 11 集时报告）。已定位主嫌（2026-12-09 代码走查）：下拉手势 onChanged 每帧直接写 @State pullOffset，而 pullOffset 的 offset 挂在整个页面内容上——每帧都触发整页视图树重新求值/渲染，树里还有 SystemVolumeSlider、AVRoutePickerView 两个 UIKit 包装控件（每帧 updateUIView），帧率扛不住即抽搐；松手回弹的 spring 走同一条路，同样会卡。次要因素：氛围背景不随内容移动，滑动时内容与背景脱节加重顿挫感。修法方向：把 offset 的状态观察隔离到最外层薄包装（页面树只构建一次、位移不触发整页重绘），UIKit 控件移出每帧路径；背景随内容一起位移。
2. 播放页布局（Yuan 2026-12-09 22:02 提出、22:04 澄清、22:10 按效果图 v2 定版）：封面离上缘、底部图标行离下缘太远。定版数值（相对 0.4.3 现状）：上留白 −26（封面/标题/进度整体上移 26），下留白 −52（底部图标行下移 52，基本贴底部安全区）；中间多出的 78 摊给三处间隔——进度→控制、控制→音量、音量→底部行各 26→52，播放控制键位置不动，音量行随之下移 26；封面→标题、标题→进度两处间隔保持 26。效果图：workspace/user/files/player-layout-mockup2.png（Yuan 已确认）。
**2026-12-09 22:39 Yuan 改定：播放页布局直接参考 MeloX 本体，上一段自定数值与 v2 效果图作废。22:43 起 Yuan 要求以 MeloX 源码为准（已 clone youshen2/MeloX 到 /tmp/melox-src 走查），代码实值如下（截图量值仅作对照，且与代码互证）：**
- 结构不是等距堆叠：底部是固定高控制块（coreHeight 279），封面区占其上方全部空间，标题行贴在封面区底部（bottom padding = 279），封面与标题之间是弹性 Spacer（min 8 / min 22）分剩余空间——截图上「封面→标题 108」是这么来的，不是固定间隔。
- 左右边距 32（现 28）；grabber 60×5、上 padding 8、占高 34（现 38×5）。
- 封面边长 = min(内容宽+16, 区高−279−92)，本机（440 宽）= 392；**暂停时 ×0.74 = 290**（截图正是暂停态，与量值 290 严丝合缝），播放时涨回 392；缩放动画 .smooth(0.48)、阴影随播放态变化（播放 0.34/r26/y15，暂停 0.18/r14/y8），起播还有一次 1.055 回弹（easeOut 0.17 + spring 0.42/bounce 0.24）；圆角 12。→ 本条按 MeloX 全套对齐，含播放/暂停封面缩放。
- 标题行：标题 .title3 semibold、副行 .title3 白 64%、行距 2、与右侧动作钮间距 14。
- 控制块内部（自上而下）：进度区高 52（条+时间行）→ 间隔 19 → 控制键区高 82 → 间隔 31 → 音量行约 42 → 间隔 3 → 底部行高 50；底部 safeAreaPadding 3。AirPlay 在 MeloX 位于音量行右端，底部行是评论/歌词/队列三段选择器。→ 我方适配：AirPlay 挪到音量行右端（随 MeloX），底部行只剩评论（左）/队列（右）两端分布（无歌词功能，中位留空）。
3. 首页右上角头像没有填满圆形按钮（Yuan 2026-12-09 22:26，附截图）：现实现为工具栏按钮内放 32pt 圆形头像，iOS 26 工具栏按钮自带约 50pt 的玻璃圆底，头像比圆小一圈、四周露白边。修法：头像放大到撑满按钮圆（约 44pt 起、真机微调），玻璃圈只留一线；账号页大头像不受影响。**位置变更（Yuan 2026-12-09 22:35 追加）：这个头像按钮从首页挪走，首页不再展示；改放到「我的」页（工具栏右上角，点开仍是账号页/登录，行为不变），填满圆的修法在新位置一并生效。**
4. （已否决，勿重提）官方消息中心（互动消息/系统通知）接入：原版无此功能、需从零侦察接口；2026-12-09 22:32 Yuan 决定先不加。
5. 历史独立成底栏 Tab（Yuan 2026-12-09 22:35）：把「历史」从「我的」页分段里拆出，底栏在首页与我的之间新增「历史」按钮。定版后底栏顺序：首页 / 历史 / 我的 / 搜索（搜索仍为独立 role:.search 圆钮）。「我的」页只剩订阅/关注的主播两段。历史页复用 LibraryStore 的历史段数据与标脏静默刷新逻辑（听完新内容回来自动换新数据），点播续播行为与现历史段一致（第十七批队列重建）。图标用时钟类（clock.arrow.circlepath 或同类），实现时定。
6. 评论页布局改成 MeloX 式（Yuan 2026-12-09 22:37，附 MeloX 评论截图）：浅灰底 + 白色大圆角卡片体系。要点：顶部 grabber + 居中标题「评论」+ 右上圆形 ✕ 关闭钮；标题下一张白卡放当前集信息（封面小图 + 集标题 + 专辑/主播）；分区标题（如「热门评论」）；评论全部装进一张白色大圆角卡，行结构为左圆头像、昵称灰色小字在正文上方、正文黑色、底部一行日期（左灰）与点赞图标+计数（右灰），行间细分隔线从正文处起（不贯穿头像）。范围：单集评论页（播放页进入的那个）；既有能力保留——回复浏览、评论点赞、删自己的评论，全部按新布局重排；专辑评价页本条不动。呈现方式随 MeloX 改为 sheet（现为 NavigationStack 内 push），实现时注意与播放页既有手势/关闭逻辑衔接。
7. 播放页队列展开/收起动画与 MeloX 不一样（Yuan 2026-12-09 22:40）：现状是第十一批照 MeloX 样子自实现的近似版（封面 matchedGeometry 缩到左上 60pt + 列表 move/opacity 入场 + spring），没有逐帧复刻原版参数，手感不同。修法：先读 MeloX 源码里队列形变的具体实现，按其参数对齐重写；只借行为参数、不抄代码（GPL 口径同此前）。**源码走查结论（2026-12-09）：MeloX 根本不是「封面缩成小图」的形变——它是整页切换：封面页与队列页是两个 resident page，靠 NowPlayingPageTransition/MotionSpec 的物理弹簧（MotionSpec.appleMusic26：stiffness/damping 40 系，元素时长 0.22–0.44 分层）做交叉过渡，歌曲标题行是两页共享元素、按 songHeaderTravel 位移衔接，队列内容带 scale+opacity 入场。我方第十一批的 matchedGeometry 缩封面方案与它结构就不同，这就是手感差的根源。对齐方案：改成页切换式——队列态下封面页内容整体退场（缩放+淡出）、队列页浮现，标题行共享衔接，弹簧参数按 MotionSpec 的量级取（时长约 0.35–0.45、spring bounce 约 0.1–0.2 级），实现时以真机手感微调。**
8. 全 App 动画对齐 MeloX（Yuan 2026-12-09 23:06 追加）：除条目 1/2/7 已对齐的之外，其余动画（播放页呈现、专辑页交叉淡入、列表加载、Splash 淡出、各 sheet/菜单等）凡 MeloX 有对应场景的按其 MotionSpec 参数对齐；无对应的只把曲线/时长归入 MeloX 参数家族，不新增功能性动画。已派工盘点+修改，完成后并入 0.5.0 一起出包。

## 第三十三批（0.6.2，已交付 v0.6.2-96）：播放运行日志（Yuan 2026-12-11 18:42）。构建 #96 一次成功，IPA 已核验（0.6.2、「喜马 Lite」、com.karliang.xmgo、UIBackgroundModes 含 audio、无 PlugIns）并直接发聊天。他有时遇到无法播放的问题，靠日志定位卡在哪一步。范围：只记播放相关，只保留最近 3 天。

- 日志器（新建 Sources/AppLog.swift）：级别 info / warn / error，每条带时间戳（精确到秒）与分类（playback / resolve / player）。内存环形缓冲（最近 500 条）+ 落盘：每天一个文件，Caches/xmgo-logs/log-YYYY-MM-DD.txt（与 xmgo-disk-cache、xmgo-image-cache 分开，缓存清理不删日志）；启动时（XMGOApp.init 调 AppLog.startUp()，首次写入时也兜底）删 3 天前的文件。全部状态走一条串行队列，引擎（@MainActor）与客户端后台任务都能调。读接口：最近 3 天全部条目（倒序）、仅错误、导出文本、清空（删文件 + 清内存）；读走文件不走内存缓冲，杀 App 重进后日志还在。绝不记敏感信息：不记密码、token、完整签名 URL；URL 只记 host + path + 查询参数名（不记值），错误文本先过一遍 URL 脱敏再记。
- 接入点（只加日志调用，播放逻辑一字未动）：
  - PlayerEngine.play(tracks:)：点播开始记 1 条（专辑-集标题 + 集 id）；冷启动恢复走 restoreLastSession，不进这条，不会误记。
  - loadCurrent：解析成功记 1 条（集 id + 实际音质）；创建客户端失败记 1 条 error；解析失败不记——由 XmlyClient.resolve 包装器统一记 1 条（Xmly 错误码即失败步骤，HTTP 状态在 message 里），只调用方 loadCurrent 与预加载走 resolve，音质菜单的 availableQualities 不走这里、不记。
  - maybePrefetchNext：预加载成功记 1 条（下一集 + 音质）；失败由 resolve 包装器记。
  - 播放器失败：itemStatusChanged .failed 记 NSError domain + code + 描述；FailedToPlayToEndTime 从通知 userInfo 取错误记；activateSessionAndPlay 音频会话启用失败记。failMessage 本身不记日志，避免一次失败记两条。
  - selectIndex：切集记 1 条（手动上下集、点队列、自动推进都汇到这里）；concludeAtQueueEnd：队列播完记 1 条。
  - 正常一次播放成功只记 2 条（开始播 + 解析成功），切集 2 条（切集 + 解析成功）；不记心跳、不记开始出声。
- UI（新建 Sources/LogView.swift，账号页设置组加「运行日志」行，图标 list.clipboard）：NavigationLink 推进，列表倒序、错误行红点 + 红字；顶部「全部 / 仅错误」分段筛选；右上分享（ShareLink 导出最近 3 天为 xmgo-log-YYYY-MM-DD.txt，先写临时目录再分享）与清空（确认框挂在按钮上，0.6.1 的锚定教训）；空日志显示「暂无日志」。只用语义色（.primary/.secondary/.red），不写死白/黑；页面在账号 sheet 的 NavigationStack 内，继承 .xmgoAppearance()。
- 版本号：project.yml MARKETING_VERSION 0.6.1 → 0.6.2。

**待真机验证清单**（新增，第三十三批）：

- [ ] 播一集后进账号页 → 运行日志：能看到「开始播放」与「解析成功」两条，时间与集名对得上；切集后多一条「切集」。
- [ ] 播一个播不了的集：日志里出现 error 行，带错误码（如 permission_denied / HTTP 状态），分享导出的文本文件里同样能看到。
- [ ] 分享导出：导出的 txt 文件名带当天日期，内容是最近 3 天、按时间正序，能正常发出去。
- [ ] 清空：确认框贴着按钮弹，确认后列表变「暂无日志」，再播一集后又有新记录。
- [ ] 保留期：3 天前的日志文件被清理（改系统日期或等 3 天后看）；缓存清理（图片/数据）不删日志。
- [ ] 深色模式：日志页在深色下文字与背景正常，错误红字可读。

## 第三十四批（原 0.6.3，构建三次均因 runner 容量被取消未出包；2026-12-14 15:56 Yuan 定并入 0.6.4，16:30 已随 0.6.4-97 交付）：评论页关闭钮深色修复 + 许可证文案重写（Yuan 2026-12-14 14:41，附两张截图；14:48 说「编新版本吧」）

- 评论页右上关闭钮深色下显示不正常：CommentsHeader 的圆形按钮底色写死 Color.white（0.6.0 只改了卡片底色、漏了这个圆盘），深色下白圆盘 + 浅灰 ✕ 几乎看不见。改用语义色 tertiarySystemFill（浅色浅灰、深色深灰），✕ 仍 .secondary；返回 chevron 同一按钮一并受益。全仓 Color.white 只此一处（播放页/专辑页的白字在深色氛围背景上，不动）。
- 许可证文案太口语（Yuan 原话）：LicenseView 四段重写为正式许可声明口径——衍生关系与 AGPL-3.0-or-later 发布、复制/分发/修改须遵守条款（分发含 IPA 须附源码、保留版权与许可证文本、修改版同许可证、网络服务亦须提供源码）、原项目与重写关系、按现状提供不附担保。链接文案改「GNU Affero 通用公共许可证第 3 版全文」。
- 顺带补齐仓库 LICENSE：根目录新增 LICENSE（AGPL-3.0 全文，取自 upstream-ref 同一份），LicenseView 链接由上游仓库改回本仓库 swiftui-rewrite 分支。LICENSE 随下一批推送一并上远程。
- 待真机验证：深色下评论页右上 ✕ 与回复页返回钮清晰可辨；许可证页新文案显示正常、链接打开本仓库 LICENSE。

## 第三十五批（0.6.4-97 已交付，2026-12-14 16:30 Codemagic 构建）：检查更新完整版——检测 + App 内下载（Yuan 2026-12-14 14:56 提出、14:57 定完整版）

- 边界先说清：iOS 不允许自签 App 静默安装新版，功能做成半自动——App 负责查新版、下载 IPA、弹分享面板交签名工具，最后签名安装仍经 LcSign。Yuan 常年挂节点，GitHub 访问不用操心。
- 新建 Sources/UpdateChecker.swift：UpdateStore（@MainActor @Observable，XMGOApp 创建注入，模式同 ThemeStore）。查 api.github.com/repos/kar-liang/XMGO/releases/latest，解析 tag（v<版本>-<构建号>）与 Bundle 版本比对；API 被限流（403/429，共享节点出口可能撞 60 次/小时配额）时回退到 github.com/releases/latest 重定向取 tag、按固定模式拼 IPA 直链（少发布时间与大小，其余齐全；回退路线已 curl 实测 302 → tag 页）。启动静默查一次、6 小时节流、失败静默；上次结果落 UserDefaults，冷启动账号行先按旧结果标「有新版」。下载走 URLSessionDownloadDelegate 带进度、可取消，落临时目录 XMGO-<版本>-<构建号>.ipa。日志不记更新事件（0.6.2 日志范围只记播放，不扩）。
- 新建 Sources/UpdateView.swift：当前/最新版本与发布时间卡片；状态区（检查中/已是最新/失败重试/有新版下载按钮带大小/下载进度与取消/完成「用签名工具打开」弹系统分享面板/失败重下）；更新说明有才显示（CI 现在不写 body，暂空）；页脚说明半自动边界 + Release 页链接兜底。
- AccountView 关于组在版本与许可证之间加「检查更新」行（arrow.down.circle），右侧状态：检查中…/有新版 X（主题色）/已是最新。
- 待真机验证：装 0.6.4 后把版本故意看低一档不可行，改法——发 0.6.5 时用 0.6.4 实测全流程：启动后账号行出现「有新版」、进页下载进度正常、分享面板能选 LcSign 打开并签名安装成功、覆盖后账号与数据保留；手动检查在已是最新时显示正确；断网手动检查报错可重试。

## 第三十六批（0.6.4-97 已交付，2026-12-14 16:30 Codemagic 构建）：三页统一右上角头像按钮（Yuan 2026-12-14 15:03，附首页/我的截图）

- 要求：首页右上角玻璃胶囊（声波钮 + 28pt 头像）删掉，换成「我的」右上角那种 44pt 头像、位置一致；历史页也加上。
- 新建 Sources/AccountAvatarButton.swift：共享组件，自带账号/登录两个 sheet 与 refreshProfile 补拉；标签逻辑与原 LibraryView 一致（有头像候选显示 44pt 圆头像 + 主题色 1pt 圈，否则通用人物标签，标签也撑满 44pt 高保证槽位不移）。
- 首页：fixedHeader 的胶囊行换成 AccountAvatarButton（44pt 行、trailing 16，与我的 overlay 的 44pt 栏位同一位置）；删 headerCapsule/headerAvatarLabel 与 HomeView 自有的 showAccount/showLogin 及两个 sheet。声波钮的「打开播放器」由 MiniPlayer 与正在播放行覆盖，无功能损失。
- 我的：overlay 定位代码不动，按钮换成共享组件；删 showAccount 与其 sheet、删 accountButtonLabel；loginGuide 的「去登录」保留本页 showLogin。
- 历史：NavigationStack 外包 GeometryReader + 与我的完全相同的 overlay（trailing 16、top = safeAreaInsets.top），放共享组件；本页 showLogin 保留给 loginGuide。
- 待真机验证：三页头像位置像素级一致（切换 Tab 时头像不动）；三页点头像都开账号页、未登录开登录页；首页胶囊与声波钮消失、MiniPlayer 点开播放页正常；历史页大标题折叠时头像位置不动。

## 第三十七批（2026-12-14 16:06 Yuan 定）：Codemagic 备用 CI

- 起因：GitHub macOS runner 容量紧张，0.6.3 构建 #97 三次被取消（job 未被 runner 接取）。Yuan 在三方案（换 Intel 池 / 双池竞速 / Codemagic 备用）中选 Codemagic。
- 已做：仓库根新增 codemagic.yaml（commit e16e1de），手动触发（无 triggering 段，推送不自动跑）；instance mac_mini_m2、Xcode 26.3；步骤与 GitHub workflow 一一对应（XcodeGen、图标解码、未签名构建、PlistBuddy 注入 audio、Payload 打包）。构建号取 GitHub 最新 Release 标签 +1（经 releases/latest 重定向解析，不占 API 限流），与 GitHub 序列连续，更新检查的版本比较不受影响；解析失败则构建直接失败、不发错号包。
- 发布：Codemagic 变量组 github（应用设置 Secret）含 GITHUB_TOKEN（细粒度 PAT，XMGO + MangaDock 两仓库 Contents 写，MangaDock 为 Yuan 2026-12-14 决定一并勾选），存在时自动建 Release 并上传 XMGO.ipa，与 GitHub 路线产物一致；未设 token 时只留 Codemagic artifact 人工转交。
- 已完成（2026-12-14 16:08–16:30）：Codemagic 账号注册成功（GitHub OAuth，kar-liang）、Codemagic CI/CD GitHub App 已安装（All repositories）、XMGO 应用已添加（app id 6b1fa69801af5b05f550e360；应用页分支须选 swiftui-rewrite 才读得到 codemagic.yaml，main 分支无此文件）。首次验证构建（Index 1，构建 6b1fa88abddbd5451f9e4b5c）1m53s 成功，产物即 0.6.4-97（构建号 = GitHub 最新 Release 96 + 1），已解包核验（0.6.4/97、喜马 Lite、com.karliang.xmgo、UIBackgroundModes 含 audio、无 PlugIns，二进制含「检查更新」「用签名工具打开」）并直接发聊天。GitHub 侧 #98 已被容量取消、#99 已取消（避免重复出包）。期间 Codemagic 16:06 起重大故障（应用/构建加载不出），16:19 转 Monitoring 后恢复。
- 已完成（2026-12-14 19:42）：Yuan 创建细粒度 PAT（XMGO + MangaDock 两仓库 Contents 写）并填入 Codemagic 变量组 github 的 GITHUB_TOKEN（Secret）；codemagic.yaml 同步加 environment.groups 引用 github 组。自动发 Release 全链路随本次 Codemagic 构建验证。免费额度 500 分钟/月 M2，单并发；手动触发，不自动跑。

## 第三十八批（0.6.5-97 已交付，2026-12-14 16:44 Codemagic 构建 Index 2，提交 9d4be72）：三页头像位置统一修复（Yuan 2026-12-14 16:38 真机反馈「三个页面三个位置」，附历史/首页截图）

- 根因：第三十六批三页用了两种定位机制。我的：overlay 挂在 NavigationStack 本体上（坐标系=整屏，top=safeTop，正确，0.5.2 起已验）。历史：overlay 挂在 NavigationStack 内部的内容 Group 上，内容区顶边在大标题栏之下，safeTop 内边距被重复计算，头像落低约 130pt、压住历史第一行（截图实证：头像在第一行右侧）。首页：头像在 fixedHeader 的 44pt 流内行里，与 overlay 两页差几 pt。
- 修法：三页统一为同一机制——overlay 挂 NavigationStack 本体（trailing 16、top=safeAreaInsets.top），与我的逐字相同。历史把 overlay 从内容链挪到 NavigationStack 外；首页 NavigationStack 外包 GeometryReader 并加同一 overlay，fixedHeader 的头像行改为空 44pt 占位行（标题位置不变）。我的未动（它是基准）。
- 附带行为（与我的现状一致）：overlay 在 NavigationStack 层，推入专辑页时头像仍浮在右上；我的自 0.5.2 起即如此，Yuan 未提出异议，先保持三页一致，若介意再收窄。
- 待真机验证：三页切换时头像像素级不动；历史页头像回到标题行右上、不再压第一行；三页点头像开账号页正常；专辑页右上头像浮现是否可接受。
- 出包：Codemagic 构建号取 GitHub 最新 Release+1，0.6.4-97 未发 GitHub Release，故本版 Codemagic 构建号仍为 97（0.6.5-97，版本号不同不影响更新比较）；GitHub 侧本次推送的运行若成功将发 v0.6.5-100，可用已装的 0.6.4 实测更新全流程。

## 第三十九批（0.6.6-97 已交付，2026-12-14 16:54 Codemagic 构建 Index 3，提交 98c3e86）：首页/历史头像删除，只留我的（Yuan 2026-12-14 16:47 定）

- 0.6.5 三页统一机制后 Yuan 真机仍觉位置不对，决定不再纠结对齐：首页与历史的头像按钮删除，账号入口只保留我的页右上头像（0.5.2 起的 overlay，未动）。
- 首页：删 GeometryReader + overlay，fixedHeader 保留空 44pt 栏行（标题高度与历史/我的大标题一致，右上角空着）；波形钮早在第三十六批已删，播放入口仍由 MiniPlayer 与正在播放行覆盖。历史：删 GeometryReader + overlay，回到普通 NavigationStack；本页 loginGuide 的「去登录」sheet 保留。AccountAvatarButton 组件保留（我的页在用）。
- 待真机验证：首页/历史右上角无头像、标题位置正常；我的页头像点按开账号页正常。
- 出包：Codemagic 构建号仍为 97（GitHub 最新 Release 未变），本版为 0.6.6-97；GitHub 侧本次推送运行若成功将发 v0.6.6-101，可实测更新全流程。

## 第四十批（0.6.7-97 已交付，2026-12-14 17:02 Codemagic 构建 Index 4，提交 8b21ac2）：首页改回系统导航栏（Yuan 2026-12-14 16:57 真机反馈两点，附历史/首页截图）

- 问题一：首页顶栏是实心的，其他页是磨砂玻璃。根因：第二十七批的自定义 fixedHeader 用 .background(.background) 不透明底且在 ScrollView 之外，内容被硬切在顶栏下边缘；系统导航栏是毛玻璃、内容从栏下滚过。
- 问题二：默认状态下「首页」标题高度与其他两页不一致（截图量测约差 15pt，首页更高）。根因：手写大标题 Text 与系统大标题的内部边距不同，靠手调 padding 对齐不可靠。
- 修法：首页撤掉自定义顶栏、改回系统导航栏（.navigationTitle("首页")，与历史/我的同一套）。磨砂玻璃、标题高度、滚动折叠三项由系统保证一致，不再手调。代价：标题滚动时会像其他两页一样折叠成小标题（第二十七批想要的「固定不折叠」放弃；当时固定顶栏本就是对 MeloX 的误读，Yuan 真正要的是底栏随滚动收起）。下拉刷新、正在播放行、数据逻辑未动。
- 待真机验证：三页顶栏同为磨砂玻璃、内容从栏下滚过；默认状态三页大标题同高；首页滚动折叠与另两页一致；下拉刷新正常。
- 出包：Codemagic 构建号仍为 97（0.6.7-97）；GitHub 侧本次推送运行若成功将发 v0.6.7-102，可实测更新全流程。

## 第四十一批（0.6.8-97 已交付，2026-12-14 17:09 Codemagic 构建 Index 5，提交 b5a6a0a）：播放失败日志增强 + 地址失效自动重解析（起因：Yuan 17:03 误发 MangaDock ABS 播放 404 截图到本聊天并要求加日志；经核对该失败属 MangaDock 听书、已转交 MangaDock 聊天，本批增强对 XMGO 自身播放问题同样适用）

- 背景：0.6.2 起已有播放运行日志（账号页→运行日志，可导出），本次失败在旧日志里应已有「播放器加载失败」一行（domain+code）。Yuan 尚未导出；本批把日志加细到能定性 404 来源，并顺带做自动恢复。
- 日志增强（仍只记播放、不记敏感信息，URL 沿用 host+path+参数名脱敏）：
  - 解析来源：XmlyClient 解析新取时记 quality、来源（direct 直链 / playUrlList 加密列表 / paid 付费兜底）、候选清单与脱敏 URL；走缓存时记「解析走缓存」+ 脱敏 URL。collectCandidates 候选元组加来源标记。
  - 载入：apply 记来源（预取/新解析）、元数据时长、起始位置。
  - 就绪：readyToPlay 记实际时长 vs 元数据时长（本次截图总时长显示约 47 小时，疑元数据时长口径问题，靠这对数字定性）。
  - 失败：播放器加载失败/播放中断两处改记增强详情——错误本体 + underlying 错误链（2 层）+ AVPlayerItem errorLog 最后一事件（HTTP 状态码、domain、comment、脱敏 URI）+ trackId + 当前位置 + 待 seek 位置。
- 自动恢复：失败判定为地址失效（errorLog 状态 404/410、NSURLError -1100、AVFoundation -11828，含 underlying 链）时，清该集 URL 缓存与预取、重新解析并在原位置重载，每次用户点播/切集只重试一次（staleRetryTrackId 守卫，play/selectIndex 重置）；重试日志记 warn「疑似音频地址失效，重新解析重试一次」。重试仍失败才弹错，文案改中文「音频地址失效，请重试」（不再把 AVFoundation 英文原样抛给用户）。
- 待真机验证：正常播放日志新增「解析新取/载入/就绪」三行且数值合理；再遇播不了时先看是否自动重试成功，失败则导出日志（错误行应带 errorLog 状态码与来源）；三体第二集复播看时长显示与日志里的实际/元数据时长对。
- 出包：Codemagic 构建号仍为 97（0.6.8-97）；GitHub 侧本次推送运行 #103 在 macos-15 池 15 分钟未排上机器失败。Yuan 17:33 批准改池，workflow runs-on 已改 macos-26（提交 1689254，浏览器提交），#104 同样排队超时失败。Yuan 18:14 批准加看门狗：Build IPA watchdog 已部署到 main 分支（提交 84d505d，workflow_run+每 30 分钟 schedule+手动触发；只重跑零执行步骤的排队取消、提交须为分支头、最多 4 次尝试、12 小时内），已把 #104 重跑到 attempt 4。Yuan 19:42 填好 Codemagic PAT（见第三十七批），codemagic.yaml 加 groups 引用后由 Codemagic 构建自动发 Release 验证全链路。改池原因：MangaDock 用 macos-latest（macOS 26 新池）同日三轮 CI 均顺利，macos-15 老池在淘汰中。

## 第四十二批（0.6.9 已编，2026-12-14 20:20 Yuan 定随探针版一起出）：「我的」页顶栏与首页/历史统一

- 问题：三页标题都是系统大标题、静止时一致，但「我的」页的订阅/关注主播切换条（Picker）钉在 VStack 顶部、列表在它下面单独滚动，导致滚动时大标题不收起、顶栏无磨砂玻璃效果；首页/历史是整页滚动，标题收成居中小标题 + 磨砂顶栏（Yuan 20:00 截图：列表滑到底标题仍大号）。
- 修法（已实现、未编）：Picker 改挂内容区的 safeAreaInset(edge: .top, spacing: 0) 悬浮在顶栏下方（.bar 材质底 + 底部分隔线，列表从其下滚过），列表恢复整页滚动，标题折叠与磨砂效果与另两页一致，切换条保持常驻可见。loading/error 空态分支同挂这一 inset，切段不跳动。改动仅 LibraryView.swift 的 content 拆出 segmentPicker，数据逻辑零改动；括号平衡自检通过，本地无编译器，真编译以出包时 CI 为准。
- 状态：已随 0.6.9 出（2026-12-14 20:20 Yuan 定与第四十三批文稿探针同版）。待真机验证：我的页下滑大标题收成小标题、顶栏磨砂与首页/历史一致；切换条常驻、内容从其下滚过不被硬切；切段/下拉刷新/空态正常；头像 overlay 位置不受影响。

## 第四十三批（0.6.9 已编）：文稿探针——用登录态试官方实时文稿接口（Yuan 2026-12-14 20:10 问官方逐句高亮文稿接口，20:20 定编探针版）

- 背景：官方客户端播放页有逐句高亮同步的 AI 文稿。匿名探针结论：静态文稿接口 /revision/track/simple 的 lyric/draft 匿名返回空（凡人仙界篇第1282章、三体前三集均空）；逐句同步端点无公开资料，候选 /mobile/track/subtitle 等匿名多为 404 或超时，疑登录签名专属。
- 实现：新建 Sources/ManuscriptProbe.swift。账号页设置组「运行日志」后加「文稿探针」行（未登录时另有诊断卡，匿名候选可达）。探针页：显示当前曲目，点「开始探针」后顺序试 9 个候选（track/simple 登录与匿名、字幕 POST 签名与未签名、字幕 GET 签名/v2/v1/未签名、移动单集信息匿名），每个独立记结果（状态、字节数、字段清单、脱敏响应头），失败不中断；解析尽力而为（lyric/draft 长度、LRC 与 JSON 时间轴分段识别）；完成后可导出探针报告 txt；解析到时间轴分段时同页出现同步文稿预览（按播放位置高亮、点行跳转）。
- XmlyClient：白名单加字幕三路径（GET/POST）；track/simple 放宽可带 Cookie；attempt 的请求构造抽成 makeURLRequest，新增 probeRawRequest 复用同一构造（单次尝试、返回原始状态与响应体），现有 request() 行为不变。
- 待真机验证：登录态播一集（建议凡人仙界篇第1282章）后跑探针，导出报告；看哪一候选返回非空文稿/时间轴分段，据此定正式文稿功能实现。注意候选若多个超时整轮最长约 3–4 分钟（结果逐个出）。
- 出包：0.6.9，Codemagic 自动发 Release（构建号顺延 98）；Yuan 已装 0.6.8，可实测更新全流程（检查更新→下载→分享 LcSign→覆盖装）。**更新全流程已由 Yuan 于 2026-12-14 20:53 确认实测通过**（App 内更新升 0.6.9、账号数据保留、账号页显示 0.6.9 (98)）。探针第一轮报告（Yuan 20:49 导出，track 461963007）：track/simple 登录态 draft 仍空、无 lyric 字段；POST /mobile/track/subtitle 返回 Tomcat 405（路径存在、不支持 POST）；GET 同路径 400（签名/未签名皆然）；v1/v2 subtitle 404；/mobile/track/{id} lyric 空、isDraft=false。接口疑在 subtitle 路径上、差正确问法，第二轮见第四十四批。顶栏真机问题（Yuan 20:50 录屏）：safeAreaInset 挂法致「我的」页静止时大标题消失、顶栏默认磨砂，修复见第四十五批。

## 第四十四批（0.6.10 已编）：文稿探针第二轮——subtitle 参数变体 + 播放信息转储

- 新增候选 i–r（共 19 个）：subtitle 仅 trackId / 路径式 / device=ios / iOS UA / 带 uid 五种变体；baseInfo 播放响应转储（复用现有加密构造，解密明文后递归扫描 subtitle/lyric/draft/caption/text/manuscript 字段，播放直链脱敏）；/mobile/v1/track/play 同样深扫；网页源 /revision/track/subtitle 带 Cookie；manuscript 两种路径拼法。
- XmlyClient：白名单与签名门加新路径（路径式用正则）；makeURLRequest/probeRawRequest 加 UA 覆盖参数（生产调用不传、行为不变）；新增 probeBaseInfoDump（照 trackInfo 构造、解密回明文交给探针，不折进 Track）。
- 待真机验证：Yuan 跑探针导出报告，看 subtitle 变体哪种不再 400、baseInfo/play 明文里有无文稿字段，据此定正式实现。候选增至 19 个，多超时时整轮最长约 7–8 分钟（结果逐个出）。**探针第二轮报告已定性（Yuan 2026-12-14 21:02 导出）**：subtitle 全部变体仍 400；baseInfo 转储（候选 l）明文 trackInfo 含 `playAIDocUrl`——audiopay CDN 带签名参数（sign/buy_key/timestamp/token/duration）的 .txt 地址，即官方 AI 文稿文件。正式实现见第四十六批。

## 第四十五批（0.6.10 已编）：「我的」页大标题修复——切换条改分区头吸顶

- 问题（Yuan 2026-12-14 20:50 录屏）：第四十二批的 safeAreaInset 悬浮挂法压缩了滚动区顶部安全区，导航栏误判已滚动——静止时大标题消失、顶栏默认磨砂，与历史页不一致。
- 修法：撤 safeAreaInset，两个分段 List 各包进 Section，切换条作分区头靠 plain 样式吸顶（.textCase(nil) + 行内边距清零，.bar 底与分隔线保留）；loading/error 空态改 VStack 顶置切换条。静止时大标题「我的」在、切换条在其下；下滑标题收起、切换条吸顶，与历史页一致。
- 待真机验证：静止大标题恢复；下滑标题收成小标题+磨砂、切换条吸顶位置贴合；切换条上下无多余空隙；切段/下拉刷新/空态正常；头像位置不受影响。**真机结果（Yuan 2026-12-14 21:01 录屏、21:05 圈图、21:06 定性）**：大标题恢复，但切换条区域有几根细线（分区分隔线+条底 Divider）、观感突兀，吸顶时头像亦压分段；Yuan 要求滑动时隐藏切换条。修复见第四十七批。

## 第四十六批（0.6.11 已编）：AI 同步文稿正式功能（探针第二轮定性 playAIDocUrl）

- 接口：baseInfo 解密明文 trackInfo.playAIDocUrl 为带签名参数的 .txt 文稿文件地址（audiopay CDN）。XmlyClient 新增 aiDocURL(trackId:) 复用现有 trackInfo 路径只读该字段；签名 URL 每次现取不缓存。
- 新建 ManuscriptService：下载 txt（CDN 直拉、不带喜马头、20s 超时、4 MiB 上限、UTF-8/GB18030）后宽容解析——JSON 时间轴对象（词级拼行）→ JSON Lines → LRC → SRT → 纯文本行式（起止秒）→ 段落兜底（timed=false）；按 trackId 进程内缓存。
- 新建 ManuscriptView：播放页底部行加「文稿」按钮（评论/文稿/AirPlay/队列四项）；文稿页打开即加载（加载中/暂无文稿/失败重试/成功四态），有时间轴时逐句高亮跟随播放位置、自动滚动居中、点句跳转；无时间轴显示原文段落并注明；自动切集时文稿页跟随重载。
- 探针页加候选 s：转储 playAIDocUrl（脱敏）下载的 txt 原文头 2000 字与解析结果，供按真实格式收窄解析。
- 待真机验证：播一集点文稿，逐句高亮是否跟随、点句跳转是否准；若显示原文段落，导出探针报告（候选 s）看真实格式。

## 第四十七批（0.6.11 已编）：顶栏细线去除 + 切换条随滚动隐藏（Yuan 2026-12-14 21:06 定）

- 去细线：Section 分隔线全隐藏、撤切换条底部 Divider，header .bar 材质与导航栏无缝衔接。
- 滚动隐藏：onScrollGeometryChange 跟踪距顶距离，下滑超 80pt 隐藏切换条（header 只剩 44pt 占位防头像重叠与内容跳变），上滑或回顶部 40pt 内恢复，0.25s 动画过渡；切段复位显示；空态照常显示。
- 待真机验证：顶栏无细线；下滑切换条收起、上滑/回顶出现且不跳；头像不被压；切段正常。

## 第四十八批（0.6.12 已编）：文稿下载 ATS 修复（探针候选 s 真机定性）

- 问题：playAIDocUrl 是 http:// 地址，iOS ATS 拦截明文加载，候选 s 与文稿页下载均失败（Yuan 2026-12-14 21:29 探针报告：ATS secure connection 错误）。
- 修法：aiDocURL 把 http 升级 https（CDN 同路径支持 TLS）；下载传输层失败时回退 http 原地址，Info.plist 加 xmcdn.com 子域名 ATS 例外兜底；HTTP 状态错误（如签名过期 403）不回退、照常提示重试现取。
- 待真机验证：文稿页能打开并逐句高亮；若仍失败，导出探针报告看候选 s 的状态与原文头。

## 第四十九批（0.6.12 已编）：顶栏灰色实心块去除（Yuan 2026-12-14 21:32 截图）

- 问题：第四十七批把 .bar 底铺满整个分区头（含 44pt 占位带），下滑吸顶时占位带渲染成一大块灰色实心底，与导航栏自身的磨砂不一致。
- 修法：占位带改透明（导航栏磨砂与滚过的内容透出），只有切换条行本身保留 .bar 底，磨砂条高度即切换条高度。
- 待真机验证：下滑顶栏无灰块、与首页/历史磨砂一致；切换条隐藏/显示与头像不重叠保持。

## 第五十批（0.6.13 已编）：文稿文件是加密的（探针第四轮）

- 0.6.12 真机：文稿 txt 能下载（264 KB），但内容是 hex 编码的密文（16 字节对齐、8 字节重复片段），文稿页显示空白。已知 XmlyCrypto 密钥（playKey 等）离线试过均解不开，密钥疑似由签名 URL 参数（buy_key/token/sign）派生。
- 探针候选 t：机内用真实参数值做派生×模式电池（md5/原文/hex 等派生 × AES-ECB/CBC、DES、3DES、RC4、XOR），按明文文本分打分，只报胜出派生方式名与明文头，参数值不出机；胜出且分数高时全量解密并走生产解析。
- 生产侧：识别 hex 密文时文稿页改显示「文稿文件已加密，暂时无法解析」，不再渲染 hex 墙。
- 待真机验证：导出探针报告看候选 t 的最佳派生与明文头；若命中，下一批把解密接进生产路径。

## 第五十一批（0.6.14 已编）：切换条灰带去除（Yuan 2026-12-14 21:44 纠正）

- Yuan 新老对比纠正：没有整条灰底的是老版，0.6.12 静止时切换条后仍有一条灰带（第四十九批只去掉了占位带的底，切换条行自身的 .bar 还在）。助手上一条说反了，已纠正。
- 修法：切换条行背景改列表同色（systemBackground）：静止时与页面融为一体，吸顶时遮住滚过的行、不再有灰条。
- 待真机验证：静止无灰带；下滑吸顶无灰块、切换条收起/回来顺滑、头像不重叠。

## 第五十二批（0.6.15 已编）：文稿解密电池第二轮

- 第一轮报告（21:46）：最佳 md5hex16(duration)+RC4 文本分 0.55，属噪声，未命中；baseInfo 无密钥字段；公开渠道无 playAIDocUrl 解密资料（GitHub 代码搜索 0 结果）。
- 第二轮扩围：sha1/sha256 与 base64 派生、uid/albumId 参与、盐组合、参数派生 IV 变体、XTEA（8 字节分组对齐嫌疑）、字面量兜底键、UTF-16 明文评分与全量解析兜底。
- 待真机验证：导出探针报告看候选 t 最佳派生与明文头。

## 第五十三批（0.6.16）：顶栏高度对齐老版（Yuan 2026-12-14 22:17 对比截图）

- 问题：新版静止时切换条比老版低一截——第四十七批的 44pt 占位带在静止时也占着，把切换条推低 44pt。
- 修法：占位带高度随滚动前 44pt 生长（bandHeight = clamp(距顶距离, 0, 44)）：静止时为 0、切换条紧贴大标题（老版高度），吸顶前长满 44、切换条仍在头像行下方；切段复位 0。
- 待真机验证：静止高度与老版一致；下滑吸顶不压头像、切换条收起/回来不跳。

## 第五十四批（0.6.16）：文稿解密破解（官方安卓包逆向）

- 第二轮电池仍未命中（最佳 0.57 噪声）。改走官方安卓 APK（9.4.86.3）静态分析：AiDocLoader → util/cn.decryptContent → EncryptUtil 原生库 libencrypt.so；密钥由原生代码从 assets/drawable/x_m.png 尾部 base64 载荷解出。Unicorn 模拟执行原生库取到密钥：read_asr_track_key = "xmly&asr&track&2022@#$%^&"，解密为 DES/ECB/PKCS5（DESKeySpec 取前 8 字节 "xmly&asr"）。用真机下载的密文样本验证：明文为 JSON 数组 [{start,end,text,wordPieces:[{start,end,word}]}]（毫秒），与官方逐字高亮一致。
- 生产侧：ManuscriptService 下载后识别 hex 密文 → DES 解密 → AIDoc 专用解析（词片挂回句子）；文稿页当前句按词片逐字高亮（正在读的词加粗），其余句保持原样；解密失败提示重试。
- 探针页保留未动，文稿验通后再议去留。
- 待真机验证：文稿页打开即逐句/逐字高亮跟随、点句跳转、自动切集跟随。

## 第五十五批（随 0.6.17 出）：删除文稿探针页

- 文稿正式功能已通（第五十四批），探针页使命结束。Yuan 问解密账号风险后定：下一版删探针页，先记着，与顶栏对比图调整同版出。
- 删除范围：探针页 UI 与候选 a–t、账号页「文稿探针」行、探针专用客户端方法（probeRawRequest/probeBaseInfoDump）与字幕路径白名单（仅探针用）。保留并迁移共享件：TimedLine/TimedWord 移入 ManuscriptService，parseLRC 并入 ManuscriptService，timeText 移入 ManuscriptView。

## 第五十六批（随 0.6.17 出）：到底部继续下滑页面抽搐（Yuan 2026-12-14 22:58 录屏）

- 问题：滑到底部继续下滑（橡皮筋过冲）时页面抽搐——过冲回弹让滚动距离来回摆，切换条反复藏/显，每次藏显改变分区头高度又反过来移动滚动距离，形成抖动循环。
- 修法：过冲区（距顶距离超过最大可滚距离或小于 0）冻结切换条显隐状态；显隐切换加 12pt 行程迟滞（距上次切换不足 12pt 不再切换）；回顶 40pt 内仍立即显示。
- 待真机验证：到底继续下滑无抽搐；正常下滑藏、上滑显保持。

## 第五十七批（随 0.6.17 出）：关注的主播首切不显示、刷新报 CancellationError（Yuan 2026-12-14 22:59 录屏）

- 现象：第一次切到关注的主播显示「暂无关注」；下拉刷新报加载失败（Swift.CancellationError error 1）；点重试第三次正常。
- 根因：页面 1 加载的等待任务会被 SwiftUI 取消（切段/内容分支切换时 .refreshable、.task 的等待者被取消），取消传导进网络请求并被当作加载失败展示；同时 isLoading 是共享标志、加载被并发调用挡下时为 false，未加载完就先渲染了空状态。
- 修法：页面 1 加载改为非结构化任务并按段合并并发调用（等待者取消不影响加载本身）；CancellationError/URLError.cancelled 永不展示为失败、段保持未加载以便下次重试；内容区改为「该段尚未成功加载过就转圈」，空状态只在加载成功且确实为空时出现。
- 待真机验证：首切关注的主播直接出列表（或先转圈后出列表）；下拉刷新不再报错。

## 第五十八批（随 0.6.17 出）：下滑磨砂高度统一其他页面（Yuan 2026-12-14 23:01 对比图）

- 问题：我的页下滑后磨砂玻璃区域比历史页高一截——44pt 占位带（哪怕透明）把顶部磨砂区撑高了 44pt。Yuan 定：统一成其他页面高度；若头像按钮因此异常，就下滑时隐藏头像、回顶部随大标题恢复。
- 修法：占位带整体去掉；切换条在分区头吸顶前隐藏（下滑超 48pt），只在回顶部 40pt 内随大标题恢复显示。吸顶时分区头高度为 0，磨砂只剩导航栏本身、与历史/首页一致。切换条在够到头像行之前就已隐藏，头像不会被压、无需隐藏头像（中途上滑不再唤出切换条，回到顶部才出现）。
- 待真机验证：下滑磨砂高度与历史页一致；头像不重叠；回顶部切换条与大标题一起恢复；到底抽搐修复（第五十六批）保持。
- Yuan 23:03 圈图确认口径：切换条在滑动过程中（上滑下滑都不）不显示，只和大标题一起在顶部显示——与第五十八批实现一致（下滑超 48pt 隐藏、回顶部 40pt 内恢复），无需再改。

## 0.6.17-115（2026-12-14 23:18 交付）

- 内容：第五十五至五十八批（删探针页、到底抽搐、关注主播加载、磨砂统一+切换条只随大标题显示）。提交 7db6588（推送）+ 52f215c（删 ManuscriptProbe.swift）+ 37e4ad7（编译修复：inFlightLoads 任务标注 Task<Void, Never>，首编 Index 16 因 ()? 与 Void 不匹配失败）。Codemagic Index 17 成功，Release v0.6.17-115；IPA 已验 0.6.17/115、喜马 Lite、audio 后台、无 PlugIns、探针文案不在包内，sha256 218ced3f…，存 dist/XMGO-v0.6.17-115.ipa。
- 待真机验证：到底继续下滑无抽搐；首切关注的主播直接出列表、下拉刷新不报错；下滑磨砂高度与历史页一致、切换条只在顶部出现、头像不重叠；账号页无文稿探针行；文稿功能不受探针删除影响。

## 第五十九批（0.6.18）：关注主播转圈不止 + 预取超时不重试（Yuan 2026-12-15 08:29 截图+日志）

- 问题一：关注的主播停在「加载中…」。客户端重试环在弱网下可跑约 2 分钟（25s 超时×5 次+退避），且加载若无错误地死掉（取消被吞）界面会一直转圈。修法：转圈只在该段确实在加载时显示；加载超 30s 先给出「加载超时，请重试」（加载继续，迟到成功自动换列表）；取消自动重试一次；既未加载又不在加载时显示重试页，永不无限转圈。历史页同口径。
- 问题二：08:21 切到第1331章（预取件，8 分钟前解析）报 NSURLError -1001 超时、播放停在警告态。预取的签名地址老化，且超时不在地址失效自动重试的判定内。修法：预取超过 3 分钟弃用重解析；加载超时（-1001）纳入自动重解析重试一次。
- 待真机验证：弱网下关注主播 30s 内出列表或出重试按钮；预取切集不再超时停播（或自动重试成功）。

## 第六十批（0.6.19）：关注主播加载不出的真因修复（Yuan 2026-12-15 08:32 纠正：与信号无关、WiFi 下也不行；播放失败是另一时间的事）

- 定性：0.6.16 时视图任务的取消会打断请求重试环里的长睡眠、把错误抛出来（22:59 的 CancellationError 即此），手动重试时限流窗口已过所以第三次成功；0.6.17 把加载改成不受取消的独立任务后，若网页源返回 429 且 Retry-After 很长，重试环会按冷却时长整段睡眠（retryAfter 数值无上限、两处 sleep 无上限），加载既不成功也不报错，转圈无止境。匿名探针实测该接口本身 0.7s 正常返回，问题在客户端重试环。
- 修法：Retry-After 上限 60s；重试环两处睡眠上限 5s（醒后重打、429 计入失败次数，5 次后抛「请求过于频繁」）；下拉刷新/重试时在途加载超 35s 直接取消重开，不再合并到卡住的任务上。
- 0.6.18（第五十九批）已编好未交付，被本批取代直接出 0.6.19（含第五十九批全部内容）。
- 待真机验证：关注主播直接出列表；若仍失败，看错误文案（限流会显示「请求过于频繁」）回报。

## 第六十一批（已备好、待编，拟随 0.6.20 出）：预取改临近播完才解析，保住秒切（2026-12-15 上午主动复核第五十九批副作用）

- 问题：第五十九批给预取加了 3 分钟过期弃用，但预取是在每集刚开始播时就解析下一集的，一章普遍十几分钟——预取几乎必然过期被弃，切集改走现场重解析（约 1–2 秒停顿），预加载下一集的秒切效果实际没了。可靠性对了，手感亏了。
- 修法：预取改由 0.5s tick 驱动、临近有效结尾（片尾调整后，与播完判定同一口径）约 90 秒（按倍速折算的实际时间）才开始解析，地址到切集时仍新鲜；3 分钟过期弃用保留作兜底。长暂停把预取放陈（超 150s）时自动刷新重解析；定时关闭设为播完本集停时不预取（取消定时后 tick 会补上）；加在途标记防 tick 重复发起解析（避免重复请求招限流）。手动点下一集（不在预取窗口内）与现行行为一致，现场解析。
- 状态：代码已在本地备好（PlayerEngine.swift，未推送、未构建、版本号未升），等 Yuan 点头再编 0.6.20；真机待验：长章节自动切集无停顿、日志「载入 来源=预取」；临近结尾暂停几分钟再续播切集仍正常；播完本集停的定时下不预取。

## 第六十二批（0.6.20）：关注主播加载不出的真根因（Yuan 2026-12-15 09:09 回退对比：0.6.9 正常、之后一直有问题）

- 对比 0.6.9 与 0.6.10 的 LibraryView：加载逻辑未变，变的只有顶栏结构——0.6.9 切换条在 safeAreaInset（视图身份稳定），0.6.10 起切换条进了各段 List 的分区头与转圈/错误分支。段加载一直靠切换条上的 onChange(of: segment) 触发；切段时旧切换条随分支切换被替换、onChange 不触发，新切换条出现时 segment 已是新值也不触发——关注段（段 2）的首次加载从 0.6.10 起根本没启动过（0.6.16 录屏首次切换闪「暂无关注」、下拉刷新才出列表即此；0.6.17 的 hasLoaded 转圈门让它变成无限转圈；第五十九/六十批的看门狗与限流封顶只是兜底，没碰到这个触发问题）。订阅段靠 body 的 task(id: 登录态) 触发故一直正常。
- 修法：段加载触发移到 body 稳定层 Group 的 task(id: segment)，切段必触发；切换条 onChange 只保留复位 pickerHidden。仓库合并逻辑不变，重复触发无害。
- 本版含第六十一批（迟预取保秒切，Yuan 未及选先编还是攒着——缺陷修复直接出包，随本版一并交付）。
- 待真机验证：首次切到关注主播直接出列表（无需下拉刷新）；自动切集秒切无停顿；顶栏磨砂与切换条显隐（第五十八批）。

## 第六十三批（0.6.21）：关注主播列表滑动掉帧（Yuan 2026-12-15 09:20 录屏；订阅段丝滑）

- 根因：图片缓存的同步命中路径在视图初始化时于主线程读盘并整图解码。主播头像是 coverPath 大图原图，每行出现都要解一张大位图、还挤爆 80MB 内存缓存反复重解，滑动必掉帧；订阅封面是接口小图且多已被首页缓存，故丝滑。
- 修法：同步路径只查内存；读盘与解码移到后台并按显示尺寸降采样（CGImageSource 缩略图、立即解码）：列表行 46pt→256px、播放大封面 1200px、主播横幅 1024px、其余默认 512px；内存缓存键带尺寸档。原始字节路径（氛围取色、锁屏封面）不变。
- 待真机验证：关注主播滑动与订阅一样丝滑；头像/封面清晰度无可见下降（播放页大封面重点看）。

## 第六十四批（0.6.22）：文稿简化版歌词风（Yuan 2026-12-15 09:25 选「先做个简化版看看：大字当前句+邻句模糊+逐字高亮」，参考 Apple Music 歌词录屏）

- 文稿页（仍为 sheet）改歌词风：当前句 title3 大字全亮，逐字卡拉OK（已读 92% 亮、当前字加粗全亮、未读 42% 亮）；邻句按距离逐级变淡+模糊（±1: 55%/1.2、±2: 38%/2.5、±3: 27%/4、±4–8: 20%/6、更远只淡不糊）；去掉时间戳列与强调色底；上下各留 240pt 空白使首末句可居中；点句跳转、自动滚动居中、切集跟随不变。逐字辉光未做（Text 拼接不支持逐字阴影），完整版（封面缩角、控制淡出）待简化版真机效果确认后再定。
- 待真机验证：当前句大字与邻句模糊层次、逐字跟读节奏、长句折行观感、点句跳转、滚动流畅度（模糊行性能）。

## 第六十五批（0.6.23）：文稿改播放页内嵌层（Yuan 2026-12-15 09:35：「不单独弹出一个页面，做成跟弹章节列表一样的逻辑」，附 Apple Music 录屏）

- 文稿不再弹 sheet：与队列同构的常驻层进封面区，点底部文稿钮切换——封面飞到左上角 56pt 小图槽、标题/专辑名跟在旁边，文稿占满封面区，进度/播放/音量/底栏全保留；再点文稿钮封面飞回。队列与文稿互斥（开一个关另一个）；文稿钮开启态为白色实心圆（同队列钮）。标题行在文稿模式淡出（高度保留、布局不动）。
- 文稿层白字配色（播放页深色背景）；只在首次打开或打开状态下切集时才请求文稿（打开播放页本身不增加请求）；打开时自动滚到当前句；加载/暂无/失败重试三态在层内呈现。sheet 版 ManuscriptView 删除，改为 ManuscriptPane。
- 待真机验证：封面飞入飞出与标题衔接、文稿层与队列层切换、切集跟随、文稿钮状态、关闭文稿后封面呼吸/回弹正常。

## 第六十六批（0.6.24）：文稿上下边缘渐变（Yuan 2026-12-15 09:50 截图：效果可以，上下交汇处过渡太生硬）

- 文稿滚动区（有时间轴与无时间轴两路）加上下渐变遮罩：顶部 7% 与底部 10% 区间内文字渐隐，不再在与顶栏/控制区交界处硬切。
- 待真机验证：渐变范围是否合适（太长/太短可调比例）。

## 第六十七批（0.6.25）：内嵌文稿三处细节（Muse 复核第六十五批发现，Yuan 2026-12-15 09:54 逐项定）

- 队列与文稿互切时封面缩跳：飞行动画原挂 paneOpen（互切时恒真、不触发）。Yuan 定「统一 56pt」：队列头小图槽由 72pt 改 56pt 与文稿槽一致，互切封面不再变尺寸；动画同时改挂 showQueue/showManuscript 两旗，位置变化也走飞行动画。
- 文稿模式下标题行「···」菜单不可达：Yuan 定「没有了也不影响」，不往文稿顶栏加菜单（淡出的标题行保留 accessibilityHidden）。
- 切集瞬间闪上一集文稿：切集与打开时立即落加载态，不再闪旧行（Yuan 定「要修复」）。
- 本版含第六十六批渐变（0.6.24 已编未单独交付，直接装本版）。
- 待真机验证：队列↔文稿互切封面无跳变、切集不闪旧文稿、渐变范围。
- 真机结果（Yuan 2026-12-15 10:28）：三项均过，「这个需求也完成了。暂时没有发现问题」——文稿线收尾。逐字辉光与控制自动淡出未再要求，不主动推进。剩余待验（顺手测到再说）：自动切集秒切（第六十一批）、顶栏磨砂与历史页一致、播放页封面清晰度。

## 第六十八批（0.6.26）：切集加载失败自动恢复（Yuan 2026-12-16 08:24 发日志）

- 日志实证：08:10 切到第1337章，08:22:43 播放器加载失败（AVFoundation -11800 / OSStatus -12792 媒体服务重置），不在既有自动重试集合内，播放直接停。08:04–08:05 另有四次缓冲中断（恢复播放后网络抖动，自行恢复）。
- 修复：自动重解析重试集合扩围（-11800、-12792、-1005 断连加入）；集末 3 秒内失败按播完处理直接切下一集，不再在章缝停播报错。
- 待真机验证：长时间连续播放切集不再停；日志出现「重新解析重试一次」或「集末加载失败，按播完处理」即恢复生效。

## 第六十九批（0.6.27）：空白死区修复（跨项目审计，Yuan 2026-12-21 18:43 批准「其他项目都修复编新版本」）

- 历史页收听历史行补 .contentShape(Rectangle())：List 内 plain Button 只认 label 内容，行右侧空白与上下留白原为死区。
- 小图标键命中扩到 44pt（字形不变）：播放页上一集/下一集（36pt 字形）、迷你条播放/下一集（20pt/body 字形）、首页正在播放行播放键（22pt 字形）；frame+contentShape，布局由 Spacer 吸收。
- 待真机验证：历史行整行可点；三个小键手感；迷你条高度无异常。

## 第七十批（0.6.28，本地备好未推送，26 号续签判读后与 0.6.27 一起装）：超时多次重试

- 2026-12-24 晚蜂窝网络到音频 CDN（audiopay.cos.tx.xmcdn.com）持续超时 -1001（Loon 记录证实：全程 DIRECT、接口正常、媒体连接挂死/无记录），单次自动重试不够，20:38 切集重试后 20:43 再超时停播。
- retryAfterStaleURL 改为每集最多 3 次：立即、4 秒、10 秒退避；退避期间暂停/切集/新载入自动取消；readyToPlay 成功清预算；暂停/停止/切集/新队列清预算。
- 重试耗尽提示区分：超时显示「网络连接超时，请重试」，其余仍「音频地址失效，请重试」；日志文案改「重新解析重试（第N次）」。
- 待真机验证：弱网下切集失败能自动接上（日志出现第 2/3 次重试后就绪）；退避中手动暂停不被自动拉起。
