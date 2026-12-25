#!/usr/bin/env python3
"""Says which DLLs a Windows package lacks (#513), as `ldd` does on Linux.

Every executable and DLL of the folder names the DLLs it imports, at its start or when it first
calls them. Each must be in the package, beside the executable, or be Windows' own on every version
supported (Windows 10 1809): the Visual C++ and Swift runtimes never are, and the CI's machine, which
has both, would not notice them missing.

Usage, from the package's folder: check-windows-libraries.py
"""

import pathlib
import struct
import sys

# Windows' own, in System32 since Windows 10 1809 at least.
SYSTEM = set(
    """
    advapi32 bcrypt bcryptprimitives combase comctl32 crypt32 cryptbase d2d1 d3d11 dbghelp dnsapi
    dwmapi dwrite dxgi gdi32 imm32 iphlpapi kernel32 mf mfplat mfreadwrite mmdevapi mswsock msimg32 ncrypt netapi32
    normaliz ntdll ole32 oleaut32 pathcch powrprof propsys psapi rpcrt4 runtimeobject secur32 setupapi
    shcore shell32 shlwapi synchronization ucrtbase uiautomationcore user32 userenv uxtheme version
    winhttp wininet winmm windowscodecs wldap32 ws2_32 wtsapi32
    """.split()
)

# Brought by the Windows App Runtime 1.5, which the installer downloads (#514).
SYSTEM.add("microsoft.windowsappruntime")


def imports(path):
    data = path.read_bytes()
    if data[:2] != b"MZ":
        return []
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    sections, optional = struct.unpack_from("<H12xH", data, pe + 6)
    header = pe + 24
    # PE32+ (64 bits) alone: a 32-bit installer brings nothing the application loads.
    if struct.unpack_from("<H", data, header)[0] != 0x20B:
        return []
    table = [
        struct.unpack_from("<IIII", data, header + optional + 40 * index + 8)
        for index in range(sections)
    ]

    def offset(address):
        for size, start, raw_size, raw in table:
            if start <= address < start + max(size, raw_size):
                return raw + address - start
        raise ValueError(f"{path.name}: address {address:#x} is in no section")

    def name(address):
        start = offset(address)
        return data[start : data.index(b"\0", start)].decode("ascii")

    found = []
    # The import directory (entry 1) and the delayed one (13): the size of a descriptor, and where
    # it holds the address of the name.
    for entry, size, field in ((1, 20, 12), (13, 32, 4)):
        address = struct.unpack_from("<I", data, header + 112 + 8 * entry)[0]
        if address == 0:
            continue
        position = offset(address)
        while (pointer := struct.unpack_from("<I", data, position + field)[0]) != 0:
            found.append(name(pointer))
            position += size
    return found


def main():
    package = pathlib.Path.cwd()
    beside = {path.name.lower() for path in package.glob("*.dll")}
    programs = [package / "Polyvibe.exe", *sorted(package.glob("**/*.dll"))]
    missing = {}
    for program in programs:
        for library in imports(program):
            lower = library.lower()
            stem = lower.removesuffix(".dll")
            if lower in beside or stem in SYSTEM or stem.startswith(("api-ms-win-", "ext-ms-")):
                continue
            missing.setdefault(library, []).append(program.name)
    for library, users in sorted(missing.items()):
        print(f"MISSING: {library}, needed by {', '.join(users)}")
    if missing:
        sys.exit(1)
    print(f"OK: {len(programs)} files, every DLL they name is in the package or Windows' own")


if __name__ == "__main__":
    main()
