# HANDOFF
- 2026-12-26 许可证变更：本项目改以 PolyForm Noncommercial 1.0.0（非商用）+ 排除 Anthropic 附加条款提供，见 LICENSE；此前以 GPL 取得的副本仍按 GPL 授权（适用时），第三方组件按各自许可证。

MC音乐工坊交接时间线，倒序（最新在上）。每批干完往顶部记一笔：日期、版本、干了什么、证据/出处。

## 2026-12-26 · v27.8.6 顶栏改原生组件重构（iOS build104 / 安卓 vc70，本地提交，未推送、未构建、真机未验）

- 背景：kotiya 否决去玻璃朴素条（「不行，那你给我把玻璃取消了」），随后指示「原生应用你去用原生组件重构一下不就行」。
- 顶栏：分段改 UISegmentedControl（UIViewRepresentable 桥接，系统液态玻璃、全段原生命中、段宽 64×3 高 48 同原尺寸）；左右钮改原生玻璃 UIButton（UIButton.Configuration.glass()），左钮挂 UIMenu（排序三档勾选/歌单工具/音色/视图一项不少，updateUIView 重建保勾选态最新）；不自研玻璃模拟层，删朴素深色条/confirmationDialog。保留点中震动、状态桥 collectionBinding、内容瞬时切换、空态明示、关于页构建号、播放双链残留修复全部。
- preflight 门8改断言原生组件（UISegmentedControl/glass configuration/UIMenu/震动），顶栏区禁自研玻璃层与朴素条残留。
- 未验：真机全部；iOS 类型检查靠 Groundbox 首跑（UIButton.Configuration.glass() 为 iOS 26 API）；原生分段/玻璃钮观感与浅色模式待真机终审。

## 2026-12-26 · v27.8.6 顶栏核弹朴素化+播放双链残留整批（iOS build104 / 安卓 vc70，本地提交，未推送、未构建、真机未验）

- 背景：27.8.5 双包（安卓 #81/iOS #171）真机曲库分段仍点不动、播放仍有问题，kotiya 不提供症状。
- 顶栏：呈现路径全追踪无浮动窗口/拖动区/覆盖层（多窗口已删只剩枚举）；分段改朴素 HStack+Text+onTapGesture+contentShape 全段命中+点中必震，左菜单改 confirmationDialog、右钮朴素化，撤内容转场动画；关于页显构建号；歌单/专辑空态明示；preflight 门8改断言朴素结构。
- App 播放残留 12 项全修：搜索封面指纹后台、Studio/Dock/搜索准备态图标、入口统一单 load、SF2 看门狗开工计时、睡眠定时真出声装表、起播失败清状态、通道音量乘子口径、切歌串行代际闸门、工具面板 resume 不预记最近、随机接管队列、菜单点当前曲不重载、试听吃主音量，双端对齐。
- MC 函数残留 6 项全修：实际函数名带内容哈希+注入清同名旧包、playsound 语法解析、时长不截尾+结束语错 tick+曲名限长、邻接维度/朝向、tick 单行门控 dispatch、摊开不级联+同音合并+量大警告，双端对齐。
- 证据：preflight quick 全过（含离线模拟门，样本 47,567 音）；安卓工坊子集 Kotlin 编译+自检通过；iOS Swift parse 通过。不宣称真机已好，真机判读：点分段先听震。

## 2026-12-26 · MC 函数链审计残留修复批（未升版、未提交、未构建、真机未验）

- 同名跨包：实际函数名=净化名+内容短哈希（同曲名不同内容不再同名双跑时钟）；注入扫描存档 behavior_packs，工坊同名旧包整包移除+注销，外来包只删同名函数族+剪 tick.json 并警告，双端对齐。
- playsound 解析：按语法分词（selector 含空格/引号、混合坐标、带引号声音名小写化、声音名限 [a-z0-9_.\-:]）；安卓 isPlaysound 子串误判改首词判定。
- 时长：duration=max(摊开后最后音,原曲时长) 不截尾；100% 活动栏与结束语错开一 tick；曲名限长 48、剥 §/换行/控制符。
- 邻接重建：RawBlock 带维度+facing（子区块 palette facing_direction 二次扫描，含维度 0 显式键），走链按朝向、维度隔离，朝向缺失警告不失败。
- tick 常驻：两行目标初始化+单行门控 dispatch 到 _sched，没播不全量求值。
- 24/tick 摊开：同 tick 同音能量合并、主音钉原 tick 伴奏优先顺延、不级联挤后音，摊开量大警告带移位/最大顺延数字。
- 证据：离线模拟 Infinity Heaven 原始 47,567 音、最后音 146.977s/gameTick 2945、峰值 927/tick；摊开旧级联移位 39,487→新 16,289（近似去重 28,305 口径 11,057→3,711，最大顺延变大已明示警告）；安卓工坊子集 Kotlin 编译+McPlaysoundScanSelfCheck 通过；iOS Swift parse 通过；preflight quick 全过。真机（网易/国际）未验，不宣称已好。

