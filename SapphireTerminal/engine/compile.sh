#!/bin/bash
set -euo pipefail
W="$1"; T="${2:-native}"; export ZIG_GLOBAL_CACHE_DIR="$W/cache"; s=$SECONDS
if [ ! -x "$W/zig/zig" ]; then
  mkdir -p "$W/dl" "$W/zig" "$W/src"; cd "$W/dl"; R=https://release.files.ghostty.org/1.4.0; Z=https://ziglang.org/download; p=()
  for u in $R/ghostty-1.4.0.tar.gz $R/ghostty-1.4.0.tar.gz.minisig $Z/0.17.1/zig-aarch64-macos-0.17.1.tar.xz; do curl -sfLO --retry 3 "$u" & p+=($!); done
  curl -sfL --retry 3 -o zig.json $Z/index.json & p+=($!); for i in "${p[@]}"; do wait "$i"; done
  python3 -I "$W/tools/check.py" "$W/dl" "$W/tools"
  tar xzf ghostty-1.4.0.tar.gz -C "$W/src" --strip-components=1; tar xJf zig-aarch64-macos-0.17.1.tar.xz -C "$W/zig" --strip-components=1
  patch -p1 -s -d "$W/src" < "$W/tools/runtime-shaders.patch"
fi
[ -f "$W/deps.ok" ] || { python3 -I "$W/tools/deps.py" "$W"; touch "$W/deps.ok"; rm -rf "$W/deps" "$W/dl"; }
echo "ready to compile after $((SECONDS-s)) s"; cd "$W/src"
nice -n 10 "$W/zig/zig" build -j4 -Dapp-runtime=none -Doptimize=ReleaseFast -Demit-xcframework=true -Dxcframework-target="$T" -Demit-macos-app=false -Demit-exe=false -Demit-docs=false -Dsentry=false -Di18n=false -Demit-terminfo=true -Demit-termcap=false -Demit-themes=true --prefix "$W/out" > "$W/build.log" 2>&1 || { echo "COMPILE FAILED"; grep -E "error:" "$W/build.log" | sort | uniq -c | head -12; exit 1; }
echo "compiled after $((SECONDS-s)) s"; find macos/GhosttyKit.xcframework -type f -exec ls -l {} + | awk '{print $5,$9}' | head; ls "$W/out/share"
