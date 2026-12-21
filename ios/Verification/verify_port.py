#!/usr/bin/env python3
"""MC音乐工坊 iOS 移植静态校验：
1. Swift 文件括号配平（忽略字符串/注释粗略处理）与 import 检查
2. Info.plist / Contents.json 解析
3. 引擎关键常量/公式与安卓源码 grep 对照
4. level.dat / wav 本体与 .b64 一致、与安卓 assets 哈希一致
5. pbxproj 引用的文件都存在；project.yml 关键字段
用法: python3 Verification/verify_port.py （在 ios/ 目录下）
"""
import base64
import hashlib
import json
import pathlib
import plistlib
import re
import sys

IOS = pathlib.Path(__file__).resolve().parent.parent
ANDROID = IOS.parent
failures = []
notes = []


def check(cond, msg):
    if cond:
        notes.append("OK  " + msg)
    else:
        failures.append("FAIL " + msg)


def strip_swift(src):
    # 去掉字符串字面量与注释，避免括号误判（粗略版）
    src = re.sub(r'"""(?:.|\n)*?"""', '""', src)
    src = re.sub(r'"(?:\\.|[^"\\])*"', '""', src)
    src = re.sub(r"//[^\n]*", "", src)
    src = re.sub(r"/\*(?:.|\n)*?\*/", "", src)
    return src


swift_files = sorted((IOS / "App").glob("*.swift"))
check(len(swift_files) == 12, f"Swift 文件数 = {len(swift_files)}（期望 12，含 EmbeddedResources）")
for f in swift_files:
    src = f.read_text(encoding="utf-8")
    stripped = strip_swift(src)
    for open_c, close_c in [("{", "}"), ("(", ")"), ("[", "]")]:
        check(stripped.count(open_c) == stripped.count(close_c),
              f"{f.name} {open_c}{close_c} 配平 "
              f"({stripped.count(open_c)}/{stripped.count(close_c)})")
    check("import " in src, f"{f.name} 有 import")
    check("TODO" not in src and "FIXME" not in src, f"{f.name} 无 TODO/FIXME")

# plist / json
plist = plistlib.loads((IOS / "App/Info.plist").read_bytes())
check(plist["CFBundleDisplayName"] == "MC音乐工坊", "Info.plist 显示名")
doc_types = plist["CFBundleDocumentTypes"][0]["LSItemContentTypes"]
check("public.midi-audio" in doc_types, "Info.plist MIDI 文档类型")
for rel in ["App/Assets.xcassets/Contents.json",
            "App/Assets.xcassets/AppIcon.appiconset/Contents.json"]:
    json.loads((IOS / rel).read_text())
    check(True, f"{rel} JSON 可解析")

# 关键常量对照（安卓 -> iOS）
pairs = [
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/MidiEngine.kt",
     'HARP("harp", 66', "App/MidiEngine.swift", "case .harp: return 66"),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/MidiEngine.kt",
     'BELL("bell", 90', "App/MidiEngine.swift", "case .bell: return 90"),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/MusicExporter.kt",
     "execute @a ~ ~1.62 ~ playsound note.",
     "App/MusicExporter.swift", "execute @a ~ ~1.62 ~ playsound note."),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/MusicExporter.kt",
     "execute as @a at @s positioned ~ ~1.62 ~ run playsound ",
     "App/MusicExporter.swift", "execute as @a at @s positioned ~ ~1.62 ~ run playsound "),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/MusicExporter.kt",
     "17959425", "App/MusicExporter.swift", "17959425"),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/LevelDb.kt",
     "0xdb4775248b80fb57", "App/LevelDb.swift", "0xDB4775248B80FB57"),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/SampleBank.kt",
     '"harp" to 65', "App/SampleBank.swift", '"harp": 65'),
    ("app/src/main/java/ci/kz/kotiya/mcmusic/engine/SampleBank.kt",
     '"bell" to 79', "App/SampleBank.swift", '"bell": 79'),
]
for a_rel, a_needle, i_rel, i_needle in pairs:
    a_src = (ANDROID / a_rel).read_text(encoding="utf-8")
    i_src = (IOS / i_rel).read_text(encoding="utf-8")
    check(a_needle in a_src and i_needle in i_src,
          f"常量对照 {a_needle!r} <-> {i_needle!r}")

# 二进制本体 / b64 / 安卓源哈希
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

binaries = [("App/Resources/level.dat",
             "app/src/main/assets/level.dat")]
for wav in ["harp", "bass", "guitar", "bell", "flute", "bd", "snare", "hat"]:
    binaries.append((f"App/Resources/samples/{wav}.wav",
                     f"app/src/main/assets/samples/{wav}.wav"))
for i_rel, a_rel in binaries:
    i_path = IOS / i_rel
    check(i_path.exists(), f"{i_rel} 本体存在")
    check(sha(i_path) == sha(ANDROID / a_rel), f"{i_rel} 与安卓源哈希一致")
    b64_path = pathlib.Path(str(i_path) + ".b64")
    check(b64_path.exists(), f"{i_rel}.b64 存在")
    decoded = base64.b64decode(b64_path.read_text())
    check(decoded == i_path.read_bytes(), f"{i_rel}.b64 解码与本体一致")

# 图标
icon = IOS / "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
check(icon.exists() and icon.stat().st_size > 1000, "AppIcon.png 存在")
try:
    from PIL import Image
    img = Image.open(icon)
    check(img.size == (1024, 1024), f"AppIcon 尺寸 {img.size}")
except ImportError:
    notes.append("SKIP PIL 不可用，未验图标尺寸")

# pbxproj 引用文件存在
pbx = (IOS / "McMusicWorkshop.xcodeproj/project.pbxproj").read_text()
for m in re.finditer(r"path = (App/[^;]+);", pbx):
    check((IOS / m.group(1)).exists(), f"pbxproj 引用存在 {m.group(1)}")
check("ci.kz.kotiya.mcmusic" in pbx, "pbxproj 包名")
check("MARKETING_VERSION = 2.0.4" in pbx, "pbxproj 版本 2.0.4")
check("IPHONEOS_DEPLOYMENT_TARGET = 26.0" in pbx, "pbxproj 最低 iOS 26")
check("SWIFT_VERSION = 5.0" in pbx, "pbxproj SWIFT_VERSION 5.0")

yml = (IOS / "project.yml").read_text()
for needle in ["ci.kz.kotiya.mcmusic", 'MARKETING_VERSION: "2.0.4"',
               'IPHONEOS_DEPLOYMENT_TARGET: "26.0"', 'SWIFT_VERSION: "5.0"',
               "public.midi-audio"]:
    check(needle in yml, f"project.yml 含 {needle}")

wf = (ANDROID / ".github/workflows/build-ios.yml").read_text()
for needle in ["macos-latest", "Xcode_26", "base64 -D", "xcodegen generate",
               "CODE_SIGNING_ALLOWED=NO", "upload-artifact"]:
    check(needle in wf, f"工作流含 {needle}")

print("\n".join(notes))
if failures:
    print("\n".join(failures))
    print(f"\n{len(failures)} 项失败")
    sys.exit(1)
print(f"\n全部 {len(notes)} 项校验通过")
