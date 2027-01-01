# HANDOFF
- 2026-12-26 许可证变更：本项目改以 PolyForm Noncommercial 1.0.0（非商用）+ 排除 Anthropic 附加条款提供，见 LICENSE；此前以 GPL 取得的副本仍按 GPL 授权（适用时），第三方组件按各自许可证。

MC音乐工坊交接时间线，倒序（最新在上）。每批干完往顶部记一笔：日期、版本、干了什么、证据/出处。

## 2027-01-01 · v27.8.54 build156 iOS底雾关触摸盖满底+Dock触摸修复
- kotiya真机(build155歌单页):下面所有按钮全点不动、下面硬生生断开一截,令详细回复为什么。根因:build155把Dock从safeAreaInset挪进根ZStack,却保留inset时代负padding(16-34=-18换算物理底距);ZStack底边在安全区底,Dock胶囊下半伸出父容器边界,父层命中裁剪吃掉整排触摸。底雾单独ignoresSafeArea但强平台段盖到Dock上方,内容在雾里被洗没、与Dock之间断成一截。
- 修:底雾+Dock同层ZStack整层ignoresSafeArea贴物理底(雾从物理底盖满、Dock上方羽化,无无雾硬线),雾allowsHitTesting(false)双关只糊不拦,Dock改正padding dockBottomPadding完整落层内;底雾140高/强度0.8/plateau0.51(平台≈Dock顶72)减洗没。只升iOS build156,marketing保持27.8.54,安卓无改动不构建;preflight 6bi加Dock正padding/贴底门。held-back release.yml未带。未验:真机Dock全钮可点/底雾羽化无断截。

## 2027-01-01 · v27.8.54 build155 iOS顶底雾源头根治
- kotiya真机截图(build154工坊页绿圈):上面没有模糊(白方式条锐利压顶栏下)、下面被横贯硬线直接断开,令从源头开。根源两处:①梯度从物理边线性衰减,最浓段全落在状态栏/栏后空区,到胶囊底边(131/196)只剩材质0.16/画布0.05=没雾;加高196只是把淡完点推远,没改梯度形状。②底雾overlay挂page、Dock走safeAreaInset,雾底边被inset边界截在Dock顶一线,强雾段戛然而止=硬线;顶雾挂根层还压在顶栏本体之上,层序本身错。
- 修:GradientBlurScrim改平台+羽化梯度(plateau参数:栏区近全强,越栏底边多停靠点羽化到0,雾边无硬线);根层三层写死内容/底雾/Dock(safeAreaInset只预留Dock高,底雾148x0.54平台盖满Dock区、Dock上约68羽化,Dock本体雾上恒锐利);顶雾下沉各页夹内容与顶栏之间(工坊/曲库196x0.67、搜索双行248x0.79/音色单行196x0.67、中控无栏128x0.46、功能/设置sheet同步plateau,手机形态才挂,平板窗不变)。只升iOS build155,marketing保持27.8.54,安卓无改动不构建;preflight加6bi门+旧门同步新架构。held-back release.yml未带。未验:真机顶雾浓度/底雾羽化/Dock与顶栏锐利度。

## 2027-01-01 · v27.8.54 build154 iOS顶渐变模糊+壁纸断两截+壁纸预览比例
- kotiya真机截图（歌单页/工坊页）：最上面渐变模糊没了、壁纸被断成两截、壁纸预览选择没做好。根因三处：根层顶雾高132/强度0.55在顶栏胶囊底边就羽化完，内容锐利透出；壁纸底布GradientBlurMelt底端融色0.96近全盖，下半壁纸被整片盖没与上半断开（播放页同）；设置壁纸预览整宽110高横条与竖屏画布比例完全不同，取景拖动与实际露出对不上。
- 修：根层顶雾196高/强度1（横屏128）、底雾144/0.85，功能/设置页顶雾同步196/1；GradientBlurMelt加bottomOpacity参数（卡片默认0.96不变），壁纸底布/播放页传0.34封顶；壁纸设置改左148x322手机比例预览（420:912）+右列选图/恢复/模糊/压暗，预览取景与实际同口径。只升iOS build154，marketing保持27.8.54与安卓对齐，安卓无改动不构建；preflight quick全过（EXPECTED_BUILD_NUMBER=154，20s）。held-back release.yml未带。未验：真机顶雾观感/壁纸完整透出/预览拖动跟手。

## 2027-01-01 · v27.8.54 iOS WorkshopUI:1036 类型检查拆分
- iOS 构建在 WorkshopUI.swift:1036 confirmationDialog 处类型检查超时：tabContent 单条长修饰链（十余 onChange+三 sheet+confirmationDialog 内联 Binding）macOS 编译器推断爆。修：拆 tabContentStage2（onChange 段）/Stage3（回执+分享/方式 sheet 段）/tabContent（help sheet+确认弹窗）三段 opaque var，pendingInjectPresented Binding 抽独立计算属性，行为不变；preflight 加 6bh 拆分锚点门。版本不升（54 未出 iOS 包）。held-back release.yml 未带。

## 2027-01-01 · v27.8.54 安卓构建失败修根因（widthIn缺import）+iOS runner容量重触发
- 安卓#163 run53006436658 Build步失败；iOS#255 run53006436625 未获macOS runner（capacity，非代码）失败。根因：Ui2Workshop.kt弹窗清单列新增 .widthIn(max=dialogWidth) 未 import androidx.compose.foundation.layout.widthIn，unresolved reference。全仓扫 widthIn/heightIn 仅此一处漏。
- 修：补 import；preflight加6bg门（用widthIn/heightIn必同文件import）；版本不升（54未出包，修构建不涨版）。held-back release.yml未带。

## 2027-01-01 · v27.8.54 函数批量合并单包+平板优化+名字冲突全区分（双端）
- kotiya令：函数批量从根本解决卡加载（批准合并单包共用调度）；专门平板优化、平板逻辑链理顺、整合重复入口文案、名字全区分、导出冲突检查、格位逐首错开不全4、自动排序错格、名称批量自定义。
- 合并单包：批量多首进一个 behavior_packs/mcw_batch_<hash>，共享一份 tick/sched/objectives/manifest/tick.json，每首只留 start/stop/buckets，mcw_owner+ownerId 区分当前歌，stop seen=ownerId 防跨歌 seen 挡 joiner，sched 每首 # mcw-song:<base> 标记段（单首撞合并包只剪该首保留其余）；新合并校验器双端（白名单/tick.json精确/段dispatch连续/逐首音数与每tick≤24/owner两两不同）；旧合并包重叠整包移除并点名消失歌、旧单包整包移除、外来剪family链；batch/batch_<6hex>保留名拦截；回执列每首/function+总音/桶+每首警告不丢。注：桶内音符行本身不减，减的是包/manifest/tick/sched文件与每tick门评估，不夸大为命令量减半。
- 平板：安卓默认窗宽对齐阈值（左34% clamp320-400/右cap880/边距24间隙16，1180桌面工坊约731进700双列）、LocalWinVisible接通遮挡停帧+非聚焦/拖动冻结blur、形态滞回620/580单源、PanelMetrics双列需宽≥700高≥480非手机、红绿灯命中44/resize48、按窗滚动与expanded/草稿saveable；iOS工坊宽≥760双列、设置≥840双列、播放器≥900左右分、默认双窗42/58扣边距不重叠、最大化清offset/尺寸clamp/几何持久化、ui2InTabletWindow真消费底inset16、状态上提不丢草稿回执。
- 入口文案：删工坊顶栏分享/快速导出、中控进工坊、安卓幽灵钮、设置记录整表/打开工坊、开始菜单双导入；方式名不动，下层统一（单首/批量函数注入、塔/塔批量注入完成、已导出存档副本、工坊所选歌、存档已有音乐、最近播放、MIDI编辑器、诊断日志、流水线/导出记录）；回执压5行；iOS补注入短确认弹窗、安卓弹窗瘦身警告置顶清单限高。
- 名字冲突格位：结构名禁minecraft命名空间+注入前扫存档已有structuretemplate外来同名拦截；批量结构条目/结构名lowercase+NFKC唯一；包UUID种子加内容哈希；安卓存档来源缓存唯一名；导出记录加大小+短哈希；塔批量格位基格起自动排序取空位全批不同格不全4、回执逐首列格位、超36明确报错；批量逐首曲名/指令名可编辑、重复/非法/保留名点名哪首。
- 升27.8.54/build153/vc118，preflight计数门同步（iOS functioncommandlimit3/objectives44、安卓objectives5）+新增合并/保留名/停帧/宽窗门，删设置记录截断门，offline加合并针，held-back release.yml未带。未验：真机合并批量5首进世界耗时与逐首播放/停止/joiner、平板默认多窗双列/分屏旋转最小化状态、弹窗观感。

## 2027-01-01 · v27.8.53 塔批量注入+智能结构名+函数批量防卡加载（双端）
- kotiya真机：塔注入不能批量；逐首注入重复文件名、结构方块全叫「音乐」导入全成一首；函数批量5首一直加载资源出不来。
- 根因：塔方式只有单首入口；结构名默认 mystructure:音乐 全歌共用，模板键 structuretemplate_mystructure:音乐 逐首覆盖；函数批量每首一包+自动档小桶多文件（5首约130-250文件/数万行），网易加载逐文件解析压爆，无文件预算硬门。
- 修：双端智能结构名——没手填按曲名派生 mystructure:<曲名>，手填尊重，批量结构/塔批内同名加后缀唯一；塔批量注入双端（勾多首一次注入同一副本，坐标沿X错开占地+16、背包结构方块逐首错格、回执列每首结构名+坐标，任一失败整批不发布）；函数批量每桶下限4000行压文件数（单首极细档不变），iOS批量同净化名拦截防后首删前首包。
- 升27.8.53/build152/vc117，preflight加三门，held-back release.yml未带。未验：真机塔批量加载、函数批量5首进世界耗时（若仍卡是总命令量，需拆存档）。

## 2026-12-31 · v27.8.52 重复注入自有旧包替换（双端）
- kotiya真机（安卓平板）：已批量注入过的存档再单首注入 /function a6，确认弹窗确认按钮灰死、一点卡没。根因：27.8.49自定义重名拒绝不分自有/外来，上次注入的自有包 mcw_a6 也算重名，弹窗确认禁用且警告埋长文末尾看不见。
- 修：双端加 isOwnWorkshopPackStem——包目录 mcw_<函数族>（mcw_a6 / mcw_a6_<6位哈希>）内同族函数是自有旧包，重复注入替换更新不算重名（单首/批量/存档目录/iOS probe+核心兜底同口径）；外来包或异族 mcw_ 包同名仍拒绝，防剪别人的函数。安卓弹窗重名警告置顶、重复注入明示「已有工坊旧包，确认后替换更新」。
- 升27.8.52/build151/vc116，preflight加认亲门，held-back release.yml未带。未验：真机重复注入替换后进游戏播放。

## 2026-12-31 · v27.8.51 build150 Expressive 主题切换（iOS only）
- kotiya 给 https://github.com/edenkollcinaku/ExpressiveUI 并确认接入：设置→外观加第三张 Expressive 卡，点击全 App 切 Material 3 Expressive 组件，切回莫奈/单色恢复液态玻璃。锁死 1.0.0-beta.1（MIT，源码扫无网络/文件/凭据副作用），NOTICE 已署名。首构建失败：上游 ExpressiveAnchoredDraggable 局部 let move 遮蔽 move(to:) 方法、Xcode 26 编译不过（上游只测 iOS 27 模拟器，main 无修复）；改本地包副本 midi/Packages/ExpressiveUI 一行改名（LOCAL-PATCH.md 记），XcodeGen path 引入，iOS workflow 补 Packages 路径。
- 根注入 expressiveColors（种子=当前套装/自定义强调色，深浅派生）+expressiveMotion+toggleStyle(.expressive)+裸钮 text 钮；分段 GlassSegmented/Bar 走 Connected 组（有重选走 expressiveButton toggle 段保 Dock 震动/面板收起）、搜索 ExpressiveSearchBar、滑杆 AdaptiveSlider/CompactSlider 走 ExpressiveSlider、进度 wavy/LoadingIndicator、设置 chip FilterChip、模块卡 ExpressiveCard、按钮面 liquidGlassButton/Surface/Platter 切 Material 实底。表单 TextField 容器高不适配 56 字段未换（搜索已换），Alert 字段恒原生。
- 只升 iOS build150（marketing 保持 27.8.51 与安卓对齐），安卓无改动不构建（versionName/vc 不动，preflight 版本门 env 覆盖跑，改脚本会触发安卓构建故不碰）。held-back release.yml 未带。未验：真机观感/几何挤压/发热。

## 2026-12-31 · v27.8.51 全页顶部胶囊轨道+渐变模糊恢复
- kotiya真机截图（曲库专辑页）：最上面的胶囊和渐变模糊没了。根因：27.8.47拆套娃撤曲库/FloatingTopSegmented外层玻璃轨（showsTrack:false，只剩选中黑块+裸字）；GradientBlurScrim材质层此前为性能/防洗白被撤，只剩弱画布色渐变，封面锐利透到状态栏下。
- 修（全页同修）：曲库单曲/歌单/专辑、工坊/搜索顶栏分段、次级GlassSegmented（播放面板/音色）全恢复玻璃轨，窄宽反算扣轨道内距（曲库-20、工坊-18，搜索已含12）；GradientBlurScrim恢复ultraThinMaterial+渐变蒙版真模糊+画布衬底，根层/设置/歌单工具单源一层不叠加防洗白，关命中不变。安卓分段走Mochi原生自带轨道未撤，只同步升版。
- preflight门反转：禁showsTrack:false+断言材质层在。升27.8.51/build149/vc115，held-back release.yml未带。未验：真机观感/发热。

## 2026-12-31 · v27.8.50 吸收外部交接3提交（推GitHub构建）
- 外部环境3提交（fa19084/1905ed2/3cfc813，基线5a30c3e）因无写权限未推、本仓无此提交，按交接逐项核对属实后在本仓重做吸收，升27.8.50/build148/vc114，held-back release.yml未带。
- 引擎：iOS resolveKey改全文校验validatedManifestName（严格MANIFEST-<数字>+UTF-8往返，对齐安卓SaveCrypto）；安卓变速gameTick<5慢速钳位0..1e8不抛错、fmtPitch %.6g去尾随0/.对齐iOS、dedup注释sqrt(Σv²)改Σv；安卓patchLevelDatCommands补commandBlocksEnabled变体+嵌套gamerule/gamerules开关（对齐iOS patchCommandFlags）。
- UI：iOS saveEncryptionUserEdited改@Published+UserDefaults持久化、加密胶囊expandedTouchTarget(vertical:7)扩44pt、文案明示已手动锁定/注入默认跟随原存档、网易语法样例改~<高>随音量；安卓加密选择按钮heightIn(min=48dp)、默认明文说明补新建网易世界zip打不开改选加密存档。
- 验证：offline_sim_check全过；preflight见本批记录。未验：真机游戏内实测。

## 2026-12-30 · v27.8.49 连夜审计修复批（本地待推GitHub构建）
- kotiya令：跟隔壁一样审计修复、可以开始了。四路并行只读审计（iOS界面/播放注入灵动岛/安卓对等性能/代码健康旧排查项），无P0；五路并行修复，升27.8.49/build147/vc113，held-back release.yml未带。
- P1修：注入输出与原存档同文件毁原档（iOS批量入口别名校验+临时文件原子发布失败只删临时件；安卓函数注入canonical拒绝）；安卓自定义指令重名剪外来包函数改拒绝（对齐iOS）；iOS灵动岛结束/重建竞态（generation代际闸门+endingIDs+成功才写lastState+activityState失效重建）与切歌过渡误杀岛（sync传wantsPlayback意图，暂停即清不变）；安卓暂停态上下首擅自开播（传真实意图、wantsPlayback删裸isPreparing、上一首>3秒回曲首）；iOS逐轨高紧凑档被36下限顶高（floor随档28/36）+三处把手命中扩44；安卓DAW逐轨调高同步iOS（累计偏移、底边把手、双击复位、dawTrackHeightsV1持久化、钳制不低于内容下限134/156上限320、调高锁滚动）。
- P2/P3修：状态圆点3处删；设置分段命中44；黑白灰套装浅色步骤编号对比度；编辑器无小横条+底距同源；工坊顶留白对齐曲库、步骤卡阴影走token；工坊预览叠声（真起播入口统一停预览、退后台停预览）；安卓双注册真JSON解析+回校验；README/AGENT_HANDOVER口径更新48正式版+只用GitHub；preflight版本门查两处、macos假门改查runs-on、6bf注释门改代码断言；Kotlin未用import删7处。
- 审计未修待排：安卓导出整包多份驻留流式化、旁路发声（游戏预览/节拍器/模拟器）划掉停止钩子、平板被遮挡窗口停帧、DAW滚动重算、functioncommandlimit上限与极细拆分二级调度、离线玩家旧歌复活、level.dat世界根选取双端统一、UUID/版本纳入contentHash、死代码清理（Supabase骨架等）。外部v27.6.8六项核：五项+雾代码层已修、阴影本批走token，未真机复验。
- 未验：双端CI编译、真机全部（灵动岛时序、安卓逐轨手势、暂停上下首、注入重名拒绝）。

## 2026-12-29 · v27.8.48 正式版发布+删旧版
- kotiya令：发新的，然后把旧的删了。本地git无凭据推不了tag，github-release.yml加main触发：推docs/release-<版本>.trigger即双端构建发Latest，头图无现成时CI内现生成新橙线图；触发文件写delete-old: true时发布后删全部旧版Release（含v27.8.43草稿），保留soundfonts-v1与所有git tag。
- 发版前现存Release：v27.8.46(Latest)/44/42/27.4.6/26.3.7/2.0.12+草稿43+soundfonts-v1。held-back release.yml未带。

## 2026-12-29 · v27.8.48 状态栏留空+顶部按钮可点全查（推GitHub构建）
- kotiya批准预览（✓）后升27.8.48/build146/vc112推GitHub双端构建，只用GitHub，held-back release.yml未带。
- kotiya真机截图（音轨·混音真全屏）：很多页面不给状态栏留空间、上面按钮点不动。三路并行全仓审计（安全区侵入/触摸遮挡/逐页清单）。
- 根因：真全屏ignoresSafeArea(.all)+statusBarHidden挂在读topSafeInset的同一GeometryReader上，读值恒0，面板头只剩8pt顶距压灵动岛，五面板（歌词/LCD/音色/音轨混音/卷帘五线谱）全中。其余页（曲库/工坊/搜索/设置/歌单工具/编辑器/模拟器/引导/平板窗）顶栏均在安全区内+8，侵入仅背景/色雾装饰层。
- 修：真全屏只让底部出血，顶/左右守安全区、状态栏照常显示留空，面板头顶距8在安全区内起算，下方按钮仍隐藏；选中滑块改非interactive玻璃+关命中（选中段点不动嫌疑）；歌单工具页签胶囊玻璃改非interactive；平板任务栏全高VStack+Spacer改只占底条overlay（窗口顶栏触摸被透明层吃）；编辑器顶栏chip 36/横30扩命中回44、选轨Menu补44、面板头全屏胶囊横屏41扩回44+；设置/功能顶雾与曲库/工坊量宽层显式关命中，播放页backdrop关命中。
- preflight 6bf门改状态栏留空口径+禁statusBarHidden回归+可点断言。预览mc-statusbar-top-preview.png（Air比例示意，非真机截图）。held-back release.yml未带。未验：CI编译、真机点按/状态栏观感。

