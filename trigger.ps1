# Queues editor trigger commands in a Unity project and waits for each one's outcome
# (vrchat-world-unity-automation skill). Prints the trigger's new log lines as they come, then exits:
#   0  every command ended with its "done" line;
#   1  a command ended with its "failed or stopped" line (see SKILL.md's table);
#   2  no outcome in time: says what the trigger last wrote, when the Editor log was last written, and any dialog
#      open in that project's Unity editor;
#   3  a dialog in that Unity editor is waiting for an answer: prints its title, text and buttons. Answer it (dialogs.ps1
#      -Press, or the developer), then run this again with -Resume to go on waiting for the same commands.
#
#   $script = "$HOME\.claude\skills\vrchat-world-unity-automation\trigger.ps1"
#   & $script -Project <path> refresh "menu Tools/My Tool/Build" "play 420 [Test] done|passed"
#   & $script -Project <path> -Resume
#   powershell -ExecutionPolicy Bypass -File <script> -Project <path> refresh save     # from Bash
#
# Each command gets -TimeoutSeconds (default 300) to end; a play also gets its own seconds, and an upload or platform
# switch 1800 s. Unity clears Temp/ when it opens a project, which deletes a queue written before then: commands that
# vanish from the queue unanswered are queued again. One dialog is answered here without stopping: VRChat's native
# "Copyright ownership agreement" dialog, pressed OK only while the trigger says the developer opted in (AcceptCopyright,
# see SKILL.md) for the upload under way.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory = $true)][string]$Project,
    [int]$TimeoutSeconds = 300,
    [switch]$Resume,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Commands
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "UnityDialogs.ps1")
$Project = (Resolve-Path $Project).Path
$folder = Join-Path $Project "Temp\EditorTrigger"
$queuePath = Join-Path $folder "queue.txt"
$logPath = Join-Path $folder "log.txt"
$waitPath = Join-Path $folder "wait.json"           # what a run left waiting for, for -Resume
$acceptPath = Join-Path $folder "accept-copyright.txt" # written by the trigger during an opted-in upload
$editorLog = Join-Path $env:LOCALAPPDATA "Unity\Editor\Editor.log"
$copyrightTitle = "Copyright ownership agreement"
$dialogPollSeconds = 3

# Each log line starts with the time ("12:43:51 refreshed"); the outcome texts match what follows it. $null when the
# file is busy. The leading commas keep an empty or one-line array from being unrolled into $null or a string.
function Get-LogLines {
    if (-not (Test-Path $logPath)) { return , @() }
    try {
        return , @(Get-Content $logPath -Encoding UTF8 | ForEach-Object { $_ -replace '^\d\d:\d\d:\d\d ', '' })
    } catch { return $null }
}

# The command's outcome for a log line: "done", "failed", or $null while it's still running.
function Get-Outcome($verb, $line) {
    if ($line -like "unknown command: *") { return "failed" }
    switch ($verb) {
        "refresh" { if ($line -eq "refreshed") { "done" } elseif ($line -like "refresh: *") { "failed" } }
        "select" { if ($line -like "selected *") { "done" } elseif ($line -like "select: *") { "failed" } }
        "menu" { if ($line -like "ran *") { "done" } elseif ($line -like "menu: *") { "failed" } }
        "save" { if ($line -eq "saved the open scenes") { "done" } elseif ($line -eq "save failed") { "failed" } }
        "play" { if ($line -like "Play Mode ended, *") { "done" } elseif ($line -like "play: *") { "failed" } }
        "stop" { if ($line -like "Play Mode ended, *") { "done" } elseif ($line -like "stop: *") { "failed" } }
        "platform" {
            if ($line -like "platform: now *" -or $line -like "platform: is *") { "done" }
            elseif ($line -like "platform: *" -and $line -notlike "platform: switching to *") { "failed" }
        }
        "login" { if ($line -like "login: logged in as *") { "done" } elseif ($line -like "login: *") { "failed" } }
        "upload" {
            if ($line -eq "upload: done") { "done" }
            elseif ($line -like "upload failed*") { "failed" }
            elseif ($line -like "upload: *" -and $line -notlike "upload: building and uploading*" -and
                $line -notlike "upload: waiting for the developer*" -and $line -notlike "upload: AcceptCopyright*" -and
                $line -notlike "upload: accepted*" -and $line -notlike "upload: logged in as *" -and
                $line -notlike "upload: test harness *") { "failed" }
        }
        "buildtest" {
            if ($line -eq "buildtest: done") { "done" }
            elseif ($line -like "buildtest failed*") { "failed" }
            elseif ($line -like "buildtest: *" -and $line -notlike "buildtest: building *" -and
                $line -notlike "buildtest: test harness *" -and $line -notlike "buildtest: couldn't turn on *") { "failed" }
        }
        "buildreload" {
            if ($line -like "buildreload: done*") { "done" }
            elseif ($line -like "buildreload failed*") { "failed" }
            elseif ($line -like "buildreload: *" -and $line -notlike "buildreload: building *" -and
                $line -notlike "buildreload: test harness *") { "failed" }
        }
        "testlast" {
            if ($line -eq "testlast: done") { "done" }
            elseif ($line -like "testlast failed*") { "failed" }
            elseif ($line -like "testlast: *" -and $line -notlike "testlast: starting *" -and
                $line -notlike "testlast: couldn't turn on *") { "failed" }
        }
        "reloadlast" { if ($line -like "reloadlast: done*") { "done" } elseif ($line -like "reloadlast: *") { "failed" } }
    }
}

