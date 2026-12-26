# AGENT_HANDOVER

## 1. 当前进度快照（2026-12-26 更新）
- 最终目标：MC音乐工坊双端App，MIDI播放+转MC基岩版音乐（命令方块塔/函数行为包）。iOS单页原生Liquid Glass，安卓多窗口Win11桌面，功能同步形态按平台。本仓由旁聊「MC音乐工坊」(2887d9f9) 负责，主聊天不管本仓。
- 现行版本：代码 v27.8.5 深查批（iOS 27.8.5/build103 + 安卓 27.8.5/vc69），本地提交，未推送、未构建、未发布，待合并审批（27.8.3 iOS #168 已出包真机验、安卓重跑中）。27.8.4 真机分段仍点不动；27.8.5 三路审计排除覆盖层/手势/状态，唯一剩余差异为顶栏 GlassEffectContainer 包裹，已拆改裸 HStack 同工坊，preflight 九门。未宣称修好，待真机判读。正式版口径冲突待核：HANDOFF/README 旧称 v27.8.2 正式版 build99，记忆/active-tasks 称正式 Latest v27.8.1 且 27.8.2 未发，代码此前 27.8.2/build100/vc66——核清前不把任何一版当正式版对外宣称（详见 HANDOFF 2026-12-26 条目）。安卓新签名 workflow 与 release.yml 未推送，勿顺手带上。
- 27.8.3 修复批内容：安卓导出 when 函数类与 FLAT_ZIP 同分支误走平坦 zip、悬浮顶栏分段被装饰 Spacer 吃命中点不动回归、函数名 fallback 不一致、多人叠份（逐人 execute × playsound @a）、自检过期针 #play、注入双写注册条件创建；preflight 新增六道对应回归门（1d 节）。
- 27.7.0 内容：全 App 悬浮顶栏统一（去整宽实底改首页玻璃胶囊）、播放页底组与首页 Dock 底距对等、函数导出改真行为包 .mcpack 计分板按节拍调度（裸 .mcfunction 游戏不加载/中文函数名不合法/全命令同 tick 三根因已修，iOS 安卓同步）。
- 未完成：27.8.3 各子线修复合流 + preflight 全过 + kotiya 批准后才推送/构建；正式版口径核清；安卓新签名 workflow + release.yml 本地未推送（安卓 CI 现仍出 debug 包）。

## 2. 实现方案与原生能力地图
- 核心链路：midi/现行整合版，包名ci.kz.kotiya.midiplayer。安卓Kotlin/Compose midi/android/，iOS SwiftUI最低iOS26 midi/App/。推前preflight.sh full全过才触发构建，CI只出包。
- 原生能力：iOS SwiftUI Liquid Glass/safeAreaBar/scrollEdgeEffectStyle(.soft)/PhotosPicker/AVMIDIPlayer；安卓Compose/Photo Picker/ImageDecoder；GitHub Actions midi-ios.yml Groundbox runner groundbox-macos-6vcpu，midi-android.yml GH免费；Codemagic备用codemagic.yaml。
- 原生优先铁律：玻璃/模糊走原生material/scrollEdge，严禁自绘多层blur（发热根因）；音色走AVMIDIPlayer/TinySoundFont，严禁引入第三方合成库；构建走Groundbox/GH，严禁本地试错推CI。
- 被迫非原生：自研音符盒合成（MC音色映射无原生）；CompactSwitch/CompactSlider自绘（iOS26系统Toggle/Slider把手过大，SharedControls.swift）；安卓窗口系统自绘（Compose无桌面窗口原生）。

## 3. 依赖配置命令
- 版本：iOS midi/project.yml MARKETING_VERSION/CURRENT_PROJECT_VERSION；安卓 midi/android/app/build.gradle.kts versionName 须与 iOS 对齐、versionCode 单调递增（preflight 已断言）。
- 环境变量：无真实密钥入仓。安卓新签名私钥只进 GitHub Secrets + 安全备份，永不进仓库（旧签名私钥曾明文在公开仓，kotiya 2026-12-25 拍板换新签名、断覆盖也换；发安卓版前提醒先导出同步包，卸载清本地数据）。
- 命令：推前 bash midi/scripts/preflight.sh 全过才触发构建（入仓版，期望版本默认值随升版同步改）；本机 git push 无凭据，走 GitHub 连接器 push-files 快照推送（只带本批文件，勿带未推送的安卓 workflow/release.yml）；构建 iOS Groundbox、安卓 GH Actions，Codemagic 免费分钟耗尽仅备用不擅自付费。

## 4. 踩坑复盘
- Swift类型推断超时UI2Features.swift:730/800：大VStack+字符串拼接+条件frame。死路：只拆一处。生效：拆子视图+显式类型+frame挂VStack。
- iOS卡顿发热：40fps全树重绘+多层blur42/90+ultraThinMaterial双重模糊。生效：position节流15fps、blur封顶、去阴影、drawingGroup。
- 音轨空白：GeometryReader VStack居中+行高固定50。生效：top对齐+行高自适应钳180。
- 顶栏压卡：避让82<实际118。生效：118。
- 安卓开始菜单铺满标签裁：fillMaxWidth().widthIn顺序反+磁贴72高。生效：Win11 640x720磁贴88。
- 壁纸读不出：同一Photo Picker URI开三次。生效：先复制本机再解码ImageDecoder。
- 工坊渲染显示不全：剔除/画家排序/透视三符号全反。生效：法线判定+升序+正确透视+包围盒fit。
- 模糊没效果：松手才生效+底色不透明+iOS后半段封顶。生效：实时+全程映射。
- 全屏关闭抽搐：close同步清maximized。生效：冻结最后一帧几何。
- GH Actions列表滞后显示In progress：必须开run详情确认。
- Codemagic个人账户同时1构建双端串行；安卓等机器不耗分钟。
- Quirks：Linux无Apple SDK，swiftc parse只抓语法不抓SwiftUI API签名，靠Groundbox首跑；长拼接警告是推断超时前兆。

## 5. 红线
- 安卓新签名：私钥只进 Secrets+安全备份不进仓；旧签名已废弃勿找回。换签名断覆盖升级，发版提醒导出同步包。
- soundfonts-v1 Release勿删，音色按需下载源。
- 管理App包永不公开（本仓MC不涉及）。
- 没改功能一端不构建不涨版。
- 正式发布须用户同意，不发预发行。
- HANDOFF.md仓库根倒序时间线每批记一笔。
- Workaround：Compact控件、15fps节流待独立时钟、SF2同步加载待异步。

## 6. 接手必做
1. 自检：git status（注意未推送的安卓 workflow/release.yml 不是你的改动，勿顺手带上、勿硬重置）；bash midi/scripts/preflight.sh 须绿。
2. 动手前查：midi/App/UI2/、midi/android shell/ui2、SharedControls、preflight已知翻车grep，确认无现成原生再扩展；每批干完 HANDOFF.md 顶部记一笔。
3. UI 改动先预览获同意再推；构建一次成功，失败查根因加 preflight 闸门，不拿 CI 试错。

## 原生优先补充（2026-12-24 kotiya定）
- 堵住一报错就弃用原生：撞墙先查原生能力清单+隐藏怪癖，原生能用只是避开写法，严禁偷装第三方或写Hack。
- 增量更新：更新本文档保留历史坑位红线，只追加新坑，严禁覆盖清空。
