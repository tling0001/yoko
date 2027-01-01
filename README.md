# yoko

<p align="center">
  <img src="docs/banner.png" alt="yoko">
</p>

a native browser for ios 5 and later. the page runs on the phone. Chromium
150.0.7871.222 loads it, Blink lays it out, V8 runs the scripts and UIKit
draws the browser around it.

## which build

| target | package | architecture |
| --- | --- | --- |
| `yoko-armv7` | deb | armv7, ios 5 to 10 |
| `yoko-arm64` | deb | arm64, ios 7 and later |
| `yoko-armv7-ipa` | ipa | armv7 |
| `yoko-arm64-ipa` | ipa | arm64 |
| `ipa` | universal ipa | armv7 and arm64 |
| `ipa-filza` | interpreter ipa | armv7 and arm64 |
| `ipa-trollstore` | ipa | arm64 |

standalone builds except Filza probe executable memory at startup unless JIT is
disabled. Filza always uses the interpreter. see [packages](docs/packages.md)
for signing, installation paths and the checks before packaging.

## browsing

- search from the address bar, pin sites to the start page, group tabs and
  reopen a closed page. swipe from either edge to move through page history
- find text, change the zoom, ask for a desktop site or turn off the blocker
  for one site. the site menu remembers the choice
- pause a download, preview the saved file or hand it to another app
- choose a modern theme or the classic light and dark themes on ios 5 through 7
- use the interface in English, Russian,
  Japanese or Simplified Chinese. page languages follow the system
- open developer settings for the frame and memory counters, logs, JIT and
  hardware graphics

anonymous tabs skip history and session restore. **cookies and site data are
shared**. the renderer, network service and GPU also share the app process.
a page has no separate renderer sandbox. read the [limits](docs/limits.md)
before using yoko with sensitive data.

## build

use [meow](https://github.com/sqmrak/meow) on Linux. start with the
[build guide](docs/build.md) for the host tools, theos and the two link SDKs.

```bash
meow test
meow build yoko-armv7 yoko-armv7-ipa
meow build yoko-arm64 yoko-arm64-ipa
meow build ipa ipa-filza ipa-trollstore
```

`meow build` runs all seven package targets and the host tests. the packages
go to `build/packages/`. the engine checkout, objects and downloaded tools
stay under `build/engine/` by default.

## libyoko

[download the SDK for armv7 and arm64](https://github.com/sqmrak/yoko/releases/download/v1.5.0-stable/Yoko-v1.5.0-stable-sdk.zip). the zip includes
`YKWebView.h`, the universal library, engine data and the C archive.

`meow build web-armv7 web-arm64` builds [YKWebView](docs/webview.md), a
UIKit view backed by Chromium, Blink and V8. each slice has its own
`libyoko.dylib`, header and engine data in `build/lib/web/`.

`meow build libyoko` builds the [C core](docs/core.md) as a static library
for armv7 and arm64. use it for URL handling, request filtering and SQLite
storage without building Chromium. it does not render pages.

## inside yoko

- [startup and ownership](docs/architecture.md), [interface](docs/ui.md),
  [tabs](docs/tabs.md), [anonymous tabs](docs/anonymous.md)
- [data on disk](docs/data.md), [downloads](docs/downloads.md),
  [updates](docs/updates.md), [sign-in for other apps](docs/signin.md)
- [navigation and certificates](docs/network.md), [ad blocking](docs/adblock.md)
- [JavaScript](docs/javascript.md), [graphics](docs/graphics.md),
  [WebGL](docs/webgl.md), [video](docs/media.md), [fonts](docs/text.md)
- [memory](docs/memory.md), [performance](docs/performance.md),
  [logs and crashes](docs/debug.md), [tests](docs/testing.md)
- [working on yoko](CONTRIBUTORS.md), [portable core](docs/core.md),
  [Chromium tree](docs/chromium.md), [patch series](patches/README.md)

## license

yoko is free software under the GNU General Public License version 3.
see [LICENSE](LICENSE) and [NOTICE](NOTICE) for the license and credits.
the optional local emoji font stays outside the repository. see
[the artwork notice](app/NOTICE-Emoji.txt).
