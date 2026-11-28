# opencode.tests.ps1
# Tests for the OpenCode delegation helpers: event summaries, argument
# quoting, AGENTS.md generation, the marked config block, the policies file,
# the agent files, and the mode state. tests/run-tests.ps1 runs it too.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\opencode.tests.ps1
#   pwsh -File tests/opencode.tests.ps1
# Exit code 0 means all passed. Keep this file ASCII-only.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'A console test runner reports to the console.')]
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$script:Passed = 0
$script:Failed = 0

Import-Module (Join-Path (Join-Path (Join-Path $root 'opencode') 'lib') 'OpenCodeTools.psm1') -Force -DisableNameChecking
Import-Module (Join-Path (Join-Path (Join-Path $root 'hooks') 'scripts') 'lib/OpenCodeState.psm1') -Force -DisableNameChecking

function Write-Check {
    param([bool] $Ok, [string] $Name, [string] $Detail = '')
    if ($Ok) { $script:Passed++; return }
    $script:Failed++
    $line = 'FAIL  ' + $Name
    if ($Detail.Length -gt 0) { $line = $line + ' -- ' + $Detail }
    Write-Host $line
}

function Test-Throws {
    param([scriptblock] $Action)
    try { $null = & $Action; return $false } catch { return $true }
}

function Get-RepoFile {
    param([string] $Relative)
    return (Join-Path $root ($Relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
}

# 1. Run summary from the fixture ---------------------------------------------
$lines = [System.IO.File]::ReadAllLines((Get-RepoFile 'tests/fixtures/opencode-run.jsonl'))
$s = ConvertTo-OpenCodeRunSummary -Lines $lines -ExitCode 0 -TimedOut $false
Write-Check ($s.Status -eq 'done') 'summary status is done' $s.Status
Write-Check ($s.SessionId -eq 'ses_fixture1') 'summary session id' $s.SessionId
Write-Check ($s.Steps -eq 2) 'summary counts steps' ([string]$s.Steps)
Write-Check ($s.ToolCounts['shell'] -eq 3) 'summary counts shell calls' ([string]$s.ToolCounts['shell'])
Write-Check ($s.ToolErrors -eq 2) 'summary counts failed tool calls' ([string]$s.ToolErrors)
Write-Check (@($s.Rejected).Count -eq 2) 'summary lists both rejected calls' ([string]@($s.Rejected).Count)
Write-Check (@(@($s.Rejected) | Where-Object { $_.Error -like '*configuration policy*' }).Count -eq 1) 'summary keeps the policy error text'
$files = @($s.FilesTouched)
Write-Check ($files.Count -eq 3 -and $files -contains 'src/app.ts' -and $files -contains 'tests/app.test.ts' -and $files -contains 'src/util.ts') 'summary lists edited, written, and patched files' ($files -join ', ')
Write-Check ($files -notcontains 'README.md') 'summary does not list files that were only read'
Write-Check (@($s.Commands) -contains 'npm test -> exit 0') 'summary records shell exit codes' (@($s.Commands) -join ' | ')
Write-Check (@($s.Commands) -contains 'git commit -m x -> error') 'summary records failed shell calls'
Write-Check ($s.Tokens.Input -eq 12 -and $s.Tokens.Output -eq 250 -and $s.Tokens.CacheRead -eq 18000 -and $s.Tokens.CacheWrite -eq 16000) 'summary sums tokens'
Write-Check ([Math]::Abs($s.Cost - 0.013) -lt 0.000001) 'summary sums cost' ([string]$s.Cost)
Write-Check ($s.SkippedLines -eq 1 -and $s.OtherEvents -eq 1) 'summary skips bad lines and counts unknown events'
Write-Check ($s.FinalText.StartsWith('STATUS: done')) 'summary keeps only the last step text'

$timeout = ConvertTo-OpenCodeRunSummary -Lines $lines -ExitCode -1 -TimedOut $true
Write-Check ($timeout.Status -eq 'timeout') 'timed out run reports timeout'
$failedRun = ConvertTo-OpenCodeRunSummary -Lines $lines -ExitCode 1 -TimedOut $false
Write-Check ($failedRun.Status -eq 'failed') 'non-zero exit reports failed'
$empty = ConvertTo-OpenCodeRunSummary -Lines @() -ExitCode 0 -TimedOut $false
Write-Check ($empty.Status -eq 'failed') 'a run with no events reports failed'
$noReport = ConvertTo-OpenCodeRunSummary -Lines @('{"type":"step_start","sessionID":"s"}', '{"type":"text","part":{"text":"All finished."}}') -ExitCode 0 -TimedOut $false
Write-Check ($noReport.Status -eq 'unreported') 'a run without a STATUS line reports unreported'
$blocked = ConvertTo-OpenCodeRunSummary -Lines @('{"type":"step_start","sessionID":"s"}', '{"type":"text","part":{"text":"STATUS: blocked\nBLOCKED: npm install was rejected"}}') -ExitCode 0 -TimedOut $false
Write-Check ($blocked.Status -eq 'blocked') 'a blocked report is picked up'
$errorEvent = ConvertTo-OpenCodeRunSummary -Lines @('{"type":"step_start","sessionID":"s"}', '{"type":"error","error":{"message":"model not found"}}') -ExitCode 0 -TimedOut $false
Write-Check ($errorEvent.Status -eq 'failed' -and $errorEvent.ErrorText -eq 'model not found') 'an error event fails the run' $errorEvent.ErrorText

$markdown = Format-OpenCodeRunSummary -Summary $s -Title 'fixture' -Agent 'se-worker' -Model '' -Duration '0m 3s' -RunDirectory 'C:\runs\x' -GitStatus @(' M src/app.ts')
Write-Check ($markdown.Contains('Status: done | agent se-worker | model agent default')) 'markdown header line'
Write-Check ($markdown.Contains('Cost: $0.0130')) 'markdown shows cost'
Write-Check ($markdown.Contains('Rejected by OpenCode permissions or policies:')) 'markdown lists rejections'
Write-Check ($markdown.Contains('    M src/app.ts') -or $markdown.Contains('     M src/app.ts')) 'markdown shows git status'
Write-Check (($markdown -split "`n").Count -lt 80) 'markdown stays short' ([string](($markdown -split "`n").Count))

# 2. Argument quoting ------------------------------------------------------------
$joined = Join-ProcessArguments -Arguments @('run', '--file', 'C:\My Files\brief.md', 'say "hi"', '', 'C:\path with space\')
Write-Check ($joined -eq 'run --file "C:\My Files\brief.md" "say \"hi\"" "" "C:\path with space\\"') 'arguments are quoted for Windows' $joined

# 3. AGENTS.md generation ---------------------------------------------------------
$coreRules = [System.IO.File]::ReadAllText((Get-RepoFile 'context/core-rules.md'))
$agentsMd = New-OpenCodeAgentsMd -CoreRules $coreRules
Write-Check ($agentsMd.Contains('Permission rules and policies deny most of these.')) 'AGENTS.md uses OpenCode wording for git rules'
Write-Check (-not $agentsMd.Contains('Hooks block most of these')) 'AGENTS.md drops the hook wording'
Write-Check ($agentsMd.Contains('## 15. Working with Claude Code')) 'AGENTS.md has the OpenCode section'
Write-Check (([regex]::Matches($agentsMd, '(?m)^## 15\. ')).Count -eq 1) 'AGENTS.md has exactly one section 15'
Write-Check ($agentsMd.Contains('## 14. Windows and handoff')) 'AGENTS.md keeps the other sections'
Write-Check (Test-Throws { New-OpenCodeAgentsMd -CoreRules '# Rules without the expected sentences' }) 'AGENTS.md generation fails loudly when the rules drift'

# 4. Policies file and marked block -------------------------------------------
$policiesText = [System.IO.File]::ReadAllText((Get-RepoFile 'opencode/config/policies.jsonc'))
$entryLines = @(Get-PolicyEntryLines -Text $policiesText -Name 'policies.jsonc')
$jsonLines = @($entryLines | Where-Object { $_.Trim().StartsWith('{') } | ForEach-Object { $_.Trim().TrimEnd(',') })
$policies = ConvertFrom-Json -InputObject ('[' + ($jsonLines -join ',') + ']')
Write-Check (@($policies).Count -ge 40) 'policies file has its entries' ([string]@($policies).Count)
$badEntries = @($policies | Where-Object { $_.action -ne 'tool.use' -or @('allow', 'deny') -notcontains $_.effect -or -not ([string]$_.resource).Contains(':') })
Write-Check ($badEntries.Count -eq 0) 'every policy is a tool.use allow or deny on action:value'
foreach ($needle in @('shell:git commit *', 'shell:git push *', 'read:*.env', 'shell:gcloud secrets *', 'shell:sudo *')) {
    Write-Check ((@($policies | Where-Object { $_.resource -eq $needle -and $_.effect -eq 'deny' })).Count -eq 1) ('policies deny ' + $needle)
}

$block = Get-PolicyBlock -PoliciesText $policiesText -SkillsPath 'C:\Plugin Root\skills' -LocalPoliciesText ("[`n  { `"action`": `"tool.use`", `"resource`": `"shell:*prod-123*`", `"effect`": `"deny`" }`n]")
Write-Check ($block.Contains('"skills": ["C:/Plugin Root/skills"],')) 'block points skills at the plugin with forward slashes'
Write-Check ($block.Contains('"resource": "shell:*prod-123*", "effect": "deny" },')) 'block appends local policies with a trailing comma'

$sample = @(
    '{',
    '  "$schema": "https://opencode.ai/config.json",',
    '  // a user comment',
    '  "permissions": [',
    '    { "action": "shell", "resource": "git push *", "effect": "deny" },',
    '  ],',
    '}',
    ''
) -join "`r`n"
$once = Set-MarkedBlock -Text $sample -Block $block
$twice = Set-MarkedBlock -Text $once -Block $block
Write-Check ($once -eq $twice) 'reinstalling the block changes nothing'
Write-Check (([regex]::Matches($twice, 'senior-engineer:begin')).Count -eq 1) 'the block appears once'
Write-Check ((Remove-MarkedBlock -Text ($once -replace "`r`n", "`n")) -eq ($sample -replace "`r`n", "`n")) 'text outside the markers is kept exactly'
Write-Check ($once.Contains("`r`n") -and -not ($once -replace "`r`n", '').Contains("`n")) 'CRLF files stay CRLF'
$updated = Set-MarkedBlock -Text $once -Block ($block.Replace('C:/Plugin Root/skills', 'D:/other/skills'))
Write-Check ($updated.Contains('D:/other/skills') -and -not $updated.Contains('C:/Plugin Root/skills')) 'a changed block replaces the old one'
$codeOnly = [regex]::Replace(($once -replace "`r`n", "`n"), '(?m)^\s*//.*$', '')
$codeOnly = [regex]::Replace($codeOnly, ',(\s*[\]}])', '$1')
$parsedConfig = $null
try { $parsedConfig = ConvertFrom-Json -InputObject $codeOnly } catch { $parsedConfig = $null }
Write-Check ($null -ne $parsedConfig -and @($parsedConfig.policies).Count -ge 40 -and @($parsedConfig.permissions).Count -eq 1) 'the merged config is valid JSON once comments and trailing commas are removed'
$plain = ConvertTo-PlainJson -Text "{`n  // note`n  `"url`": `"https://x.test/a//b`", /* block */ `"list`": [1, 2,],`n}"
Write-Check ($plain -match '"url": "https://x.test/a//b"' -and $plain -notmatch 'note|block' -and $plain -match '\[1, 2\]') 'JSONC conversion keeps // inside strings and drops comments and trailing commas' $plain
foreach ($tiny in @('{}', '{"a":1}', "// my {notes}`n{`n}", "/* { */ {`n  `"a`": 1`n}")) {
    $ok = $false
    $detail = ''
    try {
        $merged = Set-MarkedBlock -Text $tiny -Block $block
        $parsedTiny = ConvertFrom-Jsonc -Text $merged
        $ok = ($null -ne $parsedTiny.PSObject.Properties['policies'])
        if ($tiny.Contains('"a"')) { $ok = $ok -and ($parsedTiny.a -eq 1) }
    }
    catch { $detail = $_.Exception.Message }
    Write-Check $ok ('block insertion keeps the config valid: ' + ($tiny -replace "`n", ' ')) $detail
}
Write-Check (Test-Throws { Set-MarkedBlock -Text '{ "a": }' -Block $block }) 'an invalid config is refused before anything is written'
Write-Check (-not (Test-Throws { Set-MarkedBlock -Text "{`n  `"agents`": { `"x`": { `"skills`": [] } }`n}" -Block $block })) 'a nested skills key does not count as a duplicate'
$localWithComments = "[`n  { `"action`": `"tool.use`", `"resource`": `"shell:*prod-1*`", `"effect`": `"deny`" } // first`n  { `"action`": `"tool.use`", `"resource`": `"webfetch:https://x.test/*`", `"effect`": `"deny`" }`n]"
$commentBlock = Get-PolicyBlock -PoliciesText $policiesText -SkillsPath 'C:/p/skills' -LocalPoliciesText $localWithComments
$commentMerged = $null
try { $commentMerged = ConvertFrom-Jsonc -Text (Set-MarkedBlock -Text '{}' -Block $commentBlock) } catch { $commentMerged = $null }
Write-Check ($null -ne $commentMerged -and @($commentMerged.policies | Where-Object { $_.resource -eq 'webfetch:https://x.test/*' }).Count -eq 1) 'local policies with trailing comments and // in strings merge cleanly'
Write-Check (Test-Throws { Set-MarkedBlock -Text "{`n  `"policies`": [],`n}" -Block $block }) 'an existing policies key outside the markers is refused'
Write-Check (Test-Throws { Set-MarkedBlock -Text "{`n  `"skills`": [`"x`"],`n}" -Block $block }) 'an existing skills key outside the markers is refused'
Write-Check (-not (Test-Throws { Set-MarkedBlock -Text "{`n  // `"policies`": [] was here once`n}" -Block $block })) 'a commented-out key does not count'

# 5. Agent files ---------------------------------------------------------------
foreach ($name in @('se-worker', 'se-reader')) {
    $text = [System.IO.File]::ReadAllText((Get-RepoFile ('opencode/agents/' + $name + '.md')))
    Write-Check ($text.StartsWith("---`n") -or $text.StartsWith("---`r`n")) ($name + ' has frontmatter')
    Write-Check ($text -match '(?m)^mode: primary\s*$') ($name + ' is a primary agent, so opencode run --agent can select it')
    Write-Check ($text -match '(?m)^model: anthropic/claude-sonnet-5-5\s*$') ($name + ' defaults to Sonnet 5.5')
    Write-Check ($text.Contains('__SENIOR_ENGINEER_SKILLS__/*')) ($name + ' allows reading the plugin skills through the installer placeholder')
    Write-Check ($text -match '(?ms)action: question\s+resource: "\*"\s+effect: deny') ($name + ' cannot ask questions')
    Write-Check ($text -match '(?ms)action: subagent\s+resource: "\*"\s+effect: deny') ($name + ' cannot start subagents')
    Write-Check ($text.Contains('STATUS: done | partial | blocked')) ($name + ' defines the report format')
    Write-Check (-not ($text -match '(?m)^\s*effect: allow\s*$' -and $text -match '(?ms)action: shell\s+resource: "\*"\s+effect: allow')) ($name + ' never allows every shell command')
}
$readerText = [System.IO.File]::ReadAllText((Get-RepoFile 'opencode/agents/se-reader.md'))
Write-Check ($readerText -match '(?ms)action: edit\s+resource: "\*"\s+effect: deny') 'se-reader cannot edit'
Write-Check ($readerText -match '(?ms)action: shell\s+resource: "\*"\s+effect: deny') 'se-reader shell starts from deny'
foreach ($reader in @('cat \*', 'Get-Content \*', 'grep \*', 'rg \*', 'head \*', 'tail \*')) {
    Write-Check (-not ($readerText -match ('(?ms)resource: "' + $reader + '"\s+effect: allow'))) ('se-reader cannot read file contents through the shell: ' + $reader.Replace('\', ''))
}
$workerText = [System.IO.File]::ReadAllText((Get-RepoFile 'opencode/agents/se-worker.md'))
foreach ($risky in @('rm -r\*', 'npm install \*', 'gcloud \* deploy \*', 'terraform apply \*', 'docker push \*')) {
    Write-Check ($workerText -match ('(?ms)resource: "' + $risky + '"\s+effect: ask')) ('se-worker asks (so headless runs refuse): ' + $risky.Replace('\', ''))
}

# 6. Mode state ------------------------------------------------------------------
$stateDir = Join-Path ([System.IO.Path]::GetTempPath()) ('se-opencode-test-' + [Guid]::NewGuid().ToString('N'))
$previousStateDir = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_STATE_DIR')
[Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_STATE_DIR', $stateDir)
try {
    $now = [DateTimeOffset]::Parse('2026-11-28T10:00:00+05:30', [System.Globalization.CultureInfo]::InvariantCulture)
    $state = Get-OpenCodeMode -Now $now
    Write-Check ($state.Effective -eq 'ask' -and $state.Source -eq 'default') 'no state file means ask'
    $state = Set-OpenCodeMode -Mode 'off' -Now $now
    Write-Check ($state.Effective -eq 'off') 'mode off is stored'
    $state = Set-OpenCodeMode -Mode 'on' -Hours 2 -Now $now
    Write-Check ($state.Effective -eq 'on' -and $state.Until -eq $now.AddHours(2)) 'mode on stores its end time'
    $later = Get-OpenCodeMode -Now ($now.AddHours(3))
    Write-Check ($later.Effective -eq 'ask' -and $later.Expired) 'an expired on falls back to ask'
    Write-Check ((Format-OpenCodeMode -State $later).Contains('now asks before every run')) 'the expired message says it asks again'
    $state = Set-OpenCodeMode -Mode 'ask' -Now $now
    Write-Check ($state.Effective -eq 'ask' -and $null -eq $state.Until) 'mode ask clears the end time'
    [System.IO.File]::WriteAllText((Get-OpenCodeModePath), 'not json')
    $broken = Get-OpenCodeMode -Now $now
    Write-Check ($broken.Effective -eq 'ask' -and $broken.Source -eq 'invalid') 'an unreadable state file means ask'
    [System.IO.File]::WriteAllText((Get-OpenCodeModePath), '{"mode":"yolo"}')
    Write-Check ((Get-OpenCodeMode -Now $now).Effective -eq 'ask') 'an unknown mode means ask'
    [System.IO.File]::WriteAllText((Get-OpenCodeModePath), '{"mode":"on"}')
    Write-Check ((Get-OpenCodeMode -Now $now).Effective -eq 'ask') 'on without an end time means ask'
}
finally {
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_STATE_DIR', $previousStateDir)
    if (Test-Path -LiteralPath $stateDir) { Remove-Item -LiteralPath $stateDir -Recurse -Force }
}

# Model allowlist, shared by the gate and the wrapper.
$savedModels = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_MODELS')
$savedOpus = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS')
try {
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_MODELS', $null)
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS', $null)
    Write-Check (Test-OpenCodeModelAllowed -Model 'anthropic/claude-sonnet-5-5#high') 'Sonnet 5.5 with a variant is allowed'
    Write-Check (Test-OpenCodeModelAllowed -Model 'ANTHROPIC/claude-haiku-5-5') 'Haiku 5.5 is allowed, case-insensitively'
    Write-Check (Test-OpenCodeModelAllowed -Model '') 'an empty model means the agent default'
    Write-Check (-not (Test-OpenCodeModelAllowed -Model 'anthropic/claude-opus-5-5')) 'Opus is refused by default'
    Write-Check (-not (Test-OpenCodeModelAllowed -Model 'openrouter/anything')) 'other providers are refused by default'
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS', '1')
    Write-Check (Test-OpenCodeModelAllowed -Model 'anthropic/claude-opus-5-5') 'Opus is allowed with SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1'
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_MODELS', 'openrouter/anything')
    Write-Check ((Test-OpenCodeModelAllowed -Model 'openrouter/anything') -and -not (Test-OpenCodeModelAllowed -Model 'anthropic/claude-sonnet-5-5')) 'SENIOR_ENGINEER_OPENCODE_MODELS replaces the defaults'
}
finally {
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_MODELS', $savedModels)
    [Environment]::SetEnvironmentVariable('SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS', $savedOpus)
}

# 7. ASCII only ------------------------------------------------------------------
$asciiFiles = @(Get-ChildItem -LiteralPath (Get-RepoFile 'opencode') -Recurse -File | Where-Object { @('.ps1', '.psm1', '.md', '.jsonc') -contains $_.Extension })
$asciiFiles += @(Get-Item -LiteralPath $PSCommandPath)
foreach ($file in $asciiFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    $bad = -1
    for ($k = 0; $k -lt $bytes.Length; $k++) { if ($bytes[$k] -gt 127) { $bad = $k; break } }
    Write-Check ($bad -lt 0) ('ascii only: opencode/' + $file.Name) ('first non-ASCII byte at offset ' + $bad)
}

Write-Host ('{0} passed, {1} failed' -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0