## 2026-12-26 · v27.8.5 播放双链合并修复批（本地提交，未推送、未构建）

- MC 函数：语法贯通双形态、包 UUID/版本内容哈希三处同步、统一节拍基准、警告进回执/生成预览真调用、时钟覆盖率+压扁明示、一步注入 level.dat 开关、start 清理/stop 只停执行者、曲名优先级、重进差值同步、音高折叠、密度限幅 vol=0 计数、安卓 p 字面量修复，双端对齐。
- App 内：SF2 加载态上大卡/列表、入口统一 togglePlay 不取消意图、单 load 带 resume、SMPTE 换算、路由判 wantsPlayback+暂停停引擎、中断手动暂停不清、失败曲重试/自动跳过、删当前曲顺延、封面 SHA256 移后台，双端对齐（安卓封面无 SHA256 无对应处）。
- 自检：函数包真解析升级；preflight 新增离线模拟门（样本 47,567 音实测；23,044 playsound + 50 非音 = 23,094 总命令口径核清）。preflight quick 全过。真机未验，不宣称已好。

## 2026-12-26 · v27.8.5 曲库分段点不动深查批（iOS build103 / 安卓 vc69，本地提交，未推送、未构建）

- 背景：27.8.4 双包已出（iOS #169/安卓 #80）真机曲库分段仍点不动。
- 三路并行审计：根层级无覆盖层（教程全屏可见排除、Backdrop/色雾关命中、Dock 贴底、转盘贴底）；根手势无吞点击（仅转盘 simultaneousGesture 够不着顶栏）；组件/状态/几何干净（点到必切换、灵动岛零重叠）。唯一剩余差异：曲库顶栏 GlassEffectContainer 包整条 HStack（27.8.4 新加），工坊/搜索裸 HStack 能点。注意容器解释不了前三轮（此前不存在），不宣称已修好。
- 修复：拆容器改裸 HStack 与工坊逐字同构，零视觉变化；preflight 新增顶栏玻璃容器门（九门）。真机判读：左菜单/右隐藏钮与分段是否全死、有无按压反馈。
- 状态：本地提交待批准推送构建；压仓 workflow 未动。

## 2026-12-26 · v27.8.4 真机反馈批（iOS build102 / 安卓 vc68，本地提交，未推送、未构建）

- 背景：27.8.3 iOS #168 真机反馈两条：设置标题被套胶囊成高椭圆假按钮；曲库单曲/歌单/专辑仍点不动。
- 标题：FloatingTopTitleCapsule 三处全是纯标题（设置/模拟器全屏/3D 全屏），整删组件改 FloatingTopTitle 纯文字（17 semibold、无胶囊底、不吃触摸、isHeader）；安卓同类本就是纯文字、胶囊全是真按钮，未动。preflight 新增标题胶囊门。
- 顶栏点不动三路审计：状态链干净（collectionRaw 单写者、无回写）、静态层序无覆盖层（Spacer/色雾/Dock 均已排除，前三轮打的是假想敌）；曲库独有嫌疑类 = safeAreaBar + 入场 stagger offset + 纵向 scrollEdgeEffect + 手抄分段。结构性改同工坊已验证结构：顶栏改 overlay 贴顶 zIndex 写死、撤入场 offset、分段换共享 FloatingTopSegmented（Binding 桥接定方向/清歌单）、GlassEffectContainer 包顶栏、内容顶部避让同源推导（顶距+栏高+8）；空库分支只拦单曲。preflight 新增曲库顶栏结构门。真机判读：点分段有按压缩放/震动=点已送达，无=栏层问题。
- 状态：本地提交待父代理合并审批（安卓 27.8.3 构建还在跑）；未推送、未构建、未发布；.github/workflows 压仓改动未动。

## 2026-12-26 · v27.8.3 修复批（iOS build101 / 安卓 vc67，本地自测中，未推送、未构建、未发布，待批准）

