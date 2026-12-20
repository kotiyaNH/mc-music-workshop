# MC音乐工坊

把 MIDI 转成《我的世界》命令方块音乐的安卓原生 App（Kotlin + Compose Material 3）。

- 双语法导出：网易版旧语法 `execute @a ~~~ playsound note.<音色> @a ~~~ <音量> <音调>`（真机实测）；国际版基岩语法 `execute as @a at @s run playsound note.<音色> @s ~ ~ ~ <音量> <音调>`
- 导出格式：国际版 .mcworld（命令方块塔预生成在出生点旁，按按钮即播）/ 网易版平坦地图 zip / .mcstructure / 注入解密存档副本
- 结构名默认 `mystructure:音乐`，紧凑满铺蛇形布局默认、螺旋可选
- 重复叠音自动合并（音量 √ 条数补偿，封顶 1）
- 曲库（导入记录+最近导出，本地持久化）、批量导入、移调、变速、轨道音量、试听拖动进度
- 试听音色：内置 CC0 采样（VCSL / VSCO2 CE，出处见 `app/src/main/assets/samples/SAMPLES.md`）；可导入自己的音色包（zip 或 harp.ogg/bass.ogg/guitar.ogg/bell.ogg/flute.ogg/bd.ogg/snare.ogg/hat.ogg 自动映射）。不含 Mojang 原版采样

聊天内交付 debug 包，不发正式版。

## v0.2.1

- 导出性能修复：大曲（2.4 万方块）国际版 .mcworld 不再卡在 55%。mcworld 按区块一次分组、地面层按高度直接生成；超过 8000 方块跳过冗余的兜底结构模板（塔已预生成在区块里，小曲仍附带）；NBT 改自有缓冲写入+字段名缓存；结构回读改流式跳读；SSTable 用硬件 CRC32C + Deflater 1 级，并修复块封口后 builder 未重置、块尾 CRC 字节序写反两个 bug；zip 压缩降到 1 级。
- 导出进度显示阶段文字（生成命令链/分组/区块/打包/压缩），可取消。
- 导出面板新增结构等距预览图（塔形三面明暗、按钮白点标记、尺寸/方块数标注），随占地与布局实时更新，手机抽屉里同样显示。
- 修复导入后立刻点播放误报「没有可试听的音符」：播放时现算事件，状态文案区分未导入/无音符/全静音。
