# Build and open

| Step | Result |
|---|---|
| zig build (normal app) | rc=0, success |
| Quit running MeowTerm (osascript, id dev.rohit.meowterm) | Refused: "A privilege violation occurred. (-10004)", rc=1 |
| App opened | No. Not opened, to avoid a second copy |
| Running pid | 47087 (old build, still running from zig-out/MeowTerm.app) |

Next: press Cmd+Q in MeowTerm, then run `open /Users/rohit/Desktop/MeowTerm/zig-out/MeowTerm.app`.
