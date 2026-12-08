# Lists the open dialogs of the Unity editor that has a project open, or presses a button on one
# (vrchat-world-unity-automation skill). See SKILL.md ("Dialogs") for when pressing is the agent's call.
#
#   & "$HOME\.claude\skills\vrchat-world-unity-automation\dialogs.ps1" -Project <path>
#   & "$HOME\.claude\skills\vrchat-world-unity-automation\dialogs.ps1" -Project <path> -Press Reload [-Title <text>]
#
# Exit codes: 0 listed (or pressed), 1 nothing to press (no such dialog or button), 2 no Unity editor has the project.
param(
    [Parameter(Mandatory = $true)][string]$Project,
    [string]$Press = "",
    [string]$Title = ""
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "UnityDialogs.ps1")

$ids = Get-UnityProcessIds $Project
if ($ids.Count -eq 0) {
    Write-Output "no Unity editor has $Project open"
    exit 2
}
$dialogs = @(Get-UnityDialogs $ids | Where-Object { $Title -eq "" -or $_.Title -like "*$Title*" })
if ($Press -eq "") {
    if ($dialogs.Count -eq 0) { Write-Output "no dialogs open" }
    $dialogs | ForEach-Object { Write-Output (Format-UnityDialog $_) }
    exit 0
}
$withButton = @($dialogs | Where-Object { @($_.Buttons | Where-Object { $_.Name -eq ($Press -replace '&', '') }).Count -gt 0 })
if ($withButton.Count -eq 0) {
    Write-Output "no open dialog has a $Press button$(if ($Title) { " (title like $Title)" })"
    $dialogs | ForEach-Object { Write-Output (Format-UnityDialog $_) }
    exit 1
}
if ($withButton.Count -gt 1) {
    Write-Output "more than one dialog has a $Press button; give -Title"
    $withButton | ForEach-Object { Write-Output (Format-UnityDialog $_) }
    exit 1
}
if (Invoke-UnityDialogButton $withButton[0] $Press) {
    Write-Output "pressed $Press on $(Format-UnityDialog $withButton[0])"
    exit 0
}
Write-Output "couldn't press $Press (not a native button) on $(Format-UnityDialog $withButton[0])"
exit 1
