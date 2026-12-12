# vrchat-world-unity-automation

A Claude Code skill that lets Claude drive the open Unity editor and VRChat clients from the shell for a VRChat world project: compile after code changes, run Play Mode tests, run editor menu items, upload the world, and launch, list and close VRChat clients for several-client checks. It can also drive running clients: a test harness built into test builds (teleport, Udon events, status), OSC input, simulated keyboard and mouse, window screenshots, and VR mode with a simulated headset and controllers (through [ASVR](https://github.com/keithbradner/driver_asvr), which you install). Tests can run with nobody at the computer. Windows only (PowerShell, VRChat's Windows client).

## Installing

Clone this repository into `~/.claude/skills/vrchat-world-unity-automation/` (on Windows, `%USERPROFILE%\.claude\skills\…`). Claude Code then lists the skill in every project.

Ask Claude to create your `developer.md` (your VRChat accounts and profiles, VR headsets, how you want to be asked before uploads and launches). It's created from `templates/developer.md` next to `SKILL.md` and is ignored by git, so it stays yours.

## Using it in a project

Ask Claude to set up testing automation in the project. It runs `install.ps1`, which adds the editor trigger in `Assets/VRChatWorldUnityAutomation/` (listed in `.git/info/exclude`, so it stays out of the repository) and a `TestingAutomation.md` for your settings for that project, kept out of git through either the project's `.gitignore` (one line to commit) or `.git/info/exclude`: Claude asks which. Click on Unity once so it compiles the trigger; after that it works with Unity in the background.

How it all works: `SKILL.md`.

## Scripts

- `install.ps1`: installs or updates the editor trigger and the test harness in a project.
- `trigger.ps1`: queues editor commands (refresh, menu, play, save, platform, login, upload, buildtest, buildreload, testlast, reloadlast, …) and waits for their outcomes; stops on a dialog waiting for an answer (exit 3) and resumes with `-Resume`.
- `harness.ps1`: the test harness's server, and sends commands to running clients (teleport, Udon events, variables) and reads their status. Needs "Allow Untrusted URLs" on in VRChat.
- `dialogs.ps1`: lists the open dialogs of a project's Unity editor, or presses a button on one.
- `notify.ps1`: shows a Windows notification.
- `vrchat-clients.ps1`: starts, lists and stops VRChat clients; checks or turns on VRChat's OSC and "Allow Untrusted URLs" settings (asking you first); sends OSC input; takes screenshots of client windows; sends simulated keyboard and mouse input.
- `vr-headset.ps1`: turns ASVR, a simulated SteamVR headset with controllers, on and off (your real headset doesn't work in SteamVR while it's on), and drives it: headset pose, controller aim, buttons, headset-view screenshots. Install ASVR yourself first: unzip it to `Documents\driver_asvr`, run its `Config.exe`, click Install.

**VRChat's copyright agreement** is left for you to press OK on, unless you opt in for a project: put a file named `AcceptCopyright` in the project's root and name it on a line of its own in the project's `.gitignore` or `.git/info/exclude` (and don't commit it). The trigger then presses OK for you during its uploads of that project, which records the agreement with VRChat in your name, as pressing it yourself does.
