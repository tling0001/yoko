# YKWebView

`libyoko.dylib` runs Chromium, Blink and V8 in a UIKit app. the host owns
the window and the application delegate. each view owns one WebContents.
the views share a browser context, cookies and site data. the renderer has
the same access to the process as the host. see [limits](limits.md).

## use the prebuilt SDK

[download the 1.5.0 SDK](https://github.com/sqmrak/yoko/releases/download/v1.5.0-stable/Yoko-v1.5.0-stable-sdk.zip) and unzip it.
`Yoko/libyoko.dylib` contains armv7 and arm64. use the `Yoko` directory
for the header and library search paths and link with `-lyoko -framework UIKit`.
put `libyoko.dylib` in the host's `Frameworks/`, add
`-Wl,-rpath,@executable_path/Frameworks` and sign the library with the app.
the host must allow embedded dynamic libraries. copy `icudtl.dat`,
`content_shell.pak` and any `snapshot_blob.bin` to the root of the app
bundle. keep the library and its data from the same build.

the [C archive](core.md) is a separate target for callers that only need
the portable rules and storage.

## open a page

call `[YKWebView startEngine]` on the main thread after UIKit launches.
it returns `NO` if either data file is missing or startup fails. the
engine runs until process exit. use the main thread for all view methods.

```objc
#import "YKWebView.h"

static BOOL OpenPage(UIView *parent, NSURL *url) {
    if (![YKWebView startEngine])
        return NO;
    YKWebView *page = [[YKWebView alloc] initWithFrame:parent.bounds];
    page.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                            UIViewAutoresizingFlexibleHeight;
    BOOL started = [page loadURL:url];
    if (started)
        [parent addSubview:page];
    [page release];
    return started;
}
```

this example uses manual reference counting. `loadURL:` accepts HTTP and
HTTPS. a true result means the navigation started. use `canGoBack`,
`goBack`, `canGoForward`, `goForward`, `reload` and `stopLoading` for
navigation. removing the view and releasing the last reference closes the
page. the embedded engine uses the interpreter and opens no browser window.
it shares the process command line and uses the host's [data paths](data.md).

## build from source

to change the engine, use the [engine toolchain](build.md) and run
`meow build web-armv7 web-arm64`. each target writes the header, library
and data to `build/lib/web/<arch>/`.

## external data and scripts

call `startEngineWithBundle:` with a resource bundle containing
`icudtl.dat` and `content_shell.pak` before creating the first view.
the first successful start selects the data for the whole process.

set the non-retained `delegate` before navigation and clear it before
releasing the host. use `loadHTML:baseURL:` for up to 1 MiB of UTF-8 HTML.
`addDocumentScript:` registers a script for future documents, including
subframes. check the frame and origin in the script. `evaluateScript:`
sends JavaScript to the current page. both return whether the command
was sent.

the delegate receives navigation results and main-frame HTTPS console
messages prefixed with `yoko:`. messages are untrusted page input.
check the supplied URL and validate the payload before acting on it.

## rootless package

run `meow build web-arm64` and then `meow build sdk-rootless`. to package
a prebuilt arm64 SDK, point `YOKO_WEB_ARM64` at the directory containing
the library, `content_shell.pak` and `icudtl.dat`.

the package `com.sqmrak.yoko.sdk` installs the signed library and data
in `/var/jb/usr/lib/Yoko.bundle`. the host needs permission to read the
bundle and load the library. installing the package does not change
the sandbox of the host.
