# Starts and stops VRChat clients for several-client checks in production, and finds their logs
# (vrchat-world-unity-automation skill). Each client is a VRChat profile logged in to its own account.
#
#   $script = "$HOME\.claude\skills\vrchat-world-unity-automation\vrchat-clients.ps1"
#   & $script start -Profiles 0,2 -Url "vrchat://launch?id=wrld_...:12345~private(usr_...)"
#   & $script stop [-Profiles 2]       # all VRChat clients when no profile is given
#   & $script clients                  # the running clients: pid, profile, account, log
#   & $script logs [-Minutes 30]       # each recent output log, its profile and account
#   & $script settings [-Enable]       # VRChat's OSC and "Allow Untrusted URLs" settings; -Enable turns both on
#   & $script osc -Profiles 2 -Address /input/MoveForward -Value 1 [-HoldSeconds 1]   # OSC input to a client
#   & $script screenshot -Profiles 2 [-OutFolder <folder>]   # a PNG of each client's window, even behind others
#
# The settings are global (every profile and account), in HKCU\Software\VRChat\VRChat. Each client reads them when it
# starts (its log says "Allow untrusted URLs:", shown by `clients` as urls; its "OSC enabled:" line didn't match
# whether OSC ran), and a running client may write its own value back when it closes. Turning them on is the
# developer's to allow: ask before -Enable.
#
# OSC: each client this starts listens on its own port, 9010 + 10 × profile (profile 2: 9030), and sends to the next
# one (9031): `--osc=<in>:127.0.0.1:<out>`. A client started otherwise (e.g. the developer's own) keeps VRChat's 9000.
# `osc` sends one message to each profile's port: -Value is an int ("1"), a float ("0.5"), true/false, or else a
# string. With -HoldSeconds, an int or float is sent back to 0 after that long (a button released, an axis centred).
# /chatbox/input gets the string and True (send it at once, without the keyboard).
#
# Clients start on desktop (--no-vr) unless their profile is in -VrProfiles. Stopping asks each client to close
# (taskkill without /F) and forces it after -WaitSeconds.
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet("start", "stop", "clients", "logs", "settings", "osc", "screenshot")][string]$Action,
    [string[]]$Profiles = @(),
    [string[]]$VrProfiles = @(),
    [string]$Url = "",
    [int]$Minutes = 30,
    [int]$WaitSeconds = 15,
    [string]$Launcher = "C:\Program Files (x86)\Steam\steamapps\common\VRChat\launch.exe",
    [string]$LogFolder = "$env:USERPROFILE\AppData\LocalLow\VRChat\VRChat",
    [switch]$Enable,
    [string]$Address = "",
    [string]$Value = "",
    [double]$HoldSeconds = 0,
    [string]$OutFolder = "$env:TEMP\vrchat-world-unity-automation\screenshots"
)

# Window capture: PrintWindow with PW_RENDERFULLCONTENT asks DWM for the window's own content, so a DirectX window
# behind others still comes out (a minimised one doesn't: it has nothing drawn).
function Initialize-WindowCapture {
    if ("VrcWindowCapture" -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class VrcWindowCapture {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    // Saves the window as a PNG; returns the share of sampled pixels that aren't black (0 means a blank capture).
    public static double Save(IntPtr hWnd, string path) {
        // Without this, on a scaled display GetWindowRect gives the size in scaled units, and the bitmap only holds
        // the window's top-left part.
        SetProcessDPIAware();
        RECT r;
        if (!GetWindowRect(hWnd, out r)) throw new InvalidOperationException("no window rectangle");
        int width = r.Right - r.Left, height = r.Bottom - r.Top;
        if (width <= 0 || height <= 0) throw new InvalidOperationException("the window has no size");
        using (Bitmap bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb)) {
            using (Graphics g = Graphics.FromImage(bitmap)) {
                IntPtr hdc = g.GetHdc();
                try { if (!PrintWindow(hWnd, hdc, 2)) throw new InvalidOperationException("PrintWindow failed"); }
                finally { g.ReleaseHdc(hdc); }
            }
            bitmap.Save(path, ImageFormat.Png);
            int lit = 0, samples = 0;
            for (int x = width / 20; x < width; x += Math.Max(1, width / 20))
                for (int y = height / 20; y < height; y += Math.Max(1, height / 20)) {
                    Color c = bitmap.GetPixel(x, y);
                    samples++;
                    if (c.R + c.G + c.B > 30) lit++;
                }
            return samples == 0 ? 0 : (double)lit / samples;
        }
    }
}
'@
}

