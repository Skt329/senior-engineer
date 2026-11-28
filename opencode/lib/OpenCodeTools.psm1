# OpenCodeTools.psm1
# Helpers for running OpenCode from Claude Code: finding the CLI, quoting
# process arguments, turning `opencode run --format json` events into a short
# summary, generating OpenCode's AGENTS.md from the plugin rules, and editing
# the marked block in the global OpenCode config.
# Event shapes were checked against OpenCode v2.4.2: one JSON object per line
# with type step_start, text, tool_use, or step_finish. Unknown types and
# lines that are not JSON are counted or skipped, never fatal.
# Keep this file ASCII-only.

Set-StrictMode -Version 2.0

$script:MarkerBegin = '// senior-engineer:begin'
$script:MarkerEnd = '// senior-engineer:end'

function Get-Prop {
    param($InputObject, [string] $Name)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-Number {
    param($Value)
    if ($null -eq $Value) { return 0.0 }
    $number = 0.0
    if ([double]::TryParse([string]$Value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
        return $number
    }
    return 0.0
}

function Limit-Text {
    param([string] $Text, [int] $Max = 140)
    if ($null -eq $Text) { return '' }
    $flat = ($Text -replace '\s+', ' ').Trim()
    if ($flat.Length -le $Max) { return $flat }
    return ($flat.Substring(0, $Max - 3) + '...')
}

function Resolve-OpenCodeCli {
    <#
    .SYNOPSIS
    Finds the OpenCode CLI: OPENCODE_CLI, then PATH, then the desktop app.
    Returns $null when it is not installed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $fromEnv = [Environment]::GetEnvironmentVariable('OPENCODE_CLI')
    if (-not [string]::IsNullOrWhiteSpace($fromEnv) -and (Test-Path -LiteralPath $fromEnv -PathType Leaf)) {
        return $fromEnv
    }
    # Prefer a real executable: a .cmd shim runs through cmd.exe, which
    # parses quotes differently.
    $fallback = $null
    foreach ($name in @('opencode-cli', 'opencode')) {
        foreach ($command in @(Get-Command -Name $name -CommandType Application -ErrorAction SilentlyContinue)) {
            if ([System.IO.Path]::GetExtension($command.Source) -eq '.exe' -or [System.IO.Path]::GetExtension($command.Source) -eq '') { return $command.Source }
            if ($null -eq $fallback) { $fallback = $command.Source }
        }
    }
    $localData = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not [string]::IsNullOrWhiteSpace($localData)) {
        $desktop = Join-Path $localData 'Programs\ai.opencode.desktop\resources\opencode-cli.exe'
        if (Test-Path -LiteralPath $desktop -PathType Leaf) { return $desktop }
    }
    return $fallback
}

function Join-ProcessArguments {
    <#
    .SYNOPSIS
    Joins arguments into one command line using the Windows quoting rules
    that CommandLineToArgvW and the .NET runtime both parse back correctly.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string[]] $Arguments = @())
    $parts = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($argument in $Arguments) {
        if ($null -eq $argument -or $argument.Length -eq 0) {
            $parts.Add('""')
            continue
        }
        if ($argument -notmatch '[\s"]') {
            $parts.Add($argument)
            continue
        }
        $builder = New-Object -TypeName System.Text.StringBuilder
        $null = $builder.Append('"')
        $slashes = 0
        foreach ($character in $argument.ToCharArray()) {
            if ($character -eq '\') {
                $slashes++
                continue
            }
            if ($character -eq '"') {
                $null = $builder.Append('\' * ($slashes * 2 + 1))
                $null = $builder.Append('"')
            }
            else {
                if ($slashes -gt 0) { $null = $builder.Append('\' * $slashes) }
                $null = $builder.Append($character)
            }
            $slashes = 0
        }
        if ($slashes -gt 0) { $null = $builder.Append('\' * ($slashes * 2)) }
        $null = $builder.Append('"')
        $parts.Add($builder.ToString())
    }
    return ($parts.ToArray() -join ' ')
}

function Get-PatchFiles {
    param([string] $PatchText)
    $files = @()
    if ([string]::IsNullOrEmpty($PatchText)) { return $files }
    foreach ($match in [regex]::Matches($PatchText, '(?m)^\*\*\* (?:Add|Update|Delete) File: (.+?)\s*$')) {
        $files += $match.Groups[1].Value
    }
    return $files
}

function ConvertTo-OpenCodeRunSummary {
    <#
    .SYNOPSIS
    Builds a summary object from the JSON lines of one `opencode run`.
    Status is timeout, failed, done, partial, blocked, or unreported (the run
    finished but the final message had no STATUS line).
    #>
    [CmdletBinding()]
    param(
        [string[]] $Lines = @(),
        [int] $ExitCode = 0,
        [bool] $TimedOut = $false
    )
    $toolCounts = [ordered]@{}
    $toolErrorCounts = [ordered]@{}
    $rejected = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $files = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $commands = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $stepTexts = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $tokens = [ordered]@{ Input = 0; Output = 0; Reasoning = 0; CacheRead = 0; CacheWrite = 0 }
    $cost = 0.0
    $steps = 0
    $otherEvents = 0
    $skippedLines = 0
    $sessionId = ''
    $errorText = ''

    foreach ($rawLine in $Lines) {
        if ($null -eq $rawLine) { continue }
        $line = $rawLine.Trim()
        if ($line.Length -eq 0) { continue }
        try {
            $record = ConvertFrom-Json -InputObject $line
        }
        catch {
            $skippedLines++
            continue
        }
        if ($sessionId.Length -eq 0) {
            $sid = [string](Get-Prop $record 'sessionID')
            if ($sid.Length -gt 0) { $sessionId = $sid }
        }
        $type = [string](Get-Prop $record 'type')
        $part = Get-Prop $record 'part'
        switch ($type) {
            'step_start' {
                $steps++
                $stepTexts.Clear()
            }
            'text' {
                $text = [string](Get-Prop $part 'text')
                if ($text.Length -gt 0) { $stepTexts.Add($text) }
            }
            'tool_use' {
                $tool = [string](Get-Prop $part 'tool')
                if ($tool.Length -eq 0) { $tool = 'unknown' }
                if (-not $toolCounts.Contains($tool)) { $toolCounts[$tool] = 0; $toolErrorCounts[$tool] = 0 }
                $toolCounts[$tool] = $toolCounts[$tool] + 1
                $state = Get-Prop $part 'state'
                $status = [string](Get-Prop $state 'status')
                $toolInput = Get-Prop $state 'input'
                $described = ''
                $command = [string](Get-Prop $toolInput 'command')
                $path = [string](Get-Prop $toolInput 'path')
                if ($path.Length -eq 0) { $path = [string](Get-Prop $toolInput 'filePath') }
                if ($command.Length -gt 0) { $described = $command }
                elseif ($path.Length -gt 0) { $described = $path }
                elseif ($null -ne $toolInput) { $described = ConvertTo-Json -InputObject $toolInput -Compress -Depth 4 }

                if ($status -eq 'error') {
                    $toolErrorCounts[$tool] = $toolErrorCounts[$tool] + 1
                    $toolError = [string](Get-Prop $state 'error')
                    if ($toolError -match '(?i)permission|policy|rejected|denied') {
                        $rejected.Add([pscustomobject]@{ Tool = $tool; Input = (Limit-Text $described 160); Error = (Limit-Text $toolError 200) })
                    }
                }
                if ($tool -eq 'shell' -and $command.Length -gt 0) {
                    $outcome = 'error'
                    if ($status -eq 'completed') {
                        $exit = Get-Prop (Get-Prop (Get-Prop $state 'metadata') 'metadata') 'exit'
                        if ($null -ne $exit) { $outcome = 'exit ' + [string]$exit } else { $outcome = 'done' }
                    }
                    elseif ($status -ne 'error') {
                        $outcome = $status
                    }
                    $commands.Add((Limit-Text $command 120) + ' -> ' + $outcome)
                }
                if ($status -eq 'completed') {
                    if (@('edit', 'write') -contains $tool -and $path.Length -gt 0) {
                        if (-not $files.Contains($path)) { $files.Add($path) }
                    }
                    if ($tool -eq 'patch') {
                        foreach ($patched in (Get-PatchFiles -PatchText ([string](Get-Prop $toolInput 'patchText')))) {
                            if (-not $files.Contains($patched)) { $files.Add($patched) }
                        }
                    }
                }
            }
            'step_finish' {
                $cost += (Get-Number (Get-Prop $part 'cost'))
                $partTokens = Get-Prop $part 'tokens'
                $tokens.Input += [int](Get-Number (Get-Prop $partTokens 'input'))
                $tokens.Output += [int](Get-Number (Get-Prop $partTokens 'output'))
                $tokens.Reasoning += [int](Get-Number (Get-Prop $partTokens 'reasoning'))
                $cache = Get-Prop $partTokens 'cache'
                $tokens.CacheRead += [int](Get-Number (Get-Prop $cache 'read'))
                $tokens.CacheWrite += [int](Get-Number (Get-Prop $cache 'write'))
            }
            default {
                $otherEvents++
                $eventError = Get-Prop $record 'error'
                if ($null -ne $eventError) {
                    $message = Get-Prop $eventError 'message'
                    if ($null -eq $message) { $message = $eventError }
                    if ($message -isnot [string]) { $message = ConvertTo-Json -InputObject $message -Compress -Depth 4 }
                    $errorText = Limit-Text ([string]$message) 300
                }
            }
        }
    }

    $finalText = ($stepTexts.ToArray() -join "`n").Trim()
    $reported = ''
    $statusMatch = [regex]::Match($finalText, '(?im)^\s*STATUS:\s*(done|partial|blocked)\b')
    if ($statusMatch.Success) { $reported = $statusMatch.Groups[1].Value.ToLowerInvariant() }

    if ($TimedOut) { $runStatus = 'timeout' }
    elseif ($ExitCode -ne 0 -or $errorText.Length -gt 0 -or $steps -eq 0) { $runStatus = 'failed' }
    elseif ($reported.Length -gt 0) { $runStatus = $reported }
    else { $runStatus = 'unreported' }

    $toolErrors = 0
    foreach ($key in $toolErrorCounts.Keys) { $toolErrors += $toolErrorCounts[$key] }

    return [pscustomobject]@{
        Status          = $runStatus
        ReportedStatus  = $reported
        SessionId       = $sessionId
        Steps           = $steps
        ToolCounts      = $toolCounts
        ToolErrorCounts = $toolErrorCounts
        ToolErrors      = $toolErrors
        Rejected        = $rejected.ToArray()
        FilesTouched    = $files.ToArray()
        Commands        = $commands.ToArray()
        Tokens          = $tokens
        Cost            = $cost
        FinalText       = $finalText
        ErrorText       = $errorText
        OtherEvents     = $otherEvents
        SkippedLines    = $skippedLines
        ExitCode        = $ExitCode
        TimedOut        = $TimedOut
    }
}

function Format-OpenCodeRunSummary {
    <#
    .SYNOPSIS
    Renders a run summary as short Markdown for Claude Code to read.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Summary,
        [string] $Title = '',
        [string] $Agent = '',
        [string] $Model = '',
        [string] $Duration = '',
        [string] $RunDirectory = '',
        [string[]] $GitStatus = @(),
        [string[]] $StdErrTail = @(),
        [int] $MaxReportLines = 60
    )
    $out = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $modelShown = $Model
    if ([string]::IsNullOrWhiteSpace($modelShown)) { $modelShown = 'agent default' }
    $out.Add('## OpenCode run: ' + $Title)
    $out.Add('Status: ' + $Summary.Status + ' | agent ' + $Agent + ' | model ' + $modelShown + ' | ' + $Duration + ' | exit ' + $Summary.ExitCode)
    if ($Summary.SessionId.Length -gt 0) {
        $out.Add('Session: ' + $Summary.SessionId + ' (follow up with -Session ' + $Summary.SessionId + ', or open it in the OpenCode app)')
    }
    $t = $Summary.Tokens
    $costText = '$' + ([double]$Summary.Cost).ToString('0.0000', [System.Globalization.CultureInfo]::InvariantCulture)
    $out.Add('Cost: ' + $costText + ' | tokens in ' + $t.Input + ', out ' + $t.Output + ', reasoning ' + $t.Reasoning + ', cache read ' + $t.CacheRead + ', cache write ' + $t.CacheWrite + ' | steps ' + $Summary.Steps)

    $toolParts = @()
    foreach ($key in $Summary.ToolCounts.Keys) {
        $item = $key + ' ' + $Summary.ToolCounts[$key]
        $errors = $Summary.ToolErrorCounts[$key]
        if ($errors -gt 0) { $item = $item + ' (' + $errors + ' failed)' }
        $toolParts += $item
    }
    if ($toolParts.Count -gt 0) { $out.Add('Tools: ' + ($toolParts -join ', ')) } else { $out.Add('Tools: none') }

    if ($Summary.ErrorText.Length -gt 0) { $out.Add('Error: ' + $Summary.ErrorText) }

    if (@($Summary.Rejected).Count -gt 0) {
        $out.Add('')
        $out.Add('Rejected by OpenCode permissions or policies:')
        foreach ($item in (@($Summary.Rejected) | Select-Object -First 10)) {
            $out.Add('- ' + $item.Tool + ': ' + $item.Input + ' -> ' + $item.Error)
        }
    }
    if (@($Summary.FilesTouched).Count -gt 0) {
        $out.Add('')
        $out.Add('Files edited by the run: ' + ((@($Summary.FilesTouched) | Select-Object -First 25) -join ', '))
    }
    if (@($Summary.Commands).Count -gt 0) {
        $out.Add('')
        $out.Add('Shell commands (first 12):')
        foreach ($command in (@($Summary.Commands) | Select-Object -First 12)) { $out.Add('- ' + $command) }
    }
    if (@($GitStatus).Count -gt 0) {
        $out.Add('')
        $out.Add('Working tree after the run (git status --short):')
        foreach ($line in (@($GitStatus) | Select-Object -First 30)) { $out.Add('    ' + $line) }
        if (@($GitStatus).Count -gt 30) { $out.Add('    ... ' + (@($GitStatus).Count - 30) + ' more') }
    }
    if (@($StdErrTail).Count -gt 0 -and $Summary.Status -ne 'done') {
        $out.Add('')
        $out.Add('Last lines of stderr:')
        foreach ($line in $StdErrTail) { $out.Add('    ' + (Limit-Text $line 200)) }
    }
    $out.Add('')
    $out.Add('### Final message from the agent')
    if ($Summary.FinalText.Length -eq 0) {
        $out.Add('(none)')
    }
    else {
        $reportLines = $Summary.FinalText -split "`r?`n"
        foreach ($line in ($reportLines | Select-Object -First $MaxReportLines)) { $out.Add($line) }
        if ($reportLines.Count -gt $MaxReportLines) { $out.Add('... (' + ($reportLines.Count - $MaxReportLines) + ' more lines in summary.json)') }
    }
    if ($RunDirectory.Length -gt 0) {
        $out.Add('')
        $out.Add('Run folder: ' + $RunDirectory)
    }
    return ($out.ToArray() -join "`n")
}

function New-OpenCodeAgentsMd {
    <#
    .SYNOPSIS
    Turns context/core-rules.md into OpenCode's global AGENTS.md. Throws when
    an expected sentence is missing, so a change to the rules fails the tests
    instead of producing a half-translated file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] [string] $CoreRules)
    $text = $CoreRules -replace "`r`n", "`n"
    $replacements = @(
        @('Injected by the senior-engineer plugin at session start. They apply to every task in this session. Detailed procedures live in the plugin''s skills;',
          'Generated from the senior-engineer Claude Code plugin by its OpenCode installer. They apply to every task. Detailed procedures live in the skills of the same names;'),
        @('(hooks still apply)', '(permission denials and policies still apply)'),
        @('Hooks block most of these. When one is blocked, do not look for a workaround.',
          'Permission rules and policies deny most of these. When one is denied, do not look for a workaround.'),
        @('A hook also asks before each spawn.', 'A permission rule also asks before each spawn.'),
        @('Use the senior-engineer agents: scout (Haiku, read-only search), implementer (Sonnet, one plan step), reviewer (Sonnet, read-only review). Do not use the built-in Explore or fork agents, and no Opus subagents unless the user asks.',
          'Use the scout (Haiku, read-only search), implementer (Sonnet, one plan step) and reviewer (Sonnet, read-only review) agents. Do not use the built-in explore or general agents, and no Opus subagents unless the user asks.')
    )
    foreach ($pair in $replacements) {
        if (-not $text.Contains($pair[0])) {
            throw ('core-rules.md no longer contains: ' + $pair[0] + ' Update New-OpenCodeAgentsMd in opencode/lib/OpenCodeTools.psm1.')
        }
        $text = $text.Replace($pair[0], $pair[1])
    }
    $openCodeSection = @(
        '## 15. Working with Claude Code',
        '- A run started by Claude Code uses the se-worker or se-reader agent. Its brief is the whole task: follow the agent''s report format and do not wait for approval.',
        '- When the user works here directly on a plan, keep the plan''s progress file and its Now block current so Claude Code can continue from it.'
    ) -join "`n"
    $sectionStart = $text.IndexOf("`n## 15. ")
    if ($sectionStart -ge 0) {
        $text = $text.Substring(0, $sectionStart + 1) + $openCodeSection + "`n"
    }
    else {
        $text = $text.TrimEnd() + "`n`n" + $openCodeSection + "`n"
    }
    return $text
}

function Get-PolicyEntryLines {
    <#
    .SYNOPSIS
    Returns the lines between a policies file's top-level [ and ], with
    every entry line ending in a comma so files can be concatenated.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory = $true)] [string] $Text, [string] $Name = 'policies file')
    $lines = ($Text -replace "`r`n", "`n").Split("`n")
    $open = -1
    $close = -1
    for ($k = 0; $k -lt $lines.Count; $k++) {
        if ($lines[$k].Trim() -eq '[' -and $open -lt 0) { $open = $k }
        if ($lines[$k].Trim() -eq ']') { $close = $k }
    }
    if ($open -lt 0 -or $close -le $open) {
        throw ($Name + ' must contain a top-level array: a line with only [ and a line with only ].')
    }
    $result = @()
    for ($k = $open + 1; $k -lt $close; $k++) {
        $line = $lines[$k].TrimEnd()
        if ($line.Trim().StartsWith('{')) {
            # Drop a trailing comment so the comma lands after the entry.
            $indent = $line.Substring(0, $line.Length - $line.TrimStart().Length)
            $line = $indent + (ConvertTo-PlainJson -Text $line.Trim()).Trim()
            if (-not $line.EndsWith(',')) { $line = $line + ',' }
        }
        $result += $line
    }
    return $result
}

