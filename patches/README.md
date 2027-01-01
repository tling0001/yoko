# yoko ios patches

This series is the Chromium 150.0.7871.222 base for yoko's content_shell-based
iOS embedder. It builds on a Linux host, targets armv7 and arm64, compiles
against a modern iOS SDK, links the armv7 slice for iOS 5, and runs the engine
in one process beside the embedder's own UIKit interface.

Apply the patches in filename order to a pristine chromium 150.0.7871.222
tree. `patches/ios/manifest.txt` lists the order and the SHA-256 of each file.

```
cd patches/ios
sha256sum -c manifest.txt
```

The content shell hooks in patch 0006 compile only when content_shell_lib has
`YOKO_IOS_UI` defined. The embedder's own `//yoko_ios:shell` source set is
linked into the final executable; no yoko file is added to a content_shell
target. The patches remove the upstream content shell iOS application and the
two upstream iOS platform delegates, and supply every hook the embedder's
headers declare.

## build arguments this series expects

The arguments belong to the engine build, not to this directory. The series
assumes they select the following.

- `target_os = "ios"`, `target_environment = "device"`,
  `target_platform = "iphoneos"`, `use_blink = true`,
  `ios_use_browser_engine_kit = false`, and `use_system_xcode = true`.
- both slices compile with `ios_deployment_target = "9.0"`. the device
  toolchain selects iOS 5 for armv7 and iOS 7 for arm64 at link time.
  armv7 uses emulated TLS and `yoko_startup_object` names `crt1.3.1.o`.
- `ios_sdk_path` supplies headers, `ios_link_sdk_path` supplies stubs and
  `ios_bin_path` points to cctools.
- both slices use FFmpeg and offer H.264 video to pages.

## patches

### 0001-build-ios-from-linux-with-armv7

purpose: make the Chromium build system describe an iOS target that is
compiled and linked for different system versions, and link it with the
cctools ld64 from a non-Mac host.

files: `build/BUILD.gn`, `build/config/apple/arch.gni`,
`build/config/apple/mobile_config.gni`, `build/config/compiler/BUILD.gn`,
`build/config/compiler/compiler.gni`, `build/config/ios/BUILD.gn`,
`build/config/ios/ios_sdk.gni`, `build/config/ios/ios_sdk_overrides.gni`,
`build/config/rust.gni`, `build/gn_logs.gni`, `build_overrides/build.gni`,
`build/rust/gni_impl/BUILD.gn`, `build/rust/gni_impl/rustc_print_cfg.py`,
`build/rust/known-target-triples.txt`,
`build/toolchain/apple/linker_driver.py`, `build/toolchain/apple/toolchain.gni`,
`build/toolchain/ios/BUILD.gn`,
`third_party/blink/renderer/build/scripts/scripts.gni`.

behaviour: adds armv7 as an iOS architecture and an `ios_clang_arm` toolchain.
The iOS device configuration derives `ios_runtime_version` from the target
architecture when Blink runs without BrowserEngineKit. Only the Yoko executable
adds the startup object directory to the library search path. The armv7
toolchain uses ld64, Thumb-2, the Objective-C runtime of the link floor, disabled Objective-C
dispatch objects for iOS 5, and aligned allocation for the build's libc++.
Every framework is weak-linked when the link floor is older than the compile
target. The linker driver drops empty archives and rewrites framework
arguments to weak links. On a Linux host it accepts an iOS SDK outside Xcode,
uses the otool beside ld64, omits the macOS SDK logs, and uses the CIPD gperf.
Before GN runs, `build.py` reads the armv7s iOS target from rustc and writes
`out/yoko-armv7/armv7-apple-ios.json` with the armv7 CPU and feature set.
The compiler keeps its Darwin layout without requiring VFPv4 or integer division. `IOS_LEGACY_RUNTIME` and
`IOS_USE_BROWSER_ENGINE_KIT` are published through blink_buildflags.

### 0002-base-ios5-message-pump-and-runtime

purpose: let base run on iOS 5 to 8 while it is compiled for iOS 9.

files: `base/BUILD.gn`, `base/logging.cc`,
`base/memory/discardable_shared_memory.cc`,
`base/message_loop/message_pump_apple.mm`,
`base/message_loop/message_pump_kqueue.cc`,
`base/message_loop/message_pump_kqueue.h`, `base/process/memory_mac.mm`,
`net/socket/udp_socket_posix.cc`.

behaviour: sets timer tolerance only when CoreFoundation exports it. Uses the system kqueue and EVFILT_MACHPORT only where the kernel has
them. Before iOS 9, each watched port gets its own Mach port set, the pump wakes
on EVFILT_USER, and a port is taken out of its set while its watcher receives.
A zero timeout replaces KEVENT_FLAG_IMMEDIATE before iOS 7. Logging skips
os_log on the legacy runtime. 32-bit Apple's `long` is not used as the atomic
word in discardable shared memory. BrowserEngineCore is linked only when the
BrowserEngineKit configuration is selected. UDP sockets use descriptor guards
when libSystem supplies both guard installation and guarded close.

