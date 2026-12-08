# Shows a Windows notification (toast) to the developer (vrchat-world-unity-automation skill), e.g. when the VRChat
# SDK is signed out or a dialog in Unity needs them. The editor trigger has its own copy of this for the SDK's
# sign-in. Only reaches someone at this computer: when the developer may be away, tell them through the session too.
#
#   & "$HOME\.claude\skills\vrchat-world-unity-automation\notify.ps1" -Title "Unity" -Message "The SDK is signed out"
param(
    [Parameter(Mandatory = $true)][string]$Title,
    [Parameter(Mandatory = $true)][string]$Message
)
$ErrorActionPreference = "Stop"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
$escape = { param($text) [Security.SecurityElement]::Escape($text) }
$xml = New-Object Windows.Data.Xml.Dom.XmlDocument
$xml.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$(& $escape $Title)</text>" +
    "<text>$(& $escape $Message)</text></binding></visual></toast>")
# Shown as Windows PowerShell's, an app ID every Windows 10 and 11 has registered.
$appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show(
    (New-Object Windows.UI.Notifications.ToastNotification $xml))
