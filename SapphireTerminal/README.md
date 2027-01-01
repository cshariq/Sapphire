# Notch terminal

- `GhosttyKit.framework` is Ghostty 1.4.0's `libghostty`, built from the official release for Apple silicon and Intel, with Ghostty's themes, terminfo and shell integration inside.
- `sapphire-terminal-shell.c` starts the user's shell as its own "responsible process", so commands run in the notch don't inherit Sapphire's privacy permissions. Xcode builds it into the app's Resources.
- The Swift code is in `Sapphire/Services/Terminal` and `Sapphire/Widgets/Terminal`.

## Rebuilding the framework

```bash
bash SapphireTerminal/engine/build.sh
```

It needs Xcode and about 5 GB of space in `.local-build/ghostty`. The script downloads Ghostty's source and the Zig compiler, checks Ghostty's signature, Zig's checksum and the hash Ghostty pins for each library, and stops if any of them is wrong.

`engine/runtime-shaders.patch` is the only change to Ghostty: its shaders are compiled when the terminal first opens, so building doesn't need Apple's separate Metal toolchain.