function Get-Timeout($command) {
    $parts = $command -split ' ', 3
    if ($parts[0] -in @("upload", "platform", "buildtest", "buildreload", "testlast")) { return 1800 }
    if ($parts[0] -eq "play" -and $parts.Count -gt 1 -and $parts[1] -match '^\d+(\.\d+)?$') {
        return $TimeoutSeconds + [double]$parts[1]
    }
    $TimeoutSeconds
}

function Save-WaitState {
    @{ commands = $Commands; index = $index; echoed = $echoed; seen = $seen } | ConvertTo-Json |
        Set-Content -Path $waitPath -Encoding UTF8
}

$unityIds = Get-UnityProcessIds $Project
if ($unityIds.Count -eq 0) {
    Write-Output "note: no Unity editor shows $Project on its command line; the commands wait for one to open it"
}

if ($Resume) {
    if (-not (Test-Path $waitPath)) { throw "nothing to resume: no $waitPath" }
    $state = Get-Content $waitPath -Raw | ConvertFrom-Json
    $Commands = @($state.commands)
    $index = [int]$state.index
    $echoed = [bool]$state.echoed
    $seen = [int]$state.seen
    Write-Output "resuming: $($Commands[$index..($Commands.Count - 1)] -join ' / ')"
} else {
    $Commands = @($Commands | Where-Object { $_ -and $_.Trim() -ne "" } | ForEach-Object { $_.Trim() })
    if ($Commands.Count -eq 0) { throw "give at least one command, e.g. refresh (or -Resume)" }
    # The SDK's Build & Test starts profiles 0, 1, 2…: a client already running on one of those (often the
    # developer's own) would get a second client on its account. So buildtest (or testlast, which starts clients the
    # same way) isn't queued then, unless it says force.
    foreach ($command in $Commands) {
        $words = @($command -split '\s+')
        if ($words[0] -notin @("buildtest", "testlast") -or $words -contains "force") { continue }
        $count = 1
        foreach ($w in $words[1..($words.Count)]) { if ($w -match '^\d+$') { $count = [int]$w } }
        if ($count -eq 0) { continue }
        $busy = @(& (Join-Path $PSScriptRoot "vrchat-clients.ps1") clients | ForEach-Object {
            if ($_ -match "^pid (\d+)\tprofile (\d+)\t([^\t]*)" -and [int]$Matches[2] -lt $count) {
                "profile $($Matches[2]) ($($Matches[3]), pid $($Matches[1]))"
            }
        })
        if ($busy.Count -gt 0) {
            Write-Output ("$command`: not queued: Build & Test would start profiles 0 to $($count - 1), and a client " +
                "already runs on $($busy -join ', '); it may be the developer's. Close it, or ask the developer and " +
                "add force to start anyway. Nothing was queued.")
            exit 1
        }
    }
    $lines = Get-LogLines
    $seen = if ($null -ne $lines) { $lines.Count } else { 0 }
    New-Item -ItemType Directory -Force $folder | Out-Null
    Add-Content -Path $queuePath -Value $Commands -Encoding UTF8
    $index = 0               # the command being waited for
    $echoed = $false         # whether its "> command" line has been logged
}