### 0003-v8-ios-armv7-and-jit-region

purpose: run V8's ARM (32-bit) code generator and stack scanner on iOS Mach-O,
and give the JIT policy a way to put all generated code in one MAP_JIT region.

files: `v8/src/base/platform/platform-darwin.cc`,
`v8/src/base/platform/platform-posix.cc`, `v8/src/codegen/arm/constants-arm.h`,
`v8/src/codegen/arm/cpu-arm.cc`, `v8/src/codegen/arm/register-arm.h`,
`v8/src/libsampler/sampler.cc`, `v8/src/maglev/arm/maglev-assembler-arm-inl.h`,
`v8/src/maglev/maglev-assembler.h`,
`v8/src/wasm/baseline/arm/liftoff-assembler-arm-inl.h`,
`v8/src/wasm/wasm-code-manager.cc`, `v8/src/wasm/wasm-js.cc`,
`v8/src/flags/flag-definitions.h`, `v8/src/heap/code-range.cc`,
`v8/src/heap/code-range.h`, `v8/src/heap/heap.cc`, `v8/src/init/v8.cc`,
`v8/src/heap/base/asm/arm/push_registers_asm.cc`.

behaviour: uses the 32-bit Mach-O header on every 32-bit Darwin target, the
system instruction-cache flush, Apple's register convention, and the ARM signal
context. the ARM stack scanner shares `yoko_ios/compat/arm_stack.h` with
PartitionAlloc for the Mach-O entry and register spill.
on 32-bit iOS the platform page allocator handles ordinary allocations.
`--jit-region-mb` reserves one MAP_JIT region for all isolates. V8 checks
the size before converting it to bytes and falls back to the interpreter
if the reservation fails. unused pages are discarded within the mapping.
WebAssembly stays hidden while the region is in use.

### 0004-allocator-and-address-space-ios

purpose: keep PartitionAlloc from spreading allocations over a 32-bit iOS
address space and from asking for a second MAP_JIT region.

files:
`base/allocator/partition_allocator/src/partition_alloc/address_space_randomization.cc`,
`base/allocator/partition_allocator/src/partition_alloc/page_allocator_internals_posix.cc`,
`base/allocator/partition_allocator/src/partition_alloc/stack/asm/arm/push_registers_asm.cc`.

behaviour: 32-bit iOS takes the kernel's first fit instead of a random page
base. Its page allocator does not use MAP_JIT; V8 owns the process's one
region. The ARM stack scanner gets Mach-O symbol names and Thumb labels.

### 0005-mojo-net-and-cpu-features-ios

purpose: correct assumptions about 32-bit Apple alignment, ARM CPU features,
and APIs newer than the link floor in Mojo and net.

files: `mojo/core/channel.cc`, `net/base/apple/url_conversions.mm`,
`net/base/platform_mime_util_apple.mm`, `net/socket/socket_apple.h`,
`third_party/cpuinfo/src/src/arm/mach/init.c`.

behaviour: skips the max_align_t assertion on 32-bit Apple, where malloc still
returns 16-byte alignment. Builds the ARM cpuinfo feature set from the known
armv7 device family instead of 64-bit sysctls. Guards `NSURL.dataRepresentation`
and UTType, both absent before their iOS releases. Disables the Apple socket
workaround on 32-bit ARM, whose newest system predates the affected code.

### 0006-content-shell-yoko-hooks

purpose: connect content_shell to yoko's identity, site settings, error pages,
ad blocker, and find-in-page UI.

files: `content/shell/BUILD.gn`, `content/shell/browser/shell.h`,
`content/shell/browser/shell.cc`,
`content/shell/browser/shell_platform_delegate.h`,
`content/shell/browser/shell_content_browser_client.h`,
`content/shell/browser/shell_content_browser_client.cc`,
`content/shell/browser/shell_browser_context.cc`,
`content/shell/renderer/shell_content_renderer_client.cc`.

behaviour: removes `app/ios/shell_application_ios.mm` and the two upstream iOS
delegate sources from their content_shell targets, and defines `YOKO_IOS_UI` in
content_shell_lib. The browser client includes `yk_identity.h`, `yk_strings.h`,
and `yk_site_settings.h` under
`BUILDFLAG(IS_IOS) && defined(YOKO_IOS_UI)`. It returns yoko's user agent,
user-agent metadata, Accept-Language, and ClientHints delegate, applies yoko's
web preferences and leaves window creation and certificate decisions to
the iOS overrides in `yk_site_settings.mm`.
The platform delegate registers the subframe filter once through the browser
client callback. The renderer creates the ad-block agent for
each frame and writes yoko's error pages for load and HTTP failures. Shell
forwards the find request ID and match counts to the active tab. The browser
ignores results from a previous query.
The upstream Bluetooth delegates remain under their original condition.

### 0007-viz-software-output-core-animation

purpose: show software-composited frames in the web view's Core Animation
layer without BrowserEngineKit.

