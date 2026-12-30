# A simulated SteamVR headset and controllers for VRChat clients in VR mode, through ASVR (driver_asvr,
# https://github.com/keithbradner/driver_asvr, MIT): a SteamVR driver whose headset pose, controllers and buttons
# asvr_ctl sets from the command line. The developer installs it (unzip somewhere permanent, run Config.exe, click
# Install); this script turns it on and off and passes commands through.
#
#   $vr = "$HOME\.claude\skills\vrchat-world-unity-automation\vr-headset.ps1"
#   & $vr status                       # installed, registered, on or off, SteamVR running
#   & $vr on                           # turns the ASVR driver on (SteamVR must not be running)
#   & $vr off                          # stops SteamVR, turns the driver off (the real headset works again)
#   & $vr ctl hmd_pose 0 0 0 0 0 0 1   # any asvr_ctl command (SteamVR running with the driver on)
#   & $vr ctl hmd_translate 0 0 -0.5   # walk the head 0.5 m forward (local); "... world" for world axes
#   & $vr ctl hmd_rotate 90 0          # turn 90 degrees right
#   & $vr ctl ctrl right aim 0 -10     # point the right controller 10 degrees lower
#   & $vr ctl ctrl right button trigger click     # also grip, a, b, x, y, system; press / release / click
#   & $vr ctl ctrl left joystick 0 1   # persists until changed
#   & $vr ctl screenshot <out.png> --wait-new-frame   # the headset's view (left eye; add --both for both eyes side by side)
#   & $vr ctl status                   # head pose and controller offsets
#   & $vr dashboard [show]             # hides (or shows) SteamVR's dashboard, which covers the view and takes input
#
# Turning it on and off changes the developer's SteamVR setup: ask before "on". While it's on, ASVR claims the
# headset slot, so the real headset (e.g. through Virtual Desktop) doesn't work in SteamVR: run "off" when done. "off"
# stops SteamVR, and with it any VRChat client in VR: stop the clients first.
#
# "on" also makes sure SteamVR has a play space for ASVR's tracking universe (2) in chaperone_info.vrchap: without one
# SteamVR opens Room Setup, which makes it close VRChat ("Sending Quit event"). The play space is a standing one with
# the headset at 1.73 m; VRChat scales that to the avatar's eye height, so a move of 0.5 m moves the head about
# 0.5 x eye height / 1.73.
#
# Units are meters and degrees; OpenVR axes: +X right, +Y up, -Z forward. Poses are "x y z qx qy qz qw".
# asvr_ctl exits 0 (ok), 1 (the driver refused the command) or 2 (SteamVR isn't running, or the driver is off).

param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet("status", "on", "off", "ctl", "dashboard")]
    [string]$Action,
    [string]$AsvrFolder = "$env:USERPROFILE\Documents\driver_asvr",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest = @()
)

$ErrorActionPreference = "Stop"

$steam = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
if (-not $steam) { Write-Output "Steam isn't installed (no SteamPath in the registry)"; exit 1 }
$config = Join-Path $steam "config"
$settings = Join-Path $config "steamvr.vrsettings"
$chaperone = Join-Path $config "chaperone_info.vrchap"
$driverFolder = Join-Path $AsvrFolder "asvr"
$ctl = Join-Path $driverFolder "bin\win64\asvr_ctl.exe"
$utf8 = New-Object Text.UTF8Encoding($false)

$asvrUniverse = @'
{
   "collision_bounds" : [
      [ [ -0.5, 0, -0.5 ], [ -0.5, 2.43, -0.5 ], [ -0.5, 2.43, 0.5 ], [ -0.5, 0, 0.5 ] ],
      [ [ -0.5, 0, 0.5 ], [ -0.5, 2.43, 0.5 ], [ 0.5, 2.43, 0.5 ], [ 0.5, 0, 0.5 ] ],
      [ [ 0.5, 0, 0.5 ], [ 0.5, 2.43, 0.5 ], [ 0.5, 2.43, -0.5 ], [ 0.5, 0, -0.5 ] ],
      [ [ 0.5, 0, -0.5 ], [ 0.5, 2.43, -0.5 ], [ -0.5, 2.43, -0.5 ], [ -0.5, 0, -0.5 ] ]
   ],
   "play_area" : [ 1, 1 ],
   "standing" : { "translation" : [ 0, 1.73, 0 ], "yaw" : 0 },
   "universeID" : "2"
}
'@

function Get-SteamVrProcesses {
    @(Get-Process -Name vrserver, vrmonitor, vrcompositor, vrdashboard, vrwebhelper, vrstartup, steamvr_room_setup, asvr_monitor -ErrorAction SilentlyContinue)
}

