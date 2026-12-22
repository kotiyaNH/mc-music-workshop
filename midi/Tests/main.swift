// 引擎纯逻辑自测（不进 App 包）：
//   swiftc -o /tmp/engine-test midi/App/MIDIFile.swift midi/Tests/main.swift && /tmp/engine-test
import Foundation
// 构造 format1: 指挥轨 tempo 500000, 音轨 ch0 program5 音符60@0-480,64@480-960; ch9 鼓36@0-120
func vlq(_ v:Int)->[UInt8]{ParsedMIDI.vlq(v)}
func track(_ ev:[(Int,[UInt8])])->[UInt8]{var b:[UInt8]=[];var last=0;for e in ev{b+=vlq(e.0-last);b+=e.1;last=e.0};b+=vlq(0)+[0xFF,0x2F,0];return Array("MTrk".utf8)+ParsedMIDI.u32Bytes(b.count)+b}
var data:[UInt8]=Array("MThd".utf8)+ParsedMIDI.u32Bytes(6)+ParsedMIDI.u16Bytes(1)+ParsedMIDI.u16Bytes(2)+ParsedMIDI.u16Bytes(480)
data+=track([(0,[0xFF,0x51,3,0x07,0xA1,0x20]),(960,[0xFF,0x51,3,0x03,0xD0,0x90])])
data+=track([(0,[0xC0,5]),(0,[0x90,60,100]),(0,[0x99,36,110]),(120,[0x89,36,0]),(480,[0x80,60,0]),(480,[0x90,64,90]),(960,[0x80,64,0])])
let p=try! ParsedMIDI.parse(Data(data))
print("duration",p.duration,"notes",p.notes.count,"channels",p.channels.map{$0.channel})
assert(p.notes.count==3); assert(abs(p.duration-1.0)<0.01)
assert(abs(p.seconds(atTick:480)-0.5)<0.001)
assert(p.tick(atSeconds:0.5)==480)
let sliced=p.renderData(RenderOptions(mutedChannels:[9],transpose:2,startTick:480))
let p2=try! ParsedMIDI.parse(sliced)
print("sliced notes",p2.notes.map{($0.pitch,$0.channel,$0.start)})
assert(p2.notes.allSatisfy{$0.channel != 9})
assert(p2.notes.contains{$0.pitch==66})
let full=p.renderData(RenderOptions(channelVolumes:[0:0.5],masterVolume:0.5))
assert(full.count>50)
// 尾部空白封顶: 末事件在 10s 但末音 1s 结束 -> duration 约 1.5
var tail:[UInt8]=Array("MThd".utf8)+ParsedMIDI.u32Bytes(6)+ParsedMIDI.u16Bytes(0)+ParsedMIDI.u16Bytes(1)+ParsedMIDI.u16Bytes(480)
tail+=track([(0,[0x90,60,100]),(960,[0x80,60,0]),(9600,[0xB0,7,100])])
let p3=try! ParsedMIDI.parse(Data(tail))
print("tail duration",p3.duration)
assert(p3.duration < 2.0)
// 长曲模拟: 10 分钟密集和弦 (每 0.25s 一组 8 音, 480ppq/120bpm => 240tick)
var longEv:[(Int,[UInt8])]=[(0,[0xC0,0])]
for step in 0..<2400 {
    let t=step*240
    for k in 0..<8 {
        longEv.append((t,[0x90,UInt8(48+k*2),100]))
        longEv.append((t+200,[0x80,UInt8(48+k*2),0]))
    }
}
longEv.sort{$0.0<$1.0}
var longData:[UInt8]=Array("MThd".utf8)+ParsedMIDI.u32Bytes(6)+ParsedMIDI.u16Bytes(0)+ParsedMIDI.u16Bytes(1)+ParsedMIDI.u16Bytes(480)
longData+=track(longEv)
let lp=try! ParsedMIDI.parse(Data(longData))
print("long notes",lp.notes.count,"duration",lp.duration)
assert(lp.notes.count==19200)
assert(abs(lp.duration-600.2)<1)
// 后段切片 (9 分钟处) 渲染后音符数约 1 分钟量, 不残留前段
let late=try! ParsedMIDI.parse(lp.renderData(RenderOptions(startTick:lp.tick(atSeconds:540))))
print("late slice notes",late.notes.count)
assert(late.notes.count>1500 && late.notes.count<2200)
// 调度堆积模拟: 15ms tick + 偶发 300ms 卡顿, 过期>0.25s 跳过后单 tick 补播上限
var idx=0; var maxBurst=0; var skipped=0; var now=0.0
while now<600 {
    now += (Int(now*1000)%17000<15) ? 0.315 : 0.015
    var burst=0
    while idx<lp.notes.count && lp.notes[idx].start<=now {
        if lp.notes[idx].start < now-0.25 { skipped+=1 } else { burst+=1 }
        idx+=1
    }
    maxBurst=max(maxBurst,burst)
}
print("maxBurst",maxBurst,"skippedStale",skipped)
assert(maxBurst<=64)
// 波形缓存预算模型: 24MB 内最长 buffer 条数
let worstBufferBytes=Int(2.4*48000)*4
assert(24*1024*1024/worstBufferBytes>=48)
print("ALL PASS")