- 背景：27.8.2 后真机多轮函数播放与界面问题（无声/叠音/选曲与播放对不上/函数识别反复坏等），本批多子线并行修复；本条由版本/文档/preflight 子线记录，代码修复细节以各子线交付为准。
- 修复清单摘要：安卓导出 when 中 FUNCTION_PACK/INJECT_FUNCTION 与 FLAT_ZIP 同分支误走 buildFlatWorldZip（函数类导出变平坦 zip、真分支不可达）；悬浮顶栏 ZStack 分段被 HStack 装饰 Spacer 吃命中盖住、顶栏分段点不动回归（WorkshopUI/UI2SearchControl 同构，UI2Explore 已修口径推广）；函数名 sanitizeOutputName fallback 不一致（fallback: save.name 与 playsound 混用，显示指令与实际函数名对不上）；多人叠份（逐人 execute × playsound 播给 @a 全员，N 人 N² 叠音）；自检过期针 #play 残留（旧假玩家调度方案，自检还在验旧针）；注入双写注册条件创建（netease_world_behavior_packs.json 已有才写，单写实测网易找不到函数，改无条件双写）。
- preflight 新增六道回归门（1d 节）：安卓导出 when 语义、顶栏触摸（分段窗口内 Spacer 须紧跟 allowsHitTesting(false) + 色雾组件本体不拦触摸）、函数名 fallback 只许 playsound、多人叠份字面构造（只扫函数生成文件，塔路径/UI 示例/自检样本不误报）、#play 残留、双写注册无条件创建。静态门局限已写进脚本注释，真机验收仍要做。
- 版本冲突口径（明说，未核清前不冒充正式版）：本文件与 README 旧称 v27.8.2 为正式版（build99）；记忆/active-tasks 称正式 Latest 为 v27.8.1、27.8.2 未发；代码此前为 27.8.2/build100/vc66。三处互相冲突，正式版到底是哪版待 kotiya 核清。本批统一升 27.8.3 / iOS build101 / 安卓 vc67 双端同步，README 已改注「修复批本地自测中、未发布」。
- 追加封面：新增 12 张莫奈极简方形预制封面（512×512 JPEG，双端各增 111,822 字节，生成脚本 midi/scripts/make_preset_covers.py）+ 自定义封面（相册/文件、方形裁切、恢复默认），单曲/歌单/专辑长按与编辑入口可视化网格；优先级自定义>预制>模板>自动，重启不丢；同步包不带自定义图（预制选择有同步预留 API），边界已明说。
- 自测证据（协调者汇总）：preflight quick 全过（六门全绿、Swift 全文件解析、版本 27.8.3/101/vc67）；离线真跑生成逻辑——多人模拟每人只听一份、并行轨合并 80 音/精确去重 1 段/簇外排除 1 段 10 音明示、中文名 playsound_<hash> 三处一致、双写注册保留已有包且损坏拒绝不产出、Infinity Heaven 47,567 音生成 23,094 条/时长 147.0s/每 tick 最高 24。preflight full 安卓全量编译因本机 Gradle 缓存缺 kotlin-compiler-embeddable 未能跑（环境缺失非代码报错），安卓纯逻辑已由子线 kotlinc 编译+自检通过。
- 状态：未推送、未构建、未发布；.github/workflows 未动（安卓新签名 workflow 与 release.yml 仍本地未推送）。待 kotiya 批准后再推/构建，真机验网易出声/离开能听/全员单份/顶栏点按/封面选图。

## 2026-12-25 · v27.8.2 正式版（build99，删旧发新）

- 27.8.2 内容：导出格式置顶/状态进卡片、列表可见操作菜单、函数分桶调度、选存档注入函数跟随加密与命令开关、函数类不受塔布局限制、自查失败不分享；真机续修：存档导入 deflate 多包装兼容、播放页模态看门狗防卡死、恢复误删同步函数。
- 正式 Release v27.8.2（iOS 未签名 + 安卓 debug 签名，kotiya 拍板双端都放），旧版 v27.6.8 删除。安卓新签名 workflow 与 release.yml 仍未推送。
- 待办：安卓直导/注入函数同步、地图圈选导出装进工坊（kotiya 2026-12-25 定）、批量同名覆盖/假取消/多世界/临时清理。


## 2026-12-25 · v27.8.2 导出与隐形问题修复批（build99）

- 背景：kotiya 要求再修导出的问题和隐形的问题；双路只读审计（导出链路 20 项/隐形 6 项）后按先看得见、再真能播修。
- 隐形：导出步格式按钮置顶（MC 存档区下移）、状态行进导出卡（失败/拦截/播放指令不再埋页底）、列表模式曲目加可见 ··· 菜单（不只靠滑动长按）。
- 导出真问题：函数调度分桶（每 20 tick 一桶子函数，tick 只 dispatch 当前桶，大曲不再每 tick 全表扫描卡死；直导/注入/存档转函数三处同改）；选存档注入函数补齐加密状态变换、level.dat 命令开关 patch、语法探测不一致回执明说、注册文件解析失败拒绝注入（不静默注销原有行为包）、单条目 256MB 上限；函数类格式不受塔布局上限误拦；存档转函数自检不过不分享坏包。
- 未修明说：批量同名函数包覆盖、批量取消假取消、多世界压缩包只进第一个、临时文件清理、世界 zip MANIFEST 深校验，下一批。
- 版本：iOS 27.8.2/99，安卓 27.8.2/vc65。

