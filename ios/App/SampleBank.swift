import Foundation
import AVFoundation

/// 单个乐器采样：单声道 PCM（-1..1），baseMidi = 采样原始音高。
struct PcmSample {
    var samples: [Float]
    var sampleRate: Int
    var baseMidi: Int
}

/// 试听音色库：内置 CC0 采样（App/Resources/samples/ 下 wav，VCSL/VSCO2 CE，
/// 出处见 samples/SAMPLES.md），或用户导入的音色包
/// （zip 或多个 wav/mp3，文件名 harp.wav/bass.wav/... 自动映射乐器，
/// 存应用支持目录 soundpack/，选择持久化在 UserDefaults）。
/// 不含任何 Mojang 原版采样。移植自安卓 engine/SampleBank.kt。
/// 注：iOS 系统不支持 ogg vorbis 解码，ogg 文件会被存入但加载时跳过回退内置。
enum SampleBank {

    /// 内置采样实测基频对应 MIDI（与 SAMPLES.md / 安卓一致）。
    private static let builtinBaseMidi: [String: Int] = [
        "harp": 65, "bass": 42, "guitar": 66, "bell": 79,
        "flute": 69, "bd": 0, "snare": 0, "hat": 0,
    ]

    static let instrumentIds = ["harp", "bass", "guitar", "bell", "flute", "bd", "snare", "hat"]

    private static let keyPack = "sound_pack" // "builtin" 或 "custom"

    static func selectedPack() -> String {
        UserDefaults.standard.string(forKey: keyPack) ?? "builtin"
    }

    static func selectPack(_ pack: String) {
        UserDefaults.standard.set(pack, forKey: keyPack)
    }

