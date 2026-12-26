"""Pages of the settings that are made alike (#887): going from one to the other shows the values of
each, and stores nothing. Two pages are given different values, visited in turn in the real window,
then the application quits as a person quits it, and what it stored is read again.

Usage: settings_pages.py, with the folder of the application in POLYVIBE_PACKAGE. The screenshots and
the logs go in the working directory. On Linux, within `dbus-run-session`, under an Xvfb of its own.
"""

import json
import os
import pathlib
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

WINDOWS = sys.platform == "win32"
PAGES = {"codex": "manual", "antigravity": "autoReview"}


def key(page):
    return f"codex.approvalMode.{page}.v1"


class Application:
    """One launch, spoken to by `CreationProof`'s report and commands."""

    def __init__(self, executable, output, work, name):
        self.output = output
        self.report = work / f"report-{name}.json"
        environment = dict(
            os.environ, POLYVIBE_CREATION_REPORT=str(self.report),
            VIBE_DATA_DIRECTORY=str(work / "data"), VIBE_TERMINAL_HOST="off")
        environment.pop("VIBE_ENABLE_MOCK_AGENT", None)
        self.log = open(output / f"app-{name}.log", "wb")
        self.process = subprocess.Popen(
            [executable], env=environment, stdout=self.log, stderr=subprocess.STDOUT)
        self.expect("the window is there", lambda r: r["stage"] == "none" and r["settingsPages"], 240)
        time.sleep(3)

    def read(self):
        for _ in range(20):
            try:
                return json.loads(self.report.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                time.sleep(0.05)  # Being replaced.
        return None

    def expect(self, what, condition, seconds=30):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                sys.exit(f"FAILED: the application ended, exit code {self.process.returncode} ({what})")
            report = self.read()
            if report and condition(report):
                return report
            time.sleep(0.1)
        screenshot(self.output / "failed.png")
        sys.exit(f"FAILED: {what}")

    def ask(self, line):
        part = self.report.with_suffix(".part")
        part.write_text(line, encoding="utf-8")
        command = pathlib.Path(f"{self.report}.command")
        os.replace(part, command)
        deadline = time.monotonic() + 30
        while command.exists():
            if time.monotonic() > deadline:
                sys.exit(f"FAILED: the application did not take: {line}")
            time.sleep(0.05)
        time.sleep(0.3)

    def quit(self):
        close_window(self.process.pid)
        try:
            self.process.wait(40)
        except subprocess.TimeoutExpired:
            screenshot(self.output / "failed.png")
            sys.exit("FAILED: the application did not quit when its window was closed")
        self.log.close()

    def stop(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()


def close_window(pid):
    if not WINDOWS:
        found = subprocess.run(
            ["xdotool", "search", "--onlyvisible", "--name", "^Polyvibe$"],
            capture_output=True, text=True, check=False).stdout.split()
        if not found:
            sys.exit("FAILED: no main window")
        subprocess.run(["xdotool", "windowactivate", "--sync", found[-1]], check=True)
        subprocess.run(["xdotool", "key", "alt+F4"], check=True)
        return
    import ctypes
    from ctypes import wintypes
    user = ctypes.WinDLL("user32")
    windows = []

    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def visit(window, _):
        owner, title = wintypes.DWORD(), ctypes.create_unicode_buffer(64)
        user.GetWindowThreadProcessId(wintypes.HWND(window), ctypes.byref(owner))
        user.GetWindowTextW(wintypes.HWND(window), title, 64)
        if owner.value == pid and title.value == "Polyvibe" and user.IsWindowVisible(wintypes.HWND(window)):
            windows.append(window)
        return True

    user.EnumWindows(visit, 0)
    if not windows:
        sys.exit("FAILED: no main window")
    user.PostMessageW(wintypes.HWND(windows[0]), 0x0010, 0, 0)  # WM_CLOSE


def screenshot(path):
    if not WINDOWS:
        subprocess.run(["import", "-window", "root", str(path)], check=False)
        return
    subprocess.run(["powershell", "-NoProfile", "-Command", f"""
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
$bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
[System.Drawing.Graphics]::FromImage($bitmap).CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$bitmap.Save('{path}')"""], check=False)


def stored_files(home):
    """Where Foundation keeps the values of a run on data of its own."""
    if WINDOWS:
        places = [pathlib.Path(os.environ[name]) for name in ("APPDATA", "LOCALAPPDATA")]
    else:
        places = [home]
    return [file for place in places for file in place.rglob("com.hadrienl.VibeManager.isolated*.plist")]


def packaged_application():
    """The application of the package the job made, and nothing else."""
    package = pathlib.Path(os.environ["POLYVIBE_PACKAGE"]).resolve()
    executable = (package / ("Polyvibe.exe" if WINDOWS else "Polyvibe")).resolve()
    if not executable.is_relative_to(package) or not executable.is_file():
        sys.exit("FAILED: no application in the package")
    return str(executable)


def display_of_its_own(work):
    """Xvfb and a window manager; the values stored go in a home of its own."""
    os.environ.update(
        DISPLAY=":91", GDK_BACKEND="x11", HOME=str(work), XDG_CONFIG_HOME=str(work / ".config"))
    server = subprocess.Popen(["Xvfb", ":91", "-screen", "0", "1400x900x24"])
    time.sleep(2)
    return [server, subprocess.Popen(["metacity", "--display=:91"])]


def find_pages(application):
    """The place of each page in the sidebar."""
    places = {}
    for index in range(40):
        application.ask(f"settings {index}")
        time.sleep(0.5)
        shown = application.read()["settingsPage"]
        places.update({page: index for page in PAGES if re.search(rf"\b{page}\b", shown)})
        if len(places) == len(PAGES):
            return places
    sys.exit(f"FAILED: pages found: {sorted(places)}")


def visit_in_turn(application, output):
    application.ask("page templates")
    places = find_pages(application)
    for turn in range(2):
        for page, index in places.items():
            application.ask(f"settings {index}")
            time.sleep(1.5)
            if turn == 0:
                screenshot(output / f"page-{page}.png")


def store_values(files):
    if len(files) != 1:
        sys.exit(f"FAILED: {len(files)} files of stored settings, one expected")
    stored = plistlib.loads(files[0].read_bytes())
    stored.update({key(page): value for page, value in PAGES.items()})
    files[0].write_bytes(plistlib.dumps(stored))
    return stored


def compare(stored, after):
    ours = {key(page) for page in PAGES}
    others = [name for name in stored if name not in ours and after.get(name) != stored[name]]
    print(f"Other values changed by the launch: {others}")
    changed = [name for name in ours if after.get(name) != stored[name]]
    if changed:
        sys.exit(f"FAILED: going through the pages changed the stored settings ({len(changed)} of {len(PAGES)})")
    print("OK: going from a page of the settings to another stores nothing")


def main():
    executable, output = packaged_application(), pathlib.Path.cwd()
    work = pathlib.Path(tempfile.mkdtemp())
    (work / "data").mkdir()
    started, application, kept = [], None, {}
    try:
        if not WINDOWS:
            started = display_of_its_own(work)
        kept = {file: file.read_bytes() for file in stored_files(work)}
        # A first launch, for the file to be there.
        application = Application(executable, output, work, "first")
        application.ask("theme Solarized")
        application.quit()
        files = stored_files(work)
        stored = store_values(files)
        application = Application(executable, output, work, "second")
        visit_in_turn(application, output)
        application.quit()
        compare(stored, plistlib.loads(files[0].read_bytes()))
    finally:
        if application:
            application.stop()
        for process in reversed(started):
            process.terminate()
        for file in stored_files(work):
            if file in kept:
                file.write_bytes(kept[file])
            elif WINDOWS:
                file.unlink()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