## 2026-12-25 · v27.8.0 当前曲目直导函数包 + 仓库清理批（build98）

- 背景：kotiya 问函数导入怎么用、生成按钮在哪（藏在识别后、界面看不懂），拍板重写逻辑并加当前曲目直接导出函数包；同批全盘熟悉仓库更新老旧文件。
- 函数逻辑重写：导出格式新增「函数行为包 .mcpack」（WCExportKind.functionPack，批量导出同步可选），当前曲目经 effectiveNotes+dedupCommands 与塔导出同一链生成计分板调度包，导入启用后 /function 函数名播放，回执带播放指令。MC 存档区顺序重排为导入→识别→生成→播放四步，生成按钮常显（未识别置灰写明原因），删重复生成钮。
- 仓库清理：README 版本/函数口径更新、AGENT_HANDOVER 快照重写（旧签名红线已推翻、推送/preflight 现行口径，踩坑保留）、NOTICE 路径修正、HANDOFF 顶部状态修正、安卓 versionName 与 iOS 对齐且 preflight 加断言、.gitignore 补 apk/keystore/p12/mcpack 等防误提交、删死代码约 700 行（Theme 旧组件、双端 LibrarySyncCard、UI2FeaturesEntryButton、安卓弃用 moveTrack、InterfaceStyleSync 假接线）。
- 续（kotiya 叫停首轮构建，要求选择都摆出来）：导出格式全部直接展示不藏「其他格式」；新增「选存档注入函数」选择（函数行为包直接注入存档副本并注册 world_behavior_packs.json，进世界输指令播）；导出页加函数导入教程卡、README 加教程节。
- 版本：iOS 27.7.0/97 → 27.8.0/98，安卓 27.8.0/vc64。安卓新签名 workflow 与 release.yml 仍未推送、未带入本批。

## 2026-12-25 · v27.7.0 悬浮顶栏统一 + 函数播放修复批（build97）

- 背景：kotiya 真机截图定版——搜索页整宽实底顶栏全部去掉、改首页悬浮玻璃胶囊样式（左圆钮+中间胶囊分段+右圆钮），凡有此类顶部一律改；播放页封面不动、封面下整块底边距与首页 Dock 对等（原离物理底 42、首页 12，多 30）；游戏中输入 /function 报「没有找到函数」播放失败且自检查不到。
- 顶栏：新增共享 FloatingTopSegmented/FloatingTopCircleLabel/FloatingTopTitleCapsule（GlassComponents，同首页几何：胶囊 56、圆钮 48、选中黑胶囊）。搜索页去 .bar 实底+分割线+整宽分段，左多选圆钮/中曲库搜索·音色库胶囊/右排序圆钮，筛选收进玻璃胶囊组；设置页去 .bar+分割线，标题胶囊居中+右玻璃对勾圆；歌单与工具去 canvas 实底，左玻璃关闭圆+页签横滚玻璃胶囊，featureChip 实底改玻璃/选中黑胶囊；工坊分段升主胶囊档；模拟器/3D 全屏头改标题胶囊+右关闭圆；混音/五线谱/卷帘工具栏去 headerBG 整宽底+Divider（画布部件底色保留）；播放页顶栏曲目信息套玻璃胶囊（行高不变封面不动），底组整块 offset 下移补齐与首页底距差（只 offset 不改布局，封面原地不动）。
- 函数播放根因三条：①旧版只导出裸 .mcfunction，游戏只加载已启用行为包 functions/ 里的函数，裸文件必报没有找到函数；②自动输出名=存档名（中文），净化只换路径非法字符，中文/大写函数名游戏不认；③全部命令同 tick 执行、无调度，即使找到也不是音乐。自检只数行数/查文件存在，三条全查不到。
- 函数修复（iOS+安卓同步）：净化严格化（小写、仅 [a-z0-9_-]，纯中文名退 playsound+原名哈希防撞）；导出真行为包 .mcpack（manifest 稳定 UUID + functions/<名>.mcfunction 启动 + <名>_tick 计分板每 tick 调度 + <名>_stop + tick.json）+ 节拍表 + 启动函数副本；自检改验函数名合法性与行为包结构；UI 文案改「导入 .mcpack 并在世界行为包启用后输入指令」。
- 版本：iOS 27.6.9/96 → 27.7.0/97。安卓已构建成功但仍是 debug 包（新签名 workflow 未落地），随下批出正式包。

## 2026-12-25 · v27.6.9 全面审查修复批（build96）