files: `components/viz/service/BUILD.gn`,
`components/viz/service/display_embedder/output_surface_provider_impl.cc`,
`components/viz/service/display_embedder/software_output_device_ios.h`,
`components/viz/service/display_embedder/software_output_device_ios.mm`,
`components/viz/service/frame_sinks/root_compositor_frame_sink_impl.cc`,
`ui/accelerated_widget_mac/BUILD.gn`,
`ui/accelerated_widget_mac/ca_layer_frame_sink_provider.h`.

behaviour: `LayerOutput` reads BGRA pixels into a Core Graphics bitmap
after checking the row and image sizes. it reuses the color space and
queues one main-thread presentation for the latest image. destroying
the output cancels a pending frame. The provider derives from UIView without
BrowserEngineKit, and the BrowserEngineKit framework and its call are removed
where the single-process configuration is used. The software output device is
created on iOS when BrowserEngineKit is not.

### 0008-media-h264-only-and-videotoolbox-guards

purpose: make pages negotiate only H.264 on both slices and avoid calling
VideoToolbox entry points that do not exist before iOS 11.

files: `media/base/supported_types.cc`, `media/BUILD.gn`,
`media/gpu/mac/video_toolbox_video_decoder.cc`.

the media build limits video to H.264 when the runtime predates the
compile target. Before iOS 11, the decoder checks for a decompression session
and an unsandboxed process. That path limits H.264 to 1920x1088.

### 0009-fonts-coretext-and-icu-time-zone

purpose: use ICU's calendar conversion with a 32-bit time_t, and avoid CoreText
and CoreGraphics constants that do not exist on older iOS.

files: `base/BUILD.gn`, `third_party/icu/source/common/putil.cpp`,
`third_party/icu/source/i18n/timezone.cpp`,
`third_party/skia/src/ports/SkTypeface_mac_ct.cpp`,
`third_party/skia/src/utils/mac/SkCreateCGImageRef.cpp`.

behaviour: on 32-bit iOS, base uses `time_exploded_icu.cc`. ICU reads the iOS
zone name from `/var/db/timezone/localtime` and replaces a stale zone rule with
the offset the clock reports. Skia checks the weak variation-axes attribute and
falls back to the device RGB space when named sRGB is unavailable.

### 0010-ui-legacy-availability-and-audio

purpose: use only the UIKit, CoreBluetooth, AVFoundation, and geolocation APIs
that the running iOS has.

files:
`components/memory_pressure/system_memory_pressure_evaluator_mac.cc`,
`media/audio/ios/audio_session_manager_ios.mm`,
`services/device/public/cpp/geolocation/system_geolocation_source_apple.mm`,
`ui/accessibility/platform/browser_accessibility_manager_ios.mm`,
`ui/base/clipboard/clipboard_format_type_ios.mm`,
`ui/display/ios/screen_ios.mm`, `ui/events/devices/input_device_observer_ios.mm`.

behaviour: accessibility bounds pass through the window on iOS 5. Clipboard format identifiers use their stable strings instead of
UTType. Screens fall back to the main screen before scenes, and screen bounds
are turned for a landscape interface on an old SDK. Mouse notifications do not
start before iOS 14. Audio session routes, input selection, category options,
sample rates, latencies, channel counts, and gain are each reached through an
availability or selector check, with the iOS 5 property names read by key.
Location permission starts updates without `requestWhenInUseAuthorization`
before iOS 8. The memory-pressure dispatch source is created only when
dlsym finds its type.

### 0011-web-view-and-date-controls-ios

purpose: make page text input, display-link timing, and
date/time choosers work on the old UIKit.

files:
`content/browser/renderer_host/render_widget_host_view_ios_uiview.mm`,
`components/input/web_input_event_builders_ios.mm`,
`components/viz/common/frame_sinks/external_begin_frame_source_ios.mm`,
`content/browser/date_time_chooser/ios/date_time_chooser_coordinator.mm`,
`content/browser/date_time_chooser/ios/date_time_chooser_view_controller.mm`.

behaviour: creates BrowserEngineKit's text interaction only where it exists.
Patch 0047 removes the upstream keyboard toolbar. The root view provides
keyboard coordinates on systems without window coordinate spaces.
On iOS 5 the scroll view keeps its original recognizers after removal. Display-link frame rate and next-vsync use the pre-iOS 10
properties. Date choosers use a popover where present, a form sheet on iPad
before iOS 8, and a picker sized to leave room for both actions. Touch
modifiers are read when the event exposes modifierFlags.

### 0012-select-table-fallback-ios

purpose: show the options of a `<select>` on systems without UIMenu.

files: `content/browser/renderer_host/web_menu_runner_ios.mm`.

behaviour: adds `YKSelectTableController`, a modal table with one section per
group, disabled rows, the selected row checked, cancel, and one completion. The
runner uses UIMenu on iOS 14 and later when UIKit can present the menu
and the initial selection is in range. Otherwise the table maps each row to
its original Blink index. On iPad the table is a form sheet.

### 0013-blink-armv7-abi-and-layout

purpose: keep Blink's structure sizes and bit-field layouts stable under
Apple's 32-bit ARM ABI.

