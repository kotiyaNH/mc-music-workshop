# MC音乐工坊

把 MIDI 歌曲变成《我的世界》基岩版命令方块音乐的双端 App，自带专业级 MIDI 播放器。安卓（Kotlin + Compose）与 iOS（SwiftUI，最低 iOS 26）双端同步发版，当前正式版 **v26.4.0**（安卓先行，iOS 同步攒版）。

## 功能

- **播放**：导入 `.mid` 进共享曲库；多音色——音符盒（自研合成，GM 乐器映射到 harp/bell/guitar/bass 等 MC 音色）与真实乐器（随包 TimGM6mb，GeneralUser GS / FluidR3 Mono 大库在音色窗按需下载缓存，可导入自定义 `.sf2`，SF3/DLS 不支持）；每轨可单独选音色，一键预设整曲切换，同时最多加载 3 套库。移调、变速、AB 循环、每轨静音/独奏/音量、歌词、后台播放。
- **界面**：Win11 桌面式——任务栏、开始菜单、9 个可拖动缩放的浮动窗口（走带/音轨/钢琴卷帘/五线谱/混音台/曲库/音色/设置/MC 工坊），手机竖屏自动单窗口。黑白灰 + 一点绿点缀。
- **MC 模拟器**：工坊内命令方块塔模拟播放（逐 tick 点亮 + 音符盒发声 + 按钮触发 + 进度/倍速 + 当前命令高亮）与 3D 结构漫游（旋转缩放，坐标与导出一致），导出前先验有没有声。
- **转换导出**：当前曲目一键转命令方块塔，双语法（网易版旧语法 / 国际版新语法），导出国际版 `.mcworld`、网易版平坦地图 zip、`.mcstructure`、注入解密存档副本。重复叠音自动合并、背包预置方块、防爆音；多音色叠加导出（同音符多条 playsound，音量自动分摊）。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `midi/` | **现行整合版 App**（安卓 `midi/android/`、iOS `midi/App/`），包名 `ci.kz.kotiya.midiplayer`，显示名「MC音乐工坊」 |
| `app/`、`ios/` | 旧独立版 MC 工坊，冻在 v2.0.7，不再更新 |
| `.github/workflows/` | `midi-android.yml` / `midi-ios.yml` 为现行双端构建；`build.yml` / `build-ios.yml` 为旧版构建 |
| `engine-test/` | 导出引擎验证脚本 |

详细说明见 [`midi/README.md`](midi/README.md)。音色库不入库：TimGM6mb 构建时下载校验随包，GeneralUser GS / FluidR3 Mono 由 App 从 `soundfonts-v1` Release 附件按需下载并校验 SHA-256，许可证见 `midi/*-LICENSE.txt`；不含 Mojang 原版采样。
