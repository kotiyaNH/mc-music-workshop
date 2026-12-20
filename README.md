# MC音乐工坊

把 MIDI 转成网易版《我的世界》命令方块音乐的安卓原生 App（Kotlin + Compose Material 3）。

- 旧语法 `execute @a ~~~ playsound note.<音色> @a ~~~ <音量> <音调>`（网易版实测）
- 结构名默认 `mystructure:音乐`，紧凑满铺蛇形布局默认、螺旋可选
- 重复叠音自动合并（音量 √ 条数补偿，封顶 1）
- 导出：平坦地图 zip / .mcstructure / 注入解密存档副本

私有项目，聊天内交付 debug 包，不发正式版。