# OSC ports of a client this script started: it listens on the first, and sends to the second.
function Get-OscPorts([int]$profileNumber) {
    $in = 9010 + 10 * $profileNumber
    @($in, ($in + 1))
}

# An OSC message: the address and type tags as 4-byte-padded strings, then big-endian arguments.
function New-OscPacket([string]$address, [object[]]$arguments) {
    $bytes = New-Object System.Collections.Generic.List[byte]
    function Add-String($text) {
        $b = [Text.Encoding]::UTF8.GetBytes($text)
        $bytes.AddRange($b)
        $pad = 4 - ($b.Length % 4)
        for ($i = 0; $i -lt $pad; $i++) { $bytes.Add(0) }
    }
    function Add-BigEndian([byte[]]$b) {
        if ([BitConverter]::IsLittleEndian) { [array]::Reverse($b) }
        $bytes.AddRange($b)
    }
    Add-String $address
    $tags = ","
    foreach ($a in $arguments) {
        if ($a -is [bool]) { $tags += $(if ($a) { "T" } else { "F" }) }
        elseif ($a -is [int]) { $tags += "i" }
        elseif ($a -is [single] -or $a -is [double]) { $tags += "f" }
        else { $tags += "s" }
    }
    Add-String $tags
    foreach ($a in $arguments) {
        if ($a -is [bool]) { continue }
        elseif ($a -is [int]) { Add-BigEndian ([BitConverter]::GetBytes([int]$a)) }
        elseif ($a -is [single] -or $a -is [double]) { Add-BigEndian ([BitConverter]::GetBytes([single]$a)) }
        else { Add-String ([string]$a) }
    }
    , $bytes.ToArray()
}

# -Value as a typed OSC argument.
function ConvertTo-OscValue([string]$text) {
    if ($text -match '^-?\d+$') { return [int]$text }
    if ($text -match '^-?\d*\.\d+$') { return [single]::Parse($text, [Globalization.CultureInfo]::InvariantCulture) }
    if ($text -eq "true") { return $true }
    if ($text -eq "false") { return $false }
    $text
}

$registryKey = "HKCU:\Software\VRChat\VRChat"
$settingValues = [ordered]@{ "OSC" = "VRC_INPUT_OSC_h1104161515"; "Allow Untrusted URLs" = "VRC_ALLOW_UNTRUSTED_URL_h3795044449" }

# Each setting's name, registry value name and whether it's on ($null when VRChat hasn't stored it yet).
function Get-Settings {
    $key = Get-Item $registryKey -ErrorAction SilentlyContinue
    foreach ($name in $settingValues.Keys) {
        $value = $null
        if ($key) { $value = $key.GetValue($settingValues[$name]) }
        [pscustomobject]@{ Name = $name; Value = $settingValues[$name]; On = $(if ($null -eq $value) { $null } else { $value -eq 1 }) }
    }
}

# Profile lists as numbers. Run with powershell -File (as from Bash), "-Profiles 0,2" arrives as the one string
# "0,2" rather than an array, so each entry is split on commas.
function ConvertTo-Numbers($list) {
    @($list | ForEach-Object { "$_" -split ',' } | Where-Object { $_.Trim() -ne '' } | ForEach-Object { [int]$_.Trim() })
}
$profileNumbers = ConvertTo-Numbers $Profiles
$vrProfileNumbers = ConvertTo-Numbers $VrProfiles

