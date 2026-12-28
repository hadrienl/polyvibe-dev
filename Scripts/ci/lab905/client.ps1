# Lab #905: a UI Automation client, as Narrator or voice access is one, asking without a pause.
param([int] $Id, [int] $Handle, [string] $Log)
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
$A = [System.Windows.Automation.AutomationElement]
$count = 0; $failed = 0; $events = 0
$items = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
$random = New-Object Random
try {
  $root = $A::FromHandle([IntPtr] $Handle)
  $handler = [System.Windows.Automation.StructureChangedEventHandler] { param($sender, $e) $script:events += 1 }
  [System.Windows.Automation.Automation]::AddStructureChangedEventHandler($root, 'Subtree', $handler)
} catch { Add-Content $Log "handler: $($_.Exception.Message)" }
while (Get-Process -Id $Id -ErrorAction SilentlyContinue) {
  try {
    foreach ($row in $root.FindAll('Descendants', $items)) {
      $null = $row.Current.Name; $null = $row.Current.BoundingRectangle; $null = $row.Current.IsOffscreen
      $null = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($row)
      $null = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetFirstChild($row)
    }
    $null = $A::FocusedElement.Current.Name
    $null = $A::FromPoint((New-Object System.Windows.Point((30 + $random.Next(230)), (150 + $random.Next(500))))).Current.Name
  } catch { $failed += 1 }
  $count += 1
  if ($count % 5 -eq 0) { Set-Content $Log "rounds $count, failed $failed, events $events" }
}
Set-Content $Log "rounds $count, failed $failed, events $events, ended"
