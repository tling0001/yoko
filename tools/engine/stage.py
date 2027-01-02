#!/usr/bin/env python3
"""stage and sign one Yoko.app from the engine artifacts and app resources

the bundle is assembled beside its final path, signed with ldid and moved
into place only after every required resource was found. the executable, the
content shell pak, icudtl.dat, Info.plist, icons, launch images, glyphs and
the four localizations are all required; snapshot_blob.bin is copied when the
engine produced it.
"""

import argparse
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

ICONS = {
    "Icon.png": 57,
    "Icon@2x.png": 114,
    "Icon-57.png": 57,
    "Icon-57@2x.png": 114,
    "Icon-60.png": 60,
    "Icon-60@2x.png": 120,
    "Icon-60@3x.png": 180,
    "Icon-72.png": 72,
    "Icon-72@2x.png": 144,
    "Icon-76.png": 76,
    "Icon-76@2x.png": 152,
    "Icon-83.5@2x.png": 167,
}
LAUNCH = {
    "Default.png": (320, 480, 1),
    "Default@2x.png": (320, 480, 2),
    "Default-568h@2x.png": (320, 568, 2),
    "Default-667h@2x.png": (375, 667, 2),
    "Default-736h@3x.png": (414, 736, 3),
    "Default-812h@3x.png": (375, 812, 3),
    "Default-844h@3x.png": (390, 844, 3),
    "Default-896h@2x.png": (414, 896, 2),
    "Default-896h@3x.png": (414, 896, 3),
    "Default-926h@3x.png": (428, 926, 3),
    "Default-Portrait.png": (768, 1024, 1),
    "Default-Portrait@2x.png": (768, 1024, 2),
    "Default-Landscape.png": (1024, 768, 1),
    "Default-Landscape@2x.png": (1024, 768, 2),
    "Default-Portrait@2x~ipad.png": (768, 1024, 2),
    "Default-Landscape@2x~ipad.png": (1024, 768, 2),
    "Default-Landscape-736h@3x.png": (736, 414, 3),
    "Default-Portrait-1112h@2x.png": (834, 1112, 2),
    "Default-Landscape-1112h@2x.png": (1112, 834, 2),
    "Default-Portrait-1366h@2x.png": (1024, 1366, 2),
    "Default-Landscape-1366h@2x.png": (1366, 1024, 2),
}
LANGUAGES = ("en", "ru", "ja", "zh-Hans")
STRINGS = ("Localizable.strings", "InfoPlist.strings")


class StageError(RuntimeError):
    pass


def png_size(path):
    data = path.read_bytes()[:24]
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        raise StageError("%s is not a png" % path)
    if data[12:16] != b"IHDR":
        raise StageError("%s has no IHDR before its image data" % path)
    return struct.unpack(">II", data[16:24])


def read_plist(path):
    try:
        with path.open("rb") as stream:
            return plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        raise StageError("%s is not a readable plist: %s" % (path, error)) from error


def require_file(path, label):
    if not path.is_file():
        raise StageError("required %s is missing: %s" % (label, path))
    return path


def check_armv7_imports(symbols):
    # dyld binds data before main, even when the code using it has a runtime guard
    prefixes = ("_AVAudioSession", "_CBAdvertisementData", "_CTRadioAccessTechnology",
                "_NSForegroundColor", "_OBJC_", "_UIAccessibilityTrait",
                "_kCMFormatDescription", "_kCVImageBuffer", "___emutls_", "___atomic_")
    missing = []
    for line in symbols.splitlines():
        if " external _MTLCreateSystemDefaultDevice " in line:
            missing.append("_MTLCreateSystemDefaultDevice")
            continue
        if "(dynamically looked up)" not in line:
            continue
        name = line.partition(" external ")[2].split(" ", 1)[0]
        # chromium reads the whole transfer table on iOS 6, including absent weak data
        if " weak " in line and not name.startswith(("_kCVImageBufferTransferFunction_",
                                                    "_kCMFormatDescriptionTransferFunction_")):
            continue
        if name.startswith(prefixes):
            missing.append(name)
    if missing:
        raise StageError("unresolved armv7 imports: " + ", ".join(sorted(missing)))


def validate_foxium(pictures, info):
    names = [name.replace("Icon", "Foxium", 1) for name in ICONS]
    for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
        icons = info.get(key, {}).get("CFBundleAlternateIcons", {})
        if icons.get("Foxium", {}).get("CFBundleIconFiles") != names:
            raise StageError("missing or invalid Foxium icons in " + key)
    for name, edge in ICONS.items():
        path = require_file(pictures / "foxium" / name, "Foxium icon")
        if png_size(path) != (edge, edge):
            raise StageError("wrong Foxium icon size: " + str(path))


