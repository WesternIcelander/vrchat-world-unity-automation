# Functions for the dialogs of the Unity editor that has a project open (vrchat-world-unity-automation skill), dot-
# sourced by trigger.ps1 and dialogs.ps1. A dialog is a visible native #32770 window of that Unity process (an editor
# script's EditorUtility.DisplayDialog, Unity's "modified externally" Reload prompt, …). Its controls are child
# windows, read with Win32 (UI Automation read nothing from some shells): Button children are its buttons, Static and
# Edit children its text (Unity puts the message in a read-only Edit, read with WM_GETTEXT). Pressing posts BM_CLICK to
# the button's own window, which doesn't move the mouse or take focus.

if (-not ("UnityDialogWindows" -as [type])) {
    Add-Type @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class UnityDialogWindows {
    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg,
        IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr w, IntPtr l);
    public static string ClassOf(IntPtr h) { StringBuilder c = new StringBuilder(256); GetClassName(h, c, 256); return c.ToString(); }
    // A control's text through WM_GETTEXT (GetWindowText doesn't read another process's Edit), with a timeout so a
    // hung window can't hang this.
    public static string TextOf(IntPtr h) {
        StringBuilder text = new StringBuilder(8192); IntPtr result;
        if (SendMessageTimeout(h, 0x000D, (IntPtr)8192, text, 0x0002, 1000, out result) == IntPtr.Zero) {
            GetWindowText(h, text, 8192);
        }
        return text.ToString();
    }
    // The visible #32770 windows of these processes, as handle and title pairs.
    public static List<KeyValuePair<IntPtr, string>> Dialogs(uint[] processIds) {
        List<KeyValuePair<IntPtr, string>> found = new List<KeyValuePair<IntPtr, string>>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (Array.IndexOf(processIds, pid) < 0 || !IsWindowVisible(h) || ClassOf(h) != "#32770") return true;
            StringBuilder title = new StringBuilder(512); GetWindowText(h, title, 512);
            found.Add(new KeyValuePair<IntPtr, string>(h, title.ToString()));
            return true;
        }, IntPtr.Zero);
        return found;
    }
    // A dialog's visible child windows, as handle and class pairs.
    public static List<KeyValuePair<IntPtr, string>> Children(IntPtr dialog) {
        List<KeyValuePair<IntPtr, string>> found = new List<KeyValuePair<IntPtr, string>>();
        EnumChildWindows(dialog, (h, l) => {
            if (IsWindowVisible(h)) found.Add(new KeyValuePair<IntPtr, string>(h, ClassOf(h)));
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
"@
}

# The process IDs of the Unity editors whose command line names this project (normally one).
function Get-UnityProcessIds([string]$Project) {
    $full = (Resolve-Path $Project).Path
    @(Get-CimInstance Win32_Process -Filter "Name='Unity.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Replace('/', '\') -like "*$full*" } |
        ForEach-Object { [uint32]$_.ProcessId })
}

# Each open dialog of those processes: Handle, Title, Text (its texts joined), Buttons (Name without & accelerators,
# Handle).
function Get-UnityDialogs([uint32[]]$ProcessIds) {
    if (-not $ProcessIds -or $ProcessIds.Count -eq 0) { return @() }
    foreach ($pair in [UnityDialogWindows]::Dialogs($ProcessIds)) {
        $texts = @(); $buttons = @()
        foreach ($child in [UnityDialogWindows]::Children($pair.Key)) {
            $text = [UnityDialogWindows]::TextOf($child.Key)
            if ($child.Value -eq "Button") {
                $buttons += [pscustomobject]@{ Name = ($text -replace '&', ''); Handle = $child.Key }
            } elseif (($child.Value -eq "Static" -or $child.Value -eq "Edit") -and $text.Trim()) {
                $texts += $text.Trim()
            }
        }
        [pscustomobject]@{ Handle = $pair.Key; Title = $pair.Value; Text = ($texts -join " "); Buttons = $buttons }
    }
}

# Whether a dialog waits for an answer, rather than showing progress: a cancelable progress bar has only Cancel.
function Test-BlockingDialog($Dialog) {
    $names = @($Dialog.Buttons | ForEach-Object { $_.Name })
    $names.Count -gt 0 -and ($names.Count -gt 1 -or $names[0] -ne "Cancel")
}

function Format-UnityDialog($Dialog) {
    $names = @($Dialog.Buttons | ForEach-Object { $_.Name }) -join ", "
    "dialog `"$($Dialog.Title)`": $($Dialog.Text) [buttons: $names]"
}

# Presses the button named $ButtonName (exact, & accelerators ignored) on $Dialog. Whether one was found and pressed.
function Invoke-UnityDialogButton($Dialog, [string]$ButtonName) {
    foreach ($button in $Dialog.Buttons) {
        if ($button.Name -ne $ButtonName) { continue }
        if ([UnityDialogWindows]::ClassOf($button.Handle) -ne "Button") { return $false }
        return [UnityDialogWindows]::PostMessage($button.Handle, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)
    }
    $false
}