files: `third_party/blink/renderer/platform/fonts/font_description.h`,
`third_party/blink/renderer/platform/fonts/font_variant_east_asian.h`,
`third_party/blink/renderer/platform/fonts/font_variant_numeric.h`,
`third_party/blink/renderer/platform/wtf/size_assertions.h`.

behaviour: the three bit-field structs are aligned as the unsigned they are
read as. Size assertions are reduced to a non-empty check on 32-bit Apple,
where 64-bit fields align to four bytes and the budgets do not match.

### 0014-suspend-safe-storage-and-sqlite

purpose: stop holding file locks while a single-process iOS app is suspended.

files: `components/services/storage/public/cpp/filesystem/BUILD.gn`,
`components/services/storage/public/cpp/filesystem/filesystem_impl.cc`,
`sql/BUILD.gn`, `sql/database.cc`.

behaviour: the storage filesystem skips its exclusive POSIX lock when the
single-process iOS configuration is selected. SQLite opens in shared locking
mode and disables WAL, whose connection holds a lock on the `-shm` file.

### 0015-chrome-root-store-ios

purpose: verify certificates against the Chrome Root Store on systems whose
own roots are too old.

files: `net/cert/ev_root_ca_metadata.h`, `net/cert/cert_verify_proc_ios.cc`
and `net/cert/internal/system_trust_store.cc`.

both argument templates set `chrome_root_store_only = true`. the iOS
verifier uses Chromium's EV metadata and bundled trust anchors. the platform
verifier keeps the result of SecTrustEvaluate on systems before iOS 12.
it copies the evaluated chain by index when Security lacks the copy API.

### 0016-angle-eagl-backend

purpose: give ANGLE an OpenGL ES display on iOS devices without Metal.

files: `third_party/angle/src/libANGLE/Display.cpp`,
`third_party/angle/src/libANGLE/renderer/gl/BUILD.gn`,
`third_party/angle/src/libANGLE/renderer/gl/eagl/DisplayEAGL.h`,
`third_party/angle/src/libANGLE/renderer/gl/eagl/DisplayEAGL.mm`,
`third_party/angle/src/libANGLE/renderer/gl/eagl/EaglSurface.h`,
`third_party/angle/src/libANGLE/renderer/gl/eagl/EaglSurface.mm`,
`third_party/angle/src/libANGLE/renderer/gl/gl_backend.gni`,
`third_party/angle/src/libANGLE/renderer/gl/renderergl_utils.cpp`.

behaviour: adds `DisplayEAGL`, which creates an OpenGL ES 2.0 EAGL context,
loads the OpenGLES framework's entry points with `dlopen`, makes the context
current on each calling thread, and exposes one RGBA8/depth24-stencil8 config.
`EaglSurface` handles both drawable and offscreen surfaces: the drawable
renderbuffer is allocated from a `CAEAGLLayer`, resized from its pixel size,
presented with `presentRenderbuffer:`, and exposed to ANGLE through a
framebuffer with a packed depth and stencil buffer. the backend checks
the attachments after a resize. it can bind an IOSurface video plane
as a texture when the context supports it. offscreen surfaces use `GL_RGBA8` and `GL_DEPTH24_STENCIL8` renderbuffers. The ANGLE GL
backend defines `ANGLE_ENABLE_EAGL` and links OpenGLES on iOS. Passthrough
shaders are disabled when the vertex stage has no texture units, as on the
PowerVR SGX under iOS 5 and 6.

### 0017-gpu-compositing-through-angle-opengles

purpose: choose ANGLE's OpenGL ES implementation where Metal is absent and
draw the GPU compositor into the web view's layer.

files: `components/viz/service/display/overlay_processor_interface.cc`,
`gpu/ipc/service/image_transport_surface_ios.mm`,
`ui/accelerated_widget_mac/BUILD.gn`,
`ui/accelerated_widget_mac/ca_layer_frame_sink_provider.h`,
`ui/accelerated_widget_mac/ca_layer_frame_sink_provider.mm`,
`ui/gl/init/gl_factory_ios.mm`.

behaviour: looks up `MTLCreateSystemDefaultDevice` through `dlsym` and offers
`ANGLEImplementation::kOpenGLES` alone when the device lacks Metal or the iOS 13 selector `supportsFamily:`.
When that implementation is active, the image transport surface creates a
`NativeViewGLSurfaceEGL` with the `CAEAGLLayer` named by the surface handle and
returns no overlay presenter, and overlay processing uses the stub. The
`CALayerFrameSinkProvider` becomes a `CAEAGLLayer` view in the single-process
configuration, publishes a locked `layerForHandle:` lookup for the GPU thread,
keeps weak references to both the view and its layer and applies the screen
scale. iOS 6 uses full swaps to avoid a second SGX color buffer.
The accelerated widget target links OpenGLES when BrowserEngineKit is not
used.

### 0018-gpu-background-park-and-iosurface-handles

purpose: keep OpenGL ES work out of the background and make IOSurface handles
usable in a one-process build without Dawn.

