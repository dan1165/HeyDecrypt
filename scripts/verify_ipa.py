#!/usr/bin/env python3
"""Structural verification for the unsigned HeyDecrypt IPA.

Usage: python3 scripts/verify_ipa.py [path-to.ipa]
"""
from __future__ import annotations

import plistlib
import re
import struct
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
def default_ipa() -> Path | None:
    candidates = sorted((ROOT / "dist").glob("HeyDecrypt-*-unsigned.ipa"))
    return candidates[-1] if candidates else None


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    if len(sys.argv) > 1:
        ipa = Path(sys.argv[1])
    else:
        ipa = default_ipa()
        if ipa is None:
            fail("no dist/HeyDecrypt-<version>-unsigned.ipa found")
    if not ipa.is_file():
        fail(f"{ipa} does not exist")

    with zipfile.ZipFile(ipa) as zf:
        bad = zf.testzip()
        if bad is not None:
            fail(f"corrupt zip entry: {bad}")

        names = set(zf.namelist())
        app = "Payload/HeyDecrypt.app/"
        widget = app + "PlugIns/HeyDecryptWidget.appex/"
        share = app + "PlugIns/HeyDecryptShare.appex/"
        required = [
            app + "HeyDecrypt",
            app + "Info.plist",
            app + "AppIcon.png",
            widget + "HeyDecryptWidget",
            widget + "Info.plist",
            share + "HeyDecryptShare",
            share + "Info.plist",
        ]
        for item in required:
            if item not in names:
                fail(f"missing {item}")

        for name in names:
            parts = name.split("/")
            if "SC_Info" in parts:
                fail(f"SC_Info must not be shipped: {name}")
            if name.endswith("iTunesMetadata.plist"):
                fail(f"iTunesMetadata.plist must not be shipped: {name}")
            if name.endswith(".DS_Store"):
                fail(f"build artefact found in IPA: {name}")

        info = plistlib.loads(zf.read(app + "Info.plist"))
        if info.get("NSSupportsLiveActivities") is not True:
            fail("NSSupportsLiveActivities must be enabled")
        widget_info = plistlib.loads(zf.read(widget + "Info.plist"))
        ext = widget_info.get("NSExtension", {})
        if ext.get("NSExtensionPointIdentifier") != "com.apple.widgetkit-extension":
            fail("widget extension point identifier is missing")
        if widget_info.get("CFBundleShortVersionString") != info.get("CFBundleShortVersionString"):
            fail("widget version does not match app version")
        share_info = plistlib.loads(zf.read(share + "Info.plist"))
        share_ext = share_info.get("NSExtension", {})
        if share_ext.get("NSExtensionPointIdentifier") != "com.apple.share-services":
            fail("share extension point identifier is missing")
        if share_info.get("CFBundleShortVersionString") != info.get("CFBundleShortVersionString"):
            fail("share extension version does not match app version")
        checks = {
            "CFBundleIdentifier": "com.dan1165.heydecrypt",
            "CFBundleExecutable": "HeyDecrypt",
            "CFBundleDisplayName": "HeyDecrypt",
            "CFBundleIconFile": "AppIcon",
            "MinimumOSVersion": "16.0",
            "UIFileSharingEnabled": True,
            "LSSupportsOpeningDocumentsInPlace": True,
        }
        for key, expected in checks.items():
            if info.get(key) != expected:
                fail(f"Info.plist {key} = {info.get(key)!r}, expected {expected!r}")

        version = info.get("CFBundleShortVersionString", "")
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", str(version)):
            fail(f"CFBundleShortVersionString is not semantic versioning: {version!r}")
        build = str(info.get("CFBundleVersion", ""))
        if not re.fullmatch(r"[1-9][0-9]*", build):
            fail(f"CFBundleVersion must be a positive integer: {build!r}")

        icon = zf.read(app + "AppIcon.png")
        if icon[:8] != b"\x89PNG\r\n\x1a\n":
            fail("AppIcon.png is not a PNG")
        width, height = struct.unpack(">II", icon[16:24])
        if (width, height) != (1024, 1024):
            fail(f"AppIcon.png must be 1024x1024, got {width}x{height}")

        binary = zf.getinfo(app + "HeyDecrypt")
        if binary.file_size < 5_000_000:
            fail(f"main executable looks too small ({binary.file_size} bytes)")

        print(f"OK: {ipa}")
        print(f"    {len(names)} entries, main executable {binary.file_size:,} bytes, icon {width}x{height}")
        print(f"    bundle {info['CFBundleIdentifier']} {version} ({build}), min iOS {info['MinimumOSVersion']}")


if __name__ == "__main__":
    main()
