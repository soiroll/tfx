# Third-Party Notices

This file lists third-party software included in or distributed with tfx.

## xterm.js

Source: https://github.com/xtermjs/xterm.js

The bundled assets were introduced in commit `f67ecfa`. On 2026-12-19,
the decoded bytes were verified against the unmodified public npm packages
`@xterm/xterm@6.0.0` and `@xterm/addon-fit@0.11.0`.

| Package | Tarball SHA-256 |
| --- | --- |
| [@xterm/xterm 6.0.0](https://registry.npmjs.org/@xterm/xterm/-/xterm-6.0.0.tgz) | `908e66e04af6c8dc6b00dd3b54de088e2e81e5ed866284fd6c2fb3c2d1c7a3f6` |
| [@xterm/addon-fit 0.11.0](https://registry.npmjs.org/@xterm/addon-fit/-/addon-fit-0.11.0.tgz) | `26003b4517a132b64e4ff228fd88a5fda3fff5e606c76093f6dcff772e9ecec0` |

| Decoded asset | SHA-256 |
| --- | --- |
| xterm JavaScript | `14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972` |
| xterm CSS | `854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6` |
| Fit addon | `ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527` |

For future updates, record reviewed upstream package versions and checksums
before replacing the embedded assets. Verify the decoded bytes locally with
`python3 tools/verify_xterm_assets.py`. To reproduce the current Base64
strings, encode `package/lib/xterm.js`, `package/css/xterm.css` and
`package/lib/addon-fit.js` from the verified archives, wrapping at 120
characters. The packages are not installed or executed during verification.
The verification tool optionally accepts both archive paths to compare the
embedded bytes against their originals.

License: MIT

```text
Copyright (c) 2019, The xterm.js authors (https://github.com/xtermjs/xterm.js) [Fit addon]
Copyright (c) 2017-2019, The xterm.js authors (https://github.com/xtermjs/xterm.js)
Copyright (c) 2014-2016, SourceLair Private Company (https://www.sourcelair.com)
Copyright (c) 2012-2013, Christopher Jeffrey (https://github.com/chjj/)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