- 背景：全面审查 iOS 端（v27.6.8/build95）界面显示与功能稳定性，修复确认的严重/高危/中危问题（安卓未动，正式 Release 待用户批准未发）。
- 关键修复：
  - **崩溃/导入导出**：`McFolderUI.presentShare` 补 iPad `popoverPresentationController` 锚点防必崩；`MIDIPlayerApp.handle` 安全作用域延迟到 `importArchive` 读取结束释放；`WorkshopMcFolder.sanitizeOutputName` 替换内部空格与命令敏感符号，保证 `/function` 指令合法可执行；`atomicWriteWithBackup` 无备份写入失败时清理半成品；`exportArchive`/`transformEncryption` 交由核心层全量对账孤儿文件并在导出后刷新列表徽标；加密/解密按钮仅在 `.plain`/`.encrypted`/`.mixed` 显示；`outputNameEdited` 标记防扫描覆盖手动清空或输入 `"playsound"`。
  - **重命名/同步/音色**：`UI2TrackActions` 改用 `wantsPlayback`，当前曲重命名交由 `loadInternal` 原地替换队列槽位、保住 `queueIndex` 与睡眠定时；`CoreLibrary.renameFile` 清除旧别名并迁移 `mixerPerTrackV1`；`WorkshopUI` 监听 `.coreLibraryTrackRenamed` 更新 `selectedTrackID` 不再误报删除；`LibrarySyncStore` 收藏/音色/别名在 `setUnlessBlocked` 成功后才写入 `applied` 标记防误生成删除墓碑；`CoreSoundFontCatalog.finishDownload` 错误/取消/HTTP 失败补调 `invokeBackgroundCompletionIfIdle()`；`SoundFontView` 失败同时写入 `catalog.errorMessage`。
  - **播放/核心**：`CorePlayer.transpose` 按注释约定落盘恢复（`playbackTransposeV1`）；`CoreSynth.resetAfterMediaServicesReset` 补调 `teardownReverb()`；`MidiEditorDocument.tick(atSeconds:)` 防 `NaN`/溢出；`WCEngine.formatPitch` 仅对小数非科学计数法去尾零；`WorkshopSession` 语法警告确认指纹剔除 `saveEncryption` 防注入 probe 回填重复拦截；`WCOptions.fingerprint` 对预置方块排序；`MIDIPlayerApp` 通知回调切回 `@MainActor` 消除并发隔离告警。
  - **显示/布局**：`ScoreView` 高面板左边距/顶部留白自适应并封顶谱号/拍号/调号字号、空轨提示居中，彻底消除重叠；`UI2Studio` `miniTitleRow` 封面增加宽度上限避免挤扁歌名、`absorbBlank` 在半屏放得下 mini 时不再误锁收起钮、底栏改为安全区内正边距不压 Home Indicator、`backdrop` 补 `.drawingGroup()`、混音单段阈值与 `MixerView` 对齐；`SettingsUI` 移除负底部 padding 并修复低对比度硬编码色（`UI2Features` 同步）；`WorkshopUI` 预置方块网格改自适应列+高 66+选中图标下移避免「格XX」压图标、`countStepper` 无选中禁用 `+`、`compactPipeline`/`recordsList` 改 `.safeAreaInset` 避让 Dock、`helpSheet` 可滚动、`recordRow` 日期防压缩、SE 顶雾降至 148；`McFolderUI` 指令栏与加密行改 `ViewThatFits` 适配 SE；`MixerView` 窄条圆角改 8、滑块改圆角 4 并隐藏窄宽重叠刻度；`McSimulatorView`/`McSimulator3DView` `fullPreview` 移入 `onDismiss`、背景 `.ignoresSafeArea()`、修正「回 05 模拟器」文案；`UI2SearchControl` 横屏网格补 `.scrollTargetLayout()`。
- 版本：iOS `27.6.8/95` → `27.6.9/96`。已构建成功（Groundbox run 51768722722）、IPA 已验私发。

## 2026-12-25 · v27.6.8 修复批（build95，已推已发正式版）

- 背景：真机导出步预置方块选择漂移、不能多选，选下一个上一个消失；播放页无改音乐名入口。
- 漂移根因：inventoryPreset didSet 触发 refreshDerived，estimate 置空重算、顶部统计区塌陷，整卡内容位移。预置不影响估算/预览，断开该刷新；方块格定高 58，选中只换色+格号徽标不重排。
- 多选：WCInventoryPreset 改 items 集合为唯一状态源（方块+背包格+数量各自一份），点方块累积加入/只移除自身，已选永不被新选清除；新选自动占首个空格，格号徽标标在方块格上。背包格点占用格切编辑项、点空格移动编辑项，数量步进作用于编辑项。导出/注入逐项写背包格，校验去重方块与格位冲突自动改空格，指纹含全部项。
- 改名：播放页歌名（主标题行+半屏 mini 带）长按出「重命名」，共用曲库 UI2TrackActions：落文件持久化，收藏/歌单/最近迁移，当前曲重载保进度，工坊导出标题随新 id 重载同步。曲库/搜索/歌单长按改名原有不变。
- 版本：iOS 27.6.7/94→27.6.8/95。括号平衡自查，本地无 Swift 工具链，云端构建确认。

