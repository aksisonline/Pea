#!/bin/bash
# Downloads the standalone helper binaries that ship inside Pea, so nobody has to install anything.
#   scripts/fetch-tools.sh <macos|linux|windows> <out-dir>
# Puts yt-dlp/ (onedir build), yt-dlp.version, yt-dlp.sha256, ffmpeg[.exe], and VERSIONS.txt in <out-dir>. Needs curl, unzip, tar (and lipo on macOS).
set -euo pipefail
OS=${1:?usage: fetch-tools.sh <macos|linux|windows> <out-dir>}
OUT=${2:?usage: fetch-tools.sh <macos|linux|windows> <out-dir>}
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
dl() { curl -fsSL --retry 4 --retry-delay 3 -o "$2" "$1"; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
win_tar() {
  local root="${SYSTEMROOT:-C:/Windows}"
  if command -v cygpath >/dev/null 2>&1; then
    local p; p="$(cygpath -u "$root")/System32/tar.exe"
    [ -x "$p" ] && { echo "$p"; return 0; }
  fi
  [ -x /c/Windows/System32/tar.exe ] && { echo /c/Windows/System32/tar.exe; return 0; }
  return 1
}

# --- yt-dlp: official --onedir zip builds (no Python needed; ~40x faster startup than --onefile), pinned & checksum-verified ---
case $OS in
  macos)   YT=yt-dlp_macos.zip; YT_EXE=yt-dlp_macos ;;
  linux)   YT=yt-dlp_linux.zip; YT_EXE=yt-dlp_linux ;;
  windows) YT=yt-dlp_win.zip;   YT_EXE=yt-dlp.exe ;;
  *) echo "unknown OS $OS" >&2; exit 2 ;;
esac
YT_VER=$(curl -fsSLI --retry 4 --retry-delay 3 -o /dev/null -w '%{url_effective}' https://github.com/yt-dlp/yt-dlp/releases/latest | sed 's|.*/||')
[ -n "$YT_VER" ] && [ "$YT_VER" != "latest" ] || { echo "failed to resolve latest yt-dlp version" >&2; exit 1; }
BASE="https://github.com/yt-dlp/yt-dlp/releases/download/$YT_VER"
dl "$BASE/$YT" "$TMP/$YT"
dl "$BASE/SHA2-256SUMS" "$TMP/SUMS"
want=$(awk -v name="$YT" '$2 == name { print tolower($1) }' "$TMP/SUMS" | head -1)
got=$(sha256 "$TMP/$YT" | tr '[:upper:]' '[:lower:]')
[ -n "$want" ] && [ "$got" = "$want" ] || { echo "yt-dlp checksum mismatch (want=${want:-empty}, got=${got:-empty})" >&2; exit 1; }
YT_SHA="$got"
mkdir -p "$TMP/yt-dlp-dir"
case $OS in
  macos)
    if [ -x /usr/bin/ditto ]; then
      /usr/bin/ditto -x -k "$TMP/$YT" "$TMP/yt-dlp-dir"
    else
      unzip -q "$TMP/$YT" -d "$TMP/yt-dlp-dir"
    fi ;;
  linux)
    command -v unzip >/dev/null 2>&1 || { echo "unzip is required on Linux to preserve symlinks and permissions" >&2; exit 1; }
    unzip -q "$TMP/$YT" -d "$TMP/yt-dlp-dir" ;;
  windows)
    if command -v unzip >/dev/null 2>&1; then
      unzip -q "$TMP/$YT" -d "$TMP/yt-dlp-dir"
    else
      ZIP_WIN=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$TMP/$YT" || echo "$TMP/$YT")
      DST_WIN=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$TMP/yt-dlp-dir" || echo "$TMP/yt-dlp-dir")
      if TAR_BIN=$(win_tar); then
        "$TAR_BIN" -xf "$ZIP_WIN" -C "$DST_WIN"
      else
        QZ="${ZIP_WIN//\'/\'\'}"; QD="${DST_WIN//\'/\'\'}"
        powershell.exe -NoProfile -NonInteractive -Command \
          "Expand-Archive -LiteralPath '$QZ' -DestinationPath '$QD' -Force"
      fi
    fi ;;
esac
[ -f "$TMP/yt-dlp-dir/$YT_EXE" ] || { echo "missing extracted $YT_EXE" >&2; exit 1; }
[ "$OS" = windows ] || chmod +x "$TMP/yt-dlp-dir/$YT_EXE"

