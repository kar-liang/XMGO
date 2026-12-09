# XMGO → SwiftUI + 液态玻璃 精简移植清单

> 前提（2026-12-09 定）：Yuan 有喜马拉雅会员，不需要跳广告/免费听；只用自己的会员账号登录播放。
> 目标：iOS 26 only、SwiftUI 原生 Liquid Glass、GitHub Actions 出未签名 IPA、LcSign 自签。
> 源项目：juzinailao/XMGO（Flutter，main @ 3a28338），lib + ios/Runner 共 74,100 行（Dart 73,536 + Swift 564），105 个 Dart 文件。
> 注：原代码每个函数都塞了 AppLog trace 样板，实际业务密度低于行数看上去的样子；下表行数为原文件行数，仅作相对规模参考。

## 一、一期必移植（MVP 主线：登录 → 浏览/搜索 → 专辑 → 播放 → 书架/历史）

### 1. 数据模型
| 原文件 | 行数 | Swift 对应 | 说明 |
|---|---|---|---|
| models/xmly_models.dart（取子集） | 845 | Models.swift（Codable） | 只取 Album、Track、SearchPage、AlbumPage、Credentials、ResolvedAudio；**砍 Quota**（额度模型，见第三节） |

### 2. 加密（全量移植，一行不能错）
| 原文件 | 行数 | Swift 对应 | 说明 |
|---|---|---|---|
| api/xmly_crypto.dart | 241 | XmlyCrypto.swift | ① play/duration 的 AES-ECB 加解密——CryptoKit 不支持 ECB，走 CommonCrypto；② `paidMediaUrl`：付费/会员专辑靠 fileId+ep 用内置密钥拼真实播放地址，**会员听付费专辑正靠它，属于必移**；③ md5 类签名工具随用随取 |

### 3. 网络核心（只取子集）
| 原文件 | 行数 | Swift 对应 | 取舍 |
|---|---|---|---|
| api/xmly_client.dart | 2,939 | XmlyClient.swift | **取**：request/_attempt（签名、Cookie、重试）、search/searchAlbum、albumOverview/album（专辑目录分页）、track()（playpage/baseInfo 解析）、resolve() 精简版（playUrlList 直链优先 + paidMediaUrl 兜底 + 简单 URL 过期缓存）。**砍**：_activity/queryQuota/debitSeconds/cachedPrepaidAudio 及整套 prepaid 租约校验（免费额度系统）、URL 缓存的授权租约逻辑、fetchManuscript（一期砍，二期） |
| api/xmly_experience.dart（取子集） | 1,110 | HomeService / LibraryService | **取**：home（首页流，含过滤 adInfo 广告卡）、subscriptions、favorites、isFavorite/isSubscribed、setFavorite/setSubscribed/setLiked。**二期**：albumSimilar、albumIntroduction、albumSkipRecommendation |
| api/xmly_discovery.dart + xmly_browse.dart + xmly_ranking.dart | 833+165+142 | DiscoveryService.swift | 分类频道、分类专辑列表、热门榜单，撑「发现」页 |
| api/xmly_catalogue.dart | 325 | 并入 XmlyClient | 专辑内定位某集（深链/续播定位用） |
| api/xmly_history.dart | 342 | HistoryService.swift | 官方收听历史同步 |
| services/official_progress.dart（取核心） | 468 | ProgressSync.swift | 播放进度上报官方 + 拉取续播点；本地进度存 UserDefaults/文件即可 |

### 4. 登录与账号
| 原文件 | 行数 | Swift 对应 | 说明 |
|---|---|---|---|
| api/xmly_login.dart | 737 | LoginService.swift | 短信验证码登录全流程：sendSms/verifySms、nonce、deviceId 生成；Credentials 存 Keychain |
| pages/geetest_dialog.dart | 678 | GeetestSheet.swift | 极验验证改 WKWebView 弹层，**躲不掉、必须 1:1 复刻触发与回填流程** |
| services/account_service.dart（取子集） | 1,352 | AccountStore.swift | 只取单账号：会话恢复、Cookie 罐持久化、登出。**砍多账号**（account_profiles.dart 一并砍，一期单账号） |
| storage/credential_store.dart + flutter_credential_store.dart | — | Keychain | 接口语义照搬，实现换原生 Keychain |
| storage/app_storage.dart（取子集） | 499 | SettingsStore.swift | 只存设置项与续播位置；config_archive（备份导入导出）一期砍 |