## 2026-12-25 · v27.6.7 修复批（build94，未推送、未构建）

- 背景：真机工坊导出步：重命名找不到、播放指令没有（用户问命令给谁了、怎么播放）；流水线卡被改成独立分离、要回归原来堆叠动画；顶浮层压住 02 卡标题。
- MC 存档区：输出名输入框+播放指令行常显（导入前预填默认名 playsound，识别只覆盖自动填的名、用户先改不覆盖）；改名后文件名/函数名//function 指令实时随改；指令行「一键复制命令」按钮，复制后反馈已复制；文案明示把 .mcfunction 放进行为包 functions 文件夹、进游戏输入指令播放；生成完成状态提示复制，导出自检结果同区显示。
- 流水线回归 Wallet 堆叠：负间距 -22 叠卡、展开卡 zIndex 顶层上浮、其余微缩下沉让位；展开卡底部内边距吸收堆叠量、内容不被下一张卡压，Dock 避让 safeAreaInset 不变。切换统一柔和弹簧 response 0.45/damping 0.85，内容淡入+位移，禁止硬切。
- 顶浮层：首行净空底呼吸 8→24，顶部色雾渐变加高加强，02 卡标题不被压、滚动标题不糊。
- 版本：iOS 27.6.6/93→27.6.7/94。括号平衡自查，本地无 Swift 工具链，云端构建确认。

## 2026-12-25 · v27.6.6 真全屏批（build93，未推送、未构建）

- 背景：27.6.5 真机卷帘五线谱所谓全屏仍是小块、上方大空白。根因：展开钮三档循环点一次只到中档；mini 标题带定高 52 封面居中、余量全是空白；五线谱线距封顶 16，高画布谱面只占中间一小块。
- 修：展开钮半屏/中档直达真全屏（吃满中间区全部高，顶栏下到进度条上）、全屏点收回半屏；中档只由拖动吸附/双击把手循环到达。mini 带封面随余量弹性长大 52–180 吃满余量区。五线谱线距随画布高放大（封顶 30）吃满面板高；卷帘画布本就弹性吃满。
- 高度口径（全部面板统一）：半屏约 54% 中间区（最小可用 300）、中档约 75%、全屏 100% 中间区；面板内容 frame maxHeight infinity 吃满档高——歌词/LCD/音色 ScrollView 吃满，混音/音轨分屏按档高分配，卷帘/五线谱画布弹性吃满，无定高内容卡+空白。
- 版本：iOS 27.6.5/92→27.6.6/93。括号平衡自查，本地无 Swift 工具链，云端构建确认。

## 2026-12-25 · v27.6.5 修复批（build92，未推送、未构建）

- 背景：27.6.4 真机两处 NG（歌单页 pass 不动，只作参照）：①卷帘·五线谱面板标题截断、分段压展开钮；②MC 工坊顶部无歌单页玻璃浮层效果、流水线卡互相重叠、展开内容被 Dock 压。另追加面板三档。
- 卷帘面板头：带分段时竖屏两行（标题行+分段行），标题定宽不截断，分段/圆钮互不挤压；音轨混音单段同口径，横屏保持一行。
- 工坊顶栏改歌单页同款玻璃浮层：流水线/记录分段胶囊居中浮层+两侧圆钮（左当前步说明、右跳导出），overlay 不占死高度，内容首行留浮层高、滚动从浮层下滚过，顶部色雾渐变。流水线卡负间距 -12 改正常 12，Dock 避让改 safeAreaInset 收缩滚动视口，展开内容任何滚动位置不进 Dock 区、末行完整可滚。
- 面板三档：半屏/中档（约 75% 中间区，至少高半屏 40）/全屏，全部面板统一；拖动松手吸附最近档，双击与展开钮循环切档，持久化枚举兼容旧 half/full，旧比例 ≥0.65 迁中档。为保三档高度真实，撤 27.6.4 半屏余量吸收长高，mini 标题带填满余量区。
- 同类复核：负间距仅剩滑杆命中区/expandedTouchTarget 有意为之；顶栏 safeAreaBar 页（搜索/设置/Features）栏占位不叠内容；Dock 末行避让各页已有口径。歌单页未改。
- 版本：iOS 27.6.4/91→27.6.5/92。括号平衡自查，本地无 Swift 工具链，云端构建确认。

## 2026-12-25 · v27.6.4 收工批（build91，未推送、未构建）