## 2026-12-29 · v27.8.47 拆套娃/绿框拖动/真全屏/长胶囊/逐轨调高/无小横条/上下左右协调（推GitHub构建）
- kotiya逐项批准后令上下左右都要协调、开始。升27.8.47/build145/vc111，只用GitHub构建（iOS macos-15+安卓），held-back release.yml未带。
- 本批含此前本地批：拆套娃容器平铺、面板顶边把手绿框内自由拖动存比例、真全屏整屏隐藏下方按钮、底部五入口一个长胶囊、每条轨道底边把手独立调高存dawTrackHeightsV1、页面适配iPhone Air 420×912、无小横条适配（全App请求自动隐藏、底胶囊距物理底16）。
- 上下左右协调收尾：播放页底距由offset下移26（只挪视觉、中间到进度条间隙凭空多26）改physicalBottomPadding物理口径padding，布局高让给中间区；组距10/6统一8/矮屏4（4倍数同档），无面板组距14→16；内嵌DAW工具栏撤多缩8与轨道/头条/标尺左右齐边（页边24，长胶囊372×56与进度条齐平）。
- preflight 6bf门加协调断言。安卓#152成功；iOS#240/#241排队15分钟未获runner被取消（非编译错，workflow timeout 15含排队），timeout放宽45仍排队15分钟未获runner（GitHub队列上限），改macos-latest标签amend重触发。未验：iOS CI编译、真机观感/拖动手感/横条自动隐藏。

## 2026-12-29 · 无小横条适配（本地待批准，未推未升版）
- kotiya纠正：最新系统都没有小横条了，为啥不适配。上一批按有横条把底距加大到32是错口径，留空白带。
- 根视图UI2RootView+播放页全档persistentSystemOverlays(.hidden)请求小横条自动隐藏（旧仅真全屏隐）；底距单源dockBottomInset 32→16（横屏12），首页Dock与播放页长胶囊同距物理底16，clearance同源88（旧106），空间还给内容。系统safeArea仍报34只是手势区，不作横条占位。
- preflight 6bf门改无横条断言。预览mc-no-home-bar-air-preview.png（Air 420×912比例示意，底胶囊距底16、无小横条，非真机截图）。held-back release.yml未带。未验：CI编译、真机横条是否如期自动隐藏（系统最终决定）。

## 2026-12-29 · 底部安全区加大（本地待批准，未推未升版）
- kotiya追问：为什么底部安全区留这么少。根因底距写死距物理底16，Air安全区34，胶囊压进Home指示条区。
- 单源DesignTokens.dockBottomInset 16→32（横屏12→16）：首页Dock与播放页长胶囊同距物理底32，clearance同源推导；安卓本就windowInsetsPadding安全区不动。
- preflight 6bf门加底距断言。预览mc-bottom-safe-air-preview.png（Air 420×912比例示意，非真机截图）。held-back release.yml未带。未验：CI编译、真机观感。

## 2026-12-29 · 每条轨道上下可调（本地待批准，未推未升版）
- kotiya令：每条轨道都要支持上下可调节。旧版全轨共用统一rowHeight（均分封顶），无单独调高。
- ProjectView改逐轨高度：每条lane底边整宽20命中把手（居中短线，拖动变陶土橙加宽），上下拖1:1只调这条轨，钳36…360，松手按通道存dawTrackHeightsV1下次同高，双击把手回均分默认，无障碍增减12；没调过的轨仍均分默认。LanesCanvas/播放头/长按移轨/点按选轨全改累计高度定位，把手带点按不误seek，调高时锁滚动。
- preflight 6bf门加逐轨高度断言。预览mc-track-height-air-preview.png（Air 420×912比例示意，非真机截图）。held-back release.yml未带。未验：CI编译、真机拖动手感；安卓DAW逐轨调高未同步。

## 2026-12-29 · 底部一个长胶囊+iPhone Air协调（本地待批准，未推未升版）
- kotiya追问：底部为啥三个组成一个模块、两个组成一个模块，不能组成一个长胶囊吗；页面必须适配iPhone Air，不准高不准低不准宽不协调。
- 底部五入口（歌词/LCD/音色/音轨混音/卷帘五线谱）并入一条长胶囊，与首页Dock同构同源GlassSegmentedBar（玻璃轨+实心选中滑块滑动、再点收起、隐藏模块少段仍等分撑满）；旧三加二圆钮组与toolButton/togglePanel删除。
- Air协调账：420宽-页边24×2=372内容宽，长胶囊372×56左右缘与进度条齐平，五段各约71等分，高56与Dock/顶栏同档、图标20（横屏48/17同系数），底距沿dock对等口径。
- preflight 6bf门改长胶囊口径。预览mc-long-capsule-air-preview.png（Air真实pt比例示意，非真机截图）。held-back release.yml未带。未验：CI编译、真机观感。

## 2026-12-29 · 真全屏整屏隐藏下方按钮（本地待批准，未推未升版）
- kotiya纠正：真正的全屏范围是整个屏幕都要用到，直接把下面几个按钮隐藏了。口径分清：上下拖动仍只许绿框内（顶栏下…进度上）；点「全屏」=真全屏整屏。
- 真全屏（panelDetent=.full且面板开）：撤顶栏，进度/播控/A-B·倍速·移调/工具栏整组不渲染隐藏，ignoresSafeArea全让贴边满宽，statusBarHidden+persistentSystemOverlays隐藏状态栏与Home指示条，面板头内缩实测topSafeInset+8避灵动岛、藏拖动把手，只留「半屏」+关闭退出；强制全屏（空间不足非用户点）不触发，下方按钮保留。
- preflight 6bf门改真全屏口径（判定/撤顶栏/藏下方/整屏/隐状态栏/避灵动岛断言）。预览mc-true-fullscreen-preview.png（Air比例示意）。held-back release.yml未带。未验：CI编译、真机全屏观感。

## 2026-12-29 · 拖动范围限绿框+iPhone Air纠正（本地待批准，未推未升版）
- kotiya画绿框定：只允许第二张状态与绿框范围。绿框=顶栏信息胶囊…播控，灵动岛/A-B·倍速·移调/工具栏在框外。撤销上一批真全屏越框（撤顶栏播控/隐状态栏/安全区全让全删），全屏档改绿框内最大=中间区全高，顶栏/进度/播控恒保留；拖动钳下限…中间区全高不变，把手恒在框内。
- 设备纠正：真机iPhone Air 420×912pt（截图1260×2736@3x），非iPhone 17（402×874）；预览按Air重绘，代码几何实测不写死机型。preflight 6bf门改绿框/Air口径并禁trueFull回归。held-back release.yml未带。未验：CI编译、真机拖动手感。

## 2026-12-29 · iPhone 17适配+面板上下自由拖动（本地待批准，未推未升版）
- kotiya追问：不让自己调节上下大小吗、适配一下17。根因：旧把手贴面板底边而底边贴播控不动，拖动不跟手；且松手吸附半/中/全三档、钳死半屏起步。
- 改顶边把手整宽28抓取：上拖长高/下拖变矮1:1跟手指，自由高钳中间区38%/240下限…中间区全高，松手存studioPanelHeightRatioV1比例不吸附，下次打开同高；双击复位半屏，无障碍步进8%。全屏钮仍直达真全屏。
- iPhone 17（402×874pt、安全区上59下34）适配：真全屏头行内缩改实测topSafeInset+8（旧写死54压灵动岛）；DAW内嵌单轨行高封顶140→320填满335内容高（旧lane下方80+空白，真机图实锤），独立窗保留140。
- preflight 6bf门扩自由拖动/安全区/DAW填满断言。held-back release.yml未带。未验：CI编译、真机拖动手感/观感。

## 2026-12-29 · 拆套娃容器+真全屏（本地待批准，未推未升版）
- kotiya截图：音轨·混音面板一层套一层（分段外轨+选中、DAW圆角卡+头卡+M/S胶囊、底部组外胶囊+内圆钮、A/B/倍速/移调胶囊），且「全屏」只吃中间区、播控仍在。
- 真全屏：panelDetent=.full 时撤顶栏+底部播控、ignoresSafeArea全让、statusBarHidden+persistentSystemOverlays隐藏、面板贴边满宽、头行内缩避灵动岛、藏拖动把手，半屏/关闭退出；强制全屏不触发。
- 拆套娃：GlassSegmented撤外轨只剩选中滑块；GlassSegmentedBar加showsTrack（顶栏/曲库撤轨，Dock保留原生形态）；播放页工具组撤外胶囊按钮各自玻璃圆，A/B/倍速/移调撤底细线分隔；面板内容撤圆角卡+描边平铺；ProjectView内嵌撤内层圆角卡/描边/边距lane满宽、工具栏/头条/标尺底透明、头卡撤clip描边平铺、A/B chip纯文字；MSButton未选无底选中才填色。
- preflight新增6bf门。held-back release.yml未带。未验：CI编译、真机观感/真全屏。

## 2026-12-29 · v27.8.46 排查全修+GitHub正式发布流水线
- kotiya令：按排查全修、只用GitHub构建、发正式版。升27.8.46/build144/vc110。
- 三路审计核实12项全修：方式弹窗点外部绕过来源同步（双端改走chooseMethod）；自定义指令名首尾空格静默生成坏包（双端校验拦截）；拆分估算与生成摊开口径不一致（估算span按24音/tick摊开、警告优先级）；安卓导出挂面板协程最小化被取消（常驻单例作用域+状态）；Dock inset双算挤菜单（底距恒设计值）；DAW轨道头溢出（安卓行高134/156+音符省略、iOS头条54）；预览进度未节流整页重绘（双端10Hz发布）；安卓划掉任务服务不止（onTaskRemoved+stopWithTask）；Bank Select被CC121清bank（安卓先121后bank、曲中121不转发逐项复位；iOS归一GM为保出声既定口径保留）；外部Intent导入无确认（双端先确认写明动作，压缩包同）；函数包整包多份拷贝（iOS流式直写临时文件+逐条目回读，注入回校验全量条目集保留并注明）；胶囊/灵动岛残留（featureChip单层、pause解析分支清岛）。
- 发布只用GitHub：新增.github/workflows/github-release.yml，推v*标签复用iOS macos-15+安卓ubuntu流水线（workflow_call+secrets inherit），双资产齐才gh release Latest，头图docs/release-<ver>-header.png+口号。held-back release.yml未带。preflight新增6be门。
- 未验：CI编译、真机观感/播放/导入确认。

## 2026-12-29 · v27.8.45 胶囊套胶囊+灵动岛重做（kotiya批准，推GitHub构建）
- 升27.8.45/build143/vc109，只用GitHub构建（iOS macos-15）。
- kotiya截图：跟随系统/浅色/深色、单曲/歌单/专辑胶囊套胶囊。根因外层玻璃轨内每段又画一层玻璃胶囊。修三处单源：GlassSegmentedBar/GlassSegmented未选中段透明、Settings segmentedRow只选中段画滑块；外层轨+选中滑块两层封顶。安卓Mochi原生分段无此套娃。
- 灵动岛旧版纯黑胶囊音符+正计时无曲名。重做：陶土橙渐变封面块+波形、曲名、剩余倒计时、橙进度条、暖黑底/keyline橙；展开/紧凑/最小/锁屏四态。
- 退出即清：暂停sync立即end（删5分钟保留）、willTerminate无条件end（旧版在播退出被guard拦）、退后台未播清、启动清孤儿；划掉无回调靠暂停即清+曲终过期兜底，如实说明。
- preflight新增6bd门。held-back release.yml未带。未验：CI编译、真机观感。

## 2026-12-29 · v27.8.44 confirmationDialog签名修（macos-15）
- McFolderUI 加密/解密确认框原用 `item: $confirm` 变体，macos-15 工具链无此签名；改经典 `Text(标题)+isPresented Binding+presenting: confirm`，动作/说明闭包不变。preflight 新增 6bc 门防回归。held-back release.yml未带。未验：GitHub macos-15 CI 编译。

## 2026-12-29 · v27.8.44 start补functioncommandlimit+iOS sched/tick四目标（本地待批准，未推）
- start双端补 gamerule functioncommandlimit 1000000（紧随 maxcommandchainlength，生成+自检同步；单源 functionStartText/安卓 startText，导出与注入共用）。
- iOS sched 原无 objectives add（players add/选择器引用不存在目标整行失效，安卓 sched 本有四目标）、tick 原只 playing/owner 两目标：双补齐 clock/playing/seen/owner 四目标；安卓 tick 同为两目标，配套同步补齐四目标。双端自检同步（iOS startExpected/sched顺序/gateExpected、安卓 start gamerule/tick五体/sched头四行）。
- 升27.8.44/build142/vc108，preflight 6bb门（gamerule双端各2处、objectives iOS24/安卓20精确计数）。held-back release.yml未带。未验：CI编译、网易真机 functioncommandlimit 生效与播放。

## 2026-12-29 · v27.8.43 iOS同步+正式版
- iOS packIdentity同步分钟三字节小版本+v2 UUID，注销清单补旧种子，自检拦版本段超255；Dock选中实底原样、根部主题墨色、平板窗口拖动松手吸附弹簧初速；回执本就跟主题。升27.8.43/build141，preflight iOS同步门。正式版v27.8.43双资产Latest，旧42保留。未验真机a6/观感。

## 2026-12-29 · v27.8.43 安卓单端（a6未找到P0+黑字/任务栏/回执/拖动，本地待批准）
- kotiya真机：注入幻想市后游戏找不到a6函数。彻查注入全链：functions/tick/路径/命名干净；头号嫌疑27.8.38引入的行为包大版本[300,秒高,秒低]从未网易验证（此前能播为哈希小版本），回退哈希小版本口径，manifest与双注册同值，UUID稳定不变。iOS同坑（WorkshopMcFolder packIdentity同300大版本+双注册），按kotiya令苹果不动只报告。
- 黑字：未设色Text继承Mochi默认黑压深底，根部LocalContentColor=Win.TextMain+预览卡WsInk。任务栏改回27.8.41原样（选中实底白字/无玻璃描边/Tonal，保留安全区命中44边缘渐变）。回执纸白底改WsInnerFill+WsInk跟主题。拖动：窗口拖动直跟手snap、松手弹簧带VelocityTracker初速。
- 安卓升27.8.43/vc107，iOS冻结27.8.42/build140不构建。preflight 6ba门。未验：CI编译、真机a6、界面观感。

## 2026-12-28 · v27.8.42 P0批（对比/声部/拆分/渐变/玻璃/指令/注入）
- kotiya定性P0：显示对比、声部卡挤左大空白、拆分滑杆无用、上下硬切无渐变、Dock及所有按钮非液态玻璃、自定义指令删空恢复/重名不拦/填名不生效、注入不生效。双端逐项修：对比真问题全修（徽章/SelectedSoft/封面罩/选中勾/自定义钳制/壁纸veil）；声部网格铺满等分；拆分三档智能（更少文件/均衡/更轻每tick约束法）+文本框10-9000，滑杆chips退场；边缘渐变对齐视口裁切边只可滚显；全按钮玻璃单源内容卡不玻璃；指令删空持久化、重名禁用生成、曲库填名生成前重读单源、packIdentity秒级版本、安卓worldRoot认db/CURRENT。preflight 6ay门。未验真机/网易。
- kotiya安卓平板截图：点自定义指令之类闪退回选择方式页。根因：ShellRoot形态判定用BoxWithConstraints可用高，键盘IME inset压高后平板横屏跌破600dp误判手机，窗口树切手机单页重建，Ui2WorkshopPanel的showMethodPicker(remember初值true)重置弹回。非进程崩溃、非空指针。
- 修：形态认configuration屏幕短边isPhoneForm，desktopH只管布局；showMethodPicker/methodChosen改rememberSaveable双保险；iOS同步methodChosenOnce防onAppear重弹、sheet关闭亦置位。preflight 6ax门防回归。升版27.8.42/build140/vc106，held-back release.yml未带。未验：CI编译、真机键盘。

## 2026-12-28 · v27.8.41 套装全派生+壁纸模糊裁切+固定签名（本地未推送）
- kotiya截图3493雾蓝灰卡片侧栏仍暖棕「其他颜色也不用修吗」+默认带模糊只有壁纸才需+壁纸无裁切+完全没模糊。修：双端套装色相派生单源（安卓suiteDerived/iOS derivedHex）卡片侧栏底栏玻璃全跟随零暖棕，mono/duet不变功能色保留；默认无壁纸零模糊层玻璃实底，仅壁纸启用真模糊，默认模糊10→40映射加强veil降至深0.58/浅0.62保对比；壁纸裁切取景cropZoom/focus持久化预览拖动捏合双端。
- 固定签名改用现成：恢复历史9466911的midi/signing/fixed.p12.b64，workflow读该文件+MCMUSIC_KEY_ALIAS/MCMUSIC_KEY_PASSWORD/MCMUSIC_KEYSTORE_PASSWORD Secrets签名，删新keystore方案，构建打印证书指纹。指纹固定，覆盖升级不再换签（换钥首版需卸载一次）。
- 升版27.8.41/build139/vc105，preflight quick全过含6av门。held-back release.yml未带。未验：CI编译、真机套装/壁纸模糊裁切、Secrets录入后签名指纹。
- 27.8.41首跑双败根因（run 52308292444/52308292299）：iOS UI2Wallpaper init未完成读blurPercent（79/81行）改局部变量迁移；安卓keystore password incorrect——MCMUSIC密码Secret是旧应用（build.yml那套）与fixed.p12不配对，非字段用反。证据：历史a2d00c9 workflow口令（明文在历史，未抄录）本地openssl实测能开fixed.p12，指纹23:68…D4:DE，别名friendlyName=midiplayer，库/键同口令。修：别名写死公开值midiplayer不走Secret；MCMUSIC_KEYSTORE_PASSWORD与MCMUSIC_KEY_PASSWORD须重录为fixed.p12配对口令（同值）后才能重跑，未重录前不推免再造失败记录。
- 同批补Live Activity不常驻（kotiya：退出了就不要在后台，只有主动留后台播放才保留灵动岛）：根因暂停/加载/seek都sync新建活动、staleDate=曲终无过期、停止不end、重开重复request。修：未播放绝不新建、暂停保留5分钟过期自动end、停止/队列播完/退后台未播放/正常退出立即end+释放音频会话、启动清孤儿+领养防重复；真在播留后台保留。划掉应用系统无回调，靠暂停过期+启动清孤儿兜底。preflight 6aw门。

## 2026-12-28 · v27.8.40 黑白灰真中性+性能深挖+对比度/动画/逻辑（本地未推送）
- kotiya安卓平板真机：选黑白灰仍暖棕「这哪是黑白灰」+太烫多优化性能+对比度/动画/逻辑多问题。根因：mono只换画布/文字/强调，卡片/玻璃/底栏/DAW调色板写死暖棕（安卓CardFill33291F/BarGlass2B231D、iOS暖白卡/Theme Palette25处）未派生。
- 修：双端mono中性派生单源（安卓monoOr/monoGrayscale、iOS neutralized/isMonoAppearance），画布安卓深灰121212/iOS纯黑、浅近白F7F7F7，卡片侧栏底栏选中滑杆开关零暖色；功能色红绿灯彩虹卡封面状态保留，非mono逐字不变。
- 性能主线：常驻动画/电平/模糊/封面缓存/列表重组/定时器逐项降帧停跑不可见不跑（工坊选曲O(N²)重组等真瓶颈），量化见提交说明。对比度全仓实算不四舍五入修不过项，mono全表最低5.59:1（弱字浅）正文/按钮全≥4.5，6au门断言。动画补齐可打断减动效、逻辑全流程审计修真问题。
- 升版27.8.40/build138/vc104，preflight quick全过含6au门。held-back release.yml未带。未验：CI编译首跑、真机mono深浅/发烫/动画观感。

