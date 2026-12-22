#!/usr/bin/env bash
# 下载三套内置 GM 音色库到目标目录并校验 SHA-256（不把大二进制提交进仓库）。
# 用法：fetch_soundfonts.sh <目标目录>
#   GeneralUser GS  —— 作者仓库固定 commit（自有许可证，允许随软件分发）
#   FluidR3 Mono GM —— MuseScore 2.1 标签的 SF3（MIT），本地解码转 SF2
#   TimGM6mb        —— Debian 源码包（GPL-2，许可证随包附带）
set -euo pipefail
DEST="${1:?usage: fetch_soundfonts.sh <dest-dir>}"
mkdir -p "$DEST"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

check() { # file sha256
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$2  $1" | sha256sum -c -
  else
    echo "$2  $1" | shasum -a 256 -c -
  fi
}

# GeneralUser GS v2.0.3
curl -L --fail -o "$DEST/GeneralUser-GS.sf2" \
  https://raw.githubusercontent.com/mrbumpy409/GeneralUser-GS/684543d5e5efaef08d02be50dcda8d552478fa60/GeneralUser-GS.sf2
check "$DEST/GeneralUser-GS.sf2" \
  9575028c7a1f589f5770fccc8cff2734566af40cd26ed836944e9a5152688cfe

# FluidR3 Mono GM（SF3 -> SF2，采样率封顶 22050Hz）
curl -L --fail -o "$TMP/FluidR3Mono_GM.sf3" \
  https://raw.githubusercontent.com/musescore/MuseScore/2.1/share/sound/FluidR3Mono_GM.sf3
check "$TMP/FluidR3Mono_GM.sf3" \
  cfcd66d89e8386823400eca64934b14fbea7bf48ba1f00d21189af1262794ec2
command -v ffmpeg >/dev/null 2>&1 || {
  echo "ffmpeg is required to convert FluidR3Mono SF3 to SF2" >&2; exit 1; }
python3 "$SCRIPT_DIR/sf3_to_sf2.py" "$TMP/FluidR3Mono_GM.sf3" \
  "$DEST/FluidR3Mono_GM.sf2"
# 转换结果字节数固定（ffmpeg 版本差异只影响采样数值不影响帧数口径时仍应一致）
SIZE="$(wc -c < "$DEST/FluidR3Mono_GM.sf2" | tr -d ' ')"
if [ "$SIZE" != "79518842" ]; then
  echo "FluidR3Mono_GM.sf2 size $SIZE != 79518842" >&2; exit 1
fi

# TimGM6mb 1.3（Debian 源码包）
curl -L --fail -o "$TMP/timgm6mb.tar.gz" \
  http://deb.debian.org/debian/pool/main/t/timgm6mb-soundfont/timgm6mb-soundfont_1.3.orig.tar.gz
check "$TMP/timgm6mb.tar.gz" \
  af8f3a00e416dfb262bcaa904a1c84df04a51b72bbc1313aed012bc754bdf99b
tar xzf "$TMP/timgm6mb.tar.gz" -C "$TMP"
cp "$TMP/timgm6mb-soundfont_1.3/TimGM6mb.sf2" "$DEST/TimGM6mb.sf2"
check "$DEST/TimGM6mb.sf2" \
  c5378b62028c920cb11e4803327983fee2f2cdff5dc89c708e39da417e51c854

ls -lh "$DEST"/*.sf2
