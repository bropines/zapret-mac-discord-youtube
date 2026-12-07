# Third-party notices

ZapretMac is released under the MIT License (see `LICENSE`). It contains and builds on the following
third-party work. The full license text of each component is also kept in the header of the
corresponding source file under `nfq2/`.

| Component | Where | License |
|---|---|---|
| zapret2 / nfqws2, © 2016–2026 bol-van | `nfq2/` | MIT |
| Lua 5.4, © 1994–2025 Lua.org, PUC-Rio | `nfq2/lua/` | MIT (text in `nfq2/lua/lua.h`) |
| Lua desync scripts from [zapret2](https://github.com/bol-van/zapret2) as shipped by [zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) | `macos/Payload/lua/` | MIT |
| Domain lists, IP lists, fake payloads and strategies from [zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube), © 2026 Flowseal | `macos/Payload/default-lists/`, `macos/Payload/strategies/`, `macos/Payload/bin/` | MIT |
| SHA / HMAC / HKDF reference code from RFC 6234, © 2011 IETF Trust | `nfq2/crypto/sha*.c`, `hmac.c`, `hkdf.c`, `usha.c` | BSD-3-Clause (text below) |
| uthash, © 2003–2021 Troy D. Hanson | `nfq2/uthash.h` | BSD-2-Clause (text in the file header) |
| kavl.h, © 2018 Attractive Chaos | `nfq2/kavl.h` | MIT (text in the file header) |
| AES and AES-GCM implementation | `nfq2/crypto/aes.c`, `gcm.c` | Public domain |
| zlib (linked dynamically from macOS) | — | zlib license |

## RFC 6234 code (BSD-3-Clause)

Copyright (c) 2011 IETF Trust and the persons identified as
authors of the code.  All rights reserved.
Redistribution and use in source and binary forms, with or
without modification, are permitted provided that the following
conditions are met:
- Redistributions of source code must retain the above
  copyright notice, this list of conditions and
  the following disclaimer.
- Redistributions in binary form must reproduce the above
  copyright notice, this list of conditions and the following
  disclaimer in the documentation and/or other materials provided
  with the distribution.
- Neither the name of Internet Society, IETF or IETF Trust, nor
  the names of specific contributors, may be used to endorse or
  promote products derived from this software without specific
  prior written permission.
THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT OWNER OR
CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR
OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE,
EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

## Lua (MIT)

Copyright © 1994–2025 Lua.org, PUC-Rio.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software
and associated documentation files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or
substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING
BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