## 2026-12-28 · v27.8.39 浅色封面同饱和+搜索框统一（本地未推送）
- kotiya真机27.8.38深浅同封面截图量化：浅色饱和0.46-0.61 vs 深色0.62-0.78，像罩约20%白纱。根因：GradientBlurMelt卡片融底浅色融向奶油画布，径向层canvas 0.18罩整卡+线性半强奶油+hero顶罩canvas 0.28，封面本体无浅色分支、饱和恒1。安卓封面融底本就深融色+黑罩，已同饱和。
- 修：GradientBlurMelt加overCover，卡片融底深浅都融向深融色同值；hero顶罩改黑罩深浅同值。只背景变，封面像素深浅一致。
- 搜索框不统一：iOS搜索页画布0.65实底高44 vs 分段/筛选液态玻璃56；工坊搜索圆角实底另一套。新增GlassSearchField统一组件（liquidGlassSurface胶囊、barHeight同高、图标16/正文16/占位同档、清除钮44），搜索页+工坊共用，筛选pill抬同高；安卓工坊搜索MochiTextField换MochiSearchBar高48与曲库/搜索页同组件。
- 升版27.8.39/build137/vc103配套同步+preflight 6as门。held-back release.yml未碰。未验：双端编译CI首跑、真机浅色饱和/搜索玻璃观感。正式版暂停待本版。

## 2026-12-28 · v27.8.38 防重复加密魔数优先小文件（本地未推送）
- 排查：iOS 注入 stored 条目 <4 字节走小文件捷径，空条目加密输出原样拷贝不带魔数；文件夹全对齐判定把空文件恒算对齐，加密目标漏补魔数。安卓文件夹变换 before 只看活文件就报已是目标，空/孤儿状态相反漏统一。
- 修：魔数优先于小文件捷径——<4 字节（含空）无魔数即明文，加密输出必变换补魔数头、解密输出不变换；iOS 空文件只与解密目标对齐；安卓免写须全部范围内文件逐个魔数对齐。已加密文件仍原样保留不重复加密。
- 按钮对比度4.5:1不四舍五入：浅强调/次强调压强卡实算4.07–4.33:1不合格，双端压深至精确≥4.5（陶土9E4020/7D560C、睡莲次10685B、雾粉次8A4828、鼠尾草次6E5C26、雾蓝灰次685A4E、暖金7D560C/9A3F1F），6ar门逐对实算断言。工具栏44命中：iOS圆钮面横屏视觉40扩命中至44（Native/Glass双面），安卓槽恒≥44dp。
- 原生工具栏分组：编辑器撤销/重做同胶囊分组、导出主钮与关闭独立（双端）。行为包抬version：manifest版本改时间单调[300,分钟高,分钟低]（2020起分钟），恒高于旧哈希版上限256、每分钟抬升，重导出不再因版本更低被游戏忽略；min_engine[1,16,0]不变。
- LiveActivity系统计时：新增Widget扩展（锁屏+灵动岛），状态只带倍速折算起止日期，Text/ProgressView timerInterval系统逐秒推进不手动刷；播放起、暂停/切曲/seek/变速随updateNowPlaying更新区间、停播结束。安卓胶囊inset：Dock底距取设计边距与导航栏inset较大者。tick叠加：prunedTickJSON同名注册去重保序双端，防tick函数双跑。selection稳定ID：色块/命令预览/信息行去offset改内容ID。面板两档：设置/方式/说明面板medium+large两档（横屏全高不变）。采样全局上限48k双端硬钳（iOS sessionRate、安卓原生率分支）。
- 签名轮换留证明：docs/signing-rotation-proof.md 落现行debug证书SHA-256 f31b725b…与27.8.36包哈希、轮换须留旧/新指纹+lineage+双验摘录。重复音合并核对：选曲/扫描/函数三路径双端均已同tick同声同音高能量sqrt(Σv²)合并并计数上报，无漏路径，不重复造。
- 采样率限幅同采样全局上限48k（SF2链偏好48k不变）。玻璃合并省GPU核对：iOS滚动雾已单层渐变+原生scrollEdge、Dock雾无材质层；安卓单环境光层半分辨率录制+缓存复用，无重复玻璃层可再合并。zoom转场：Dock封面钮matchedTransitionSource→播放页navigationTransition(.zoom)（手机/平板双源）。
- 第18-21条审计：18横屏开关已全局UI2Landscape.isCompact(verticalSizeClass)单口径（iPhone横屏compact、iPad regular），紧凑版式各页已切单行/缩高。19电平表TimelineView封30fps（横/纵双表，橙线原已30fps）。20玻璃容器与历史翻车冲突不回归：不罩按钮层，玻璃各自non-interactive、命中层在上。21音符盒密堆不适用：本塔为命令块playsound塔、pitch直算不折叠为既定规矩，无音符盒模式，不折叠0-24。
- 第22条安卓审计已符合：BlurEffect仅挂自录环境光快照层（半分辨率录制+缓存键复用），不读兄弟层；静态壁纸模糊预生成缓存。
- 第23条全仓扫：面板5处全medium+large（Editors fraction改medium）；selection无下标ID（onboarding页序恒定除外）；玻璃层iOS单层glassEffect/材质雾、安卓单快照层；白字压最亮底黑0.55=4.69:1≥4.5（54%门槛4.588）。
- SF2预载：双端启动后台整库加载选中库不分模式（iOS探针AVMIDIPlayer保留暖缓存、换库重预载；安卓句柄预装），首次切真实乐器不等加载，失败静默正式播放原回退链。
- 升版27.8.38/build136/vc102配套同步+preflight 6ar门。held-back release.yml未碰。未验：双端编译CI首跑、真机空/小 db 文件加解密往返。

## 2026-12-28 · v27.8.37 封面发白+设置按钮协调批（本地未推送）
- kotiya 真机截图：浅色歌单封面发白、设置页按钮不协调。彻底排查根因：封面发白是顶雾三层叠加（根层96+曲库160+overlay148，强度0.85/0.85/0.92）+ GradientBlurScrim 近实画布色停靠0.96/0.88，浅色即白雾盖封面；底雾双层（曲库160+Dock140）；卡片滚动过渡半透明至0.55透白底；浅色 GradientBlurMelt 全强奶油白融底。安卓同类 ShellRoot 顶0.92/底0.94 近实雾罩窗口。
- 修：删根层顶雾与曲库第二层顶雾只留一层，色雾停靠降0.62/0.38/0.12、滚动边缘雾0.28、卡片滚动透明降0.18、浅色融底半强（黑罩保白字）、hero顶罩0.28、Dock底雾104/0.65；安卓顶72底104、alpha0.58/0.62。顶底渐变模糊保留不硬切，只是不再洗封面。
- 设置按钮：完成对勾56白圆压17标题→视觉44图标17；主题模式 chip 按字宽不等宽+横滚雾黑带→等宽分段胶囊轨；风格卡色块16/套装28/自定义28三套→统一24，风格卡白圆勾→与套装同款强调色圆角方勾24；自定义「使用」文字钮+色轮双入口→删使用钮、选色即用、点行恢复。安卓色块28→24同步。
- 升版27.8.37/build135/vc101配套同步+preflight 6aq门。held-back release.yml未碰。未验：双端编译CI首跑、真机封面饱和/设置按钮观感。

## 2026-12-28 · v27.8.36 双端编译修复
- eec8857 双端 CI 失败：iOS cardColor 误加进 UI2WorkshopStep（switch 全是 UI2PipelineMethod case、调用 item 无此成员），移入 UI2PipelineMethod；安卓 Compose ViewConfiguration 无 doubleTapSlop（原生才有），改 touchSlop*2。加 6ap 门（枚举归属+doubleTapSlop 清零），版本不变推送重建。失败记录 iOS run 52256236784/安卓 52256236789 待删。

## 2026-12-28 · v27.8.36 安卓修复+iOS外观同步+设置层级批（本地未推送）
- kotiya 纠正：红绿灯只去圆内叉/最小化/最大化符号、圆本身保留（27.8.34 误删整组）；框选标题栏整条拖不动、要求彻底排查。连批：卡片白色渐变清零、全部权限弹窗被盖置顶、方式弹窗黑配黑、方式卡恢复彩虹色、加黑白灰背景随套装、底栏大圆缩小配图标、底栏渐变模糊、顶底都渐变模糊；后定只改安卓，又追加苹果外观同步、设置页尺寸层级全查、黑白灰只换背景文字强调（红绿灯/彩虹卡/封面/状态色保留彩色双端）、深灰底、iOS纯黑安卓深灰。
- 标题栏拖不动根因三处：双击 detectTapGestures 叠在拖动手势内层先消费 down，拖动见 isConsumed 跳过；整窗聚焦 onPress 同链抢手势；缩放手柄 TOP 高32/四角36/左右柄压标题栏大半。修：双击并入 windowDragGesture 同手势判定、聚焦改 Initial pass 观察不消费、TOP/上角只占玻璃外环14dp、左右柄从标题下沿起、最大化拖动先还原用存档 rect 跟手。红绿灯纯色圆恢复（13dp/中心距22/热区22x48，无符号）。
- 权限弹窗：用途确认框旧在选择器 Dialog 外组合，无论顺序都在主窗口层被独立 Dialog 窗口盖；移进 Dialog 内容 BoxWithConstraints 最后一层同窗置顶。
- 卡片白渐变三处清零（Ui2Card+ExtraPanels 两处深色白0.10渐变）；方式卡七种彩虹深色（B3261E/9A4A12/7A5A00/1E6B34/175E8C/3D4FA3/6B3FA0）白字显式给色修黑配黑、选中橙环+勾；黑白灰套装 mono（画布121212/F7F7F7、卡EDEDED、面板1E1E1E，背景随套装，neutral 迁移改 mono）；底栏封面圆 slot-8→32dp 环36 配23dp图标；ShellRoot 顶96/底140 画布色渐变模糊层（窗口上、底栏下、不拦触摸、随套装色）。
- iOS 外观同步：黑白灰套装 mono（深纯黑000000/浅F7F7F7/面板1C1C1E，安卓同套深灰121212/面板1E1E1E），单色风格背景同走 mono 套装；文字中性灰阶（双端 Win/DesignTokens），themed 功能色恒原样、封面恒彩色（删灰度开关、monoGray恒false）、收藏星/危险/成功状态色保留、红绿灯双端同色FF5F57/FEBC2E/28C840纯圆无符号；方式卡七彩虹白字选中橙环；底栏封面圆52→40环44命中56不变；根顶96渐变模糊+Dock背后底140渐变模糊不拦触摸随套装画布色；iOS 卡片无白色填充渐变（仅玻璃高光描边保留）。
- 设置层级全查双端：分组/分类标题17粗（安卓分类15、手机详情18）、行标题统一15（旧14清零）、说明12、控件/值13、徽记11；间距归4倍数（页边24/组间16或24/卡内16/标题说明8/标题细节4），套装网格距16、卡内距16、色块28、勾24、模块徽48；外观套装改名（七套含黑白灰）。
- 升版 27.8.36/build134/vc100 配套同步（project.yml/build.gradle/preflight 期望+6ao门+6al门修正/README/AGENT_HANDOVER/HANDOFF/docs/release-27.8.36.md 口号首行）。held-back release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机标题整条拖/红绿灯点按/权限框置顶/方式卡彩虹对比/黑白灰双端底色/设置层级。

## 2026-12-28 · v27.8.34/35 双端编译修复二
- CI 真错误：iOS SettingsUI:580 group 的 content 非 escaping 传 PhoneModule（@escaping）挂，标 @escaping；安卓 Ui2Onboarding:238 systemBarsIgnoringVisibility 实验 API 未 OptIn 挂，补 ExperimentalLayoutApi import+@OptIn（同 MainActivity 口径）。加 6an preflight 门防回归，版本不变推送重建。

## 2026-12-28 · v27.8.34/35 双端编译审计修复
- 双线静态审计 0b7b380：iOS 14 个 Swift 文件无编译级错误；安卓 17 文件仅 1 处必挂——删红绿灯连带误删 WindowFrame 的 layout.width import，ResizeHandle 两处 .width(32.dp) 未解析。补回 import 并加 6al preflight 门防回归，随 27.8.35 一并推送重建。

## 2026-12-28 · v27.8.35 playsound pitch域+每音玩家位置（本地提交未推送）
- 核对：正常 MIDI pitch 直算约 0.0055–136 在域内，但塔路径格式化未钳（iOS 鼓钳 0...1000、安卓 fmtPitch 原样/畸形抛错），外来/畸形 pitch 可写出 >256 域外命令；函数路径已钳。修：双端格式化层统一 sanitizedPitch（塔/函数/预览/去重键同口径，直算不折叠、超 256 钳顶、非有限/非正回落），安卓桶内直写与内容签名同步钳，iOS 去重代表音与钳顶计数全路径一致。
- 每音玩家位置：塔 execute @a 逐人、函数桶网易 @s[scores]/国际 execute as @a at @s positioned，playsound 本体恒 @s ~ ~ ~ 单份、声源抬该玩家头顶上方（眼高+3*vol 防移动声像摆）、minvol=vol。安卓包自检补逐行真解析（参数个数/@s 位置/pitch (0,256]/minvol/包装前缀同 iOS），自检加 pitch 1000/0/负数钳制例。
- 升版 27.8.35/build133/vc99 配套同步（project.yml/build.gradle/preflight 期望+6am门/README/AGENT_HANDOVER/HANDOFF/docs/release-27.8.35.md 口号首行）。held-back workflow+release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机域外 pitch 曲目与多人位置听感。

## 2026-12-28 · v27.8.34 平板闪退根治+顶栏两行+莫奈套装+开屏平板（本地提交未推送）
- kotiya 平板安卓录屏：空曲库中控台点「进入工坊」黑屏闪退；连批要求标题栏灵敏/不用长按直接拖、申请全部文件窗口被覆盖点不动修置顶、大卡空间浪费卡片避让筛选栏底栏、搜索页顶栏全拆重做最多两行相同元素不双份、安卓红绿灯去掉其它图标留、外观自定义颜色+几套莫奈色、平板适配、开屏平板适配、深色高光可渐变去掉、手机界面模块化重做。
- 闪退三路审计：拆分算术/滑杆/chips 首帧不组合排除；嫌疑首帧裸 prefs 读（Ui2Workshop bucketLineCapManual 新键裸 getBoolean、LibraryNames 裸 getString 仅工坊调用）、tab 恢复未钳制、Win2Rect NaN 放行、方式弹窗+Genie+模糊首帧叠加、AppLog 只设置页 install 崩溃无日志。修：裸读全改安全读（工坊/LibraryNames/曲库行三处）、tab coerceIn(0,1)、clamped/updateDesktopSize isFinite 兜底、AppLog 挪 MainActivity.onCreate、方式弹窗延时400ms入场后挂、拆分无歌早返回默认4000+自动应用门 splitNotes>0+极小歌自动档下限100+估算 remember+单首滑杆步进10统一。
- 标题栏：安卓 windowDragGesture 加 slopDp 标题栏2dp直接拖跟手、iPad minimumDistance 2→1；安卓红绿灯函数全删标题左对齐，关/最小化走任务栏 dockTap/长按菜单/双击最大化/返回键，桌面任务栏 Dock 图标全留，iOS 红绿灯不动。FilePicker 用途确认窗移到选择器 Dialog 之后置顶可点。
- 搜索/大卡/避让：安卓搜索+曲库顶栏两行无卡套层、删双份计数/导入钮/管理行、精选大卡缩小矮窗不显、列表 contentPadding 避让筛选与底栏不双重垫 Dock；iOS 搜索顶栏188→116pt两行、筛选/批量栏改 safeAreaInset 自动避让、删集合名/工具钮双份。
- 外观：六套莫奈（陶土橙默认/睡莲紫蓝/雾粉/鼠尾草绿/雾蓝灰/暖金）双端同套同名同色值整套生效（强调/次强调/底色倾向/线色），套装外自定义色（iOS ColorPicker/安卓 HSV 滑杆），ui2AccentV1/ui2CustomAccentV1 持久化，自定义种子钳制保 AA、onAccent 亮度自动黑白，色块圆角方无圆点，安卓 keyColor 跟随保持非 Monet Neutral。
- 开屏平板：双端短边≥600 平板档限宽640居中、口号46一行窄平板反推收小、跳过/指示热区补齐、安全区避让、安卓 DuetLines 线宽改 dp 口径对齐 iOS、平板线宽放大封顶1.25；iOS 新建 UI2Onboarding.swift 根容器+设置重播同指、旧 SettingsUI 尾段双份删。
- 手机模块化：安卓 LocalPhoneForm+PhoneModule、iOS ui2PhoneForm+同名容器，曲库/搜索/中控/设置模块头与间距统一（页边24/卡间16/标题说明8），工坊层叠-8保留（定版门）；装饰渐变改纯色、深色高光与功能性 alpha 遮罩保留。
- 升版 27.8.34/build132/vc98 配套同步（project.yml/build.gradle/preflight 期望+6al门/README/AGENT_HANDOVER/HANDOFF/docs/release-27.8.34.md 口号首行，6f 红绿灯门改断言摘除）。held-back workflow+release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机平板点工坊/标题拖/用途窗/顶栏两行/莫奈套装/开屏平板/手机模块化。

## 2026-12-28 · v27.8.33 拆分极限档+默认自动+每档标注（本地提交未推送）
- kotiya 追问自动建议是否最优（答：加载折算 3000 是估的、未真机校准），随后定「选择一定要极限一点」，又补「默认自动建议，每档标文件数每刻翻行」。
- 修：档位 12→16 档，极细 10/25/50、极粗 9000（留 functionCommandLimit 10000 余量不顶满），范围 10...9000 全链同步（核心钳制/持久化/校验/滑杆 10 步进/自检硬上限 9000）；极细/极粗 chip 带标记，警告说清代价（极细文件多加载慢、极粗整桶求值卡）。默认自动：手动标记 bucketLineCapManual 持久化，未手动时单首/批量/曲库三处跟随建议档（iOS onChange initial、安卓 LaunchedEffect），拖滑杆/点档转手动、点「自动建议」回自动，界面标「自动」。每档 chip 标该档文件数+每刻翻行（单桶最多行+桶数），双端 label 同源函数。安卓自检加极细/极粗两例；preflight 新增 6ak 门。
- 升版 27.8.33/build131/vc97 配套同步（project.yml/build.gradle/preflight 期望+6ak/README/AGENT_HANDOVER/docs/release-27.8.33.md 口号首行）。held-back workflow+release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机极限档加载/播放与默认自动跟随。
- 注：27.8.32 双端构建在跑（提交 3ede726 已推送），本批在其上本地叠加，推送时一并带上。

## 2026-12-28 · v27.8.32 拆分按复杂度自动建议+12档（本地提交未推送）
- kotiya 真机截图《鸟之诗》1061 音/3:00/1244 行/1 桶：固定推荐每桶 4000 不合理，问为何不能按播放复杂性和执行次数自动建议、选项也不多。执行模型核实：每 tick 调度只进当前桶，但桶内每行带 clock 精确门控逐行求值、调度文件每 tick 扫全部桶 dispatch 行，每 tick 求值量≈单桶行数+桶数，整曲≈时长×（单桶行数+桶数）；小歌 4000 一桶每 tick 白扫整曲 1244 行，固定推荐实际最重。
- 修：双端 recommendedSplit 按总执行行数（音+活动栏）/平均密度/峰值密度逐档模拟，成本=时长×（单桶行数+桶数）+每文件加载折算 3000 求值×文件数取最低档（同成本取大档少文件）；《鸟之诗》建议 100 行/桶（每 tick 约求值 113 行、约 19 文件），Infinity 量级建议 300。档位扩到 100/200/300/500/750/1000/1500/2000/3000/4000/6000/8000 共 12 档 chips（建议档带「荐」）+滑杆 100 步进，下限 500→100 全链同步（核心钳制/持久化/校验/滑杆）。单首/批量（总音数+最长时长）/曲库管理三处双端都有自动建议按钮+理由文案（执行行数/平均峰值/每 tick 求值/文件数）。警告口径改：≥6000 每 tick 整桶求值重、文件>200 加载慢，删旧「<2000 偏小推荐 4000」。
- 安卓自检加自动建议三例（小歌 100/大曲中档/密集在档位表）；preflight 新增 6aj 门。升版 27.8.32/build130/vc96 配套同步（project.yml/build.gradle/preflight 期望+6aj/README/AGENT_HANDOVER/docs/release-27.8.32.md 口号首行）。held-back workflow+release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机自动建议与细拆播放流畅度。