files: `content/gpu/BUILD.gn`, `content/gpu/in_process_gpu_thread.cc`,
`content/gpu/in_process_gpu_thread.h`,
`content/gpu/in_process_gpu_thread_ios.mm`,
`gpu/command_buffer/service/shared_image/iosurface_image_backing.mm`,
`ui/gfx/BUILD.gn`, `ui/gfx/gpu_memory_buffer_handle.cc`,
`ui/gfx/mojom/native_handle_types_mojom_traits.cc`.

behaviour: the in-process GPU thread watches the application background
notifications for the ANGLE OpenGL ES implementation. On background it posts
a task to the GPU thread, waits for that thread's queued work to finish and
the thread to park, and releases it on foreground. Each interruption owns
its wakeup. Cleanup removes the observers. The GPU thread calls
`glFinish` before waiting. The IOSurface shared image backing does not
allocate a Dawn texture cache when Dawn is not built. A GpuMemoryBufferHandle
on single-process iOS creates its IOSurface shared memory region only when the
handle crosses Mojo, avoiding the export for every video frame; the Mojo
traits perform that export when the handle is serialized.

### 0019-content-shell-legacy-entry

purpose: keep iOS scene and web-test entry points out of the single-process
content shell.

files: `content/shell/BUILD.gn`, `content/shell/app/ios/shell_application_ios.h`,
`content/shell/app/shell_main.cc`.

behaviour: removes `web_tests_support_ios.{h,mm}` from `content_shell_app` and
the web-test branch and include from `shell_main.cc`, so the browser process
only calls `RunShellApplication`. The header declares only that function; the
scene and application delegate classes that need UIScene and UISceneSession
are gone. No UIScene symbol is linked into the legacy executable.

### 0020-ffmpeg-armv7-ios-config

purpose: let the armv7 slice use FFmpeg for H.264-only media without adding a
generated configuration blob.

files: `third_party/ffmpeg/ffmpeg_generated.gni`,
`third_party/ffmpeg/chromium/config/ios_armv7.h`,
and the authored `third_party/ffmpeg/chromium/config/{Chrome,Chromium}/ios/arm-neon/`
configuration files (`config.h`, `config_components.h`, the codec, parser,
bitstream-filter, demuxer, muxer and protocol lists, `libavutil/avconfig.h`,
and `libavutil/ffversion.h`).

behaviour: The armv7 configuration
includes the existing arm64 iOS configuration and overrides the
architecture-dependent values (ARMv7, VFPv3, NEON, Thumb, the Cortex-A8 macro
set) and the component and list selections. The FFmpeg source selection adds
the ARM H.264, audio and NEON sources to the iOS arm build. H.264 is the only
video decoder offered to pages.

### 0021-videotoolbox-legacy-h264

purpose: decode H.264 through VideoToolbox on iOS 6 to 10, where the hardware
decoder exists behind the older framework and before iOS 11's feature query.

files: `media/gpu/mac/video_toolbox_h264_accelerator.cc` and
`media/gpu/mac/video_toolbox_decompression_session_manager.mm`.

behaviour: looks up `CMVideoFormatDescriptionCreateFromH264ParameterSets` at
run time and, when it is absent before iOS 7, builds the format description
from an `avcC` sample-description atom with four-byte NAL lengths.
Decoded frames request IOSurface backing in their
image configuration on iOS.

### 0022-file-upload-before-ios14

purpose: keep the file input working before UTType and the content-type
document picker exist.

files: `ui/shell_dialogs/select_file_dialog_ios.mm`.

the dialog resolves filename extensions only when both UTType and the
document picker support content types. Otherwise it offers the photo library through
`UIImagePickerController`, writes the chosen image to a temporary JPEG file,
and reports that file to the listener. On iPad it uses the popover
presentation when available and a `UIPopoverController` before iOS 8, with
popover dismissal reported as a cancel. The dialog answers once.

### 0023-camera-and-gamepad-availability

purpose: avoid touching GameController and AVFoundation names that are absent
on iOS 5 and early iOS 6.

files: `device/gamepad/game_controller_data_fetcher_mac.h`,
`device/gamepad/game_controller_data_fetcher_mac.mm`,
`device/gamepad/gamepad_platform_data_fetcher.h`,
`media/base/mac/video_capture_device_avfoundation_helpers.mm`.

behaviour: the game controller fetcher is added only on iOS 14 and later, where
the product category, haptics and extended controller buttons it uses exist.
camera discovery returns an empty list before iOS 14. older systems lack
the `suspended` query and iOS versions before 10 also lack the device type names.

### 0024-linux-arm64-v8-generators

purpose: make a native aarch64 Linux host able to build the V8 generator tools
that the iOS armv7 build runs.

files: `build/toolchain/linux/BUILD.gn`, `v8/tools/run.py`,
`build/config/rust.gni`, `build/rust/std/BUILD.gn`,
`third_party/node/node.py`.

