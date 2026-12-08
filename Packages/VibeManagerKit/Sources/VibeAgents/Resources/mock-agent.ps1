# Minimal stand-in for a coding agent CLI, on Windows: mock-agent.sh in PowerShell (#487).
# It exists so Polyvibe can exercise launching, streaming and resuming without Claude, Codex, an
# account or a network call. Run as `powershell.exe -NoProfile -ExecutionPolicy Bypass -File`.
#
# The same options as mock-agent.sh:
#   --version, --model <m>, --resume <id>, --prompt <text>, --prompt-from-stdin, --fail <code>
#   --hold               stay alive, and echo every line typed as "echo: <line>"
#   --session-id <id>    the resume identifier to print, instead of one made from the clock
#   --transcript-dir <d> write the conversation to <d>\<identifier>.jsonl, as Claude Code does
#   --spawn-child        start a child that outlives nothing but its job, and print its pid
# `--flood`, `--ignore-sigterm` and `--ignore-sighup` are accepted and do nothing: Windows has no
# signals, and the scenarios that flood a terminal are the Mac's until ConPTY (#501).
#
# While holding, `run:<command>` runs the command through `cmd.exe` and prints its output then
# `run-exit: <status>`; `!<command>` runs it as Claude Code's shell does; `event:<Name> <json>`
# reports exactly that event; an answer (`y`, `a`, `n`, `option <n>`, `options <n,m>`,
# `text <words>`) prints `answer: <line>` and reports `PostToolUse`. With VIBE_AGENT_ACTIVITY_LOG
# set, activity is reported as the hooks of a real CLI do (#45).

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)

function Report([string]$name, [string]$payload = '') {
  $log = $env:VIBE_AGENT_ACTIVITY_LOG
  if ($log) {
    $stamp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    [System.IO.File]::AppendAllText($log, "$name`t$stamp`t$payload`n")
  }
}

$model = 'mock-fast'
$prompt = ''
$resume = ''
$sessionId = ''
$exitCode = 0
$hold = $false
$spawnChild = $false
$transcriptDir = ''
$transcript = ''

$index = 0
while ($index -lt $args.Count) {
  $argument = [string]$args[$index]
  $value = if ($index + 1 -lt $args.Count) { [string]$args[$index + 1] } else { '' }
  switch -CaseSensitive ($argument) {
    '--version' { [Console]::Out.WriteLine('mock-agent 1.0.0'); exit 0 }
    '--model' { $model = $value; $index += 2 }
    '--resume' { $resume = $value; $index += 2 }
    '--prompt' { $prompt = $value; $index += 2 }
    '--prompt-from-stdin' { $prompt = [Console]::In.ReadToEnd().TrimEnd("`r", "`n"); $index += 1 }
    '--fail' { $exitCode = if ($value) { [int]$value } else { 1 }; $index += 2 }
    '--hold' { $hold = $true; $index += 1 }
    '--flood' { $index += 2 }
    '--ignore-sigterm' { $index += 1 }
    '--ignore-sighup' { $index += 1 }
    '--spawn-child' { $spawnChild = $true; $index += 1 }
    '--session-id' { $sessionId = $value; $index += 2 }
    '--transcript-dir' { $transcriptDir = $value; $index += 2 }
    default { $index += 1 }
  }
}

function Say([string]$text) { [Console]::Out.WriteLine($text); [Console]::Out.Flush() }

if ($resume) {
  $identifier = $resume
  Say "mock-session-id: $resume"
  Say 'Resuming mock session.'
} elseif ($sessionId) {
  $identifier = $sessionId
  Say "mock-session-id: $sessionId"
  Say 'Starting mock session.'
} else {
  $identifier = "mock-$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())-$PID"
  Say "mock-session-id: $identifier"
  Say 'Starting mock session.'
}

if ($transcriptDir) {
  New-Item -ItemType Directory -Force -Path $transcriptDir | Out-Null
  $transcript = Join-Path $transcriptDir "$identifier.jsonl"
}

# One line of a Claude Code transcript: `user` or `assistant`, and its text.
function Converse([string]$role, [string]$text, [string]$suffix) {
  if (-not $transcript) { return }
  $stamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
  $lineId = "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())-$PID-$suffix"
  if ($role -eq 'user') {
    $record = [ordered]@{
      type = 'user'; uuid = "u-$lineId"; timestamp = $stamp
      message = [ordered]@{ role = 'user'; content = $text }
    }
  } else {
    $record = [ordered]@{
      type = 'assistant'; uuid = "a-$lineId"; timestamp = $stamp
      message = [ordered]@{ role = 'assistant'; content = @([ordered]@{ type = 'text'; text = $text }) }
    }
  }
  $line = ConvertTo-Json -InputObject $record -Compress -Depth 6
  [System.IO.File]::AppendAllText($transcript, "$line`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Run([string]$command) {
  $comspec = if ($env:ComSpec) { $env:ComSpec } else { "$env:SystemRoot\System32\cmd.exe" }
  $output = & $comspec /d /s /c "$command" 2>&1 | Out-String
  return @{ Output = $output.TrimEnd("`r", "`n"); Status = $LASTEXITCODE }
}

Report 'SessionStart'
Say "model: $model"
Say "cwd: $((Get-Location).Path)"

if ($prompt) {
  Say "prompt: $prompt"
  Converse 'user' $prompt '0'
  Converse 'assistant' "Mock received: $prompt" '0'
}

if ($spawnChild) {
  $ping = "$env:SystemRoot\System32\PING.EXE"
  $child = Start-Process -FilePath $ping -ArgumentList '-n', '3600', '127.0.0.1' -NoNewWindow -PassThru
  Say "mock-child: $($child.Id)"
}

if ($hold) {
  Say 'Holding.'
  $count = 0
  while ($true) {
    $typed = [Console]::In.ReadLine()
    if ($null -eq $typed) { break }
    # A prompt pasted by the conversation view arrives between the brackets of a paste.
    $line = $typed -replace "$([char]27)\[20[01]~", ''
    $count += 1
    if ($typed.StartsWith('!')) {
      $command = $typed.Substring(1)
      Converse 'user' "<bash-input>$command</bash-input>" "$count"
      $result = Run $command
      Say $result.Output
      Converse 'user' "<bash-stdout>$($result.Output)</bash-stdout><bash-stderr></bash-stderr>" "$count-out"
      continue
    }
    if ($line.StartsWith('event:')) {
      $named = $line.Substring(6)
      $space = $named.IndexOf(' ')
      if ($space -ge 0) { Report ($named.Substring(0, $space)) ($named.Substring($space + 1)) }
      else { Report $named }
    } elseif ($line -ceq 'y' -or $line -ceq 'a' -or $line -ceq 'n' -or $line.StartsWith('option ') -or
      $line.StartsWith('options ') -or $line.StartsWith('text ')) {
      Say "answer: $line"
      Report 'PostToolUse'
    } elseif ($line.StartsWith('run:')) {
      $result = Run $line.Substring(4)
      if ($result.Output) { Say $result.Output }
      Say "run-exit: $($result.Status)"
    } else {
      Report 'UserPromptSubmit'
      Say "echo: $line"
      Converse 'user' $line "$count"
      Converse 'assistant' "echo: $line" "$count"
      Report 'Stop'
    }
  }
}

Report 'SessionEnd'
Say 'Mock agent finished.'
exit $exitCode