## 2026-12-28 · v27.8.31 导出格式不按语法过滤（本地提交未推送）
- kotiya 真机截图：世界包导出选国际版新语法时 07 只剩国际版世界 .mcworld 一种，明确「不要根据语法选择，有什么用什么都可以选」；后纠正不是压导出卡高，只改导出不按语法过滤。
- 修：iOS visibleExportKinds 世界包恒 [.flatWorld, .mcworld] 双格式，不再按 commandStyle 过滤；安卓本就双格式 listOf(FLAT_ZIP, MCWORLD)，同步改方式说明文案锁死。双端方式说明改「网易 zip 与国际 .mcworld 都可选，不按语法过滤」，旧「格式跟随语法/07 只出当前语法那一种」口径清除。语法仍决定生成内容，格式与语法不一致的警告确认保留。导出卡高度未动。其它地方全扫：iOS 批量导出 kinds 恒 [.structure,.flatWorld,.mcworld,.functionPack]、安卓批量 BatchKind.entries 全列、安卓工坊双格式，本就不按语法过滤，6ai 门锁死防回退。
- 导出加解密用户自选：iOS 世界/塔注入方式步组无 06 步、07 步原无加密选择器（截图 07 只有格式卡），复用现有 saveEncryptionSelector 放进 07 导出步（不新增控件，结构方式不显）；安卓 07 步本就有加密/解密选择。批量导出跟随工坊选择器不变。重复加减指重复加密/解密：双端 transform 逐文件按魔数判状态，已加密选加密原样保留、明文选解密原样保留，不重复变换，6ai 门锁守卫。
- 升版 27.8.31/build129/vc95 配套同步（project.yml/build.gradle/preflight 期望+6ai 门/README/AGENT_HANDOVER/docs/release-27.8.31.md 口号首行）。held-back workflow+release.yml 未碰未带。未验：双端全量编译靠 CI 首跑、真机双格式导出。

## 2026-12-28 · v27.8.30 安卓真错修复 OrCanceled/index推断+6ah门
- 真错根因：Compose 库无 changedToUpOrCanceled 扩展（只有 changedToUp/Down 与 IgnoreConsumed 版，官方 API 参考核实），Ui2Slider 导入+调用未解析；LazyGrid count 版 items 是 LazyGridScope 成员函数，别名导入 gridItems 只带 List/Array 扩展重载，gridItems(filteredSongs.size) 两处 index 推断不出。
- 修：Ui2Glass 滑杆抬起/取消收尾改 changedToUpIgnoreConsumed（轻点定值仍只认未消费真抬起 changedToUp）；McSimulator3D 拣选循环外层同改（取消退出循环不误选，内层拣选条件不变）；Ui2Workshop 批量歌单改 itemsIndexed 扩展（key 带 index+id 防重复 id 闪退不变）。同类全扫：OrCanceled 零残留、其余 gridItems 全 List 形、其余手势循环已用 !pressed 收尾。
- preflight 新增 6ah 安卓真错回归门，quick 全过后提交推送重触发 CI。held-back workflow+release.yml 未碰。

## 2026-12-28 · v27.8.30 安卓CI首跑 tablet未解析转述核查+6ag门
- 安卓构建 #123 失败，浏览器转述 Ui2AppShell.kt:147/154/161/170/180 Unresolved 'tablet' 5处；核查仓内无 Ui2AppShell 文件、无裸 tablet 标识符、路径包名与仓结构（midi/android + ci.kz.kotiya）对不上，转述失真，真错误未留存（失败记录已删）。
- 同类全扫实证：tabletMode 定义 Dock.kt ShellDock 参数、引用 Dock 内 2 处 + ShellRoot 传参齐全；任务栏 taskbarMembers/lastMinimized/reportTaskbarIcon/genieTargetDp 定义引用齐全；Mochi 0.7.0 AAR 实查 PaletteStyle、ColorSchemeMode.System/Light/Dark、MochiChipColors、MochiSwitch/Segmented/Checkbox defaults colors 参数、MochiButton/Chip/Switch colors 参数全存在且参数名一致；0.8.1 已删 MochiProgressBar/MochiRoundedRectangle/MochiCapsule/mochiGlassMaterials 等旧 API，不可升版，双模块继续同钉 0.7.0。
- preflight 新增 6ag 平板任务栏解析门（tabletMode 定义/传参/引用、裸 tablet 禁现、Mochi 双模块同钉 0.7.0），quick 全过后推送重触发双端 CI 以真日志为准。held-back workflow+release.yml 未碰。

## 2026-12-28 · v27.8.30 真机反馈批（本地提交未推送）
- kotiya 安卓真机反馈：拖动不灵敏、对比度很乱、窗口最小化后没提示/没入口恢复、关闭全屏/最小化后 Dock/任务栏要有图标可恢复、P0 点工坊闪退。四路并行审计根因：闪退=进工坊解析+估算+预览三份全量拷贝 OOM（只 catch Exception）+播放中整屏重组+expanded 恢复模拟器首帧+batch 逐 tick 估算+prefs 裸读；拖动=Compose 默认 18dp touchSlop 全 App 无覆写+MochiSlider 相对拖动弹簧滞后+每帧写全局状态；对比度=Mochi Monet 壁纸取色泄漏（控件颜色随壁纸）+选中 10 套+容器差太小；最小化=平板撤 Dock 后「全部」钮/开始菜单无状态标识、动画飞向不存在的底部中央 Dock、关非固定窗图标消失。
- 修复双端：工坊音符门 30 万/parseCached/方式选定前不启动重活/catch Throwable 降级/expanded 不恢复/splitEstimate 算术化/prefs safe getter/rememberSaveable 显式 key/preset 白名单；安卓 touchSlop 8dp/自研绝对定位 Ui2Slider 替换进度与推子/落盘节流/3D 补位移提速/缩放手柄 32-36dp/引导跟随/歌词跟随避让；iOS 拖动方向门减小。对比度断 Monet（System/Light/Dark+keyColor B44A24+Neutral）+桥接显式 colors+选中强黑弱两档+次级统一+Dock tint 0.60+边框抬高；iOS tertiary 倒挂修正+卡面描边抬档+选中统一。任务栏：安卓平板左下真任务栏成员制持久化（关窗/最小化不丢图标）+2dp 线条状态标识+最小化提示可点还原+Genie 吸入图标+开始菜单已最小化分区+返回先退全屏；iOS 平板四 tab 任务栏+Menu 分区计数+最小化动画焦点转移+关窗清 maximized/minimized。
- 升版 27.8.30/build128/vc94 配套同步（project.yml/build.gradle/preflight 期望+6af 门/README/AGENT_HANDOVER/docs/release-27.8.30.md 口号首行）。held-back workflow+release.yml 未碰未带。未验：双端全量编译（本地缺编译器/内存门，靠 CI 首跑）、真机闪退复现条件（大曲/播放中）、拖动手感、任务栏布局与 Genie 落点、深浅观感。待批准推送双端构建验包。

## 2026-12-28 · README/Release 横幅换随机游荡线条头图
- kotiya 要求：头图只留口号居中不规则字、其它全删，线条改不规则游荡，每张图线条都不一样随机生成。新增 docs/make_release_banner.py（默认系统随机播种，每跑一次线条走向/打圈/粗细顺序/不规则字排版都不同，--seed 可复现某一张；7 根线随机边缘入场、曲率随机游走、横穿竖穿打圈后出屏，无图标无圆点）；连跑 3 张样本哈希全不同验证随机性，成品 docs/release-banner.png（1600×900）同步 ~/workspace/your_files/mc-2829-release-header.png。
- README.md 与 docs/release-27.8.29.md 横幅引用同步改 release-banner.png，旧 docs/release-banner.webp（含旧图标+27.8.28 字样）删除。版本不变 27.8.29/build127/vc93，held-back workflow+release.yml 未碰未带；纯文档/图片改动不触发双端构建。

## 2026-12-28 · v27.8.29 双端首跑编译四错修复（本地提交未推送）
- 安卓：Ui2CoverPicker produceState 委托 bitmap 不可 smartcast，落本地 shownBitmap；WindowFrame onStep 原误插标题栏 windowDragGesture（无此参），移至 ResizeHandle 调用点，读屏放大/缩小 40dp 动作真接通。
- iOS：UI2Shell tabletForm ?? 比较加括号（优先级）；WorkshopUI doneCardView 调用参数序改 stale 在 saveState 前，与签名/另一调用点一致。
- 全仓同类扫：Kotlin 委托 smartcast 候选 10 处逐个核（均 !!/?:/orEmpty/等值，无需 smartcast）、when(委托枚举) 无 is 分支、Swift ?? 比较其余均已加括号或数值口径。preflight 新增 6ae 双端编译回归门，quick 全过（15s，版本 27.8.29/127/vc93）。held-back workflow+release.yml 未带。待父级推送重建双端验包。

## 2026-12-28 · v27.8.29 升版（五轮58提交已批准，本地提交未推送）
- kotiya 已批准凌晨五轮审批清单全部执行。本批升版 27.8.29/build127/vc93：midi/project.yml、安卓 build.gradle.kts、preflight 期望值默认值三处同步；README 当前版本行、AGENT_HANDOVER 现行版本同步；新建 docs/release-27.8.29.md（口号首行，五轮要点：点按热区/读屏合并、顶栏方式隔离/弯音明示/完成卡指纹/保存分享取消/指令名与存档指纹、AA地板/壁纸遮罩/动画总闸/Dynamic Type、窄分屏段宽/iPad增列/形态滞回/IME挖孔/3D横屏/DAW最小高、封面异步解码/正则预编译/橙线30fps/死代码删约970行；头图用 docs/release-banner.webp，旧 27.8.28 头图含旧版本号不复用）；preflight 6t 口号门改查 release-27.8.29.md 首行。
- held-back workflow+release.yml 未碰未带。下一步（父级）：推送 699729a..本提交触发双端构建，实时看双端进度，失败读日志修并删失败记录，验包（版本/包名/签名/包体/图标/最低系统）全过后发 27.8.29 正式版 Latest 并直发双包。单独项（R8/零圆点化/零调用API与Supabase骨架删）发版后单独推进不混批，ABI分包不做。

## 2026-12-28 · 夜审第5轮 回归自查收尾（本地未推送）
- 对照翻车清单逐项复查前四轮53提交：顶/底栏点不动、触摸遮挡、安全区贴底、模态卡死未复发；功能硬规矩全未改坏（min_engine[1,16,0]/function名=输出名/双写注册/音摊开不删/活动栏两行/曲名同屏默认填对/原时长节拍/pitch直算/导出≠注入文案，WorkshopEngine/Inject前四轮零改动）。
- 已修：安卓动画总闸漏网统一（窗口几何显隐/按压/入场交错补系统减动效、ModuleEnter补优雅动画）；外层热区读屏无标签双节点三处合并（TitleBarButton/MochiActionChip/TrackRowIconButton）；iOS播放页壁纸保底遮罩配套（Studio有壁纸换wallpaperVeil同底布口径）；DynamicType三元/残留文字转scaledFont共9处（文字类写死字号清零，剩图标/画布）；preflight三处恒真模拟（开屏/卡组/对比常量）改真读源码断言+新增6ad门（总闸/读屏/壁纸遮罩/min_engine/DT不回退，毒样本实测能拦）。
- 版本不变27.8.28/build126/vc92，held-back workflow+release.yml未碰。本轮5个本地提交（续1–5，含HANDOFF与A/C审计跟进：waveform双闸/装饰圆点删/死定义删/AGENT_HANDOVER更新/安卓文案对齐），五轮共58个待7:30审批（更正：第4轮条目「共52个」应为53，16+其HANDOFF=17）。preflight quick基线与每批全过（18–28s）。未验：Kotlin全量/iOS签名/真机（动画开关、TalkBack合并、壁纸反亮度播放页、大字体、三元字号旋转响应）。建议下版27.8.29/build127/vc93，升版同步清单与五轮发布要点见夜审日志round5/mc-workshop-approval.md。剩余：弯音统计与真滑音、混音台固定metrics、形态跨阈值状态上提、安卓平板76dp/曲库密度、零调用API与功能状态圆点待定、R8/ABI/压仓件单独定。

## 2026-12-28 · 夜审第4轮 多设备空间/性能包体（本地未推送）
- iOS空间：曲库/工坊/搜索三页顶栏窄分屏320段宽按实测内宽反算（约49/75/67）+段字缩0.75不再溢出挤圆钮；专辑网格按可用宽增列（iPad最大化5列填满、竖屏3×240，手机账不变）；功能页智能/推荐/批量与导出记录adaptive(340)按宽1/2/3列、歌单网格实测宽分档2/3列展开横跨整行、工具页宽≥720双栏、Bento adaptive(160–220)、工坊堆叠卡封顶860居中、Dock/导入浮卡封顶560、背包限宽420/预制封面限宽560、轮播封顶560按高保1.58比例；平板窗环境值ui2InTabletWindow使转盘/批量栏底距去Dock避让只留16；形态滞回进620/退580防拖分屏临界重建；iOS死代码删78行（exportSourceSelector/Row、tabBinding，零引用已查）。
- 安卓空间：根层insets并IME+挖孔（全屏ime∪cutout、非全屏再并systemBarsIgnoringVisibility），键盘不再盖Dock/聚焦框、横屏挖孔不压面板；3D全屏画布吃剩余高封顶640、选中卡限高112内滚、横屏底部控制可达；MIDI编辑器标题/卷帘两行窄窗横滚不裁chip；文件框大小列<560收64与行同步；窗口缩放手柄补读屏放大/缩小40dp动作；DAW最小高音轨/卷帘380、混音460（旧300轨道区只剩约12dp）；首次桌面尺寸默认位迁移（无存档全迁、有存档只迁恰停默认位且朝向/档位已变，竖屏平板首启不再套横屏位）。
- 性能包体：ui-tooling-preview改compileOnly+debugImplementation出正式包（BOM双配置）；安卓橙线封顶约30fps与iOS同口径；封面图16MiB LruCache+降采样长边约512+IO异步解码（缓存命中同步零闪烁，旧1024²全尺寸组合线程同步解）；存档扫描正则提常量只编译一次（每块/每命令现场编译清零，rangeRe含动态名保留）；开始菜单搜索真实计数+截断明示、设置导出记录截断明示；存档重扫事件哈希进指纹（同计数内容变标过期，节拍表下标同步11）；去「●未保存」文字圆点；语法样例10→11sp。preflight新增6ac门（多批扩充），quick每批全过（末批28s）。
- 版本不变27.8.28/build126/vc92，held-back workflow+release.yml未碰。本轮16个本地提交a9e9765..3c7f2b6（加本HANDOFF提交），第1–4轮共53个待7:30审批（第5轮更正计数）。未验：双端全量编译（安卓无JDK口径/iOS靠Groundbox）、真机iPad分屏/最大化/窄宽顶栏、平板底距与滞回、IME/挖孔、3D横屏、封面异步首帧、Preview debug渲染、事件哈希stale、首次尺寸迁移。建议下版27.8.29/build127/vc93。剩余：弯音受影响音符统计与真滑音、DynamicType三元/变量字号、iOS形态跨阈值页内状态上提、iPad默认双窗重叠24–44保留观察、安卓平板底部76dp预留与曲库密度/音色列表全量组合、R8/ABI单独定。

## 2026-12-28 · 夜审第3轮 深浅对比/动画总闸/DynamicType（本地未推送）
- 对比：iOS onCard AA地板只管浅色、深卡压内层底0.55约4.0:1/0.45约3.2:1→双模式地板0.72，安卓wsInk文字意图地板0.72（0.65内层底4.26:1）；主路徽章onCard压accent全色板1.1-3.0:1、方块选中标签写死.black浅色1.4:1→primaryInk；faint深9A8D80压panelAlt4.14→B0A294、danger浅C04545 4.43→B83A3A、安卓textDisabled同步。
- 动画总闸：安卓ui2MotionEnabled（优雅动画关/系统减动效瞬时）接展开/状态行/歌词/开始菜单/电源/AnimatedContent九处/Dock按压/窗口阴影/红绿灯/进度/环境光/橙线；iOS滚动变换带闸恒等、轮播关时整卡恒等、橙线补优雅闸、星标/随机bounce关时不弹；开屏页高@ScaledMetric。
- Dynamic Type：文字类大批转scaledFont（功能/曲库/文件框/工作室/搜索/标题/工坊140/歌词/乐谱/壁纸/编辑器/混音/模拟器，scaledFont全仓74→463 grep口径，图标/画布draw保留），含字固定高改minHeight、防挤收紧；窄屏Dock<400dp槽44装下四图标（360dp账）。
- 对比审计批：自定义壁纸反亮度时背景直压字跌破→双端壁纸保底遮罩（深黑78%/浅奶油85%）；陶土橙作非文本指示浅色1.87-2.96:1→duetOrangeIndicator/OrangeIndicator（浅B44A24，装饰橙线不变）；安卓步骤折叠编号去alpha、预制封面占位深色序号改暖白；iOS红绿灯加描边、自绘开关/滑杆关闭轨改暖灰+白拇指描边。
- 完成卡参数指纹双端：按kind过滤字段（函数含指令名/桶行、注入含加解密、结构含布局、塔含坐标/预置，批量含勾选顺序/曲名/指令名/共享参数，存档含形式/输出名/指令名/语法/扫描计数、仅注入比加密），改相关参数标「参数已改·需重新生成」、无关不误报；iOS结构卡位置改无固定世界坐标+生成时占地。
- 歌单：iOS已入单默认前60+显示更多每次+60（网格内Lazy不生效，大单展开不再全量建行，播放队列仍完整）；双端resolve曲库索引只建一次下传。
- 死代码删346行：安卓MidiEngine.parse约295行+RawNote、iOS buildFunctionPack/spreadTicks包装、安卓injectIntoSaveZip ByteArray入口（定义外零调用已查），preflight 6ab加防回潮门。
- 保存/分享口径：iOS分享统一完成回调，取消纠正状态+完成卡保存状态行（待保存/已分享记录已落），存档三条路与功能页批量成功落记录去重、打包存档补完成卡可再次分享、批量取消可再次分享；安卓保存选择器结果回调（取消/失败纠正工坊状态）、recordOnce同一生成件重复保存只记一条、分享明示安卓不回传不落记录、直接导入成功落记录。
- preflight新增6ab门，quick多轮全过（末批20s）。版本不变27.8.28/build126/vc92，held-back workflow+release.yml未碰。未验双端编译/真机深浅/动画开关/大字体/窄屏/指纹逐kind/分享取消真机，待7:30批准推送构建后验；建议下版27.8.29/build127/vc93。剩余：弯音受影响音符统计与真滑音、DynamicType三元/变量字号与混音台固定metrics、overlay双重避让待模拟器核、CompactSlider/MSButton/缩放手柄/挖孔IME、安卓scanArchive重扫同计数内容变化不标过期。

