#!/bin/bash
# Rebuilds SapphireTerminal/GhosttyKit.framework for Apple silicon and Intel. See ../README.md.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; W="$ROOT/.local-build/ghostty"
mkdir -p "$W/tools"; cp "$ROOT"/SapphireTerminal/engine/{check.py,deps.py,verify.swift,runtime-shaders.patch} "$W/tools/"
bash "$ROOT/SapphireTerminal/engine/compile.sh" "$W" universal
rm -rf "$W/lib/universal"; mkdir -p "$W/lib/universal"; cp -Rc "$W/src/macos/GhosttyKit.xcframework" "$W/lib/universal/"
bash "$ROOT/SapphireTerminal/engine/package.sh" "$W" universal "$ROOT/SapphireTerminal"
