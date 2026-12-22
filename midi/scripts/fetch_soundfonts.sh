#!/usr/bin/env bash
# 下载音色库到目标目录并校验 SHA-256（大二进制不提交进仓库）。
# 用法：
#   fetch_soundfonts.sh <目标目录>        只取随包的 TimGM6mb（CI 构建用）
#   fetch_soundfonts.sh --all <目标目录>  三套全取（生成 soundfonts Release 附件用）
# GeneralUser GS / FluidR3 Mono 自 26.3.6 起不随包，App 内按需下载
# （GitHub Release soundfonts-v1 附件，SHA-256 写死在双端代码里）。
# 目标文件已存在且校验通过则跳过下载（配合 actions/cache 提速）。
set -euo pipefail
ALL=0
if [ "${1:-}" = "--all" ]; then ALL=1; shift; fi
DEST="${1:?usage: fetch_soundfonts.sh [--all] <dest-dir>}"
mkdir -p "$DEST"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

sha_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

check() {
  local actual
  actual="$(sha_of "$1")"
  if [ "$actual" != "$2" ]; then
    echo "SHA-256 mismatch: $1" >&2
    echo "  expected $2" >&2
    echo "  actual   $actual" >&2
    return 1
  fi
  echo "$1: OK"
}

cached() { [ -f "$1" ] && [ "$(sha_of "$1")" = "$2" ]; }

if [ "$ALL" = 1 ]; then
  if cached "$DEST/GeneralUser-GS.sf2" \
      9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe; then
    echo "GeneralUser-GS.sf2: cached, skip"
  else
    curl -L --fail -o "$DEST/GeneralUser-GS.sf2" \
      https://raw.githubusercontent.com/mrbumpy409/GeneralUser-GS/684543d5e5efaef08d02be50dcda8d552478fa60/GeneralUser-GS.sf2
    check "$DEST/GeneralUser-GS.sf2" \
      9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe
  fi
  if cached "$DEST/FluidR3Mono_GM.sf2" \
      0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb; then
    echo "FluidR3Mono_GM.sf2: cached, skip"
  else
    curl -L --fail -o "$TMP/FluidR3Mono_GM.sf3" \
      https://raw.githubusercontent.com/musescore/MuseScore/2.1/share/sound/FluidR3Mono_GM.sf3
    check "$TMP/FluidR3Mono_GM.sf3" \
      cfcd66d89e8386823400eca64934b14fbea7bf48ba1f00d21189af1262794ec2
    command -v ffmpeg >/dev/null 2>&1 || {
      echo "ffmpeg is required to convert FluidR3Mono SF3 to SF2" >&2; exit 1; }
    python3 "$SCRIPT_DIR/sf3_to_sf2.py" "$TMP/FluidR3Mono_GM.sf3" \
      "$DEST/FluidR3Mono_GM.sf2"
    SIZE="$(wc -c < "$DEST/FluidR3Mono_GM.sf2" | tr -d ' ')"
    if [ "$SIZE" != "79518842" ]; then
      echo "FluidR3Mono_GM.sf2 size $SIZE != 79518842" >&2; exit 1
    fi
    check "$DEST/FluidR3Mono_GM.sf2" \
      0fc912917105c6ade23a33688e7025e64bea0b3303083c181672a1f7ece2fddb
  fi
fi

# TimGM6mb 1.3（Debian 源码包，GPL-2）——唯一随包音色库
if cached "$DEST/TimGM6mb.sf2" \
    c5378b62028c920cb11e4803327983fee2f2cdff5dc89c708e39da417e51c854; then
  echo "TimGM6mb.sf2: cached, skip"
else
  curl -L --fail -o "$TMP/timgm6mb.tar.gz" \
    http://deb.debian.org/debian/pool/main/t/timgm6mb-soundfont/timgm6mb-soundfont_1.3.orig.tar.gz
  check "$TMP/timgm6mb.tar.gz" \
    af8f3a00e416dfb262bcaa904a1c84df04a51b72bbc1313aed012bc754bdf99b
  tar xzf "$TMP/timgm6mb.tar.gz" -C "$TMP"
  cp "$TMP/timgm6mb-soundfont_1.3/TimGM6mb.sf2" "$DEST/TimGM6mb.sf2"
  check "$DEST/TimGM6mb.sf2" \
    c5378b62028c920cb11e4803327983fee2f2cdff5dc89c708e39da417e51c854
fi

ls -lh "$DEST"/*.sf2