## 2026-12-28 · 夜审第2轮 功能逻辑/命中/无障碍（本地未推送）
- 续（逻辑审计批一/二，提交 b68ba33/171194e/5f8ddb4）：iOS存档指令名非法顶栏分享isBusy泄漏修、双端批量完成卡挂载可达（安卓batch-structure前缀对齐）、iOS来源按方式定死、行为包被勾选劫持回切原方式、导出中方式条/勾选/全选反选清空禁用、批量卡stale误报修、安卓混音确认重置补移调、全选改「全选当前列表」、记录页去导出与塔注入展开步按当前方式、安卓空库指路存档方式、iOS存档0 playsound禁用生成、安卓archivePick已消费守卫；指令名清空回自动双端+iOS非法名不落盘；完成卡加解密文案按进出判手动；安卓主按钮就绪纳估算/零音/指令名；安卓存档方式补导出行为包(.mcpack/+节拍表zip)与打包加解密入口（旧分支永不渲染）；完成卡加待保存明示；安卓手选曲被删清失效pickedId明说；世界包详情明示格式跟随语法。preflight quick多轮全过。未验双端编译/真机。剩余：完成卡参数指纹stale、弯音受影响音符统计与起音弯音、Dynamic Type其余页、歌单已入单非懒、安卓MidiEngine.parse死代码待确认引用。
- 逻辑：安卓顶栏快速导出钮无视当前方式恒导网易世界zip（iOS上轮分享P1配套漏项）→只世界包方式真导出展开07，其它方式明说指路展开主按钮步；弯音轮导出丢失从静默改双端明示（解析计数偏离中位弯音，iOS 01警告行/安卓parseWarning，滑音不保留音高按原音符；真滑音支持仍专项）。
- iOS命中系统修：横屏分段/Dock段命中40→44、次级分段扩3算错42→扩4、文字钮裸Button命中≈字高统一textButtonHitTarget撑44（20处）、搜索框横屏40→44、搜索顶栏行高与胶囊同源（旧40/44靠溢出重叠）、平板红绿灯宽28→44中心距44、McFolder扩命中43→45、Editors钮38→44、管理这首歌32→44；进度条命中28→44+VoiceOver value/hint/adjustable±10s（旧VO听不到位置不能调）、seekGroup52→64；循环list/off视觉全同→list accent+hint；clear玻璃文字容器3处改regular保对比；曲库尾菜单overlay压状态图标→行预留尾44；歌单添加曲目全库建行→搜索+前60行；设置页Dynamic Type第一批58处scaledFont。
- 残留：死代码UI2DepthModalContainer+参数枚举548行零引用删；preflight新增6aa门。preflight quick多轮全过。版本不变27.8.28/build126/vc92，held-back workflow+release.yml未碰。未验：双端编译/真机手感与大字体布局，待7:30批准推送构建后验；建议下版27.8.29/build127/vc93。剩余：Dynamic Type其余页、真滑音支持、圆角10dp小控件档。

## 2026-12-28 · 夜审第1轮 热区名实相符+选方式横屏可滚+残留清理（本地未推送）
- 安卓「外层撑48不可点」点不动同类根治：Ui2Chip/MochiActionChip/DuetCheckToggle/TrackRowIconButton/TitleBarButton 外层本身 clickable/toggleable（indication=null+Role，视觉仍Mochi内芯，守卫/子级消费防双触发），TitleBarButton与文件框标题栏44、列头/开关行40→44；SimPill/FpPill/EditorChip 32→44。双端开局选方式卡横屏7行装不下：iOS ScrollView、安卓限高420可滚。iOS搜索框高44/内距16注释对齐；安卓工坊9sp信息字→11sp；封面嵌套点击补读屏语义。
- 残留：重复import2+未用import103全仓清零、ShellTokens.TextDisabled死token删、WinRadius对齐ShellTokens（Inner20→16，死档删）、README发布状态对齐。preflight新增6z门（热区外层可点/胶囊不回32/import清零），6r裸clickable改白名单。
- preflight quick全过（18s）。版本不变27.8.28/build126/vc92，held-back Secrets workflow+release.yml未提交。未验：安卓Kotlin全量编译/iOS API签名/真机热区与横屏滚动，待批准推送构建后验；建议下版27.8.29/build127/vc93。间距归档：歌词页（安卓14→16/6→8、iOS6→8）、文件框/编辑器/模拟器3D非4倍数全归档，按住移动胶囊约36→44高。iOS审计跟进：顶栏分享非函数行为包方式明说不冒充当前产物、说明钮全折叠打开01、编号徽章橙底恒不透明达AA、设置状态错误不恒绿、waveform受减动效闸门、空态文案对齐三点按钮。剩余：圆角10dp小控件档、横屏分段命中40/文字钮<44系统性、曲库尾菜单压状态图标、clear玻璃文字容器、歌单添加非懒加载、死代码UI2DepthModalContainer等、弯音导出丢失。

## 2026-12-28 · v27.8.28 双端对比度AA审计修复（本地未推送）
- kotiya真机截图黑配黑白配白：浅色深棕色块黑音符（1.2-1.5:1）、深色灰命令胶囊白字（约2.0:1）。双端全页审计（WCAG小字4.5/大字图标3.0）同类全修：iOS onCard浅卡alpha地板0.72、onCardFill封顶0.22（命令/输入框/statBox/网格一类治本）、深棕块音符恒暖白、横屏展开标题onCard、方块选中标签primaryInk、模拟器Palette跟随主题（浅色整块白字压奶油1.0:1）、空歌单占位ink字、语义色浅值加深、themed(.red)换danger、faint/inkTertiary压65584C、封面小字白92%+黑罩0.74、壁纸veil0.72、推子拇指浅色墨、keyLabel双值；安卓hero橙字压橙底1.0:1改白副文+浅底B44A24、橙字双态WsOrangeText、OnAccent双态（白压橙3.1→墨4.8）、wsInk小字抬0.75、Dock亮accent白音符改深墨、封面罩0.28→0.62、SimChip选中SelectedFg、TextDisabled双值、轨道色浅色压暗、玻璃tint alpha地板、桌面标签加罩、M钮红压深。
- 量化：深棕块暖白音符8.3-10.2:1、命令样例白字6.4:1起、浅卡次级字5.6:1、橙底配字4.8/5.3:1、橙字4.6/6+:1。preflight新增6y对比门（含数值模拟）。版本不变27.8.28/build126/vc92，held-back Secrets workflow+release.yml未提交。残留：Mochi库选中底/主按钮底无源码未验、原生开关白旋钮压亮轨道、语义数据色（力度/通道灰阶）属编码不改，真机双模式待验。

## 2026-12-28 · v27.8.28 开局选方式+卡组隔离+08并入06（本地未推送）
- kotiya：08批量与06函数注入重复须整合；勾1首单注入、勾多首批量自动识别，文案按钮随数量变；单选只显单选控件、多选只显多选控件；流水线开局先弹卡选方式（单首/多首批量/函数行为包/塔注入/世界包/结构/存档已有音乐），每种方式各自卡片组、严格隔离、切换清回执状态不串；堆叠卡形式保留。
- 双端：删08卡，批量并入06（勾1首同步单选、按钮「函数注入这 1 首」；勾多首自动切多首方式、按钮「批量函数注入 N 首到存档」）。开局方式卡+顶部方式条可重选；卡组：单首/行为包 01/02/03/06，多首/存档音乐 01/02/06，塔/世界/结构 01/02/03/04/05/07。06内单/多/行为包/存档控件互斥，07只显所选格式，01勾选控件只在函数/结构方式，来源由方式定死不显选择器。旧08落盘展开值迁移06。
- 预览 mc-2828-pipeline-preview.png（选方式卡+单选堆叠+多选堆叠）自读；preflight 6n更新+6x方式隔离门，quick全过。版本不变27.8.28/build126/vc92，held-back Secrets workflow+release.yml未提交。双端编译靠CI首跑真验证。

## 2026-12-28 · v27.8.28 浅色适配+紧凑筛选/搜索/横滑+导出自检P0+完成信息+模拟塔+06拆分+动画（本地未推送）
- 浅色：双端奶油纸+浅暖卡F3EDE3+深字2D2520+编号橙，深色暖黑保持；删彩虹深卡/灰褐渐变（融底浅色融向奶油、card/Palette暖化、设置彩虹标题删）。曲库拨盘改两行胶囊筛选（竖80/横44回收空间），搜索三层合并一张浅暖卡，首页最近横滑首尾边距+左右渐隐。
- P0导出自检：iOS dispatch正则双重转义恒失败（样本mcw_283054=0..3696复现修复后解析0/3696），安卓补范围真解析，错误文案人话，preflight 6w门。
- 完成信息补导出形式/导出位置（塔XYZ+占地，无塔如实）/存档加解密（进来→出去/跟随/已实际加密解密或未操作），双端记录链同步。模拟塔上下两片根因抽稀分层，改体素聚合/fit bounds/连续圆角。06拆06函数注入（标题按钮说明写明/function播放）/07导出其它格式/08批量函数注入。动画弹簧可打断量化（iOS展开0.38/0.78，安卓展开约280ms收起约200ms）。
- 预览 mc-2828-light-preview.png 自读；preflight quick全过（29s，版本27.8.28/build126/vc92）。held-back Secrets workflow+release.yml未提交。安卓本地Gradle未编译成（依赖缓存缺），CI首跑为真验证。

## 2026-12-28 · v27.8.28 安卓构建503根治（本地未推送）
- gradle-wrapper.jar（v9.6.0，48K）与 tsf.h（固定 commit 原文件，SHA256 与 workflow 校验一致）入库，workflow 改已有跳过、缺失才 --retry 5 拉，.gitignore 放行 tsf.h，preflight 6v 门。held-back Secrets workflow 改动未提交、原样保留。

## 2026-12-27 · v27.8.28 全单排查修复（本地未推送）
- kotiya：页面适配/性能/逻辑/文案/残留/深浅/无障碍/配套全查；折叠太猛副标题被压；背景不要线条，线是灵魂但克制点缀不滥用资源；线须连续实线。
- 双端内容页删多线条（根背景+工坊），只开屏/图标/头图保留，内容页零常驻线动画；DuetLines 改每线单路径连续实线（258段/帧/实例→4次描边/帧），无分段间隙无圆点。堆叠 -22→-8，折叠标题副标题完整、06展开不压07。iOS 底栏双重避让删重复 clearance、滚动高频重算删、设置/歌单 Lazy、在线曲库改链接导入、开屏无障碍隔离；安卓同口径+生命周期停线。preflight 6q/6r/6t 按新规更新+6u，quick 全过。预览 mc-2828-adapt-preview.png。版本不变 27.8.28/build126/vc92，父级合并重建。

## 2026-12-27 · v27.8.28 图标改极简音符（本地未推送）
- kotiya：做一个极简图标代替文字、音符的图标。双端图标删 MC 字标，极简音符（椭圆音符头+粗符干+符尾）代替文字，多线条穿绕，无圆点/光点，粗线深浅+Tinted；安卓自适应前景音符橙/符尾金、单色版全黑，安全区内缩。预览 mc-2828-icon-preview.png、Release 头图与 README banner 同步新音符图标+口号首位。preflight 6t 加极简音符/禁字标门。版本不变 27.8.28/build126/vc92，基于 472ae88，父级合并推送重建发正式版。

## 2026-12-27 · v27.8.28 多线条完全动态+图标重做+口号首位（本地未推送）
- kotiya 真机反馈连批：不准有光点、线速快两倍、线太细加粗、跟网页一样（对齐网站 .347 完全动态：全屏随机游荡左甩右甩打圈横穿竖穿方向随时反转一直动）、口号放第一个地方、使用不规则的字、最新语言重制作图标。双端 DuetLines 删线头光点/光晕，只留线；速度系数 0.42→0.84（安卓周期 360s→180s）、正弦调制方向反转、幅度加大钳制放宽到 -0.18~1.18 横穿出屏、新增淡橙第四线，主线 3.2→6.4 伴线 3.2/2.6/3.6、呼吸下限抬高，可中断减动效静态不变。
- 开屏口号「为解决问题的人打造的移动端应用」放第一页（后续导入/预览/注入导出），标题不规则排字（字号错落基线微扰衬线混排）双端，正文规整；首次只看一遍设置重播不变。README/Release 描述口号置首行。
- 图标多线条重做：iOS make_icon.py 奶油纸/暖黑/Tinted 三版粗线交织无光点+不规则 MC 字标（CI 生成全尺寸）；安卓自适应前景粗线矢量+单色版，底色奶油纸 #FAF9F5/暖黑 #1A1613。预览 mc-2828-icon-preview.png 自读（浅/深/Tinted+小尺寸），Release 头图与 README banner 同步新图标+口号首位不规则字。注意 iOS #196 成功包是旧图标，本批改 midi/App 外脚本+安卓资源，iOS 构建 paths 含 midi/scripts/** 会触发 iOS 重建（新图标），安卓同触发，双端都要重建。
- preflight 新增 6t 门禁光点/速度/粗线/口号首位/图标。版本不变 27.8.28/build126/vc92。

## 2026-12-27 · v27.8.28 安卓#113 align构建失败修复（本地未推送）
- 安卓 #113 失败（记录已删）：MainActivity.kt:1539 Unresolved reference 'align'。根因 MochiToastHost 被塞进 pickerMode?.let（非 BoxScope，Modifier.align 非法），且没开选文件时提示永远不显示。移回根 Box 内（picker let 之前），版本不变 27.8.28/build126/vc92（安卓未成功构建不涨号），iOS #196 已成功、iOS 代码未动。
- 全仓 align/weight 扫：本批新增 align 其余在 Box/BoxWithConstraints 作用域内（Onboarding/ShellRoot），无同类。preflight 新增 6s Toast作用域门防回归。

## 2026-12-27 · v27.8.28 多线条Duet+旧组件清零+形态自适应（本地未推送）
- kotiya 追加：安卓最新组件全部改、不准直角断崖/不协调、全面橙线语言、按钮导航液态玻璃、平板无导航栏、手机无窗口、自适应、苹果同步；橙线改多线条（至少双线）交织不规律游荡、粗细呼吸、错峰生长、线到哪内容亮哪，开屏/工坊串联/展开/滚动/主题切换全有，可中断、减动效静线、不卡不挡触摸，预览关键帧体现轨迹。
- 安卓旧组件：Dock DropdownMenu→MochiContextMenu（长按保留）、裸 clickable 文本钮→MochiButton/MochiCheckbox（热区≥44dp，红绿灯 22dp 中心距一处保留并注明）、CircularProgressIndicator→Canvas 自绘环/转圈、Snackbar→MochiToastHost、Scaffold→Box+Toast 浮层（insets 口径不变）、Icons→mochi-icons 0.7.0 Lucide（feice11 官方仓、Apache-2.0，图标 Lucide ISC 非 SF Symbols 几何，许可页署名，material-icons-extended 依赖删除）。大面板 Dialog（封面选择/功能/文件选择/模拟器）为全屏内容面板非确认框，MochiDialog 尺寸装不下，内层已 MochiSurface，保留并注明。Text/MaterialTheme 硬残留：Mochi 无 MochiText（仅窄 API ui.feice.mochi.basic.Text，无 fontSize/fontWeight/AnnotatedString），439 处 Text 多带字号字重，强换丢排版，故保留 MaterialTheme 供 Text 默认值，证据见 Mochi 0.7.0 API。硬编码颜色：UI chrome 收 Duet/Shell/Win token，音色/方块/封面/红绿灯等语义数据色保留。
- 双端 Duet：奶油纸 #FAF9F5/暖黑 #1A1613、陶土橙 #D97757 三线（橙+金+暖墨/暖白）串联、衬线标题、工坊暖棕实色卡编号橙线、选中黑/透明胶囊/液态玻璃保留。形态：安卓短边<600 手机单页（无窗口框/桌面图标，Dock 点当前页不最小化成空白，返回回曲库）+液态玻璃导航，平板多窗口+左下「全部」玻璃钮无导航栏； iOS iPad 且短边≥600 多窗口（红绿灯关/最小化/最大化、标题拖动、焦点橙框）无导航栏，iPhone/窄分屏单页+Dock。底栏避让：安卓单页底部 BottomSafeInset、iOS safeAreaInset 视口收缩，07 不被压。
- 预览 mc-2828-workshop-stack-preview.png 重做读回：手机堆叠/展开06（07 完整在底栏上方）/平板多窗口真实内容无导航栏，多线条平滑曲线+幽灵关键帧轨迹，中文正常。preflight 新增 6r 门。版本不变 27.8.28/build126/vc92。未验云端编译与真机手感/多窗口拖动。
- 自查10轮见提交说明。

## 2026-12-27 · v27.8.28 工坊去置顶恢复堆叠+安卓旧组件清理（本地未推送）
- kotiya 真机截图：流水线顶部巨卡「导出/注入」置顶、堆叠变单个、重复文案。双端取消置顶：iOS exportInjectPanel 删除，主体并入 06「注入/导出」步，流水线回归 Wallet 负间距 -22 堆叠卡组（展开置顶层、底部多留防压、可全部折叠、弹簧动画）；安卓来源选择器+实时预览+主按钮整块移入 06 步，窄窗步骤列负间距 -22dp 堆叠。记录页不再置顶面板。管理这首歌默认折叠，重复「不用先填」文案清零。
- 安卓旧组件：Material3 Slider 4 处换 MochiSlider（工坊3+ExtraPanels1），preflight 6q 门禁旧 Slider/RoundedCornerShape/置顶回归。Mochi 0.7.0 在用（MochiSurface 101 处等），qyin-liquid-glass skill 已装 ~/workspace/custom-skills/qyin-liquid-glass。
- 形态分档：手机单页堆叠+液态玻璃导航、无窗口（安卓手机单窗铺满 WindowFrame 599dp 档）；平板多窗口无手机导航栏（600/840 断点）。橙线 Duet 点缀双端工坊编号。预览 mc-2828-workshop-stack-preview.png 手机堆叠/展开06/平板对照。
- 版本不变 27.8.28/build126/vc92。未验云端编译与真机堆叠手感。

## 2026-12-27 · v27.8.28 开屏引导橙线游荡（build126/vc92，本地未推送）
- 开屏引导欢迎页（双端）：Claude Duet 风格，陶土橙 #D97757 一根线全屏伪随机游荡打圈串五页（欢迎/导入 MIDI/先听再导出/注入或导出/口号「为解决问题的人打造的移动端应用」），浅奶油纸 #FAF9F5+暖墨、深暖黑+暖白，衬线大标题大留白；可滑动/下一步/跳过，线层不挡触摸，减少动态效果静态线，30fps 克制。
- 只首次一遍，绝不每次启动都放：新标记 duetOnboardingSeenV1（iOS）/duet_onboarding_seen_v1（安卓）未看过才自动显示，升级老用户也只自动看这一遍，看完/跳过落盘永久不再自动弹；设置「重新观看开屏引导」手动重播，关闭回设置不重置业务状态。preflight 6p 门含二次启动模拟断言（标记已落盘 -> 不显示）。
- 全面运用风格：双端 Duet token（橙/暖底/暖墨/衬线标题）接入主题，iOS 强调色板新增陶土橙选项、设置关于组橙色；选中黑/透明胶囊/顶底栏不动，橙只作线条与关键强调。
- Release 配套：头图 mc-2828-release-header.png、关键帧 mc-2828-keyframes.png、深浅预览 mc-2828-preview.png（your_files），Release 描述草稿 docs/release-27.8.28.md 突出批量注入07/批量结构/塔坐标/开屏引导/自定义指令名/文件合并/存储管理/实时预览，README 同步。等 kotiya 看图点头后才推送构建双端、验包、发正式版 Release（非预发行）附头图双端包，未提前发布。
- 自查10轮见提交说明。未验双端云端编译与真机动画手感。