def validate(engine, slice_name, artifact_dir, out, pictures, info, entitlements):
    executable = require_file(artifact_dir / "Yoko", "engine executable")
    if slice_name == "armv7":
        nm = require_file(engine.clang_dir / "bin" / "llvm-nm", "llvm-nm")
        result = subprocess.run([nm, "-m", "-u", executable], capture_output=True, text=True)
        if result.returncode or not result.stdout.strip():
            raise StageError("cannot inspect armv7 imports: " + result.stderr.strip())
        check_armv7_imports(result.stdout)
    require_file(artifact_dir / "content_shell.pak", "content shell pak")
    require_file(artifact_dir / "icudtl.dat", "icu data")

    info_data = read_plist(require_file(info, "app Info.plist"))
    if info_data.get("CFBundleIdentifier") != "com.sqmrak.yoko":
        raise StageError(
            "%s: CFBundleIdentifier is not com.sqmrak.yoko" % info
        )
    if info_data.get("CFBundleExecutable") != "Yoko":
        raise StageError("%s: CFBundleExecutable is not Yoko" % info)

    entitlements_data = read_plist(require_file(entitlements, "entitlements"))
    if entitlements_data.get("application-identifier") != "com.sqmrak.yoko":
        raise StageError(
            "%s: application-identifier is not com.sqmrak.yoko" % entitlements
        )
    if "dynamic-codesigning" not in entitlements_data:
        raise StageError("%s: dynamic-codesigning is missing" % entitlements)

    for language in LANGUAGES:
        for name in STRINGS:
            path = (
                engine.root
                / "app"
                / "l10n"
                / ("%s.lproj" % language)
                / name
            )
            require_file(path, "%s localization (%s)" % (language, name))

    icons = pictures / "icons"
    icon_names = set(ICONS)
    for entry in info_data.get("CFBundleIconFiles", []):
        if isinstance(entry, str):
            icon_names.add(entry)
    for table in ("CFBundleIcons", "CFBundleIcons~ipad"):
        primary = info_data.get(table, {}).get("CFBundlePrimaryIcon", {})
        for entry in primary.get("CFBundleIconFiles", []):
            if isinstance(entry, str):
                icon_names.add(entry)
    for name in sorted(icon_names):
        path = require_file(icons / name, "icon")
        if name in ICONS:
            edge = ICONS[name]
            width, height = png_size(path)
            if (width, height) != (edge, edge):
                raise StageError(
                    "%s is %dx%d, expected %dx%d" % (path, width, height, edge, edge)
                )
        else:
            png_size(path)

    validate_foxium(pictures, info_data)
    launch = pictures / "launch"
    for name, (points_width, points_height, scale) in LAUNCH.items():
        path = require_file(launch / name, "launch image")
        width, height = png_size(path)
        expected = (points_width * scale, points_height * scale)
        if (width, height) != expected:
            raise StageError(
                "%s is %dx%d, expected %dx%d"
                % (path, width, height, expected[0], expected[1])
            )
    for entry in info_data.get("UILaunchImages", []):
        if not isinstance(entry, dict):
            continue
        name = entry.get("UILaunchImageName")
        if not isinstance(name, str) or not name:
            raise StageError("%s: a UILaunchImages entry has no name" % info)
        if not any(launch.glob(name + "@*.png")):
            raise StageError("%s: UILaunchImages names %s, but no such png exists" % (info, name))

    glyphs = pictures / "glyphs"
    sources = sorted((engine.root / "art" / "glyphs").glob("*.svg"))
    if not sources:
        raise StageError("art/glyphs has no svg sources")
    for source in sources:
        stem = "glyph-%s" % source.stem
        for suffix, edge in (("", 24), ("@2x", 48), ("@3x", 72)):
            path = require_file(
                glyphs / ("%s%s.png" % (stem, suffix)), "glyph"
            )
            width, height = png_size(path)
            if (width, height) != (edge, edge):
                raise StageError(
                    "%s is %dx%d, expected %dx%d"
                    % (path, width, height, edge, edge)
                )

    if slice_name not in ("armv7", "arm64"):
        raise StageError("slice must be armv7 or arm64")
    if out.name != "Yoko.app":
        raise StageError("%s must end in Yoko.app" % out)


