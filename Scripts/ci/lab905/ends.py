"""Lab #905, for #912: who ends the application when Windows Error Reporting keeps nothing?
Windows is asked for a dump of the process at each of its ends (SilentProcessExit), beside its own."""
import collections, os, pathlib, re, subprocess, sys, time

EXE = os.environ["LAB_EXE"]
OUT = pathlib.Path(sys.argv[1]); OUT.mkdir(parents=True, exist_ok=True)
ROOT = pathlib.Path(os.environ["RUNNER_TEMP"], "ends"); ROOT.mkdir()
OWN, END = ROOT / "wer", ROOT / "end"
OWN.mkdir(); END.mkdir()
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

def launch(name, prefix=()):
    env = dict(os.environ, POLYVIBE_APARTMENT="mta", VIBE_DATA_DIRECTORY=str(ROOT / "data"), VIBE_TERMINAL_HOST="off")
    log = open(OUT / f"{name}.log", "wb")
    app = subprocess.Popen([*prefix, EXE], env=env, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    pid = app.pid
    if prefix:
        for _ in range(100):
            said = subprocess.run(["powershell", "-NoProfile", "-Command", "(Get-Process Polyvibe -ErrorAction SilentlyContinue).Id"], capture_output=True, text=True).stdout.split()
            if said: pid = int(said[0]); break
            time.sleep(0.3)
    time.sleep(6)
    client = subprocess.Popen(["powershell", "-NoProfile", "-Command", CLIENT.replace("PID", str(pid))], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try: code = app.wait(75)
    except subprocess.TimeoutExpired:
        subprocess.run(["taskkill", "/F", "/PID", str(pid)], capture_output=True); app.wait(30); code = None
    client.kill()
    return pid, code

def events(pid):
    text = subprocess.run(["powershell", "-NoProfile", "-Command",
        "Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=(Get-Date).AddMinutes(-2)} -ErrorAction SilentlyContinue | "
        "? { $_.Id -in 1000,1001,1005,3000,3001 } | % { \"$($_.Id) $($_.ProviderName) $($_.Message -replace '\\s+',' ')\" }"],
        capture_output=True, text=True, errors="replace").stdout
    return [l for l in text.splitlines() if f"{pid:x}" in l.lower() or str(pid) in l]

def cdb(dump, command, target):
    with open(target, "wb") as f:
        try: subprocess.run([str(CDB), "-z", str(dump), "-y", SYMBOLS, "-i", SYMBOLS, "-c", command], stdin=subprocess.DEVNULL, stdout=f, stderr=subprocess.STDOUT, timeout=240)
        except subprocess.TimeoutExpired: print("cdb: too long", flush=True)
    return pathlib.Path(target).read_text(errors="replace")

local = NT.replace("Windows NT\\CurrentVersion", r"Windows\Windows Error Reporting\LocalDumps\Polyvibe.exe")
reg(local, "DumpFolder", "REG_SZ", OWN); reg(local, "DumpType", "REG_DWORD", 1); reg(local, "DumpCount", "REG_DWORD", 100)
reg(NT + r"\Image File Execution Options\Polyvibe.exe", "GlobalFlag", "REG_DWORD", 0x200)
silent = NT + r"\SilentProcessExit\Polyvibe.exe"
reg(silent, "ReportingMode", "REG_DWORD", 2); reg(silent, "LocalDumpFolder", "REG_SZ", END); reg(silent, "DumpType", "REG_DWORD", 1)

results = []
for turn in range(1, 13):
    pid, code = launch(f"plain-{turn}")
    time.sleep(6)
    own = [p for p in OWN.rglob("*.dmp") if f".{pid}." in p.name]
    ends = [p for p in END.rglob("*.dmp") if str(pid) in str(p)]
    said = events(pid)
    print(f"RUN {turn} pid {pid} code {code if code is None else hex(code & 0xffffffff)} wer {len(own)} end {[str(p.relative_to(END)) for p in ends]} events {[l[:4] for l in said]}", flush=True)
    for l in said: print("   ", l[:300])
    results.append((turn, pid, own, ends))

wanted = [r for r in results if not r[2] and r[3]][:4] + [r for r in results if r[2] and r[3]][:1]
for turn, pid, own, ends in wanted:
    text = cdb(ends[0], ".symopt+0x10; !gle; ~*kc 45; q", OUT / f"end-{turn}.txt")
    print(f"##### RUN {turn}, wer {len(own)}: threads that say something")
    blocks = re.split(r"\n(?=[.# ]\s*\d+\s+Id: )", text)
    print("threads", len(blocks) - 1)
    for b in blocks[1:]:
        if re.search(r"Exception|Terminate|ExitProcess|Wer|abort|FailFast|Report|DispatchMessage.*\n.*Xaml", b): print(b[:3500])
    first = collections.Counter(b.splitlines()[3].strip() if len(b.splitlines()) > 3 else "?" for b in blocks[1:])
    print("tops", first.most_common(12), flush=True)

# Under the debugger: each access violation, on which thread, and who ends the process.
reg(NT + r"\Image File Execution Options\Polyvibe.exe", "GlobalFlag", "REG_DWORD", 0)
script = ROOT / "watch.txt"
script.write_text('sxe -c ".echo FIRST-CHANCE; .time; ~.; kc 45; gn" -c2 ".echo SECOND-CHANCE; ~.; kc 45; gn" av\n'
                  'bp ntdll!NtTerminateProcess ".echo TERMINATE; .time; ~.; r rcx, rdx; kc 30; g"\ng\n')
for turn in (1, 2):
    pid, code = launch(f"watched-{turn}", [str(CDB), "-G", "-y", SYMBOLS, "-cf", str(script)])
    text = (OUT / f"watched-{turn}.log").read_text(errors="replace")
    at = text.find("\nFIRST-CHANCE")
    print(f"##### WATCHED {turn}: {text.count(chr(10) + 'FIRST-CHANCE')} first, {text.count(chr(10) + 'SECOND-CHANCE')} second, {text.count(chr(10) + 'TERMINATE')} terminate")
    print(text[at:at + 9000] if at >= 0 else text[-3000:], flush=True)
