# A coordinator's children in the sidebar (#914), read by a11y-windows.ps1 with -Children: folded and
# unfolded by a real click on their count, by the keyboard and as Narrator presses a button, then again
# and again while its agent creates others; a child that waits for the user, told by the folded row.
Add-Type -Namespace PolyvibeChildren -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetCursorPos(int x, int y);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
[PolyvibeChildren.Native]::SetProcessDPIAware() | Out-Null

function Get-Names($Report) { @($Report.sidebar | ForEach-Object { $_.name }) -join ',' }
function Find-Elements([string] $Type) {
  # Read first: as an argument, it would be the text of the expression.
  $control = [System.Windows.Automation.ControlType]::$Type
  @((Get-Window 'Polyvibe').FindAll([System.Windows.Automation.TreeScope]::Descendants,
      (New-Object System.Windows.Automation.PropertyCondition $automation::ControlTypeProperty, $control)))
}
function Find-Named([string] $Type, [string] $Pattern) {
  $deadline = (Get-Date).AddSeconds(15)
  while ((Get-Date) -lt $deadline) {
    try {
      $found = Find-Elements $Type | Where-Object { $_.Current.Name -clike $Pattern } | Select-Object -First 1
      if ($found) { return $found }
    } catch { $null = $_ <# Gone while it was read. #> }
    Start-Sleep -Milliseconds 200
  }
  Save-Screen 'failed'
  throw "FAILED: no $Type named $Pattern"
}
# What Narrator is given: the row's label, the button's, and the rows left in the list, of which
# `$Below` can be under its edge.
function Assert-Told([string] $Action, [string] $State, [int] $Count, [int] $Below = 0) {
  $deadline = (Get-Date).AddSeconds(15)
  $rows = @(); $buttons = @()
  while ((Get-Date) -lt $deadline) {
    try {
      $rows = @(Find-Elements 'ListItem' | ForEach-Object { $_.Current.Name } | Where-Object { $_ -cmatch '^(Session |Added |Asker)' })
      $buttons = @(Find-Elements 'Button' | ForEach-Object { $_.Current.Name })
      $first = @($rows | Where-Object { $_ -clike 'Session 1,*' })[0]
      if ($buttons -ccontains $Action -and $first -clike "*, $State" -and
        $rows.Count -le $Count -and $rows.Count -ge $Count - $Below -and
        @($rows | Sort-Object -Unique).Count -eq $rows.Count) {
        Write-Host "OK: a screen reader is given '$first' and '$Action'"
        return
      }
    } catch { $null = $_ <# Gone while it was read. #> }
    Start-Sleep -Milliseconds 300
  }
  Save-Screen 'failed'
  throw "FAILED: no '$Action' or '$State' for $Count rows: $($rows -join ' | ') / $($buttons -join ' | ')"
}
function Invoke-Click($Element, [int] $Times = 1) {
  $place = $Element.Current.BoundingRectangle
  [PolyvibeChildren.Native]::SetCursorPos([int]($place.X + $place.Width / 2), [int]($place.Y + $place.Height / 2)) | Out-Null
  Start-Sleep -Milliseconds 300
  for ($click = 0; $click -lt $Times; $click++) {
    [PolyvibeChildren.Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
    [PolyvibeChildren.Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
  }
}
function New-Child([string] $Name, [bool] $Start) {
  $folder = Join-Path $project $Name
  New-Item -ItemType Directory $folder | Out-Null
  # The command before has been read: there is one file.
  $deadline = (Get-Date).AddSeconds(20)
  while (Test-Path "$reportPath.command") {
    if ((Get-Date) -gt $deadline) { throw "FAILED: a command is not read, before $Name" }
    Start-Sleep -Milliseconds 50
  }
  Ask ('coordinate session_create ' + (ConvertTo-Json -Compress @{
        name = $Name; folder = $folder; mission = 'Wait.'; agent = 'mock'; start = $Start }))
}

# The keyboard is on a session's row, the coordinator's, and stays there.
function Assert-Keyboard([string] $When, [string] $Session = 'Session 1') {
  $met = @()
  $settled = $true
  for ($look = 0; $look -lt 8; $look++) {
    Start-Sleep -Milliseconds 100
    try { $focus = Get-Focus } catch { $focus = @{ role = 'nothing'; name = '' } <# Gone while it was read. #> }
    $told = "$($focus.role) '$($focus.name)'"
    if ($met[-1] -cne $told) { $met += $told }
    # The list has lain its rows out by then.
    if ($look -ge 4 -and $focus.name -cnotlike "$Session,*") { $settled = $false }
  }
  if (-not $settled) {
    Save-Screen 'failed-keyboard'
    throw "FAILED: ${When}, the keyboard is on $($met -join ', then ')"
  }
  if ($met.Count -gt 1) { Write-Host "the keyboard went by $($met -join ', then ')" }
  Write-Host "OK: ${When}, the keyboard is on $Session"
}
# A failure does not keep the parts after it from being looked at: all are told at the end.
$script:problems = @()
function Test-Part([scriptblock] $Part) {
  try { & $Part } catch {
    if ($process.HasExited) { throw }
    Write-Host "$_"
    $script:problems += "$_".Split("`n")[0]
  }
}
# Whatever the part before left: the children shown or folded, the keyboard on the coordinator.
function Set-Children([bool] $Shown) {
  $report = $null
  $deadline = (Get-Date).AddSeconds(10)
  while (-not $report -and (Get-Date) -lt $deadline) {
    try { $report = [System.IO.File]::ReadAllText($reportPath) | ConvertFrom-Json } catch {
      Start-Sleep -Milliseconds 100 <# Read while it is being replaced: read again. #>
    }
  }
  if ($report.sidebar[0].expanded -ne $Shown) {
    $name = if ($Shown) { 'Show Children' } else { 'Hide Children' }
    (Find-Named 'Button' $name).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Expect "$name, for what follows" { param($r) $r.sidebar[0].expanded -eq $Shown }
  }
  (Find-Named 'ListItem' 'Session 1,*').SetFocus()
  Start-Sleep -Milliseconds 300
}

function Test-Children {
  $folded = 'Session 1,Session 4'
  $shown = 'Session 1,Session 2,Session 3,Session 4'
  Expect 'the children are shown under their coordinator' { param($r) (Get-Names $r) -ceq $shown -and $r.sidebar[0].expanded }
  Start-Sleep -Seconds 1
  Save-Screen 'unfolded'
  Assert-Told 'Hide Children' 'Expanded' 4

  Ask 'select Session 4'
  Expect 'another session is on screen' { param($r) $r.selected -ceq 'Session 4' }
  Invoke-Click (Find-Named 'Button' 'Hide Children')
  Expect 'a click on their count folds them, and selects nothing' {
    param($r) (Get-Names $r) -ceq $folded -and $r.selected -ceq 'Session 4' }
  Start-Sleep -Seconds 1
  Save-Screen 'folded'
  Assert-Told 'Show Children' 'Collapsed' 2
  Invoke-Click (Find-Named 'Button' 'Show Children') 3
  Start-Sleep -Seconds 1
  Expect 'three quick clicks end unfolded, and do not open the session' {
    param($r) (Get-Names $r) -ceq $shown -and $r.selected -ceq 'Session 4' }
  Invoke-Click (Find-Named 'Button' 'Hide Children')
  Expect 'one more folds' { param($r) (Get-Names $r) -ceq $folded }

  # The keyboard, on the coordinator's row.
  (Find-Named 'ListItem' 'Session 1,*').SetFocus()
  Start-Sleep -Milliseconds 300
  Send '{RIGHT}'
  Expect 'Right shows them' { param($r) (Get-Names $r) -ceq $shown }
  # Another row is selected: the list would give it the keyboard.
  Assert-Keyboard 'once they are shown'
  Send '{LEFT}'
  Expect 'Left folds them' { param($r) (Get-Names $r) -ceq $folded }
  Assert-Keyboard 'once they are folded'
  # Its menu is in a window of its own: followed by the keyboard.
  Send '+{F10}'
  Start-Sleep -Seconds 1
  Save-Screen 'menu'
  $met = @()
  for ($turn = 0; $turn -lt 14 -and $met[-1] -cne 'Show Children'; $turn++) {
    Send '{UP}'
    Start-Sleep -Milliseconds 200
    $met += (Get-Focus).name
  }
  if ($met[-1] -cne 'Show Children') { throw "FAILED: the row's menu has no Show Children: $($met -join ' | ')" }
  Send '{ENTER}'
  Expect 'Show Children in the row''s menu shows them' { param($r) (Get-Names $r) -ceq $shown }
  Invoke-Click (Find-Named 'Button' 'Hide Children')
  Expect 'folded again by a click' { param($r) (Get-Names $r) -ceq $folded }

  # As Narrator presses it; then the keyboard on a child folded away goes to its coordinator.
  $invoke = [System.Windows.Automation.InvokePattern]::Pattern
  (Find-Named 'Button' 'Show Children').GetCurrentPattern($invoke).Invoke()
  Expect 'a screen reader''s press shows them' { param($r) (Get-Names $r) -ceq $shown }
  Test-Part {
    (Find-Named 'ListItem' 'Session 2,*').SetFocus()
    Assert-Keyboard 'before its row is folded away' 'Session 2'
    (Find-Named 'Button' 'Hide Children').GetCurrentPattern($invoke).Invoke()
    Expect 'and folds them' { param($r) (Get-Names $r) -ceq $folded }
    Assert-Keyboard 'from a child folded away'
    Send '{RIGHT}'
    Expect 'whose Right shows them again' { param($r) (Get-Names $r) -ceq $shown }
  }

  $added = 6
  Test-Part {
    Set-Children $true
    # Again and again, while children are created under it.
    for ($number = 1; $number -le $added; $number++) {
      New-Child "Added $number" $false
      for ($turn = 0; $turn -lt 8; $turn++) {
        Send '{LEFT}{RIGHT}'
        Start-Sleep -Milliseconds 50
      }
    }
    Expect 'the children created meanwhile are all there' {
      param($r)
      $names = @($r.sidebar | ForEach-Object { $_.name })
      $names.Count -eq 4 + $added -and @($names | Sort-Object -Unique).Count -eq 4 + $added -and
        $r.sidebar[0].children.StartsWith("$(2 + $added) ") } 60
    Assert-Keyboard 'after all these folds'
    Start-Sleep -Seconds 1
    Save-Screen 'added'
    # The last row, Session 4, does not fit under them.
    Assert-Told 'Hide Children' 'Expanded' (4 + $added) 1
  }

  Test-Part {
    Set-Children $true
    # One that waits for the user, under a folded coordinator.
    Send '{LEFT}'
    Expect 'folded again' { param($r) (Get-Names $r) -ceq $folded }
    New-Child 'Asker' $true
    Expect 'a child runs, still folded' { param($r) $r.listening -ccontains 'Asker' -and (Get-Names $r) -ceq $folded } 90
    Ask 'ask Asker'
    Expect 'the folded row says that a child waits' {
      param($r) $r.waiting -ccontains 'Asker' -and $r.sidebar[0].children -ceq '1 needs you' }
    Start-Sleep -Seconds 1
    Save-Screen 'needs-you'
    Assert-Told 'Show Children' 'Collapsed' 2
  }
  if ($process.HasExited) { throw "The application ended, exit code $($process.ExitCode)" }
  if ($script:problems) { throw "$($script:problems.Count) part(s) failed:`n$($script:problems -join "`n")" }
}