def copy_resources(engine, bundle, pictures, info, slice_name):
    storyboard = engine.root / "app" / "LaunchScreen.storyboardc"
    if read_plist(info).get("UILaunchStoryboardName") != storyboard.stem:
        raise StageError("UILaunchStoryboardName must match %s" % storyboard.name)
    for name in ("Info.plist", "UIViewController-launch-controller.nib",
                 "launch-controller-view-launch-view.nib"):
        path = require_file(storyboard / name, "launch storyboard")
        if not path.stat().st_size:
            raise StageError("empty launch storyboard file: %s" % path)
    shutil.copytree(storyboard, bundle / storyboard.name)
    if slice_name == "arm64":
        metadata = read_plist(info)
        # The arm64 bundle uses the compiled launch storyboard for modern
        # full-screen devices. Keep legacy launch images only in the armv7
        # bundle, where they preserve iOS 5-7 compatibility. On iPhone X and
        # later, the old launch-image table can force legacy letterboxing
        # instead of allowing the safe-area-aware storyboard to take effect.
        metadata["MinimumOSVersion"] = "8.0"
        metadata.pop("UILaunchImages", None)
        (bundle / "Info.plist").write_bytes(plistlib.dumps(metadata))
    else:
        shutil.copy2(info, bundle / "Info.plist")
    for name in ("JetBrainsMono-Regular.ttf", "LICENSE-JetBrainsMono.txt"):
        shutil.copy2(require_file(engine.root / "app" / name, "log font"), bundle / name)
    emoji = engine.root / "app/fonts/AppleColorEmoji.ttf"
    if emoji.exists():
        notice = require_file(engine.root / "app/NOTICE-Emoji.txt", "emoji notice")
        shutil.copy2(emoji, bundle / emoji.name)
        shutil.copy2(notice, bundle / notice.name)
    for language in LANGUAGES:
        target = bundle / ("%s.lproj" % language)
        target.mkdir(parents=True, exist_ok=True)
        for name in STRINGS:
            source = (
                engine.root
                / "app"
                / "l10n"
                / ("%s.lproj" % language)
                / name
            )
            # ios 6 can return the english key for a non-ascii strings table without a byte order mark
            text = source.read_text(encoding="utf-8-sig")
            (target / name).write_bytes(b"\xff\xfe" + text.encode("utf-16-le"))

    for stem, width, height in (("home-logo", 288, 97), ("about-sticker", 144, 144), ("launch-name", 88, 30)):
        for scale, suffix in enumerate(("", "@2x", "@3x"), 1):
            name = stem + suffix + ".png"
            path = require_file(engine.root / "art" / "branding" / name, "branding")
            if png_size(path) != (width * scale, height * scale):
                raise StageError("%s must be %dx%d" % (path, width * scale, height * scale))
            shutil.copy2(path, bundle / name)

    for name in ("google", "yandex", "duckduckgo", "bing", "github", "telegram"):
        path = require_file(engine.root / "art/branding" / ("logo-%s.png" % name), "provider logo")
        edge = 128 if name in ("github", "telegram") else 96
        if png_size(path) != (edge, edge):
            raise StageError("%s must be %dx%d" % (path, edge, edge))
        shutil.copy2(path, bundle / path.name)

    wordmark = require_file(engine.root / "art/branding/classic-wordmark.png", "classic wordmark")
    if png_size(wordmark) != (600, 217):
        raise StageError("wrong classic wordmark size: %s" % wordmark)
    shutil.copy2(wordmark, bundle / wordmark.name)

    providers = {"google": (447, 447), "yandex": (256, 256), "duckduckgo": (447, 447), "bing": (599, 512)}
    for provider, size in providers.items():
        path = require_file(engine.root / "art/branding" / ("classic-%s.png" % provider), "classic logo")
        if png_size(path) != size:
            raise StageError("wrong classic logo size: %s" % path)
        shutil.copy2(path, bundle / path.name)
        for suffix, edge in (("", 24), ("@2x", 48)):
            name = provider + suffix + ".png"
            path = require_file(engine.root / "art" / "search" / name, "search icon")
            if png_size(path) != (edge, edge):
                raise StageError("%s must be %dx%d" % (path, edge, edge))
            shutil.copy2(path, bundle / name)

    classic = {
        (35, 35): ("back", "forward", "menu", "tabs", "back-dark", "forward-dark",
                   "menu-dark", "tabs-dark", "plus", "reload"),
        (29, 29): ("home", "close"),
        (19, 19): ("star", "star-filled", "share"),
        (32, 32): ("mask", "settings", "search"),
        (32, 34): ("field", "field-dark"),
        (1, 44): ("bar",),
        (1, 33): ("bar-dark",),
    }
    for (width, height), names in classic.items():
        for name in names:
            for scale, suffix in ((1, ""), (2, "@2x")):
                path = require_file(engine.root / "art/classic" / ("classic-%s%s.png" % (name, suffix)), "classic")
                if png_size(path) != (width * scale, height * scale):
                    raise StageError("wrong classic image size: %s" % path)
                shutil.copy2(path, bundle / path.name)

    # iOS 7 caches the primary names, keep a clean copy for switching back
    originals = bundle / "yoko-original-icons"
    originals.mkdir()
    for name in ICONS:
        shutil.copy2(pictures / "icons" / name, originals / name)
        shutil.copy2(pictures / "foxium" / name, bundle / name.replace("Icon", "Foxium", 1))

    for folder, root in (
        (pictures / "icons", bundle),
        (pictures / "launch", bundle),
        (pictures / "glyphs", bundle),
    ):
        for path in sorted(folder.iterdir()):
            if path.is_file():
                shutil.copy2(path, root / path.name)


