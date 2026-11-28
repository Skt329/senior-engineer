# Invoke-OpenCodeTask.ps1
# Starts one OpenCode run for Claude Code and prints a short summary.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File <plugin>\opencode\Invoke-OpenCodeTask.ps1 -Brief <file> -Title "<title>"
#
# Optional: -Agent se-worker|se-reader, -Model provider/model[#variant],
# -Session <id> (follow up in the same OpenCode session), -Repo <path>,
# -TimeoutMinutes <n>, -Archive.
#
# The run uses `opencode run --standalone --format json` and never --auto, so
# any OpenCode rule that would ask is rejected inside the run. Only one
# se-worker writes to a repository at a time (a lock in the git directory).
# Output goes to files, not pipes, so a process left behind by the run cannot
# keep the wrapper waiting. Raw events, stderr, and the summary are kept in
# %LOCALAPPDATA%\senior-engineer\opencode-runs\<stamp>-<title>-<id>.
#
# Exit codes: 0 done, 1 blocked, partial, unreported, or failed (also when
# PowerShell rejects a parameter), 2 timeout, 3 delegation is off, 4 OpenCode
# CLI not found, 5 another worker holds the lock, 6 bad arguments.
# Keep this file ASCII-only.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)] [string] $Brief,
    [Parameter(Mandatory = $true)] [string] $Title,
    [ValidateSet('se-worker', 'se-reader')] [string] $Agent = 'se-worker',
    [string] $Model = '',
    [string] $Session = '',
    [string] $Repo = '',
    [ValidateRange(1, 240)] [int] $TimeoutMinutes = 30,
    [switch] $Archive,
    [string] $RunRoot = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$global:LASTEXITCODE = 0

$pluginRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path (Join-Path $PSScriptRoot 'lib') 'OpenCodeTools.psm1') -Force -DisableNameChecking
Import-Module (Join-Path (Join-Path (Join-Path $pluginRoot 'hooks') 'scripts') 'lib/OpenCodeState.psm1') -Force -DisableNameChecking

try { [Console]::OutputEncoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false } catch { Write-Verbose 'Console encoding could not be set.' }
$utf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
$onWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)

function Stop-Run {
    param([int] $Code, [string] $Message)
    Write-Output $Message
    exit $Code
}

function Invoke-Quiet {
    # Runs a native command and returns its stdout lines. Windows PowerShell
    # 5.1 turns native stderr into terminating errors under 'Stop', so the
    # preference is relaxed for the call.
    param([scriptblock] $Command)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { return @(& $Command 2>$null | ForEach-Object { [string]$_ }) }
    finally { $ErrorActionPreference = $previous }
}

function Read-SharedText {
    # Reads a file another process may still hold open.
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
    try {
        $reader = New-Object -TypeName System.IO.StreamReader -ArgumentList $stream, $utf8
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    }
    finally { $stream.Dispose() }
}

function Get-ProcessStamp {
    # Start time of a running process as text, or '' when it is not running.
    param([int] $ProcessId)
    if ($ProcessId -le 0) { return '' }
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return '' }
    try { return $process.StartTime.ToUniversalTime().ToString('o') } catch { return 'unknown' }
}

function Test-LockAlive {
    # A lock is alive while its wrapper or its OpenCode process still runs,
    # judged by process ID and start time so a reused ID does not count.
    param($Lock)
    foreach ($pair in @(@('pid', 'pidStart'), @('childPid', 'childStart'))) {
        $idProperty = $Lock.PSObject.Properties[$pair[0]]
        $startProperty = $Lock.PSObject.Properties[$pair[1]]
        if ($null -eq $idProperty -or $null -eq $startProperty) { continue }
        $stamp = Get-ProcessStamp -ProcessId ([int]$idProperty.Value)
        if ($stamp.Length -gt 0 -and ($stamp -eq [string]$startProperty.Value -or $stamp -eq 'unknown')) { return $true }
    }
    return $false
}