function Get-PolicyBlock {
    <#
    .SYNOPSIS
    Builds the marked config block from opencode/config/policies.jsonc and
    the plugin's skills path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $PoliciesText,
        [Parameter(Mandatory = $true)] [string] $SkillsPath,
        [string] $LocalPoliciesText = ''
    )
    $skills = $SkillsPath.Replace('\', '/').Replace('"', '')
    $block = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $block.Add('  ' + $script:MarkerBegin + ' (written by the senior-engineer OpenCode installer; text between the markers is replaced on reinstall)')
    $block.Add('  "policies": [')
    foreach ($line in (Get-PolicyEntryLines -Text $PoliciesText -Name 'policies.jsonc')) { $block.Add('  ' + $line) }
    if (-not [string]::IsNullOrWhiteSpace($LocalPoliciesText)) {
        $block.Add('    // From senior-engineer-policies.local.jsonc:')
        foreach ($line in (Get-PolicyEntryLines -Text $LocalPoliciesText -Name 'senior-engineer-policies.local.jsonc')) { $block.Add('  ' + $line) }
    }
    $block.Add('  ],')
    $block.Add('  "skills": ["' + $skills + '"],')
    $block.Add('  ' + $script:MarkerEnd)
    return ($block.ToArray() -join "`n")
}