def sign(engine, executable, entitlements, ldid):
    if ldid is None:
        raise StageError("ldid is missing; set YOKO_LDID")
    command = [
        str(ldid),
        "-Cadhoc",
        "-Icom.sqmrak.yoko",
        # this ldid reads the entitlements only when the path is attached
        "-S%s" % entitlements,
        str(executable),
    ]
    print("yoko: %s" % " ".join(command), flush=True)
    result = subprocess.run(command)
    if result.returncode != 0:
        raise StageError("ldid failed with status %d" % result.returncode)
    result = subprocess.run(
        [str(ldid), "-e", str(executable)], text=True, capture_output=True
    )
    if result.returncode != 0:
        raise StageError("ldid -e failed with status %d" % result.returncode)
    text = result.stdout
    if "dynamic-codesigning" not in text or "application-identifier" not in text:
        raise StageError("%s has no expected entitlements after signing" % executable)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--slice", choices=("armv7", "arm64"), required=True, help="slice to stage"
    )
    parser.add_argument(
        "--engine", help="engine artifact directory for the slice"
    )
    parser.add_argument("--out", help="the Yoko.app path to write")
    parser.add_argument(
        "--pictures", help="the directory holding icons, launch and glyphs"
    )
    parser.add_argument("--info", help="the app Info.plist")
    parser.add_argument("--entitlements", help="the entitlements plist")
    parser.add_argument("--ldid", help="ldid to sign with")
    parser.add_argument(
        "--dry-run", action="store_true", help="validate the inputs and print only"
    )
    args = parser.parse_args()
    engine = common.layout()

    artifact_dir = (
        Path(args.engine).expanduser()
        if args.engine
        else engine.artifacts / args.slice
    )
    out = (
        Path(args.out).expanduser()
        if args.out
        else engine.root / "build" / "bundle" / args.slice / "Yoko.app"
    )
    pictures = (
        Path(args.pictures).expanduser()
        if args.pictures
        else engine.root / "build" / "pictures"
    )
    info = (
        Path(args.info).expanduser()
        if args.info
        else engine.root / "app" / "Info.plist"
    )
    entitlements = (
        Path(args.entitlements).expanduser()
        if args.entitlements
        else engine.root / "app" / "entitlements.plist"
    )
    ldid = Path(args.ldid).expanduser() if args.ldid else engine.ldid

    validate(engine, args.slice, artifact_dir, out, pictures, info, entitlements)
    if args.dry_run:
        print("yoko: would stage %s into %s" % (args.slice, out))
        print("yoko: would sign %s with %s" % (out / "Yoko", entitlements))
        return

    out.parent.mkdir(parents=True, exist_ok=True)
    temporary = Path(
        tempfile.mkdtemp(prefix=".Yoko.app.", dir=out.parent)
    )
    try:
        shutil.copy2(artifact_dir / "Yoko", temporary / "Yoko")
        (temporary / "Yoko").chmod(0o755)
        for name in ("content_shell.pak", "icudtl.dat"):
            shutil.copy2(artifact_dir / name, temporary / name)
            (temporary / name).chmod(0o644)
        snapshot = artifact_dir / "snapshot_blob.bin"
        if snapshot.is_file():
            shutil.copy2(snapshot, temporary / snapshot.name)
            (temporary / snapshot.name).chmod(0o644)
            print("yoko: included snapshot_blob.bin", flush=True)
        copy_resources(engine, temporary, pictures, info, args.slice)
        for folder, _directories, files in os.walk(temporary):
            os.chmod(folder, 0o755)
            for name in files:
                path = Path(folder) / name
                if path.name == "Yoko":
                    path.chmod(0o755)
                else:
                    path.chmod(0o644)
        sign(engine, temporary / "Yoko", entitlements, ldid)
        if out.exists() or out.is_symlink():
            if out.is_dir() and not out.is_symlink():
                shutil.rmtree(out)
            else:
                out.unlink()
        temporary.rename(out)
        temporary = None
    finally:
        if temporary is not None:
            shutil.rmtree(temporary, ignore_errors=True)
    print("yoko: staged %s" % out)


if __name__ == "__main__":
    try:
        main()
    except (StageError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit("yoko: %s" % error) from error
