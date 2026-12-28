"""Lab #905, for #912: who ends the application when Windows Error Reporting keeps nothing?
Windows is asked for a dump of the process at each of its ends (SilentProcessExit), beside its own."""
import collections, os, pathlib, re, subprocess, sys, time

EXE = os.environ["LAB_EXE"]
OUT = pathlib.Path(sys.argv[1]); OUT.mkdir(parents=True, exist_ok=True)
ROOT = pathlib.Path(os.environ["RUNNER_TEMP"], "ends"); ROOT.mkdir()
OWN, END = ROOT / "wer", ROOT / "end"
OWN.mkdir(); END.mkdir()
import ctypes
from ctypes import wintypes
CDB = pathlib.Path(os.environ["ProgramFiles(x86)"], r"Windows Kits\10\Debuggers\x64\cdb.exe")
SYMBOLS = f"srv*{ROOT}\\symbols*https://msdl.microsoft.com/download/symbols"
NT = r"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion"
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

def reg(key, name, kind, value):
    subprocess.run(["reg", "add", key, "/v", name, "/t", kind, "/d", str(value), "/f"], check=True, capture_output=True)


k = ctypes.WinDLL("kernel32", use_last_error=True)
k.OpenProcess.restype = wintypes.HANDLE
k.CreateRemoteThread.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p]
k.CreateRemoteThread.restype = wintypes.HANDLE

def service():
    out = subprocess.run(["sc", "queryex", "wersvc"], capture_output=True, text=True).stdout
    return (re.search(r"STATE\s+: \d+\s+(\w+)", out) or [0, "?"])[1]

def dumps(pid): return [p for p in OWN.rglob("*.dmp") if f".{pid}." in p.name]

def finish(series, turn, app, before, log):
    at = time.monotonic()
    states, found = [], []
    while time.monotonic() - at < 8:
        states.append(service()); found = dumps(app.pid)
        if found and time.monotonic() - at > 2: break
        time.sleep(0.4)
    seen = [s for i, s in enumerate(states) if i == 0 or s != states[i - 1]]
    print(f"{series} {turn}: code {hex((app.returncode or 0) & 0xffffffff)} dump {len(found)} died-after {log:.2f}s service before {before}, after {seen}", flush=True)
    return bool(found)

def simple(turn):
    app = subprocess.Popen([sys.executable, "-c", "import ctypes,time; k=ctypes.WinDLL('kernel32'); k.CreateThread(None,0,ctypes.c_void_p(16),None,0,None); time.sleep(60)"])
    before, at = service(), time.monotonic(); app.wait(90)
    return finish("SIMPLE", turn, app, before, time.monotonic() - at)

def polyvibe(series, turn, mta, start=False):
    env = dict(os.environ, VIBE_DATA_DIRECTORY=str(ROOT / "data"), VIBE_TERMINAL_HOST="off")
    if mta: env["POLYVIBE_APARTMENT"] = "mta"
    app = subprocess.Popen([EXE], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
    time.sleep(7)
    if start: subprocess.run(["sc", "start", "wersvc"], capture_output=True); time.sleep(1)
    before, at, client = service(), time.monotonic(), None
    if mta:
        client = subprocess.Popen(["powershell", "-NoProfile", "-Command", CLIENT.replace("PID", str(app.pid))], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        h = k.OpenProcess(0x1FFFFF, False, app.pid)
        if not k.CreateRemoteThread(h, None, 0, 16, None, 0, None): print("no thread", ctypes.get_last_error())
    try: app.wait(75)
    except subprocess.TimeoutExpired: app.kill(); app.wait(); print("survived")
    if client: client.kill()
    return finish(series, turn, app, before, time.monotonic() - at)

base = NT.replace("Windows NT\\CurrentVersion", r"Windows\Windows Error Reporting")
for name in ("Polyvibe.exe", pathlib.Path(sys.executable).name):
    local = base + "\\LocalDumps\\" + name
    reg(local, "DumpFolder", "REG_SZ", OWN); reg(local, "DumpType", "REG_DWORD", 1); reg(local, "DumpCount", "REG_DWORD", 100)
print(subprocess.run(["reg", "query", base, "/s"], capture_output=True, text=True).stdout[:3000])
print(subprocess.run(["sc", "qc", "wersvc"], capture_output=True, text=True).stdout)
total = {}
for name, count, run in (
    ("SIMPLE", 10, simple),
    ("MTA", 9, lambda t: polyvibe("MTA", t, True)),
    ("MTA-STARTED", 9, lambda t: polyvibe("MTA-STARTED", t, True, True)),
    ("STA-THREAD", 9, lambda t: polyvibe("STA-THREAD", t, False)),
):
    total[name] = f"{sum(run(t) for t in range(1, count + 1))}/{count}"
    print("TOTAL", name, total[name], flush=True)
print("TOTALS", total)
print(subprocess.run(["powershell", "-NoProfile", "-Command",
    "Get-WinEvent -FilterHashtable @{LogName='System'; StartTime=(Get-Date).AddMinutes(-20)} -ErrorAction SilentlyContinue | ? { $_.Message -match 'Error Report|WerSvc|WerFault' } | select -First 15 | % { \"$($_.TimeCreated) $($_.Id) $($_.Message -replace '\\s+',' ')\" }"], capture_output=True, text=True).stdout[:3000])
