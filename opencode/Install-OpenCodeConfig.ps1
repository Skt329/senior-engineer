# Install-OpenCodeConfig.ps1
# Sets up OpenCode so Claude Code can delegate to it and both tools share the
# plugin's rules and skills. Safe to rerun after every plugin update.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File <plugin>\opencode\Install-OpenCodeConfig.ps1 [-WhatIf]
#
# What it changes in ~/.config/opencode (backups go to backups\senior-engineer-<stamp>):
#   agents/se-worker.md, agents/se-reader.md   copied from opencode/agents with the skills path filled in
#   AGENTS.md                                  generated from context/core-rules.md
#   opencode.jsonc (or opencode.json)          the "policies" and "skills" keys between senior-engineer
#                                              markers; everything else in the file is kept as is
#   skills/<plugin skill>                      old copies of the plugin's skills are moved to the backup,
#                                              because the "skills" key now points at the plugin
# Entries in senior-engineer-policies.local.jsonc (same format as
# opencode/config/policies.jsonc) are added to the policies.
# Keep this file ASCII-only.

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string] $ConfigDir = '',
    [switch] $KeepSkillCopies
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$pluginRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path (Join-Path $PSScriptRoot 'lib') 'OpenCodeTools.psm1') -Force -DisableNameChecking

$utf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
if ([string]::IsNullOrWhiteSpace($ConfigDir)) {
    $ConfigDir = Join-Path (Join-Path ([Environment]::GetFolderPath('UserProfile')) '.config') 'opencode'
}
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$backupDir = Join-Path (Join-Path $ConfigDir 'backups') ('senior-engineer-' + $stamp)
$skillsDir = Join-Path $pluginRoot 'skills'
$skillsPath = $skillsDir.Replace('\', '/')
$report = New-Object -TypeName 'System.Collections.Generic.List[string]'

function Backup-File {
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $relative = $Path.Substring($ConfigDir.Length).TrimStart('\', '/')
    $target = Join-Path $backupDir $relative
    $parent = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
    Copy-Item -LiteralPath $Path -Destination $target -Force
}

function Write-ManagedFile {
    param([string] $Path, [string] $Content, [string] $Label)
    $existing = $null
    if (Test-Path -LiteralPath $Path) { $existing = [System.IO.File]::ReadAllText($Path) }
    if ($null -ne $existing -and $existing -eq $Content) {
        $report.Add('unchanged  ' + $Label)
        return
    }
    if ($PSCmdlet.ShouldProcess($Path, 'write ' + $Label)) {
        Backup-File -Path $Path
        $parent = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
        [System.IO.File]::WriteAllText($Path, $Content, $utf8)
    }
    if ($null -eq $existing) { $report.Add('created    ' + $Label) } else { $report.Add('updated    ' + $Label) }
}

if (-not (Test-Path -LiteralPath $skillsDir)) {
    throw ('Plugin skills folder not found: ' + $skillsDir)
}

# 1. Agents -----------------------------------------------------------------
foreach ($agentFile in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'agents') -Filter '*.md' -File) {
    $content = [System.IO.File]::ReadAllText($agentFile.FullName).Replace('__SENIOR_ENGINEER_SKILLS__', $skillsPath)
    Write-ManagedFile -Path (Join-Path (Join-Path $ConfigDir 'agents') $agentFile.Name) -Content $content -Label ('agents/' + $agentFile.Name)
}

# 2. AGENTS.md ----------------------------------------------------------------
$coreRules = [System.IO.File]::ReadAllText((Join-Path (Join-Path $pluginRoot 'context') 'core-rules.md'))
Write-ManagedFile -Path (Join-Path $ConfigDir 'AGENTS.md') -Content (New-OpenCodeAgentsMd -CoreRules $coreRules) -Label 'AGENTS.md (from context/core-rules.md)'

# 3. Global config: policies and skills between the markers ----------------
$configPath = Join-Path $ConfigDir 'opencode.jsonc'
if (-not (Test-Path -LiteralPath $configPath) -and (Test-Path -LiteralPath (Join-Path $ConfigDir 'opencode.json'))) {
    $configPath = Join-Path $ConfigDir 'opencode.json'
}
$configText = '{' + "`n" + '  "$schema": "https://opencode.ai/config.json"' + "`n" + '}' + "`n"
if (Test-Path -LiteralPath $configPath) { $configText = [System.IO.File]::ReadAllText($configPath) }
$policiesText = [System.IO.File]::ReadAllText((Join-Path (Join-Path $PSScriptRoot 'config') 'policies.jsonc'))
$localPoliciesPath = Join-Path $ConfigDir 'senior-engineer-policies.local.jsonc'
$localPoliciesText = ''
if (Test-Path -LiteralPath $localPoliciesPath) { $localPoliciesText = [System.IO.File]::ReadAllText($localPoliciesPath) }
$block = Get-PolicyBlock -PoliciesText $policiesText -SkillsPath $skillsPath -LocalPoliciesText $localPoliciesText
$newConfig = Set-MarkedBlock -Text $configText -Block $block
Write-ManagedFile -Path $configPath -Content $newConfig -Label ((Split-Path -Leaf $configPath) + ' (policies and skills block)')

# 4. Old copies of the plugin's skills ----------------------------------------
$userSkills = Join-Path $ConfigDir 'skills'
if (-not $KeepSkillCopies -and (Test-Path -LiteralPath $userSkills)) {
    $pluginSkillNames = @(Get-ChildItem -LiteralPath $skillsDir -Directory | ForEach-Object { $_.Name })
    foreach ($copy in Get-ChildItem -LiteralPath $userSkills -Directory) {
        if ($pluginSkillNames -notcontains $copy.Name) { continue }
        $target = Join-Path (Join-Path $backupDir 'skills') $copy.Name
        if ($PSCmdlet.ShouldProcess($copy.FullName, 'move old skill copy to ' + $target)) {
            $parent = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
            Move-Item -LiteralPath $copy.FullName -Destination $target
        }
        $report.Add('moved      skills/' + $copy.Name + ' to the backup (now loaded from the plugin)')
    }
}

# 5. Report -------------------------------------------------------------------
Write-Output ('OpenCode config: ' + $ConfigDir)
foreach ($line in $report) { Write-Output ('  ' + $line) }
if (Test-Path -LiteralPath $backupDir) { Write-Output ('Backups: ' + $backupDir) }
Write-Output ('Skills path: ' + $skillsPath)
$cli = Resolve-OpenCodeCli
if ($null -eq $cli) {
    Write-Output 'OpenCode CLI not found. Install the OpenCode app or CLI, or set OPENCODE_CLI to opencode-cli.exe.'
}
else {
    Write-Output ('OpenCode CLI: ' + $cli)
    Write-Output 'Restart the OpenCode app, or run "opencode reload", so open sessions pick up the change.'
}