### 5. 播放器
| 原文件 | 行数 | Swift 对应 | 说明 |
|---|---|---|---|
| services/player_service.dart | 4,308 | PlayerEngine.swift（目标 ~700 行） | AVPlayer 封装：队列、下/上一集、进度、断点续播、播放结束自动下一集。原文件大量状态机是为 Flutter/audio_service 桥接服务的，原生不需要 |
| models 里的 PlaybackQueue | — | PlayerEngine 内 | 队列模型随模型层移植 |
| services/playback_policy.dart（取设置模型） | 561 | PlaybackSettings.swift | 倍速、跳过片头片尾秒数、快进/快退步长、循环模式——设置结构照搬，执行逻辑重写 |
| services/system_media_service.dart | 558 | NowPlaying.swift | MPNowPlayingInfoCenter + MPRemoteCommandCenter（锁屏/耳机/AirPods 控制） |
| ios/Runner/IosAudio.swift | 302 | 参考复用 | 原生音频会话配置（后台播放、打断恢复）已有现成实现可参照 |
| pages/player_panel.dart（取子集） | 3,200 | PlayerView.swift + MiniPlayer | 取：进度条、播/停、下/上一集、队列面板（player_queue_panel 566）、倍速（playback_speed_control 307）、定时关闭、跳过片头片尾入口。**砍**：playback_volume_control（323，iOS 用系统音量）、自定义音量/主音量双层模型 |
| services/media_pipeline.dart | 496 | 砍 | 试听/额度相关的媒体准入管道，会员直链播放不需要 |

### 6. UI 页面（一期）
| 原页面 | 行数 | SwiftUI 页面 | 说明 |
|---|---|---|---|
| shell_page.dart | 285 | RootTabView.swift | 三 Tab：首页 / 发现 / 书架；iOS 26 TabBar 自带液态玻璃，悬浮 MiniPlayer 贴底 |
| home_page.dart + home_* 组件（5 个） | ~2,100 | HomeView.swift | 推荐流、榜单区、分类入口；头像入口打开账号侧栏（account_drawer 360 → 侧栏精简版） |
| discovery_browse_page.dart | 1,662 | DiscoveryView.swift | 分类浏览，取列表主干，筛选项精简 |
| album_search_page.dart | 730 | SearchView.swift | 搜专辑/声音/主播 |
| catalogue_page.dart | 4,597 | AlbumView.swift（目标 ~800 行） | **全仓最大页**：专辑详情+分集分页列表+播放全集。一期只做封面/简介摘要/分集列表/集播放与收藏订阅；相似推荐、长简介、评论入口二期 |
| listening_page.dart | 2,485 | LibraryView.swift（目标 ~700 行） | 书架：收藏、订阅更新、收听历史（含 showHistory 模式）、书签列表；书签备注编辑等细节二期 |
| account_page.dart（取子集） | 1,288 | AccountView.swift | 账号信息、会员状态展示、登出；听时统计精简 |
| settings_page.dart + playback_settings_page.dart（取子集） | 528+2,029 | SettingsView.swift | 只留播放设置（倍速默认值、跳过片头片尾、定时）和外观（浅/深/跟随系统） |

### 7. 工程与打包
- XcodeGen 工程（沿用 HayDay 助手 / GTA6 助手路线）：Bundle ID 待定（建议 com.karliang.xmgo），最低 iOS 26，SwiftUI + .glassEffect
- 图标：沿用原项目 XMGO-1024.png（AGPL 许可下注明出处）
- GitHub Actions：macos-26 + Xcode 26 出未签名 IPA，LcSign 自签安装
- 字体：原项目 HarmonyOS Sans SC 不跟，系统字体即可