function Test-Registered {
    $paths = Join-Path $env:LOCALAPPDATA "openvr\openvrpaths.vrpath"
    if (-not (Test-Path $paths)) { return $false }
    $json = Get-Content $paths -Raw -Encoding UTF8 | ConvertFrom-Json
    $want = (Resolve-Path $driverFolder -ErrorAction SilentlyContinue).Path
    return [bool]($json.external_drivers | Where-Object { $want -and $_.TrimEnd('\') -ieq $want.TrimEnd('\') })
}

# The driver's on/off switch: driver_asvr.enable in steamvr.vrsettings (true when not set, from its defaults).
function Get-Enabled {
    if (-not (Test-Path $settings)) { return $true }
    $json = Get-Content $settings -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($json.PSObject.Properties["driver_asvr"] -and $json.driver_asvr.PSObject.Properties["enable"]) { return [bool]$json.driver_asvr.enable }
    return $true
}

function Set-Enabled([bool]$on) {
    $json = Get-Content $settings -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $json.PSObject.Properties["driver_asvr"]) { $json | Add-Member -NotePropertyName driver_asvr -NotePropertyValue (New-Object PSObject) }
    if ($json.driver_asvr.PSObject.Properties["enable"]) { $json.driver_asvr.enable = $on }
    else { $json.driver_asvr | Add-Member -NotePropertyName enable -NotePropertyValue $on }
    [IO.File]::WriteAllText($settings, ($json | ConvertTo-Json -Depth 32), $utf8)
}

function Test-PlaySpace {
    if (-not (Test-Path $chaperone)) { return $false }
    $chap = Get-Content $chaperone -Raw -Encoding UTF8 | ConvertFrom-Json
    return [bool]($chap.universes | Where-Object { $_.universeID -eq "2" })
}

switch ($Action) {
    "status" {
        Write-Output "ASVR folder: $AsvrFolder ($(if (Test-Path $ctl) { 'found' } else { 'not found' }))"
        Write-Output "registered with SteamVR: $(Test-Registered)"
        Write-Output "driver: $(if (Get-Enabled) { 'on' } else { 'off' })"
        Write-Output "play space for universe 2: $(Test-PlaySpace)"
        Write-Output "SteamVR: $(if ((Get-SteamVrProcesses).Count -gt 0) { 'running' } else { 'not running' })"
    }
    "on" {
        if (-not (Test-Path $ctl)) { Write-Output "ASVR isn't in $AsvrFolder (unzip it there, or pass -AsvrFolder)"; exit 1 }
        if (-not (Test-Registered)) { Write-Output "ASVR isn't registered with SteamVR: the developer runs $AsvrFolder\Config.exe and clicks Install"; exit 1 }
        if ((Get-SteamVrProcesses).Count -gt 0) {
            if (Get-Enabled) { Write-Output "already on (SteamVR is running)"; exit 0 }
            Write-Output "SteamVR is running (the headset may be in use): close it first; nothing changed"
            exit 1
        }
        if (Get-Process -Name VirtualDesktop.Streamer -ErrorAction SilentlyContinue) {
            Write-Output "note: Virtual Desktop's streamer is running; while ASVR is on, the headset won't work in SteamVR"
        }
        if (-not (Get-Enabled)) { Set-Enabled $true }
        if (-not (Test-PlaySpace)) {
            $chap = if (Test-Path $chaperone) { Get-Content $chaperone -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
            if (-not $chap) { $chap = [pscustomobject]@{ jsonid = "chaperone_info"; universes = @(); version = 5 } }
            $chap.universes = @($chap.universes) + @($asvrUniverse | ConvertFrom-Json)
            [IO.File]::WriteAllText($chaperone, ($chap | ConvertTo-Json -Depth 32), $utf8)
            Write-Output "added a play space for ASVR (universe 2)"
        }
        Write-Output "ASVR on: start a VRChat client in VR (vrchat-clients.ps1 start -VrProfiles ...), which starts SteamVR; run ""off"" when done"
    }
    "off" {
        if ((Get-SteamVrProcesses).Count -gt 0) {
            if (Get-Process -Name VRChat -ErrorAction SilentlyContinue) {
                Write-Output "note: VRChat is running; a client in VR closes with SteamVR"
            }
            # SteamVR ignores a close request (vrmonitor's window, taskkill without /F, vrmonitor://quitprocess).
            # A helper can start while the rest shuts down: stop again until none is left for a moment.
            $deadline = (Get-Date).AddSeconds(15)
            $quiet = 0
            while ($quiet -lt 3 -and (Get-Date) -lt $deadline) {
                $left = Get-SteamVrProcesses
                if ($left.Count -gt 0) { $left | Stop-Process -Force -ErrorAction SilentlyContinue; $quiet = 0 } else { $quiet++ }
                Start-Sleep -Milliseconds 700
            }
            Write-Output "stopped SteamVR"
        }
        if (Get-Enabled) { Set-Enabled $false }
        Write-Output "ASVR off: the real headset works in SteamVR again"
    }
    "dashboard" {
        # SteamVR's dashboard can come up over the game (at start, or after the system button); it then takes the
        # controllers' input and covers the headset view. "dashboard" hides it; "dashboard show" shows it.
        $vrcmd = Join-Path $steam "steamapps\common\SteamVR\bin\win64\vrcmd.exe"
        $flag = if ($Rest -contains "show") { "--showdashboard" } else { "--hidedashboard" }
        $job = Start-Job { param($exe, $arg) & $exe $arg 2>&1 } -ArgumentList $vrcmd, $flag
        if (-not (Wait-Job $job -Timeout 10)) { Write-Output "vrcmd didn't answer (is SteamVR running?)" }
        Stop-Job $job; Remove-Job $job -Force
        Write-Output "dashboard: $(if ($flag -eq '--showdashboard') { 'shown' } else { 'hidden' })"
    }
    "ctl" {
        if (-not (Test-Path $ctl)) { Write-Output "ASVR isn't in $AsvrFolder (pass -AsvrFolder)"; exit 1 }
        & $ctl @Rest
        exit $LASTEXITCODE
    }
}
exit 0
