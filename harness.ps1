# The test harness's server and its command line (vrchat-world-unity-automation skill). A world built with the harness
# (the trigger's `buildtest harness` or `upload harness`) has each client long-poll this computer for commands, at
# http://127.0.0.1:<port>/poll/<account index>, and log each command's outcome to its output log.
#
#   $script = "$HOME\.claude\skills\vrchat-world-unity-automation\harness.ps1"
#   & $script port -Project <path>             # the project's port; picks a free one into TestingAutomation.md if none
#   & $script serve -Project <path>            # the server: run it in the background while clients test
#   & $script send -Project <path> -Account <index or name> "teleport 0 1 5 180" "event Open #0"
#   & $script status -Project <path> -Account <index or name>    # the client's latest status line
#
# Settings: TestingAutomation.md's "Test harness" section (- **Port:** …, - **Accounts:** `name`, …). Commands for an
# account are queued in Temp/TestHarness/queue-<index>.txt in the project; the server hands every waiting one to that
# account's next poll, and answers a poll with nothing after -HoldSeconds so other string downloads in the world get
# their turn (VRChat runs one at a time, at most one every 5 s).
#
# send waits for each command's outcome in that client's output log and exits 0 when all are done, 1 when one failed,
# 2 when one had no outcome within -TimeoutSeconds, 4 when it can't send (no server, no client polling as the account).
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet("port", "serve", "send", "status")][string]$Action,
    [Parameter(Mandatory = $true)][string]$Project,
    [string]$Account = "",
    [int]$TimeoutSeconds = 60,
    [int]$HoldSeconds = 20,
    [int]$Minutes = 240,
    [string]$LogFolder = "$env:USERPROFILE\AppData\LocalLow\VRChat\VRChat",
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Commands
)
$ErrorActionPreference = "Stop"
$Project = (Resolve-Path $Project).Path
$settingsPath = Join-Path $Project "TestingAutomation.md"
$folder = Join-Path $Project "Temp\TestHarness"
$utf8 = New-Object Text.UTF8Encoding($false)

function Read-Settings {
    if (-not (Test-Path $settingsPath)) { throw "no TestingAutomation.md in $Project (run install.ps1)" }
    $text = [IO.File]::ReadAllText($settingsPath, $utf8)
    $port = 0
    if ($text -match '(?m)^\s*-\s*\*\*Port:\*\*\s*(\d+)') { $port = [int]$Matches[1] }
    $accounts = @()
    if ($text -match '(?m)^\s*-\s*\*\*Accounts:\*\*(.*)$') {
        $accounts = @([regex]::Matches($Matches[1], '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value })
    }
    [pscustomobject]@{ Text = $text; Port = $port; Accounts = $accounts }
}

function Test-Listening($port) {
    [bool](Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue)
}

# The account's index and name, from an index or a name.
function Resolve-Account($settings) {
    if ($Account -eq "") { throw "give -Account (an index or a name from the Accounts line)" }
    $index = -1
    if ($Account -match '^\d+$') { $index = [int]$Account }
    else { $index = [array]::IndexOf($settings.Accounts, $Account) }
    if ($index -lt 0 -or $index -ge $settings.Accounts.Count) {
        throw "no account $Account in TestingAutomation.md's Accounts ($($settings.Accounts -join ', '))"
    }
    [pscustomobject]@{ Index = $index; Name = $settings.Accounts[$index] }
}

# The newest client log in which the harness polls as that account; $null when there's none.
function Find-ClientLog($name) {
    $needle = "[TestHarness] polling as $name on "
    Get-ChildItem $LogFolder -Filter "output_log_*.txt" | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-1) } |
        Sort-Object CreationTime -Descending | Where-Object {
            Select-String -Path $_.FullName -Pattern $needle -SimpleMatch -Quiet -Encoding UTF8
        } | Select-Object -First 1
}

# The log's text from byte $from on (the client keeps writing it, so it's opened shared).
function Read-From($path, [long]$from) {
    $stream = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($stream.Length -le $from) { return "" }
        $stream.Seek($from, 'Begin') | Out-Null
        $reader = New-Object IO.StreamReader($stream, $utf8)
        return $reader.ReadToEnd()
    } finally { $stream.Close() }
}

function Get-Length($path) {
    $stream = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    try { return $stream.Length } finally { $stream.Close() }
}

