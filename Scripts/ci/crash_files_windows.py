"""The file Windows keeps of a crash while the detailed log is on (#905): Polyvibe is stopped dead
inside WinUI, for real, and what is left is read.

The crash is swift-winui's own (#756): in the multi-threaded apartment, a UI Automation client kills
the window in Microsoft.UI.Xaml.dll. Nothing is set for the computer, as on a user's. Each crash must
leave its file through PolyvibeCrash.exe. Then that helper is stopped before the crash, which leaves
PolyvibeCrash.dll and Windows Error Reporting: it misses most crashes of any program on these
machines, so what it takes is measured, and only a file it does leave is checked.

Usage: crash_files_windows.py, with the folder of the application in POLYVIBE_PACKAGE and the one of
Polyvibe.pdb in POLYVIBE_SYMBOLS. The logs and the stacks go in the working directory.
"""

import os
import pathlib
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import winreg

from settings_pages import Application, packaged_application, stored_files

KEPT = 3
MODULES = r"Software\Microsoft\Windows\Windows Error Reporting\RuntimeExceptionHelperModules"
WAITING = "PolyvibeCrash.exe"
CANARY = f"VIBE-CANARY-{uuid.uuid4()}"
# Asks for the whole tree, the focused element and the one under a point, until the window is gone.
CLIENT = """
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
$A = [System.Windows.Automation.AutomationElement]
$all = [System.Windows.Automation.Condition]::TrueCondition
$until = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $until -and ($process = Get-Process -Id PID -ErrorAction SilentlyContinue)) {
  try { $null = $A::FromHandle($process.MainWindowHandle).FindAll('Descendants', $all).Count } catch {}
  try { $null = $A::FocusedElement.Current.Name } catch {}
  try { $null = $A::FromPoint((New-Object System.Windows.Point 200, 300)).Current.Name } catch {}
}
"""


def check(what, condition):
    if not condition:
        sys.exit(f"FAILED: {what}")
    print(f"OK: {what}", flush=True)


def registered(helper):
    """Whether Windows is told of the helper, for this user."""
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, MODULES) as key:
            winreg.QueryValueEx(key, str(helper))
            return True
    except FileNotFoundError:
        return False


def set_detailed_log(is_on):
    files = stored_files(None)
    if len(files) != 1:
        sys.exit(f"FAILED: {len(files)} files of stored settings, one expected")
    stored = plistlib.loads(files[0].read_bytes())
    stored["DiagnosticsVerbose"] = is_on
    files[0].write_bytes(plistlib.dumps(stored))


def helper_waits():
    """Whether the helper's process is there."""
    listed = subprocess.run(
        ["tasklist", "/FI", f"IMAGENAME eq {WAITING}", "/NH"], capture_output=True, text=True, check=True).stdout
    return WAITING.lower() in listed.lower()