function ConvertTo-PlainJson {
    <#
    .SYNOPSIS
    Turns JSONC into JSON: removes // and /* */ comments outside strings,
    then commas that come right before ] or }.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text)
    $noComments = New-Object -TypeName System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    $k = 0
    while ($k -lt $Text.Length) {
        $c = $Text[$k]
        if ($inString) {
            $null = $noComments.Append($c)
            if ($escaped) { $escaped = $false }
            elseif ($c -eq '\') { $escaped = $true }
            elseif ($c -eq '"') { $inString = $false }
            $k++
            continue
        }
        $next = [char]0
        if (($k + 1) -lt $Text.Length) { $next = $Text[$k + 1] }
        if ($c -eq '"') { $inString = $true; $null = $noComments.Append($c); $k++; continue }
        if ($c -eq '/' -and $next -eq '/') {
            while ($k -lt $Text.Length -and $Text[$k] -ne "`n") { $k++ }
            continue
        }
        if ($c -eq '/' -and $next -eq '*') {
            $close = $Text.IndexOf('*/', $k + 2)
            if ($close -lt 0) { $k = $Text.Length } else { $k = $close + 2 }
            continue
        }
        $null = $noComments.Append($c)
        $k++
    }
    $source = $noComments.ToString()
    $result = New-Object -TypeName System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    for ($k = 0; $k -lt $source.Length; $k++) {
        $c = $source[$k]
        if ($inString) {
            if ($escaped) { $escaped = $false } elseif ($c -eq '\') { $escaped = $true } elseif ($c -eq '"') { $inString = $false }
            $null = $result.Append($c)
            continue
        }
        if ($c -eq '"') { $inString = $true; $null = $result.Append($c); continue }
        if ($c -eq ',') {
            $j = $k + 1
            while ($j -lt $source.Length -and [char]::IsWhiteSpace($source[$j])) { $j++ }
            if ($j -lt $source.Length -and ($source[$j] -eq ']' -or $source[$j] -eq '}')) { continue }
        }
        $null = $result.Append($c)
    }
    return $result.ToString()
}

function Find-JsoncOpeningBrace {
    # Index of the first { that is outside comments and strings, or -1.
    param([string] $Text)
    $inString = $false
    $escaped = $false
    $k = 0
    while ($k -lt $Text.Length) {
        $c = $Text[$k]
        if ($inString) {
            if ($escaped) { $escaped = $false } elseif ($c -eq '\') { $escaped = $true } elseif ($c -eq '"') { $inString = $false }
            $k++
            continue
        }
        $next = [char]0
        if (($k + 1) -lt $Text.Length) { $next = $Text[$k + 1] }
        if ($c -eq '"') { $inString = $true; $k++; continue }
        if ($c -eq '/' -and $next -eq '/') { while ($k -lt $Text.Length -and $Text[$k] -ne "`n") { $k++ }; continue }
        if ($c -eq '/' -and $next -eq '*') {
            $close = $Text.IndexOf('*/', $k + 2)
            if ($close -lt 0) { return -1 }
            $k = $close + 2
            continue
        }
        if ($c -eq '{') { return $k }
        $k++
    }
    return -1
}

function ConvertFrom-Jsonc {
    # Parses JSONC text, or throws with a short message.
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text, [string] $Name = 'JSONC text')
    try { return (ConvertFrom-Json -InputObject (ConvertTo-PlainJson -Text $Text)) }
    catch { throw ($Name + ' is not valid JSONC: ' + $_.Exception.Message) }
}

function Remove-MarkedBlock {
    param([string] $Text)
    $begin = $Text.IndexOf($script:MarkerBegin)
    if ($begin -lt 0) { return $Text }
    $end = $Text.IndexOf($script:MarkerEnd, $begin)
    if ($end -lt 0) { throw 'The OpenCode config has a senior-engineer:begin marker without a matching end marker.' }
    $lineStart = $Text.LastIndexOf("`n", $begin) + 1
    $lineEnd = $Text.IndexOf("`n", $end)
    if ($lineEnd -lt 0) { $lineEnd = $Text.Length } else { $lineEnd = $lineEnd + 1 }
    return ($Text.Substring(0, $lineStart) + $Text.Substring($lineEnd))
}

function Set-MarkedBlock {
    <#
    .SYNOPSIS
    Inserts the block after the config's opening brace, or replaces an
    earlier block between the markers. Text outside the markers is kept as
    is. Throws when "policies" or "skills" already appear outside the
    markers, because a second key would silently override the first.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Text,
        [Parameter(Mandatory = $true)] [string] $Block
    )
    $newline = "`n"
    if ($Text.Contains("`r`n")) { $newline = "`r`n" }
    $normalized = $Text -replace "`r`n", "`n"
    $withoutBlock = Remove-MarkedBlock -Text $normalized
    $existing = ConvertFrom-Jsonc -Text $withoutBlock -Name 'The OpenCode config'
    foreach ($key in @('policies', 'skills')) {
        if ($null -ne $existing -and $null -ne $existing.PSObject.Properties[$key]) {
            throw ('The OpenCode config already has a "' + $key + '" key outside the senior-engineer markers. Merge it by hand: move your entries into senior-engineer-policies.local.jsonc or remove the key, then rerun the installer.')
        }
    }
    $begin = $normalized.IndexOf($script:MarkerBegin)
    if ($begin -ge 0) {
        $lineStart = $normalized.LastIndexOf("`n", $begin) + 1
        $end = $normalized.IndexOf($script:MarkerEnd, $begin)
        $lineEnd = $normalized.IndexOf("`n", $end)
        $after = ''
        if ($lineEnd -ge 0) { $after = $normalized.Substring($lineEnd + 1) }
        $result = $normalized.Substring(0, $lineStart) + $Block + "`n" + $after
    }
    else {
        $brace = Find-JsoncOpeningBrace -Text $normalized
        if ($brace -lt 0) { throw 'The OpenCode config has no opening brace outside comments.' }
        $after = $normalized.Substring($brace + 1)
        # The block ends with a // comment line, so whatever follows must start on a new line.
        if (-not $after.StartsWith("`n")) { $after = "`n" + $after }
        $result = $normalized.Substring(0, $brace + 1) + "`n" + $Block + $after
    }
    $parsed = ConvertFrom-Jsonc -Text $result -Name 'The updated OpenCode config'
    if ($null -eq $parsed -or $null -eq $parsed.PSObject.Properties['policies']) {
        throw 'The updated OpenCode config has no policies key. Nothing was written.'
    }
    if ($newline -eq "`r`n") { $result = $result -replace "`n", "`r`n" }
    return $result
}

Export-ModuleMember -Function Resolve-OpenCodeCli, Join-ProcessArguments, ConvertTo-OpenCodeRunSummary, Format-OpenCodeRunSummary, New-OpenCodeAgentsMd, Get-PolicyEntryLines, Get-PolicyBlock, ConvertTo-PlainJson, ConvertFrom-Jsonc, Remove-MarkedBlock, Set-MarkedBlock
