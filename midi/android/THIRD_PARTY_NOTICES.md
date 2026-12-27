# 第三方组件与许可证

## GeneralUser GS 音色库

- 作者：S. Christian Collins
- 版本：v2.0.3，`GeneralUser-GS.sf2`（32,319,396 字节）
- 来源：作者仓库 `mrbumpy409/GeneralUser-GS`，不随包附带，App 内按需从 GitHub Release `soundfonts-v1` 附件下载；附件按固定 commit
  `684543d5e5efaef08d02be50dcda8d552478fa60` 下载并校验 SHA-256
  `9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe`，
  不把 32MB 二进制提交进仓库。
- 许可证：GeneralUser GS License v2.0，允许在软件项目中使用，
  完整文本见 `midi/GeneralUser-GS-LICENSE.txt`。

## TinySoundFont 合成引擎

- 作者：Bernhard Schelling（基于 Steve Folta 的 SFZero）
- 版本：v0.9，单头文件 `tsf.h`
- 来源：`schellingb/TinySoundFont` 固定 commit
  `a3621a19c6504885cd9583e6e26c35bc954fc8ec` 原文件已入库
  `app/src/main/cpp/tsf.h`（上游 raw 连续 503 根治），SHA-256
  `70d55963c98f60ebb81518eaa1f25d46888d5180eb5f5289fd6b74ffc177d197`，
  CI 校验后打 mmap 补丁，仓库内保持原文件。
- 许可证：MIT，全文如下。

```
LICENSE (MIT)

Copyright (C) 2017-2025 Bernhard Schelling
Based on SFZero, Copyright (C) 2012 Steve Folta (https://github.com/stevefolta/SFZero)

Permission is hereby granted, free of charge, to any person obtaining a copy of this
software and associated documentation files (the "Software"), to deal in the Software
without restriction, including without limitation the rights to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons
to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## FluidR3 Mono GM 音色库

- 作者：Frank Wen（Fluid R3），单声道转换 Michael Cowgill
- 来源：MuseScore 2.1 仓库 `share/sound/FluidR3Mono_GM.sf3`，不随包附带，App 内按需从 GitHub Release `soundfonts-v1` 附件下载；附件生成时按标签下载并校验 SHA-256
  `cfcd66d89e8386823400eca64934b14fbea7bf48ba1f00d21189af1262794ec2`，
  再由 `midi/scripts/sf3_to_sf2.py` 解码为未压缩 SF2（采样率封顶
  22050Hz，79,518,842 字节，SHA-256
  `0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb`），
  不把二进制提交进仓库。
- 许可证：MIT，完整文本见 `midi/FluidR3Mono-LICENSE.txt`。

## TimGM6mb 音色库

- 作者：Tim Brechbill（2004）、David Bolton（2010）
- 版本：1.3，`TimGM6mb.sf2`（5,969,788 字节）
- 来源：Debian 源码包 `timgm6mb-soundfont_1.3.orig.tar.gz`，构建时
  下载并校验 SHA-256，音色库文件 SHA-256
  `c5378b62028c920cb11e4803327983fee2f2cdff5dc89c708e39da417e51c854`，
  不把二进制提交进仓库。
- 许可证：GPL-2（未修改的数据文件，源码即上述 Debian 源码包），
  完整文本见 `midi/TimGM6mb-LICENSE.txt`。