## 2026-12-27 · v27.8.27 zip 变量遮蔽 Swift.zip 修复（本地未推送）
- 根因：WorkshopExporter.swift:404 `let zip` 遮蔽标准库全局函数 Swift.zip，同作用域 415 行 `zip(reader.entries, entries)` 编译失败。改名 zipData（404/405/435），同文件 1132 行另一处 let zip 一并改 zipData 防同类。
- 全仓同类扫：Swift let/var zip/min/max/abs 零残留；stride/sequence 仅局部/属性且同作用域未作函数调用，不遮蔽。preflight 新增遮蔽门（let/var zip|min|max|abs 禁入）。版本不变 27.8.27/build125/vc91，preflight quick 通过。未验云端编译。

## 2026-12-27 · v27.8.27 安卓 Ui2ExportKind when 补 BATCH 分支（本地未推送）
- 根因：27.8.26 新增枚举 BATCH_INJECT_FUNCTION 后，Ui2Workshop.kt 三处无 else 的 when 未补分支，安卓编译报 when 不穷举：单首导出分发（07 走 startBatchExport 多首链，单首入口到此明说报错不冒充单首注入）、导出图标色带/标签（07 步色 0E4D4A「批量」）、图标字形（归 zip 拉链组）。
- 全仓同类穷举扫：安卓 30 个枚举全部 when 无 else 块核完，候选逐个人工验为合并分支/分支体内 == 误报，无真漏；iOS 65 个枚举 switch 无 default 候选逐个验为跨枚举同名 case/关联值解析误报（WCCommandStyle 的 switch 对象是已解析语法、WCSound drum/drums 命名差），无真漏。
- preflight 新增 1c2 门：Ui2ExportKind 无 else when 必须覆盖全部枚举，修前版本实测恰抓三处、修后干净。版本不变 27.8.27/build125/vc91（未构建过，不涨号）。未验云端编译。

## 2026-12-27 · v27.8.27 批量结构+塔生成坐标（build125/vc91，本地未推送）
- 批量结构（双端）：06 结构入口在 01 勾选>=2 首时自动批量，每首独立 .mcstructure 打包一个 zip（共勾选首数个文件，按钮/说明/完成卡/回执显示文件数与逐个文件名），同名自动加后缀，任一首超限/无命令/校验失败整批不发布；声部/移调按原曲。解压后逐个用结构方块加载（一个结构方块一次加载一个结构，明示）。单首结构导出不变。
- 塔生成坐标 XYZ（双端，04 布局/塔模块内选点）：默认出生点附近（注入时解析存档 level.dat SpawnX/Y/Z，塔占地最小角=出生点 X-边长/2、Y、Z+4 不压出生点；世界导出出生点 0,10,0 附近），可自定义 XYZ（X/Z ±3000万、Y -64..319 钳制校验）。坐标写进结构模板 structure_world_origin、世界包区块按坐标生成；预览显示坐标与占地 X/Y/Z 范围并警告先确认无建筑防盖建筑，注入回执明示坐标/占地/默认或自定义。
- 预览 mc-2827-preview.png 模块化四卡：批量导入/批量注入/结构塔（坐标在塔模块内）/导出。
- 自查10轮见下条提交说明。未验双端云端编译、真机批量结构加载、自定义坐标塔落点。

## 2026-12-27 · v27.8.26 07批量注入+01多选+流水线全折叠（build124/vc90，本地未推送）
- 07 批量注入=第07种导出方式，模块编号07不置顶（双端）：01勾选多首歌一次注入同一存档副本链，每首独立行为包/曲名/指令名/文件拆分（每桶行数滑杆同源，默认推荐4000），声部/移调按原曲不带当前混音。重复自定义指令名/实际函数名整批拒绝，任一首失败删输出不交半成品，原存档不动。完成卡/确认框/摘要/06文案配套同步第07种。
- 01选曲多选优化（双端）：勾选框与单选当前歌分开（勾选不切歌）、搜索过滤全库、全选/反选/清空、已选数，勾选持久化；iOS顶栏避让+16不遮01标题。07逐首可改曲名/指令名（指令名按曲持久化同步）、看各自文件/桶数，总文件数汇总警告（>60加载变慢，>150偏多可能卡加载，建议减歌或调大每桶行数）。
- 流水线折叠真机问题修复（双端）：可全部折叠（iOS expanded可选+点已展开收起，安卓宽屏detail可空+轨/卡头toggle -1），折叠按钮有效；去负间距层叠/缩放/偏移，统一10间距、卡头62/内边距收紧，切换不跳位；展开弹簧response0.42阻尼0.86+内容opacity/move过渡（安卓Ui2Expand高度+淡入），动画流畅不僵硬。
- 自查10轮：1重复指令模拟 2总文件求和28 3警告阈值60/150/500 4折叠toggle模拟全折 5全选/反选模拟 6iOS批量链临时清理/双写累积/回执grep 7安卓批量链/确认框/回执grep 8 07文案双端grep+preflight6n门 9版本27.8.26/124/vc90+预览中文读回 10preflight quick+diff压仓不入。未验双端编译、真机批量注入、网易多歌加载。

## 2026-12-27 · v27.8.25 每首歌折叠管理+文件拆分滑杆（build123/vc89，本地未推送）
- 曲库列表每首歌「管理这首歌」折叠区（双端）：改曲名、收藏、删除、自定义指令名（按曲目持久化，工坊选曲自动带入/改动同步回存）、预计拆分文件数/桶数/单文件最多行数、每桶行数滑杆。工坊顶部面板曲名/指令/拆分收进同名折叠区，不再全堆。
- 文件数量可自定义：每桶行数滑杆 500..8000 步进500，默认推荐最优 4000（文件尽量少且远低于 functionCommandLimit 10000，不卡不丢音；Infinity Heaven 23193行 6桶/共12文件，旧2000为12桶/18文件）。>4000 警告每tick求值重可能卡，<2000 警告文件多加载慢，8000 硬上限留调度余量，校验器上限同步8000。滑杆值持久化，双端生成/注入/存档来源全透传。
- 预估=实际：核心 splitEstimate 与实际分桶同模拟（活动栏行+同tick整组不切）；工坊用摊开后每tick音数分布精确模拟，曲库用音数/时长均匀粗估并标预计。文件数=桶+6（主/tick/sched/stop/tick.json/manifest）。
- 自查10轮：1分桶模拟500/2000/4000/8000文件数53/18/12/9 2预估同模拟grep双端 3滑杆范围/步进/推荐钮 4默认4000持久化 5生成透传iOS exporter/makeExport+安卓三调用/inject 6校验8000硬上限 7每首歌指令名持久化双端同步 8折叠区改名/收藏/删除接线 9版本27.8.25/123/vc89+预览读回 10preflight quick通过+diff压仓不入。未验双端编译真机4000行/桶网易不卡。

## 2026-12-27 · v27.8.24 多选导入进度回执（build122/vc88，本地未推送）
- 现状核查：双端选择器本已可多选（iOS DocumentPicker allowsMultiple+importFilesAsync 批量 worker、安卓自研选择器勾选圈+长按多选+批量逐首导入），缺的是导入中无进度、iOS 成功数不明示。本批补齐：双端底部进度浮卡（已完成/总数+当前文件名，iOS 带进度条），批末成功/重复跳过/失败数明示（安卓逐项回执已有，iOS 失败/重复/同名改名逐项已有+新增成功数）。
- 重名处理沿用既有：内容哈希重复跳过不重复落盘；同名不同曲自动改名导入并回执「原→新」（双端核心层）。
- 管理空间与函数动态分桶合并保留（preflight 门未动）。
- 自查10轮：1双端多选现状grep 2iOS progress回调接线 3iOS进度浮卡/批末清状态 4iOS成功数回执条件 5安卓withIndex进度更新 6安卓浮卡导入中/刷新中/清状态 7重名/重复核心层grep 8版本27.8.24/122/vc88+preflight期望 9预览真实曲名读回 10preflight quick通过+diff压仓不入。未验双端编译真机。

## 2026-12-27 · v27.8.23 管理空间+函数合并（build121/vc87，本地未推送）
- 管理空间双端设置入口：封面/导入临时/预览导出临时/导出记录/已下载音色/日志六类真实目录统计，勾选+可释放大小+确认一键清理；白名单根清理，曲库歌曲/回收站/用户存档/自定义封面/导入音色永不删（安卓封面实时绘制无磁盘缓存明示0）。纯缓存默认勾选，记录/已下载音色默认不勾。
- 函数合并：旧每20tick一桶（Infinity Heaven 148桶/共154文件）改动态分桶每桶<=2000行（音符+活动栏，同tick不切）→12桶/共18文件。单文件证据：基岩/网易 functionCommandLimit 上限10000含子函数（中文Wiki/基岩文档），该曲总23193行塞一文件超限13193行会被忽略丢音，且每tick全量求值必卡；2000/桶每tick求值约2000+调度行远低于上限。双端生成+校验器同步（iOS校验真解析dispatch范围连续覆盖/桶行数上限，安卓桶行数上限）。
- 自查10轮：1分桶模拟200例（守恒/<=2000/连续覆盖）2Infinity文件数验算154→18 3单文件超限证据查 4白名单根grep无曲库/回收站/导入音色 5自定义封面跳过grep 6双端分类/默认勾选对照 7确认框可释放大小链 8版本27.8.23/121/vc87+preflight期望 9预览读回 10preflight quick通过+diff压仓不入。未验双端编译真机清理/网易播放不卡。

## 2026-12-27 · v27.8.22 自定义指令名（build120/vc86，本地未推送）
- 工坊曲名字段下新增自定义指令名字段（双端、所选歌+存档来源）：默认随曲名自动填净化名，不改保持内容哈希防同名双跑；用户改后合法名原样作 /function 名（不加哈希），函数文件/tick/stop、行为包文件名、注入双写注册、完成卡/回执全部随报告 functionName 跟随。活动栏歌名自定义保留，两字段互不影响。
- 校验双端同口径：小写字母开头、仅小写字母/数字/_/-、≤41、禁空格中文大写、禁 _tick/_stop/_sched/_b数字/6位哈希结尾；字段下红字提示且导出/注入拦截，核心生成层再验抛错不交坏包。
- 自查10轮：1校验模拟9例全对 2iOS字段/会话/options链grep 3iOS生成exactBase/注入双写base链 4iOS存档来源预览快照含custom 5安卓字段/来源键map 6安卓预览key含指令名 7安卓生成/注入custom透传 8文件名/完成卡跟随grep 9版本27.8.22/120/vc86+预览读回 10preflight quick+diff压仓不入。未验双端编译真机。

## 2026-12-27 · v27.8.21 黑滑块+液态动效（build119/vc85，本地未推送）
- 选中灰改黑：barSelectedFill 深浅纯黑+白字21:1（旧#66666B真机嫌灰），内容区分段 liquidSelectionSlider 渐变改#2A2A2E→纯黑、选中字改白；安卓 Dock 三处选中同步纯黑，Ui2Theme 深#333/浅#DEDEE4选中同步纯黑白字（Mochi分段经primaryContainer/onPrimaryContainer同源受益）。
- 动效无感根因：滑块 snappy0.28/0.25太利落、按压等比缩0.96太小。新增 UI2Motion.sliderCurve 弹簧response0.42阻尼0.68过冲滑动、pressCurve response0.24阻尼0.55；LiquidPressButtonStyle 按下横拉x1.04纵压y0.92液滴形变松开过冲弹回（顶/底栏+内容分段），全局 PressScale 0.96→0.92同pressCurve；安卓 Dock 按压0.92 tween110→0.88弹簧阻尼0.55过冲。减弱动态/优雅动画关仍瞬时闸门不变，命中帧不变（scaleEffect不改布局）。
- 扫全App选中态：顶/底栏、内容分段、Features黑72%已黑、背包格白=已占用非选中保留、主操作primaryFill非选中保留；安卓Dock/主题/Mochi同源。
- 自查10轮：1灰#66666B清零grep(仅注释) 2黑白对比21:1验算 3选中同源扫 4 slider/press曲线grep 5形变命中不变查 6安卓黑+弹簧同步 7版本27.8.21/119/vc85+preflight期望 8预览真实内容三帧读回 9 preflight quick 10 diff压仓不入。未验双端编译真机动效手感。

## 2026-12-27 · v27.8.20 胶囊透玻璃（build118/vc84，本地未推送）
- 根因：左右圆钮 NativeCircleLabel 纯 glassEffect 无底色透明，顶/底胶囊 GlassPlatter 垫 barGlassTint 深#1C1C1E@88% 太不透（真机截图流水线/记录+底胶囊）。barGlassTint 改白6%/浅10%微光，与圆钮同透明同材质，内容透出折射；选中滑块 #66666B 实心保留可辨。
- 扫全App胶囊：GlassSegmentedBar（曲库/搜索/工坊顶+底Dock）共用 GlassPlatter 一处改全透；GlassSegmented/liquidGlassSurface 胶囊本无底色已透；Features 选中黑72%/主钮实心为选中/操作非栏体保留。安卓 Dock GlassTint alpha 0.74→0.18 同步透，选中#66666B保留，升vc84。
- 自查10轮：1截图对照 2圆钮/胶囊材质grep 3全胶囊扫 4选中滑块保留grep 5安卓alpha同步 6版本27.8.20/118/vc84+preflight期望 7预览真实内容读回 8旧88%/0.74清零 9 preflight quick 10 diff压仓不入。未验双端编译真机透度。

## 2026-12-27 · v27.8.19 顶栏胶囊全对齐56（build117/vc83，本地未推送）
- 根因：搜索曲库搜索/音色库、工坊流水线/记录走 FloatingTopSegmented 系统 segmented Picker，框高56但控件本体小一号，与圆钮56一大一小；曲库单曲胶囊是 GlassSegmentedBar 真56。FloatingTopSegmented 改同款 GlassSegmentedBar：高=barHeight56（横×0.85=48）、段字17（横15）、选中浅灰滑块同源、点已选中震动保留。
- 段宽：搜索/工坊双段100×2、筛选三段66×3，胶囊总宽均210，402标尺 边24+圆56+隙16+胶囊210+隙16+圆56+边24=402，三页与曲库第一张对齐。
- 扫全App顶栏：搜索框48→56同档、搜索页scrim 210→220（横180）；歌单工具页签胶囊本56高，段字14→17、与关闭圆钮间隙12→16；设置/模拟器纯标题+圆钮56已同档；Studio面板内/音色模式 GlassSegmented 44为内容区次胶囊非顶栏、工坊模拟器Picker在内容卡内，均不动。安卓无同款顶胶囊，同步升vc83/27.8.19。
- 自查10轮：1三截图对照 2 Picker顶栏清零grep 3几何402验算三页 4段宽/字号grep 5全顶栏扫（曲库/搜索/工坊/歌单工具/设置/模拟器）6搜索框scrim配套 7安卓同步 8版本27.8.19/117/vc83+preflight期望同步 9预览读回 10 preflight quick通过+diff压仓不入。未验双端编译真机。

## 2026-12-27 · v27.8.18 顶栏不重叠+转盘收紧（build116/vc82，本地未推送）
- 顶栏重叠根因：GlassSegmentedBar 旧 ZStack 里 GlassPlatter 的 Capsule().fill 贪宽撑满提议宽度，胶囊内容216pt却画约250pt钻到左右圆钮底下。底衬改 .background 跟随内容宽（底栏等分段同受益不撑过界）；段宽68→66，402标尺 边24+圆56+隙16+胶囊210+隙16+圆56+边24=402，间隙16同档。
- 转盘间距104→80（下层×0.92=74），拖动步进96→80同源；选中全部居中时最近361/未导出349全可见不再裁右，左右空白收紧。
- 安卓无同款顶胶囊/转盘（筛选分段间距8已同档），同步升 vc82/27.8.18。
- 自查10轮：1截图绿标对照 2几何402验算 3底衬贪宽清零grep 4转盘旧距104/96清零 5段宽/间隙同档 6底栏等分回归查 7安卓同步查 8版本27.8.18/116/vc82 9预览真内容读回 10 preflight+diff压仓不入。未验双端编译真机。

## 2026-12-27 · v27.8.17 选中浅灰+顶底同档+iPhone17适配恢复（build115/vc81，本地未推送）
- 选中块纯白根因：顶底栏借用 primaryFill（深白/浅黑主操作键）。新增 barSelectedFill 深#66666B白字/浅#D9D9DE黑字（旧图采样约#625E64），barGlassTint 改深#1C1C1E@88%不灰透，顶底同源；安卓 Dock 三处选中同步#66666B白字。只改颜色令牌不改结构触摸。
- iPhone17适配审计：原适配=402pt标尺/灵动岛安全区避让/底栏匹配屏幕底边/液态玻璃。被删：27.8.16 safeAreaInset承载后 Dock 仍用 dockBottomPadding 在安全区内再加34致悬空（改 physicalBottomPadding 距物理底16恢复）；27.8.15原生化删玻璃底衬致栏体灰透（本批 tint 恢复）；曲库页顶栏无防压字背衬（补 GradientBlurScrim），工坊等页 scrim 栏区浓度0.35致05模拟器标题压流水线分段（stops 栏区提至0.88-0.96）。灵动岛/安全区/高刷：仓内无 ActivityKit/CADisable 记录，deploymentTarget iOS26+UILaunchScreen 在，未被删。
- 尺寸同档：barHeight56=胶囊高=圆钮径，图标20，段字17（顶圆48→56、底图标22→20、顶图标17→20），横屏×0.85。
- 红绿灯审计：全部窗口经 Win2Frame 统一三灯(关/最小化/最大化)，无半截窗口；符号原仅hover显、触屏永不显，改常显。
- 追加批：安卓曲库窗手机<600dp显示铺满、按钮全48高14字同档、浅蓝主钮深字(9.6:1，白字1.5:1不合格)、筛选分段内边距10不裁、次级/弱字提至72%/64%；动画规格入场380/最小化430/关闭240/几何320/选中280弹簧/按压缩放(elegantMotion默认开)，菜单DropdownMenu为系统Popup不被窗口clip切。
- 自查10轮：1旧图采样对照 2纯白引用清零(栏) 3安卓同步 4版本27.8.17/115/vc81 5顶栏scrim全页扫 6 Dock物理底距 7尺寸grep 8预览标注读回 9 preflight 10 diff压仓不入。未验双端编译真机。

## 2026-12-27 · v27.8.16 iOS #184 showImportDialog 未定义修复（版本不变）
- #184 失败 UI2Shell.swift:362 cannot find showImportDialog。根因：27.8.16 回归 Dock 时导入三点 confirmationDialog（三导入+取消）带回了，但弹窗状态声明留在 27.8.15 附件条结构里没随 Dock 回来。修：UI2Dock 补 `@State private var showImportDialog = false`，三导入项不变。
- 全仓扫同类：27.8.16 改动三 Swift 文件大写符号定义核对（余下全系统类型）、$绑定声明核对（showImportDialog/tab/showStudio/selection/coverTarget/showFeatures 均有声明），无第二处未定义。preflight quick 过。压仓 workflow 不入。未验：Groundbox 重跑。

## 2026-12-27 · v27.8.16 顶底栏回归 8941c06（build114/vc80，本地提交未推送）
- kotiya 定：按旧图恢复、不能出现原来的问题、实在不行回归再回归。旧图样子对应 8941c06（27.8.12 高分段胶囊/浅色选中/纯图标 Dock），顶栏 GlassSegmentedBar+GlassCircleLabel、底栏三段 Dock 原样回归；最小触摸修复仅拆 GlassEffectContainer 罩整排按钮层，承载改 safeAreaInset(edge:.bottom)，无 overlay 双 ignoresSafeArea、无空附件条、每钮震动含已选中。
- 中间筛选转盘压缩 100→72 高、文字去倾斜水平、刻度对齐。安卓底栏本为纯图标无标签，仅升 vc80 同步。
- 自查10轮：1 历史定位8941c06对照旧图 2 容器代码清零仅注释 3 功能清单导入4项/四tab/隐藏动态/封面环/顶栏菜单 4 筛选高度倾斜grep 5 版本双端27.8.16/114/vc80 6 preflight门改回归口径后quick通过 7 预览真实曲名读回 8 diff终检压仓workflow不入 9 描边0.5合Spec门 10 git status核对。未验：双端编译与真机逐钮。
## 2026-12-27 · v27.8.15 安卓构建 #98 shape 未解析修复（版本不变）

