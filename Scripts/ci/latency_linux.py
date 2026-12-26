"""Types in the composer with real keys and times each letter to its pixels (#890), under Xvfb: run by
latency-linux.sh, which starts the application and says when the composer is ready.

Usage: latency_linux.py <process> <name of the run> [--again] [--fill]
The measures are added to the file LATENCY_MEASURES names.

`--again`: in the same window as the run before, whose place of the text is taken.
"""

import ctypes
import json
import os
import subprocess
import sys
import time

X = ctypes.CDLL("libX11.so.6")
XTest = ctypes.CDLL("libXtst.so.6")
KEYS = 20
LETTERS = "thequickbrownfoxjumpsoverlazydog"


class Image(ctypes.Structure):
    _fields_ = [(name, ctypes.c_int) for name in ("width", "height", "xoffset", "format")] + [
        ("data", ctypes.POINTER(ctypes.c_char))] + [(name, ctypes.c_int) for name in (
            "byte_order", "unit", "bit_order", "pad", "depth", "bytes_per_line", "bits_per_pixel")]


X.XOpenDisplay.restype = ctypes.c_void_p
X.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
X.XDefaultRootWindow.restype = ctypes.c_ulong
X.XGetImage.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_int,
                        ctypes.c_uint, ctypes.c_uint, ctypes.c_ulong, ctypes.c_int]
X.XGetImage.restype = ctypes.POINTER(Image)
X.XDestroyImage.argtypes = [ctypes.POINTER(Image)]
X.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
X.XKeysymToKeycode.restype = ctypes.c_ubyte
X.XFlush.argtypes = [ctypes.c_void_p]
X.XDisplayWidth.argtypes = X.XDisplayHeight.argtypes = [ctypes.c_void_p, ctypes.c_int]
XTest.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]

display = X.XOpenDisplay(None)
root = X.XDefaultRootWindow(display)


def pixels(area):
    x, y, width, height = area
    image = X.XGetImage(display, root, x, y, width, height, 0xFFFFFFFF, 2)
    content = image.contents
    data = ctypes.string_at(content.data, content.bytes_per_line * content.height)
    X.XDestroyImage(image)
    return data


def press(letter):
    code = X.XKeysymToKeycode(display, ord(letter))
    XTest.XTestFakeKeyEvent(display, code, 1, 0)
    XTest.XTestFakeKeyEvent(display, code, 0, 0)
    X.XFlush(display)


def processor(pid):
    with open(f"/proc/{pid}/stat", encoding="ascii") as file:
        fields = file.read().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) * 1000 / os.sysconf("SC_CLK_TCK")


def line_typed():
    """Where a letter shows: what changes on the screen when one is typed after another, the first
    having enabled the button that sends."""
    width, height = X.XDisplayWidth(display, 0), X.XDisplayHeight(display, 0)
    # The right half's lower part: neither the sidebar nor the conversation, which moves.
    top = height // 2
    for letter in "ab":
        before = pixels((0, top, width, height - top))
        press(letter)
        time.sleep(1.5)
    after = pixels((0, top, width, height - top))
    stride = len(after) // (height - top)
    rows = [row for row in range(height - top)
            if before[row * stride:(row + 1) * stride] != after[row * stride:(row + 1) * stride]]
    if not rows:
        sys.exit("FAILED: a letter typed changes nothing on the screen")
    # The last rows changed: the conversation, if it moved, is above.
    bottom = rows[-1]
    first = bottom
    while first - 1 in rows or first - 2 in rows:
        first -= 1
    columns = [column for row in range(first, bottom + 1) for column in range(0, stride, 4)
               if before[row * stride + column:row * stride + column + 4]
               != after[row * stride + column:row * stride + column + 4]]
    left = min(columns) // 4
    return left, top + first, width - left, bottom - first + 1


def key(letter, area):
    """Milliseconds until the letter is seen; None after five seconds."""
    before = pixels(area)
    started = time.perf_counter()
    press(letter)
    while time.perf_counter() - started < 5:
        if pixels(area) != before:
            return (time.perf_counter() - started) * 1000
    return None


def main():
    pid, name, path = int(sys.argv[1]), sys.argv[2], os.environ["LATENCY_MEASURES"]
    if "--fill" in sys.argv:
        # Under the thousand characters from which a text pasted becomes a file joined.
        text = "A long request, with what was tried and what is expected of the change. " * 12
        subprocess.run(["xclip", "-selection", "clipboard"], input=text.encode(), check=True)
        subprocess.run(["xdotool", "key", "ctrl+v", "shift+Return"], check=True)
        time.sleep(3)
    runs = []
    if os.path.exists(path):
        with open(path, encoding="utf-8") as file:
            runs = json.load(file)
    if "--again" in sys.argv:
        area = runs[-1]["area"]
    else:
        x, y, width, height = line_typed()
        # The whole field: a line added, or a long text, shows its letters elsewhere. Not its scroll bar.
        area = (x, y - 4, width - 90, height + 40)
    if "--fill" in sys.argv:
        # A long text goes past the field: down to the bottom of the screen.
        area = (area[0], area[1], area[2], X.XDisplayHeight(display, 0) - area[1])
    print(f"{name}: letters seen in {area}", flush=True)
    rested = processor(pid)
    time.sleep(2)
    rest = (processor(pid) - rested) / 2000
    run = {"name": name, "area": area, "alone": [], "row": [], "lost": 0}
    started, used = time.perf_counter(), processor(pid)
    for kind, pause in (("alone", 0.3), ("row", 0)):
        for index in range(KEYS):
            taken = key(LETTERS[index], area)
            if taken is None:
                run["lost"] += 1
            else:
                run[kind].append(taken)
            time.sleep(pause)
        time.sleep(1)
    passed = (time.perf_counter() - started) * 1000
    run["cpu"] = (processor(pid) - used - rest * passed) / (2 * KEYS)
    run["rest"] = rest
    with open(path, "w", encoding="utf-8") as file:
        json.dump(runs + [run], file, indent=1)


if __name__ == "__main__":
    main()