## 二、二期再补（不进 MVP）
| 模块 | 原行数 | 内容 |
|---|---|---|
| 评论 | xmly_comments 866 + track_comments_panel 1,173 + album_reviews_page 1,280 | 声音评论（看/发/赞/删）、专辑评价 |
| 主播 | xmly_anchor 756 + anchor_page 1,895 + anchor_following_page 441 | 主播主页、关注/取关、关注列表 |
| 下载 | download_service 3,968 + download_page 3,276 + album_bulk_download_page 1,782 + download_settings 715 + download_paths 654 + auto_download 577 | 完整下载体系（含批量、自动下载）。如要做，先只做「单集原文件缓存」小版本 |
| 文稿 | fetchManuscript + manuscript_reader 501 | 声音文稿阅读 |
| 备份 | backup_page 383 + config_archive 797 | 配置导入导出 |
| 主题 | theme_color_editor 529 + theme 669 | 自定义主题色 |
| 专辑增强区 | album_introduction / album_similar_section / album_action_bar | 长简介、相似推荐 |
| 许可证页 | licenses_page | 开源许可证展示（公开发布前必须补，见第四节） |

## 三、整块砍掉（会员前提下不需要）
| 模块 | 原行数 | 为什么砍 |
|---|---|---|
| 免费额度系统：xmly_client 里的 _activity/queryQuota/debitSeconds/cachedPrepaidAudio + models 的 Quota + xmly_crypto 的 activitySignature | 散布 ~800+ | XMPlus 沿用的「做活动赚听时额度」体系，会员无限听，用不上；砍掉后 resolve() 只剩直链+paidMediaUrl 两条路。⚠️ 更正（2026-12-09 对拍时 grep 实证）：freshTicket **不在此列、必须移植**——它与额度代码同文件，但实际是 _attempt 给每个签名请求加的 x-tk 头，baseInfo 播放请求也走它，已随加密层一并移植 |
| services/media_processor.dart | 1,820 | ffmpeg 转码后处理（下载转 mp3/m4b 等），一期不做下载转码 |
| services/audio_cache.dart | 2,081 | 预缓存/分块缓存体系，在线流播 + AVPlayer 自带缓冲足够 |
| services/usage_ledger.dart | 1,218 | 听时记账（配合额度扣费），会员不需要记账 |
| Android 相关：android_background_service 544 + android_platform 283 + media_processor 的 Android 分支 | 827+ | 纯 iOS 项目 |
| 日志体系：app_log 1,422 + http_log_* 405 + webview_log 387 + log_export | ~2,200 | 原项目排障用；Swift 版只留 os.Logger 轻量日志 |
| 玻璃组件库：common/widgets/glass_* 等 | ~1,000 | Flutter 仿玻璃组件，SwiftUI 原生 .glassEffect 替代 |
| app_runtime / close_sequence / app_shutdown_overlay 等 | ~1,500 | Flutter 运行时脚手架，原生生命周期替代 |
| 多账号：account_profiles + account_service 的多账号部分 | — | 一期单账号（自己的会员号） |

## 四、移植前必须先验证的 3 件事（按顺序）
1. **登录链路**：✅ 已验证（2026-12-09，Swift 重写版 v1.0-3 真机）：Yuan 实测短信登录时弹了图形验证（极验），验证通过后成功登录——触发与回填流程均正确。
2. **会员付费专辑的播放地址**：登录后挑一本付费会员专辑，验证 playpage 返回 + paidMediaUrl 拼链能播全集（而非试听片段）——验证会员权益在第三方接口下完整可用。
3. **签名对拍**：xmly_crypto 的 AES-ECB 与 paidMediaUrl 各准备 2–3 组原版输入/输出样本，Swift 实现逐字节对拍一致后才算过关。

## 五、规模小结
- 一期实际要动的原代码约 12,000 行（分布在上表），其中近半是 UI，SwiftUI 写回来显著更短；预计 Swift 总量 ~6,000–8,000 行。
- 二期模块约 20,000 行原代码，按需逐个补，不阻塞一期使用。
- 砍掉部分约 12,000 行以上，含全部额度/转码/缓存/日志/Android 脚手架。

## 六、许可注意
- XMGO 为 AGPL-3.0：重写版若公开发布，须同样 AGPL 开源并保留 NOTICE/原始声明；仅自签自用则无分发义务，但仓库建议仍保留许可证文件与出处说明。