# --- ffmpeg: static builds. Pea only needs the ffmpeg binary (yt-dlp falls back to it when ffprobe is absent) ---
FF_BIN="$OUT/$([ $OS = windows ] && echo ffmpeg.exe || echo ffmpeg)"
if [ ! -x "$FF_BIN" ] && [ ! -f "$FF_BIN" ] || [ "${PEA_REFRESH_FFMPEG:-0}" = "1" ]; then
case $OS in
  macos)
    for arch in arm64 amd64; do
      B=https://ffmpeg.martin-riedl.de/redirect/latest/macos/$arch/snapshot
      dl "$B/ffmpeg.zip" "$TMP/ffmpeg-$arch.zip"
      dl "$B/ffmpeg.zip.sha256" "$TMP/ffmpeg-$arch.sha256" || true
      if [ -s "$TMP/ffmpeg-$arch.sha256" ]; then
        [ "$(sha256 "$TMP/ffmpeg-$arch.zip")" = "$(awk '{print $1}' "$TMP/ffmpeg-$arch.sha256")" ] || { echo "ffmpeg $arch checksum mismatch" >&2; exit 1; }
      fi
      mkdir "$TMP/ff-$arch"; unzip -q "$TMP/ffmpeg-$arch.zip" -d "$TMP/ff-$arch"
    done
    lipo -create "$TMP/ff-arm64/ffmpeg" "$TMP/ff-amd64/ffmpeg" -output "$OUT/ffmpeg"
    chmod +x "$OUT/ffmpeg"; codesign --force --sign - "$OUT/ffmpeg" >/dev/null 2>&1 || true ;;
  linux)
    FF_LINUX_NOTE="ffmpeg: static build from https://johnvansickle.com/ffmpeg (GPL-3.0+); source at https://johnvansickle.com/ffmpeg/release-source/"
    ok=0
    if dl https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz "$TMP/ff.tar.xz" \
       && dl https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz.md5 "$TMP/ff.md5"; then
      want=$(awk '{print $1}' "$TMP/ff.md5" | head -1)
      got=$( (command -v md5sum >/dev/null && md5sum "$TMP/ff.tar.xz" || md5 -r "$TMP/ff.tar.xz") | awk '{print $1}')
      if [ -n "$want" ] && [ "$got" = "$want" ]; then
        ok=1
      else
        echo "warning: johnvansickle ffmpeg checksum mismatch (want=${want:-empty}, got=${got:-empty}, bytes=$(wc -c < "$TMP/ff.tar.xz" | tr -d ' '))" >&2
      fi
    fi
    if [ "$ok" != "1" ]; then
      echo "falling back to FFmpeg-Builds static Linux build" >&2
      B=https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases/latest/download
      A=ffmpeg-master-latest-linux64-gpl.tar.xz
      dl "$B/$A" "$TMP/ff.tar.xz"
      dl "$B/checksums.sha256" "$TMP/ff.sha256"
      want=$(awk -v name="$A" '$2 == name { print $1 }' "$TMP/ff.sha256" | head -1)
      got=$(sha256 "$TMP/ff.tar.xz")
      [ -n "$want" ] && [ "$got" = "$want" ] || { echo "ffmpeg fallback checksum mismatch (want=${want:-empty}, got=${got:-empty})" >&2; exit 1; }
      FF_LINUX_NOTE="ffmpeg: static GPL build from https://github.com/FFmpeg-Builds/FFmpeg-Builds (GPL-3.0+); source at https://ffmpeg.org/download.html"
    fi
    mkdir "$TMP/ffx"; tar -xJf "$TMP/ff.tar.xz" -C "$TMP/ffx"
    install -m755 "$(find "$TMP/ffx" -name ffmpeg -type f | head -1)" "$OUT/ffmpeg" ;;
  windows)
    dl https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip "$TMP/ff.zip"
    dl https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip.sha256 "$TMP/ff.sha256" || true
    if [ -s "$TMP/ff.sha256" ]; then
      [ "$(sha256 "$TMP/ff.zip")" = "$(awk '{print tolower($1)}' "$TMP/ff.sha256")" ] || { echo "ffmpeg checksum mismatch" >&2; exit 1; }
    fi
    if command -v unzip >/dev/null 2>&1; then
      unzip -q -j "$TMP/ff.zip" '*/bin/ffmpeg.exe' -d "$OUT"
    else
      mkdir "$TMP/ffw"
      ZIP_WIN=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$TMP/ff.zip" || echo "$TMP/ff.zip")
      DST_WIN=$(command -v cygpath >/dev/null 2>&1 && cygpath -w "$TMP/ffw" || echo "$TMP/ffw")
      if TAR_BIN=$(win_tar); then
        "$TAR_BIN" -xf "$ZIP_WIN" -C "$DST_WIN"
      else
        QZ="${ZIP_WIN//\'/\'\'}"; QD="${DST_WIN//\'/\'\'}"
        powershell.exe -NoProfile -NonInteractive -Command \
          "Expand-Archive -LiteralPath '$QZ' -DestinationPath '$QD' -Force"
      fi
      install -m755 "$(find "$TMP/ffw" -name ffmpeg.exe -type f | head -1)" "$OUT/ffmpeg.exe"
    fi ;;
esac
else
  echo "keeping cached $FF_BIN (set PEA_REFRESH_FFMPEG=1 to redownload)"
fi
rm -rf "$OUT/yt-dlp" "$OUT/yt-dlp.exe"
mv "$TMP/yt-dlp-dir" "$OUT/yt-dlp"
printf '%s\n' "$YT_VER" > "$OUT/yt-dlp.version"
printf '%s\n' "$YT_SHA" > "$OUT/yt-dlp.sha256"

{
  echo "yt-dlp: $YT_VER https://github.com/yt-dlp/yt-dlp (Unlicense)"
  case $OS in
    macos)   echo "ffmpeg: static build from https://ffmpeg.martin-riedl.de (GPL-3.0+); source and build scripts are linked there. Universal (arm64 + x86_64)." ;;
    linux)   echo "${FF_LINUX_NOTE:-ffmpeg: static build from https://johnvansickle.com/ffmpeg (GPL-3.0+); source at https://johnvansickle.com/ffmpeg/release-source/}" ;;
    windows) echo "ffmpeg: essentials build from https://www.gyan.dev/ffmpeg/builds (GPL-3.0+); source at https://github.com/GyanD/codexffmpeg" ;;
  esac
} > "$OUT/VERSIONS.txt"
ls -la "$OUT"
