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
