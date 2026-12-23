# AGENT_HANDOVER

## 1. 当前进度快照
- 最终目标：MC音乐工坊双端App，MIDI播放+转MC基岩版命令方块音乐。iOS单页原生Liquid Glass，安卓多窗口Win11桌面，功能同步形态按平台。
- 已完成已验证：27.2.7双端构建成功交包。iOS Groundbox #62 1m6s，安卓GH #54 4m22s，提交1ec7e03。包在~/workspace/mc-takeover-20261223/packages/MC音乐工坊-27.2.7.ipa/.apk。
- 未完成：清理批未提交（删17文件，git status见下）；头图已生成docs/*.webp未接入README；正式Release未发（用户2026-12-24已同意发）；iOS下一版分屏条/独立时钟/SF2异步/状态栏色雾进行中未提交。

## 2. 实现方案与原生能力地图
- 核心链路：midi/现行整合版，包名ci.kz.kotiya.midiplayer。安卓Kotlin/Compose midi/android/，iOS SwiftUI最低iOS26 midi/App/。推前preflight.sh full全过才触发构建，CI只出包。
- 原生能力：iOS SwiftUI Liquid Glass/safeAreaBar/scrollEdgeEffectStyle(.soft)/PhotosPicker/AVMIDIPlayer；安卓Compose/Photo Picker/ImageDecoder；GitHub Actions midi-ios.yml Groundbox runner groundbox-macos-6vcpu，midi-android.yml GH免费；Codemagic备用codemagic.yaml。
- 原生优先铁律：玻璃/模糊走原生material/scrollEdge，严禁自绘多层blur（发热根因）；音色走AVMIDIPlayer/TinySoundFont，严禁引入第三方合成库；构建走Groundbox/GH，严禁本地试错推CI。
- 被迫非原生：自研音符盒合成（MC音色映射无原生）；CompactSwitch/CompactSlider自绘（iOS26系统Toggle/Slider把手过大，SharedControls.swift）；安卓窗口系统自绘（Compose无桌面窗口原生）。

## 3. 依赖配置命令
- 版本：27.2.7安卓vc56 midi/android/app/build.gradle.kts，iOS build61 midi/project.yml MARKETING_VERSION/CURRENT_PROJECT_VERSION。
- 环境变量：无真实密钥入仓。SSH推送~/.ssh/id_ed25519，443端口ssh://git@ssh.github.com/kotiyaNH/mc-music-workshop.git。Codemagic经custom.codemagic连接器，key不入文档。
- 命令：source ~/workspace/tools/env.sh；~/workspace/mc-takeover-20261223/preflight.sh full；git push上述SSH远端HEAD:main。推前fetch核对防并行冲突，禁强推。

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
- 安卓固定签名midi/signing/勿换，换了无法覆盖升级。证书SHA256 236884eb...d4de。
- soundfonts-v1 Release勿删，音色按需下载源。
- 管理App包永不公开（本仓MC不涉及）。
- 没改功能一端不构建不涨版。
- 正式发布须用户同意，不发预发行（本批已同意27.2.7）。
- HANDOFF.md仓库根倒序时间线每批记一笔。
- Workaround：Compact控件、15fps节流待独立时钟、SF2同步加载待异步。

## 6. 接手必做
1. 自检：git status；preflight.sh full须绿。
2. 动手前查：midi/App/UI2/、midi/android shell/ui2、SharedControls、preflight已知翻车grep，确认无现成原生再扩展。
3. 下一步：提交清理+头图接入README发正式Release v27.2.7带双包；完成iOS分屏条批构建交包；真机验发热/直导MC网易存档根。

## 原生优先补充（2026-12-24 kotiya定）
- 堵住一报错就弃用原生：撞墙先查原生能力清单+隐藏怪癖，原生能用只是避开写法，严禁偷装第三方或写Hack。
- 增量更新：更新本文档保留历史坑位红线，只追加新坑，严禁覆盖清空。