- 背景：27.6.3 真机歌词和弦半屏：面板上方大空白、「和弦进行」chips 行被面板底边切一半。根因：半屏定高 300 装不下当前和弦卡+进行整行，中间区余量全塞 mini 标题带居中成空带。
- 修：mini 标题带封顶 72，超出余量吸收进面板长高（`UI2Studio.studioMiddle` absorbExcess），面板内容按可用高排布、进行行完整可见或可滚到底，顶部不留空带；拖动中不吸收防死区跳变，松手吸附后吸收；全屏档不变。歌词叶子底部 padding 28、底边渐隐 64→40，滚到底末行不贴边半露。
- 其他面板同口径复核：LCD/音色/乐谱/混音均 ScrollView 吃满面板高，卷帘弹性高，音轨混音单双段按实际档位高判定；顶部空带吸收对全部面板生效。
- 版本：iOS 27.6.3/90→27.6.4/91。括号平衡自查，本地无 Swift 工具链，云端构建确认。正式版仍未发，待真机验完 kotiya 批准。

## 失败经验（2026-12-25 全天，勿重蹈）

- 安全区 inset 挂 frame 外失效：模态容器四边 `safeAreaInset` 挂在 `frame(full)` 外侧不生效，前景拿到物理全屏提案，顶栏压灵动岛、封面下沉、胶囊被推出屏外。inset 必须挂 frame 内侧。
- 手动预留算术必切底：手算 reserve 高度（153/168/256…）与实际行高差几 pt 就切播放键/胶囊组。只用真布局三段（顶栏自然高→中间吃剩余→底部固定区自然高占位），系统扣安全区，不写魔法预留数。
- 裁剪冻结塌陷：拖动只改 clip 高、内容冻结全高，面板可塌到只剩顶部一条且滚不回来。面板只许半屏/全屏两档吸附、最小可用高守住，松手布局高=档位高重排。
- 拖动 local 坐标抽搐：分屏条 DragGesture 用 local 坐标，条随面板高移动、translation 被自身位移抵消，每帧振荡=抽搐+闪烁。拖动一律 global 坐标，拖动中禁动画事务。
- 删页面≠删功能：kotiya 说删页面是删页重建、功能保留优化。动手前分清删的是页面形态还是功能本身，拿不准先问一句，别整文件删入口。
- 预览≠真机：预览图按等宽/理想几何画、真机字形与安全区不同，预览全过真机仍切。预览按真机实际渲染（字形宽度、安全区、动态岛），自查含真机等价几何推算（393×852/SE/横屏高度账）。
- 日志下载原文不信总结：浏览器总结构建日志两次幻觉出不存在的路径/符号。失败一律下载日志压缩包本地 grep `error:` 原文。
- 本地无 Swift 工具链：本机无 swiftc/xcrun，SwiftUI 类型错（@ViewBuilder 缺失、frame 重载、分支类型不一致）本地抓不到，靠云端首跑；推前括号平衡+符号核对+同类写法 grep 残留，把云端失败压到最少，失败一次查明根本再推，不拿 CI 当试错编译器。
- 10 轮自查含真机等价几何：每轮换角度（安全区/截断/空白/胶囊/横屏/SE/大字体/拖动/动画/全页统一…），不带同一个东西连查 10 遍；逐轮记录问题数与修法，只交最后一版，不交中间版让 kotiya 陪装。

## 2026-12-25 · v27.5.0 修复批（进行中，未构建、未发布）

- 背景：2026-12-25 接手全面排查（见下条），kotiya 拍板全部按排查报告建议执行；27.4.9 不补发，修复批攒批一次构建、真机验完再发正式版。
- 版本：iOS `midi/project.yml` MARKETING_VERSION 27.4.9→27.5.0、CURRENT_PROJECT_VERSION 83→84。安卓线并行同步功能、版本与修复批对齐（安卓改动归安卓线，本条不代记细节）。
- 修复范围（按报告 `~/workspace/mc-audit-2026-12-25/全面排查报告-2026-12-25.md` 编号）：
  - 必修：压缩包导入路径口径统一（报告「三条真机事实」1）；删「授权 MC 文件夹」全套、只留压缩包（事实 2）；注入/批量导出加密状态跟随（S3）；显示几何全套（D1–D8，含 27.4.9 卷帘截断未治部分）；歌单同步接通或砍字段（P1）；zip 探包导入（P2）；编辑器合并一套并删 UI2EditorView/RollWindowView 死代码（E1、事实 3）+ 纵轴/播放头试听/命中容差/导出警告实况/草稿修复（E2–E6）；安全五项（SEC1–SEC5）；摆设按钮三项（B1–B3）；发布自动化 + preflight 入仓 + 本 HANDOFF 补齐（构建发布节、S2）。
  - 顺手：导入/冷启性能（P3、P4）、重命名串位（P5）、SF2 后台下载去重（P6）、歌词编码（P8）、锁屏一致（P9）、混音实时推子、工坊单飞与容器清理（W2）。
  - 安卓同步线并行：功能同步到安卓（保留多窗口形态），不复制 iOS 已知 bug（导入误判/死授权入口/显示截断）。
  - S1（安卓签名私钥+密码明文在公开仓库）：kotiya 已拍板换新签名、断覆盖也换，新私钥只进 GitHub Secrets + 安全备份不进仓库，发版提醒先导出同步包（卸载清本地数据）。归安卓线执行。
