# What Polyvibe's fields do of what is typed in them (#887), read by a11y-windows.ps1 with -Fields:
# real keys, one by one then fast, in the middle of the text, over a selection, pasted, undone, on
# several lines, with a dead key. After each step the text and the caret are read from the control by
# UI Automation, at once and once the window has settled: a field written over by its own window
# loses either.
Add-Type -Namespace PolyvibeFields -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr GetForegroundWindow();
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr LoadKeyboardLayoutW(string layout, uint flags);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool PostMessageW(System.IntPtr window, uint message, System.IntPtr wparam, System.IntPtr lparam);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern void keybd_event(byte key, byte scan, uint flags, System.UIntPtr extra);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern uint MapVirtualKeyW(uint code, uint type);
'@
$script:failures = @()
$pattern = [System.Windows.Automation.TextPattern]::Pattern
$start = [System.Windows.Automation.Text.TextPatternRangeEndpoint]::Start
$end = [System.Windows.Automation.Text.TextPatternRangeEndpoint]::End

function Find-Control([string] $Title, [string] $Name, [string] $Type) {
  # Read first: as an argument, it would be the text of the expression.
  $control = [System.Windows.Automation.ControlType]::$Type
  $condition = New-Object System.Windows.Automation.AndCondition @(
    (New-Object System.Windows.Automation.PropertyCondition $automation::NameProperty, $Name),
    (New-Object System.Windows.Automation.PropertyCondition $automation::ControlTypeProperty, $control))
  $deadline = (Get-Date).AddSeconds(20)
  while ((Get-Date) -lt $deadline) {
    try {
      $window = Get-Window $Title
      $found = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
      if ($found) {
        [PolyvibeFields.Native]::SetForegroundWindow([IntPtr] $window.Current.NativeWindowHandle) | Out-Null
        return $found
      }
    } catch { $null = $_ <# The window is not there yet. #> }
    Start-Sleep -Milliseconds 200
  }
  Save-Screen 'failed-missing'
  if ($process.HasExited) { throw ("FAILED: the application ended, exit code 0x{0:X8}, before $Name in $Title" -f $process.ExitCode) }
  try {
    foreach ($element in (Get-Window $Title).FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)) {
      Write-Host "  $($element.Current.ControlType.ProgrammaticName) `"$($element.Current.Name)`""
    }
  } catch { Write-Host "The controls of ${Title} could not be read: $_" }
  throw "FAILED: no $Type named $Name in $Title"
}
function Invoke-Control([string] $Title, [string] $Name) {
  (Find-Control $Title $Name 'Button').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Seconds 1
}
function ConvertTo-Lines([string] $Text) { $Text.Replace("`r`n", "`n").Replace("`r", "`n") }

# The text with its caret, "a|b", or its selection, "a[b]c".
function Read-Field($Field) {
  $text = ConvertTo-Lines $Field.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value
  $pattern = $Field.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
  $selection = $pattern.GetSelection()[0]
  $before = $pattern.DocumentRange.Clone()
  $before.MoveEndpointByRange($end, $selection, $start)
  $from = [Math]::Min((ConvertTo-Lines $before.GetText(-1)).Length, $text.Length)
  $length = [Math]::Min((ConvertTo-Lines $selection.GetText(-1)).Length, $text.Length - $from)
  if ($length -eq 0) { return $text.Insert($from, '|') }
  $text.Substring(0, $from) + '[' + $text.Substring($from, $length) + ']' + $text.Substring($from + $length)
}
function Send-Slowly([string] $Text) {
  foreach ($letter in $Text.ToCharArray()) { Send "$letter"; Start-Sleep -Milliseconds 130 }
}
# The key of the acute accent, then "e", on the keyboard of the United States-International: what
# SendKeys cannot send. The keyboard before is put back.
function Send-DeadKey {
  $window = [PolyvibeFields.Native]::GetForegroundWindow()
  foreach ($layout in '00020409', '00000409') {
    $keyboard = [PolyvibeFields.Native]::LoadKeyboardLayoutW($layout, 0)
    # WM_INPUTLANGCHANGEREQUEST.
    [PolyvibeFields.Native]::PostMessageW($window, 0x50, [IntPtr]::Zero, $keyboard) | Out-Null
    Start-Sleep -Milliseconds 500
    if ($layout -eq '00000409') { return }
    foreach ($key in 0xDE, 0x45) {
      $scan = [byte] [PolyvibeFields.Native]::MapVirtualKeyW($key, 0)
      [PolyvibeFields.Native]::keybd_event($key, $scan, 0, [UIntPtr]::Zero)
      [PolyvibeFields.Native]::keybd_event($key, $scan, 2, [UIntPtr]::Zero)
      Start-Sleep -Milliseconds 100
    }
    Start-Sleep -Milliseconds 300
  }
}
# `$Lines`: the key that starts a line. `$Model`: where the report has the model's text.
function Test-Field([string] $What, [string] $Title, [string] $Name, [string] $Lines, [string] $Model) {
  $field = Find-Control $Title $Name 'Edit'
  $field.SetFocus()
  Start-Sleep -Milliseconds 300
  Send '^a{DEL}'
  $acute = [string][char]0xE9
  $text = "${acute}one two 2 three"
  $steps = @(
    @('typed one by one', { Send-Slowly 'one three' }, 'one three|'),
    @('the caret moved', { Send '{LEFT 5}' }, 'one |three'),
    @('typed in the middle', { Send-Slowly 'two ' }, 'one two |three'),
    @('typed fast in the middle', { Send 'and a half ' }, 'one two and a half |three'),
    @('a part selected', { Send '+{LEFT 11}' }, 'one two [and a half ]three'),
    @('typed over it', { Send '2 ' }, 'one two 2 |three'),
    @('cut', { Send '+{LEFT 2}^x' }, 'one two |three'),
    @('pasted twice', { Send '^v'; Start-Sleep -Milliseconds 200; Send '^v' }, 'one two 2 2 |three'),
    @('undone', { Send '^z' }, 'one two 2 three'),
    @('a dead key', { Send '{HOME}'; Send-DeadKey }, "$acute|one two 2 three"))
  if ($Lines) {
    $steps += , @('a line started', { Send "{END}$Lines"; Send 'last' }, "$text`nlast|")
    $steps += , @('typed on the first one', { Send '{UP}{HOME}'; Send 'x ' }, "x |$text`nlast")
    $text = "x $text`nlast"
  }
  foreach ($step in $steps) {
    & $step[1]
    $wanted = $step[2]
    $read = ''
    foreach ($time in 1, 2) {
      $deadline = (Get-Date).AddSeconds(4)
      while ((Get-Date) -lt $deadline) {
        $read = Read-Field $field
        if ($read -ceq $wanted -or $read.Replace('|', '') -ceq $wanted) { break }
        Start-Sleep -Milliseconds 50
      }
      # A layout can come late, and write the field again.
      Start-Sleep -Milliseconds 400
      $read = Read-Field $field
    }
    if ($read -cne $wanted -and $read.Replace('|', '') -cne $wanted) {
      Save-Screen "failed-$($script:failures.Count)"
      $script:failures += "$What, $($step[0]): `"$read`", not `"$wanted`"".Replace("`n", '\n')
      Write-Host "FAILED: $($script:failures[-1])"
      return
    }
  }
  if ($Model) {
    try { Expect "the model has the text of $What" { param($r) $r.$Model -ceq $text } 5 }
    catch {
      $script:failures += "${What}: the model has another text"
      Write-Host $_
      return
    }
  }
  Write-Host "OK: $What"
}

function Test-Fields {
  Test-Field 'the sidebar''s search' 'Polyvibe' 'Search sessions'
  Send '^a{DEL}'

  Send '^+n'
  Expect 'the draft opens' { param($r) $r.stage -eq 'draft' -and $r.promptFocused }
  Test-Field 'a new session''s prompt' 'Polyvibe' 'Initial prompt' '+{ENTER}' 'prompt'
  Test-Field 'a new session''s name' 'Polyvibe' 'Session name'
  Send '{ESC}'
  Expect 'the draft closes' { param($r) $r.stage -eq 'none' }

  Ask 'page conversation'
  Invoke-Control 'Settings' 'Create My Theme'
  Test-Field 'a theme''s description' 'Settings' 'Describe the theme you want' '{ENTER}' 'themePrompt'
  Save-Screen 'theme'

  Ask 'page templates'
  Expect 'the templates'' page' { param($r) $r.settingsPage -eq 'templates' }
  Invoke-Control 'Settings' 'New Template'
  Test-Field 'a template''s name' 'Settings' 'Name'
  Test-Field 'a template''s prompt' 'Settings' 'Prompt' '{ENTER}'
  Save-Screen 'template'

  Ask 'page worktrees'
  Expect 'the worktrees'' page' { param($r) $r.settingsPage -eq 'worktrees' }
  Test-Field 'the worktrees'' path' 'Settings' 'Path'

  Ask 'page avatars'
  Expect 'the avatars'' page' { param($r) $r.settingsPage -eq 'avatars' }
  Invoke-Control 'Settings' 'Create a New Avatar, collapsed'
  Test-Field 'an avatar''s description' 'Settings' 'Description' '{ENTER}'

  if ($script:failures) { throw "FAILED: fields written over`n$($script:failures -join "`n")" }
  Write-Host 'OK: every field keeps its text, its caret and its selection'
}
