# opencode-gate.ps1
# PreToolUse hook for Bash and PowerShell commands that mention OpenCode.
# hooks.json starts it with the filter *pen*ode*, which matches both
# "opencode" and "OpenCode" whatever the filter's case rules are. This script
# parses the command with ShellParser (the same parser the shell guard uses,
# so bash -c, cmd /c, powershell -Command, and wrapper words are followed),
# judges every program the command runs, and returns the strictest result.
# A command that only mentions OpenCode in text, such as a path or a commit
# message, gets no decision.
#
# opencode/Invoke-OpenCodeTask.ps1 (the only way Claude Code starts a run):
#   mode off -> deny, mode ask -> ask, mode on (not expired) -> no decision.
#   Agents other than se-worker and se-reader are denied, and so are models
#   outside the allowlist (Test-OpenCodeModelAllowed). The wrapper checks the
#   model again after PowerShell binds it.
# Set-OpenCodeMode.ps1, Install-OpenCodeConfig.ps1, and any command that
# touches opencode-mode.json ask.
# The OpenCode CLI (opencode, opencode-cli, opencode-ai, also through
# Start-Process, npx, bunx, or pnpx): run and --auto are denied, auth export is
# denied, commands that change OpenCode's config or data ask, read-only
# commands pass. A call through a variable, such as & $cli run, is not seen.
# Keep this file ASCII-only.

[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path (Join-Path $PSScriptRoot 'lib') 'HookIO.psm1') -Force -DisableNameChecking
Import-Module (Join-Path (Join-Path $PSScriptRoot 'lib') 'ShellParser.psm1') -Force -DisableNameChecking
Import-Module (Join-Path (Join-Path $PSScriptRoot 'lib') 'OpenCodeState.psm1') -Force -DisableNameChecking

$script:CliNames = @('opencode', 'opencode-cli', 'opencode-ai')
$script:Launchers = @('npx', 'bunx', 'pnpx')
$script:StartProcess = @('start-process', 'saps', 'start')

function New-GateDecision {
    param([string] $Decision, [string] $Reason = '')
    return [pscustomobject]@{ Decision = $Decision; Reason = $Reason }
}

function Get-Rank {
    param([string] $Decision)
    if ($Decision -eq 'deny') { return 2 }
    if ($Decision -eq 'ask') { return 1 }
    return 0
}