def crash(executable, output, work, name, before=lambda: None):
    """One launch, stopped dead, `before` being done once its window is there."""
    os.environ["POLYVIBE_APARTMENT"] = "mta"
    try:
        application = Application(executable, output, work, name)
    finally:
        del os.environ["POLYVIBE_APARTMENT"]
    try:
        before()
        client = subprocess.Popen(
            ["powershell", "-NoProfile", "-Command", CLIENT.replace("PID", str(application.process.pid))],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            code = application.process.wait(75)
        except subprocess.TimeoutExpired:
            sys.exit(f"FAILED: the window survived ({name}): nothing is proven")
        finally:
            client.kill()
    finally:
        application.stop()
    check(f"{name}: stopped dead, exit code {code & 0xFFFFFFFF:#x}", (code & 0xFFFFFFFF) >= 0x80000000)


def wait_for(read, seconds):
    """What `read` gives once it gives something, or nothing."""
    deadline = time.monotonic() + seconds
    while not (found := read()) and time.monotonic() < deadline:
        time.sleep(0.2)
    return found


def crash_files(folder):
    return sorted(folder.glob("*.dmp")) if folder.exists() else []


class Dump:
    """What a minidump holds, from its own tables."""

    def __init__(self, path):
        self.data = data = path.read_bytes()
        signature, _, count, directory = struct.unpack_from("<4sIII", data, 0)
        check(f"{path.name} is a minidump of {len(data) / 1024:.0f} KB", signature == b"MDMP")
        self.streams = {}
        for index in range(count):
            kind, _, offset = struct.unpack_from("<III", data, directory + 12 * index)
            self.streams[kind] = offset
        self.modules = [self.module(self.streams[4] + 4 + 108 * i) for i in range(self.count(4))]
        self.stacks = [struct.unpack_from("<QI", data, self.streams[3] + 4 + 48 * i + 24) for i in range(self.count(3))]
        self.memory = [struct.unpack_from("<QI", data, self.streams[5] + 4 + 16 * i) for i in range(self.count(5))]
        self.code, _, _, self.address = struct.unpack_from("<IIQQ", data, self.streams[6] + 8)

    def count(self, stream):
        return struct.unpack_from("<I", self.data, self.streams[stream])[0]

    def module(self, at):
        base, size, _, _, name = struct.unpack_from("<QIIII", self.data, at)
        high, low = struct.unpack_from("<II", self.data, at + 24 + 8)
        length, = struct.unpack_from("<I", self.data, name)
        text = self.data[name + 4:name + 4 + length].decode("utf-16-le")
        return base, size, text, f"{high >> 16}.{high & 0xFFFF}.{low >> 16}.{low & 0xFFFF}"

    def module_at(self, address):
        return next((m for m in self.modules if m[0] <= address < m[0] + m[1]), None)

    def outside(self):
        """The bytes kept that are neither of a stack nor of a module."""
        return sum(
            size for start, size in self.memory
            if not self.module_at(start) and not any(s <= start < s + max(n, 1) for s, n in self.stacks))


def read_stacks(dump, package, symbols, cache):
    """Starts Windows' debugger on the file, with Microsoft's public symbols and Polyvibe's."""
    debugger = pathlib.Path(os.environ["ProgramFiles(x86)"], r"Windows Kits\10\Debuggers\x64\cdb.exe")
    check("Windows' debugger is there", debugger.exists())
    server = f"srv*{cache}*https://msdl.microsoft.com/download/symbols"
    output = open("stacks.txt", "wb")
    return subprocess.Popen(
        [str(debugger), "-z", str(dump), "-y", f"{symbols};{server}", "-i", f"{package};{server}",
         "-c", ".ecxr; .echo CRASHED; kc 60; .echo FIRST; ~0s; kc 200; .echo END; q"],
        stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)


def main():
    output = pathlib.Path.cwd()
    executable = packaged_application()
    package = pathlib.Path(executable).parent
    helper = package / "PolyvibeCrash.dll"
    check("the helper is in the package", helper.is_file())
    if not os.environ.get("GITHUB_ACTIONS"):
        sys.exit("FAILED: for a runner only: it changes settings of the computer")
    # In every launch's environment, which must not be in the file.
    os.environ["POLYVIBE_CANARY"] = CANARY
    work = pathlib.Path(tempfile.mkdtemp(prefix="crash-files-"))
    folder = work / "data" / "CrashDumps"
    reading = None
    try:
        first = Application(executable, output, work, "first")
        first.quit()

        set_detailed_log(False)
        crash(executable, output, work, "off", lambda: check("detailed log off: no helper", not helper_waits()))
        check("detailed log off: nothing registered", not registered(helper))
        time.sleep(3)
        check("detailed log off: no file", not folder.exists())

        set_detailed_log(True)
        seen = []
        for turn in range(1, KEPT + 2):
            crash(executable, output, work, f"on-{turn}", lambda: check("the helper waits", helper_waits()))
            # Written before the process ends: nothing is waited for.
            fresh = [f for f in crash_files(folder) if f not in seen]
            check(f"on-{turn}: its file is there", len(fresh) == 1)
            seen += fresh
            check(f"on-{turn}: the helper is gone", wait_for(lambda: not helper_waits(), 10))
            if reading is None:
                # Read while the next ones are made: Microsoft's symbols are long to come.
                copy = work / "read.dmp"
                shutil.copy(fresh[0], copy)
                reading = read_stacks(copy, package, os.environ["POLYVIBE_SYMBOLS"], work / "symbols")
        time.sleep(1)
        check(f"the last {KEPT} are kept, nothing else", sorted(folder.iterdir()) == sorted(seen[-KEPT:]))

        def leave_windows_alone():
            subprocess.run(["taskkill", "/F", "/IM", WAITING], capture_output=True, check=True)
            check("Windows alone: registered for this user", registered(helper))
            # Started by Windows at the first crash otherwise, which is then missed.
            subprocess.run(["sc", "start", "wersvc"], capture_output=True, check=False)

        kept, crashes = crash_files(folder), 0
        fresh = []
        while not fresh and crashes < 5:
            crashes += 1
            crash(executable, output, work, f"windows-{crashes}", leave_windows_alone)
            fresh = wait_for(lambda: [f for f in crash_files(folder) if f not in kept], 6)
        print(f"MEASURED: Windows alone kept {len(fresh)} file for {crashes} crashes", flush=True)
        if fresh:
            where = (alone := Dump(fresh[0])).module_at(alone.address)
            check("Windows alone: it says where it stopped", where and where[2].lower() == "microsoft.ui.xaml.dll")
        else:
            print("::warning::Windows Error Reporting took no crash: PolyvibeCrash.dll was not proven by this run")
        seen = crash_files(folder)
        check(f"{KEPT} files still", len(seen) == KEPT)

        dump = Dump(work / "read.dmp")
        where = dump.module_at(dump.address)
        check(f"it stopped in {where and where[2]}, code {dump.code:#x}",
              where and where[2].lower() == "microsoft.ui.xaml.dll")
        check(f"its version is said: {where[3]}", where[3] != "0.0.0.0")
        check(f"{len(dump.modules)} modules, named without their folder", not any("\\" in m[2] for m in dump.modules))
        check(f"{len(dump.stacks)} threads, each with its stack", dump.stacks and all(n for _, n in dump.stacks))
        outside = dump.outside()
        check(f"no heap: {outside} bytes outside the stacks and the modules", 9 not in dump.streams and outside < 65536)
        check("no environment", not any(CANARY.encode(e) in dump.data for e in ("utf-8", "utf-16-le")))
        rights = subprocess.run(["icacls", str(seen[-1])], capture_output=True, text=True, check=True).stdout
        check("the user alone reads it", rights.count(":(") == 1)

        try:
            reading.wait(240)
        except subprocess.TimeoutExpired:
            reading.kill()
            sys.exit("FAILED: the stacks were not read in time")
        stacks = pathlib.Path("stacks.txt").read_text(encoding="utf-8", errors="replace")
        # What follows the last echo of each word: the command itself is printed first.
        crashed = stacks.rpartition("\nCRASHED")[2].partition("\nFIRST")[0]
        main_thread = stacks.rpartition("\nFIRST")[2].partition("\nEND")[0]
        print(f"-- the thread that stopped{crashed}\n-- the first thread{main_thread}")
        check("the stack that stopped has WinUI's names", crashed.count("Microsoft_UI_Xaml!") >= 3)
        check("the first thread has Polyvibe's names", "Polyvibe!" in main_thread)

        set_detailed_log(False)
        last = Application(executable, output, work, "off-again")
        check("off again: no helper", not helper_waits())
        check("off again: nothing registered", not registered(helper))
        check("off again: the files are deleted", not folder.exists())
        last.quit()
    finally:
        if reading and reading.poll() is None:
            reading.kill()
            reading.wait()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