switch ($Action) {
    "port" {
        $settings = Read-Settings
        if ($settings.Port -gt 0) { Write-Output $settings.Port; break }
        $used = @((Get-NetTCPConnection).LocalPort)
        do { $port = Get-Random -Minimum 20000 -Maximum 60000 } while ($used -contains $port)
        $newline = if ($settings.Text -match "`r`n") { "`r`n" } else { "`n" }
        if ($settings.Text -match '(?m)^\s*-\s*\*\*Port:\*\*.*$') {
            $text = [regex]::Replace($settings.Text, '(?m)^(\s*-\s*\*\*Port:\*\*).*?(\r?)$', "`${1} $port`${2}", 1)
        } else {
            $text = $settings.Text.TrimEnd() + $newline + $newline + "## Test harness" + $newline + $newline +
                "- **Port:** $port" + $newline + "- **Accounts:** " + $newline
        }
        [IO.File]::WriteAllText($settingsPath, $text, $utf8)
        Write-Output $port
    }

    "serve" {
        $settings = Read-Settings
        if ($settings.Port -le 0) { throw "TestingAutomation.md has no Port yet: run harness.ps1 port" }
        New-Item -ItemType Directory -Force $folder | Out-Null
        $serverLog = Join-Path $folder "server.log"
        function Write-ServerLine($text) {
            $line = (Get-Date).ToString("HH:mm:ss") + " " + $text
            Write-Output $line
            [IO.File]::AppendAllText($serverLog, $line + "`r`n", $utf8)
        }
        $listeners = @(
            [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $settings.Port),
            [Net.Sockets.TcpListener]::new([Net.IPAddress]::IPv6Loopback, $settings.Port)
        )
        try { foreach ($l in $listeners) { $l.Start() } }
        catch { throw "can't listen on port $($settings.Port) (already serving?): $($_.Exception.Message)" }
        Write-ServerLine "serving port $($settings.Port) for $($settings.Accounts.Count) accounts until $((Get-Date).AddMinutes($Minutes).ToString('HH:mm'))"

        $held = New-Object System.Collections.ArrayList
        $end = (Get-Date).AddMinutes($Minutes)

        # Every waiting command for the account, taken from its queue file (renamed first, so a send appending at the
        # same moment writes a new file rather than into the one being read).
        function Take-Commands($index) {
            $queue = Join-Path $folder "queue-$index.txt"
            if (-not (Test-Path $queue)) { return "" }
            $taking = Join-Path $folder "taking-$index.txt"
            try { Move-Item $queue $taking -Force } catch { return "" }
            $text = [IO.File]::ReadAllText($taking, $utf8)
            Remove-Item $taking
            return $text.Trim()
        }

        function Send-Answer($entry, $body) {
            $bytes = $utf8.GetBytes($body)
            $head = "HTTP/1.1 200 OK`r`nContent-Type: text/plain; charset=utf-8`r`nCache-Control: no-store`r`n" +
                "Content-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
            try {
                $all = [Text.Encoding]::ASCII.GetBytes($head) + $bytes
                $stream = $entry.Client.GetStream()
                $stream.Write($all, 0, $all.Length)
                $stream.Flush()
            } catch {
                Write-ServerLine "account $($entry.Index): the answer didn't reach the client: $($_.Exception.Message)"
            }
            $entry.Client.Close()
        }

        try {
            while ((Get-Date) -lt $end) {
                foreach ($l in $listeners) {
                    while ($l.Pending()) {
                        $client = $l.AcceptTcpClient()
                        $client.ReceiveTimeout = 2000
                        $request = ""
                        try {
                            $reader = New-Object IO.StreamReader($client.GetStream(), [Text.Encoding]::ASCII)
                            $request = $reader.ReadLine()
                            while ($true) { $h = $reader.ReadLine(); if ([string]::IsNullOrEmpty($h)) { break } }
                        } catch { }
                        if ($request -match '^GET /poll/(\d+)') {
                            [void]$held.Add([pscustomobject]@{
                                Client = $client; Index = [int]$Matches[1]; Due = (Get-Date).AddSeconds($HoldSeconds)
                            })
                        } else {
                            Write-ServerLine "not a poll: $request"
                            $client.Close()
                        }
                    }
                }
                foreach ($entry in @($held)) {
                    $commands = Take-Commands $entry.Index
                    if ($commands -ne "") {
                        Send-Answer $entry $commands
                        $count = @($commands -split "`n").Count
                        Write-ServerLine "account $($entry.Index): sent $count command(s)"
                        $held.Remove($entry)
                    } elseif ((Get-Date) -ge $entry.Due) {
                        Send-Answer $entry ""
                        $held.Remove($entry)
                    } elseif ($entry.Client.Client.Poll(0, [Net.Sockets.SelectMode]::SelectRead) -and
                        $entry.Client.Client.Available -eq 0) {
                        $entry.Client.Close() # the client left
                        $held.Remove($entry)
                    }
                }
                Start-Sleep -Milliseconds 100
            }
        } finally {
            foreach ($l in $listeners) { $l.Stop() }
            Write-ServerLine "stopped"
        }
    }

    "send" {
        $settings = Read-Settings
        $who = Resolve-Account $settings
        if ($Commands.Count -eq 0) { throw "give one or more commands" }
        if (-not (Test-Listening $settings.Port)) {
            Write-Output "the harness server isn't running on port $($settings.Port): start harness.ps1 serve in the background"
            exit 4
        }
        $log = Find-ClientLog $who.Name
        if (-not $log) {
            Write-Output "no client log has the harness polling as $($who.Name) (is a client with a harness build in the world?)"
            exit 4
        }
        # The client reads "Allow Untrusted URLs" at startup; without it, its polls of this computer can't load.
        if (Select-String -Path $log.FullName -Pattern '^\s+Allow untrusted URLs: False' -Quiet) {
            Write-Output ("$($who.Name)'s client started with VRChat's ""Allow Untrusted URLs"" off, so the harness can't " +
                "reach the server: turn it on (vrchat-clients.ps1 settings -Enable, after asking) and restart that client")
            exit 4
        }
        $from = Get-Length $log.FullName
        New-Item -ItemType Directory -Force $folder | Out-Null
        $ids = @()
        $lines = @()
        $stamp = Get-Random -Maximum 0xFFFFFF
        for ($i = 0; $i -lt $Commands.Count; $i++) {
            $id = "c{0:x6}{1}" -f $stamp, $i
            $ids += $id
            $lines += "$id $($Commands[$i].Trim())"
        }
        $queue = Join-Path $folder "queue-$($who.Index).txt"
        for ($try = 0; ; $try++) {
            try { [IO.File]::AppendAllText($queue, ($lines -join "`n") + "`n", $utf8); break }
            catch [IO.IOException] { if ($try -ge 20) { throw }; Start-Sleep -Milliseconds 100 }
        }
        Write-Output "sent to $($who.Name) ($(Split-Path $log.FullName -Leaf)):"
        $lines | ForEach-Object { Write-Output "  $_" }

        $pending = [System.Collections.Generic.List[string]]::new()
        $ids | ForEach-Object { $pending.Add($_) }
        $failed = $false
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        $buffer = ""
        while ($pending.Count -gt 0 -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 250
            $new = Read-From $log.FullName $from
            if ($new -eq "") { continue }
            $from += $utf8.GetByteCount($new)
            $buffer += $new
            $cut = $buffer.LastIndexOf("`n")
            if ($cut -lt 0) { continue }
            $complete = $buffer.Substring(0, $cut)
            $buffer = $buffer.Substring($cut + 1)
            foreach ($raw in $complete -split "`r?`n") {
                # The chunk's last line still ends in `r (the cut was at its `n), which "$" in the pattern won't pass.
                $line = $raw.TrimEnd("`r")
                if ($line -notmatch '\[TestHarness\] (done|failed) (c[0-9a-f]+)(:.*)?$') { continue }
                $outcome = $Matches[1]; $id = $Matches[2]
                if (-not $pending.Contains($id)) { continue }
                $pending.Remove($id) | Out-Null
                if ($outcome -eq "failed") { $failed = $true }
                Write-Output ($line -replace '^.*?\[TestHarness\] ', '')
            }
        }
        if ($pending.Count -gt 0) {
            Write-Output "no outcome within $TimeoutSeconds s for: $($pending -join ', ') (is the server running, and the client still in the world?)"
            exit 2
        }
        if ($failed) { exit 1 }
        exit 0
    }

    "status" {
        $settings = Read-Settings
        $who = Resolve-Account $settings
        $log = Find-ClientLog $who.Name
        if (-not $log) { Write-Output "no client log has the harness polling as $($who.Name)"; exit 4 }
        $last = Select-String -Path $log.FullName -Pattern '[TestHarness] status ' -SimpleMatch -Encoding UTF8 |
            Select-Object -Last 1
        if (-not $last) { Write-Output "no status line yet"; exit 4 }
        Write-Output ($last.Line -replace '^(\S+ \S+).*?\[TestHarness\] ', '$1 ')
    }
}
