#!/usr/bin/env python3
"""Writes THIRD-PARTY-NOTICES.txt: the licence of everything a Windows or Linux package carries (#513).

The packages' own licences are read from their checkouts, at the revision built. A package the
application's Package.resolved names must be said here to be in the program or not: a new dependency
stops the packaging until someone has looked at its licence.

Written in the current folder. Usage: third-party-notices.py <windows|linux>
"""

import json
import pathlib
import sys

REPOSITORY = pathlib.Path(__file__).resolve().parent.parent
RESOLVED = REPOSITORY / "App/VibeManagerWindows/Package.resolved"
CHECKOUTS = REPOSITORY / "App/VibeManagerWindows/.build/checkouts"
OUTPUT = "THIRD-PARTY-NOTICES.txt"
LICENSES = REPOSITORY / "Scripts/licenses"

# In the program, on both systems.
SHIPPED = {
    "libjpegturbo",
    "libpng",
    "libwebp",
    "swift-asn1",
    "swift-cmark",
    "swift-collections",
    "swift-cross-ui",
    "swift-crypto",
    "swift-image-formats",
    "swift-issue-reporting",
    "swift-log",
    "swift-markdown",
    "swift-mutex",
    "swift-observation-polyfill",
    "swift-subprocess",
    "swift-system",
    "swiftterm",
    "xctest-dynamic-overlay",
    "zlib",
}
SHIPPED_ON = {"windows": SHIPPED | {"swift-winui"}, "linux": SHIPPED}
# Resolved, but of no part in it: Android's backend, the macros' compiler, a command-line tool.
LEFT_OUT = {
    "androidkit",
    "swift-android-native",
    "swift-argument-parser",
    "swift-java",
    "swift-java-jni-core",
    "swift-macro-toolkit",
    "swift-syntax",
    "swiftjavalang",
    "swiftkotlin",
}

# What comes from elsewhere than a Swift package: a name, a word on it, its licence's text.
COMMON = [
    ("whisper.cpp", "", REPOSITORY / "Packages/VibeManagerKit/Sources/CWhisper/vendor/LICENSE"),
    ("Swift runtime, Foundation and libdispatch", "https://www.swift.org", LICENSES / "swift.txt"),
    ("ICU, in Foundation", "https://icu.unicode.org", LICENSES / "icu.txt"),
]
OTHERS = {
    "windows": COMMON
    + [
        ("curl, in Foundation", "https://curl.se", LICENSES / "curl.txt"),
        ("libxml2, in Foundation", "https://gitlab.gnome.org/GNOME/libxml2", LICENSES / "libxml2.txt"),
        ("zlib, in Foundation", "https://zlib.net", LICENSES / "zlib.txt"),
        ("Brotli, in Foundation", "https://github.com/google/brotli", LICENSES / "brotli.txt"),
        ("WinSparkle 0.9.4", "https://winsparkle.org", LICENSES / "winsparkle.txt"),
        ("wxWidgets, in WinSparkle", "https://www.wxwidgets.org", LICENSES / "wxwidgets.txt"),
        ("Expat, in WinSparkle", "https://libexpat.github.io", LICENSES / "expat.txt"),
        ("OpenSSL, in WinSparkle", "https://www.openssl.org", LICENSES / "openssl.txt"),
        ("ed25519, in WinSparkle", "https://github.com/orlp/ed25519", LICENSES / "ed25519.txt"),
        (
            "Microsoft Visual C++ runtime, and the Windows App Runtime's bootstrapper"
            " (Microsoft.WindowsAppRuntime.Bootstrap.dll)",
            "Redistributed unmodified, as Microsoft's licence terms for Visual Studio and the Windows App"
            " SDK allow. They remain Microsoft's, under those terms. The Windows App Runtime and"
            " Microsoft Edge WebView2 are not in this package: the installer downloads them from"
            " Microsoft when they are missing.",
            None,
        ),
    ],
    "linux": COMMON
    + [
        (
            "AppImage runtime (the AppImage only)",
            "https://github.com/AppImage/type2-runtime, release 20251108: its sources and what builds"
            " it, libfuse included.",
            LICENSES / "appimage-runtime.txt",
        ),
        ("libfuse, in the AppImage runtime", "https://github.com/libfuse/libfuse", LICENSES / "libfuse.txt"),
        ("squashfuse, in the AppImage runtime", "https://github.com/vasi/squashfuse", LICENSES / "squashfuse.txt"),
        ("Zstandard, in the AppImage runtime", "https://github.com/facebook/zstd", LICENSES / "zstd.txt"),
        ("zlib, in the AppImage runtime", "https://zlib.net", LICENSES / "zlib.txt"),
        ("musl, in the AppImage runtime", "https://musl.libc.org", LICENSES / "musl.txt"),
    ],
}
NAMES = ("LICENSE", "LICENSE.txt", "LICENSE.md", "COPYING", "NOTICE.txt")


def section(title, about, texts):
    lines = ["=" * 78, title]
    if about:
        lines.append(about)
    lines.append("=" * 78)
    return "\n".join(lines) + "\n\n" + "\n\n".join(text.strip() for text in texts) + "\n"


def read(path):
    return path.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n")


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in OTHERS:
        sys.exit(__doc__.strip().splitlines()[-1])
    system = sys.argv[1]
    pins = {pin["identity"]: pin for pin in json.loads(read(RESOLVED))["pins"]}
    unknown = sorted(set(pins) - SHIPPED_ON["windows"] - LEFT_OUT)
    if unknown:
        sys.exit(f"Not known to be in the program or not, see {__file__}: {', '.join(unknown)}")
    folders = {path.name.lower(): path for path in CHECKOUTS.iterdir() if path.is_dir()}

    parts = [
        "Polyvibe is under the MIT licence (LICENSE.txt). It carries the software below, each under"
        " its own\nlicence.\n"
    ]
    for identity in sorted(SHIPPED_ON[system]):
        pin = pins.get(identity)
        if pin is None:
            sys.exit(f"{identity} is no longer resolved: take it out of {__file__}")
        location = pin["location"].removesuffix(".git")
        folder = folders.get(location.rsplit("/", 1)[1].lower())
        files = [folder / name for name in NAMES if (folder / name).is_file()] if folder else []
        if not files:
            sys.exit(f"No licence found for {identity} in {CHECKOUTS}")
        version = pin["state"].get("version") or pin["state"]["revision"]
        parts.append(section(f"{identity} {version}", location, [read(path) for path in files]))
    for title, about, path in OTHERS[system]:
        parts.append(section(title, about, [read(path)] if path else []))
    pathlib.Path(OUTPUT).write_text("\n".join(parts), encoding="utf-8")
    print(f"{OUTPUT}: {len(parts) - 1} components")


if __name__ == "__main__":
    main()