# The profile a client was started with (0 when its log names none) and the account it's logged in as.
function Read-Log($path) {
    $profileNumber = 0
    $arg = Select-String -Path $path -Pattern 'Arg: --profile=(\d+)' | Select-Object -First 1
    if ($arg) { $profileNumber = [int]$arg.Matches[0].Groups[1].Value }
    $account = "(not logged in yet)"
    # Older clients log "User Authenticated: <name> (usr_…)"; current ones "[Authentication - …] Preforming post login
    # checks for <name> (usr_…)" (VRChat's spelling).
    $auth = Select-String -Path $path -Pattern 'User Authenticated: (.+) \(usr_', 'post login checks for (.+) \(usr_' |
        Select-Object -First 1
    if ($auth) { $account = $auth.Matches[0].Groups[1].Value }
    # What the client read at startup: "    OSC enabled: True" and "    Allow untrusted URLs: True".
    $osc = Select-String -Path $path -Pattern '^\s+OSC enabled: (\w+)' | Select-Object -First 1
    $urls = Select-String -Path $path -Pattern '^\s+Allow untrusted URLs: (\w+)' | Select-Object -First 1
    [pscustomobject]@{
        Profile = $profileNumber; Account = $account
        Osc = $(if ($osc) { $osc.Matches[0].Groups[1].Value } else { "?" })
        Urls = $(if ($urls) { $urls.Matches[0].Groups[1].Value } else { "?" })
    }
}

# The running VRChat clients with their logs. Easy Anti-Cheat hides a client's command line, so each process is
# matched to the log created within a few seconds of its start, and the profile is read from that log. Clients
# started a few seconds apart fall in each other's window, so the processes take logs in start order, each the
# earliest one no earlier process has taken.
function Get-Clients {
    $logs = @(Get-ChildItem -Path $LogFolder -Filter "output_log_*.txt")
    $taken = @{}
    Get-Process -Name VRChat -ErrorAction SilentlyContinue | Sort-Object StartTime | ForEach-Object {
        $start = $_.StartTime
        $log = $logs | Where-Object {
            -not $taken.ContainsKey($_.FullName) -and
            $_.CreationTime -ge $start.AddSeconds(-2) -and $_.CreationTime -le $start.AddSeconds(30)
        } | Sort-Object CreationTime | Select-Object -First 1
        if ($log) { $taken[$log.FullName] = $true }
        $info = [pscustomobject]@{ Profile = -1; Account = "(no log found)"; Osc = "?"; Urls = "?" }
        if ($log) { $info = Read-Log $log.FullName }
        [pscustomobject]@{
            Id = $_.Id; Profile = $info.Profile; Account = $info.Account; Osc = $info.Osc; Urls = $info.Urls
            Log = $(if ($log) { $log.FullName } else { "" })
        }
    }
}

