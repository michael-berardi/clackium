# Third-party data

Part of the host list in `desktop/native/clackium_adhosts.h` comes from [third-party-web](https://github.com/patrickhulce/third-party-web) 0.30.0.

```text
The MIT License (MIT)
Copyright (c) 2019 Patrick Hulce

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

## SponsorBlock API

Clackium's built-in YouTube sponsor skipper queries the public [SponsorBlock](https://sponsor.ajay.app/) crowdsourced segment database (CC BY-NC-SA 4.0 data, Ajay Ramachandran and contributors) using strict 4-character SHA-256 hash-prefix k-anonymity.

## uBlock Origin uAssets

Clackium's native Clack YouTube rule refresher optionally reads declarative YouTube filter entries from [uBlockOrigin/uAssets](https://github.com/uBlockOrigin/uAssets) (`filters/quick-fixes.txt` and `filters/filters.txt`, GPL-3.0) at runtime on the user's machine; no uAssets files are bundled in Clackium's source or binaries.