behaviour: the Linux `clang_arm` generator toolchain uses the armhf sysroot's
hard-float ABI when an aarch64 host builds iOS arm. V8's run wrapper runs
`clang_arm` commands through the interpreter named by `YOKO_QEMU_ARM` with the
armhf sysroot where the host has no aarch32 execution. The Rust prebuilt
standard library is not selected for an iOS target, and rustc inputs name the
configured Rust sysroot. The Node wrapper uses `YOKO_NODE` when that variable
names a host binary.

### 0025-content-shell-without-web-tests

purpose: keep the content shell's web-test targets and actions out of the iOS
build.

files: `content/shell/BUILD.gn`.

behaviour: `support_web_tests` is false on iOS, so `content_shell_app` does not
depend on `//content/web_test:web_test_browser`,
`//content/web_test:web_test_common`, or
`//content/web_test:web_test_renderer`. The web-test helper sources that already
sit in `content_shell_lib` are not gated by this variable and remain. The iOS
build has no web-test mode.

### 0026-base-test-without-trace-processor

purpose: keep Perfetto's trace-processor test library out of a build that does
not read traces.

files: `base/test/BUILD.gn`.

behaviour: declares `base_test_trace_processor`, defaulting to
`!is_cronet_build`. The trace-processor public dependencies, test sources and
the iOS bundle and link dependencies in `test_support` are added only when the
variable is true. The trace-processor target definition remains for builds that
use it; a build argument of false leaves `test_support` without the dependency.
The iOS checks inside the gated block are kept.

### 0027-content-shell-without-crashpad

purpose: build and start the content shell without Crashpad when the host or
system cannot supply it.

files: `content/shell/BUILD.gn`,
`content/shell/app/shell_main_delegate.cc`.

the shell exports its build options in `shell_features.h`. the GN argument
`content_shell_crash_reporter` controls the client sources, dependencies
and `SHELL_USE_CRASHPAD` flag. the iOS build omits crash keys and Crashpad
initialization when reporting is disabled.

### 0028-content-shell-without-web-test-code

purpose: keep the content shell's web-test entry points out of a build that has
no web-test mode.

files: `content/shell/BUILD.gn`,
`content/shell/app/shell_main_delegate.h`,
`content/shell/app/shell_main_delegate.cc`.

the shell and its callers use the same `SHELL_HAS_WEB_TESTS` flag from
`shell_features.h` so the layout of `ShellMainDelegate` agrees across targets.
when `support_web_tests` is false the shell omits the runner, test clients
and mock OS settings provider.

### 0029-skip-ios14-controllers-on-armv7

purpose: keep the armv7 slice out of GameController code that needs iOS 14
and cannot compile with the iOS 5 dispatch object ABI.

files: `ui/events/devices/input_device_observer_ios.mm`,
`device/gamepad/BUILD.gn`,
`device/gamepad/gamepad_platform_data_fetcher.h`.

behaviour: the armv7 build defines `OS_OBJECT_USE_OBJC=0` to keep the iOS 5
dispatch object ABI, so the GameController headers that declare strong
dispatch queue properties cannot be imported. armv7 cannot run iOS 14 and has
no GameController mouse support, so the mouse observer class is compiled out
and the gamepad target leaves the GameController fetcher sources and framework
out of the armv7 slice. The factory registration is compiled out with it.
arm64 keeps the sources behind the existing iOS 14 availability checks.

### 0030-import-foundation-before-ios-clipboard-types

purpose: declare `NSInteger` before the iOS clipboard header uses it.

files: `ui/base/clipboard/clipboard_ios.h`.

behaviour: the header declares an `NSInteger` member but did not include a
header that defines it. The Mac clipboard header includes
`base/apple/foundation_util.h` for the same reason; the iOS header now does
too, so `ClipboardIOS` parses and keeps its `Clipboard` base class.

### 0031-drop-autofill-ios-web-webkit-sources

purpose: keep the content shell from compiling autofill iOS helpers that need
WebKit sources this tree does not carry.

files: `components/autofill/ios/common/BUILD.gn`.

behaviour: `components/autofill/core/browser` includes only the feature flags
from the iOS common target. The target's field data holder and JavaScript
helpers need the `ios/web` field and content world classes, which are part of
the full iOS browser and not the content shell. The target now compiles only
`features.mm` and drops the `ios/web` dependencies. The targets that use the
removed helpers are not part of this build.

### 0032-guard-bek-layer-handle-on-ios

purpose: compile the child process launcher without the BrowserEngineKit layer
handle handoff when the single-process configuration is used.

files: `content/browser/child_process_launcher_helper_ios.mm`.

behaviour: the launcher's layer handle XPC message sets the `handle` property
on `CALayerFrameSinkProvider`. That property exists only in the BrowserEngineKit
hosting view variant; the single-process configuration builds the class as a
plain UIView with a Core Animation layer. The layer handle block is guarded by
`IOS_USE_BROWSER_ENGINE_KIT`, so the non-BrowserEngineKit build no longer
references the missing property. The rest of the launcher and the
BrowserEngineKit configuration are unchanged.

### 0033-declare-nsobject-in-the-ios-process-header

purpose: let the iOS child process header compile when it is the first
Objective-C header included.

files: `content/browser/child_process_launcher_helper.h`.

