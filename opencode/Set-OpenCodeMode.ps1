# Set-OpenCodeMode.ps1
# Shows or changes the OpenCode delegation mode. The /opencode-mode command
# runs it with the user's arguments.
#
#   Set-OpenCodeMode.ps1                 show the current mode
#   Set-OpenCodeMode.ps1 off             block OpenCode runs
#   Set-OpenCodeMode.ps1 ask             ask before every run (the default)
#   Set-OpenCodeMode.ps1 on [hours]      run without asking for 12 hours, or the hours given (1 to 168)
#
# Keep this file ASCII-only.

[CmdletBinding()]
param(
    [Parameter(Position = 0)] [ValidateSet('status', 'off', 'ask', 'on')] [string] $Mode = 'status',
    [Parameter(Position = 1)] [ValidateRange(1, 168)] [double] $Hours = 12
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$pluginRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path (Join-Path (Join-Path $pluginRoot 'hooks') 'scripts') 'lib/OpenCodeState.psm1') -Force -DisableNameChecking

if ($Mode -eq 'status') {
    $state = Get-OpenCodeMode
}
else {
    $state = Set-OpenCodeMode -Mode $Mode -Hours $Hours
}
Write-Output (Format-OpenCodeMode -State $state)
if ($state.Effective -eq 'ask') {
    Write-Output 'Change it with: /opencode-mode on [hours], or /opencode-mode off.'
}
else {
    Write-Output 'Change it with: /opencode-mode ask, /opencode-mode on [hours], or /opencode-mode off.'
}
Write-Output ('State file: ' + (Get-OpenCodeModePath))
