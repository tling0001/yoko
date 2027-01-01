# tests

## host

run `meow test` from the checkout. the tests use temporary stores, local
fixtures and the host toolchain. the page checks below run separately.

| area | what to follow |
| --- | --- |
| address field | search terms, explicit schemes and hosts without a scheme |
| URL and store | host boundaries, persistence, row limits, tab order and groups |
| blocklist and filter | suffixes, request types, exceptions and hiding selectors |
| callback and release | sign-in fields, invalid tags and numeric comparison |
| toolbar and tab motion | layout and gesture decisions |
| memory budget and JIT start | thresholds, code regions and interrupted launches |
| performance and unfair locks | shared counters and the compatibility path |
| icons and UI resources | bundle layout, strings, launch assets and local fonts |
| incremental builds | patch replay, overlay changes and Ninja inputs |

the manifest, GN arguments, localization keys and version metadata have
their own checks. after a resource change run the staging test directly
to inspect a failure without preparing the engine.

```bash
python3 -B tests/test_ui_resources.py
python3 -B tests/test_incremental.py
(cd patches/ios && sha256sum -c manifest.txt)
```

## armv7 response buffers

run `python3 -B tests/armv7_responses.py` and forward port 49377 from the
device with `ssh -N -R 127.0.0.1:49377:127.0.0.1:49377 HOST`. open
`http://127.0.0.1:49377/armv7-responses.html` in Yoko. four rounds of
eight requests check every byte across ring buffer boundaries. each
response is one byte longer than 512 KiB. the page then loads 312 scripts
and checks that each ran once. the server logs `?result=pass`
when all requests finish. open `/font-frames.html` on the same server to
check mixed-case font names, fallback, advancing frame timestamps and
scrolling. on armv7 compare the mapped font bytes before and after the
latin text test in a fresh process. a change in case must not load the
entire system font collection.

## armv7 input and resume

open `/armv7-input.html` on the same server. scroll, pinch and interrupt a
drag by leaving the app. return and tap again. the opening time should stay
the same, the active count should return to zero and invalid should stay at
zero. open settings while the pattern count advances, then return and check
that the count reaches 4096.

with the system language set to Russian, switch the interface to English
and back to System. check the search field and settings. turn on the debug
overlay, drag it to the top and rotate both ways. the tab strip and address
field should remain visible and accept taps.

## arm64 pool pressure

serve the test directory with `python3 -m http.server 8080 --directory tests`
on a trusted network. open `/arm64-pools.html` in a fresh Yoko tab on arm64.
the page holds 80 buffers just over 2 MiB each. each direct mapping spans two
2 MiB super pages, so the set exceeds the 256 MiB test pool. the page checks
the contents before releasing the references. look for `pass` on the page
or `?result=pass` in the server log. a smaller fallback pool or low memory
can prevent the test from finishing.

## anonymous tabs

open a fresh HTTP URL in a regular tab. open another fresh URL in an
anonymous tab and wait for both pages to finish loading. after the session
save, check a consistent copy of the Yoko database with
`python3 tests/check_tab_history.py yoko.sqlite3 REGULAR_URL ANONYMOUS_URL`.
use the final URLs after redirects. close the anonymous tab, leave the regular
one open and repeat with a fresh copy. the second check covers Recent tabs.

## rendering

serve `/rendering.html` with the armv7 response server. check the offsets
after style changes, slot order, mixed zoom ranges, transformed boxes,
canvas readback, path endpoints, string keys, WebGL framebuffer switches
and 120 advancing frame timestamps. the canvas should finish green.
rotate the page and leave and resume the app while an animation is running.
look for stale rectangles outside the moving content.

focus a field near the bottom of the page, switch tabs and return. hide
and show the keyboard again. check that the field stays visible, then
close the tab while the keyboard is moving. repeat with hardware graphics
on and off. inspect live RenderWidgetUIView instances after closing tabs.

on `/armv7-input.html`, lift both fingers together after a pinch. start
a drag at another point. check that the page follows the new touch and
the active count returns to zero. repeat after rotating the view.

open `/video-seek.html` and choose a local H.264 file of at least six
seconds. use a 30 fps clip with keyframes two seconds apart. each round
issues three seeks and checks the media time of the next frame after
`seeked`. the median and maximum include waiting for that frame. compare
the same clip on both devices. a pass does not check color or audio.

play H.264, seek, pause, switch tabs and return. compare colors, audio sync
and dropped frames before and after fullscreen. repeat with hardware graphics
disabled. compare Speedometer runs on the same OS, architecture, JIT setting
and page version. keep cold and warm runs separate.

## arm64 stack walks

serve the tests as above and open `/v8-frames.html` with JavaScript enabled.
the page reads the stack across recursive calls after each promise resolves.
look for `pass` with the interpreter and again with JIT on a system that
allows it. check the running mode in the debug overlay after each restart.
