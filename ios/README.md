# MC音乐工坊 iOS 版

原生 SwiftUI App，与安卓版（Kotlin Compose）功能对齐，双端版本统一 v2.0.1：
把 MIDI 转成《我的世界》命令方块音乐。

- 最低 iOS 26，包名 `ci.kz.kotiya.mcmusic`，版本 2.0.1，未签名 IPA 需自签名安装。
- 导入 MIDI（文件对话框多选 / 系统文档选择器 / 外部打开 .mid/.midi）、曲库、
  轨道音色/M/S/音量、移调 ±12、变速 0.5–2.0、采样试听（内置 CC0 8 件，
  可导入音色包）、结构等距预览。
- 导出「命令样式」三档：跟随导出格式（默认）/ 网易旧语法 / 国际版新语法，四种格式都尊重、选择持久化。
- 导出四种：国际版 `.mcworld`（塔预生成进区块+国际版语法）、网易平坦地图 zip、
  `.mcstructure`、注入解密存档副本；进度+取消、后缀精确、覆盖确认。
- 地图画页面语言（纯白/纯黑底、胶囊菜单、绿色主按钮、圆形窗口按钮、状态栏）+ iOS 原生控件；
  iPad 横屏三栏，竖屏/窄屏曲库与导出收进抽屉；深浅跟随系统可手动。

## 目录

- `App/` Swift 源码（引擎：MidiEngine / MusicExporter / LevelDb / ZipArchive /
  SampleBank / NotePlayer；界面：ContentView / AppModel / WinFileDialog）
- `App/Resources/` level.dat 模板 + samples/ 8 件 CC0 wav（仓库只存 `.b64`，
  工作流构建前解码还原；本地已有二进制本体）
- `project.yml` XcodeGen 工程描述（CI 用它生成工程）；
  `McMusicWorkshop.xcodeproj/` 手写工程（本地直接打开用，CI 会被 XcodeGen 覆盖生成）
- `scripts/make_icon.py` 图标生成（与安卓图标2同源）
- `.github/workflows/build-ios.yml` CI：macos + Xcode 26，未签名 IPA artifact。
  注意：GitHub 只认仓库根 `.github/workflows/`，推送时需把此文件同步到仓库根
  （或合并进已有 ios 工作流），`ios/.github/` 下的副本不会被触发。
- `Verification/verify_port.py` 静态校验（括号配平/plist/常量对照/二进制哈希）

## 构建

CI 见工作流。本地：`xcodegen generate` 后用 Xcode 26 打开
`McMusicWorkshop.xcodeproj`，或直接打开仓库内已附的工程文件。
