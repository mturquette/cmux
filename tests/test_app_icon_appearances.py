#!/usr/bin/env python3
"""Asserts cmux's app icons carry light, dark and tinted appearances.

macOS shows the dark or tinted version of an app's icon in Cmd-Tab, Finder and
Spotlight only when the bundle's compiled icon has those renditions. Until now
cmux shipped light-only icons: the asset compiler drops the dark variants an
`.appiconset` declares for macOS, and the Debug icon declared none.

Checks, for the release icon `AppIcon` and the Debug icon `AppIcon-Debug`:
- the Icon Composer file `<name>.icon` compiles with actool into an asset catalog
  whose `<name>` renditions include the light (`NSAppearanceNameAqua`), dark
  (`NSAppearanceNameDarkAqua`) and tinted (`ISAppearanceTintable`) appearances;
- the Release and Debug configurations name those icons;
- with `--app <bundle>`, the built bundle's Info.plist names the icon in
  `CFBundleIconName` and its Assets.car carries all three appearances.

Run from the repository root. Needs Xcode (actool, assetutil).
"""
from __future__ import annotations

import argparse
import json
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path

APPEARANCES = {
    "light": "NSAppearanceNameAqua",
    "dark": "NSAppearanceNameDarkAqua",
    "tinted": "ISAppearanceTintable",
}
ICONS = {"Release": "AppIcon", "Debug": "AppIcon-Debug"}


def run(args: list[str], timeout: float = 300) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout)


def appearances_for(car: Path, name: str) -> set[str]:
    proc = run(["xcrun", "assetutil", "--info", str(car)])
    if proc.returncode != 0:
        raise RuntimeError(f"assetutil failed on {car}: {proc.stderr.strip()}")
    entries = json.loads(proc.stdout)
    found: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        entry_name = str(entry.get("Name", ""))
        if entry_name == name or entry_name.startswith(name + "/") or entry_name.startswith(name + "_"):
            appearance = entry.get("Appearance")
            if appearance:
                found.add(str(appearance))
    return found


def missing(found: set[str]) -> list[str]:
    return [label for label, value in APPEARANCES.items() if value not in found]


def check_compiled_icon(repo: Path, name: str) -> list[str]:
    icon = repo / f"{name}.icon"
    if not icon.is_dir():
        return [f"{icon.name} does not exist"]
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)
        proc = run([
            "xcrun", "actool", str(icon),
            "--compile", str(out),
            "--platform", "macosx",
            "--minimum-deployment-target", "14.0",
            "--app-icon", name,
            "--output-partial-info-plist", str(out / "partial.plist"),
            "--output-format", "human-readable-text",
        ])
        car = out / "Assets.car"
        if proc.returncode != 0 or not car.exists():
            return [f"actool could not compile {icon.name}: {proc.stdout.strip()} {proc.stderr.strip()}"]
        gaps = missing(appearances_for(car, name))
        return [f"{icon.name} compiles without the {', '.join(gaps)} appearance"] if gaps else []


def check_build_settings(repo: Path) -> list[str]:
    problems = []
    for configuration, name in ICONS.items():
        proc = run([
            "xcodebuild", "-project", str(repo / "cmux.xcodeproj"), "-scheme", "cmux",
            "-configuration", configuration, "-showBuildSettings",
        ])
        settings = {}
        for line in proc.stdout.splitlines():
            key, sep, value = line.strip().partition(" = ")
            if sep:
                settings[key] = value
        actual = settings.get("ASSETCATALOG_COMPILER_APPICON_NAME")
        if actual != name:
            problems.append(f"{configuration} uses app icon {actual!r}, expected {name!r}")
    pbxproj = (repo / "cmux.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
    for name in ICONS.values():
        reference = f"/* {name}.icon */ = {{isa = PBXFileReference; lastKnownFileType = folder.iconcomposer.icon;"
        if reference not in pbxproj:
            problems.append(f"{name}.icon is not referenced as an Icon Composer file")
        if f"/* {name}.icon in Resources */" not in pbxproj:
            problems.append(f"{name}.icon is not in the app's Resources build phase")
    return problems


def check_bundle(app: Path) -> list[str]:
    info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
    name = info.get("CFBundleIconName")
    if name not in ICONS.values():
        return [f"{app.name} names icon {name!r} in CFBundleIconName"]
    car = app / "Contents" / "Resources" / "Assets.car"
    gaps = missing(appearances_for(car, name))
    return [f"{app.name}'s {name} has no {', '.join(gaps)} appearance"] if gaps else []


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, help="a built cmux app bundle to check")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parent.parent

    problems: list[str] = []
    for name in ICONS.values():
        problems += check_compiled_icon(repo, name)
    problems += check_build_settings(repo)
    if args.app:
        problems += check_bundle(args.app)

    for problem in problems:
        print(f"FAIL: {problem}")
    if problems:
        return 1
    print("PASS: AppIcon and AppIcon-Debug carry light, dark and tinted appearances")
    return 0


if __name__ == "__main__":
    sys.exit(main())
