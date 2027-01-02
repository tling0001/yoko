#!/usr/bin/env python3
"""check the images and languages copied to the app without signing it"""

from pathlib import Path
import plistlib
import shutil
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools" / "engine"))
import stage


class Resources(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.bundle = self.root / "Yoko.app"
        self.bundle.mkdir()
        for folder in ("art/search", "art/branding", "art/classic", "app/l10n", "app/LaunchScreen.storyboardc"):
            shutil.copytree(ROOT / folder, self.root / folder)
        for name in ("JetBrainsMono-Regular.ttf", "LICENSE-JetBrainsMono.txt"):
            shutil.copy2(ROOT / "app" / name, self.root / "app" / name)
        for folder in ("icons", "foxium", "launch", "glyphs"):
            (self.root / folder).mkdir()

        for folder in ("icons", "foxium"):
            for name, edge in stage.ICONS.items():
                header = b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", edge, edge)
                (self.root / folder / name).write_bytes(header + folder.encode())

    def test_address_and_sign_in_resources(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        schemes = [scheme for item in info["CFBundleURLTypes"] for scheme in item["CFBundleURLSchemes"]]
        self.assertEqual(schemes.count("yoko-auth"), 1)
        self.assertIn("JetBrainsMono-Regular.ttf", info["UIAppFonts"])
        for name in ("plus", "history", "refine", "search"):
            self.assertTrue((ROOT / "art/glyphs" / (name + ".svg")).is_file(), name)

    def test_design_selection(self):
        shell = ROOT / "engine/yoko_ios/shell"
        store = (shell / "yk_store.mm").read_text()
        settings = (shell / "yk_settings.mm").read_text()
        self.assertIn('[YKStore classicAvailable] &&', store)
        self.assertIn('if (classic && ![YKStore classicAvailable])', store)
        self.assertIn("id saved = [defaults objectForKey:key];", store)
        self.assertIn('setInteger:value forKey:classic ? @"YKClassicTheme" : @"YKTheme"', store)
        self.assertIn('YKIcon(@"lock"', settings)
        self.assertIn('choices = store.isClassic', settings)
        self.assertIn('@[YKText(@"Light"), YKText(@"Dark")]', settings)
        self.assertIn('YKChangeAppearance(self.view, origin', settings)
        self.assertIn('if (YKReducedMotion() || !host.window', settings)

    def test_classic_art(self):
        self.stage("arm64")
        for path in (ROOT / "art/classic").glob("*.png"):
            self.assertEqual((self.bundle / path.name).read_bytes(), path.read_bytes())

    def test_missing_classic_art(self):
        (self.root / "art/classic/classic-field-dark@2x.png").unlink()
        with self.assertRaisesRegex(stage.StageError, "classic-field-dark"):
            self.stage()

    def test_alternate_icons(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        stage.validate_foxium(self.root, info)
        self.stage()
        for name in stage.ICONS:
            alt = name.replace("Icon", "Foxium", 1)
            self.assertEqual((self.bundle / alt).read_bytes(), (self.root / "foxium" / name).read_bytes())
            self.assertEqual((self.bundle / "yoko-original-icons" / name).read_bytes(),
                             (self.bundle / name).read_bytes())
        (self.root / "foxium/Icon.png").unlink()
        with self.assertRaises(stage.StageError):
            stage.validate_foxium(self.root, info)

    def stage(self, arch="armv7"):
        stage.copy_resources(
            SimpleNamespace(root=self.root), self.bundle, self.root, ROOT / "app/Info.plist", arch
        )

    def test_arm64_floor(self):
        self.stage("arm64")
        self.assertEqual(stage.read_plist(self.bundle / "Info.plist")["MinimumOSVersion"], "8.0")
        self.assertNotIn("UILaunchImages", stage.read_plist(self.bundle / "Info.plist"))

    def test_armv7_floor(self):
        self.stage()
        self.assertEqual(stage.read_plist(self.bundle / "Info.plist")["MinimumOSVersion"], "5.0")

    def test_modern_iphone_launch_images(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertEqual(info["MinimumOSVersion"], "5.0")
        launch_images = {
            item["UILaunchImageName"]: (
                item["UILaunchImageMinimumOSVersion"],
                item["UILaunchImageSize"],
            )
            for item in info["UILaunchImages"]
        }
        expected = {
            "Default-812h": ("11.0", "{375, 812}", [("Default-812h@3x.png", 3)]),
            "Default-896h": (
                "12.0",
                "{414, 896}",
                [("Default-896h@2x.png", 2), ("Default-896h@3x.png", 3)],
            ),
            "Default-844h": ("14.0", "{390, 844}", [("Default-844h@3x.png", 3)]),
            "Default-926h": ("14.0", "{428, 926}", [("Default-926h@3x.png", 3)]),
        }
        config = (ROOT / "meow.toml").read_text()
        for name, (minimum, size, assets) in expected.items():
            self.assertEqual(launch_images[name], (minimum, size))
            width, height = (int(part) for part in size.strip("{}").split(","))
            for asset, scale in assets:
                dimensions = (width, height, scale)
                self.assertEqual(stage.LAUNCH[asset], dimensions)
                self.assertIn(
                    'name = "%s", width = %d, height = %d, scale = %d'
                    % (asset, width, height, scale),
                    config,
                )

    def test_armv7_imports(self):
        with self.assertRaisesRegex(stage.StageError, "MTLCreateSystemDefaultDevice"):
            stage.check_armv7_imports(
                "(undefined) weak external _MTLCreateSystemDefaultDevice (from Metal)"
            )
        for name in ("_AVAudioSessionOrientationBottom", "_OBJC_CLASS_$_CAMetalLayer",
                     "___emutls_get_address", "___atomic_store"):
            symbol = "(undefined) external %s (dynamically looked up)" % name
            with self.assertRaisesRegex(stage.StageError, "unresolved armv7 imports"):
                stage.check_armv7_imports(symbol)
            stage.check_armv7_imports(symbol.replace(" external", " weak external"))

    def test_transfer_function_imports(self):
        for prefix in ("_kCVImageBuffer", "_kCMFormatDescription"):
            name = prefix + "TransferFunction_SMPTE_ST_428_1"
            with self.assertRaisesRegex(stage.StageError, name):
                stage.check_armv7_imports("(undefined) weak external %s (dynamically looked up)" % name)
        stage.check_armv7_imports(
            "(undefined) weak external _kCVImageBufferTransferFunction_ITU_R_709_2 (from CoreVideo)"
        )

    def test_download_actions(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertIn("filza", info["LSApplicationQueriesSchemes"])
        source = (ROOT / "engine/yoko_ios/shell/yk_downloads.mm").read_text()
        popup = source.split("@implementation YKDownloadPopup", 1)[1].split("@end", 1)[0]
        self.assertIn("name:YKDownloadsChanged object:downloads", popup)
        self.assertIn("itemForKey:_key", popup)
        self.assertIn("[self updateMessage:DownloadDetail(item)]", popup)
        self.assertIn("[self cancel]", popup)
        self.assertIn("preview:!package", source)
        self.assertIn("presentOpenInMenuFromRect:", source)

    def test_transfer_controls(self):
        source = (ROOT / "engine/yoko_ios/shell/yk_downloads.mm").read_text()
        start = source.split("bool TakeStartNotice", 1)[1].split("}", 1)[0]
        self.assertIn("Item::IN_PROGRESS", start)
        self.assertIn("!item->GetTargetFilePath().empty()", start)
        self.assertIn("!item->GetFullPath().empty()", start)
        self.assertIn("announced_.insert(item).second", start)
        self.assertEqual(source.count("announced_.erase(item)"), 2)
        self.assertIn('YKText(@"Download started")', source)
        self.assertIn("itemForKey:button.key", source)
        self.assertIn("item->PercentComplete()", source)
        self.assertIn("cell.transfer.key = nil", source)
        self.assertIn("[self updateButton:cell key:key item:item]", source)

    def test_incremental_updates(self):
        shell = ROOT / "engine/yoko_ios/shell"
        downloads = (shell / "yk_downloads.mm").read_text()
        progress = downloads.split("- (void)changed:(Item *)item {", 1)[1].split("\n}", 1)[0]
        self.assertIn("_line.frame = frame", progress)
        self.assertNotIn("setNeedsLayout", progress)
        update = downloads.split("- (BOOL)updateActiveRow:", 1)[1].split("\n}", 1)[0]
        self.assertIn("replaceObjectAtIndex:", update)
        self.assertIn("cell.detailTextLabel.text = detail", update)
        self.assertNotIn("reloadData", update)
        browser = (shell / "yk_browser_controller.mm").read_text()
        refresh = browser.split("- (BOOL)refreshTab:(YKTab *)tab {", 1)[1].split("\n}", 1)[0]
        for field in ("busy", "https", "back", "forward"):
            self.assertIn("state." + field + " =", refresh)
        self.assertIn("tab.navigation == state && tab.fullscreen == fullscreen", refresh)
        self.assertIn("bool operator==(const YKNavigation &) const = default;", browser)
        self.assertIn("if (![self refreshTab:tab])", browser)

    def test_rootless_container(self):
        app = ROOT / "app"
        ipa = plistlib.loads((app / "entitlements.plist").read_bytes())
        deb = plistlib.loads((app / "entitlements-deb.plist").read_bytes())
        key = "com.apple.private.security.container-required"
        self.assertNotIn(key, ipa)
        self.assertIs(deb.pop(key), True)
        self.assertEqual(deb, ipa)

    def test_bundle(self):
        self.stage()
        for image in (ROOT / "art").glob("*/*.png"):
            self.assertEqual(image.read_bytes(), (self.bundle / image.name).read_bytes())
        for table in (ROOT / "app/l10n").glob("*/*.strings"):
            target = self.bundle / table.parent.name / table.name
            self.assertEqual(target.read_bytes()[:2], b"\xff\xfe")
            self.assertEqual(table.read_text(encoding="utf-8-sig"), target.read_text(encoding="utf-16"))

        storyboard = Path("LaunchScreen.storyboardc")
        for item in (ROOT / "app" / storyboard).iterdir():
            self.assertEqual(item.read_bytes(), (self.bundle / storyboard / item.name).read_bytes())

    def test_provider_logos(self):
        self.stage()
        for provider in ("google", "yandex", "duckduckgo", "bing", "github", "telegram"):
            name = "logo-%s.png" % provider
            self.assertEqual((self.bundle / name).read_bytes(), (ROOT / "art/branding" / name).read_bytes())

        for provider in ("google", "yandex", "duckduckgo", "bing"):
            name = "classic-%s.png" % provider
            self.assertEqual((self.bundle / name).read_bytes(), (ROOT / "art/branding" / name).read_bytes())

    def test_classic_home_surfaces(self):
        shell = ROOT / "engine/yoko_ios/shell"
        theme = (shell / "yk_theme.mm").read_text()
        browser = (shell / "yk_browser_controller.mm").read_text()
        self.assertIn("_addKey.image = theme.addSiteKey;", browser)
        self.assertIn("shape == YKGlossAddSite ? 60 : 44", theme)
        self.assertIn("self.backgroundColor = theme.pageBackground;", browser)
        self.assertIn("field.background = _searchField;", theme)
        self.assertIn("[button setBackgroundImage:_searchField forState:UIControlStateNormal]", theme)
        self.assertIn("styleSearchButton:_compactSearch", browser)
        self.assertIn("styleSearchButton:_search", browser)

    def test_classic_search_contrast(self):
        shell = ROOT / "engine/yoko_ios/shell"
        theme = (shell / "yk_theme.mm").read_text()
        search = theme.split("- (void)styleSearchField:", 1)[1].split("- (void)styleField:", 1)[0]
        self.assertIn("field.textColor = _dark ? [UIColor whiteColor] : _text;", search)
        self.assertIn("field.keyboardAppearance = _dark ? UIKeyboardAppearanceAlert : UIKeyboardAppearanceDefault;", search)
        self.assertIn("button.adjustsImageWhenHighlighted = NO;", search)
        self.assertIn("UIColor *titleColor = _classic ? _text : _secondaryText;", search)
        self.assertNotIn('YKClassicIcon(@"search", [UIColor whiteColor], YES)', (shell / "yk_settings.mm").read_text())

    def test_classic_address_bar(self):
        shell = ROOT / "engine/yoko_ios/shell"
        theme = (shell / "yk_theme.mm").read_text()
        browser = (shell / "yk_browser_controller.mm").read_text()
        icons = (shell / "yk_icons.mm").read_text()
        self.assertIn("dark ? YKDarkSearchWell() : theme->_field", theme)
        self.assertIn('[name isEqualToString:@"plus"] || [name isEqualToString:@"close"]', icons)
        self.assertIn('icon:@"plus" color:fieldInk', browser)
        self.assertIn('icon:@"close" color:_theme.isClassic ? fieldInk', browser)
        self.assertIn("_newTabButton.imageView.transform = CGAffineTransformMakeScale(plusScale, plusScale)", browser)

    def test_classic_wordmark(self):
        self.stage("armv7")
        name = "classic-wordmark.png"
        self.assertEqual((self.bundle / name).read_bytes(), (ROOT / "art/branding" / name).read_bytes())

    def test_missing_classic_wordmark(self):
        name = "classic-wordmark.png"
        (self.root / "art/branding" / name).unlink()
        with self.assertRaisesRegex(stage.StageError, "classic-wordmark"):
            self.stage("armv7")

    def test_missing_classic_logo(self):
        (self.root / "art/branding/classic-bing.png").unlink()
        with self.assertRaisesRegex(stage.StageError, "classic-bing"):
            self.stage()

    def test_log_font(self):
        self.stage()
        info = plistlib.loads((self.bundle / "Info.plist").read_bytes())
        self.assertIn("JetBrainsMono-Regular.ttf", info["UIAppFonts"])
        for name in ("JetBrainsMono-Regular.ttf", "LICENSE-JetBrainsMono.txt"):
            self.assertEqual((self.bundle / name).read_bytes(), (ROOT / "app" / name).read_bytes())

    def test_local_emoji(self):
        app = self.root / "app"
        (app / "fonts").mkdir()
        font = app / "fonts/AppleColorEmoji.ttf"
        font.write_bytes(b"local font")
        with self.assertRaisesRegex(stage.StageError, "emoji notice"):
            self.stage()
        shutil.rmtree(self.bundle)
        notice = app / "NOTICE-Emoji.txt"
        shutil.copyfile(ROOT / "app" / notice.name, notice)
        self.stage()
        for source in (font, notice):
            self.assertEqual(source.read_bytes(), (self.bundle / source.name).read_bytes())

    def test_launch_branding(self):
        self.stage()
        storyboard = self.bundle / "LaunchScreen.storyboardc/launch-controller-view-launch-view.nib"
        data = storyboard.read_bytes()
        for value in (255, 170, 25):
            self.assertIn(struct.pack("<f", value / 255), data)
        self.assertIn(b"1.000000 0.666667 0.098039", data)
        launch = (ROOT / "meow.toml").read_text().split("[launch.app]", 1)[1].split("images =", 1)[0]
        self.assertIn('background = "#ffaa19"', launch)
        source = (ROOT / "engine/yoko_ios/shell/yk_browser_controller.mm").read_text()
        splash = source.split("@implementation YKLaunchView", 1)[1].split("@end", 1)[0]
        self.assertIn('@"Yoko"', splash)
        self.assertIn('@"launch-name"', splash)
        for suffix in ("", "@2x", "@3x"):
            name = "launch-name" + suffix + ".png"
            self.assertEqual((self.bundle / name).read_bytes(), (ROOT / "art/branding" / name).read_bytes())
        self.assertNotIn('@"home-logo"', splash)

    def test_status_bar_follows_browser_theme(self):
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        self.assertTrue(info["UIViewControllerBasedStatusBarAppearance"])
        source = (ROOT / "engine/yoko_ios/shell/yk_browser_controller.mm").read_text()
        style = source.split("- (UIStatusBarStyle)preferredStatusBarStyle {", 1)[1].split("\n}", 1)[0]
        self.assertRegex(style, r"if \(_theme\.isDark\)\s+return UIStatusBarStyleLightContent;")
        self.assertRegex(style, r"if \(@available\(iOS 13, \*\)\)\s+return UIStatusBarStyleDarkContent;")
        self.assertTrue(style.rstrip().endswith("return UIStatusBarStyleDefault;"))

        screens = (ROOT / "engine/yoko_ios/shell/yk_ui_internal.mm").read_text()
        self.assertIn("childViewControllerForStatusBarStyle", screens)
        self.assertIn("return [self.browser preferredStatusBarStyle]", screens)

    def test_home_navigation(self):
        source = (ROOT / "engine/yoko_ios/shell/yk_browser_controller.mm").read_text()
        self.assertIn("tab.fromNtp && _theme.isDark", source)
        self.assertIn("DidFirstVisuallyNonEmptyPaint() override { RevealPage(); }", source)
        self.assertRegex(source, r"DidStopLoading\(\) override \{[^}]*RevealPage\(\)")
        self.assertRegex(source, r"!\[_addressField becomeFirstResponder\]\)\s+\[self endAddressEditing\]")

    def test_address_keyboard(self):
        source = (ROOT / "engine/yoko_ios/shell/yk_browser_controller.mm").read_text()
        self.assertIn("? UIKeyboardTypeWebSearch : UIKeyboardTypeDefault;", source)
        self.assertNotIn("_addressField.keyboardType = UIKeyboardTypeURL;", source)
        layout = source.split("- (void)layoutInterface {", 1)[1].split("\n}", 1)[0]
        self.assertNotIn("bringSubviewToFront:", layout)
        self.assertIn("if (resize)\n            [self updateStrip];", layout)
        self.assertIn("_addressField.rightView = _cancelButton;", source)
        self.assertIn("_addressField.rightViewMode = UITextFieldViewModeWhileEditing;", source)
        self.assertIn('IconButton(@"close", _theme.secondaryText, self, @selector(cancelAddress))', source)

    def test_landscape_settings(self):
        shell = ROOT / "engine/yoko_ios/shell"
        screens = (shell / "yk_ui_internal.mm").read_text()
        browser = (shell / "yk_browser_controller.mm").read_text()
        info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
        for side in ("Left", "Right"):
            self.assertIn("UIInterfaceOrientationLandscape" + side,
                          info["UISupportedInterfaceOrientations~ipad"])
        self.assertIn("[self.topViewController shouldAutorotateToInterfaceOrientation:", screens)
        self.assertIn("[self.browser shouldAutorotateToInterfaceOrientation:", screens)
        self.assertIn("return [self.browser supportedInterfaceOrientations]", screens)
        self.assertIn("return [self.topViewController supportedInterfaceOrientations]", screens)
        self.assertIn("disablesAutomaticKeyboardDismissal", screens)
        for source, method in ((screens, "dismissViewControllerAnimated:"),
                               (browser, "presentViewController:controller animated:")):
            sheet = source.split("== UIModalPresentationFormSheet) {", 1)[1].split("}", 1)[0]
            self.assertIn(method + "!YKReducedMotion()", sheet)
            self.assertIn("return;", sheet)
            self.assertNotIn("YKSettingsTransition", sheet)

    def test_settings_table(self):
        shell = ROOT / "engine/yoko_ios/shell"
        settings = (shell / "yk_settings.mm").read_text()
        screens = (shell / "yk_ui_internal.mm").read_text()
        self.assertIn("cell.backgroundView.backgroundColor = theme.surface;", settings)
        self.assertIn("cell.badge.backgroundColor = theme.surfaceHigh;", settings)
        self.assertNotIn("cell.textLabel", settings)
        self.assertNotIn("self.view.userInteractionEnabled = NO;", screens)
        self.assertIn("touchesShouldCancelInContentView:", screens)
        self.assertIn("self.tableView.canCancelContentTouches = YES;", settings)

    def test_missing_launch_view(self):
        (self.root / "app/LaunchScreen.storyboardc/launch-controller-view-launch-view.nib").unlink()
        with self.assertRaisesRegex(stage.StageError, "launch storyboard"):
            self.stage()

    def test_empty_launch_view(self):
        (self.root / "app/LaunchScreen.storyboardc/launch-controller-view-launch-view.nib").write_bytes(b"")
        with self.assertRaisesRegex(stage.StageError, "empty launch storyboard"):
            self.stage()

    def test_missing_image(self):
        (self.root / "art/search/google.png").unlink()
        with self.assertRaisesRegex(stage.StageError, "google.png"):
            self.stage()

    def test_wrong_sticker_scale(self):
        folder = self.root / "art/branding"
        shutil.copyfile(folder / "about-sticker.png", folder / "about-sticker@3x.png")
        with self.assertRaisesRegex(stage.StageError, "432x432"):
            self.stage()

    def test_wrong_scale(self):
        folder = self.root / "art/search"
        shutil.copyfile(folder / "bing.png", folder / "bing@2x.png")
        with self.assertRaisesRegex(stage.StageError, "48x48"):
            self.stage()


if __name__ == "__main__":
    unittest.main()