    static func customDir() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("soundpack", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    static func hasCustomPack() -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: customDir(), includingPropertiesForKeys: nil
        )) ?? []
        return !files.isEmpty
    }

    /// 导入音色包：单个 zip（内含 harp.wav 等）或多个 wav/mp3/ogg 文件。
    /// 返回成功映射的乐器 id 列表。文件原样存入 soundpack/<id>.<ext>。
    static func importPack(files: [(String, Data)]) -> [String] {
        let dir = customDir()
        var mapped: [String] = []
        func accept(rawName: String, bytes: Data) {
            let last = rawName.split(separator: "/").last.map(String.init) ?? rawName
            let base = (last as NSString).deletingPathExtension.lowercased()
            let ext = (last as NSString).pathExtension.lowercased()
            guard instrumentIds.contains(base),
                  ["ogg", "wav", "mp3"].contains(ext) else { return }
            // 同乐器旧文件先删，避免 ogg/wav 并存歧义
            let existing = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil
            )) ?? []
            for file in existing
            where file.deletingPathExtension().lastPathComponent == base {
                try? FileManager.default.removeItem(at: file)
            }
            try? bytes.write(to: dir.appendingPathComponent("\(base).\(ext)"))
            if !mapped.contains(base) { mapped.append(base) }
        }
        for (name, bytes) in files {
            if name.lowercased().hasSuffix(".zip") {
                if let entries = try? ZipArchive.read(bytes) {
                    for entry in entries {
                        accept(rawName: entry.name, bytes: entry.data)
                    }
                }
            } else {
                accept(rawName: name, bytes: bytes)
            }
        }
        if !mapped.isEmpty { selectPack("custom") }
        return mapped
    }

    /// 加载当前选择的音色库（后台线程调用）；缺失的乐器回退内置，再缺失走合成。
    static func load() -> [String: PcmSample] {
        var result: [String: PcmSample] = [:]
        // 内置 CC0 先垫底（资源可能平铺在 bundle 根或 samples/ 子目录）
        for id in instrumentIds {
            let url = Bundle.main.url(forResource: id, withExtension: "wav",
                                      subdirectory: "samples")
                ?? Bundle.main.url(forResource: id, withExtension: "wav")
            let bytes = url.flatMap { try? Data(contentsOf: $0) }
                ?? EmbeddedResources.data(id + ".wav")
            guard let bytes = bytes else { continue }
            if let sample = decodeWav(bytes, baseMidi: builtinBaseMidi[id] ?? 0) {
                result[id] = sample
            }
        }
        if selectedPack() == "custom" {
            let dir = customDir()
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil
            )) ?? []
            for id in instrumentIds {
                guard let file = files.first(where: {
                    $0.deletingPathExtension().lastPathComponent == id
                }) else { continue }
                let ext = file.pathExtension.lowercased()
                let sample: PcmSample?
                if ext == "wav" {
                    sample = (try? Data(contentsOf: file)).flatMap {
                        decodeWav($0, baseMidi: defaultBaseMidi(id))
                    }
                } else {
                    sample = decodeCompressed(file: file, baseMidi: defaultBaseMidi(id))
                }
                if let sample = sample { result[id] = sample }
            }
        }
        return result
    }

    /// 导入包采样默认基准：与音符盒 playsound pitch=1 的基准一致。
    private static func defaultBaseMidi(_ id: String) -> Int {
        switch id {
        case "harp": return Sound.harp.base
        case "bass": return Sound.bass.base
        case "guitar": return Sound.guitar.base
        case "flute": return Sound.flute.base
        case "bell": return Sound.bell.base
        default: return 0
        }
    }

    /// 解析 WAV（PCM 16/8/24/32bit、float32，任意声道取均值单声道）。
    static func decodeWav(_ data: Data, baseMidi: Int) -> PcmSample? {
        let bytes = [UInt8](data)
        guard bytes.count >= 44,
              String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF" else { return nil }
        func u16(_ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8)
        }
        func u32(_ off: Int) -> Int {
            Int(bytes[off]) | (Int(bytes[off + 1]) << 8) |
                (Int(bytes[off + 2]) << 16) | (Int(bytes[off + 3]) << 24)
        }
        var audioFormat = 1
        var channels = 1
        var sampleRate = 44100
        var bitsPerSample = 16
        var dataOffset = -1
        var dataLength = 0
        var pos = 12
        while pos + 8 <= bytes.count {
            let chunkId = String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self)
            let chunkSize = u32(pos + 4)
            if chunkId == "fmt " {
                audioFormat = u16(pos + 8)
                channels = max(u16(pos + 10), 1)
                sampleRate = u32(pos + 12)
                bitsPerSample = u16(pos + 22)
            } else if chunkId == "data" {
                dataOffset = pos + 8
                dataLength = min(chunkSize, bytes.count - dataOffset)
            }
            if chunkSize < 0 { break }
            pos += 8 + chunkSize + (chunkSize % 2)
        }
        guard dataOffset >= 0 else { return nil }
        let bytesPerSample = max(bitsPerSample / 8, 1)
        let frameSize = bytesPerSample * channels
        let frames = dataLength / frameSize
        guard frames > 0 else { return nil }
        var out = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for ch in 0..<channels {
                let at = dataOffset + frame * frameSize + ch * bytesPerSample
                if audioFormat == 3 && bitsPerSample == 32 {
                    let bits = UInt32(u32(at))
                    sum += Float(bitPattern: bits)
                } else if bitsPerSample == 16 {
                    sum += Float(Int16(bitPattern: UInt16(u16(at)))) / 32768
                } else if bitsPerSample == 8 {
                    sum += (Float(bytes[at]) - 128) / 128
                } else if bitsPerSample == 24 {
                    var v = Int32(bytes[at]) | (Int32(bytes[at + 1]) << 8) |
                        (Int32(Int8(bitPattern: bytes[at + 2])) << 16)
                    if v > 0x7FFFFF { v -= 0x1000000 }
                    sum += Float(v) / 8388608
                } else if bitsPerSample == 32 {
                    sum += Float(Int32(bitPattern: UInt32(u32(at)))) / 2147483648
                }
            }
            out[frame] = sum / Float(channels)
        }
        return PcmSample(samples: out, sampleRate: sampleRate, baseMidi: baseMidi)
    }

    /// mp3/m4a 等压缩音频解码为 PCM（AVAudioFile，后台线程调用）；ogg 不支持返回 nil。
    private static func decodeCompressed(file: URL, baseMidi: Int) -> PcmSample? {
        guard let audioFile = try? AVAudioFile(forReading: file) else { return nil }
        let format = audioFile.processingFormat
        let frameCount = AVAudioFrameCount(audioFile.length)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else { return nil }
        do {
            try audioFile.read(into: buffer)
        } catch {
            return nil
        }
        guard let channelData = buffer.floatChannelData else { return nil }
        let channels = Int(format.channelCount)
        let frames = Int(buffer.frameLength)
        guard frames > 0, channels > 0 else { return nil }
        var out = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for ch in 0..<channels {
                sum += channelData[ch][frame]
            }
            out[frame] = sum / Float(channels)
        }
        // 截断到 3 秒，避免长采样拖慢试听（与安卓一致）
        let sampleRate = Int(format.sampleRate)
        let maxFrames = sampleRate * 3
        if out.count > maxFrames { out = Array(out[0..<maxFrames]) }
        return PcmSample(samples: out, sampleRate: sampleRate, baseMidi: baseMidi)
    }
}
