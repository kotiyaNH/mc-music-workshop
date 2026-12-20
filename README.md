# MC音乐工坊

把 MIDI 转成《我的世界》命令方块音乐的安卓原生 App（Kotlin + Compose Material 3）。

- 双语法导出：网易版旧语法 `execute @a ~~~ playsound note.<音色> @a ~~~ <音量> <音调>`（真机实测）；国际版基岩语法 `execute as @a at @s run playsound note.<音色> @s ~ ~ ~ <音量> <音调>`
- 导出格式：国际版 .mcworld（命令方块塔预生成在出生点旁，按按钮即播）/ 网易版平坦地图 zip / .mcstructure / 注入解密存档副本
- 结构名默认 `mystructure:音乐`，紧凑满铺蛇形布局默认、螺旋可选
- 重复叠音自动合并（音量 √ 条数补偿，封顶 1）
- 曲库（导入记录+最近导出，本地持久化）、批量导入、移调、变速、轨道音量、试听拖动进度
- 试听音色：内置 CC0 采样（VCSL / VSCO2 CE，出处见 `app/src/main/assets/samples/SAMPLES.md`）；可导入自己的音色包（zip 或 harp.ogg/bass.ogg/guitar.ogg/bell.ogg/flute.ogg/bd.ogg/snare.ogg/hat.ogg 自动映射）。不含 Mojang 原版采样

聊天内交付 debug 包，不发正式版。
