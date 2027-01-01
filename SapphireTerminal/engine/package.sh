#!/bin/bash
set -euo pipefail
W="$1"; T="$2"; DEST="$3"; A=$(find "$W/lib/$T" -name '*.a' | head -1); H=$(find "$W/lib/$T" -name ghostty.h | head -1)
S=$(mktemp -d); F="$S/GhosttyKit.framework"; V="$F/Versions/A"; mkdir -p "$V/Headers" "$V/Modules" "$V/Resources"
archs=(); for a in $(lipo -archs "$A"); do archs+=(-arch "$a"); done
awk '/^GHOSTTY_API/ { if (match($0, /ghostty_[a-z0-9_]+\(/)) print "_" substr($0, RSTART, RLENGTH - 1) }' "$H" | sort -u > "$S/exports"
xcrun clang -dynamiclib "${archs[@]}" -mmacosx-version-min=14.0 -Wl,-force_load,"$A" -Wl,-exported_symbols_list,"$S/exports" -Wl,-dead_strip -Wl,-headerpad_max_install_names \
  -install_name @rpath/GhosttyKit.framework/Versions/A/GhosttyKit -current_version 1.4.0 -compatibility_version 1.0.0 -o "$V/GhosttyKit" \
  -lc++ -lobjc -framework AppKit -framework Carbon -framework CoreFoundation -framework CoreGraphics -framework CoreText -framework CoreVideo -framework Foundation -framework IOSurface -framework Metal -framework QuartzCore
strip -x "$V/GhosttyKit"
cp "$H" "$V/Headers/"; printf 'framework module GhosttyKit {\n    umbrella header "ghostty.h"\n    export *\n}\n' > "$V/Modules/module.modulemap"
cp -R "$W/out/share/ghostty" "$W/out/share/terminfo" "$V/Resources/"; cp "$W/src/LICENSE" "$V/Resources/LICENSE"
plutil -create xml1 "$V/Resources/Info.plist"
for kv in CFBundleIdentifier=com.cshariq.sapphire.GhosttyKit CFBundleName=GhosttyKit CFBundleExecutable=GhosttyKit CFBundlePackageType=FMWK CFBundleInfoDictionaryVersion=6.0 CFBundleShortVersionString=1.4.0 CFBundleVersion=1.4.0 LSMinimumSystemVersion=14.0; do plutil -insert "${kv%%=*}" -string "${kv#*=}" "$V/Resources/Info.plist"; done
ln -s A "$F/Versions/Current"; for x in GhosttyKit Headers Modules Resources; do ln -s "Versions/Current/$x" "$F/$x"; done
codesign --force --sign - "$F"; rm -rf "$DEST/GhosttyKit.framework"; mv "$F" "$DEST/"; rm -rf "$S"
echo "exports: $(nm -gU "$DEST/GhosttyKit.framework/GhosttyKit" | grep -c ghostty_)"; lipo -info "$DEST/GhosttyKit.framework/GhosttyKit"; du -sh "$DEST/GhosttyKit.framework"
