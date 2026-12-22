# Stands in for Claude Code in the interface proof of the terminals (#504): it shows a panel, and
# closes it on Escape. The console answers for the cursor on Windows: it is not asked here.
if ([Console]::IsInputRedirected) { exit 0 }
'PROOF-AGENT answered'
'Pick one'
' > 1. First'
'   2. Second'
' Esc to cancel'
while ($true) {
  if ([Console]::ReadKey($true).Key -eq 'Escape') {
    Clear-Host
    'PROOF-AGENT closed'
  }
}