behaviour: the iOS `ChildProcessLauncherHelper` declares `GetProcess`
returning `NSObject*` in the Objective-C++ view of the header, but the header
did not include a header that declares `NSObject`. A forward declaration
guarded by `BUILDFLAG(IS_IOS)` and `__OBJC__` supplies the class without
pulling Foundation into C++ translation units.

### 0034-use-cgfloat-literals-for-the-text-selection-scale

purpose: keep the iOS 17 text selection scale compiling with the 32-bit
`CGFloat` type.

files: `content/browser/renderer_host/render_widget_host_view_ios.mm`.

behaviour: `CGFloat` is `float` on armv7 and `double` on arm64. The literals
`1.0` and `0.65` made `std::min` and `std::max` deduce conflicting types on
armv7. Casting both bounds with `CGFloat(...)` gives the templates one type on
both slices.

### 0036-keep-ios-link-version-warnings-nonfatal

purpose: link objects built for a newer iOS target against the older runtime
floor without the expected object version warnings becoming errors.

files: `build/config/compiler/BUILD.gn`.

behaviour: the iOS slices compile for iOS 9.0 and link for 5.0 or 7.0. The
linker reports each object whose minimum version is newer than the link target
as a warning, and the global `-Wl,-fatal_warnings` option turns those warnings
into errors. Fatal linker warnings are now omitted on iOS when
`ios_runtime_version` differs from `ios_deployment_target`. Other Apple
platforms and iOS builds with a matching deployment target keep the flag.

### 0037-use-small-partition-pools-for-yoko

on arm64, PartitionAlloc
tries two adjacent 1 GiB pools before main. If iOS refuses the mapping,
it retries with 512 MiB and then 256 MiB per pool.
The armv7 allocator does not use this reservation.

### 0038-check-optional-scroll-delegates

Chromium sends scroll callbacks directly. Check each optional selector
before delivery so ending a drag works without a target offset callback.

### 0039-present-metal-frames-in-the-web-view

Without BrowserEngineKit the GPU and view share a process. Attach the
compositor layer to the view on the main queue and detach it on teardown.

### 0040-list-font-families-without-mapping-fonts

On iOS 6, asking CoreText for all font descriptors maps the system fonts
into the browser's 32-bit address space. Use the family names from UIFont
when CoreText cannot list names directly. Explicit font collections still
use their own descriptors.

### 0041-use-bundled-color-emoji

Blink tries the local AppleColorEmoji.ttf through Skia Fontations for
emoji presentation. Text presentation and missing glyphs use system fallback.
The local font in app/fonts comes from Yozora. Keep it and packages containing
it out of public releases. See app/NOTICE-Emoji.txt.

### 0042-reduce-armv7-response-buffers

Each concurrent response reserves a Mojo ring buffer. Use 64 KiB on armv7
to keep concurrent downloads from reserving 512 KiB each in the browser.
The buffer limits a single transfer chunk, not the size of the response.

### 0043-reject-unmappable-shared-memory-on-armv7

On armv7 the temporary mapping used to verify a Mach memory entry can
fail when no contiguous space remains. Reject that entry as invalid.
A mismatch between requested and actual permissions still fails the check.

### 0044-skip-missing-armv7-font-families

On iOS 6 even a single missing family can make CoreText map all system
fonts. The same happens when only the case differs. Match CSS names
without regard to case and pass the installed spelling to CoreText.
Character fallback still asks CoreText for a glyph using Helvetica as
its starting font when the requested family is absent.

### 0053-align-armv7-partition-mappings

use the Mach alignment mask for anonymous PartitionAlloc reservations on armv7.
the kernel can use aligned gaps without allocating extra space for trimming.
the regular allocator handles failed reservations and releases its emergency reserve.

### 0054-forward-critical-pressure-on-armv7

keep critical pressure critical for visible armv7 renderers. moderate pressure
starts incremental marking. critical pressure asks V8 to collect immediately.

### 0055 to 0059

enable the touch ACK timer on iOS. start the display link paused and ignore
repeated timestamps. use the 24 MHz Mach clock ratio directly when present.
a lone kqueue wakeup has no native callback. on armv7 only one best-effort
task runs in each thread group. Blink raises rendering priority after two
frame intervals or 100 ms, whichever comes first.

ES2 has one framebuffer binding. EAGL checks the attachments and keeps the
drawable color buffer for partial swaps. depth and stencil are discarded.
Skia keeps 128 single-character CoreText results per thread. Blink reserves
space for keyframes and effects. the V8 parser reuses existing string
constants for common names.

### 0060 to 0066

submit samples on a VideoToolbox thread. drain submissions before invalidating
the session. keep up to four released IOSurfaces of at most 4 MiB each per
converter. reuse requires matching size, format, color space and usage.
the release token orders the next update. EAGL imports 8-bit R and RG planes
only when the context supports the IOSurface selector and two-channel textures.

the video surface uses the next refresh after a delayed display callback.
a newer frame covering the deadline can replace an expired cadence choice.
the YUV shader keeps its conversion uniforms until the color space changes.