- 基建（本批 W6）：`midi/scripts/preflight.sh` 入仓（版本断言 27.5.0/84、删授权/UI2EditorView/RollWindowView 残留 grep）；新增 `.github/workflows/release.yml`（workflow_dispatch 输入版本号→校验与 project.yml 一致→重新构建→建 tag v<版本> + Release，资产名 `MC音乐工坊-<版本>.ipa`）。
- 状态：iOS 各子线已完成，本地 preflight quick 全过（括号 104 文件平衡、Swift 全文件解析通过、版本断言 27.5.0/84、残留 grep 无）；未触发构建、未推送、未发布，等主线合并审批一次推送构建。SwiftUI API 签名本地抓不到，靠 Groundbox 首跑。发正式版须 kotiya 同意，不发预发行。

## 2026-12-25 · 接手全面排查

- 六路并行只排查，未改代码、未构建、未发布。基线 iOS v27.4.9（2aa520f）/ 安卓 v27.3.5。
- 报告：`~/workspace/mc-audit-2026-12-25/全面排查报告-2026-12-25.md`（2026-12-25 01:16）。
- 三条真机事实：①压缩包「不安全的路径」误判复现确认（路径校验口径不一致，/var 与 /private/var 异名，任何压缩包真机必失败）；②「授权 MC 文件夹」应删、只留压缩包；③27.4.9 显示不全是卷帘几何未治（半屏首屏仍截约 28%），非版本问题，另 UI2EditorView 未动、RollWindowView 为死代码。
- 排查期间新决定：kotiya 解除安卓暂停、要求同步安卓功能；主页介绍改定位已推送（f6dd877，docs: 主页介绍改定位——为解决问题的人打造的移动端应用）。

## 2026-12-25 · v27.4.9（未发布正式版）

- 2aa520f refactor: 编辑面板拍平卷帘吃满27.4.9；c9437c5 fix: plainChecked作用域；4505eb5 feat: 压缩包导入状态跟随27.4.8；2c26d14 fix: 文件夹选择器呈现根治27.4.7。
- 正式版未发：最新 Release 为 v27.4.6，v27.4.9 tag/Release 均不存在（报告 S2，根因 workflow 无建 Release 步骤、全靠浏览器手工且该次任务失败）。kotiya 定不补发，等 27.5.0 修复批。

## 2026-12-24 · v27.4.0–27.4.6

- 27.4.6 a128e2b fix: 面板封顶播控完整（最新已发布 Release v27.4.6）。
- 27.4.5 b4922b1 fix: 授权选择器原生呈现；27.4.4 0348d0e fix: 布局结构重构；27.4.3 c6ade2f feat: 加密存档布局拖动；356440c feat: 播放指令复制新手引导；27.4.2 a89a01d feat: MC文件夹授权识别转换；27.4.1 fb33c48 fix: 歌单详情封面全屏。
- 27.4.0 68734a7 feat: iOS四种转场智能推荐在线曲库（此前 519de99/9556ab9/2561dba 为转场与类型推断修复）。

## 2026-12-24 · v27.3.x

- 27.3.9 5c1142d fix: iOS黑音乐引擎摆烂根治；27.3.8 750c556 feat: iOS叠压音色封面刺音引擎；27.3.7 9dad3c0 feat: iOS标签恒显动画音轨头横排；27.3.6 00e576b feat: iOS贴边引擎横屏拖动；27.3.5 c88369a feat: 设计铁律打磨；27.3.4 82eae00 fix: 导出音高全音域；27.3.3 bea4973 feat: 安卓全优化 / 779b592 fix: iOS曲库点不动删圆形填满；27.3.2 470dba9 fix: 安卓红绿灯成簇；27.3.0 1db993d feat: iOS27.3.0 纯黑大卡滑动左滑删除优化批。（git log 无 27.3.1 提交，不补编。）
- 中间穿插构建修复：7a74f89 fix: MixerView axes ViewBuilder；a9c36dd fix: iOS构建三处编译错误；3c2e404 fix: 安卓编译引用。

## 2026-12-24 · v27.2.9

- e9cc729 feat: iOS27.2.9 长按菜单大卡滑动修复；c24f64d docs: 文档更新27.2.9。`AGENT_HANDOVER.md` 停在此版（双端构建成功交包记录在该文件，本 HANDOFF 为其后的倒序时间线，不替代其实现/踩坑细节）。
