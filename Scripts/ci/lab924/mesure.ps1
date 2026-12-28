& {
  # Polyvibe : une minute de mesures, en lecture seule. Des nombres seulement : aucun nom de fichier,
  # aucun texte, aucun titre de fenêtre n'est lu.
  $secondes = 60
  $code = @'
using System; using System.Collections.Generic; using System.Diagnostics; using System.Runtime.InteropServices; using System.Text; using System.Threading;
public static class PolyvibeMesure {
  [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr p, int c, IntPtr b, int n, out int r);
  [DllImport("ntdll.dll")] static extern int NtQueryObject(IntPtr h, int c, IntPtr b, int n, out int r);
  [DllImport("user32.dll")] public static extern int GetGuiResources(IntPtr p, int k);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeoutW(IntPtr w, uint m, IntPtr a, IntPtr b, uint f, uint t, out IntPtr r);
  static Dictionary<int, string> noms;
  static void Noms() {
    noms = new Dictionary<int, string>(); int n = 1 << 20, r; IntPtr b = Marshal.AllocHGlobal(n);
    try {
      if (NtQueryObject(IntPtr.Zero, 3, b, n, out r) != 0) return;
      int total = Marshal.ReadInt32(b); long at = b.ToInt64() + 8;
      for (int i = 0; i < total; i++) {
        IntPtr e = new IntPtr(at); int longueur = Marshal.ReadInt16(e) & 0xFFFF, place = Marshal.ReadInt16(e, 2) & 0xFFFF;
        noms[Marshal.ReadByte(e, 90)] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(e, 8), longueur / 2);
        at += 104 + ((place + 7) & ~7);
      }
    } finally { Marshal.FreeHGlobal(b); }
  }
  // Les types des handles : la table du processus, sans en ouvrir ni en copier aucun.
  public static SortedDictionary<string, int> Types(IntPtr p) {
    if (noms == null) Noms();
    SortedDictionary<string, int> par = new SortedDictionary<string, int>();
    for (int n = 1 << 21; n <= 1 << 27; n *= 2) {
      IntPtr b = Marshal.AllocHGlobal(n); int r;
      try {
        int s = NtQueryInformationProcess(p, 51, b, n, out r);
        if (s == unchecked((int)0xC0000004)) continue;
        if (s != 0) { par["refus 0x" + s.ToString("x")] = 1; return par; }
        long total = Marshal.ReadInt64(b);
        for (long i = 0; i < total; i++) {
          int t = Marshal.ReadInt32(new IntPtr(b.ToInt64() + 16 + i * 40 + 28)); string nom;
          if (!noms.TryGetValue(t, out nom)) nom = "type" + t;
          int c; par.TryGetValue(nom, out c); par[nom] = c + 1;
        }
        return par;
      } finally { Marshal.FreeHGlobal(b); }
    }
    return par;
  }
  // Le temps que met la fenêtre à répondre à un message vide : la pause de son fil principal.
  public static List<double> Attentes = new List<double>(); static volatile bool fini;
  public static Thread Sonde(IntPtr w) {
    Thread t = new Thread(delegate() { while (!fini) { IntPtr r; Stopwatch c = Stopwatch.StartNew();
      SendMessageTimeoutW(w, 0, IntPtr.Zero, IntPtr.Zero, 0, 5000, out r); lock (Attentes) Attentes.Add(c.Elapsed.TotalMilliseconds); Thread.Sleep(20); } });
    t.IsBackground = true; fini = false; Attentes.Clear(); t.Start(); return t;
  }
  public static double[] Prendre() { lock (Attentes) { double[] v = Attentes.ToArray(); Attentes.Clear(); return v; } }
  public static void Finir() { fini = true; }
}
'@
  try { if (-not ('PolyvibeMesure' -as [type])) { Add-Type -TypeDefinition $code -ErrorAction Stop } }
  catch { "Mesure impossible ici : $($_.Exception.Message)"; return }
  $app = Get-Process Polyvibe -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
  if (-not $app) { "Polyvibe n'est pas ouvert, ou sa fenêtre est fermée."; return }
  $coeurs = [Environment]::ProcessorCount
  $lignes = New-Object System.Collections.Generic.List[string]
  function Dire($t) { $lignes.Add($t); Write-Host $t }
  function Fils { $h = @{}; foreach ($f in $app.Threads) { try { $h[$f.Id] = $f.TotalProcessorTime.TotalMilliseconds } catch { } }; $h }
  $premier = ($app.Threads | Sort-Object { try { $_.StartTime } catch { [datetime]::MaxValue } } | Select-Object -First 1).Id
  Dire ("Polyvibe {0}, Windows {1}, {2} coeurs, ouvert depuis {3:N0} min" -f $app.FileVersion, [Environment]::OSVersion.Version, $coeurs, ((Get-Date) - $app.StartTime).TotalMinutes)
  $types = [PolyvibeMesure]::Types($app.Handle); $filsAvant = Fils
  $temps = $app.TotalProcessorTime; $montre = [Diagnostics.Stopwatch]::StartNew(); $debut = $temps
  $null = [PolyvibeMesure]::Sonde($app.MainWindowHandle)
  Dire 'heure     proc%1coeur  handles  threads  gdi  user  prive_Mo  pause_max_ms  pauses>50ms'
  $marque = 0.0
  while ($montre.Elapsed.TotalSeconds -lt $secondes) {
    Start-Sleep -Seconds 5
    $app.Refresh(); if ($app.HasExited) { Dire "Polyvibe s'est ferme."; break }
    $la = $montre.Elapsed.TotalSeconds; $usage = ($app.TotalProcessorTime - $temps).TotalSeconds / ($la - $marque) * 100
    $temps = $app.TotalProcessorTime; $marque = $la
    $p = [PolyvibeMesure]::Prendre(); $max = ($p | Measure-Object -Maximum).Maximum
    Dire ("{0:HH:mm:ss} {1,10:N0} {2,9} {3,8} {4,5} {5,5} {6,9:N0} {7,13:N0} {8,12}" -f (Get-Date), $usage, $app.HandleCount, $app.Threads.Count,
      [PolyvibeMesure]::GetGuiResources($app.Handle, 0), [PolyvibeMesure]::GetGuiResources($app.Handle, 1), ($app.PrivateMemorySize64 / 1MB), $max, @($p | Where-Object { $_ -gt 50 }).Count)
  }
  [PolyvibeMesure]::Finir()
  if (-not $app.HasExited) {
    $duree = $montre.Elapsed.TotalMilliseconds; $fin = [PolyvibeMesure]::Types($app.Handle); $filsApres = Fils
    Dire 'Handles par type (fin, ecart sur la mesure) :'
    foreach ($t in ($fin.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 14)) {
      $a = 0; [void]$types.TryGetValue($t.Key, [ref] $a); Dire ("  {0,-24} {1,7} {2,7:+0;-0;0}" -f $t.Key, $t.Value, ($t.Value - $a)) }
    Dire 'Threads les plus occupes (% d''un coeur) :'
    $filsApres.Keys | ForEach-Object { $a = 0; if ($filsAvant.ContainsKey($_)) { $a = $filsAvant[$_] }; [pscustomobject]@{ Id = $_; Part = ($filsApres[$_] - $a) / $duree * 100 } } |
      Sort-Object Part -Descending | Select-Object -First 5 | ForEach-Object { Dire ("  {0,6:N1}{1}" -f $_.Part, $(if ($_.Id -eq $premier) { '  (fil principal)' })) }
    $tout = Get-Process | Where-Object { $_.ProcessName -like 'Polyvibe*' -or $_.ProcessName -like 'codex*' -or $_.ProcessName -like 'claude*' }
    foreach ($g in ($tout | Group-Object ProcessName)) { Dire ("  processus {0} : {1}, {2:N0} Mo" -f $g.Name, $g.Count, (($g.Group | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB)) }
  }
  try { $lignes -join "`r`n" | Set-Clipboard; Write-Host "`nLe resultat est copie : il n'y a plus qu'a le coller." } catch { }
}
