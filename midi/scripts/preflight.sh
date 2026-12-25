#!/usr/bin/env bash
# MC音乐工坊推前检查：本地先过，CI 只出包不当试错编译器。
# 用法: midi/scripts/preflight.sh [quick|full]   quick≈10秒(模式+Swift解析+C++), full≈2分钟(+安卓全量Kotlin编译)
# 入仓版（2026-12-25 v27.5.0 修复批 W6）：以仓外 ~/workspace/mc-takeover-20261223/preflight.sh 为底移植，
# 增补版本断言、删授权残留 grep、UI2EditorView/RollWindowView 残留 grep。
# 局限明写：Linux 无 Apple SDK，swiftc -parse 只抓语法，抓不到 SwiftUI API 签名/类型错误，
# SwiftUI API 签名靠 Groundbox（groundbox-macos-6vcpu）首跑兜底；preflight 全过不等于 iOS 能编译过。
# 期望版本可用环境变量覆盖（发版时同步改默认值）：EXPECTED_MARKETING_VERSION / EXPECTED_BUILD_NUMBER
set -u
MODE="${1:-quick}"
# 仓库根按脚本位置推导（midi/scripts/ 上两级），不写死本机路径；PREFLIGHT_REPO 可覆盖
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${PREFLIGHT_REPO:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
TOOLS="${PREFLIGHT_TOOLS:-$HOME/workspace/tools}"
EXPECTED_MARKETING_VERSION="${EXPECTED_MARKETING_VERSION:-27.8.2}"
EXPECTED_BUILD_NUMBER="${EXPECTED_BUILD_NUMBER:-100}"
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

say "7. 版本断言 (project.yml 须与期望一致才过)"
ACTUAL_MARKETING_VERSION=$(grep -E '^[[:space:]]*MARKETING_VERSION:' midi/project.yml | head -1 | sed -E 's/.*:[[:space:]]*"?([^"[:space:]]+)"?.*/\1/')
ACTUAL_BUILD_NUMBER=$(grep -E '^[[:space:]]*CURRENT_PROJECT_VERSION:' midi/project.yml | head -1 | sed -E 's/.*:[[:space:]]*"?([^"[:space:]]+)"?.*/\1/')
echo "project.yml: MARKETING_VERSION=$ACTUAL_MARKETING_VERSION CURRENT_PROJECT_VERSION=$ACTUAL_BUILD_NUMBER（期望 $EXPECTED_MARKETING_VERSION / $EXPECTED_BUILD_NUMBER）"
[ "$ACTUAL_MARKETING_VERSION" = "$EXPECTED_MARKETING_VERSION" ] || bad "MARKETING_VERSION=$ACTUAL_MARKETING_VERSION != 期望 $EXPECTED_MARKETING_VERSION（升版时同步改本脚本默认值或传 EXPECTED_MARKETING_VERSION）"
[ "$ACTUAL_BUILD_NUMBER" = "$EXPECTED_BUILD_NUMBER" ] || bad "CURRENT_PROJECT_VERSION=$ACTUAL_BUILD_NUMBER != 期望 $EXPECTED_BUILD_NUMBER（升版时同步改本脚本默认值或传 EXPECTED_BUILD_NUMBER）"
# 安卓 versionName 必须与 iOS MARKETING_VERSION 对齐
# （27.7.0 前安卓落后一档没人拦，装上看旧版号）
ANDROID_VERSION=$(grep -E 'versionName' midi/android/app/build.gradle.kts | head -1 | sed -E 's/.*"([^"]+)".*/\1/')
echo "安卓 versionName=$ANDROID_VERSION（须与 iOS $ACTUAL_MARKETING_VERSION 对齐）"
[ "$ANDROID_VERSION" = "$ACTUAL_MARKETING_VERSION" ] || bad "安卓 versionName=$ANDROID_VERSION != iOS $ACTUAL_MARKETING_VERSION，双端版本号未对齐"

echo; echo "总耗时 $(( $(date +%s)-START ))s  模式=$MODE"
if [ "$FAIL" -ne 0 ]; then echo "结论: 未通过，禁止触发构建，先修上面 FAIL"; exit 1; fi
echo "结论: 通过，可触发构建 (iOS SwiftUI API 签名本地抓不到，仍靠 Groundbox 快跑兜底)"