- #98 真错误 Ui2CoverPicker.kt:109 Unresolved reference 'shape'。根因：MochiSurface 的 modifier 链 `.heightIn(max = 640.dp)` 后漏逗号，编译器把下一行 `shape = Ui2CardShape` 当独立表达式。Mochi 规范批（14ffa12）批量换芯时同类共 9 处：Ui2CoverPicker 1、Ui2EditorSettings 1、Ui2ExtraPanels 2、Ui2Features 1、Ui2Panels 3、Ui2Workshop 1（enabled= 前漏逗号），全补。
- 全仓静态审计：53 个 .kt 命名参数缺逗号扫描（余下命中全为 lambda 内赋值语句误报）；大写符号定义/import 核对无缺失（MidiEngine 五枚举名为同文件定义）；RoundedCornerShape 代码零残留（仅注释）。本地 Kotlin 编译被内存门拦截（可用约 213MB < 1536MB），靠云端编译终验。
- 防回归：preflight 6k 门新增命名参数缺逗号扫描。
- 压仓 Secrets 版 workflow 改动未入提交，仍只在本地工作树。
- 自查：缺逗号扫描复跑零命中、preflight quick、git diff 终检无 Secrets 版混入。
- 未验：GitHub 重跑结果（等推送触发）。

## 2026-12-27 · v27.8.15 安卓构建 #97 Build 步假成功修复（版本不变）

- #97 Build 步显示成功、Verify 步找不到 APK。根因：Build 步 `./gradlew ... | tee` 无 pipefail，管道退出码取 tee 的，Gradle 失败被掩盖成假成功，Verify 步才暴露无产物。
- 修：Build 步 run 开头 `set -o pipefail`，重试逻辑保留（解析类失败重试至多 3 次、编译错误不重试）；Verify 步 find 先查 midi/android、找不到扩到整个 $GITHUB_WORKSPACE 兜底，仍找不到时打印 outputs 现状+gradle 日志尾 100 行再失败。
- 本地模拟验证：无 pipefail 复现假成功；加 pipefail 后失败正确捕获、成功不误杀、解析失败第 2 次重试成功、编译错误第 1 次直接失败。
- 压仓 Secrets 版 workflow 改动未入提交，仍只在本地工作树。
- 自查：YAML 解析、bash 语法、preflight quick、git diff 终检无 Secrets 版混入。
- 未验：GitHub 重跑结果（等推送触发）。

## 2026-12-27 · v27.8.15 安卓构建 #96 Verify 路径修复（版本不变）

