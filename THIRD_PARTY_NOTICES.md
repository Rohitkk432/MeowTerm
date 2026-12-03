# Third-party notices

MeowTerm is released under the MIT License (see `LICENSE`). It uses the components below.

## Ghostty / libghostty

- Source: https://github.com/ghostty-org/ghostty
- Pinned commit: `7c727a2563c0f343ba6fc9a026b9cd73ba69d9f3` (see `scripts/build-ghostty.sh` and `vendor/ghostty/PIN`)
- Use: `scripts/build-ghostty.sh` builds the pinned commit into a static library (`vendor/ghostty/libghostty-internal.a`, not committed) that MeowTerm links. `vendor/ghostty/ghostty.h` is copied from that commit. `src/ghostty/surface_view.zig` is a port of Ghostty's `SurfaceView_AppKit.swift`.
- License: MIT

```
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## zig-objc

- Source: https://github.com/mitchellh/zig-objc, fetched by `zig build` as declared in `build.zig.zon`
- License: MIT

```
MIT License

Copyright (c) 2023 Mitchell Hashimoto

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Mermaid

- Source: https://github.com/mermaid-js/mermaid, version 12.2.0, bundled unchanged as `assets/vendor/mermaid.min.js` and used to render diagrams in the file viewer.
- The minified bundle includes Mermaid's own dependencies. Their licenses are included in Mermaid's distribution; see the Mermaid repository for the list.
- License: MIT

```
The MIT License (MIT)

Copyright (c) 2014 - 2022 Knut Sveidqvist

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Zig

MeowTerm is built with the Zig compiler and standard library (https://ziglang.org, MIT License). Neither is redistributed in this repository.

## Apple frameworks and SF Symbols

MeowTerm links the macOS system frameworks (AppKit, Metal, WebKit, PDFKit and others). Interface symbols are loaded at run time through the system API (`NSImage imageWithSystemSymbolName:`). No SF Symbols artwork is stored in this repository or redistributed; use of SF Symbols is subject to Apple's license terms.

## Provider logos

`assets/logos/claude.svg` and `assets/logos/kiro.svg` depict the logos of Anthropic's Claude and Kiro. They are trademarks of their owners, are used only to identify those agents in the interface, and imply no endorsement. The SVG files were taken from the Kore application.

## Kore (design reference)

Kore is a macOS terminal workspace by the same author, used as the design reference for MeowTerm's behaviour and look. Several modules are ports of Kore logic into Zig (for example sidebar colour formulas in `src/ui/theme.zig`, session reading in `src/agent/session_files.zig`, agent control in `src/agent/control.zig`). The notes in `docs/reference/` describe Kore's behaviour.

## Icon and artwork

The MeowTerm app icons in `assets/icon/` were produced for this project and are covered by the MeowTerm license.

## Fonts

No fonts are bundled. MeowTerm uses fonts installed on the system.
