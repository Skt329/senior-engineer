# OpenCodeState.psm1
# The OpenCode delegation mode, shared by the gate hook, the mode switch, and
# the run wrapper. The state is one small JSON file:
#   %USERPROFILE%\.claude\senior-engineer\opencode-mode.json
#   { "mode": "on", "until": "<ISO 8601 with offset>", "setAt": "<ISO 8601>" }
# SENIOR_ENGINEER_STATE_DIR overrides the directory; the tests use it.
# Modes: off blocks runs, ask asks before every run, on runs without asking
# until the 'until' time. No file, an unreadable file, an unknown mode, or an
# expired 'on' all mean 'ask', so a broken state never removes the prompt.
# Keep this file ASCII-only.

Set-StrictMode -Version 2.0

function Get-OpenCodeStateDirectory {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $override = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_STATE_DIR')
    if (-not [string]::IsNullOrWhiteSpace($override)) {
        return $override
    }
    $profileDir = [Environment]::GetFolderPath('UserProfile')
    return (Join-Path (Join-Path $profileDir '.claude') 'senior-engineer')
}

function Get-OpenCodeModePath {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path (Get-OpenCodeStateDirectory) 'opencode-mode.json')
}

function Get-StateProperty {
    param($InputObject, [string] $Name)
    if ($null -eq $InputObject) { return $null }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-OpenCodeMode {
    <#
    .SYNOPSIS
    Returns the stored mode and the effective mode after expiry is applied.
    #>
    [CmdletBinding()]
    param(
        [DateTimeOffset] $Now = [DateTimeOffset]::Now
    )
    $state = [pscustomobject]@{
        Mode      = 'ask'
        Effective = 'ask'
        Until     = $null
        Expired   = $false
        Source    = 'default'
    }
    $path = Get-OpenCodeModePath
    if (-not (Test-Path -LiteralPath $path)) {
        return $state
    }
    try {
        $data = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($path))
    }
    catch {
        $state.Source = 'invalid'
        return $state
    }
    $mode = ([string](Get-StateProperty $data 'mode')).Trim().ToLowerInvariant()
    if (@('off', 'ask', 'on') -notcontains $mode) {
        $state.Source = 'invalid'
        return $state
    }
    $state.Mode = $mode
    $state.Source = 'file'
    if ($mode -ne 'on') {
        $state.Effective = $mode
        return $state
    }
    $untilText = [string](Get-StateProperty $data 'until')
    $until = [DateTimeOffset]::MinValue
    $parsed = [DateTimeOffset]::TryParse($untilText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$until)
    if (-not $parsed) {
        # 'on' without a readable end time falls back to asking.
        $state.Effective = 'ask'
        $state.Expired = $true
        return $state
    }
    $state.Until = $until
    if ($until -gt $Now) {
        $state.Effective = 'on'
    }
    else {
        $state.Effective = 'ask'
        $state.Expired = $true
    }
    return $state
}

function Set-OpenCodeMode {
    <#
    .SYNOPSIS
    Stores a new mode. 'on' expires after the given number of hours.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [ValidateSet('off', 'ask', 'on')] [string] $Mode,
        [ValidateRange(0.01, 168)] [double] $Hours = 12,
        [DateTimeOffset] $Now = [DateTimeOffset]::Now
    )
    $directory = Get-OpenCodeStateDirectory
    $data = [ordered]@{ mode = $Mode; until = $null; setAt = $Now.ToString('o') }
    if ($Mode -eq 'on') {
        $data.until = $Now.AddHours($Hours).ToString('o')
    }
    $path = Get-OpenCodeModePath
    if ($PSCmdlet.ShouldProcess($path, 'set OpenCode mode to ' + $Mode)) {
        if (-not (Test-Path -LiteralPath $directory)) {
            $null = New-Item -ItemType Directory -Path $directory -Force
        }
        $json = ConvertTo-Json -InputObject $data -Compress
        $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
        [System.IO.File]::WriteAllText($path, $json, $encoding)
    }
    return (Get-OpenCodeMode -Now $Now)
}

function Test-OpenCodeModelAllowed {
    <#
    .SYNOPSIS
    True when a model may be used for an OpenCode run. Defaults:
    anthropic/claude-sonnet-5-5 and anthropic/claude-haiku-5-5 (any #variant).
    SENIOR_ENGINEER_OPENCODE_MODELS (comma list) replaces the defaults.
    anthropic/claude-opus-* needs SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS=1.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Model)
    $base = ($Model.Split('#')[0]).Trim().ToLowerInvariant()
    if ($base.Length -eq 0) { return $true }
    $custom = [Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_OPENCODE_MODELS')
    if (-not [string]::IsNullOrWhiteSpace($custom)) {
        $list = @($custom.Split(',') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_.Length -gt 0 })
        return ($list -contains $base)
    }
    if ($base -like 'anthropic/claude-opus-*') {
        return ([Environment]::GetEnvironmentVariable('SENIOR_ENGINEER_ALLOW_OPUS_SUBAGENTS') -eq '1')
    }
    return (@('anthropic/claude-sonnet-5-5', 'anthropic/claude-haiku-5-5') -contains $base)
}

function Format-OpenCodeMode {
    <#
    .SYNOPSIS
    One plain sentence describing a state from Get-OpenCodeMode.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)] $State)
    if ($State.Effective -eq 'off') {
        return 'OpenCode delegation is off: Claude Code will not start OpenCode runs.'
    }
    if ($State.Effective -eq 'on') {
        return ('OpenCode delegation is on until ' + $State.Until.ToString('yyyy-MM-dd HH:mm zzz') + ': runs start without a prompt.')
    }
    if ($State.Expired -and $null -ne $State.Until) {
        return ('OpenCode delegation was on until ' + $State.Until.ToString('yyyy-MM-dd HH:mm zzz') + '. It now asks before every run.')
    }
    if ($State.Source -eq 'invalid') {
        return 'The OpenCode mode file could not be read, so delegation asks before every run.'
    }
    return 'OpenCode delegation is set to ask: Claude Code asks you before every run.'
}

Export-ModuleMember -Function Get-OpenCodeStateDirectory, Get-OpenCodeModePath, Get-OpenCodeMode, Set-OpenCodeMode, Test-OpenCodeModelAllowed, Format-OpenCodeMode