- #96 构建本身成功，Verify 步写死相对路径 app/build/outputs/apk/debug/app-debug.apk 与 cwd 对不上误挂，失败记录已删。
- 修：Verify 步从 $GITHUB_WORKSPACE/midi/android 用 find 定位 */outputs/apk/debug/*.apk，找不到时打印 outputs 现状再失败；定位到的绝对路径写 GITHUB_ENV 的 APK_PATH，upload-artifact 改用 ${{ env.APK_PATH }}，校验与上传共用同一路径防再错位。
- 压仓 Secrets 版 workflow 改动未入提交，仍只在本地工作树。
- 自查：YAML 解析、bash 语法、preflight quick、git diff 终检无 Secrets 版混入。
- 未验：GitHub 重跑结果（等推送触发）。

## 2026-12-27 · v27.8.15 安卓 GitHub 破例构建 #95 失败修复（版本不变）

- 失败：cat ../signing/fixed.p12.b64 No such file；Gradle plugin org.jetbrains.kotlin.plugin.compose 2.3.21 not found。记录已删。
- 根因1：签名私钥已于 7a755de「security: 删除旧签名私钥」删出仓库，workflow 仍无条件 cat，文件永不回仓。修：缺失时只警告、不注入 KEYSTORE_B64，app/build.gradle.kts 本就有无钥回退默认 debug 签名逻辑，构建不中断。
- 根因2：2.3.21 实查存在——Maven Central 与 Gradle Plugin Portal 的插件标记 POM、compose-compiler-gradle-plugin 2.3.21 均 200；settings.gradle.kts pluginManagement 已配 google()+mavenCentral()+gradlePluginPortal()，且 27.8.8 起多轮安卓构建同版本成功。故 not found 是 runner 依赖解析网络瞬时失败，非版本不存在，不降版本。修：构建步对解析类失败（not found/Could not resolve/GET/超时）自动重试至多 3 次，编译错误不重试直接失败。
- 压仓 Secrets 版 workflow 改动未入提交，仍只在本地工作树。
- 自查 10 轮：1 失败日志对照 2 签名文件 git 历史溯源 3 build.gradle.kts 无钥回退核对 4 插件标记 POM 实查 5 传递依赖实查 6 pluginManagement 仓库核对 7 历史成功构建同版本对照 8 workflow YAML 解析 9 preflight quick 10 git diff 终检无 Secrets 版混入。
- 未验：GitHub 重跑结果（等推送触发）。

## 2026-12-27 · v27.8.15 原生导航拆自研 Dock/顶栏（vc79/build113，本地提交，未推送、真机未验）

- 背景：kotiya 真机 27.8.14 截图底栏选中滑块液态扭曲成波浪鬼样子+仍点不动，原话「你就不能把原来拆了吗」。
- 根因证据（三路并行审计）：头号嫌疑 GlassEffectContainer 罩整排 plain Button（UI2Shell:334 底栏、UI2Explore:526 顶栏）——容器把内部 glassEffect 形状抽到统一玻璃宿主层合并采样，宿主层未必继承底衬 allowsHitTesting(false)，压在非玻璃内容（按钮/实心滑块）之上同时产生触摸被吃（顶+底同死、action 内震动不触发）与滑块被折射成波浪；matchedGeometry 静息恒等产生不了波浪，PressScale 只缩放不吞触摸，overlay/双 ignoresSafeArea/scrim/transition/fullScreenCover 逐项排除。对照：工坊/搜索顶栏同组件无容器。27.8.12「兄弟层非祖先层整类排除」漏了容器重新合成这一层。
- 拆了什么：GlassPlatter/GlassSegmentedBar/GlassCircleLabel 定义全删；UI2Dock+overlay dockLayer+双 ignoresSafeArea+色雾底带+内容转场全删；顶/底/Studio 三处 GlassEffectContainer 全撤（Studio interactive 玻璃改 non-interactive）；工坊顶栏 clear 玻璃改 regular non-interactive。
- 原生替代：底栏系统 TabView（iOS 26 原生液态玻璃 tab bar）四 tab 隐藏模块动态增删、中控恒显；导入三点（confirmationDialog 三导入+取消，不改 Menu 避 DocumentPicker 竞态）+封面进度环钮进系统 tabViewBottomAccessory，走带隐藏撤封面钮；顶栏 FloatingTopSegmented/曲库三段改系统 segmented Picker，圆钮改 NativeCircleLabel 系统 glassEffect 圆。切 tab/导入/封面震动保留。功能对照：导入4项、四tab、隐藏动态、封面进度环/准备指示/无障碍、顶栏排序勾选/歌单工具/音色/视图/隐藏转盘、搜索双段/筛选/多选/排序、工坊流水线/记录/说明/分享、设置完成钮，全保留。
- 安卓：Dock 无选中滑块（静态换色），唯一扭曲+黑盒手势竞争是 mochiPressDeform（Dock.kt:534，最外层、库内无源码），已删 import+调用，保留 0.92 缩放/加深/波纹/震动；z 序 Dock 最高、命中≥48dp 已核，不拆 NavigationBar（装不下动态窗口集合必丢功能）。Ui2Workshop 另一处 mochiPressDeform 未动（非底栏，记残留）。
- 代价明说：原生 segmented 静息平色、glass 圆钮纯黑偏暗（27.8.12 已实证），点已选中段震动判别法失效（Picker 无 reselect），TabView 保留各页状态（内存占用待真机）。
- 预览 ~/workspace/your_files/mc-native-tabbar-preview.png（黑底真实曲名/通道/时长，系统 tab bar+accessory 样子）。
- 自查 10 轮：1 三路并行审计（顶栏清单/安卓 Dock/触摸多角度）2 根因证据逐项排除 3 自研定义 grep 清零（仅注释）4 GlassEffectContainer 代码清零三处 5 功能对照逐项 6 安卓 deform 清零 Dock 7 preflight quick 新增 6m 原生导航门通过（门8/9 同步改原生口径）8 版本双端断言 27.8.15/113/vc79 9 预览读回验真实内容无方格 10 git diff 终检压仓 workflow 不入。Swift 类型检查靠 Groundbox（TabView/bottomAccessory 新 API 本地无签名）。
- 未验：双端编译、真机逐钮响应/震动、accessory 呈现形态（inline/expanded）、静息反光、横屏/iPad tab bar、深浅模式、TabView 状态保留内存。

## 2026-12-27 · v27.8.14 液态玻璃 Spec 去 AI 味（vc78/build112，本地提交，未推送、真机未验）

- 背景：kotiya 要求实践 X 文章液态玻璃去 AI 味（原文抓取被域策略拦，按要点：玻璃只承载层、统一材质、克制高光描边、层级靠间距阴影、动效短、明确 Spec 禁发光多层叠加、真实内容验收）。Spec 存 ~/workspace/liquid-glass-spec.md。
- 审计违规 9 类：iOS 高光 alpha 深0.35/浅0.60 过亮、选中滑块描边 0.8×2、色雾发光 0.55/0.30、投影黑0.25、模态动效 0.45s；安卓 glow 0.22/0.24×3 处、环境光 0.55/0.30、开始菜单阴影 12dp、环境过渡 450ms；预览假色块。
- 修复：高光→深0.20/浅0.32、描边→0.5、色雾→0.32/0.18、投影→0.20、模态→0.38s；安卓 glow 全→0.12、环境光→0.32/0.18、阴影→8dp、过渡→300ms。保留：底衬 tint+玻璃（纯黑托轮廓，删了重演 27.8.11 透明裸栏）、GlassEffectContainer 共享采样（非多层叠加）。
- 预览 ~/workspace/your_files/mc-liquid-glass-spec-preview.png 用真实曲名/通道/时长。
- 自查 10 轮：1 Spec 落文 2 双端 grep 审计 3 token 收敛 4 glow 清零自证（跨行漏检已加固 6l 门）5 描边 0.8 清零 6 动效上限核 7 preflight quick 新增 6l 门通过 8 版本断言 27.8.14/112/vc78 9 预览读回验真实内容 10 git diff 终检压仓 workflow 不入。

## 2026-12-27 · v27.8.13 安卓按 Mochi 设计规范（vc77/build111，本地提交，未推送、真机未验）

- 背景：kotiya 发 Mochi 设计规范+应用接入规范链接，要求安卓按此规范。通读两篇全文，三线并行审计修复。API 按已装 0.7.0 AAR javap 核实（文档为新版，未用 0.7.0 不存在的符号；0.7.1 未升，防未验依赖）。
- 差距与修复：RoundedCornerShape 69 处→MochiRoundedRectangle/MochiCapsule G2 全清零；装饰描边 40 处→只剩 8 处选中环；Modifier.shadow 4 处浮层白名单降柔（Dock18→8/开始菜单24→12/窗口封顶12/Snackbar16→8，0.7.0 无公开 drawMochiShadow）；选中同源 selectedIndicator/selectedContent 接 Dock+正文 5 组件 15 调用点；Dock 按压 mochiPressDeform（指尖高光 glow 未接，state 接线未核实，保留加深+波纹）；触感只在状态改变（点已聚焦不震，切换/长按阈值震）；热区≥44 修 6 处+交通灯扩 22×48（宽受 22 中心距定版限制达不到 44，物理上限）；同心内缩 DockInnerCorner=28−8=20；正文按钮玻璃→实色 10 处，浮层保留液态玻璃；内容不瞬切 AnimatedContent 新增 3 处；长页导出记录改 LazyColumn，其余 verticalScroll 为表单状态/小页保留注明；文案说事实改 16 处（无口号/emoji）；根部 mochiEnableEdgeToEdge（super 前）+ProvideMochiOverscroll，系统栏交 MochiTheme。
- 未修/保留：Win 硬编码色板未全迁 MochiTheme.colorScheme（212 处含画布/媒体色，莫奈由 MochiTheme 供给组件，中性灰阶为 kotiya 定版）；工坊彩卡选中白底保留（深色 selectedIndicator 在饱和彩卡对比不足）；轨道头 M/S 36dp/试听 32dp 热区例外（泳道对齐）；MochiNavHost/TabScaffold 未接入（多窗口桌面形态与标签页骨架冲突，kotiya 铁律优先）；mochi-icons 未引入（现有图标系保留）。
- 预览 ~/workspace/your_files/mc-mochi-spec-preview.png。
- 自查 10 轮：1 规范+接入规范通读 2 0.7.0 AAR API 核实 3 三线并行审计 4 grep 清零自证（RCS0/border8/shadow4）5 新符号 import 齐全审计 6 功能对照一项不少 7 preflight quick（新增 6k 规范门）8 版本双端断言 27.8.13/111/vc77 9 预览图读回验 10 git diff 终检压仓 workflow 不入。本地 Kotlin 编译被内存门拦（可用 507MB），靠 Colab 云端验。
- 未验：安卓编译、真机观感/按压形变/触感/热区、深浅模式。

## 2026-12-27 · v27.8.12 顶/底栏全部重做（vc76/build110，本地提交，未推送、真机未验）

- 背景：kotiya 真机 27.8.11「上面没有原生那液态玻璃反光效果、下面怎么变成透明的了、还是点不动」+「全部重做呀」。
- 根因定性（三线并行审计）：UISegmentedControl 静息态本来就是深灰平色轨道（内容层控件，玻璃只在按压拖动时短暂成透镜），指望它静息有反光永远等不到，注释「系统液态玻璃质感」是错误假设；UIButton glass 在纯黑画布上没内容可折射只剩暗色；27.8.11 删 GlassEffectContainer 时把三件玻璃底衬一并删了，底栏只剩裸控件必然透明；旧 clear 玻璃不自适应明暗、纯黑下近全透明。点不动：三代控件（SwiftUI Button+interactive glass→原生 UIButton/UISegmentedControl）全死在同一容器结构，interactive 玻璃罩按钮组+入场变换+负 padding 热区叠加是结构性嫌疑，换控件没动过容器。
- 重做（不在旧结构打补丁）：新共享组件 GlassPlatter（tint 身体 barGlassTint 深白10%/浅白55% + regular 玻璃折射 + 高光渐变描边 + 投影，non-interactive + allowsHitTesting(false) 关死，兄弟层非祖先层）/GlassSegmentedBar（胶囊底衬+plain Button 段+实心反色选中滑块液态滑动，文字/图标段共用，点已选中震动）/GlassCircleLabel。顶栏三件与底栏三件各进 GlassEffectContainer(spacing 8<件间隙) 共享采样；左菜单改 SwiftUI Menu（排序勾选/歌单工具/音色/视图一项不少）；底栏三件同高 56、整圆/整段命中、按压缩放+震动；FloatingTopSegmented/CircleLabel 同步换新芯（全 App 顶栏受益）；NativeTopSegmented/NativeGlassCircleButton/NativeDock* 桥接全删。功能对照：导入三项+取消、四 tab 隐藏增删、封面进度环/准备指示/无障碍、顶栏菜单四项、隐藏转盘，全保留。安卓仅版本号对齐 vc76（Colab 构建 27.8.11 进行中不动车，底栏 27.8.11 原生点按已验逻辑不变）。
- 预览 ~/workspace/your_files/mc-glass-bar-redo-preview.png（深色底顶部反光/底部玻璃底/选中滑块）。
- 自查 10 轮：1 三线并行审计（命中层/玻璃姿势/功能清点）2 翻车清单逐项对照 3 旧桥接 grep 清零 4 底衬关命中断言 5 功能对照表逐项 6 深浅 tint token 双态 7 Swift parse 改动文件过 8 preflight quick（新增 6j 门）9 版本双端断言 27.8.12/110/vc76 10 git diff 终检压仓 workflow 不入。
- 未验：真机顶/底栏逐钮响应与震动、玻璃反光观感（纯黑/彩色/浅色三背景）、Menu 呈现、双端编译。真机一测定性：点任一钮先听震——震了没切是状态问题，没震是命中问题。

## 2026-12-27 · v27.8.11 底栏原生化+预览真实音色包（vc75/build109，本地提交，未推送、未构建、真机未验）

- 背景：kotiya「底下也用原生的、全都没有反馈、点开也没功能」+「实时预览不应该用真实音色包吗、实时预览也可以有问题」。
- iOS 底栏整层失效嫌疑：全 App 唯一 GlassEffectContainer 罩整栏+interactive glass+SwiftUI Button 组合，右封面钮无玻璃也无反馈，共同因子只剩容器包裹与 dockLayer 入场变换。修：左导入三点原生玻璃 UIButton（热区≥56，confirmationDialog 三导入不变）、中四 tab 原生 UISegmentedControl 图标段（隐藏模块动态增删）、右封面原生命中层（视觉保留不拦触摸）；每钮震动含点已选中段；容器/interactive 玻璃/入场变换全撤。功能对照全保留。
- 安卓底栏无反馈实锤：MochiIconButton 库内 playTapHaptic 参数未被使用（无震动），按压底色 alpha 0.08 近乎看不见。修：DockNativeButton 原生 combinedClickable（按压加深 32%+缩放 0.92+波纹+震动），开始/窗口图标/封面全换，长按原生 DropdownMenu 动作一一对应；StartMenu 外层 Box 去整宽占位，窗口层 z 封顶 999999+restore 归一化，永不盖底栏。
- 实时预览真实音色包：双端恒 SF2 真实采样（所选库/内置 TimGM6mb，失败合成回退明示），harp→钢琴/bass→原声贝斯/guitar→尼龙吉他/flute→长笛/bell→钟琴/鼓→鼓组通道，pitch 直算居中不变。排查修：暂停续播、进度拖动、改参/来源/切存档清会话、力度按游戏 volume、主播放冲突接管、长笛 sustain 叠嗡、安卓单通道串音色/50ms 节奏抹平、鼓件误落 harp。离线模拟全过。
- 自查 10 轮：1 三线并行审计 2 iOS 共同因子定位 3 安卓库源码核震动缺失 4 逐钮反馈表 5 功能对照双端 6 预览排查清单逐项 7 离线模拟（音色映射/状态机/长曲）8 Swift parse 双文件 9 preflight quick 全过（新增 6i 门）10 git diff 终检压仓 workflow 不入。Kotlin 全量编译本地未验靠云端。
- 未验：真机底栏逐钮响应/震动/分段观感、安卓 DropdownMenu 弹出方向、预览真实音色听感与大库加载、双端编译。

## 2026-12-27 · v27.8.10 全音域+声像+实时预览+三点热区（vc74/build108，本地提交，未推送、未构建、真机未验）

- 背景：kotiya 真机「低音不下去高音高不上去、有时候莫名降一个调、移动声音左右摆动」+「我需要实时预览」+「左下角三个点按钮有点不动」。
- 根因（违背 2026-12-24 定规的回归）：函数包把 pitch 八度折叠回 0.5–2.0，Infinity Heaven 31627/47567 音（66%）被搬八度（±12/24/36 半音），音域压扁且旋律跨界突然降八度=莫名降调；塔路径一直直算。修：双端 foldedPitch 全删换 sanitizedPitch（直算不钳，仅超基岩域 256 钳顶、回执明示），去重/估算/扫描/节拍表/签名/自检全改原音高，iOS 校验器域改 (0,256]，安卓 parsePlaysound 去 0.01 下限（bell 低音曾抬 10 半音）、pitch 格式化 %.6g。八度和声不再合并，音数/时长可能增加、内容哈希变，属正确后果。
- 降调次因：混音带入移调不拦截→双端警告纳入移调；弯音轮导出丢失、iOS 首个 program 前误用未来 program（已修为 0）记残留/已修。弯音未修：预览与导出同缺，长音滑音仍丢。
- 左右摆：playsound 定点声贴耳（眼高）是声像奇点，移动后声源落身后。修：声源抬到眼高+3*vol（函数包/扫描/塔双端同步），高度随音量缩放使距离/可听半径恒定保动态；多人仍每人一份 @s。真机 A/B 未验，高度系数待实测调。
- 实时预览双端：导出面板来源选择器下新增模块，播的与注入同一批 effectiveNotes（移调/静音/音色/叠加/音量/来源跟随，pitch 直算等效音高、居中、不叠播放器移调/弯音），改参数自动停防旧参数冒充；存档来源播扫描事件。边界：App 内音符盒合成音色≠游戏采样，音高/节奏/声部/声像口径一致，音色质感与混响衰减不同；安卓主播放中须先暂停。预览图 ~/workspace/your_files/mc-realtime-preview.png（含左下三点热区标注，待 kotiya 确认再定版）。
- 左下三点：iOS Dock 导入钮视觉 48/横屏 41，热区扩到 56；同类曲目三点菜单热区全扩到 48；安卓 Dock 槽位本就 ≥48dp 核过。
- 自查 10 轮：1 三路并行审计（折叠/降调/声像）2 折叠清点双端全改 3 离线量化 66% 搬八度+全音域 pitch 域检查 4 声源高度公式双端同式 5 预览同源 effectiveNotes 核 6 三点热区核 7 preflight quick 全过（新增 6h 门）8 Swift 全文件 parse 过 9 Kotlin 本机依赖缓存缺 mochi/lifecycle jar 全量编译跑不通（新符号零报错，云端验）10 git diff 终检压仓 workflow 不入。版本 27.8.10/108/vc74。
- 未验：网易 pitch 极值（0.0055/135.6）真机、声像抬高 A/B、预览真机听感/安卓渲染、双端编译、弯音。

## 2026-12-26 · v27.8.9 残留全拆+窗口隐藏区+导出逻辑重做（vc73/build107，本地提交，未推送、真机未验）

- 背景：kotiya「安卓还是不够彻底残留全部拆了」+真机视频窗口拖边错位/拖到底卡死+隐藏区域露一两厘米可拖回+导出逻辑全部重做+导出模块卡片。
- 残留全拆：Ui2Card/StatusLine/EmptyState/SwitchRow/ModuleCard 换 MochiSurface/EmptyState；LatestMenu→MochiIconDropdown、TitleBarButton→MochiIconButton；FilePicker 整屏 Material 全换 Mochi（确认框/搜索/文本框/开关/勾选/空态）；EditorChip/SimPill/FpPill 定义换芯、模拟器 Slider→MochiSlider；歌词/音符行/曲目行/精选卡→MochiSurface，状态胶囊→MochiBadge，确认流程→MochiConfirmationDialog，空态加载→MochiEmptyState+不定波浪，CoverPicker→MochiSelectFrame。死代码删净：旧 backdrop 栈/手绘图标集/ui2WindowGlass 等，Ui2Theme 1265→562 行。Material 交互件 grep 清零（仅注释提及）。
- 窗口根治：根因缩放实时吸附14dp粘跳+总位移过冲死区+整窗屏内clamp/Dock盖手柄。改吸附只松手8dp、增量重基准过冲当帧丢弃反向即动双轴独立、抓取冻结displayRect、slop补位移、底手柄避Dock；虚拟桌面隐藏区 keep-visible 屏内至少露约64dp可拖回，open/restore/snap/旋转不拉回。离线模拟 sim.py 全过（连续性/反向/横滑/fuzz/锚定/吸附/拖出拖回）。
- 导出逻辑推倒重做双端：单一来源选择器（默认所选歌/可选存档已有音乐手动选才识别），曲名指令默认填好不用先填、点主按钮前任意改即时生效，置顶大按钮「注入所选歌」一眼可见，旧混排面板/脱节字段全拆，预览回执函数名同源。分享钮接通真分享。完成模块卡：注入完成已导出副本/导出完成未注入存档不混称，方式/进游戏表现/歌曲名+自定义指令名/导出了什么/注入了什么/分享。
- 保留：红绿灯定版热区、Dock胶囊结构、窗口框/缩放、画布类（卷帘/五线谱/DAW/模拟器/封面）、全屏Dialog容器、Dock不定进度环（库无不定环API）、FpHoldPill/摇杆手势。
- 自查10轮：1四线审计清点 2共享层换芯 3FilePicker整屏 4胶囊定义清片 5逐屏残留 6窗口根因审计 7离线拖动模拟全过 8导出双端重做对照 9preflight新增6g残留门全过 10git diff终检压仓workflow不入。版本27.8.9/107/vc73。
- 未验：安卓/iOS编译（本机无JDK/SDK，云端验）、真机拖出拖回、LatestMenu展开方向、导出卡观感、Mochi真机触感。

## 2026-12-26 · v27.8.8 安卓 Mochi 全面重构（同批 vc72，五线并行，本地提交，未推送、未构建、真机未验）

- 背景：kotiya「开始安卓的全面重构」+极致完美主义+多线并发不省额度。五线按屏并行（搜索音色歌单/工坊/设置/走带混音菜单对话框/Dock桌面）+主线共享层换芯。
- 共享层：Ui2PrimaryButton→MochiButton ProminentGlass、Ui2GhostButton→Glass、Ui2Chip→MochiChip、Ui2SwitchRow→MochiSwitch、Ui2SliderRow→MochiSlider，高度档位/防连点守卫/无障碍语义不变，全部调用点零改动全屏受益。
- 逐屏：页签/种类/格式 chip→MochiTabRow 横滑；文本输入→MochiTextField；曲目/推荐行→MochiSurface 按压高光；进度→MochiWavyProgressBar；节拍器滑杆 detents 吸附；勾选→MochiCheckbox；空态→MochiEmptyState；工坊选择网格→MochiSelectFrame+SelectionCheck；设置分类卡/迷你钮/对话框；走带混音圆钮/推子/菜单对话框→MochiIconButton/VerticalSlider/Dialog/Dropdown/ContextMenu；Dock/开始菜单/桌面层可换组件→Mochi 玻璃组件。间距全归一 24/16/8/4。
- 保留：16 窗多窗口整套（拖动/八向缩放/红绿灯/最大化/Genie/Dock 行为/位置恢复/平板平铺）原实现，库组件只进窗口内；DAW/卷帘/五线谱/编辑器画布/模拟器/文件选择器/封面绘制保留；全屏面板 Dialog 容器保留（MochiDialog 装不下双栏）；全部业务逻辑零改动，功能一项不少。
- 自查 10 轮：1 五线文件分区无冲突 2 组件签名逐个对 0.7.0 源码 3 括号平衡 8 文件全零 4 Mochi 组件清点 30+ 种 5 功能对照清点 6 双适配核算 7 间距归一核 8 preflight quick 全过 9 版本断言 27.8.8/106/vc72 10 git diff 终检压仓 workflow 不入。预览 ~/workspace/your_files/mc-android-mochi-full-preview.png（手机五屏+平板多窗口，示意非真机截图）。
- 未验：安卓编译（本机无 Java，云端构建验）、真机观感/触感/玻璃功耗、空态占高、TabRow 色差、包体实测。

## 2026-12-26 · v27.8.8 安卓 Mochi Compose 重构第一批（vc72，iOS 版本号对齐 build106 不动代码，本地提交，未推送、未构建、真机未验）

- 背景：kotiya「现在就直接开始把原来的UI一步步替换成这个库里面的」+ 铁令功能一项不少、手机+平板双适配、效果比以前更好、多窗口是主打卖点。
- 库核实：feice11/mochi-compose 官方与 Maven io.github.feice11:mochi-compose 一致，Apache-2.0，安全扫描干净（无下载运行外部程序/读密码Cookie、Manifest 零权限）；0.7.1 未发布（Maven latest 0.7.0），接入用 0.7.0。兼容升级：Kotlin Compose 编译器 2.1.0→2.3.21、Compose BOM 2024.12.01→2026.02.00、activity-compose 1.9.3→1.10.1；minSdk26/compileSdk37.2 满足库要求。包体预计 +8–10MB（AAR 8.66MB、release 未开 R8，未实测）。
- 第一批替换：MochiTheme 莫奈取色桥接（随 App 深浅设置）+ 液态玻璃材质；曲库顶栏导入主钮（ProminentGlass 高56）、走带次钮（Glass 高44）、歌单·工具入口（Glass 高48 补守卫）、全部/收藏/最近三 chip→MochiSegmentedControl（高48 果冻滑块/拖尾/滑选触感）、回收站动作钮→MochiChip（不进分段）。桥接层 MochiBridge.kt 保高度档位与防连点守卫（500/350/250ms）。
- 功能一项不少对照：16 窗多窗口系统（拖动/八向缩放/红绿灯/最大化/最小化 Genie/Dock/开始菜单/桌面层/位置恢复/平板平铺）整套保留原实现，库组件只进窗口内容区；全部入口/菜单/手势/对话框清点映射，库无对应（DAW/卷帘/五线谱/编辑器/模拟器/文件选择器/封面绘制）保留原实现；曲目圆钮 40×48 保标题定版保留。双适配核算：手机 288dp 内宽与平板最大化 1184dp、平铺左栏窄窗形态、560 阈值换位与横滑行为保留。
- 自查 10 轮：1 库作者/坐标/版本三方核对 2 安全扫描 3 兼容矩阵 4 功能全量清点映射 5 窗口系统保留核对 6 双适配宽度核算 7 守卫/高度档位对照 8 preflight 新增 6f Mochi 门 9 版本断言 27.8.8/106/vc72 10 git diff 终检压仓 workflow 不入。preflight quick 全过。预览 ~/workspace/your_files/mc-android-mochi-preview.png（手机前后+平板多窗口）。
- 未验：安卓编译（本机无 Java，靠云端构建验）、Compose 跨三版行为变化、Mochi 组件真机观感/触感/玻璃功耗、包体实测。后续逐屏：搜索/音色分段与页签 chip→工坊选择网格→设置开关滑杆→走带/混音圆钮→菜单对话框，每批功能对照+双适配+预览。

## 2026-12-26 · v27.8.7 追加：选播脱节/来源串/时长压扁（同批 build105/vc71，本地提交，未推送、真机未验）

- 背景：kotiya 真机——选的歌与实际播放不是一个、点选原地没反应；MC 里六兆年活动栏共 0:10 开局齐响爆音，函数名 m_1_f9fe79_stop；「你随便挑一首歌就丢进去了」。
- 根因三条实证：1 两条管线同屏混源——存档扫描管线音符取 scanResult.events，标题却借工坊选曲名预填（McFolderUI prefill=detectedTitle??workshopSongTitle+跟随预填），m_1 证明输出名=存档名「1」纯数字净化，绝非选曲管线。2 时长压扁——存档命令方块无音乐时钟分数、链延迟全 0，buildSequences 节拍全压同一 tick（flattened），24/tick 摊开把约五千音铺成约 211 tick=0:10；警告只在小字，生成不拦截。3 App 同名快照——CoreTrack.id 只是文件名，同 id 一律短路当前曲，旧 currentTrack/parsed 顶替新选曲（大卡 3329 音 vs 面板 3580 音）。
- 修复：断借名（导入曲名只认存档识别名/手改，activityBarTitle 不回落工坊名，工坊所选只读对照）；预览头条与注入回执明示「来源：存档「X」扫描（非工坊选曲）·曲名·mm:ss」；压扁序列并入生成双端拒绝生成并指明正路（工坊选曲注入/换带时钟存档），预览仍可看警告；CorePlayer.isCurrent 核心字段全比对（id/url/标题/时长/通道/音数），全部点选入口统一走它，快照不一致按新曲重载。
- 自查 10 轮：1 三路并行只读调查（时长/来源/App选播）2 m_1 指纹反推输出名 3 压扁数值复现（摊开铺满约211tick）4 借名链逐处 grep 清零 5 isCurrent 入口全替换核对 6 安卓压扁拦截同步 7 preflight 新增 6e 来源/时长守恒门 8 离线模拟门全过 9 版本断言 27.8.7/105/vc71 10 git diff 终检压仓 workflow 不入。preflight quick 全过。
- 未验：真机全部；压扁存档拒绝文案观感、选曲注入原时长听感、点选切换反应。

## 2026-12-26 · v27.8.7 分段放大/混音全屏/无声陷阱整批（iOS build105 / 安卓 vc71，本地提交，未推送、未构建、真机未验）

- 背景：kotiya 真机截图——曲库原生分段太小与圆钮不协调；混音面板要加绿框近全屏模式；音乐没办法播放（进度走无声）。铁令：只改上面两处，下半部分（大卡/列表/Dock/播控/进度）全冻不动，旧问题不许回归。
- 分段：根因框高已 48 但 UISegmentedControl 按固有高 32 居中绘制；sizeThatFits 撑满 48 与圆钮同高，段宽 64→72×3=216，字号 16→17，393 宽组间 16.5 不溢出，玻璃/震动/状态保留。安卓筛选 chip large 档 34→48dp。
- 混音全屏：展开钮改玻璃胶囊「图标+全屏/半屏」明示，高 48；全屏面板恒吃满中间区（顶栏胶囊下到进度条上），推子条高 132→233，进度/播控/A-B/胶囊组不遮，退出回半屏。安卓窗口最大化同路径+明示钮。
- 无声三陷阱（iOS 独有、安卓早有防护）：主/通道音量可持久化 0 永久无声→下限 0.05+非有限守卫；SF2 bank CC0/CC32 原样保留选不到预设整通道哑→播放归一 0（导出不变）；按曲 solo 指向不存在通道全静音→解析后剪枝。CC7 缩放截断归零改四舍五入下限 1。27.8.5/27.8.6 diff 对照非新回归，存量陷阱；哪条命中真机离线不可证，三条全堵。
- 自查 10 轮：1 分区并行改文件防冲突核对 2 分段 393 宽间距核算 3 全屏四组不遮挡几何核对 4 无声全链逐项审计（增益/削波/音色/切歌/后台/路由/采样率/踏板/tempo/MC 链）5 离线模拟 Infinity Heaven 47567 音链健康 6 FluidR3 库 bank/program 实测 7 preflight 新增 6d 无声陷阱门 8 版本双端断言 27.8.7/105/vc71 9 预览图自看无方格裁切 10 git diff 终检压仓 workflow 不入提交。preflight quick 全过 14s。
- 未验：真机全部；分段 48 高玻璃拉满、混音全屏动画、安卓 Compose 编译、无声哪条命中与修复听感。

## 2026-12-26 · v27.8.6 间距体系审计修正（iOS build104 / 安卓 vc70，本地提交，未推送、未构建、真机未验）

- 背景：kotiya 间距提示词——全部 4 倍数、页边距 24/卡间 16/标题说明 8/文字图标 4 由外到内递减同层级同档、亲密性同组 8 不同组 16、真实视觉间距合并计算不双叠。
- token 双端同档：DesignTokens margin 20→24、gap 12→16、sectionGap 26→24、topBarInset 10→8，新增 titleGap 8/iconGap 4；安卓 ShellTokens PageMargin 20→24、TopBarGap 10→8、DockBottomMargin 12→16，新增 Gap/TitleGap/IconGap。间距横屏不缩放（×0.85 落不回 4 倍数），scaled 只留组件尺寸；各页顶距撤 scaled，工坊顶栏避让与曲库同公式（8+胶囊+16，旧 +24 对总和缩放）。
- 曲库页逐项：顶栏↔内容呼吸 8→16、转盘↔Dock 12→16（撤 −4）、大卡↔刻度行 12→16；列表行 inset 5→8（行间真实 10→16）、contentMargins 扣回行 inset 8（首行真实 13→16、末行 17→16，不双叠）；空态 spacing 12→8、按钮补距 4→8（合并仍 16）、内边距 28/18→24/16；轮播卡距 14/18→16；大卡信息组拆组（文字↔按钮真实 32→16、按钮间 12→8）、纵向 6/3→8、时长行 6→4、卡内边距 20/14/10→16；列表封面↔文字 12→16、标题说明 2→8、尾图标组 8；刻度行图标标签 4+组间 16、刻度距 9→8；网格列距 14→16、可用宽硬编码 −40 改同源 margin×2（防改边距贴边）；专辑/歌单卡标题说明 5→8、内边距 12/18→16/16；新建卡 10→8；歌单详情组距 12→16、标题行 10→8、标题说明 1→8、hero 拆组同大卡、内边距 20/14→16/16；融底行距 12→8、标题说明 1→8、横向内边距 14→16，分隔线 52 与新标题起点恰对齐不动。
- 安卓曲库对应页（无三段/专辑实体，Ui2ExtraPanels 曲库面板+Ui2Features 歌单/推荐/智能/在线+共用件）：PanelMetrics pad 14/20→24、gap 10/14→16 且撤矮高 ×0.8 缩放；搜索框内距 18→16、纵向 11/9→12/8；曲目行封面↔文字 12→16、标题说明 2→8（全文件 4 处同档）、尾钮 Spacer 4（触控内缩各 2，真实视觉 8）；空状态行不组合防 spacedBy 双叠（真实 2×gap）；空态标题说明 6/4→8、说明↔按钮 14/12→16；精选卡内边距 12→16、标题说明补 8、状态徽章外距 10→8 内距 10/5→8/4（文字距卡边 16/12）；改名弹窗内边距 20→24、说明↔输入 12→16、输入框内距 12/10→16/12。Features：入口胶囊 14→16、对话框 22/16→24、顶栏组距 10/12→16/16、输入框 12/10→16/12、行内距竖 9→8、标题说明/文字列↔尾部隐式 0 补 8、网格默认距 6→8、歌单卡网格 10→16、歌单页组距 10→16、封面↔标题 10→16、展开首距 10→16、↑↓钮距 4→8、推荐/智能网格 6→16、推荐行标题/理由/说明补 8、文字↔▶6→4、▶↔收藏 6→8、在线卡 4/10/10→8/16/8、进度距 12/6→16/8。共用件：主按钮横内距 PageMargin→16（由外到内递减）、次按钮/状态行竖内距 10→12、chip 横内距 10/14→16、空态横内距撤除防与父级页边距双叠（竖 16）、空态标题说明 6→8 说明↔按钮 12→16、Ui2EmptyPanel 页边距 20→24 标题↔按钮 12/14→16。窗口红绿灯顶栏（触控内缩几何定版）未动，列残留。
- preflight 新增门10 间距体系（token 双端断言+曲库字面量全 4 倍数+网格同源+顶距禁缩放），十道全过；quick 全过 14s，版本断言 27.8.6/104/vc70。
- 未验：真机全部；页边距 24 全 App 生效（内容宽 −8）、网格卡宽 393 屏 169.5→164.5、轮播邻卡露出 17.4→15.4、融底行高 +7、Dock 底距 SE 12→16，均待真机终审。原生组件/玻璃与播放修复未动。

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
