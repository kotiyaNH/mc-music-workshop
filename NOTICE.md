# 版权、许可证与上游声明

本文记录 MC音乐工坊（下称“本项目”）随包附带、构建时引入或由应用按需下载的第三方内容，以及商标、用户文件和免责声明。第三方内容仍归各自权利人所有，并按各自许可证使用；本文不改变任何上游许可证条款。完整许可证文本以仓库及安装包内附带的文件为准。

## 1. 本项目原创内容

- 本项目原创的源代码、界面、文档、图标和自研音符盒合成配方，版权归其作者及贡献者所有。
- 仓库根目录未另行声明的原创内容，不因公开可见而自动授予复制、修改、再分发或商业使用许可；如某个文件内有单独的版权或许可证声明，以该文件声明为准。
- 音符盒音色由程序合成，不包含 Mojang、Microsoft 或网易的原版采样、贴图、模型、代码或其他游戏素材。

## 2. 音色库

### 2.1 TimGM6mb（随包附带）

- 名称：TimGM6mb SoundFont 1.3。
- 作者：Tim Brechbill（2004）、David Bolton（2010）。
- 文件：`TimGM6mb.sf2`（5,969,788 字节），作为真实乐器模式的默认与回退音色库随应用附带。
- 来源：Debian 源码包 `timgm6mb-soundfont_1.3.orig.tar.gz`。
- 修改情况：数据文件未修改，作为独立数据文件分发。
- 许可证：GNU General Public License version 2（GPL-2）。完整文本见 `midi/TimGM6mb-LICENSE.txt`。
- 说明：作者自制采样之外，其余采样为公有领域或按 GPL 条款提供，详见许可证文件前言。

### 2.2 GeneralUser GS（按需下载）

- 名称：GeneralUser GS v2.0.3。
- 作者：S. Christian Collins。
- 文件：`GeneralUser-GS.sf2`（32,319,396 字节），不随安装包附带；用户在应用内选择后下载，并以 SHA-256 校验完整性。
- 许可证：GeneralUser GS License v2.0。完整文本见 `midi/GeneralUser-GS-LICENSE.txt`，并随安装包附带。
- 许可要点：可不受限制地用于个人或商业音乐创作，可用于软件项目，并可按需要修改音色库或其打包方式。
- 采样来源说明：作者在许可证中说明，库内采样继承其原有使用权，均允许用于音乐制作及从录音中获利；部分采样来自互联网上自由提供的音色库，作者无法百分之百确认每个采样的最初来源，但据其所知不来自商业音色库或采样 CD。商业使用者应自行阅读许可证中的这项不确定性说明。
- 官方网站：https://www.schristiancollins.com

### 2.3 FluidR3 Mono GM（按需下载）

- 名称：FluidR3 Mono GM SoundFont。
- 原作者：Frank Wen，Fluid (R3) SoundFont，Copyright (c) 2000-2002, 2008。
- 单声道转换：Michael Cowgill，Copyright (c) 2014-2017。
- 来源：MuseScore 2.1 仓库 `share/sound/FluidR3Mono_GM.sf3`。
- 文件：`FluidR3Mono_GM.sf2`（79,518,842 字节），不随安装包附带；用户在应用内选择后下载，并以 SHA-256 校验完整性。
- 修改情况：构建时把官方 SF3（Ogg 压缩采样）解码转换为未压缩 SF2，采样率上限 22050 Hz；除格式转换与采样率上限外不作其他修改。转换脚本为 `midi/scripts/sf3_to_sf2.py`。
- 许可证：MIT。完整文本见 `midi/FluidR3Mono-LICENSE.txt`，并随安装包附带。复制或再分发时须保留版权声明与许可声明。

## 3. 第三方代码与库

### 3.1 TinySoundFont

- 名称：TinySoundFont（单头文件 `tsf.h`）。
- 作者：Bernhard Schelling，Copyright (C) 2017-2025；基于 Steve Folta 的 SFZero，Copyright (C) 2012。
- 用途：安卓端 SF2 音色库合成发声。
- 引入方式：构建工作流按固定提交下载、校验 SHA-256 后编译；本项目以 `midi/android/scripts/patch_tsf_mmap.py` 对其作 mmap 零拷贝采样补丁。
- 许可证：MIT。完整许可文本已列入安卓应用“许可证”窗口；复制或再分发时须保留版权声明与许可声明。

### 3.2 AndroidX、Jetpack Compose 与 Material

- 组件：AndroidX Core 1.13.0、Activity Compose 1.9.3、Jetpack Compose（BOM 2024.12.01，含 UI、UI Graphics、UI Tooling Preview、Material 3、Material Icons Extended）。
- 权利人：The Android Open Source Project 及相应贡献者。
- 许可证：Apache License 2.0。再分发时须保留版权、专利、商标与归属声明，并按许可证要求标明修改（如有）。
- 许可证全文：https://www.apache.org/licenses/LICENSE-2.0

### 3.3 Kotlin 与 kotlinx.coroutines

- 组件：Kotlin / Compose 编译插件 2.1.0、kotlinx-coroutines-android 1.9.0。
- 权利人：JetBrains s.r.o. 及相应贡献者。
- 许可证：Apache License 2.0。
- 许可证全文：https://www.apache.org/licenses/LICENSE-2.0

### 3.4 Apple 平台框架

- iOS 版使用 Swift、SwiftUI、UIKit、AVFoundation、PhotosUI、ImageIO 等 Apple 平台框架；这些框架随操作系统提供，不作为本项目的一部分再分发，其权利归 Apple Inc. 所有。

## 4. 商标与非官方声明

- Minecraft 是 Mojang Studios / Microsoft 的商标；网易及其游戏名称、标识归网易及相应权利人所有。
- 本项目是非官方同人工具，与 Mojang、Microsoft、网易无隶属、合作、赞助或背书关系。
- 本项目未使用上述权利人的原版采样、贴图、模型或代码。文中提及游戏名称仅用于说明兼容用途，不表示获得授权或背书。
- 导出的 `.mcworld`、`.mcstructure`、命令与存档副本供用户在自己合法拥有的游戏副本中使用；用户应遵守相应游戏的用户协议与服务器规则。

## 5. 用户导入与生成内容

- 用户导入的 MIDI、SoundFont、图片、存档及其他文件，版权与使用权归各自原作者或权利人所有。导入、转换或导出不转移版权。
- 请只导入、转换、分享你有权使用的文件。由受版权保护的乐曲转换出的命令方块音乐、结构或存档，仍可能受原作品权利约束。
- 应用内自定义壁纸、封面、曲名与同步包由用户本机数据生成或导入，默认保存在本机；分享前请自行确认其中不含无权公开的作品或个人信息。

## 6. 免责声明

- 本项目及第三方组件按各自许可证以“现状”提供，不作适销性、特定用途适用性或不侵权的保证；使用风险由使用者承担，但适用法律另有强制规定的除外。
- 因导入文件损坏、游戏版本差异、存档结构变化或第三方服务不可用造成的数据丢失，请以备份为准；重要存档在注入或覆盖前应另行备份。

## ExpressiveUI（iOS 构建时引入）

- 名称：ExpressiveUI 1.0.0-beta.1，Material 3 Expressive components for SwiftUI。
- 作者：Eden Kollcinaku，Copyright (c) 2026 Eden Kollcinaku。
- 来源：https://github.com/edenkollcinaku/ExpressiveUI
- 许可证：MIT License；其中部分代码为 Google Android Open Source Project 实现的 Swift 移植，按 Apache License 2.0 提供，版权归 The Android Open Source Project。