$exitCode = 0
$deadline = (Get-Date).AddSeconds((Get-Timeout $Commands[$index]))
$lostPolls = 0
$nextDialogPoll = (Get-Date).AddSeconds($dialogPollSeconds)
$dialogSeen = @{}            # handle -> polls in a row it was open
while ($index -lt $Commands.Count) {
    Start-Sleep -Milliseconds 500
    $queueText = if (Test-Path $queuePath) { try { Get-Content $queuePath -Raw } catch { $null } } else { "" }
    $lines = Get-LogLines
    if ($null -eq $lines) { continue }
    if ($lines.Count -lt $seen) { $seen = 0 }   # Temp/ was cleared: a new log
    for ($i = $seen; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        Write-Output $line
        if ($index -ge $Commands.Count) { continue }
        $command = $Commands[$index]
        if (-not $echoed) {
            if ($line -eq "> $command") { $echoed = $true }
            continue
        }
        $outcome = Get-Outcome (($command -split ' ', 2)[0]) $line
        if ($null -eq $outcome) { continue }
        if ($outcome -eq "failed") { $exitCode = 1 }
        $index++
        $echoed = $false
        if ($index -lt $Commands.Count) { $deadline = (Get-Date).AddSeconds((Get-Timeout $Commands[$index])) }
    }
    $seen = $lines.Count
    if ($index -ge $Commands.Count) { break }

    # Commands gone from the queue but never logged were lost (Temp/ cleared as Unity opened the project): queue them
    # again. Two polls in a row, so a command the trigger has just taken but not logged yet isn't queued twice.
    $pending = @($Commands[$index..($Commands.Count - 1)])
    if (-not $echoed -and $null -ne $queueText -and -not ($pending | Where-Object { $queueText.Contains($_) })) {
        $lostPolls++
        if ($lostPolls -ge 2) {
            New-Item -ItemType Directory -Force $folder | Out-Null
            Add-Content -Path $queuePath -Value $pending -Encoding UTF8
            Write-Output "note: the queue was cleared before the trigger read it; queued again: $($pending -join ' / ')"
            $lostPolls = 0
        }
    } else {
        $lostPolls = 0
    }

    # Dialogs: one open for two polls in a row (so not one closing by itself) and waiting for an answer stops the wait.
    if ((Get-Date) -gt $nextDialogPoll) {
        $nextDialogPoll = (Get-Date).AddSeconds($dialogPollSeconds)
        if ($unityIds.Count -eq 0) { $unityIds = Get-UnityProcessIds $Project }
        $open = @(Get-UnityDialogs $unityIds | Where-Object { Test-BlockingDialog $_ })
        $stillOpen = @{}
        foreach ($dialog in $open) {
            $key = [string]$dialog.Handle
            $stillOpen[$key] = 1 + $(if ($dialogSeen.ContainsKey($key)) { $dialogSeen[$key] } else { 0 })
        }
        $dialogSeen = $stillOpen
        foreach ($dialog in $open) {
            if ($dialogSeen[[string]$dialog.Handle] -lt 2) { continue }
            $optedIn = (Test-Path $acceptPath) -and ((Get-Content $acceptPath -Raw).Trim() -eq "yes")
            if ($dialog.Title -eq $copyrightTitle -and $optedIn -and (Invoke-UnityDialogButton $dialog "OK")) {
                Write-Output "pressed OK on VRChat's copyright agreement dialog (AcceptCopyright)"
                $dialogSeen.Remove([string]$dialog.Handle)
                continue
            }
            Write-Output "blocked by a dialog while waiting for: $($Commands[$index])"
            Write-Output (Format-UnityDialog $dialog)
            Write-Output "answer it (dialogs.ps1 -Press <button>, or the developer), then run trigger.ps1 -Resume"
            Save-WaitState
            exit 3
        }
    }

    if ((Get-Date) -gt $deadline) {
        $last = if ($lines.Count -gt 0) { $lines[-1] } else { "(the trigger's log is empty)" }
        Write-Output "timed out waiting for: $($Commands[$index])$(if (-not $echoed) { ' (not started)' })"
        Write-Output "trigger's last line: $last"
        if (Test-Path $editorLog) {
            $age = [int]((Get-Date) - (Get-Item $editorLog).LastWriteTime).TotalSeconds
            Write-Output "Editor log last written $age s ago"
        }
        if ($unityIds.Count -eq 0) {
            Write-Output "no Unity editor has $Project open"
        } else {
            Get-UnityDialogs $unityIds | ForEach-Object { Write-Output (Format-UnityDialog $_) }
        }
        Save-WaitState
        exit 2
    }
}
if (Test-Path $waitPath) { Remove-Item $waitPath -ErrorAction SilentlyContinue }
exit $exitCode
