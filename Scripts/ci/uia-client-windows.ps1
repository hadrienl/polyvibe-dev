# One UI Automation request on a window, from outside its process, as Narrator, voice access, the
# touch keyboard or any program reading the accessibility tree makes it (#756). Run by
# uia-probe-windows.ps1 in Windows PowerShell 5.1, one request per launch of the window, so that
# each request's effect is seen alone. Writes what it got, or its error, as JSON.
#
# Usage: uia-client-windows.ps1 -Request <name> -ProcessId <id> -Output <file.json> [-Marker <text>]
#   handle       AutomationElement.FromHandle on the window, and its own properties
#   focused      the element that has the keyboard (AutomationElement.FocusedElement)
#   point        the element at the window's centre (AutomationElement.FromPoint)
#   children     the window's children (FindAll, TreeScope.Children)
#   descendants  the whole tree (FindAll, TreeScope.Descendants), as #787 reports
#   text         the elements with a text pattern, and the text of the one holding -Marker
param(
  [Parameter(Mandatory)] [string] $Request,
  [Parameter(Mandatory)] [int] $ProcessId,
  [Parameter(Mandatory)] [string] $Output,
  [string] $Marker = 'POLYVIBE-A11Y-LATE'
)

$ErrorActionPreference = 'Stop'
$result = [ordered]@{ request = $Request }
$started = Get-Date

function Describe($element) {
  $current = $element.Current
  "$($current.ControlType.ProgrammaticName -replace '^ControlType\.', '') '$($current.Name)' " +
    "[$($current.ClassName)] pid $($current.ProcessId)"
}

try {
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
  $automation = [System.Windows.Automation.AutomationElement]
  $all = [System.Windows.Automation.Condition]::TrueCondition
  $window = (Get-Process -Id $ProcessId).MainWindowHandle
  $result.window = '0x{0:X}' -f [int64] $window
  switch ($Request) {
    'handle' {
      $root = $automation::FromHandle($window)
      $result.element = Describe $root
      $result.elementProcessId = $root.Current.ProcessId
    }
    'focused' {
      $focused = $automation::FocusedElement
      $result.element = Describe $focused
      $result.elementProcessId = $focused.Current.ProcessId
    }
    'point' {
      $box = $automation::FromHandle($window).Current.BoundingRectangle
      $centre = New-Object System.Windows.Point ($box.X + $box.Width / 2), ($box.Y + $box.Height / 2)
      $under = $automation::FromPoint($centre)
      $result.element = Describe $under
      $result.elementProcessId = $under.Current.ProcessId
    }
    'children' {
      $found = $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Children, $all)
      $result.count = $found.Count
      $result.elements = @($found | Select-Object -First 10 | ForEach-Object { Describe $_ })
    }
    'descendants' {
      $found = $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Descendants, $all)
      $result.count = $found.Count
      $types = @{}
      foreach ($element in $found) {
        $type = $element.Current.ControlType.ProgrammaticName -replace '^ControlType\.', ''
        $types[$type] = 1 + [int] $types[$type]
      }
      $result.controlTypes = $types
      $result.elements = @($found | Select-Object -First 25 | ForEach-Object { Describe $_ })
    }
    'text' {
      $condition = New-Object System.Windows.Automation.PropertyCondition (
        $automation::IsTextPatternAvailableProperty, $true)
      $found = $automation::FromHandle($window).FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
      $result.textElements = $found.Count
      foreach ($element in $found) {
        $pattern = $element.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
        $document = $pattern.DocumentRange.GetText(-1)
        if (-not $document.Contains($Marker)) { continue }
        $result.element = Describe $element
        $result.documentHasMarker = $true
        $result.documentLength = $document.Length
        $selection = $pattern.GetSelection()
        if ($selection.Count -gt 0) {
          $line = $selection[0].Clone()
          $line.ExpandToEnclosingUnit([System.Windows.Automation.Text.TextUnit]::Line)
          $result.caretLine = $line.GetText(-1)
        }
        $markerLine = $pattern.DocumentRange.FindText($Marker, $false, $false)
        if ($null -ne $markerLine) {
          $markerLine.ExpandToEnclosingUnit([System.Windows.Automation.Text.TextUnit]::Line)
          $result.markerLine = $markerLine.GetText(-1)
        }
        break
      }
      if (-not $result.Contains('documentHasMarker')) { $result.documentHasMarker = $false }
    }
    default { throw "unknown request $Request" }
  }
  $result.ok = $true
} catch {
  $exception = $_.Exception
  while ($exception.InnerException) { $exception = $exception.InnerException }
  $result.ok = $false
  $result.error = "$($exception.GetType().Name): $($exception.Message)"
  $result.hresult = '0x{0:X8}' -f $exception.HResult
}
$result.seconds = [Math]::Round(((Get-Date) - $started).TotalSeconds, 2)
$result | ConvertTo-Json -Depth 4 -Compress | Set-Content -Encoding UTF8 -Path $Output
