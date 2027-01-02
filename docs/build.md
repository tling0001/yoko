# build

## host

```bash
meow test
meow build
```

[meow](https://github.com/sqmrak/meow), Python 3, git, tar, curl, ninja, C and C++
compilers, SQLite headers and the theos checkout are the host tools. `meow test` builds the C
tests in `tests/` with `-Wall -Wextra -Werror -pedantic` under AddressSanitizer
and UndefinedBehaviorSanitizer and runs the Python checks for strings, version,
arguments and the patch manifest. `meow list` shows every target, `meow plan NAME`
prints the commands and what is stale, `meow why NAME` says what made a step
stale.

`meow build` runs the host tests and builds two deb files and five ipas.
the [packages](packages.md) land in `build/packages/`. each step keeps its own
objects under `build/engine/`.

## ios

```bash
meow build engine-fetch
meow build engine-setup
meow build engine-armv7
meow build yoko-armv7
meow build yoko-armv7-ipa
```

- `engine-fetch` downloads or validates the pinned Chromium
  `150.0.7871.222` source tarball and extracts it under
  `build/engine/chromium`. The tarball hash is checked before extraction and
  the tree is moved into place only after the extraction succeeds.
- `engine-setup` installs the host tools, the compile SDK and the link SDKs.
  On an x86_64 Linux host it fetches Chromium's Linux clang, Rust, GN and node.
  On an arm64 Linux host it uses native clang and GN when they are the required
  versions, and fetches the release's Node and Rust for arm64 when the native
  tools do not match. The compile SDK is fetched from the pinned
  `iPhoneOS26.2.sdk` revision. The link SDKs are built from the installed
  theos SDKs: iPhoneOS 5.1 for armv7 and iPhoneOS 16.5 for arm64. The armv7
  start object is `crt1.3.1.o` from the 5.1 SDK; arm64 uses its own.
- `engine-prepare` reads `patches/ios/manifest.txt`, checks every SHA-256,
  applies the series to the source and copies `engine/yoko_ios` to
  `yoko_ios/`. It keeps a pristine copy of every changed file under
  `build/engine/patch-state`, so a changed manifest can be replayed without
  unpacking the whole Chromium tree again.
- `engine-armv7` and `engine-arm64` run GN and Ninja in separate output
  directories. armv7 compiles for iOS 9.0 with emulated thread-local storage
  and links for 5.0 against the 5.1 link SDK. arm64 compiles for iOS 9.0 and
  links for 7.0 against the 16.5 link SDK. Both use weak framework imports and
  the compiler's availability checks.
- `stage-armv7` and `stage-arm64` copy the executable, `content_shell.pak`,
  `icudtl.dat`, the optional V8 snapshot, the strings, the icons, the launch
  images and the glyphs into a `Yoko.app`, then sign the executable with
  `ldid` and `app/entitlements.plist`.
  The universal IPA keeps the armv7 bundle's iOS 5 minimum and adds launch
  images for newer notched iPhones; the arm64-only bundle uses its launch
  storyboard.

`meow build yoko-armv7-ipa` and `meow build yoko-arm64-ipa` write the two ipas.
`meow build yoko-armv7` and `meow build yoko-arm64` write the deb packages.
the version comes from `app/Info.plist` and the two control files.
the arm64 deb has a separate signing stage. see [packages](packages.md).

## GitHub Actions

The `Build IPAs` workflow builds each slice on `ubuntu-24.04`, with up to six
sequential 4-hour-45-minute checkpoints per slice. Between checkpoints,
GitHub Actions cache carries that slice's Ninja output directory so the next
fresh runner resumes the incremental build instead of starting over. The
slices run sequentially to avoid competing for the repository's 10 GB Actions
cache allowance. A missing or oversized checkpoint stops the pipeline rather
than silently restarting a full build. Completed slices publish their bundle
and IPA artifacts for the packaging job.

## variables

the defaults are under `build/engine`; every root can be moved:

- `YOKO_ENGINE_WORK`, `YOKO_ENGINE_SRC`, `YOKO_ENGINE_DL` and
  `YOKO_ENGINE_ARTIFACTS`: the work tree, the Chromium source, the tarball
  cache and the per-slice artifacts.
- `YOKO_COMPILE_SDK_VERSION` (default `26.2`), `YOKO_COMPILE_SDK_DIR`,
  `YOKO_COMPILE_SDK`: the header SDK. `YOKO_COMPILE_SDK_GIT` and
  `YOKO_COMPILE_SDK_REV` change its source.
- `YOKO_LINK_SDK_VERSION_ARMV7` (default `5.1`),
  `YOKO_LINK_SDK_VERSION_ARM64` (default `16.5`), their `YOKO_LINK_SDK_BASE_*`,
  `YOKO_LINK_SDK_*`, `YOKO_CRT_DIR_*` and `YOKO_CRT_SOURCE_*`: the link stubs
  and the start object.
- `YOKO_CLANG_DIR`, `YOKO_RUST_DIR`, `YOKO_GN`, `YOKO_NODE`: host tools. Set
  these to a native set when the default package is not usable on the host.
  `YOKO_CLANG_DIR` needs the Chromium-version clang and its Darwin builtins;
  `YOKO_BUILTINS_ARCHIVE` points at the armv7 `libclang_rt.ios.a`.
- `YOKO_THEOS`, `YOKO_LDID`, `YOKO_LIPO`: the theos tree and the signing and
  fat-binary tools.
- `YOKO_QEMU_ARM`: the user-mode ARM runner for the 32-bit V8 generators on an
  arm64 Linux host. The setup provides one; set this to another.
- `YOKO_JOBS` or `MEOW_JOBS`: the Ninja jobs.
- `YOKO_PATCH_DIR` and `YOKO_PATCH_MANIFEST`: another patch directory and its
  manifest.
- `YOKO_ENGINE_TARBALL` or `YOKO_ENGINE_URL`: use an existing tarball or a
  mirror. The pinned SHA-256 still has to match.

## performance inputs

build the engine objects first, then link both executables with their own
order files. the second command reuses the same ninja directories.

```bash
meow build engines-fast
YOKO_PGO=use YOKO_ORDER=use meow build engine-armv7 engine-arm64
```

keep both variables set when building packages. without them the package
steps use the baseline GN arguments. `meow build engine-profiles` prepares
only the profiles. arm64 uses ThinLTO with PGO. armv7 keeps native objects
because cctools cannot read clang 23 summary version 13.

the default files live in `build/engine/optimized` as `<slice>.profdata`
and `<slice>.order`. override them with `YOKO_PGO_PROFILE_ARMV7`,
`YOKO_PGO_PROFILE_ARM64`, `YOKO_ORDER_FILE_ARMV7` or `YOKO_ORDER_FILE_ARM64`.
the unsuffixed variables apply to either slice without an override.
see [profiles](../pgo/README.md) and [function order](../order/README.md).

ANGLE's OpenGL ES path and the armv7 FFmpeg
configuration are part of the patched build by default. `YOKO_ANGLE_GL=0` and
`YOKO_MEDIA_FFMPEG=0` are not removal switches: the GN arguments carry `true`;
change `args/ios-*.gn` for a foundation build without them.

## packaging

the deb files are `com.sqmrak.yoko.armv7` and `com.sqmrak.yoko`. They put the
bundle at `/var/jb/Applications/Yoko.app`; on a rootful jailbreak `postinst`
moves it to `/Applications/Yoko.app`, and `postrm` removes the moved copy.
`preinst` checks the device's 32-bit or 64-bit class and the iOS version and
refuses a slice the device cannot run. The ipa payload is `Payload/Yoko.app`.
The bundle identifier is `com.sqmrak.yoko`.

## the Chromium tree

`build/engine/chromium` is disposable. The source marker, the patch manifest
and the overlay stamp make the fetch, patch and build steps safe to rerun.
The patches are described in [patches/README.md](../patches/README.md).
`engine/yoko_ios/BUILD.gn` defines the C core, the compatibility source set, the
shell source set and the `Yoko` executable. The executable links content shell
and the shell source set in one process.