switch ($Action) {
    "start" {
        if ($Url -eq "" -or $profileNumbers.Count -eq 0) { throw "start needs -Profiles and -Url" }
        foreach ($s in Get-Settings) {
            if ($s.On -ne $true) {
                Write-Output "warning: VRChat's $($s.Name) setting is off: the clients start without it (settings -Enable turns it on; ask first)"
            }
        }
        foreach ($p in $profileNumbers) {
            $arguments = @("--profile=$p")
            if ($vrProfileNumbers -notcontains $p) { $arguments += "--no-vr" }
            $ports = Get-OscPorts $p
            $arguments += "--osc=$($ports[0]):127.0.0.1:$($ports[1])"
            $arguments += "`"$Url`""
            Start-Process -FilePath $Launcher -ArgumentList $arguments
            Write-Output "started profile $p"
            # The clients log in one after another more reliably than all at once.
            Start-Sleep -Seconds 5
        }
    }
    "stop" {
        $clients = @(Get-Clients | Where-Object { $profileNumbers.Count -eq 0 -or $profileNumbers -contains $_.Profile })
        if ($clients.Count -eq 0) { Write-Output "no client to stop"; break }
        foreach ($c in $clients) { & taskkill.exe /PID $c.Id | Out-Null }
        $deadline = (Get-Date).AddSeconds($WaitSeconds)
        while ((Get-Date) -lt $deadline) {
            $left = @($clients | Where-Object { Get-Process -Id $_.Id -ErrorAction SilentlyContinue })
            if ($left.Count -eq 0) { break }
            Start-Sleep -Milliseconds 500
        }
        foreach ($c in $clients) {
            if (Get-Process -Id $c.Id -ErrorAction SilentlyContinue) {
                & taskkill.exe /F /PID $c.Id | Out-Null
                Write-Output "forced profile $($c.Profile) (pid $($c.Id)) to close"
            } else {
                Write-Output "closed profile $($c.Profile) (pid $($c.Id))"
            }
        }
    }
    "clients" {
        Get-Clients | ForEach-Object { Write-Output "pid $($_.Id)`tprofile $($_.Profile)`t$($_.Account)`turls $($_.Urls)`t$($_.Log)" }
    }
    "logs" {
        $since = (Get-Date).AddMinutes(-$Minutes)
        Get-ChildItem -Path $LogFolder -Filter "output_log_*.txt" | Where-Object { $_.LastWriteTime -ge $since } |
            Sort-Object LastWriteTime | ForEach-Object {
                $info = Read-Log $_.FullName
                Write-Output ("$($_.FullName)`tprofile $($info.Profile)`t$($info.Account)`t" +
                    $_.LastWriteTime.ToString('HH:mm:ss'))
            }
    }
    "screenshot" {
        if ($profileNumbers.Count -eq 0) { throw "screenshot needs -Profiles" }
        Initialize-WindowCapture
        New-Item -ItemType Directory -Force $OutFolder | Out-Null
        $clients = @(Get-Clients)
        foreach ($p in $profileNumbers) {
            $client = $clients | Where-Object { $_.Profile -eq $p } | Select-Object -First 1
            if (-not $client) { Write-Output "profile ${p}: no client running"; continue }
            $hWnd = (Get-Process -Id $client.Id).MainWindowHandle
            if ($hWnd -eq [IntPtr]::Zero) { Write-Output "profile ${p}: its window isn't open yet"; continue }
            if ([VrcWindowCapture]::IsIconic($hWnd)) {
                Write-Output "profile ${p}: its window is minimised, which can't be captured: restore it first"
                continue
            }
            $path = Join-Path $OutFolder ("profile{0}-{1}.png" -f $p, (Get-Date).ToString("yyyyMMdd-HHmmss"))
            $lit = [VrcWindowCapture]::Save($hWnd, $path)
            $note = if ($lit -eq 0) { " (all black: the capture may have failed)" } else { "" }
            Write-Output "profile ${p}: $path$note"
        }
    }
    "osc" {
        if ($Address -eq "" -or $profileNumbers.Count -eq 0) { throw "osc needs -Profiles and -Address (and -Value)" }
        $argument = ConvertTo-OscValue $Value
        $arguments = @($argument)
        if ($Address -eq "/chatbox/input") { $arguments = @([string]$Value, $true) }
        $udp = New-Object Net.Sockets.UdpClient
        try {
            foreach ($p in $profileNumbers) {
                $port = (Get-OscPorts $p)[0]
                $packet = New-OscPacket $Address $arguments
                [void]$udp.Send($packet, $packet.Length, "127.0.0.1", $port)
                Write-Output "profile ${p}: sent $Address $($arguments -join ' ') to port $port"
            }
            if ($HoldSeconds -gt 0 -and ($argument -is [int] -or $argument -is [single])) {
                Start-Sleep -Milliseconds ([int]($HoldSeconds * 1000))
                $zero = if ($argument -is [int]) { [int]0 } else { [single]0 }
                foreach ($p in $profileNumbers) {
                    $port = (Get-OscPorts $p)[0]
                    $packet = New-OscPacket $Address @($zero)
                    [void]$udp.Send($packet, $packet.Length, "127.0.0.1", $port)
                }
                Write-Output "released after $HoldSeconds s ($Address 0)"
            }
        } finally { $udp.Close() }
    }
    "settings" {
        if ($Enable) {
            if (-not (Test-Path $registryKey)) { New-Item -Path $registryKey -Force | Out-Null }
            foreach ($s in Get-Settings) {
                if ($s.On -ne $true) {
                    New-ItemProperty -Path $registryKey -Name $s.Value -PropertyType DWord -Value 1 -Force | Out-Null
                    Write-Output "turned on $($s.Name)"
                }
            }
        }
        foreach ($s in Get-Settings) {
            $state = if ($null -eq $s.On) { "not set" } elseif ($s.On) { "on" } else { "off" }
            Write-Output "$($s.Name): $state ($($s.Value))"
        }
        $running = @(Get-Clients)
        if ($running.Count -gt 0) {
            Write-Output ("note: $($running.Count) client(s) running; they keep what they read at start (urls in " +
                "clients) and may write their own value back when they close")
        }
    }
}