Blink keeps four successfully decoded web fonts, each up to 128 KiB encoded
and 512 KiB decoded. lookup compares every source byte. offset reads use
the layout object already updated for that read. a path query at zero skips
the total length walk. the software image cache can use JPEG decode sizes
between full and half size and at the decoder's smallest scale. read-only
Mach entries use the mapping already returned to the writer.

### 0067-match-ios-link-outputs

the iOS linker writes Yoko without a separate Yoko.unstripped file.
declare only the output it produces so Ninja can reuse the link.

### 0068-retry-aligned-superpages-on-armv7

keep the Mach alignment mask when PartitionAlloc suggests the next superpage.
if the search runs out of space, retry from zero before releasing the reserve
and search again without the padding required by mmap.

### 0070-recover-interrupted-v8-start

mark JIT startup before V8 freezes its flags. clear the marker once Blink
initializes the main isolate. if the marker cannot be created, use the interpreter.

### 0071-omit-iosurface-dawn-cache-without-dawn

exclude the IOSurface WebGPU representation and its cache when Skia builds
without Dawn. those symbols are absent from the GPU library.

### 0140-align-arm64-partition-pools

on iOS 15 the two adjacent pools can fall back to 256 MiB each when mmap
cannot fit the padding for alignment. use the Mach alignment mask for the
arm64 pool reservation before trying mmap. keep the random first hint and
the smaller pool sizes if the kernel cannot reserve the requested range.

### 0142-skip-elf-bti-note-on-ios

the arm64 snapshot signs return addresses. the V8 runtime authenticates
them when walking the stack. keep both on the same control flow setting.
omit `-mmark-bti-property` for iOS assembly because clang crashes when it
tries to emit the ELF note into a Mach-O object.

### 0143-size-pools-for-embedded-web-views

use the same 1 GiB starting pool and smaller retries for YKWebView hosts
as for yoko. checking the executable name left embedded Chromium with
the large reservation, which failed during library initialization on iOS 16.

### 0144-resize-the-widget-on-layout

update the requested renderer size before sending screen rectangles. a
fullscreen rotation can change the widget bounds without a scroll event.

### 0145-advance-video-queue-on-dropped-frames

a dropped picture completes its slot without posting an empty frame.
in-order frames bypass the reorder buffer. a reset invalidates queued
conversions before they import a surface.

### 0146-streamline-detached-dom-insertion

a detached node has no parent to remove it from. preserve the fragment,
template and shadow host checks when inserting cloned subtrees.

### 0147-skip-unchanged-latin1-lowercase-copies

scan short one-byte strings before allocating the lowercase result.
the armv7 snapshot uses the x86 builtin profile. drop the old block
counts, branch hints and graph hash for StringToLowerCaseIntl because
the scan changes its control flow. keep its call count for ordering.

### 0148-record-full-canvas-fills-as-ovals

record full turns as ovals for fills without path effects. preserve the
start angle and sweep for strokes and partial arcs.

### 0149-check-short-ascii-strings-in-words

check four bytes at a time in short sequential strings. the latin-1
table handles external strings, non-ascii bytes and the remaining tail.

### 0150-retire-video-submissions-on-seek

skip queued samples from previous seeks and retire their contexts without
reporting stale decoder errors. drain only live samples on format changes.

### 0151-limit-video-surfaces-and-check-import

use software decoding before iOS 11 where EAGL cannot bind video planes.
keep two released surfaces on low-memory devices and retain an extra handle
only when creating a shared image.

### 0152-avoid-redundant-scroll-and-dom-work

skip snap strategy allocation without snap data and avoid setting identical
view frames. check for pending restoration before inspecting navigation
history. skip ancestry walks when attaching detached subtrees to the page.

### 0153-skip-empty-attribute-scans-and-offscreen-reads

handle an immediate closing angle bracket without scanning for attributes.
return transparent pixels for a fully out-of-bounds canvas read after origin
and size checks.

### 0154-parse-decimal-digits-in-pairs

combine two pairs of decimal digits in the small integer path. bound scalar
and vector reads by the remaining JSON input.

### 0155-count-compositor-video-frames

show aggregate frame submissions and dropped frames separately from UI
display link callbacks while the debug overlay is visible.

### 0156-map-legacy-videotoolbox-frames

allow H.264 hardware decoding before iOS 11 without the private EAGL
plane binding. hold the Core Video read lock through the lifetime of the
mapped NV12 frame. try the same path if shared image creation fails.

0157 limits speculative GPU transfer buffer growth on 32-bit iOS. Large individual uploads can still request their full size.

## known omissions

- EAGL cannot import video planes on systems without the IOSurface binding
  selector. the video surface is a compositor layer, not a native overlay.
- Content shell has no iOS web-test application and no ShellAppDelegate or
  ShellAppSceneDelegate. `content_shell_app` does not depend on
  `//content/web_test`. The embedder's own application entry provides
  `RunShellApplication`.
- The embedder's own store, dialogs, settings, error-page management,
  ad-block UI, and identity strings. The content shell only calls the hooks
  the embedder's headers declare.
