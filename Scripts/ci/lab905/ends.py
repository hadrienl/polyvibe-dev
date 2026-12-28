"""Lab for #912: the two helpers alone, with a small program that stops dead."""
import ctypes, os, pathlib, subprocess, sys, tempfile, time
here = pathlib.Path.cwd(); out = pathlib.Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
subprocess.run(["pwsh", "-File", "Scripts/windows/crash-helper.ps1", "-Output", str(out)], check=True)
vs = subprocess.run([os.environ["ProgramFiles(x86)"] + r"\Microsoft Visual Studio\Installer\vswhere.exe", "-latest", "-property", "installationPath"], capture_output=True, text=True).stdout.strip()
side = here / "App/VibeManagerWindows/Sources/CCrashFiles"
(out / "b.cmd").write_text(f'''call "{vs}\\VC\\Auxiliary\\Build\\vcvars64.bat" >nul
cd /d "{out}"
cl /nologo /std:c11 /W3 /LD /I "{side}\\include" "{side}\\crash_files.c" /Fe:side.dll /link /EXPORT:polyvibe_crash_files_start /EXPORT:polyvibe_crash_files_stop wer.lib advapi32.lib
''')
subprocess.run(["cmd", "/d", "/c", str(out / "b.cmd")], check=True)
HOST = r'''
import ctypes, sys, time
d = ctypes.CDLL(sys.argv[1] + r"\side.dll"); k = ctypes.WinDLL("kernel32")
go = lambda: d.polyvibe_crash_files_start(ctypes.c_wchar_p(sys.argv[1] + r"\PolyvibeCrash.dll"), ctypes.c_wchar_p(sys.argv[2]))
print("start", go(), flush=True)
if sys.argv[3] == "again": print("again", go(), flush=True)
if sys.argv[3] == "off": d.polyvibe_crash_files_stop(ctypes.c_wchar_p(sys.argv[1] + r"\PolyvibeCrash.dll"))
time.sleep(1)
if sys.argv[3] == "quit": sys.exit(0)
for _ in range(2 if sys.argv[3] == "two" else 1): k.CreateThread(None, 0, ctypes.c_void_p(16), None, 0, None)
time.sleep(30)
'''
waits = lambda: subprocess.run(["tasklist", "/FI", "IMAGENAME eq PolyvibeCrash.exe", "/NH"], capture_output=True, text=True).stdout.lower().count("polyvibecrash.exe")
bad = 0
for mode, wanted in [("plain", 1)] * 6 + [("again", 1)] * 2 + [("two", 1)] * 3 + [("off", 0), ("quit", 0)]:
    folder = pathlib.Path(tempfile.mkdtemp()) / "CrashDumps"; folder.mkdir()
    at = time.monotonic()
    p = subprocess.Popen([sys.executable, "-c", HOST, str(out), str(folder), mode])
    time.sleep(1); n = waits(); p.wait(60); took = time.monotonic() - at
    time.sleep(0.5); files = [(f.name, f.stat().st_size) for f in folder.iterdir()]
    ok = len(files) == wanted and waits() == 0; bad += not ok
    print("OK" if ok else "BAD", mode, hex(p.returncode & 0xffffffff), files, "helpers", n, "then", waits(), f"{took:.1f}s", flush=True)
    if files and mode == "plain" and n >= 0 and not (out / "r.txt").exists():
        cdb = os.environ["ProgramFiles(x86)"] + r"\Windows Kits\10\Debuggers\x64\cdb.exe"
        t = subprocess.run([cdb, "-z", str(folder / files[0][0]), "-c", ".ecxr; kc 10; ~*kc 4; q"], capture_output=True, text=True, stdin=subprocess.DEVNULL).stdout
        (out / "r.txt").write_text(t); print(t[-2500:], flush=True)
sys.exit(bad)