function Write-Lock {
    param([string] $Path, [hashtable] $Data, [switch] $CreateNew)
    $json = ConvertTo-Json -InputObject $Data -Compress
    $bytes = $utf8.GetBytes($json)
    $mode = [System.IO.FileMode]::Create
    if ($CreateNew) { $mode = [System.IO.FileMode]::CreateNew }
    $stream = [System.IO.File]::Open($Path, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}

# 1. Mode -----------------------------------------------------------------
$mode = Get-OpenCodeMode
if ($mode.Effective -eq 'off') {
    Stop-Run -Code 3 -Message ('Not started. ' + (Format-OpenCodeMode -State $mode) + ' The user can change it with /opencode-mode ask or /opencode-mode on.')
}

# 2. Arguments --------------------------------------------------------------
if (-not (Test-Path -LiteralPath $Brief -PathType Leaf)) {
    Stop-Run -Code 6 -Message ('Not started. Brief file not found: ' + $Brief)
}
$briefPath = (Resolve-Path -LiteralPath $Brief).Path
if ([string]::IsNullOrWhiteSpace($Repo)) { $Repo = (Get-Location).Path }
if (-not (Test-Path -LiteralPath $Repo -PathType Container)) {
    Stop-Run -Code 6 -Message ('Not started. Repository folder not found: ' + $Repo)
}
$Repo = (Resolve-Path -LiteralPath $Repo).Path
$Model = $Model.Trim()
$Session = $Session.Trim()
# Characters a shell or cmd.exe could act on never reach the command line.
$safeTitle = ($Title -replace '["&|<>^%!`\r\n]', ' ').Trim()
if ($safeTitle.Length -eq 0) {
    Stop-Run -Code 6 -Message 'Not started. -Title is empty.'
}
if ($Model.Length -gt 0 -and $Model -notmatch '^[A-Za-z0-9][A-Za-z0-9._/#:-]*$') {
    Stop-Run -Code 6 -Message ('Not started. -Model must look like provider/model or provider/model#variant: ' + $Model)
}
if ($Model.Length -gt 0 -and -not (Test-OpenCodeModelAllowed -Model $Model)) {
    Stop-Run -Code 6 -Message ('Not started. Model ' + $Model + ' is not on the allowed list. Use anthropic/claude-sonnet-5-5 or anthropic/claude-haiku-5-5; Opus needs SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1, other models need SENIOR_ENGINEER_OPENCODE_MODELS.')
}
if ($Session.Length -gt 0 -and $Session -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
    Stop-Run -Code 6 -Message ('Not started. -Session must be an OpenCode session ID such as ses_abc123: ' + $Session)
}

$gitDir = ''
$gitOutput = @(Invoke-Quiet { git -C $Repo rev-parse --absolute-git-dir })
if ($global:LASTEXITCODE -eq 0 -and $gitOutput.Count -gt 0) { $gitDir = $gitOutput[0].Trim() }
if ($Agent -eq 'se-worker' -and $gitDir.Length -eq 0) {
    Stop-Run -Code 6 -Message ('Not started. se-worker needs a git repository so its changes can be reviewed with git diff: ' + $Repo)
}

# 3. CLI ------------------------------------------------------------------
$cli = Resolve-OpenCodeCli
if ($null -eq $cli) {
    Stop-Run -Code 4 -Message 'Not started. OpenCode CLI not found. Install the OpenCode desktop app or CLI, or set OPENCODE_CLI to the full path of opencode-cli.exe.'
}

# 4. Lock (writers only) -----------------------------------------------------
$lockPath = ''
$lockData = $null
if ($Agent -eq 'se-worker') {
    $lockPath = Join-Path $gitDir 'senior-engineer-opencode.lock'
    $lockData = @{ pid = $PID; pidStart = (Get-ProcessStamp -ProcessId $PID); title = $safeTitle; started = (Get-Date).ToString('o') }
    $acquired = $false
    for ($attempt = 0; $attempt -lt 2 -and -not $acquired; $attempt++) {
        try {
            Write-Lock -Path $lockPath -Data $lockData -CreateNew
            $acquired = $true
        }
        catch [System.IO.IOException] {
            $holder = $null
            try { $holder = ConvertFrom-Json -InputObject (Read-SharedText -Path $lockPath) } catch { $holder = $null }
            if ($null -ne $holder -and (Test-LockAlive -Lock $holder)) {
                $holderTitle = ''
                if ($null -ne $holder.PSObject.Properties['title']) { $holderTitle = [string]$holder.title }
                Stop-Run -Code 5 -Message ('Not started. Another OpenCode worker is running in this repository: ' + $holderTitle + '. Wait for it to finish.')
            }
            # The lock is stale: its wrapper and its OpenCode process are gone.
            Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $acquired) {
        Stop-Run -Code 5 -Message ('Not started. Could not take the lock ' + $lockPath + '.')
    }
}

$exitCode = 1
try {
    # 5. Run folder ---------------------------------------------------------
    if ([string]::IsNullOrWhiteSpace($RunRoot)) {
        $RunRoot = Join-Path (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'senior-engineer') 'opencode-runs'
    }
    $slug = ($safeTitle.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($slug.Length -gt 40) { $slug = $slug.Substring(0, 40).Trim('-') }
    if ($slug.Length -eq 0) { $slug = 'run' }
    $runDir = Join-Path $RunRoot ((Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + $slug + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 6))
    $null = New-Item -ItemType Directory -Path $runDir -Force
    $briefCopy = Join-Path $runDir 'brief.md'
    Copy-Item -LiteralPath $briefPath -Destination $briefCopy -Force
    $eventsPath = Join-Path $runDir 'events.jsonl'
    $stderrPath = Join-Path $runDir 'stderr.log'
    $stdinPath = Join-Path $runDir 'stdin.txt'
    [System.IO.File]::WriteAllText($stdinPath, '', $utf8)

    # 6. Command line -------------------------------------------------------
    $arguments = @('run', '--standalone', '--format', 'json', '--agent', $Agent, '--title', ('claude: ' + $safeTitle), '--file', $briefCopy)
    if ($Model.Length -gt 0) { $arguments += @('--model', $Model) }
    if ($Session.Length -gt 0) { $arguments += @('--session', $Session) }
    if ($Archive) { $arguments += '--archived' }
    $arguments += 'Execute the attached brief exactly as written. End with the report format from your agent instructions.'

    $gcloudConfig = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_GCLOUD_CONFIG')
    $previousGcloud = [Environment]::GetEnvironmentVariable('CLOUDSDK_ACTIVE_CONFIG_NAME')
    if (-not [string]::IsNullOrWhiteSpace($gcloudConfig)) {
        [Environment]::SetEnvironmentVariable('CLOUDSDK_ACTIVE_CONFIG_NAME', $gcloudConfig)
    }

    # 7. Run ----------------------------------------------------------------
    $started = Get-Date
    try {
        $process = Start-Process -FilePath $cli -ArgumentList (Join-ProcessArguments -Arguments $arguments) -WorkingDirectory $Repo -NoNewWindow -PassThru -RedirectStandardInput $stdinPath -RedirectStandardOutput $eventsPath -RedirectStandardError $stderrPath
    }
    finally {
        [Environment]::SetEnvironmentVariable('CLOUDSDK_ACTIVE_CONFIG_NAME', $previousGcloud)
    }
    $null = $process.Handle  # keeps the exit code readable after the process ends
    if ($null -ne $lockData) {
        $lockData.childPid = $process.Id
        $lockData.childStart = Get-ProcessStamp -ProcessId $process.Id
        Write-Lock -Path $lockPath -Data $lockData
    }
    $timedOut = -not $process.WaitForExit($TimeoutMinutes * 60 * 1000)
    if ($timedOut) {
        if ($onWindows) { $null = Invoke-Quiet { taskkill.exe /PID $process.Id /T /F } }
        else { try { $process.Kill() } catch { Write-Verbose 'The process had already exited.' } }
        $null = $process.WaitForExit(15000)
    }
    $processExit = -1
    if (-not $timedOut) { $processExit = $process.ExitCode }
    $elapsed = (Get-Date) - $started

    $stdout = Read-SharedText -Path $eventsPath
    $stderr = Read-SharedText -Path $stderrPath

    # 8. Summary ------------------------------------------------------------
    $summary = ConvertTo-OpenCodeRunSummary -Lines ($stdout -split "`r?`n") -ExitCode $processExit -TimedOut $timedOut

    $gitStatus = @()
    if ($gitDir.Length -gt 0) { $gitStatus = @(Invoke-Quiet { git -C $Repo status --short }) }
    $stderrTail = @()
    if ($stderr.Trim().Length -gt 0) { $stderrTail = @(($stderr.Trim() -split "`r?`n") | Select-Object -Last 8) }

    $duration = ('{0}m {1}s' -f [int][Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds)
    $markdown = Format-OpenCodeRunSummary -Summary $summary -Title $safeTitle -Agent $Agent -Model $Model -Duration $duration -RunDirectory $runDir -GitStatus $gitStatus -StdErrTail $stderrTail

    $record = [ordered]@{
        title     = $safeTitle
        agent     = $Agent
        model     = $Model
        repo      = $Repo
        started   = $started.ToString('o')
        seconds   = [Math]::Round($elapsed.TotalSeconds, 1)
        status    = $summary.Status
        sessionId = $summary.SessionId
        cost      = $summary.Cost
        tokens    = $summary.Tokens
        rejected  = $summary.Rejected
        files     = $summary.FilesTouched
        commands  = $summary.Commands
        final     = $summary.FinalText
        gitStatus = $gitStatus
    }
    [System.IO.File]::WriteAllText((Join-Path $runDir 'summary.json'), (ConvertTo-Json -InputObject $record -Depth 6), $utf8)
    [System.IO.File]::WriteAllText((Join-Path $runDir 'summary.md'), $markdown, $utf8)

    Write-Output $markdown

    if ($summary.Status -eq 'timeout') { $exitCode = 2 }
    elseif ($summary.Status -eq 'done') { $exitCode = 0 }
    else { $exitCode = 1 }
}
finally {
    if ($lockPath.Length -gt 0 -and (Test-Path -LiteralPath $lockPath)) {
        try {
            $current = ConvertFrom-Json -InputObject (Read-SharedText -Path $lockPath)
            if ($null -ne $current.PSObject.Properties['pid'] -and [int]$current.pid -eq $PID) { Remove-Item -LiteralPath $lockPath -Force }
        }
        catch {
            Write-Verbose ('Could not clear the lock: ' + $_.Exception.Message)
        }
    }
}
exit $exitCode