function Get-NamedArgument {
    # Value of a PowerShell named argument in a token list: -Model x,
    # -Model:x, or a prefix of at least MinPrefix letters such as -M x.
    param([string[]] $Tokens, [string] $Name, [int] $MinPrefix = 2)
    for ($k = 0; $k -lt $Tokens.Count; $k++) {
        $match = [regex]::Match($Tokens[$k], '^-([A-Za-z]+)(?::(.*))?$')
        if (-not $match.Success) { continue }
        $given = $match.Groups[1].Value
        if ($given.Length -lt $MinPrefix -or -not $Name.StartsWith($given, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($match.Groups[2].Success) { return $match.Groups[2].Value }
        if (($k + 1) -lt $Tokens.Count) { return $Tokens[$k + 1] }
        return ''
    }
    return ''
}

function Get-ScriptCall {
    # When a program call runs a .ps1 script, returns its lower-case file
    # name and its arguments: & path.ps1 args, .\path.ps1 args, or
    # powershell|pwsh [options] -File path.ps1 args.
    param($Call)
    if ($Call.Program.EndsWith('.ps1')) {
        return [pscustomobject]@{ Name = $Call.Program; Args = [string[]]$Call.Args }
    }
    if (@('powershell', 'pwsh') -contains $Call.Program) {
        $tokens = [string[]]$Call.Args
        for ($k = 0; $k -lt $tokens.Count - 1; $k++) {
            if ($tokens[$k] -imatch '^-f(i|il|ile)?$') {
                $rest = @()
                if (($k + 2) -le ($tokens.Count - 1)) { $rest = $tokens[($k + 2)..($tokens.Count - 1)] }
                return [pscustomobject]@{ Name = (ConvertTo-ProgramName -Token $tokens[$k + 1]); Args = [string[]]$rest }
            }
        }
    }
    return $null
}

function Get-CliCall {
    # When a program call starts the OpenCode CLI, returns its arguments.
    param($Call)
    if ($script:CliNames -contains $Call.Program) {
        return [string[]]$Call.Args
    }
    $tokens = [string[]]$Call.Args
    if ($script:Launchers -contains $Call.Program) {
        for ($k = 0; $k -lt $tokens.Count; $k++) {
            if ($tokens[$k].StartsWith('-')) { continue }
            if ($script:CliNames -contains (ConvertTo-ProgramName -Token $tokens[$k])) {
                $rest = @()
                if (($k + 1) -le ($tokens.Count - 1)) { $rest = $tokens[($k + 1)..($tokens.Count - 1)] }
                return [string[]]$rest
            }
            return $null
        }
        return $null
    }
    if ($script:StartProcess -contains $Call.Program) {
        $file = Get-NamedArgument -Tokens $tokens -Name 'FilePath' -MinPrefix 1
        $positional = @()
        $collect = $false
        $arguments = @()
        for ($k = 0; $k -lt $tokens.Count; $k++) {
            $token = $tokens[$k]
            if ($token -match '^-([A-Za-z]+)') {
                $flag = $Matches[1]
                $collect = ('ArgumentList'.StartsWith($flag, [System.StringComparison]::OrdinalIgnoreCase) -or 'Args'.StartsWith($flag, [System.StringComparison]::OrdinalIgnoreCase))
                $takesValue = $false
                foreach ($valueFlag in @('FilePath', 'WorkingDirectory', 'Verb', 'WindowStyle', 'Credential', 'RedirectStandardInput', 'RedirectStandardOutput', 'RedirectStandardError', 'Environment')) {
                    if ($valueFlag.StartsWith($flag, [System.StringComparison]::OrdinalIgnoreCase)) { $takesValue = $true }
                }
                if (-not $collect -and $takesValue -and ($k + 1) -lt $tokens.Count) { $k++ }
                continue
            }
            if ($collect) { $arguments += @($token.Split(',') | ForEach-Object { $_.Trim().Trim('"', '''') } | Where-Object { $_.Length -gt 0 }) }
            else { $positional += $token }
        }
        if ($file.Length -eq 0 -and $positional.Count -gt 0) {
            $file = $positional[0]
            if ($positional.Count -gt 1) { $arguments = @($positional[1..($positional.Count - 1)] | ForEach-Object { $_.Split(',') }) + $arguments }
        }
        if ($file.Length -gt 0 -and $script:CliNames -contains (ConvertTo-ProgramName -Token $file)) {
            return [string[]]$arguments
        }
    }
    return $null
}

function Get-WrapperDecision {
    param([string[]] $Arguments)
    $agent = Get-NamedArgument -Tokens $Arguments -Name 'Agent' -MinPrefix 2
    if ($agent.Length -eq 0) { $agent = 'se-worker' }
    if (@('se-worker', 'se-reader') -notcontains $agent.ToLowerInvariant()) {
        return (New-GateDecision -Decision 'deny' -Reason ('senior-engineer: OpenCode runs use the se-worker or se-reader agent, which carry the safety rules. Got: ' + $agent))
    }
    $model = Get-NamedArgument -Tokens $Arguments -Name 'Model' -MinPrefix 1
    if ($model.Length -gt 0 -and -not (Test-OpenCodeModelAllowed -Model $model)) {
        return (New-GateDecision -Decision 'deny' -Reason ('senior-engineer: model ' + $model + ' is not on the allowed list for OpenCode runs. Use anthropic/claude-sonnet-5-5 or anthropic/claude-haiku-5-5; Opus needs SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1, other models need SENIOR_ENGINEER_OPENCODE_MODELS.'))
    }
    $mode = Get-OpenCodeMode
    if ($mode.Effective -eq 'off') {
        return (New-GateDecision -Decision 'deny' -Reason 'senior-engineer: OpenCode delegation is off. Do the work in Claude Code, or ask the user to run /opencode-mode ask or /opencode-mode on.')
    }
    if ($mode.Effective -eq 'on') {
        return (New-GateDecision -Decision 'none')
    }
    $modelShown = $model
    if ($modelShown.Length -eq 0) { $modelShown = 'agent default (Sonnet 5.5)' }
    $title = Get-NamedArgument -Tokens $Arguments -Name 'Title' -MinPrefix 3
    if ($title.Length -gt 80) { $title = $title.Substring(0, 77) + '...' }
    return (New-GateDecision -Decision 'ask' -Reason ('senior-engineer: start an OpenCode run on your Anthropic API key? agent=' + $agent + ' model=' + $modelShown + ' title=' + $title + '. /opencode-mode on skips this prompt for 12 hours.'))
}

function Get-CliDecision {
    param([string[]] $Arguments)
    if (@($Arguments | Where-Object { $_ -ieq '--auto' }).Count -gt 0) {
        return (New-GateDecision -Decision 'deny' -Reason 'senior-engineer: never pass --auto to OpenCode. It approves every rule that would ask. Use Invoke-OpenCodeTask.ps1.')
    }
    $words = @()
    $skipNext = $false
    foreach ($token in $Arguments) {
        if ($skipNext) { $skipNext = $false; continue }
        if ($token -imatch '^--(server|log-level|completions)$') { $skipNext = $true; continue }
        if ($token.StartsWith('-')) { continue }
        $words += $token.ToLowerInvariant()
        if ($words.Count -ge 2) { break }
    }
    $sub = ''
    $action = ''
    if ($words.Count -ge 1) { $sub = $words[0] }
    if ($words.Count -ge 2) { $action = $words[1] }
    if ($sub -eq 'run') {
        return (New-GateDecision -Decision 'deny' -Reason 'senior-engineer: start OpenCode runs with opencode/Invoke-OpenCodeTask.ps1 so they are gated, summarized, and locked (opencode-delegation skill).')
    }
    if ($sub -eq 'auth' -and $action -eq 'export') {
        return (New-GateDecision -Decision 'deny' -Reason 'senior-engineer: opencode auth export prints saved credentials.')
    }
    $askPairs = @{
        'auth'    = @('login', 'logout', 'switch', 'import')
        'service' = @('set', 'unset', 'start', 'stop', 'restart')
        'mcp'     = @('add', 'remove', 'auth', 'logout')
        'plugin'  = @('add', 'remove', 'update')
        'session' = @('delete', 'import')
    }
    $changes = (@('serve', 'pair', 'uninstall', 'api') -contains $sub)
    if (-not $changes -and $askPairs.ContainsKey($sub)) { $changes = ($askPairs[$sub] -contains $action) }
    if ($changes) {
        return (New-GateDecision -Decision 'ask' -Reason ('senior-engineer: opencode ' + ($sub + ' ' + $action).Trim() + ' changes OpenCode configuration, credentials, or data.'))
    }
    return (New-GateDecision -Decision 'none')
}

function Get-OpenCodeGateDecision {
    param([string] $Command)
    $best = New-GateDecision -Decision 'none'
    if ([string]::IsNullOrWhiteSpace($Command) -or $Command -notmatch '(?i)opencode') {
        return $best
    }
    $decisions = @()
    if ($Command -match '(?i)opencode-mode\.json') {
        $decisions += New-GateDecision -Decision 'ask' -Reason 'senior-engineer: this command touches the OpenCode delegation mode file. Only the user changes the mode, with /opencode-mode.'
    }
    foreach ($call in @(Get-ShellCommand -CommandLine $Command)) {
        $scriptCall = Get-ScriptCall -Call $call
        if ($null -ne $scriptCall) {
            if ($scriptCall.Name -eq 'invoke-opencodetask.ps1') { $decisions += Get-WrapperDecision -Arguments $scriptCall.Args; continue }
            if ($scriptCall.Name -eq 'set-opencodemode.ps1') {
                $decisions += New-GateDecision -Decision 'ask' -Reason 'senior-engineer: change the OpenCode delegation mode? Approve only if you asked for it, for example with /opencode-mode.'
                continue
            }
            if ($scriptCall.Name -eq 'install-opencodeconfig.ps1') {
                $decisions += New-GateDecision -Decision 'ask' -Reason 'senior-engineer: update your global OpenCode config (agents, AGENTS.md, policies, skills path)? The installer writes a backup first.'
                continue
            }
        }
        $cliArgs = Get-CliCall -Call $call
        if ($null -ne $cliArgs) { $decisions += Get-CliDecision -Arguments $cliArgs }
    }
    foreach ($decision in $decisions) {
        if ((Get-Rank $decision.Decision) -gt (Get-Rank $best.Decision)) { $best = $decision }
    }
    return $best
}

try {
    $hookInput = Read-HookInput
    $command = [string](Get-HookValue $hookInput 'tool_input.command')
    $decision = Get-OpenCodeGateDecision -Command $command
    if ($decision.Decision -eq 'deny' -or $decision.Decision -eq 'ask') {
        Write-PreToolUseDecision -Decision $decision.Decision -Reason $decision.Reason
    }
    exit 0
}
catch {
    Write-GuardError -GuardName 'opencode gate' -ErrorRecord $_
    exit 0
}
