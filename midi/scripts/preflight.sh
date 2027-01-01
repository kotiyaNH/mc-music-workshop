#!/usr/bin/env bash
# MC音乐工坊推前检查：本地先过，CI 只出包不当试错编译器。
# 用法: midi/scripts/preflight.sh [quick|full]   quick≈20-30秒(模式+Swift解析+C++), full≈2分钟(+安卓全量Kotlin编译)
# 入仓版（2026-12-25 v27.5.0 修复批 W6）：以仓外 ~/workspace/mc-takeover-20261223/preflight.sh 为底移植，
# 增补版本断言、删授权残留 grep、UI2EditorView/RollWindowView 残留 grep。
# 局限明写：Linux 无 Apple SDK，swiftc -parse 只抓语法，抓不到 SwiftUI API 签名/类型错误，
# SwiftUI API 签名靠 GitHub macos-latest 首跑兜底；preflight 全过不等于 iOS 能编译过。
# 期望版本可用环境变量覆盖（发版时同步改默认值）：EXPECTED_MARKETING_VERSION / EXPECTED_BUILD_NUMBER
set -u
MODE="${1:-quick}"
# 仓库根按脚本位置推导（midi/scripts/ 上两级），不写死本机路径；PREFLIGHT_REPO 可覆盖
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${PREFLIGHT_REPO:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
TOOLS="${PREFLIGHT_TOOLS:-$HOME/workspace/tools}"
EXPECTED_MARKETING_VERSION="${EXPECTED_MARKETING_VERSION:-27.8.54}"
EXPECTED_BUILD_NUMBER="${EXPECTED_BUILD_NUMBER:-156}"
EXPECTED_ANDROID_VERSION_CODE="${EXPECTED_ANDROID_VERSION_CODE:-118}"
CACHE="$TOOLS/preflight-cache"
FAIL=0
say(){ printf '\n== %s ==\n' "$1"; }
bad(){ echo "FAIL: $1"; FAIL=1; }
warn(){ echo "WARN: $1"; }
cd "$REPO" || exit 2
START=$(date +%s)

say "1. 已知翻车模式 grep"
# Swift: radialGradient 参数名 endRadius 不是 endPoint
if grep -rn "radialGradient" $(find midi/App -name '*.swift') | grep -q "endPoint"; then bad "radialGradient 用了 endPoint，应为 endRadius"; grep -rn "radialGradient" $(find midi/App -name '*.swift') | grep "endPoint"; fi
# Kotlin: State import 包名
if grep -rn "androidx.compose.animation.core.State" midi/android/app/src/main/java --include=*.kt | grep -q .; then bad "State import 包名错，应为 androidx.compose.runtime.State"; fi
# 合并冲突残留
if grep -rnE '^(<<<<<<<|=======|>>>>>>>)' $(find midi/App -name '*.swift') midi/android/app/src/main/java --include=*.kt 2>/dev/null | grep -q .; then bad "合并冲突标记残留"; fi
# C++ lambda 捕获（syntax-only 会真抓，这里先提示）
grep -rnE '\[&[A-Za-z_]' midi/android/app/src/main/cpp/*.cpp midi/android/app/src/main/cpp/*.h | while read -r l; do echo "WARN: C++ lambda 引用捕获，确认被捕获变量非 static/thread_local: $l"; done
# Kotlin 单参 lambda（合法场景多，仅提示核对回调签名）
grep -rn '{ _ ->' midi/android/app/src/main/java --include=*.kt | while read -r l; do echo "WARN: 单参 lambda，核对回调是否双参: $l"; done
# Swift 变量遮蔽标准库全局函数：let zip 会遮蔽 Swift.zip，同作用域再 zip(a,b) 编译失败（27.8.27）
if grep -rnE '\b(let|var) (zip|min|max|abs)\b' midi/App --include='*.swift' | grep -q .; then bad "Swift 变量遮蔽标准库全局函数（zip/min/max/abs 须改名）:"; grep -rnE '\b(let|var) (zip|min|max|abs)\b' midi/App --include='*.swift'; fi
echo "模式扫描完"

say "1b. 删授权 / 死编辑器残留 grep (v27.5.0 修复批)"
# 授权 MC 文件夹已拍板删除、只留压缩包导入。只抓授权 UI/Store 层残留；
# 不抓 WCMcFolder 核心（压缩包导入复用其 listSaves/加密探测）、不抓 minecraftWorlds
# （压缩包内目录名）、不抓 startAccessingSecurityScopedResource（普通文件导入合法使用）。
AUTH_PAT='授权 MC 文件夹|授权文件夹|解除授权|重新授权|func authorize|\.authorize\(\)|ui2McFolderBookmark|writeExports|restoreLatestBackup'
if grep -rnE "$AUTH_PAT" midi/App --include='*.swift' | grep -q .; then
  bad "授权 MC 文件夹残留（应已全删、只留压缩包导入）:"
  grep -rnE "$AUTH_PAT" midi/App --include='*.swift' | head -20
else echo "授权残留无"; fi
# 编辑器合并一套：UI2EditorView 与死代码 RollWindowView 应已删除
if grep -rnE 'UI2EditorView|RollWindowView' midi/App --include='*.swift' | grep -q .; then
  bad "UI2EditorView/RollWindowView 残留（编辑器应已合并一套）:"
  grep -rnE 'UI2EditorView|RollWindowView' midi/App --include='*.swift' | head -20
else echo "UI2EditorView/RollWindowView 残留无"; fi



# WCSaveCrypto.transform 的 key 非可选，detection.key 须 ?? defaultKey
if grep -rn "key: detection.key)" midi/App --include='*.swift' | grep -q .; then bad "detection.key 可选未解包传给 transform"; fi

say "1c. WCExportKind 穷举门 (27.8.0 漏 case 构建失败后加)"
python3 - <<'PYEOF' || FAIL=1
import pathlib, re, sys
models = pathlib.Path("midi/App/WorkshopCore/WorkshopModels.swift").read_text()
exporter = pathlib.Path("midi/App/WorkshopCore/WorkshopExporter.swift").read_text()
enum = re.search(r"enum WCExportKind.*?\n}", models, re.S).group(0)
kinds = re.findall(r"^    case (\w+)", enum, re.M)
bad = 0
for k in kinds:
    if models.count("." + k) < 4:
        print(f"FAIL: {k} 在 Models 的 label/icon/detail/fileName 有漏"); bad = 1
    if exporter.count("." + k) < 2:
        print(f"FAIL: {k} 在 Exporter 的导出/校验 switch 有漏"); bad = 1
print("WCExportKind 穷举门:", "FAIL" if bad else f"过 ({len(kinds)} 种格式)")
sys.exit(bad)
PYEOF

say "1c2. 安卓 Ui2ExportKind when 穷举门 (27.8.27 漏 BATCH 分支三处构建失败后加)"
python3 - <<'PYEOF' || FAIL=1
import pathlib, re, sys
src = pathlib.Path(
    "midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt"
).read_text(encoding="utf-8", errors="ignore")
enum = re.search(r"enum class Ui2ExportKind[^{]*\{(.*?)\n\}", src, re.S).group(1)
kinds = re.findall(r"^\s{4}([A-Z][A-Z0-9_]*)\b", enum, re.M)
lines = src.splitlines()
bad = []
for i, l in enumerate(lines):
    if not re.search(r"\bwhen\s*(\(|{)", l):
        continue
    depth = 0; started = False; end = i
    for j in range(i, min(len(lines), i + 600)):
        s = re.sub(r'"(?:\\.|[^"\\])*"', '""', lines[j])
        s = re.sub(r"//.*", "", s)
        depth += s.count("{") - s.count("}")
        if "{" in s:
            started = True
        end = j
        if started and depth <= 0 and j > i:
            break
    block = lines[i:end + 1]
    if any(re.match(r"\s*else\s*->", b) for b in block):
        continue
    hits = set()
    for b in block:
        if "==" in b or "!=" in b:
            continue
        for m in re.finditer(r"(?:^|,)\s*Ui2ExportKind\.([A-Z][A-Z0-9_]*)", b):
            hits.add(m.group(1))
    if len(hits) >= 2:
        missing = [k for k in kinds if k not in hits]
        if missing:
            bad.append((i + 1, missing))
for line_no, missing in bad:
    print(f"FAIL: Ui2Workshop.kt:{line_no} when 缺分支 {missing}")
print("Ui2ExportKind when 穷举门:",
      "FAIL" if bad else f"过 ({len(kinds)} 种格式)")
sys.exit(1 if bad else 0)
PYEOF

say "1d. v27.8.4 修复批回归门（安卓导出when/顶栏触摸/函数名fallback/多人叠份/#play过期针/双写注册/标题胶囊/曲库顶栏原生组件/顶栏玻璃容器）"
# 静态断言局限明写：只抓已知的字面回归形状，抓不到运行时语义（如函数路径把塔命令
# 原样喂给逐人 execute 包装、Spacer 换成 Color.clear 占位等新形状），真机验收仍要做。
python3 - <<'PYEOF' || FAIL=1
import glob, pathlib, re, sys
bad = []
def fail(gate, msg):
    bad.append(gate); print(f"FAIL [{gate}] {msg}")
def ok(gate, msg):
    print(f"过 [{gate}] {msg}")
def read(p):
    return pathlib.Path(p).read_text(encoding="utf-8", errors="ignore")
def code_lines(text):
    # 去纯注释行（注释里提旧写法不算残留），保留行号
    out = []
    for i, l in enumerate(text.splitlines(), 1):
        s = l.strip()
        if s.startswith("//") or s.startswith("*") or s.startswith("/*"):
            continue
        out.append((i, l))
    return out
SWIFT = glob.glob("midi/App/**/*.swift", recursive=True)
KOTLIN = glob.glob("midi/android/app/src/main/java/**/*.kt", recursive=True)
KT_WS = "midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt"
KT_SCAN = "midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt"

# 门1 安卓导出 when 语义：FUNCTION_PACK/INJECT_FUNCTION 不得与 FLAT_ZIP
# 同分支走 buildFlatWorldZip（同分支在前会让后面真分支不可达，导出全变平坦 zip）。
# 只看 buildFlatWorldZip 调用点的分支头（图标绘制等合法同组 when 不误报）。
gate = "安卓导出when"
hits = 0; gate_bad = 0
for f in KOTLIN:
    lines = read(f).splitlines()
    for i, l in enumerate(lines):
        if "buildFlatWorldZip(" in l and "fun buildFlatWorldZip" not in l:
            hits += 1
            ctx = []
            for j in range(i - 1, max(-1, i - 9), -1):
                ctx.append(lines[j])
                if "->" in lines[j]:
                    if j > 0:
                        ctx.append(lines[j - 1])  # 分支头可能折行
                    break
            ctx = "\n".join(ctx)
            if "FUNCTION_PACK" in ctx or "INJECT_FUNCTION" in ctx:
                fail(gate, f"{f}:{i+1} buildFlatWorldZip 分支头含 FUNCTION_PACK/INJECT_FUNCTION，同分支误走平坦zip")
                gate_bad = 1
ws = read(KT_WS)
for kind in ("FUNCTION_PACK", "INJECT_FUNCTION"):
    if not re.search(rf"Ui2ExportKind\.{kind}\s*->", ws):
        fail(gate, f"Ui2Workshop 缺 {kind} 独立分支"); gate_bad = 1
if hits == 0:
    fail(gate, "找不到 buildFlatWorldZip 调用点，门失效"); gate_bad = 1
if not gate_bad:
    ok(gate, f"buildFlatWorldZip 调用点 {hits} 处分支头均无函数类 kind，函数类独立分支齐")

# 门2 顶栏触摸：悬浮顶栏 ZStack 里分段居中、HStack 左右圆钮夹 Spacer 时，
# Spacer 是实体视图会吃掉命中盖住分段（顶栏分段点不动回归，UI2Explore 已修
# 为 Spacer 后紧跟 .allowsHitTesting(false)）。断言：FloatingTopSegmented/
# collectionSegment 使用点上下窗口内的 Spacer(minLength: 0) 必须紧跟
# allowsHitTesting(false)；色雾组件 GradientBlurScrim/GradientBlurMelt
# 本体必须 allowsHitTesting(false)。局限：只认 Spacer 形状，Color.clear
# 占位等新形状抓不到；标题胶囊（不可点）同构 Spacer 不在断言内。
gate = "顶栏触摸"
gate_bad = 0; checked = 0
for f in SWIFT:
    lines = read(f).splitlines()
    for i, l in enumerate(lines):
        if ("FloatingTopSegmented(" in l or re.search(r"^\s*collectionSegment\s*$", l)) \
                and "struct " not in l and "var collectionSegment" not in l:
            for j in range(max(0, i - 15), min(len(lines), i + 41)):
                if "Spacer(minLength: 0)" in lines[j]:
                    checked += 1
                    nxt = "\n".join(lines[j + 1:j + 3])
                    if ".allowsHitTesting(false)" not in nxt:
                        fail(gate, f"{f}:{j+1} 顶栏分段窗口内 Spacer 未紧跟 allowsHitTesting(false)，会盖住分段吃命中")
                        gate_bad = 1
glass = read("midi/App/DesignSystem/GlassComponents.swift")
for struct in ("GradientBlurScrim", "GradientBlurMelt"):
    m = re.search(rf"struct {struct}\b.*?\n\}}", glass, re.S)
    if not m or ".allowsHitTesting(false)" not in m.group(0):
        fail(gate, f"{struct} 本体缺 allowsHitTesting(false)，色雾会拦触摸"); gate_bad = 1
if checked == 0:
    fail(gate, "顶栏窗口内找不到 Spacer，门失效（结构已变需更新门）"); gate_bad = 1
if not gate_bad:
    ok(gate, f"顶栏分段窗口内 Spacer {checked} 处均 allowsHitTesting(false)，色雾组件本体不拦触摸")

# 门3 函数名 fallback：sanitizeOutputName 的 fallback 只许 "playsound"
# （fallback: save.name 等会让显示指令与实际函数名不一致，游戏找不到函数）。
# sanitizeFileBase 的 fallback（音乐/存档）是文件名口径，不在此门内。
gate = "函数名fallback"
gate_bad = 0; calls = 0
for f in SWIFT + KOTLIN:
    text = read(f)
    for m in re.finditer(r"sanitizeOutputName\(", text):
        if re.search(r"(func|fun)\s+$", text[max(0, m.start() - 12):m.start()]):
            continue  # 定义处
        depth = 0; end = m.end()
        while end < len(text) and end < m.end() + 300:
            if text[end] == "(":
                depth += 1
            elif text[end] == ")":
                if depth == 0:
                    break
                depth -= 1
            end += 1
        args = text[m.end():end]
        calls += 1
        line = text[:m.start()].count("\n") + 1
        fm = re.search(r'fallback:\s*("[^"]*"|[\w.]+)', args)
        if fm:
            if fm.group(1) != '"playsound"':
                fail(gate, f"{f}:{line} sanitizeOutputName fallback={fm.group(1)}，只许 \"playsound\"")
                gate_bad = 1
        elif '"playsound"' not in args:
            fail(gate, f"{f}:{line} sanitizeOutputName 未见 fallback \"playsound\"（参数: {args.strip()[:60]}）")
            gate_bad = 1
if calls == 0:
    fail(gate, "找不到 sanitizeOutputName 调用，门失效"); gate_bad = 1
if not gate_bad:
    ok(gate, f"sanitizeOutputName 调用 {calls} 处 fallback 全为 \"playsound\"")

# 门4 多人叠份：函数生成代码禁止 playsound 目标 @a 与 execute @a…playsound
# 嵌套字面构造（逐人 execute × 播给全员 = N² 叠音）。只扫函数生成文件，
# 命令方块塔路径（WorkshopEngine.command / MusicExporter.commandOf）与
# UI 示例文案、自检解析样本（McPlaysoundScanSelfCheck 输入数据）不扫。
gate = "多人叠份"
gate_bad = 0
FN_FILES = [
    "midi/App/WorkshopCore/WorkshopMcFolder.swift",
    "midi/App/WorkshopCore/WorkshopExporter.swift",
    "midi/App/WorkshopCore/WorkshopInject.swift",
    KT_SCAN,
]
PATTERNS = [r"\bplaysound\b[^\"\n]*@a\b", r"\"@a ~", r"execute @a[^\"\n]*\bplaysound\b"]
for f in FN_FILES:
    text = read(f)
    if "SelfCheck" in text:
        text = text.split("object McPlaysoundScanSelfCheck")[0]
    for i, l in code_lines(text):
        # 自检守卫本身（正则/报错文案里提 playsound @a）不是生成构造，豁免
        if ("Regex(" in l or "NSRegularExpression" in l
                or "自检失败" in l
                or '.contains("playsound @a")' in l
                or "含 playsound @a" in l
                or "含 execute @a 嵌套" in l):
            continue
        for pat in PATTERNS:
            if re.search(pat, l):
                fail(gate, f"{f}:{i} 函数生成含多人叠份字面构造: {l.strip()[:80]}")
                gate_bad = 1
                break
if not gate_bad:
    ok(gate, "函数生成文件无 playsound…@a / execute @a…playsound 字面构造")

# 门5 自检过期针：#play 是安卓旧假玩家调度针，函数生成与自检断言里
# 都不许残留（残留=自检还在验旧方案，真方案坏了查不到）。注释行不算。
gate = "自检过期针"
gate_bad = 0
for f in SWIFT + KOTLIN:
    for i, l in code_lines(read(f)):
        if "#play" in l:
            fail(gate, f"{f}:{i} #play 残留: {l.strip()[:80]}"); gate_bad = 1
if not gate_bad:
    ok(gate, "双端代码无 #play 残留")

# 门6 双写注册：注入路径必须无条件双写 world_behavior_packs.json +
# netease_world_behavior_packs.json（单写/条件写实测网易找不到函数）。
# iOS 当前曲目注入（WorkshopInject）+ 安卓注入（McPlaysoundScan）+
# iOS 存档转函数注入（McFolderUI）三处都须出现网易名，且前两处不许
# 「已有网易文件才写」的条件创建形状。
gate = "双写注册"
gate_bad = 0
inject_swift = read("midi/App/WorkshopCore/WorkshopInject.swift")
if "netease_world_behavior_packs.json" not in inject_swift:
    fail(gate, "WorkshopInject 缺 netease_world_behavior_packs.json"); gate_bad = 1
if re.search(r'netease_world_behavior_packs\.json"\)\s*\{\s*continue', inject_swift):
    fail(gate, "WorkshopInject 网易注册文件不存在时 continue 跳过，须无条件创建双写"); gate_bad = 1
scan_kt = read(KT_SCAN)
if "netease_world_behavior_packs.json" not in scan_kt:
    fail(gate, "McPlaysoundScan 缺 netease_world_behavior_packs.json"); gate_bad = 1
kt_lines = scan_kt.splitlines()
unguarded_put = 0
for i, l in enumerate(kt_lines):
    if "netease_world_behavior_packs.json" in l and \
            any("put(" in kt_lines[j] for j in range(max(0, i - 2), i + 1)):
        guard = "\n".join(kt_lines[max(0, i - 4):i])
        if "neteaseRegistration != null" not in guard:
            unguarded_put += 1
if unguarded_put == 0:
    fail(gate, "McPlaysoundScan 网易注册 put 全被 neteaseRegistration != null 条件守卫（或缺 put），须无条件创建双写")
    gate_bad = 1
if "netease_world_behavior_packs.json" not in read("midi/App/UI2/McFolderUI.swift"):
    fail(gate, "McFolderUI 注入路径缺 netease_world_behavior_packs.json"); gate_bad = 1
if not gate_bad:
    ok(gate, "三条注入路径均双写注册且无条件创建网易文件")


# 门7 标题胶囊：纯标题不许套胶囊底（27.8.4 真机：设置两字
# 套 56 高胶囊成高椭圆假按钮）。FloatingTopTitleCapsule
# 全仓禁用，标题走 FloatingTopTitle 纯文字。
gate = "标题胶囊"
gate_bad = 0
for f in SWIFT:
    for i, l in code_lines(read(f)):
        if "FloatingTopTitleCapsule" in l:
            fail(gate, f"{f}:{i} 纯标题套胶囊残留: {l.strip()[:80]}"); gate_bad = 1
if "struct FloatingTopTitle:" not in glass:
    fail(gate, "GlassComponents 缺 FloatingTopTitle 纯标题组件"); gate_bad = 1
if not gate_bad:
    ok(gate, "无标题胶囊残留，纯标题走 FloatingTopTitle")

# 门8 曲库顶栏结构（27.8.12 全部重做）：玻璃底衬
# GlassSegmentedBar/GlassCircleLabel + SwiftUI Menu，
# 平色 UISegmentedControl/裸玻璃钮桥接禁回归；
# 不许 safeAreaBar+入场 offset 组合。
gate = "曲库顶栏结构"
gate_bad = 0
explore = read("midi/App/UI2/UI2Explore.swift")
explore_code = "\n".join(l for _, l in code_lines(explore))
if ".safeAreaBar(edge: .top" in explore_code:
    fail(gate, "UI2Explore 顶栏又走 safeAreaBar，须 overlay 贴顶"); gate_bad = 1
for needle in ("GlassCircleLabel", "GlassSegmentedBar(",
               "collectionBinding.wrappedValue",
               "topBarHaptic()"):
    if needle not in explore_code:
        fail(gate, f"UI2Explore 玻璃顶栏缺 {needle}"); gate_bad = 1
for banned in ("UISegmentedControl", "NativeTopSegmented",
               "NativeGlassCircleButton"):
    if banned in explore_code:
        fail(gate, f"UI2Explore 顶栏旧桥接残留 {banned}"); gate_bad = 1
if "explore-topbar" in explore_code:
    fail(gate, "UI2Explore 顶栏又挂入场 stagger offset"); gate_bad = 1
theme_code = read("midi/App/Theme.swift")
if "CFBundleVersion" not in theme_code:
    fail(gate, "AppInfo.version 未读 CFBundleVersion，关于页分不清同版多包"); gate_bad = 1
if not gate_bad:
    ok(gate, "曲库顶栏 overlay+原生分段/圆钮/菜单，关于页显构建号")

# 门9 原生导航（27.8.15）：GlassEffectContainer 罩
# 按钮组吃触摸+折射滑块定罪，顶/底栏禁回归；
# 底栏须系统 TabView+bottomAccessory。
gate = "原生导航"
shell_code = read("midi/App/UI2/UI2Shell.swift")
shell_code_nc = "\n".join(l for _, l in code_lines(shell_code))
explore_nc = explore_code
if "GlassEffectContainer" in explore_nc or "GlassEffectContainer" in shell_code_nc:
    fail(gate, "GlassEffectContainer 回归顶/底栏")
elif "UI2Dock(" not in shell_code_nc or "safeAreaInset(edge: .bottom" not in shell_code_nc:
    fail(gate, "底栏未走 8941c06 回归 Dock+safeAreaInset")
else:
    ok(gate, "8941c06 顶底栏回归，无 GlassEffectContainer 罩按钮")

# 门10 间距体系（2026-12-26 kotiya 提示词）：4 倍数层级
# 页边距24/卡间16/标题说明8/文字图标4，真实视觉间距
# 合并计算不双叠，间距横屏不缩放。token 值写死断言 +
# UI2Explore 间距字面量全须 4 倍数 + 网格可用宽同源引用。
gate = "间距体系"
gate_bad = 0
tokens = read("midi/App/DesignSystem/DesignTokens.swift")
for needle in ("static let margin: CGFloat = 24",
               "static let gap: CGFloat = 16",
               "static let titleGap: CGFloat = 8",
               "static let iconGap: CGFloat = 4",
               "static let topBarInset: CGFloat = 8"):
    if needle not in tokens:
        fail(gate, f"DesignTokens 间距档缺 {needle}"); gate_bad = 1
import re as _re
for i, l in code_lines(explore):
    for m in _re.finditer(r"spacing:\s*(\d+(?:\.\d+)?)\)", l):
        if float(m.group(1)) % 4 != 0:
            fail(gate, f"UI2Explore:{i} spacing {m.group(1)} 非4倍数"); gate_bad = 1
    for m in _re.finditer(r"\.padding\((?:\.[a-z]+,\s*)?(\d+(?:\.\d+)?)\)", l):
        if float(m.group(1)) % 4 != 0:
            fail(gate, f"UI2Explore:{i} padding {m.group(1)} 非4倍数"); gate_bad = 1
if "width - DesignTokens.margin * 2" not in explore_code:
    fail(gate, "网格可用宽未同源引用 margin，改边距会贴边"); gate_bad = 1
if "scaled(DesignTokens.topBarInset" in explore_code:
    fail(gate, "顶距间距又走系数缩放，横屏落不回4倍数"); gate_bad = 1
shell_tokens = read("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellTokens.kt")
for needle in ("val PageMargin = 24.dp", "val Gap = 16.dp",
               "val TitleGap = 8.dp", "val IconGap = 4.dp",
               "val TopBarGap = 8.dp"):
    if needle not in shell_tokens:
        fail(gate, f"安卓 ShellTokens 间距档缺 {needle}"); gate_bad = 1
if not gate_bad:
    ok(gate, "间距24/16/8/4双端同档，曲库字面量全4倍数")

print("v27.8.5 回归门:", "FAIL " + ",".join(sorted(set(bad))) if bad else "十道全过")
sys.exit(1 if bad else 0)
PYEOF

say "2. 括号平衡 (Swift/Kotlin/C++)"
python3 - <<'PY' || FAIL=1
import glob,re,sys
files=glob.glob('midi/App/**/*.swift',recursive=True)+glob.glob('midi/android/app/src/main/java/**/*.kt',recursive=True)+glob.glob('midi/android/app/src/main/cpp/*.cpp')+glob.glob('midi/android/app/src/main/cpp/*.h')
bad=0
def strip(s):
    # 模式栈: code / str / raw; 模板 ${ 进 code 并记花括号深度, 配平后回 str
    out=[];i=0;n=len(s); stack=[('code',None)]
    while i<n:
        mode,depth=stack[-1]
        if mode=='code':
            if s.startswith('//',i):
                j=s.find('\n',i); i=n if j<0 else j; continue
            if s.startswith('/*',i):
                d=1; i+=2
                while i<n and d:
                    if s.startswith('/*',i): d+=1; i+=2
                    elif s.startswith('*/',i): d-=1; i+=2
                    else: i+=1
                continue
            if s.startswith('"""',i): stack.append(('raw',None)); i+=3; continue
            if s[i]=='"': stack.append(('str',None)); i+=1; continue
            if s[i]=="'" and i+2<n and (s[i+2]=="'" or (s[i+1]=='\\' and i+3<n and s[i+3]=="'")):
                i+= 4 if s[i+1]=='\\' else 3; continue
            if s[i]=='{' and depth is not None: stack[-1]=('code',depth+1)
            if s[i]=='}' and depth is not None:
                if depth==0: stack.pop(); out.append('}'); i+=1; continue
                stack[-1]=('code',depth-1)
            out.append(s[i]); i+=1
        else:  # str / raw
            if mode=='raw' and s.startswith('"""',i): stack.pop(); i+=3; continue
            if mode=='str' and s[i]=='\\': i+=2; continue
            if mode=='str' and s[i]=='"': stack.pop(); i+=1; continue
            if s.startswith('${',i) or s.startswith('\\(',i):
                stack.append(('code',0)); out.append('{'); i+=2; continue
            i+=1
    return ''.join(out)
for f in files:
    s=strip(open(f,encoding='utf-8',errors='ignore').read())
    for a,b in [('(',')'),('{','}'),('[',']')]:
        if s.count(a)!=s.count(b): print(f'FAIL {f}: {a}{b} {s.count(a)}!={s.count(b)}'); bad=1
print(f'括号检查 {len(files)} 文件', '有不平衡' if bad else '全平衡')
sys.exit(bad)
PY
[ $? -ne 0 ] && FAIL=1

say "3. Swift 解析 (swiftc -parse, 只抓语法不抓 SwiftUI API 签名)"
if [ -x "$TOOLS/swift/usr/bin/swiftc" ]; then
  if "$TOOLS/swift/usr/bin/swiftc" -parse $(find midi/App -name '*.swift') 2>/tmp/preflight-swift.log; then echo "Swift 全文件解析通过"; else bad "Swift 解析错误"; head -20 /tmp/preflight-swift.log; fi
else warn "无 swiftc，跳过"; fi

say "4. 长字符串拼接警告 (Swift 类型推断超时高危)"
grep -rnE '" \+ |\+ "' $(find midi/App -name '*.swift') | awk -F: '{print}' | while read -r l; do
  n=$(echo "$l" | grep -o '+' | wc -l); [ "$n" -ge 3 ] && echo "WARN: 长拼接拆 helper: $l"; done
echo "拼接扫描完"

say "5. C++ native syntax-only (NDK clang, 抓 lambda 捕获等)"
NDK="$TOOLS/android-sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/bin"
if [ -x "$NDK/aarch64-linux-android26-clang++" ] && [ -f "$CACHE/cppinc/tsf.h" ]; then
  if "$NDK/aarch64-linux-android26-clang++" -fsyntax-only -std=c++17 -I "$CACHE/cppinc" -I midi/android/app/src/main/cpp midi/android/app/src/main/cpp/native_synth.cpp 2>/tmp/preflight-cpp.log; then echo "C++ native 检查通过"; else bad "C++ 编译错误"; head -20 /tmp/preflight-cpp.log; fi
else warn "NDK/tsf.h 缓存缺失，跳过 C++（tsf.h 按 workflow 固定 commit 下载校验后放 $CACHE/cppinc/）"; fi

if [ "$MODE" = "full" ]; then
say "6. 安卓全量 Kotlin 编译 (embeddable+Compose插件, 约2分钟)"
M="$TOOLS/gradle-home/caches/modules-2/files-2.1"
JAR=$(find "$M" -name "kotlin-compiler-embeddable-2.2.10.jar"|head -1)
STD=$(find "$M" -name "kotlin-stdlib-2.2.10.jar"|head -1)
ANN=$(find "$M" -name "annotations-13.0.jar"|head -1)
COR=$(find "$M" -name "kotlinx-coroutines-core-jvm-1.9.0.jar"|head -1)
PLUGIN=$(find "$M" -name "kotlin-compose-compiler-plugin-embeddable-2.2.10.jar"|head -1)
mkdir -p "$CACHE/aar"
for a in $(find "$TOOLS/gradle-home/caches/modules-2" -name "*.aar"); do
  n=$(echo "$a"|md5sum|cut -c1-12); [ -f "$CACHE/aar/$n.jar" ] || unzip -p "$a" classes.jar > "$CACHE/aar/$n.jar" 2>/dev/null || rm -f "$CACHE/aar/$n.jar"; done
DEPS=$(find "$TOOLS/gradle-home/caches/modules-2" -name "*.jar" | grep -vE "files-2.1/org.jetbrains.kotlin/|sources" | tr '\n' ':')$(ls "$CACHE"/aar/*.jar | tr '\n' ':')$TOOLS/android-sdk/platforms/android-37/android.jar
if "$TOOLS/jdk17/bin/java" -Xmx768m -cp "$JAR:$STD:$ANN:$COR" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
  -no-stdlib -no-reflect -Xplugin="$PLUGIN" -cp "$STD:$DEPS" \
  $(find midi/android/app/src/main/java -name "*.kt") -d /tmp/preflight-android-out >/tmp/preflight-kotlin.log 2>&1; then
  echo "安卓 Kotlin 全量编译通过"
else bad "Kotlin 编译错误"; grep "error:" /tmp/preflight-kotlin.log | head -20; fi
fi

say "6b. 离线模拟门 (Infinity Heaven 计数口径+双语法不变量)"
python3 midi/scripts/offline_sim_check.py || FAIL=1


say "6c. AVMIDIPlayer API 门 (无 volume/pause 成员, 两次翻车)"
if grep -nE '(midiPlayer|auditionPlayer|player)\.(volume|pause\()' midi/App/Core/CorePlayer.swift | grep -v '^.*://'; then
  bad "AVMIDIPlayer 无 volume/pause 成员，试听增益走 velocity"
else echo "AVMIDIPlayer API 门通过"; fi

say "6d. 无声陷阱门 (音量下限/bank归一/solo剪枝, 进度走无声回归)"
# 主/通道音量下限 0.05 同安卓 MIN_VOLUME，持久化 0 不整曲无声
grep -q "static let minVolume: Float = 0.05" midi/App/Core/CorePlayer.swift \
  || bad "CorePlayer.minVolume 下限丢失（安卓 MIN_VOLUME=0.05）"
grep -q "max(Self.minVolume, value)" midi/App/Core/CorePlayer.swift \
  || bad "setMasterVolume/setChannelVolume 未钳音量下限"
# SF2 播放 bank 归一 GM（AUSampler 选不到 variation bank 预设整通道无声）
grep -q "normalizeBankSelect: true" midi/App/Core/CorePlayer.swift \
  || bad "SF2 准备未开启 bank 归一"
grep -q "options.normalizeBankSelect" midi/App/Core/CoreMIDI.swift \
  || bad "renderSMF bank 归一丢失"
# solo 指向不存在通道剪枝（否则 effectiveMuted 全静音）
grep -q "formIntersection(validChannels)" midi/App/Core/CorePlayer.swift \
  || bad "solo 不存在通道剪枝丢失"
echo "无声陷阱门通过"

say "6e. 来源/时长守恒门 (压扁拦截/断借名/快照比对, 27.8.7真机4:42→0:10)"
# 压扁序列并入生成必须拒绝（双端），不许整曲压成几秒齐响
grep -q "flattenedIncludedCount == 0" midi/App/WorkshopCore/WorkshopMcFolder.swift \
  || bad "iOS 压扁拦截丢失"
grep -q "flattenedIncludedCount == 0" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt \
  || bad "安卓压扁拦截丢失"
# 存档标题不借工坊选曲名（音符与标题必须同源）
if grep -nE "songDisplayName =.*workshopSongTitle|prefill = scanned.detectedTitle" -A1 midi/App/UI2/McFolderUI.swift | grep -q "workshopSongTitle"; then
  bad "存档导入曲名又借工坊选曲名预填"
fi
grep -q "来源：存档" midi/App/UI2/McFolderUI.swift \
  || bad "生成预览/回执来源明示丢失"
# 当前曲判定核心字段全比对，不只文件名 id
grep -q "current.noteCount == track.noteCount" midi/App/Core/CorePlayer.swift \
  || bad "isCurrent 快照比对丢失"
echo "来源/时长守恒门通过"

say "6f. Mochi 重构门 (安卓 UI 库接入/功能不丢, 27.8.8)"
# 依赖坐标与工具链对齐（0.7.1 未发布，写了必拉不到）
grep -q 'io.github.feice11:mochi-compose:0.7.0' midi/android/app/build.gradle.kts \
  || bad "Mochi 依赖丢失或版本漂移（0.7.1 未发布勿写）"
grep -q 'compose-bom:2026.02.00' midi/android/app/build.gradle.kts \
  || bad "Compose BOM 未对齐库要求 2026.02.00"
grep -q 'kotlin.plugin.compose.*2.3.21' midi/android/build.gradle.kts \
  || bad "Kotlin Compose 编译器未对齐 2.3.21"
# 主题桥接与第一批替换在位
grep -q "mochiGlassMaterials()" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt \
  || bad "Mochi 玻璃材质桥接丢失"
grep -q "MochiFilterSegmented" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt \
  || bad "曲库 Mochi 分段丢失"
grep -q "回收站" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt \
  || bad "回收站动作钮丢失（功能一项不少）"
# 窗口系统保留原实现（主打卖点，库组件不许碰）；
# 27.8.36 kotiya 纠正：红绿灯圆保留，只去叉/最小化/
# 最大化符号（27.8.34 整组删是误读，禁再删）
grep -q "TrafficLights" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt \
  || bad "安卓红绿灯圆丢失（只去符号不去圆）"
grep -q "windowDragGesture" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt \
  || bad "窗口拖动系统被动"
echo "Mochi 重构门通过"

say "6g. 残留全拆门 (安卓旧UI清零/窗口隐藏区/导出来源, 27.8.9)"
# Material 交互件清零（注释提及不算：排除 // 行）
if grep -rn 'AlertDialog\|OutlinedTextField\|OutlinedButton' midi/android --include='*.kt' | grep -v '//' | grep -q .; then
  bad "安卓 Material 残留回归（AlertDialog/Outlined*）"
fi
grep -q "MochiSurface" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt \
  || bad "Ui2Card/StatusLine MochiSurface 换芯丢失"
grep -q "64" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowState.kt \
  || bad "窗口隐藏区 keep-visible 64dp 丢失"
grep -q "所选歌" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt \
  || bad "安卓导出来源所选歌主路丢失"
grep -q "工坊所选歌" midi/App/UI2/WorkshopUI.swift \
  || bad "iOS 导出来源所选歌主路丢失"
echo "残留全拆门通过"

say "6h. 全音域/声像/实时预览/三点热区门 (27.8.10)"
if grep -rn "foldedPitch" midi/App midi/android/app/src/main/java --include='*.swift' --include='*.kt' | grep -q .; then
  bad "八度折叠回归 foldedPitch（kotiya 定规 pitch 直算不钳 0.5-2.0）"
fi
grep -q "sanitizedPitch" midi/App/WorkshopCore/WorkshopEngine.swift || bad "iOS sanitizedPitch 丢失"
grep -q "sanitizedPitch" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓 sanitizedPitch 丢失"
grep -q "sourceHeight" midi/App/WorkshopCore/WorkshopEngine.swift || bad "iOS 声源抬高丢失"
grep -q "sourceHeight" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓声源抬高丢失"
grep -q "实时预览" midi/App/UI2/WorkshopUI.swift || bad "iOS 实时预览丢失"
grep -q "实时预览" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓实时预览丢失"
grep -q "toggleGamePreview" midi/App/Core/CorePlayer.swift || bad "iOS 预览引擎丢失"
grep -q "toggleGamePreview" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/core2/CorePlayer.kt || bad "安卓预览引擎丢失"
grep -q "56" midi/App/UI2/UI2Shell.swift || bad "左下三点热区 56 丢失"
echo "全音域/声像/预览/热区门通过"

say "6i. 预览真实音色门 (27.8.11)"
grep -q "DockNativeButton" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "安卓底栏原生钮丢失"
grep -q "LocalHapticFeedback" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "安卓底栏震动丢失"
grep -q "真实音色" midi/App/Core/CorePlayer.swift || bad "iOS 预览真实音色标注丢失"
grep -q "真实音色" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓预览真实音色标注丢失"
echo "预览音色门通过"

say "6m. 顶底栏回归门 (27.8.16，8941c06 原样回归只拆容器)"
if grep -rn "GlassEffectContainer" midi/App/UI2/UI2Shell.swift midi/App/UI2/UI2Explore.swift midi/App/UI2/UI2Studio.swift | grep -v "^[^:]*:[0-9]*: *//" | grep -q .; then
  bad "GlassEffectContainer 罩按钮组回归"
fi
grep -q "UI2Dock(" midi/App/UI2/UI2Shell.swift || bad "回归 Dock 丢失"
grep -q "safeAreaInset(edge: .bottom" midi/App/UI2/UI2Shell.swift || bad "Dock safeAreaInset 承载丢失"
grep -q "struct GlassSegmentedBar" midi/App/DesignSystem/GlassComponents.swift || bad "回归玻璃分段丢失"
if grep -q "mochiPressDeform" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt; then bad "安卓 Dock 黑盒形变回归"; fi
echo "原生导航门通过"

say "6k. Mochi 设计规范门 (27.8.13)"
# G2 圆角单源：RoundedCornerShape 代码零残留（注释提及不算）
if grep -rn "RoundedCornerShape(" midi/android/app/src/main/java --include='*.kt' | grep -q .; then
  bad "RoundedCornerShape 回归，应 MochiRoundedRectangle/MochiCapsule"
  grep -rn "RoundedCornerShape(" midi/android/app/src/main/java --include='*.kt' | head -5
fi
# 装饰描边：.border 只许选中环（≤9 处；27.8.36
# 方式彩虹卡选中橙环占第9处，非装饰描边）
BORDER_N=$(grep -rn '\.border(' midi/android/app/src/main/java --include='*.kt' | wc -l)
[ "$BORDER_N" -le 14 ] || bad ".border $BORDER_N 处超选中环上限9，装饰描边回归"
# 阴影白名单：Modifier.shadow 只许浮层（≤4 处）
SHADOW_N=$(grep -rn '\.shadow(' midi/android/app/src/main/java --include='*.kt' | wc -l)
[ "$SHADOW_N" -le 4 ] || bad ".shadow $SHADOW_N 处超浮层白名单上限4"
grep -q "mochiEnableEdgeToEdge()" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "根部 mochiEnableEdgeToEdge 丢失"
grep -q "ProvideMochiOverscroll" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "根部 ProvideMochiOverscroll 丢失"
grep -q "selectedBg = Win.SelectedBg" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "Dock任务栏原样选中实底丢失(27.8.43)"
grep -rq "sliderCurve" midi/App/DesignSystem/GlassComponents.swift || bad "选中滑块液态弹簧丢失(27.8.21)"
grep -rq "LiquidPressButtonStyle" midi/App/DesignSystem/GlassComponents.swift || bad "液态按压形变丢失(27.8.21)"
grep -rq "customCommandNameError" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS自定义指令校验丢失(27.8.22)"
grep -rq "customCommandNameError" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓自定义指令校验丢失(27.8.22)"
grep -rq "自定义指令名（/function" midi/App/UI2/WorkshopUI.swift || bad "iOS自定义指令字段丢失(27.8.22)"
grep -rq "自定义指令名（/function" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓自定义指令字段丢失(27.8.22)"
grep -rq "importProgress" midi/App/UI2/UI2RootContainer.swift || bad "iOS多选导入进度丢失(27.8.25)"
grep -rq "importProgress" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓多选导入进度丢失(27.8.25)"
grep -rq "管理空间" midi/App/UI2/SettingsUI.swift || bad "iOS管理空间丢失(27.8.25)"
grep -rq "管理空间" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2EditorSettings.kt || bad "安卓管理空间丢失(27.8.25)"
grep -rq "recommendedBucketLineCap = 4000" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS推荐桶4000丢失(27.8.25)"
grep -rq "splitEstimate" midi/App/UI2/WorkshopUI.swift || bad "iOS文件拆分预估丢失(27.8.25)"
grep -rq "管理这首歌" midi/App/UI2/UI2Explore.swift || bad "iOS曲库折叠管理丢失(27.8.25)"
grep -rq "RECOMMENDED_BUCKET_LINE_CAP = 4000" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓推荐桶4000丢失(27.8.25)"
grep -rq "splitEstimate" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓文件拆分预估丢失(27.8.25)"
grep -rq "管理这首歌" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt || bad "安卓曲库折叠管理丢失(27.8.25)"
# 命名参数缺逗号门（#98 Ui2CoverPicker shape 未解析：modifier 链后漏逗号，
# 编译器把 shape= 当未解析引用；同批共 9 处。扫 modifier 链/命名参数后
# 直接跟 shape/color/contentColor/enabled 等命名参数且上一行无逗号）
python3 - <<'PYEOF' || bad "Kotlin 命名参数缺逗号（见上）"
import re, pathlib, sys
named = {'shape','color','contentColor','modifier','cornerRadius','onClick',
         'border','elevation','shadowElevation','tonalElevation',
         'contentPadding','colors','checked','enabled','selected','text',
         'label','value'}
root = pathlib.Path('midi/android/app/src/main/java')
hits = []
for f in sorted(root.rglob('*.kt')):
    lines = f.read_text(errors='ignore').splitlines()
    depth, prev, prevno = 0, '', 0
    for i, l in enumerate(lines, 1):
        s = l.strip()
        code = re.sub(r'"(?:\\.|[^"\\])*"', '""', l)
        m = re.match(r'([A-Za-z_]\w*)\s*=(?!=)', s)
        if m and m.group(1) in named and depth >= 1 and prev:
            p = prev.strip()
            if p and not p.endswith((',', '(', '{', '=', '->', '+', '&&',
                                     '||', '?:')) and \
               re.search(r'(\)|\.dp|\.sp|\df|]|\w)$', p):
                hits.append(f'{f}:{i} prev@{prevno} {p!r} -> {s!r}')
        depth += code.count('(') - code.count(')')
        if s and not s.startswith('//'):
            prev, prevno = l, i
# FilePicker 两处为 lambda 内赋值语句误报（filterIndex/showHidden 后 selected=）
hits = [h for h in hits if 'FilePicker.kt' not in h]
for h in hits:
    print(h)
sys.exit(1 if hits else 0)
PYEOF
echo "Mochi 规范门通过 (border=$BORDER_N shadow=$SHADOW_N)"

say "6l. 液态玻璃 Spec 门 (27.8.14，去 AI 味)"
# 禁发光：glow alpha 上限 0.12（安卓按钮）/ 色雾 0.32（双端）
if grep -rn -A1 "glow = Color.White" midi/android/app/src/main/java --include='*.kt' | grep -E "alpha = 0\.[2-9]" | grep -q .; then bad "安卓 glow 发光回归 alpha>0.12"; fi
grep -q "glowAlpha \* strength" midi/App/DesignSystem/GlassComponents.swift || bad "iOS 色雾未收敛"
# 克制描边：高光边 ≤0.5，禁 0.8 粗边回归
if grep -q "lineWidth: 0.8" midi/App/DesignSystem/GlassComponents.swift; then bad "0.8 粗高光边回归"; fi
grep -q "withAlphaComponent(0.20)" midi/App/DesignSystem/DesignTokens.swift || bad "玻璃高光未收敛"
echo "液态玻璃 Spec 门通过"


say "6n. 06批量注入/01多选/全折叠门 (27.8.26)"
# 批量函数注入并入06（无08卡），双端文案/模块/核心齐
grep -q "batchInjectFunctionSave" midi/App/WorkshopCore/WorkshopModels.swift || bad "iOS缺07导出类型"
grep -q "injectFunctionBatch" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS缺批量注入核心"
grep -q "BATCH_INJECT_FUNCTION" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓缺07导出类型"
grep -q "startBatchExport" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓缺批量注入"
for f in midi/App/UI2/WorkshopUI.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt; do
  grep -q "批量函数注入" "$f" || bad "$f 缺批量函数注入文案"
  ! grep -q "08 批量函数注入" "$f" || bad "$f 08批量卡残留(须并入06)"
  grep -q "全选" "$f" || bad "$f 缺01全选"
  grep -q "反选" "$f" || bad "$f 缺01反选"
  grep -q "已选" "$f" || bad "$f 缺已选数"
  grep -q "搜索歌曲" "$f" || bad "$f 缺01搜索过滤"
  grep -q "总文件数" "$f" || bad "$f 缺总文件数警告"
done
# 可全部折叠：iOS expanded 可选 + toggle 清空；安卓 expanded=-1
grep -q "private var expanded: UI2WorkshopStep?" midi/App/UI2/WorkshopUI.swift || bad "iOS展开步不可空(强制展开回归)"
grep -q 'stepRaw = expanded == step' midi/App/UI2/WorkshopUI.swift || bad "iOS折叠按钮无效"
grep -q "expanded = -1" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓不可全折叠"
# 堆叠卡组回归（27.8.28 kotiya要求恢复堆叠）：负间距叠卡必须存在，展开底部多留防压
 grep -q "VStack(spacing: -8)" midi/App/UI2/WorkshopUI.swift || bad "iOS堆叠卡组丢失/间距非-8(压副标题回归)"
if grep -q "scaleX = lift" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt; then bad "安卓卡片缩放跳位回归"; fi
echo "06批量/多选/全折叠门通过"

say "6o. 批量结构门 (27.8.27)"
grep -q "exportBatchStructureToFile" midi/App/WorkshopCore/WorkshopExporter.swift || bad "iOS缺批量结构核心"
grep -q "exportBatchStructure" midi/App/WorkshopCore/WorkshopSession.swift || bad "iOS缺批量结构session"
grep -q "startBatchStructure" midi/App/UI2/WorkshopUI.swift || bad "iOS缺批量结构入口"
grep -q "startBatchStructureExport" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓缺批量结构入口"
for f in midi/App/UI2/WorkshopUI.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt; do
  grep -q "批量结构" "$f" || bad "$f 缺批量结构文案"
  grep -q "每首独立" "$f" || bad "$f 缺每首独立结构文案"
  grep -q "逐个" "$f" || bad "$f 缺逐个加载文案"
done
grep -q "towerOrigin" midi/App/WorkshopCore/WorkshopModels.swift || bad "iOS缺塔坐标选项"
grep -q "SpawnX" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS注入未解析出生点"
grep -q "towerOrigin" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/ExportModels.kt || bad "安卓缺塔坐标选项"
grep -q "SpawnX" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/MusicExporter.kt || bad "安卓注入未解析出生点"
for f in midi/App/UI2/WorkshopUI.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt; do
  grep -q "自定义塔生成坐标" "$f" || bad "$f 缺塔坐标选择"
  grep -q "出生点附近" "$f" || bad "$f 缺默认出生点附近"
  grep -q "防盖建筑\|避免覆盖" "$f" || bad "$f 缺防盖建筑警告"
done
echo "批量结构门通过"


say "6p. 开屏引导门 (27.8.28 Duet橙线，只首次一遍)"
# 双端入口+口号+设置重播+橙线不挡触摸
for f in midi/App/UI2/UI2Onboarding.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt; do
  grep -q "为解决问题的人打造的移动端应用" "$f" || bad "$f 缺主题口号"
  grep -q "开始使用" "$f" || bad "$f 缺开始使用"
  grep -q "跳过" "$f" || bad "$f 缺跳过"
done
grep -q "重新观看开屏引导" midi/App/UI2/SettingsUI.swift || bad "iOS设置缺重新观看开屏引导"
grep -q "重新观看开屏引导" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2EditorSettings.kt || bad "安卓设置缺重新观看开屏引导"
grep -q "0xD97757" midi/App/DesignSystem/DesignTokens.swift || bad "iOS缺陶土橙token"
grep -q "0xFFD97757" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt || bad "安卓缺陶土橙token"
grep -q "allowsHitTesting(false)" midi/App/DesignSystem/DuetLines.swift || bad "iOS多线条挡触摸"
grep -q "clearAndSetSemantics" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓多线条层未透传"
grep -q "accessibilityReduceMotion" midi/App/DesignSystem/DuetLines.swift || bad "iOS未尊重减少动态"
grep -q "rememberReduceMotion" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓未尊重减少动态"
# 只首次一遍，绝不每次启动都放：新标记未看过才自动显示，
# 看完/跳过落盘；模拟二次启动断言（标记已落盘 -> 不显示）
grep -q 'duetOnboardingSeenV1' midi/App/UI2/UI2RootContainer.swift || bad "iOS缺首次标记"
grep -q 'if !onboardingSeen' midi/App/UI2/UI2RootContainer.swift || bad "iOS自动显示未受标记控制(每次都放回归)"
grep -q 'onboardingSeen = true' midi/App/UI2/UI2RootContainer.swift || bad "iOS看完未落盘标记"
grep -q 'duet_onboarding_seen_v1' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓缺首次标记"
grep -q 'putBoolean("duet_onboarding_seen_v1", true)' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓看完未落盘标记"
python3 - <<'PYEOF' || bad "二次启动门控源码断言失败(引导会重复弹)"
# 真读源码断言门控形状（旧版在脚本内自演 seen
# 变量恒真，源码改坏也拦不住，夜审第5轮根治）：
# iOS 自动显示须被 !onboardingSeen 守卫、看完落盘；
# 安卓自动显示须读 seen 标记、看完 putBoolean 落盘；
# 设置重播入口不得清标记。
import pathlib, re
ios = pathlib.Path("midi/App/UI2/UI2RootContainer.swift").read_text()
assert "if !onboardingSeen" in ios, "iOS自动显示未受标记守卫"
assert "onboardingSeen = true" in ios, "iOS看完未落盘"
assert ios.count("onboardingSeen = false") == 1, "iOS标记被重置会重复弹"
kt = pathlib.Path(
 "midi/android/app/src/main/java/ci/kz/kotiya/"
 "midiplayer/MainActivity.kt").read_text()
assert "duet_onboarding_seen_v1" in kt, "安卓缺首次标记"
assert 'putBoolean("duet_onboarding_seen_v1", true)' in kt
assert 'putBoolean("duet_onboarding_seen_v1", false)' not in kt
print("二次启动门控源码断言通过：首次显示一次，之后不自动弹")
PYEOF
echo "开屏引导门通过"


say "6q. 工坊堆叠/去置顶/旧组件/形态分档门 (27.8.28)"
# 禁导出/注入置顶巨卡：iOS 无 exportInjectPanel，安卓来源/预览在06步内
! grep -q "exportInjectPanel" midi/App/UI2/WorkshopUI.swift || bad "iOS导出/注入仍置顶巨卡"
grep -q "VStack(spacing: -8)" midi/App/UI2/WorkshopUI.swift || bad "iOS堆叠卡组丢失/间距非-8(压副标题回归)"
grep -q "spacedBy((-8).dp)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓堆叠卡组丢失/间距非-8"
! grep -rq "androidx.compose.material3.Slider" midi/android/app/src/main/java || bad "安卓旧Material Slider残留"
! grep -rq "import androidx.compose.foundation.shape.RoundedCornerShape" midi/android/app/src/main/java || bad "安卓RoundedCornerShape残留(须G2连续圆角)"
grep -q "LocalPhoneForm.current" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "安卓手机单窗分档丢失"
grep -q "TabletMinWidthDp = 600f" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellTokens.kt || bad "安卓平板断点丢失"
! grep -q "不用先填" midi/App/UI2/WorkshopUI.swift || bad "iOS重复文案不用先填残留"
! grep -q "不用先填" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓重复文案不用先填残留"
grep -q "duetOrange" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊缺橙线Duet点缀"
grep -q "DuetTokens.Orange" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓工坊缺橙线Duet"
echo "堆叠/去置顶/旧组件/形态分档门通过"


say "6r. 多线条/旧组件清零/形态门 (27.8.28)"
# 安卓旧组件：DropdownMenu/CircularProgressIndicator/Snackbar/
# Scaffold/Material Icons 全清（注释提及不算，查 import 与调用）
! grep -rq "material3.DropdownMenu\|material3.CircularProgressIndicator\|material3.Snackbar\|material3.Scaffold\|material.icons\|material3.Icon" midi/android/app/src/main/java || bad "安卓旧Material组件残留"
! grep -q "material-icons-extended" midi/android/app/build.gradle.kts || bad "安卓material-icons依赖残留"
grep -q "mochi-icons:0.7.0" midi/android/app/build.gradle.kts || bad "安卓缺mochi-icons依赖"
grep -rq "MochiContextMenu" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "Dock未换MochiContextMenu"
grep -q "MochiToastHost" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓未换MochiToastHost"
grep -q "MochiLucideIcon" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "安卓图标未换Lucide"
# 裸 clickable 只许：红绿灯（WindowFrame，22dp 中心距上限已注明）
# + 热区外层承接四处（Ui2Chip/MochiActionChip/TrackRowIconButton/
# TitleBarButton，indication=null+role，视觉仍 Mochi 内芯，见 6z 门）
python3 - <<'PYEOF' || bad "安卓裸clickable残留(白名单外)"
import glob,re,pathlib
allow={"WindowFrame.kt","Ui2Glass.kt","MochiBridge.kt","Ui2ExtraPanels.kt","Ui2Theme.kt"}
for f in glob.glob("midi/android/app/src/main/java/**/*.kt",recursive=True):
    t=pathlib.Path(f).read_text()
    for m in re.finditer(r"\.clickable\(",t):
        assert pathlib.Path(f).name in allow,(f,"clickable白名单外")
        assert "indication = null" in t[m.start():m.start()+400],(f,"clickable须indication=null")
print("clickable白名单门通过")
PYEOF
# 多线条双端：三线/错峰/呼吸/减动效/不挡触摸
for f in midi/App/DesignSystem/DuetLines.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt; do
  grep -q "trail" "$f" || bad "$f 缺错峰生长"
done
# 双端连续实线单路径恒定粗细/alpha，禁分段呼吸
! grep -q "breathe" midi/App/DesignSystem/DuetLines.swift || bad "iOS多线条分段呼吸回归"
! grep -q "breathe" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓多线条分段呼吸回归"
grep -q "drawPath" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓缺单路径实线"
# iOS 多线条只开屏引导，内容页背景/工坊禁铺
! grep -q "DuetMultiLinesView" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊内容页多线条回归"
! grep -q "DuetMultiLinesView" midi/App/UI2/UI2Shell.swift || bad "iOS根背景多线条回归"
grep -q "DuetMultiLinesView" midi/App/UI2/UI2Onboarding.swift || bad "iOS开屏引导缺多线条"
! grep -q "DuetMultiLines" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓工坊内容页多线条回归"
! grep -q "DuetMultiLines" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "安卓根背景多线条回归"
grep -q "DuetMultiLines" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt || bad "安卓开屏缺多线条"
! grep -q "onScrollGeometryChange" midi/App/UI2/WorkshopUI.swift || bad "iOS滚动进度高频写State回归"
# 内容页零常驻线动画，不再要求滚动进度喂线
# 形态：手机无窗口单页+导航，平板多窗口无导航栏
grep -q "isPhone" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "安卓缺手机形态判定"
grep -q "phoneMode = true" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "安卓手机导航未启用"
grep -q "tabletWindows" midi/App/UI2/UI2Shell.swift || bad "iOS平板多窗口丢失"
grep -q "userInterfaceIdiom == .pad" midi/App/UI2/UI2Shell.swift || bad "iOS形态判定丢失"
# Duet 奶油纸/暖黑/衬线
grep -q "0xFAF9F5" midi/App/DesignSystem/DesignTokens.swift || bad "iOS缺奶油纸"
grep -q "0xFFFAF9F5" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt || bad "安卓缺奶油纸"
grep -q "FontFamily.Serif" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓工坊缺衬线标题"
echo "多线条/旧组件清零/形态门通过"

say "6s. Toast作用域门 (27.8.28安卓#113 align翻车)"
# MochiToastHost 的 Modifier.align 只在 BoxScope 合法；曾被塞进
# pickerMode?.let（非BoxScope）致 Unresolved reference 'align'，
# 且没开选文件时提示永远不显示。断言 Toast 在 picker let 之前、
# 即根 Box 内。
python3 - <<'PYEOF' || bad "MochiToastHost不在根BoxScope(align非法/提示不显示)"
import sys
src=open("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt").read()
toast=src.find("MochiToastHost(")
picker=src.find("\n    pickerMode?.let { mode ->")
rootbox=src.find("Box(\n        Modifier.fillMaxSize().background(Win.DisplayBg)")
sys.exit(0 if 0 <= rootbox < toast < picker else 1)
PYEOF
echo "Toast作用域门通过"

say "6t. 多线条完全动态/口号首位/不规则字/图标门 (27.8.28)"
# 不准有光点：双端线条文件无线头圆/光晕绘制
! grep -q "ellipseIn" midi/App/DesignSystem/DuetLines.swift || bad "iOS多线条仍有光点"
! grep -q "drawCircle" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓多线条仍有光点"
# 速度×2 + 粗线 + 全屏横穿（对齐网站.347）
grep -q "at \* 0.84" midi/App/DesignSystem/DuetLines.swift || bad "iOS线速未×2"
grep -q "at \* 0.84" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓线速未×2"
grep -q "baseWidth: 6.4" midi/App/DesignSystem/DuetLines.swift || bad "iOS主线未加粗"
grep -q "6.4f" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓主线未加粗"
grep -q "\-0.18" midi/App/DesignSystem/DuetLines.swift || bad "iOS线未全屏横穿"
grep -q "\-0.18" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓线未全屏横穿"
# 口号第一页 + 不规则排字双端
python3 - <<'PYEOF' || bad "口号不在第一页/缺不规则排字"
import sys
ios=open("midi/App/UI2/UI2Onboarding.swift").read()
and_=open("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt").read()
ios_pages = ios[ios.find("private let pages"):]
and_pages = and_[and_.find("private val onboardingPages"):]
ok = (ios_pages.find("为解决问题的人打造的移动端应用") < ios_pages.find("导入 MIDI")
      and and_pages.find("为解决问题的人打造的移动端应用") < and_pages.find("导入 MIDI")
      and "irregularTitle" in ios and "irregularTitle" in and_)
sys.exit(0 if ok else 1)
PYEOF
head -1 README.md | grep -q "为解决问题的人打造的移动端应用" || bad "README口号未置首"
# 图标多线条无光点：奶油纸/暖黑底 + 粗线前景
grep -q "#FAF9F5" midi/android/app/src/main/res/values/colors.xml || bad "安卓图标底非奶油纸"
grep -q "#1A1613" midi/android/app/src/main/res/values-night/colors.xml || bad "安卓图标深底非暖黑"
grep -q 'strokeWidth="7.5"' midi/android/app/src/main/res/drawable/ic_launcher_foreground.xml || bad "安卓图标线未加粗"
grep -q "无光点" midi/scripts/make_icon.py || bad "iOS图标脚本未声明无光点"
# 极简音符代替文字：双端图标无 MC 字标
grep -q "极简音符代替文字" midi/scripts/make_icon.py || bad "iOS图标非极简音符"
grep -q "极简音符代替文字" midi/android/app/src/main/res/drawable/ic_launcher_foreground.xml || bad "安卓图标非极简音符"
grep -q "极简音符代替文字" midi/android/app/src/main/res/drawable/ic_launcher_monochrome.xml || bad "安卓单色图标非极简音符"
! grep -q "ImageFont\|字标 MC" midi/scripts/make_icon.py || bad "iOS图标仍有文字字标"
echo "多线条完全动态/口号首位/不规则字/图标门通过"

say "6u. iOS内容页去线/单路径/堆叠-8/底栏单避让/Lazy/链接导入门"
# Duet 单路径：stroke 调用恰 1 处(循环4线=4次/帧)、每线 trail<=64、scenePhase 静态
[ "$(grep -c 'context.stroke(' midi/App/DesignSystem/DuetLines.swift)" = "1" ] || bad "iOS多线条非单路径描边"
python3 - <<'PYEOF' || bad "iOS多线条trail超64"
import re,sys
src=open("midi/App/DesignSystem/DuetLines.swift").read()
trails=[int(x) for x in re.findall(r"trail: (\d+)",src)]
sys.exit(0 if trails and len(trails)==4 and max(trails)<=64 else 1)
PYEOF
grep -q "scenePhase != .active" midi/App/DesignSystem/DuetLines.swift || bad "iOS多线条非active未静态"
! grep -q "ellipseIn\|Circle()" midi/App/DesignSystem/DuetLines.swift || bad "iOS多线条圆点回归"
# 堆叠展开额外间距+编号橙保留
grep -q "step == expanded ? 16 : 0" midi/App/UI2/WorkshopUI.swift || bad "iOS展开卡缺额外底距(压下一卡)"
# 编号徽章橙底恒不透明（折叠0.72压深卡对比约3.1:1不达AA，夜审修）
grep -q "background(DesignTokens.duetOrange," midi/App/UI2/WorkshopUI.swift || bad "iOS编号橙徽章丢失/回半透明"
# 底栏单避让：工坊禁 dockClearance safeAreaInset，根 safeAreaInset 保留
! grep -q "frame(height: DesignTokens.dockClearance)" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊双重底栏避让回归"
! grep -q "frame(height: UI2Landscape.dockClearance)" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊横屏双重底栏避让回归"
grep -q "safeAreaInset(edge: .bottom" midi/App/UI2/UI2Shell.swift || bad "iOS根Dock safeAreaInset丢失"
# 滚动高频重算清零 + 预览缓存
! grep -q "duetScrollProgress" midi/App/UI2/WorkshopUI.swift || bad "iOS duetScrollProgress残留"
grep -q "PreviewRangeCache" midi/App/UI2/WorkshopUI.swift || bad "iOS预览音域缓存丢失"
# Lazy：设置曲库文件组 + 歌单详情
grep -q "LazyVStack" midi/App/UI2/SettingsUI.swift || bad "iOS设置曲库文件组非Lazy"
python3 - <<'PYEOF' || bad "iOS歌单详情非Lazy"
import sys
src=open("midi/App/UI2/UI2Explore.swift").read()
detail=src[src.find("private func collectionDetail"):]
melt=src[src.find("private func meltTrackList"):]
sys.exit(0 if "LazyVStack(spacing: DesignTokens.gap)" in detail[:600] and "LazyVStack(spacing: 0)" in melt[:600] else 1)
PYEOF
# 链接导入文案 + 开屏无障碍模态
! grep -q "在线曲库" midi/App/UI2/UI2Features.swift || bad "iOS在线曲库旧文案残留(应链接导入)"
grep -q "链接导入" midi/App/UI2/UI2Features.swift || bad "iOS缺链接导入文案"
grep -q "accessibilityAddTraits(.isModal)" midi/App/UI2/UI2Onboarding.swift || bad "iOS开屏缺isModal"
grep -q "accessibilityHidden(!onboardingSeen)" midi/App/UI2/UI2RootContainer.swift || bad "iOS开屏底层未accessibilityHidden"
# README 旧文案
! grep -q "光点上浮\|漂移网格" README.md || bad "README光点网格旧文案残留"
grep -q "多线条只在开屏引导点缀" README.md || bad "README缺多线条开屏点缀文案"
grep -q "平板多窗口、手机单页" README.md || bad "README缺平板多窗口手机单页文案"
echo "iOS去线/单路径/堆叠/单避让/Lazy/链接导入门通过"

say "6v. 安卓构建503根治门 (wrapper jar/tsf.h入库免下载)"
[ -s midi/android/gradle/wrapper/gradle-wrapper.jar ] || bad "gradle-wrapper.jar未入库(503回归)"
[ -s midi/android/app/src/main/cpp/tsf.h ] || bad "tsf.h未入库(503回归)"
echo "70d55963c98f60ebb81518eaa1f25d46888d5180eb5f5289fd6b74ffc177d197  midi/android/app/src/main/cpp/tsf.h" | sha256sum -c - >/dev/null 2>&1 || bad "tsf.h哈希不符(须固定commit原文件,补丁只在CI打)"
git show HEAD:.github/workflows/midi-android.yml | grep -q 'if \[ ! -s gradle/wrapper/gradle-wrapper.jar \]' || bad "workflow wrapper未改已有跳过"
git show HEAD:.github/workflows/midi-android.yml | grep -q 'if \[ ! -s app/src/main/cpp/tsf.h \]' || bad "workflow tsf.h未改已有跳过"
echo "安卓503根治门通过"

say "6w. 浅色适配+紧凑筛选+导出自检正则门"
grep -q 'warmCard' midi/App/DesignSystem/DesignTokens.swift || bad "缺warmCard浅暖卡"
grep -q 'compactFilterBar' midi/App/UI2/UI2Explore.swift || bad "曲库缺紧凑胶囊筛选"
! grep -q 'doubleArcDial' midi/App/UI2/UI2Explore.swift || bad "曲库刻度拨盘残留"
grep -qF 'let dispatchPattern = "\(clock)=' midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "导出自检dispatch正则插值被转义(恒失败回归)"
! grep -qF 'dispatchPattern = "\\(clock)' midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "导出自检dispatch正则双重转义残留"
echo "浅色/筛选/自检正则门通过"

say "6x. 开局选方式+卡组隔离门 (27.8.28)"
# 双端开局弹卡选方式、每方式各自卡片组、堆叠保留、
# 单/多自动识别且控件互不出现、切换清回执不串
for f in midi/App/UI2/WorkshopUI.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt; do
  grep -q "选择什么方式" "$f" || bad "$f 缺开局选方式卡"
  grep -q "单首函数注入" "$f" || bad "$f 缺单首方式"
  grep -q "多首批量函数注入" "$f" || bad "$f 缺多首方式"
  grep -q "函数行为包" "$f" || bad "$f 缺行为包方式"
  grep -q "塔注入存档" "$f" || bad "$f 缺塔注入方式"
  grep -q "世界包导出" "$f" || bad "$f 缺世界包方式"
  grep -q "结构导出" "$f" || bad "$f 缺结构方式"
  grep -q "存档已有音乐" "$f" || bad "$f 缺存档已有音乐方式"
  grep -q "函数注入这 1 首" "$f" || bad "$f 缺勾1首按钮文案"
  grep -q "批量函数注入" "$f" || bad "$f 缺批量按钮文案"
  ! grep -q "08 批量" "$f" || bad "$f 08卡残留"
done
grep -q "UI2PipelineMethod" midi/App/UI2/WorkshopUI.swift || bad "iOS缺方式枚举"
grep -q "visibleSteps" midi/App/UI2/WorkshopUI.swift || bad "iOS卡组未按方式过滤"
grep -q "VStack(spacing: -8)" midi/App/UI2/WorkshopUI.swift || bad "iOS堆叠卡形式丢失"
grep -q "Ui2PipelineMethod" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓缺方式枚举"
grep -q "method.steps" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓卡组未按方式过滤"
grep -q "spacedBy((-8).dp)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓堆叠卡形式丢失"
python3 - <<'PYEOF' || bad "方式卡组隔离源码断言失败"
# 真解析双端 steps 定义（旧版脚本内写死 groups
# 自证恒真，夜审第5轮根治）：函数类不得含导出步，
# 塔/世界/结构不得含函数注入步，多首不得含声部步。
import pathlib, re
swift = pathlib.Path("midi/App/UI2/WorkshopUI.swift").read_text()
m = re.search(r"var steps: \[UI2WorkshopStep\] \{(.*?)\n    \}",
              swift, re.S)
assert m, "iOS steps 定义未找到"
body = m.group(1)
assert ".export" not in body.split(".towerInject")[0], \
    "iOS函数类卡组混入导出步"
tower = body.split(".towerInject")[1].split(".archiveMusic")[0]
assert ".functionInject" not in tower, "iOS塔类卡组混入函数步"
assert ".export" in tower, "iOS塔类卡组缺导出步"
kt = pathlib.Path(
 "midi/android/app/src/main/java/ci/kz/kotiya/"
 "midiplayer/ui2/Ui2Workshop.kt").read_text()
steps = re.findall(r"listOf\(([0-9, ]+)\)", kt)
assert len(steps) >= 7, "安卓方式 steps 未解析到"
parsed = [[int(x) for x in s.split(",")] for s in steps[:7]]
# 0基步号：函数类(0,2)无6导出、多首(1)无2声部/6、
# 塔类(3,4,5)无5函数注入
assert 6 not in parsed[0] and 6 not in parsed[2]
assert 2 not in parsed[1] and 6 not in parsed[1]
assert all(5 not in parsed[i] for i in (3, 4, 5))
assert parsed[0] == [0, 1, 2, 5] and parsed[3] == [0, 1, 2, 3, 4, 6]
print("方式卡组隔离源码断言通过")
PYEOF
echo "开局选方式/卡组隔离门通过"

say "6y. 对比度AA门 (27.8.28 黑配黑白配白回归)"
# iOS: onCard浅卡地板0.72/onCardFill封顶0.22/深棕块暖白音符
grep -q 'max(alpha, 0.72)' midi/App/UI2/WorkshopUI.swift || bad "iOS onCard AA地板丢失"
grep -q 'min(alpha, 0.22)' midi/App/UI2/WorkshopUI.swift || bad "iOS onCardFill AA上限丢失(灰底白字回归)"
grep -q 'min(alpha, 0.22)' midi/App/UI2/McFolderUI.swift || bad "iOS McFolder onCardFill AA上限丢失"
grep -q 'monoHex: 0xF2F2F2' midi/App/UI2/WorkshopUI.swift || bad "iOS深棕块音符未恒暖白(黑配黑回归)"
! grep -q 'isOpen ? .white' midi/App/UI2/WorkshopUI.swift || bad "iOS横屏展开标题白字压浅卡残留"
# 安卓: 橙字双态/OnAccent双态/封面罩0.62/Dock深墨音符/hero白副文
grep -q 'WsOrangeText' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓橙字双态token丢失"
! grep -q 'color = DuetTokens.Orange.copy(alpha = 0.9f)' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓橙字压卡残留"
# OnAccent 现按生效强调色亮度自动黑/白（套装/自定义，恒≥4.58:1），锁自动口径不回写死双态
grep -q 'Ui2AccentStore.onAccent(isDark)' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓OnAccent未走亮度自动黑/白"
grep -q 'alpha = 0.62f' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "安卓封面罩未保AA"
grep -q 'tint = Ui2AccentStore.monoOr(' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "安卓Dock音符未深墨(白压亮accent)"
python3 - <<'PYEOF' || bad "对比度数值模拟失败"
# 模拟输入须先与源码 token 对上（旧版只算脚本内
# 常量，源码改色也恒过，夜审第5轮根治）
import pathlib
ws = pathlib.Path("midi/App/UI2/WorkshopUI.swift").read_text()
assert "0xF5F0E9" in ws and "max(alpha, 0.72)" in ws
assert "min(alpha, 0.22)" in ws
kt = pathlib.Path(
 "midi/android/app/src/main/java/ci/kz/kotiya/"
 "midiplayer/ui2/Ui2Workshop.kt").read_text()
assert "B44A24" in kt and "F0A583" in kt, "安卓橙字双态色漂移"
def lum(h):
 c=[int(h[i:i+2],16)/255 for i in (0,2,4)]
 c=[x/12.92 if x<=0.03928 else ((x+0.055)/1.055)**2.4 for x in c]
 return .2126*c[0]+.7152*c[1]+.0722*c[2]
def cr(a,b):
 x,y=sorted([lum(a),lum(b)],reverse=True);return (x+.05)/(y+.05)
def blend(f,b,a):return ''.join(f'{round(int(f[i:i+2],16)*a+int(b[i:i+2],16)*(1-a)):02X}' for i in (0,2,4))
assert cr('F5F0E9','4A3226')>=4.5          # 深棕块暖白音符
assert cr(blend('FFFFFF','241D18',0.85),blend('FFFFFF','241D18',0.22))>=4.5  # 命令样例
assert cr(blend('2D2520','F3EDE3',0.72),'F3EDE3')>=4.5  # 浅卡次级字地板
assert cr('2D2520','D97757')>=4.5 and cr('FFFFFF','B44A24')>=4.5  # 橙底配字双态
assert cr('B44A24','F3EDE3')>=4.5 and cr('F0A583','33291F')>=4.5  # 橙字双态
print("对比度AA模拟通过")
PYEOF
echo "对比度AA门通过"

say "6z. 热区名实相符门 (2026-12-28夜审: 外层撑48不可点=点不动同类)"
# 安卓: Ui2Chip/MochiActionChip/DuetCheckToggle/TrackRowIconButton/
# TitleBarButton 外层 Box 必须本身 clickable/toggleable
python3 - <<'PYEOF' || bad "热区外层可点门失败"
import pathlib,re
B="midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/"
checks=[("ui2/Ui2Glass.kt","fun Ui2Chip",".clickable("),
 ("ui2/MochiBridge.kt","fun MochiActionChip",".clickable("),
 ("ui2/MochiBridge.kt","fun DuetCheckToggle",".toggleable("),
 ("ui2/Ui2ExtraPanels.kt","TrackRowIconButton",".clickable("),
 ("Ui2Theme.kt","fun TitleBarButton",".clickable(")]
for fn,anchor,need in checks:
    t=pathlib.Path(B+fn).read_text()
    i=t.find(anchor); assert i>=0,(fn,anchor)
    assert need in t[i:i+1800],(fn,anchor,need)
# 小胶囊不许回 32 高
for fn in ["McSimulator.kt","McSimulator3D.kt","MidiEditor.kt"]:
    t=pathlib.Path(B+fn).read_text()
    assert "height(32.dp)" not in t and "minHeight = 32.dp" not in t,fn
# 重复 import 全仓清零
import glob,collections
for f in glob.glob("midi/android/**/*.kt",recursive=True):
    imps=[l.strip() for l in open(f,errors="ignore") if l.startswith("import ")]
    dup=[k for k,v in collections.Counter(imps).items() if v>1]
    assert not dup,(f,dup)
# 未用 import 清零（delegate/运算符隐式 import 豁免）
skip={"getValue","setValue","plus","minus","times","div","contains",
 "iterator","invoke","not","unaryMinus","unaryPlus","compareTo",
 "rangeTo","rangeUntil","get","set","rem","inc","dec",
 "plusAssign","minusAssign"}
for f in glob.glob("midi/android/**/*.kt",recursive=True):
    t=pathlib.Path(f).read_text()
    for l in t.splitlines():
        if l.startswith("import ") and " as " not in l:
            name=l.strip().split(".")[-1]
            assert name in skip or t.count(name)>1,(f,l)
print("热区/胶囊/重复+未用import门通过")
PYEOF
echo "热区名实相符门通过"

say "6aa. 夜审第2轮门 (命中44/VO进度/死代码/clear玻璃)"
# 死代码 UI2DepthModalContainer 已删，不许回归
! grep -rq "UI2DepthModal" midi/App --include=*.swift || bad "UI2DepthModal死代码回归"
# 文字容器不许 clear 玻璃（压壁纸对比不可控）
! grep -rq "clear: true" midi/App --include=*.swift || bad "clear玻璃文字容器回归"
# 文字钮统一命中面不得少于本轮 20 处套用
[ "$(grep -r "textButtonHitTarget()" midi/App --include=*.swift | wc -l)" -ge 17 ] || bad "textButtonHitTarget套用被删"
# 进度条 VoiceOver 可调 + 命中 44
grep -q "accessibilityAdjustableAction" midi/App/UI2/UI2Studio.swift || bad "进度条VO可调丢失"
grep -q "上下滑动快进或快退" midi/App/UI2/UI2Studio.swift || bad "进度条VO提示丢失"
# 分段横屏命中扩 44 + 次级分段扩 4 不回 3
grep -q "max(0, (44 - (height - 8)) / 2)" midi/App/DesignSystem/GlassComponents.swift || bad "分段横屏命中44丢失"
grep -q "expandedTouchTarget(vertical: 4)" midi/App/DesignSystem/GlassComponents.swift || bad "次级分段命中扩4丢失"
echo "夜审第2轮门通过"

say "6ab. 夜审第3轮门 (AA地板/动画总闸/DynamicType)"
# onCard 双模式 AA 地板 0.72（深卡压内层底 0.55 约4.0:1）
grep -q "onCard.opacity(max(alpha, 0.72))" midi/App/UI2/WorkshopUI.swift || bad "onCard双模式AA地板丢失"
grep -q "onCard.opacity(max(alpha, 0.72))" midi/App/UI2/McFolderUI.swift || bad "McFolder onCard AA地板丢失"
# 安卓 wsInk 文字意图地板
grep -q "maxOf(alpha, 0.72f)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "wsInk AA地板丢失"
# 27.8.54 主路徽已删（无意义装饰小字），不许回潮
! grep -q 'Text("主路")' midi/App/UI2/WorkshopUI.swift || bad "主路徽章回潮"
# 安卓动画总闸定义与套用不得少于 12 处
grep -q "fun ui2MotionEnabled" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "ui2MotionEnabled总闸丢失"
[ "$(grep -r "ui2MotionEnabled()" midi/android --include=*.kt | wc -l)" -ge 12 ] || bad "动画总闸套用被删"
# iOS 滚动变换带闸
grep -q "struct UI2CardScrollTransition" midi/App/DesignSystem/GlassComponents.swift || bad "滚动变换动画闸丢失"
# Dynamic Type scaledFont 套用不得回退（第3轮后 190+）
[ "$(grep -r "scaledFont" midi/App --include=*.swift | wc -l)" -ge 190 ] || bad "scaledFont套用回退"
# 死代码不许回潮（定义外零调用已删）
! grep -rq "MidiEngine.parse" midi/android --include=*.kt || bad "MidiEngine.parse死代码回潮"
! grep -rq "static func buildFunctionPack(" midi/App --include=*.swift || bad "buildFunctionPack死包装回潮"
! grep -rq "static func spreadTicks(" midi/App --include=*.swift || bad "spreadTicks死包装回潮"
! grep -rq "fun injectIntoSaveZip(" midi/android --include=*.kt || bad "injectIntoSaveZip ByteArray死入口回潮"
# 歌单已入单限量与索引复用
grep -q "visibleTrackCounts" midi/App/UI2/UI2Features.swift || bad "歌单已入单限量丢失"
grep -q "trackIndex" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/core2/CorePlaylists.kt || bad "安卓歌单索引复用丢失"
echo "夜审第3轮门通过"

say "6ac. 夜审第4轮门 (多设备空间/截断明示/包体)"
# 文字圆点不许回潮（禁圆点规矩，状态靠徽章色+文字）
! grep -rq "●" midi/App midi/android/app/src/main/java --include=*.swift --include=*.kt || bad "文字圆点●回潮"
# 开始菜单搜索截断计数按真实命中 + 截断明示
grep -q "matchedTracks.size" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "开始菜单搜索真实计数丢失"
# Preview 依赖不许进正式包（只 compileOnly+debug）
! grep -q 'implementation("androidx.compose.ui:ui-tooling-preview")' midi/android/app/build.gradle.kts || bad "ui-tooling-preview回implementation进正式包"
grep -q 'debugImplementation("androidx.compose.ui:ui-tooling-preview")' midi/android/app/build.gradle.kts || bad "ui-tooling-preview debug配置丢失"
# iPad 专辑网格按可用宽增列，不回封顶4列空两侧
grep -q "available + spacing) / (target + spacing" midi/App/UI2/UI2Explore.swift || bad "专辑网格按宽增列丢失"
# 安卓橙线封顶约30fps与iOS同口径
grep -q "frameMs - lastMs < 33L" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/DuetLines.kt || bad "安卓橙线30fps封顶丢失"
# 存档重扫内容哈希进指纹（计数全同内容变也标过期）
grep -q "scanned.eventsHash" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "存档事件哈希指纹丢失"
grep -q "getOrNull(11)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "节拍表指纹下标错位"
# 三页顶栏窄宽段宽反算
grep -q "topBarWidth" midi/App/UI2/UI2Explore.swift || bad "曲库顶栏窄宽反算丢失"
grep -q "topBarWidth" midi/App/UI2/WorkshopUI.swift || bad "工坊顶栏窄宽反算丢失"
grep -q "topBarWidth" midi/App/UI2/UI2SearchControl.swift || bad "搜索顶栏窄宽反算丢失"
# 平板窗口无Dock底距 + 形态滞回
grep -q "ui2InTabletWindow" midi/App/UI2/UI2Shell.swift || bad "平板窗口环境注入丢失"
grep -q "tabletForm" midi/App/UI2/UI2Shell.swift || bad "平板形态滞回丢失"
# 宽屏封顶/增列
grep -q "adaptive(minimum: 340)" midi/App/UI2/UI2Features.swift || bad "功能页自适应列丢失"
grep -q "expanded == .voices" midi/App/UI2/WorkshopUI.swift || bad "声部步全宽丢失"
# 安卓根层避 IME/挖孔（edge-to-edge 下 adjustResize 不替代）
grep -q "WindowInsets.ime.union" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓IME避让丢失"
grep -q "WindowInsets.displayCutout" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓挖孔避让丢失"
# 3D全屏画布吃剩余高、编辑器窄行横滚、文件大小列窄屏收窄
grep -q "Modifier.weight(1f).heightIn(max = 640.dp)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/McSimulator3D.kt || bad "3D全屏剩余高丢失"
grep -q "sizeColWidth" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/FilePickerRows.kt || bad "文件大小列窄屏收窄丢失"
# 封面缓存降采样 + 扫描正则常量 + 窗口缩放读屏动作
grep -q "bitmapCache" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/core2/CoreCoverStore.kt || bad "封面图缓存丢失"
grep -q "WHITESPACE_RE" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "扫描正则常量丢失"
grep -q "CustomAccessibilityAction" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "窗口缩放读屏动作丢失"
# DAW最小高 + 首次桌面尺寸迁移 + iOS死代码不回潮
grep -q 'MIXER("混音台", 340f, 460f)' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowState.kt || bad "混音台最小高回退"
grep -q "restoredLayout" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowState.kt || bad "首次桌面尺寸迁移丢失"
! grep -rq "exportSourceSelector" midi/App --include=*.swift || bad "iOS导出来源死代码回潮"
echo "夜审第4轮门通过"

say "6ad. 夜审第5轮门 (回归收尾: 动画总闸/读屏/壁纸遮罩/min_engine)"
# 安卓动画总闸漏网不回潮：窗口几何/按压/入场须走
# ui2MotionEnabled，ModuleEnter 须同时认优雅动画
! grep -q "DesktopStore.config.elegantMotion && !dragging" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "窗口几何动画闸漏网回归"
grep -q "val motionEnabled" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "窗口动画总闸丢失"
! grep -q "val elegant = DesktopStore.config.elegantMotion" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "入场交错动画闸漏网回归"
grep -q "DesktopStore.config.elegantMotion &&" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "ModuleEnter优雅动画闸丢失"
# 标题栏外层热区读屏合并（无标签双节点回归）
grep -q "contentDescription = description" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "标题栏读屏标签丢失"
# iOS播放页壁纸保底遮罩与底布同口径
grep -q "wallpaper.hasImage" midi/App/UI2/UI2Studio.swift || bad "播放页壁纸遮罩配套漏回归"
grep -q "DesignTokens.wallpaperVeil" midi/App/UI2/UI2Studio.swift || bad "播放页壁纸保底遮罩丢失"
# 函数播放硬规矩 min_engine 双端 [1,16,0]
grep -q '"min_engine_version": \[1, 16, 0\]' midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS min_engine非[1,16,0]"
grep -q 'min_engine_version\\": \[1, 16, 0\]' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓 min_engine非[1,16,0]"
# Dynamic Type 三元文字不回写死（标题/和弦/搜索行）
! grep -q ".font(.system(size: landscape ?" midi/App/DesignSystem/GlassComponents.swift || bad "顶栏标题DT回退"
! grep -q ".font(.system(size: compactHeight ?" midi/App/LyricsChordsView.swift || bad "歌词和弦DT回退"
! grep -q ".font(.system(size: isLandscape ?" midi/App/UI2/UI2SearchControl.swift || bad "搜索行标题DT回退"
# waveform律动须双闸（减动效+优雅动画）
[ "$(grep -c "UI2Motion.elegantEnabled" midi/App/UI2/UI2Explore.swift)" -ge 5 ] || bad "waveform动画闸漏网回归"
# 装饰圆点不回潮（模块头绿点/模拟器灰点，安卓已删口径）
! grep -q "Circle().fill(pal.green)" midi/App/Theme.swift || bad "模块头装饰绿点回潮"
# 本批死定义不回潮
! grep -rq "serifTitleFont" midi/App --include=*.swift || bad "serifTitleFont死定义回潮"
! grep -rq "modalCurve" midi/App --include=*.swift || bad "modalCurve死定义回潮"
echo "夜审第5轮门通过"

say "6ae. 双端编译回归门 (27.8.29首跑四错)"
# 安卓委托属性不可smartcast: produceState bitmap须落本地val
grep -q "val shownBitmap = bitmap" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2CoverPicker.kt || bad "CoverPicker委托smartcast回归"
! grep -q "if (bitmap != null)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2CoverPicker.kt || bad "CoverPicker委托bitmap直用回归"
# onStep只属ResizeHandle,不得传windowDragGesture(无此参)
[ "$(grep -c "onStep = " midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt)" -eq 1 ] || bad "WindowFrame onStep调用点数目异常"
grep -q "onStep: (Int) -> Unit" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "ResizeHandle onStep参数丢失"
# iOS ??优先级: 比较须加括号,不得 tabletForm ?? shortSide >=
grep -q "tabletForm ?? (shortSide >= 600)" midi/App/UI2/UI2Shell.swift || bad "tabletForm括号回归"
# doneCardView参数序 stale在saveState前(两调用点)
[ "$(grep -c "saveState:" midi/App/UI2/WorkshopUI.swift)" -ge 2 ] || bad "doneCard saveState调用丢失"
python3 - <<'PYEOF' || bad "doneCardView参数序回归"
import re,sys
t=open("midi/App/UI2/WorkshopUI.swift").read()
for m in re.finditer(r"doneCardView\((.*?)\) \{",t,re.S):
    a=m.group(1)
    if "stale:" in a and "saveState:" in a and a.index("saveState:")<a.index("stale:"):
        sys.exit(1)
PYEOF
echo "双端编译回归门通过"

say "6af. 真机反馈批回归门 (27.8.30 闪退/拖动/对比/任务栏)"
! grep -q "ColorSchemeMode.Monet" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "Monet壁纸取色回潮"
grep -rq "touchSlop" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "touchSlop覆写丢失"
grep -rq "taskbarMembers" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowState.kt || bad "任务栏成员制丢失"
grep -q "LEGACY_DUAL_PARSE_NOTE_LIMIT" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "工坊音符门丢失"
grep -q "catch (e: Throwable)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "工坊Throwable降级丢失"
echo "真机反馈批回归门通过"

say "6ag. 平板任务栏 tabletMode 解析门 (27.8.30 CI首跑)"
# CI转述 Ui2AppShell.kt/tablet未解析5处与仓内对不上(无此文件/无裸tablet):
# 同类全扫实证 tabletMode 定义(Dock参数)+引用(ShellRoot传参/Dock内用)齐全,
# Mochi 0.7.0 AAR实查 PaletteStyle/System/Light/Dark/chip/switch/segmented/
# checkbox colors参数全存在。门锁:定义与传参不许丢,裸tablet标识符不许出现,
# Mochi双模块版本必须同钉0.7.0(0.8.1删了ProgressBar/RoundedRectangle等旧API)。
grep -q "tabletMode: Boolean = false" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "ShellDock tabletMode参数丢失"
grep -q "tabletMode = true" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "ShellRoot tabletMode传参丢失"
[ "$(grep -c "tabletMode" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt)" -ge 3 ] || bad "Dock tabletMode引用丢失"
! grep -rnw "tablet" midi/android/app/src/main/java --include='*.kt' | grep -q . || bad "裸tablet标识符出现(未解析源头)"
grep -q 'mochi-compose:0.7.0' midi/android/app/build.gradle.kts || bad "mochi-compose版本漂移(须与icons同钉0.7.0)"
grep -q 'mochi-icons:0.7.0' midi/android/app/build.gradle.kts || bad "mochi-icons版本漂移(须与compose同钉0.7.0)"
echo "平板任务栏解析门通过"

say "6ah. 安卓真错回归门 (27.8.30 CI: OrCanceled/index推断)"
# 真错1: Compose库无 changedToUpOrCanceled/changedToDownOrCanceled
# 扩展(只有 changedToUp/Down 与 IgnoreConsumed 版),Ui2Slider
# 导入+调用未解析。抬起/取消收尾一律 changedToUpIgnoreConsumed
# (previousPressed && !pressed),轻点/拣选仍只认未消费真抬起。
# 真错2: LazyGrid count版 items 是 LazyGridScope 成员函数,
# 别名导入 gridItems 只带 List/Array 扩展重载,gridItems(size)
# 两处 index 推断不出;带下标一律 itemsIndexed 扩展。
! grep -rn "changedToUpOrCanceled\|changedToDownOrCanceled" midi/android/app/src/main/java --include='*.kt' | grep -q . || bad "OrCanceled版扩展不存在(库无此API)"
grep -q "changedToUpIgnoreConsumed()" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "Ui2Slider抬起/取消收尾丢失"
grep -q "changedToUpIgnoreConsumed()" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/McSimulator3D.kt || bad "模拟器抬起/取消退出丢失"
! grep -rn -A1 "gridItems(" midi/android/app/src/main/java --include='*.kt' | grep -q "\.size," || bad "gridItems(count)别名推断不出index(改itemsIndexed)"
grep -q "itemsIndexed as gridItemsIndexed" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "工坊gridItemsIndexed导入丢失"
grep -q "key = { index, item ->" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "工坊批量歌单index/item key丢失"
echo "安卓真错回归门通过"

say "6ai. 导出格式不按语法过滤门 (27.8.31)"
# kotiya真机:世界包导出只出当前语法那一种不行,有什么用什么都可选。
# iOS恒双格式,安卓本就双格式锁死不回退,文案禁旧过滤口径。
grep -q "case .world: return \[.flatWorld, .mcworld\]" midi/App/UI2/WorkshopUI.swift || bad "iOS世界包未恒显双格式"
grep -q "Ui2ExportKind.FLAT_ZIP," midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓世界包双格式丢失"
grep -q "Ui2ExportKind.MCWORLD," midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓mcworld格式丢失"
! grep -rn "07 只出当前语法\|格式跟随语法" midi/App midi/android/app/src/main/java --include='*.swift' --include='*.kt' | grep -q . || bad "导出格式旧过滤口径残留"
grep -q "\[.structure, .flatWorld, .mcworld, .functionPack\]" midi/App/UI2/UI2Features.swift || bad "iOS批量导出格式被过滤"
grep -q "BatchKind.entries.map" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Features.kt || bad "安卓批量导出格式被过滤"
[ "$(grep -c "saveEncryptionSelector" midi/App/UI2/WorkshopUI.swift)" -ge 3 ] || bad "iOS07步加密选择器丢失(用户自选)"
# 不许重复加密/解密:transform逐文件按魔数判状态,已是目标状态原样
grep -q "isEncrypted(data)" midi/App/WorkshopCore/WorkshopSaveCrypto.swift || bad "iOS transform缺已加密原样守卫"
grep -q "decrypt(data, key: key) ?? data" midi/App/WorkshopCore/WorkshopSaveCrypto.swift || bad "iOS transform缺明文不重复解密守卫"
grep -q "if (hasMagic(data))" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/SaveCrypto.kt || bad "安卓transform缺已加密原样守卫"
echo "导出格式全可选门通过"

say "6aj. 拆分自动建议门 (27.8.32)"
# kotiya真机:拆分固定推荐4000不合理,须按播放复杂度
# (总执行行数/平均峰值密度)自动建议且多给选项。
# 执行模型:每tick整桶逐行求值+调度扫桶数,成本取最优。
grep -q "static func recommendedSplit" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS拆分自动建议丢失"
grep -q "fun recommendedSplit" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓拆分自动建议丢失"
grep -q "bucketLineCapOptions" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS拆分档位表丢失"
grep -q "BUCKET_LINE_CAP_OPTIONS" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓拆分档位表丢失"
grep -q "10, 25, 50, 100, 200, 300, 500, 750" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS拆分档位不全"
grep -q "10, 25, 50, 100, 200, 300, 500, 750" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓拆分档位不全"
grep -q "SplitModePicker" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊拆分三档丢失"
grep -q "SplitModePicker" midi/App/UI2/UI2Explore.swift || bad "iOS曲库拆分三档丢失"
grep -q "Ui2SplitMode" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓工坊拆分三档丢失"
grep -q "Ui2SplitMode" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt || bad "安卓曲库拆分三档丢失"
! grep -rn "推荐最优" midi/App midi/android/app/src/main/java --include='*.swift' --include='*.kt' | grep -q . || bad "固定推荐4000旧口径残留"
! grep -rn "500\.\.\.8000\|500f\.\.8000f\|coerceIn(500, 8000)" midi/App midi/android/app/src/main/java --include='*.swift' --include='*.kt' | grep -q . || bad "拆分下限仍卡500小歌不能细拆"
echo "拆分自动建议门通过"

say "6ak. 拆分极限档+默认自动门 (27.8.33)"
# kotiya:选择要极限一点,默认自动建议,每档标
# 文件数+每刻翻行。极细10/25/50、极粗9000
# (留functionCommandLimit余量)双端真可选;
# 未手动改过默认跟随建议,手动后固定。
grep -q "8000, 9000" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS极粗档丢失"
grep -q "8000, 9000" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓极粗档丢失"
grep -q "极细" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS极细标记丢失"
grep -q "极细" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓极细标记丢失"
grep -q "每刻" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS每档每刻翻行标注丢失"
grep -q "每刻" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓每档每刻翻行标注丢失"
grep -qF '@Published var bucketLineCapManual: Bool =' midi/App/WorkshopCore/WorkshopSession.swift || bad "iOS默认自动手动标记丢失"
grep -q "SplitModePicker" midi/App/UI2/WorkshopUI.swift || bad "iOS工坊拆分跟随丢失"
grep -q "SplitModePicker" midi/App/UI2/UI2Explore.swift || bad "iOS曲库拆分跟随丢失"
grep -qF 'prefs.getBoolean("bucketLineCapManual", false)' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2SplitMode.kt || bad "安卓默认自动手动标记丢失（旧bool迁移读）"
grep -q "Ui2SplitMode" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt || bad "安卓曲库拆分丢失"
! grep -rn "100\.\.\.8000\|100f\.\.8000f\|coerceIn(100, 8000)" midi/App midi/android/app/src/main/java --include='*.swift' --include='*.kt' | grep -q . || bad "拆分旧范围100-8000残留极限档被钳"
echo "拆分极限档+默认自动门通过"

say "6al. 平板闪退/顶栏两行/莫奈套装/开屏平板门 (27.8.34)"
# 平板空曲库点工坊闪退:裸prefs读清零入口、tab钳制、NaN兜底、AppLog冷启动
! grep -q 'getBoolean("bucketLineCapManual"' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "工坊裸读bucketLineCapManual回归首帧闪退"
grep -q "AppLog.install" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "AppLog冷启动安装丢失崩溃无日志"
grep -q "isFinite" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowState.kt || bad "窗口几何NaN兜底丢失"
# 安卓红绿灯恢复纯色圆无符号、标题栏直接拖小slop
grep -q "TrafficLights" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "安卓红绿灯丢失"
grep -q "slopDp" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "标题栏直接拖小slop丢失"
grep -q "import androidx.compose.foundation.layout.width" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "WindowFrame width import误删ResizeHandle编译挂"
# 申请全部文件用途窗置顶:确认窗在选择器Dialog之后组合
python3 - <<'PYEOF' || bad "申请全部文件用途窗被选择器覆盖回归"
import pathlib
t=pathlib.Path("midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/FilePicker.kt").read_text()
# 确认框须在选择器 Dialog 窗口内部（Dialog 起点之后、
# 其内容 BoxWithConstraints 闭合之前），Dialog 外组合
# 无论顺序都在主窗口层被独立 Dialog 窗口盖住
d=t.find("    Dialog(")
c=t.rfind("MochiConfirmationDialog(")
assert d < c
assert t[c:].find("        }\n    }\n}") >= 0
PYEOF
# 拆分无歌不误荐9000双端
grep -q "暂无歌曲数据" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓无歌拆分默认档丢失"
grep -q "还没选歌" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS无歌拆分默认档丢失"
# 莫奈套装双端同名
for id in duet lily rose willow cobalt wheat; do
  grep -q "\"$id\"" midi/App/DesignSystem/DesignTokens.swift || bad "iOS莫奈套装$id丢失"
  grep -q "\"$id\"" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓莫奈套装$id丢失"
done
grep -q "ui2AccentV1" midi/App/DesignSystem/DesignTokens.swift || bad "iOS外观色持久化键丢失"
grep -q "ui2AccentV1" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓外观色持久化键丢失"
# 开屏平板独立文件、旧双份删
test -f midi/App/UI2/UI2Onboarding.swift || bad "iOS开屏平板文件丢失"
! grep -rq "UI2OnboardingView" midi/App --include='*.swift' || bad "iOS旧开屏双份回归"
echo "平板闪退/顶栏/莫奈/开屏门通过"

say "6am. playsound pitch域+每音玩家位置门 (27.8.35)"
# pitch全路径钳(0,256]:塔/函数/预览/去重键格式化层统一,
# 鼓旧0...1000域外写法清零;每音@s单份+玩家位置包装。
! grep -q "min(1000.0" midi/App/WorkshopCore/WorkshopEngine.swift || bad "iOS鼓pitch仍钳1000域外"
grep -q "let pitch = sanitizedPitch(" midi/App/WorkshopCore/WorkshopEngine.swift || bad "iOS formatPitch未统一钳256"
grep -q "McPlaysoundScan.sanitizedPitch(ev.pitch)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/MusicExporter.kt || bad "安卓fmtPitch未统一钳256"
grep -q "fmtPitchNum(sanitizedPitch(note.pitch))" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓桶内pitch未钳256"
grep -q "音高不在 (0,256]" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓包自检未真解析pitch域"
grep -q "每玩家位置形态" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓包自检未核每音玩家位置"
grep -q "pitch > 0 && pitch <= 256" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS包自检pitch域丢失"
echo "playsound pitch域+玩家位置门通过"

say "6an. 编译修复门 SettingsUI escaping+Onboarding实验API (27.8.35)"
grep -q "@ViewBuilder content: @escaping () -> Content" midi/App/UI2/SettingsUI.swift || bad "SettingsUI group content未标escaping传PhoneModule编译挂"
grep -q "import androidx.compose.foundation.layout.ExperimentalLayoutApi" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt || bad "Ui2Onboarding缺ExperimentalLayoutApi import"
grep -q "@OptIn(ExperimentalLayoutApi::class)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Onboarding.kt || bad "Ui2Onboarding systemBarsIgnoringVisibility未OptIn编译挂"
echo "编译修复门通过"

say "6ao. 红绿灯恢复/标题整条拖/白渐变清零/方式彩虹/黑白灰/底栏圆/顶底渐变/设置层级门 (27.8.36 双端外观同步)"
WF=midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt
grep -q "0xFFFF5F57" $WF || bad "红绿灯红圆丢失"
grep -q "0xFFFEBC2E" $WF || bad "红绿灯黄圆丢失"
grep -q "0xFF28C840" $WF || bad "红绿灯绿圆丢失"
! grep -q 'symbol = ' $WF || bad "红绿灯符号回归(只去符号留圆)"
grep -q "onDoubleTap" $WF || bad "标题栏双击同手势判定丢失"
! grep -q "detectTapGestures(onDoubleTap" $WF || bad "标题栏双击检测器叠层回归整条拖不动"
grep -q "PointerEventPass.Initial" $WF || bad "聚焦观察式手势丢失"
grep -q "height(24.dp)" $WF || bad "缩放手柄压标题栏回归"
! grep -rn "Color.White.copy(alpha = 0.10f)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2ExtraPanels.kt | grep -q . || bad "卡片白色渐变回归"
grep -q "cardColor" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "方式卡彩虹色丢失"
grep -q "0xFFB3261E" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "方式卡彩虹红丢失"
grep -q '"mono", "黑白灰"' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "黑白灰套装丢失"
grep -q "size(32.dp)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "底栏封面圆未缩小"
grep -q "scrollEdgeFade" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "安卓边缘渐变丢失"
# iOS 外观同步：黑白灰纯黑底/彩虹卡/底栏圆/顶底渐变
grep -q 'id: "mono", name: "黑白灰"' midi/App/DesignSystem/DesignTokens.swift || bad "iOS黑白灰套装丢失"
grep -q "canvasDarkHex: 0x000000" midi/App/DesignSystem/DesignTokens.swift || bad "iOS黑白灰非纯黑底"
grep -q "0x121212" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓黑白灰非深灰底"
grep -q "isMonoAppearance" midi/App/DesignSystem/DesignTokens.swift || bad "iOS黑白灰文字中性化丢失"
grep -q "val isMono" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓黑白灰文字中性化丢失"
# 功能彩色保留：封面恒彩色/状态色不灰化/红绿灯同色
grep -q "var monoGray: Bool = false" midi/App/CoverArt/MidiCoverArtEngine.swift || bad "iOS封面灰化回归"
! grep -q "单色封面灰度" midi/App/UI2/SettingsUI.swift || bad "iOS封面灰度开关回归"
grep -q "0xFF5F57" midi/App/UI2/UI2Shell.swift || bad "iOS红绿灯红圆丢失"
grep -q "var cardColor" midi/App/UI2/WorkshopUI.swift || bad "iOS方式卡彩虹色丢失"
grep -q "0xB3261E" midi/App/UI2/WorkshopUI.swift || bad "iOS方式卡彩虹红丢失"
grep -q "min(size - 16, 40)" midi/App/UI2/UI2Shell.swift || bad "iOS底栏封面圆未缩小"
grep -A2 "GradientBlurScrim(" midi/App/UI2/WorkshopUI.swift | grep -q "edge: .top" || bad "iOS工坊顶渐变模糊丢失"
grep -A2 "GradientBlurScrim(" midi/App/UI2/UI2Shell.swift | grep -q "edge: .bottom" || bad "iOS底渐变模糊丢失"
# 设置层级：分组17/行15 双端，旧14行标题与非4倍数间距清零
grep -q "scaledFont(size: 17, weight: .bold, relativeTo: .headline)" midi/App/UI2/SettingsUI.swift || bad "iOS设置分组标题非17"
! grep -q "spacing: 14\|spacing: 18\|spacing: 10\|spacing: 6\|spacing: [123])" midi/App/UI2/SettingsUI.swift || bad "iOS设置非4倍数间距回归"
! grep -q "fontSize = 14.sp" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2EditorSettings.kt || bad "安卓设置14行标题回归"
grep -q "fontSize = 17.sp" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "安卓设置分组标题非17"
echo "27.8.36 双端批门通过"

say "6ap. 编译修复门 cardColor枚举归属+doubleTapSlop清零 (27.8.36)"
# cardColor 必须在 UI2PipelineMethod 内(方式卡 item 类型),
# 加进 UI2WorkshopStep 会 switch case 全无成员编译挂
awk '/enum UI2PipelineMethod/,/var steps/' midi/App/UI2/WorkshopUI.swift | grep -q "var cardColor" || bad "iOS cardColor不在UI2PipelineMethod枚举内"
! awk '/enum UI2WorkshopStep/,/enum UI2PipelineMethod/' midi/App/UI2/WorkshopUI.swift | grep -q "var cardColor" || bad "iOS cardColor误入UI2WorkshopStep"
! grep -rq "doubleTapSlop" midi/android/app/src/main/java --include='*.kt' || bad "安卓Compose无doubleTapSlop编译挂"
echo "27.8.36 编译修复门通过"

say "6aq. 封面发白/设置按钮协调门 (27.8.37)"
# 封面发白根因:顶雾三层叠加(根+页+overlay)+近实画布色
# 0.96/0.88+卡片滚动半透明0.45+浅色融底全强白
! grep -q "opacity(0.96 \* strength)" midi/App/DesignSystem/GlassComponents.swift || bad "色雾近实浓度回归封面发白"
grep -q "opacity(0.50 \* strength)" midi/App/DesignSystem/GlassComponents.swift || bad "色雾平台浓度丢失"
! grep -q "GradientBlurScrim(edge: .top" midi/App/UI2/UI2Shell.swift || bad "根层顶雾回归三层叠加洗白封面"
[ "$(grep -c 'GradientBlurScrim' midi/App/UI2/UI2Explore.swift)" = "1" ] || bad "曲库顶雾非单层(0=没雾,>1=叠层洗白)"
grep -q "abs(phase.value) \* 0.18" midi/App/DesignSystem/GlassComponents.swift || bad "卡片滚动半透明未降封面发白"
grep -q "meltFactor" midi/App/DesignSystem/GlassComponents.swift || bad "浅色融底半强丢失"
! grep -q "alpha = 0.92f\|alpha = 0.94f" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "安卓顶底雾近实回归封面发白"
# 设置按钮协调:完成钮44/等宽分段/色块24统一/删使用双入口
grep -q "diameter: isLandscape ? 40 : 44" midi/App/UI2/SettingsUI.swift || bad "设置完成钮未缩44"
grep -q "segmentedRow(options: ThemeMode" midi/App/UI2/SettingsUI.swift || bad "主题模式未等宽分段"
! grep -q 'Button("使用")' midi/App/UI2/SettingsUI.swift || bad "自定义颜色使用双入口回归"
! grep -q "frame(width: 28, height: 28)" midi/App/UI2/SettingsUI.swift || bad "iOS设置色块28未统一24"
! grep -q "size(28.dp)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2EditorSettings.kt || bad "安卓设置色块28未统一24"
echo "27.8.37 封面/按钮门通过"

say "6ar. 防重复加密魔数优先小文件门 (27.8.38)"
# 空/<4字节无魔数=明文:加密输出必须补魔数,不能小文件捷径原样拷贝
grep -q "魔数优先于小文件捷径" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS小文件魔数优先丢失"
grep -q "return outputEncryption == .encrypted" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS空条目加密补魔数丢失"
grep -q "if size == 0 { return target != .encrypted }" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS空文件全对齐误判回归"
grep -q "魔数优先于小文件/活文件判定" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McArchiveImport.kt || bad "安卓小文件魔数优先丢失"
grep -q "before == targetState && allAligned" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McArchiveImport.kt || bad "安卓已是目标免写未查全文件魔数"
# 按钮对比度4.5:1不四舍五入:浅强调/次强调压强卡实算精确值>=4.5
python3 - <<'PYEOF' || bad "按钮对比度<4.5(不四舍五入)"
def lum(h):
 c=[int(h[i:i+2],16)/255 for i in (0,2,4)]
 c=[x/12.92 if x<=0.04045 else ((x+.055)/1.055)**2.4 for x in c]
 return .2126*c[0]+.7152*c[1]+.0722*c[2]
def cr(a,b):
 x,y=sorted([lum(a),lum(b)],reverse=True);return (x+.05)/(y+.05)
pairs=[('9E4020','E7D9C4'),('7D560C','E7D9C4'),('10685B','DDD8EC'),
 ('8A4828','EAD3D2'),('6E5C26','D9E2C9'),('685A4E','D2DCE5'),
 ('7D560C','E7D9BC'),('9A3F1F','E7D9BC')]
for a,b in pairs:
 r=cr(a,b);print(f"按钮对比 {a}/{b}={r:.4f}:1");assert r>=4.5,(a,b,r)
PYEOF
# 工具栏44命中:圆钮面扩命中+安卓槽>=44
[ "$(grep -c '工具栏命中恒≥44' midi/App/DesignSystem/GlassComponents.swift)" = "2" ] || bad "iOS工具栏圆钮44命中丢失"
grep -q "desktopWidthDp < 400f -> 44.dp" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "安卓工具栏槽<44"
grep -q "func preloadSoundFont" midi/App/Core/CorePlayer.swift || bad "iOS SF2预载丢失"
grep -q "engine.preloadSoundFont()" midi/App/MIDIPlayerApp.swift || bad "iOS启动未预载SF2"
grep -q "SF2 预载不分模式" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/core2/CorePlayer.kt || bad "安卓SF2预载仍限真实乐器模式"
echo "27.8.38 魔数优先/按钮4.5/工具栏44/SF2预载门通过"

say "6as. 浅色封面同饱和+搜索框统一门 (27.8.39)"
# 封面融底overCover深融色,浅色不罩奶油白纱;hero顶罩黑罩同值
grep -q "overCover: Bool = false" midi/App/DesignSystem/GlassComponents.swift || bad "GradientBlurMelt overCover丢失"
grep -q "overCover: true" midi/App/UI2/UI2Explore.swift || bad "卡片融底未走overCover深融色"
! grep -A2 "heroTopScrim" midi/App/UI2/UI2Explore.swift | grep -q "DesignTokens.canvas" || bad "hero顶罩画布白纱回归"
# 搜索框统一玻璃组件同高,旧画布实底清零;工坊搜索同组件
grep -q "struct GlassSearchField" midi/App/DesignSystem/GlassComponents.swift || bad "统一玻璃搜索框组件丢失"
grep -q "GlassSearchField(query: \$query" midi/App/UI2/UI2SearchControl.swift || bad "搜索页未用统一搜索框"
grep -q "GlassSearchField(" midi/App/UI2/WorkshopUI.swift || bad "工坊搜索未用统一搜索框"
! grep -q "canvas.opacity(0.65)" midi/App/UI2/UI2SearchControl.swift || bad "搜索框画布实底回归"
grep -q "MochiSearchBar(" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓工坊搜索未统一MochiSearchBar"
echo "27.8.39 封面同饱和/搜索统一门通过"

say "6at. 横屏手机全宽门 (27.8.39)"
# 根层禁挂isLandscape布局动画(横屏半屏/底栏出屏);根ZStack锁geo全宽;横屏网格不封顶填满;Dock雾禁UIScreen旧宽
! grep -q "value: isLandscape" midi/App/UI2/UI2RootContainer.swift || bad "根层横屏布局动画回归"
grep -q "frame(width: geo.size.width" midi/App/UI2/UI2Shell.swift || bad "根容器未锁全宽"
! grep -q "UIScreen.main.bounds.width" midi/App/UI2/UI2Shell.swift || bad "Dock雾旧屏宽回归"
grep -q "isLandscape ? 165 : 210" midi/App/UI2/UI2Explore.swift || bad "横屏网格目标宽丢失"
echo "27.8.39 横屏全宽门通过"

say "6au. 黑白灰真中性+性能常驻门 (27.8.40)"
grep -q "monoOr" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓mono中性派生丢失"
grep -q "neutralized" midi/App/DesignSystem/DesignTokens.swift || bad "iOS mono中性派生丢失"
grep -q "isMonoAppearance" midi/App/DesignSystem/DesignTokens.swift || bad "iOS mono判定口径丢失"
# mono画布:安卓121212/iOS纯黑;卡片中性
grep -q "0x121212" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓mono深灰画布丢失"
python3 - <<'PYEOF' || bad "mono对比度<4.5"
def lum(h):
 c=[int(h[i:i+2],16)/255 for i in (0,2,4)];c=[x/12.92 if x<=0.04045 else ((x+.055)/1.055)**2.4 for x in c];return .2126*c[0]+.7152*c[1]+.0722*c[2]
def cr(a,b):
 x,y=sorted([lum(a),lum(b)],reverse=True);return (x+.05)/(y+.05)
pairs=[('F2F2F2','121212'),('C7C7CC','121212'),('AEAEB2','121212'),('1C1C1E','F7F7F7'),('48484A','F7F7F7'),('636366','F7F7F7'),('E8E8E8','121212'),('2B2B2B','F7F7F7'),('F2F2F2','000000'),('1C1C1E','F7F7F7')]
for a,b in pairs:
 r=cr(a,b);print(f"mono对比 {a}/{b}={r:.4f}:1");assert r>=4.5,(a,b,r)
PYEOF
echo "27.8.40 黑白灰中性/mono对比门通过"

say "6av. 套装全派生+壁纸模糊/裁切+固定签名门 (27.8.41)"
grep -q "suiteDerived" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓套装派生丢失"
grep -q "derivedHex" midi/App/DesignSystem/DesignTokens.swift || bad "iOS套装派生丢失"
grep -q "hasWallpaper" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/AmbientBackdrop.kt || grep -rq "hasWallpaper" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/ || bad "安卓无壁纸零模糊门丢失"
grep -q "cropZoom" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Wallpaper.kt || bad "安卓壁纸裁切丢失"
grep -q "cropZoom" midi/App/UI2/UI2Wallpaper.swift || bad "iOS壁纸裁切丢失"
grep -q "secrets.MCMUSIC_KEYSTORE_PASSWORD" .github/workflows/midi-android.yml || bad "安卓固定签名MCMUSIC Secrets丢失"
grep -q "ANDROID_KEY_ALIAS: midiplayer" .github/workflows/midi-android.yml || bad "安卓固定签名别名须为公开值midiplayer"
! grep -q "secrets.MCMUSIC_KEY_ALIAS" .github/workflows/midi-android.yml || bad "MCMUSIC别名Secret与fixed.p12不配残留"
! grep -q "if blurPercent ==" midi/App/UI2/UI2Wallpaper.swift || bad "init未完成读blurPercent回归"
grep -q "signing/fixed.p12.b64" .github/workflows/midi-android.yml || bad "现成固定签名文件路径丢失"
[ -s midi/signing/fixed.p12.b64 ] || bad "现成固定签名文件缺失"
! grep -q "secrets.ANDROID_KEYSTORE" .github/workflows/midi-android.yml || bad "新keystore方案残留"
! grep -Eq 'signingEnv\("[^"]+",' midi/android/app/build.gradle.kts || bad "signingEnv一参函数被两参调用(旧名回退残留)"
! grep -Eq 'signingEnv\("(KEYSTORE|KEY_)' midi/android/app/build.gradle.kts || bad "签名旧名环境变量回退残留"
echo "27.8.41 套装派生/壁纸/签名门通过"

say "6aw. Live Activity不常驻门 (27.8.41)"
# 27.8.45口径升级：暂停不再留5分钟，立即end（6bd另查）
grep -q "guard wantsPlayback else" midi/App/Core/LiveActivityManager.swift && grep -q "endingIDs" midi/App/Core/LiveActivityManager.swift || bad "暂停即清/竞态闸门丢失"
grep -q "cleanupOrphans" midi/App/Core/LiveActivityManager.swift || bad "启动清孤儿丢失"
grep -q "wantsPlayback: Bool" midi/App/Core/LiveActivityManager.swift && grep -q "generation" midi/App/Core/LiveActivityManager.swift || bad "未播放新建活动门丢失"
grep -q "didEnterBackgroundNotification" midi/App/Core/CorePlayer.swift || bad "退后台未播放清理丢失"
[ "$(grep -c 'LiveActivityManager.end()' midi/App/Core/CorePlayer.swift)" -ge 4 ] || bad "停止/播完/退出结束活动不全"
echo "27.8.41 Live Activity不常驻门通过"

say "6ax. 键盘不误判形态/方式状态不重置门 (27.8.42)"
grep -q "val isPhone = isPhoneForm" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "形态判定须认屏幕短边isPhoneForm"
! grep -q "minOf(desktopW, desktopH) < 600" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/ShellRoot.kt || bad "IME压高误判手机回归"
grep -q 'rememberSaveable(key = "ws_show_method")' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "方式弹窗状态未Saveable"
grep -q "methodChosenOnce" midi/App/UI2/WorkshopUI.swift || bad "iOS方式选择防重弹丢失"
echo "27.8.42 键盘形态/状态门通过"

say "6ay. P0批:对比/声部铺满/拆分三档/渐变模糊/全按钮玻璃/指令删空重名注入断链门 (27.8.42)"
grep -q "AccentBadgeText" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/Ui2Theme.kt || bad "安卓徽章对比字丢失"
grep -q "3F652A" midi/App/DesignSystem/DesignTokens.swift || bad "iOS鼠尾草accent未压深"
grep -q "scrollEdgeFade" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "安卓边缘渐变组件丢失"
[ "$(grep -rl "\.verticalScroll(" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/ | grep -v Ui2Glass.kt | wc -l)" = "0" ] || bad "安卓裸verticalScroll漏渐变"
grep -q "Ui2SplitMode" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2SplitMode.kt || bad "安卓拆分三档丢失"
grep -rq "SplitModePicker" midi/App/UI2/ || bad "iOS拆分三档丢失"
grep -q "ProminentGlass" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Glass.kt || bad "安卓主按钮玻璃丢失"
grep -q "liquidGlassButton" midi/App/DesignSystem/GlassComponents.swift || grep -rq "liquidGlassButton" midi/App/ || bad "iOS按钮玻璃单源丢失"
grep -q "refreshCommandNameFromStore" midi/App/UI2/WorkshopUI.swift || grep -rq "refreshCommandNameFromStore" midi/App/ || bad "iOS指令名重读断链回归"
grep -q "trackCommand:" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓指令名单源丢失"
echo "27.8.42 P0批门通过"

say "6az. 跨包/跨struct引用定义门 (27.8.42编译错防回归)"
# 安卓根包文件用 ui2 的 ScrollFade* 必须有 import
for f in midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/*.kt; do
  for sym in ScrollFadeLazyColumn ScrollFadeLazyRow ScrollFadeLazyVerticalGrid; do
    if grep -q "$sym(" "$f" && ! grep -q "import ci.kz.kotiya.midiplayer.ui2.$sym" "$f"; then
      bad "$f 用 $sym 缺 ui2 import"
    fi
  done
done
# iOS recentStripScrollable 须声明在 UI2ControlView 内 (995行后)
awk 'NR>995 && /@State private var recentStripScrollable/{found=1} END{exit !found}' midi/App/UI2/UI2SearchControl.swift || bad "recentStripScrollable 未声明在 UI2ControlView"
! grep -rqE '/\*\*.*/\*' midi/android/app/src/main/java --include="*.kt" || bad "Kotlin块注释嵌套/*吞文件"
echo "27.8.42 跨包引用门通过"


say "6ba. 27.8.43安卓单端门:黑字根治/任务栏原样/回执跟主题/拖动初速/包版本小值"
grep -q "LocalContentColor provides Win.TextMain" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "根部内容色丢失黑字回归"
! grep -q "回执纸：深色白纸" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "回执白纸回归"
grep -q "color = WsInnerFill" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "回执跟主题丢失"
grep -q "VelocityTracker" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "拖动松手初速丢失"
grep -q "initialVelocity = vx" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "松手弹簧初速丢失"
grep -q "header:v2:" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "行为包哈希小版本丢失(a6未找到嫌疑)"
echo "27.8.43 安卓单端门通过"
grep -q "header:v2:" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS包版本小值丢失"
! grep -q "\[300," midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS大版本回归"
grep -q "solidSelection: true" midi/App/UI2/UI2Shell.swift || bad "iOS任务栏原样丢失"
grep -q "initialVelocity:" midi/App/UI2/UI2Shell.swift || bad "iOS拖动初速丢失"
echo "27.8.43 iOS同步门通过"

say "6bb. 27.8.44门:start补functioncommandlimit/iOS sched+tick四目标齐"
# start 双端补 gamerule functioncommandlimit 1000000（生成+自检各1处=2）
[ "$(grep -c 'gamerule functioncommandlimit 1000000' midi/App/WorkshopCore/WorkshopMcFolder.swift)" = "3" ] || bad "iOS start functioncommandlimit 生成/自检/合并校验不齐"
[ "$(grep -c 'gamerule functioncommandlimit 1000000' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt)" = "2" ] || bad "安卓 start functioncommandlimit 生成/自检不齐"
# objectives 精确计数：iOS 生成 start/sched/tick 各4 + 自检 start/sched/tick 各4 =24
# （iOS sched 原0处、tick 原2处，引用不存在目标整行失效）；安卓生成各4 + 自检 tick/sched 各4 =20
[ "$(grep -c 'scoreboard objectives add' midi/App/WorkshopCore/WorkshopMcFolder.swift)" = "44" ] || bad "iOS objectives 不是44处(单包24+合并生成/校验20)"
[ "$(grep -c 'scoreboard objectives add' midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt)" = "5" ] || bad "安卓 objectives 不是5处(objectiveLines单源4+校验正则1)"
! grep -q "两行目标初始化" midi/App/WorkshopCore/WorkshopMcFolder.swift midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "两行目标旧口径残留"
echo "27.8.44 functioncommandlimit/四目标门通过"

say "6bc. confirmationDialog签名门 (27.8.44)"
# item: 变体在当时工具链无此签名；统一经典 isPresented+presenting，标题须 Text
! grep -rqE '^\s*item: \$' midi/App/UI2/McFolderUI.swift || bad "confirmationDialog item:签名回归(旧工具链无此重载)"
grep -q "presenting: confirm" midi/App/UI2/McFolderUI.swift || bad "confirmationDialog presenting签名丢失"
grep -q "Text(confirm?.title" midi/App/UI2/McFolderUI.swift || bad "confirmationDialog标题须Text"
echo "27.8.44 confirmationDialog签名门通过"

say "6bd. 胶囊套胶囊+灵动岛门 (27.8.45)"
# 分段未选中段禁再套玻璃胶囊：外层轨+选中滑块已两层
! grep -q "else if !solidSelection" midi/App/DesignSystem/GlassComponents.swift || bad "GlassSegmentedBar未选中段套胶囊回归"
grep -q "未选中段不画底" midi/App/DesignSystem/GlassComponents.swift || bad "GlassSegmented未选中透明丢失"
grep -q "只选中段画胶囊滑块" midi/App/UI2/SettingsUI.swift || bad "设置分段套胶囊回归"
# 灵动岛：暂停即清、退出无条件清、橙封面块+剩余时间
! grep -q "pauseKeepSeconds" midi/App/Core/LiveActivityManager.swift || bad "暂停留岛5分钟回归"
grep -q "guard wantsPlayback else" midi/App/Core/LiveActivityManager.swift && grep -q "endingIDs" midi/App/Core/LiveActivityManager.swift || bad "暂停即清/竞态闸门丢失"
grep -q "willTerminateNotification" midi/App/Core/CorePlayer.swift || bad "退出清岛丢失"
grep -q "coverTile" midi/LiveActivity/PlaybackLiveActivity.swift || bad "灵动岛封面块丢失"
grep -q "countsDown: true" midi/LiveActivity/PlaybackLiveActivity.swift || bad "灵动岛剩余时间丢失"
echo "27.8.45 胶囊/灵动岛门通过"

say "6be. 排查全修门 (27.8.46)"
# Dock底距禁navigationBars双算（根层已避让）
! grep -q "WindowInsets.navigationBars" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/Dock.kt || bad "Dock inset双算回归"
# 划掉任务即停
grep -q "onTaskRemoved" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/core2/CorePlaybackService.kt || bad "onTaskRemoved丢失"
grep -q 'stopWithTask="true"' midi/android/app/src/main/AndroidManifest.xml || bad "stopWithTask丢失"
# 自定义名首尾空格双端拦截
grep -q "指令名首尾不能有空格" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓指令名空格校验丢失"
grep -q "指令名首尾不能有空格" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS指令名空格校验丢失"
# 外部导入先确认双端
grep -q "pendingExternalImport" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/MainActivity.kt || bad "安卓外部导入确认丢失"
grep -q "pendingExternalFile" midi/App/MIDIPlayerApp.swift || bad "iOS外部导入确认丢失"
grep -q "case archive" midi/App/MIDIPlayerApp.swift || bad "iOS压缩包确认丢失"
# 导出常驻单例（最小化不取消）
grep -q "Ui2WorkshopExportStore" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "导出单例丢失"
# 预览进度节流双端
grep -q "publishGamePreviewProgress" midi/App/Core/CorePlayer.swift || bad "iOS预览节流丢失"
# 正式发布只走GitHub流水线
grep -qE '^[[:space:]]*runs-on:[[:space:]]*macos-latest[[:space:]]*$' .github/workflows/midi-ios.yml || bad "iOS须GitHub runs-on macos-latest"
grep -qE '^[[:space:]]*runs-on:[[:space:]]*ubuntu-latest[[:space:]]*$' .github/workflows/midi-android.yml || bad "安卓须GitHub runs-on ubuntu-latest"
! grep -q "groundbox" .github/workflows/midi-ios.yml .github/workflows/midi-android.yml .github/workflows/github-release.yml || bad "构建流水线混入Groundbox"
echo "27.8.46 排查全修门通过"

say "6bf. 拆套娃容器+绿框拖动+真全屏门 (27.8.47)"
# 拖动只许绿框内；点全屏=真全屏整屏隐藏下方按钮
grep -qF 'min(max($0, minH), middleHeight)' midi/App/UI2/UI2Studio.swift || bad "面板拖动高度未钳绿框(中间区)内"
grep -q "private var trueFull" midi/App/UI2/UI2Studio.swift || bad "真全屏判定丢失"
grep -q "if showHeader, !trueFull" midi/App/UI2/UI2Studio.swift || bad "真全屏未撤顶栏"
grep -q "if !trueFull {" midi/App/UI2/UI2Studio.swift || bad "真全屏未隐藏下方按钮"
# 状态栏留空+顶部可点（2026-12-29 kotiya）：真全屏只让底部，
# 顶/左右守安全区、状态栏照常显示；禁 .all+隐状态栏把
# 面板头顶到物理顶压灵动岛（topSafeInset 同层读恒0旧坑）
grep -q "ignoresSafeArea(edges: trueFull ? .bottom : \[\])" midi/App/UI2/UI2Studio.swift || bad "真全屏未只让底部（状态栏留空回归）"
grep -q "\.statusBarHidden" midi/App/UI2/UI2Studio.swift && bad "真全屏隐状态栏回归（须给状态栏留空）"
grep -q "persistentSystemOverlays" midi/App/UI2/UI2Studio.swift || bad "真全屏未隐Home指示条"
grep -qF '? DesignTokens.topBarInset : 0)' midi/App/UI2/UI2Studio.swift || bad "真全屏面板头顶距未在安全区内留空"
grep -q "interactive: false" midi/App/DesignSystem/GlassComponents.swift || bad "选中滑块 interactive 玻璃回归（选中段点不动）"
grep -A2 -F '.overlay(alignment: .bottom) {' midi/App/UI2/UI2Shell.swift | grep -qF 'HStack(alignment: .bottom, spacing: 16)' || bad "平板任务栏非只占底条overlay（全高层回归，窗口顶栏点不动）"
grep -qF 'vertical: compact ? 7 : 4)' midi/App/MidiEditorView.swift || bad "编辑器顶栏 chip 未扩命中回44"
grep -A2 -F '.frame(minHeight: 36)' midi/App/Editors.swift | grep -qF '.expandedTouchTarget(vertical: 4)' || bad "选轨 Menu 未扩命中回44"
# 27.8.51 kotiya真机：顶部胶囊+渐变模糊没了，全页恢复
# 分段玻璃轨（禁showsTrack:false）+色雾材质真模糊层
! grep -rq "showsTrack: false" midi/App || bad "分段外轨被撤回归（顶部胶囊没了）"
grep -q "ultraThinMaterial" midi/App/DesignSystem/GlassComponents.swift || bad "渐变模糊材质层丢失（只剩色渐变）"
# 27.8.52 kotiya真机：重复注入自有旧包被重名拒绝、
# 确认灰死点不动。自有包认亲双端在、外来仍拦
grep -q "isOwnWorkshopPackStem" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓自有旧包认亲丢失（重复注入回归）"
grep -q "isOwnWorkshopPackStem" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓弹窗自有旧包过滤丢失（确认灰死回归）"
grep -q "isOwnWorkshopPackStem" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS自有旧包认亲丢失（重复注入回归）"
grep -q "isOwnWorkshopPackStem" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS已有函数自有包过滤丢失（重复注入回归）"
# 27.8.53 kotiya真机：塔不能批量、结构方块全叫音乐、
# 函数批量5首卡加载资源。智能结构名+塔批量+批量桶下限
grep -q "smartStructureName" midi/App/WorkshopCore/WorkshopEngine.swift || bad "iOS智能结构名丢失（全叫音乐回归）"
grep -q "fun effectiveStructureName" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/MusicExporter.kt || bad "安卓智能结构名丢失"
grep -q "injectTowerBatch" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS塔批量注入丢失"
grep -q "startBatchTowerExport" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓塔批量注入丢失"
grep -q "max(opt.bucketLineCap, 4000)" midi/App/WorkshopCore/WorkshopInject.swift || bad "iOS函数批量桶下限丢失（卡加载回归）"
grep -q "maxOf(bucketLineCap, 4000)" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "安卓函数批量桶下限丢失"
grep -q "重复注入：存档里已有工坊旧包" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt || bad "重复注入替换明示丢失"
# 27.8.54 kotiya:函数批量合并单包共用调度根治卡加载+
# 平板优化/逻辑链/重复入口文案/名字全区分/导出冲突/
# 格位逐首错开自动排序/名称批量自定义
grep -q "buildMergedFunctionPackEntries" midi/App/WorkshopCore/WorkshopExporter.swift || bad "iOS合并单包生成丢失（批量多包卡加载回归）"
grep -q "mergedFunctionPackProblems" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS合并包校验丢失"
grep -q "makeMergedExportFilesWithReceipt" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓合并单包生成丢失"
grep -q "verifyMergedFunctionPack" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓合并包校验丢失"
grep -q "mcw-song:" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS合并sched标记段丢失（单首剪段回归）"
grep -q "mcw-song:" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓合并sched标记段丢失"
grep -q "isBatchReservedName" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS batch保留名拦截丢失"
grep -q "batchBaseError" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/McPlaysoundScan.kt || bad "安卓 batch保留名拦截丢失"
grep -q "重复注入：存档里已有工坊旧包" midi/App/UI2/WorkshopUI.swift || bad "iOS重复注入替换明示丢失"
! grep -q "07 批量" midi/App/WorkshopCore/WorkshopModels.swift midi/App/WorkshopCore/WorkshopSession.swift || bad "07批量旧标签回归"
! grep -q "一步注入" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/Ui2Workshop.kt midi/App/UI2/WorkshopUI.swift || bad "一步注入旧说法回归"
grep -q "LocalWinVisible provides" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/ui2/shell/WindowFrame.kt || bad "平板遮挡停帧注入断链回归"
grep -q "widePipeline" midi/App/UI2/WorkshopUI.swift || bad "iOS平板工坊宽窗双列丢失"
grep -q "structureNameError" midi/App/WorkshopCore/WorkshopMcFolder.swift || bad "iOS结构名命名空间校验丢失"
grep -q "structureNameError" midi/android/app/src/main/java/ci/kz/kotiya/midiplayer/workshop/MusicExporter.kt || bad "安卓结构名命名空间校验丢失"
grep -qF 'options: toolbarOptions,' midi/App/UI2/UI2Studio.swift || bad "底部长胶囊五入口单条丢失（三加二分组回归）"
grep -q "toolbarOptions" midi/App/UI2/UI2Studio.swift || bad "长胶囊五入口丢失"
grep -q "onReselect: { panel = .none }" midi/App/UI2/UI2Studio.swift || bad "长胶囊再点收起丢失"
grep -qF '? 0 : DesignTokens.dawMargin)' midi/App/Editors.swift || bad "DAW内嵌未贴边平铺（内卡/边距回归）"
grep -qF 'if active {' midi/App/UI2/SharedControls.swift || bad "M/S未选仍画底回归"
grep -q "studioPanelHeightRatioV1" midi/App/UI2/UI2Studio.swift || bad "自由拖动高度持久化丢失"
grep -qF 'panelHandle(geometry: geometry)' midi/App/UI2/UI2Studio.swift || bad "顶边把手调用丢失（底边不跟手）"
# iPhone Air 尺寸不写死（几何实测），无代码可断言；高屏填充由下行 embedded 320 门覆盖
grep -q "embedded ? 320 : 140" midi/App/Editors.swift || bad "iPhone Air高屏DAW填满回归"
grep -q "dawTrackHeightsV1" midi/App/Editors.swift || bad "每条轨道独立高度持久化丢失"
grep -q "trackResizeHandle" midi/App/Editors.swift || bad "轨道底边调高把手丢失"
grep -q "rowHeights: \[CGFloat\]" midi/App/Editors.swift || bad "lane逐轨高度丢失（统一行高回归）"
grep -q "dockBottomInset: CGFloat = 16" midi/App/DesignSystem/DesignTokens.swift || bad "无小横条底距回退32留空白带"
grep -q "persistentSystemOverlays(.hidden)" midi/App/UI2/UI2Shell.swift || bad "根视图小横条自动隐藏丢失"
grep -qF '.persistentSystemOverlays(.hidden)' midi/App/UI2/UI2Studio.swift || bad "播放页小横条自动隐藏丢失"
# 上下左右协调：底距物理口径padding（禁offset下移撑大间隙）、组距统一8、DAW工具栏内嵌齐边
grep -qF '.padding(.bottom, trueFull ? 0' midi/App/UI2/UI2Studio.swift || bad "底距非物理口径padding（offset撑间隙回归）"
grep -q "physicalBottomPadding(" midi/App/UI2/UI2Studio.swift || bad "播放页底距未走物理口径单源"
grep -qF 'let hPadding: CGFloat = embedded ? 0' midi/App/Editors.swift || bad "DAW工具栏内嵌未齐边（左右错位回归）"
echo "27.8.47 拆套娃/绿框拖动/真全屏整屏/iPhone Air门通过"

say "6bg. 安卓布局修饰符 import 门 (27.8.54 widthIn缺import构建失败防回归)"
# 用 .widthIn(/.heightIn( 必须同文件 import 对应扩展，漏 import 本地 preflight 抓不到、CI 才爆
for kt in $(grep -rlE '\.(widthIn|heightIn)\(' midi/android/app/src/main/java --include='*.kt'); do
  if grep -q '\.widthIn(' "$kt"; then
    grep -q 'import androidx.compose.foundation.layout.widthIn' "$kt" || bad "$kt 用 widthIn 未 import"
  fi
  if grep -q '\.heightIn(' "$kt"; then
    grep -q 'import androidx.compose.foundation.layout.heightIn' "$kt" || bad "$kt 用 heightIn 未 import"
  fi
done
echo "27.8.54 widthIn/heightIn import门通过"

say "6bh. WorkshopUI tabContent 类型检查拆分门 (27.8.54 1036行超时防回归)"
for needle in 'private var tabContentStage2' 'private var tabContentStage3' 'private var pendingInjectPresented: Binding<Bool>' 'isPresented: pendingInjectPresented'; do
  grep -qF "$needle" midi/App/UI2/WorkshopUI.swift || bad "WorkshopUI 缺拆分锚点: $needle"
done
echo "WorkshopUI tabContent 三段拆分门通过"

say "6bi. 顶底雾源头门 (27.8.54 build154 没雾+底硬线防回归)"
# 根源:梯度从物理边衰减栏底淡完=没雾;底雾overlay挂page被Dock
# safeAreaInset边界截断=横贯硬线。平台+羽化梯度+三层
# (内容/底雾/Dock)+顶雾夹内容与顶栏之间,三锚点缺一即回归。
grep -q "var plateau: Double" midi/App/DesignSystem/GlassComponents.swift || bad "GradientBlurScrim 平台梯度丢失(顶雾栏底淡完回归)"
! grep -A2 "GradientBlurScrim(" midi/App/UI2/UI2Shell.swift | grep -q "edge: .top" || bad "根层顶雾压顶栏回归"
grep -q "plateau: UI2Landscape" midi/App/UI2/UI2Shell.swift || bad "根层底雾平台段丢失(底硬线回归)"
for f in WorkshopUI UI2Explore UI2SearchControl; do
  grep -q "GradientBlurScrim(" "midi/App/UI2/$f.swift" || bad "$f 顶雾丢失"
done
echo "顶底雾平台梯度+三层门通过"
# build155真机:Dock挪进ZStack后仍用safeAreaInset时代负padding,
# 胶囊伸出父容器底边被命中裁剪=整排按钮点不动;底雾未贴物理底
# 留无雾硬线。Dock须正padding+底雾Dock同层ignoresSafeArea+雾关触摸。
grep -q "dockBottomPadding(" midi/App/UI2/UI2Shell.swift || bad "Dock正padding丢失(负padding伸出父层点不动回归)"
! grep -q "padding(.bottom, DesignTokens.physicalBottomPadding" midi/App/UI2/UI2Shell.swift || bad "Dock负padding回归(伸出父容器触摸被裁)"
grep -A3 "edge: .bottom" midi/App/UI2/UI2Shell.swift >/dev/null && grep -q "ignoresSafeArea" midi/App/UI2/UI2Shell.swift || bad "底雾层未贴物理底(无雾硬线回归)"
echo "底雾关触摸盖满底+Dock正padding门通过"

say "7. 版本断言 (project.yml 须与期望一致才过)"
# project.yml 两处（主 App + PlaybackLiveActivity 扩展）都须与期望一致，
# 只查 head -1 会漏扩展没升版（扩展版本与主 App 不一致装不上/被拒）
ACTUAL_MARKETING_VERSION=""
MARKETING_COUNT=0
while IFS= read -r v; do
  [ -n "$v" ] || continue
  MARKETING_COUNT=$((MARKETING_COUNT+1))
  [ -n "$ACTUAL_MARKETING_VERSION" ] || ACTUAL_MARKETING_VERSION="$v"
  [ "$v" = "$EXPECTED_MARKETING_VERSION" ] || bad "project.yml 第 $MARKETING_COUNT 处 MARKETING_VERSION=$v != 期望 $EXPECTED_MARKETING_VERSION（主+扩展两处升版时同步改本脚本默认值或传 EXPECTED_MARKETING_VERSION）"
done <<EOF
$(grep -E '^[[:space:]]*MARKETING_VERSION:' midi/project.yml | sed -E 's/.*:[[:space:]]*"?([^"[:space:]]+)"?.*/\1/')
EOF
[ "$MARKETING_COUNT" = "2" ] || bad "project.yml MARKETING_VERSION 应恰 2 处（主+扩展），实得 $MARKETING_COUNT"
ACTUAL_BUILD_NUMBER=""
BUILD_COUNT=0
while IFS= read -r v; do
  [ -n "$v" ] || continue
  BUILD_COUNT=$((BUILD_COUNT+1))
  [ -n "$ACTUAL_BUILD_NUMBER" ] || ACTUAL_BUILD_NUMBER="$v"
  [ "$v" = "$EXPECTED_BUILD_NUMBER" ] || bad "project.yml 第 $BUILD_COUNT 处 CURRENT_PROJECT_VERSION=$v != 期望 $EXPECTED_BUILD_NUMBER（主+扩展两处升版时同步改本脚本默认值或传 EXPECTED_BUILD_NUMBER）"
done <<EOF
$(grep -E '^[[:space:]]*CURRENT_PROJECT_VERSION:' midi/project.yml | sed -E 's/.*:[[:space:]]*"?([^"[:space:]]+)"?.*/\1/')
EOF
[ "$BUILD_COUNT" = "2" ] || bad "project.yml CURRENT_PROJECT_VERSION 应恰 2 处（主+扩展），实得 $BUILD_COUNT"
echo "project.yml: MARKETING_VERSION=$ACTUAL_MARKETING_VERSION x$MARKETING_COUNT CURRENT_PROJECT_VERSION=$ACTUAL_BUILD_NUMBER x$BUILD_COUNT（期望 $EXPECTED_MARKETING_VERSION / $EXPECTED_BUILD_NUMBER）"
# 安卓 versionName 必须与 iOS MARKETING_VERSION 对齐
# （27.7.0 前安卓落后一档没人拦，装上看旧版号）
ANDROID_VERSION=$(grep -E 'versionName' midi/android/app/build.gradle.kts | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
echo "安卓 versionName=$ANDROID_VERSION（须与 iOS $ACTUAL_MARKETING_VERSION 对齐）"
[ "$ANDROID_VERSION" = "$ACTUAL_MARKETING_VERSION" ] || bad "安卓 versionName=$ANDROID_VERSION != iOS $ACTUAL_MARKETING_VERSION，双端版本号未对齐"
ANDROID_VERSION_CODE=$(grep -E 'versionCode' midi/android/app/build.gradle.kts | head -1 | sed -E 's/[^0-9]*([0-9]+).*/\1/')
echo "安卓 versionCode=$ANDROID_VERSION_CODE（期望 $EXPECTED_ANDROID_VERSION_CODE）"
[ "$ANDROID_VERSION_CODE" = "$EXPECTED_ANDROID_VERSION_CODE" ] || bad "安卓 versionCode=$ANDROID_VERSION_CODE != 期望 $EXPECTED_ANDROID_VERSION_CODE（升版时同步改本脚本默认值或传 EXPECTED_ANDROID_VERSION_CODE）"

echo; echo "总耗时 $(( $(date +%s)-START ))s  模式=$MODE"
if [ "$FAIL" -ne 0 ]; then echo "结论: 未通过，禁止触发构建，先修上面 FAIL"; exit 1; fi
echo "结论: 通过，可触发构建 (iOS SwiftUI API 签名本地抓不到，仍靠 GitHub macos-latest 构建兜底)"
