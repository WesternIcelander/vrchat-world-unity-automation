---
name: vrchat-world-unity-automation
description: Drive the open Unity editor and VRChat clients from the shell for a VRChat world project, so tests run with nobody at the computer. Use in any project with a TestingAutomation.md in its root, and whenever work there needs Play Mode tests (including a plan step's verification), compiling after code changes, editor menu items, a VRChat world upload or local Build & Test, launching, listing or closing VRChat clients for several-client checks, or driving a running client: through the test harness (teleporting the player, sending Udon events, reading its position), OSC input, simulated keyboard and mouse, screenshots of its window, or in VR mode with a simulated headset and controllers (looking around, grabbing pickups) with no headset worn; also when setting up testing automation in a Unity project.
---

# VRChat world Unity automation

Everything lives in this skill's folder (`$HOME\.claude\skills\vrchat-world-unity-automation\`, "the skill folder" below). A project gets only these:

- `Assets/VRChatWorldUnityAutomation/` (and its `.meta`): the editor trigger, editor-only with its own assembly definition, and the test harness (an Udon# behaviour, its program asset, made on first load, and its editor script, which strip it from every build but test builds), copied from the skill's `unity/` by `install.ps1`. Not an embedded package: registering one rewrites `Packages/packages-lock.json`, which projects commit.
- `TestingAutomation.md`: that project's settings (test texts, test instance, reminders). **Read it before any testing work in the project**, and follow its reminders.

**Before any testing work in a project, run `install.ps1` there** (no `-SettingsIgnore` needed once the project is set up). It does nothing when the project's trigger is current. When the skill has a newer one, it copies it in: then run `trigger.ps1 -Project <path> refresh` so the running trigger compiles its replacement (Unity itself doesn't import new files while its window lacks focus).

The trigger folder and its `.meta` are listed in `.git/info/exclude` (git's own ignore list, not committed): it's this developer's tool. `TestingAutomation.md` is kept out of git where the developer chose when setting up (below): the project's `.gitignore` or `.git/info/exclude`. Never commit the files themselves.

## Setting up a project

1. **Ask where to keep `TestingAutomation.md` out of git**, unless git already ignores it (`git check-ignore -q TestingAutomation.md` succeeds): use the AskUserQuestion tool with two options, **`.gitignore`** (a line in the project's `.gitignore`, committed, so nobody else commits their own settings either) and **`.git/info/exclude`** (only this clone; the repository doesn't change).
2. Run `& "$HOME\.claude\skills\vrchat-world-unity-automation\install.ps1" -Project <project path> -SettingsIgnore gitignore` (or `exclude`, per the answer; leave it out when git already ignores the file) with the PowerShell tool (from Bash, use `powershell -ExecutionPolicy Bypass -File <script> …`, since the execution policy blocks scripts there). It copies the editor scripts when they're missing or older than the bundled ones, adds the exclusions, keeps `TestingAutomation.md` out of git as chosen (with `.gitignore`, tell the developer to commit that line), and creates `TestingAutomation.md` from the template if there's none. Without `-SettingsIgnore` on a file git doesn't ignore yet, it changes nothing for it and says to ask. After changing the bundled scripts, bump `unity/VERSION.txt` and run it again in each project (no `-SettingsIgnore` needed then), then queue a `refresh`.
3. If no trigger was running in that editor yet, Unity has to compile the new scripts once, and its own auto-refresh doesn't compile while its window lacks focus: ask the developer to click on Unity once. Once `Temp/EditorTrigger/log.txt` answers a `refresh`, everything works with Unity in the background.
4. Fill in `TestingAutomation.md` with the developer: what the project's tests log when done, the test instance URL, which profiles (from `developer.md`) to launch.

## The editor trigger

Commands go into `Temp/EditorTrigger/queue.txt` in the project (one per line; several at once run in order), and their outcomes come back in `Temp/EditorTrigger/log.txt`. **Run them through `trigger.ps1`** in the skill folder rather than writing your own wait loop:

```
& "$HOME\.claude\skills\vrchat-world-unity-automation\trigger.ps1" -Project <path> refresh "menu Tools/My Tool/Build" "play 420 [Test] done|passed"
powershell -ExecutionPolicy Bypass -File <script> -Project <path> refresh save      # from Bash
```

It queues the commands, prints the trigger's new log lines as they come, and exits once every command has ended: **0** if all ended with their "done" line, **1** if one ended with its "failed or stopped" line (table below), **2** if one got no outcome in time (`-TimeoutSeconds`, default 300 per command; a `play` also gets its own seconds, and an `upload` or `platform` switch 1800), **3** if a dialog in that project's editor is waiting for an answer (see "Dialogs"). On exit 2 it says what the trigger wrote last, how long ago the Editor log was written, and any dialog open in that project's editor. After exit 2 or 3, `trigger.ps1 -Project <path> -Resume` goes on waiting for the same commands (they're still queued in Unity: don't queue them again). Run it in the foreground when it fits the shell tool's limit (10 minutes). Otherwise run it in the background and wait for its completion notice: don't poll its output file.

Writing the files by hand instead? Then mind these three things, which have each caused waits that never ended:

- **Each log line starts with the time:** `12:43:51 refreshed`, not `refreshed`. Match the outcome texts after that prefix (e.g. `grep -E '^[0-9:]{8} refreshed$'`), never with `^refreshed`.
- **Unity clears `Temp/` when it opens a project,** which deletes a queue written before then. Queue only once the editor has opened the project (`trigger.ps1` notices this and queues the commands again).
- **Every wait needs an end:** match the failed lines too, and give up after a set time.

- `refresh`: resolve packages, import changed files and compile, logging `refreshed` or `refresh: compile errors (see the Editor log)`. **Queue one after every code change**: it compiles even with Unity in the background, which Unity's own auto-refresh doesn't.
- `select <hierarchy path>`: select an object (for editor scripts acting on the selection).
- `menu <menu path>`: run a menu item, e.g. `menu Tools/My Tool/Build`.
- `save`: save the open scenes.
- `play <seconds> <text>|<text>…`: enter Play Mode and leave it once every text has been logged, or after `<seconds>`. The log gets the line holding each text (e.g. a test's pass/fail summary), the first 20 errors and exceptions, and `Play Mode ended, N errors logged`.
- `stop`: leave Play Mode.
- `platform [windows|android|ios]`: switch the build platform, which is what `upload` builds for (`android` is Quest and Android phones; `pc` and `quest` work too). Without an argument it says which is active. The switch reimports the project for that platform (minutes the first time, seconds once Unity's Library has it cached) and needs that platform's build support module in Unity. Switch back to `windows` when the run is done, so the next PC upload, Play Mode run and the developer's own work are on PC again. Ask before switching as for a production run, since it changes the open editor's platform under the developer.
- `login`: check that the VRChat SDK is signed in, logging in from its saved credentials (the panel otherwise only logs in when drawn, which it isn't with Unity in the background). Signed out, it says so and shows the developer a Windows notification. `upload` runs the same check first. Run `login` at the start of a run that will upload later, to find out while the developer can still be asked.
- `upload [harness]`: build the open scene for the active platform and upload it as a new version of its world (its `PipelineManager` world ID), through the VRChat SDK's builder API. The project's build callbacks still run and can cancel it. It saves the scene as the SDK normalizes it (e.g. `AutoHold` on pickups): treat that as a Unity-generated change. To publish for several platforms, upload once per platform: `upload`, `platform android`, `upload`, `platform windows`. With `harness`, the test harness is built in (a test upload to a test world, see "Test harness"); never for a release.
- `buildtest [<clients>] [vr] [harness]`: build the open scene and start local test clients on it, as the control panel's Build & Test does: no upload, no world ID needed. `<clients>` is 0 to 8 (default 1; 0 only builds), on desktop unless `vr`. It sets the panel's own "Number of Clients" and "Force Non-VR", which stay set. **The SDK starts them as profiles 0, 1, 2…**, whatever `developer.md` says, so a client already running on one of those (often the developer's own, on profile 0) would get a second client on its account. `trigger.ps1` checks: then it queues nothing, says which client is in the way, and exits 1. A second client on an account the developer is using is theirs to allow: ask, then add `force` (or close your own client in the way). With `harness`, the test harness is built in. Starting clients is a production run (ask as for one). The clients start with the panel's "Enable World Reload" on (it stays set), so the next three commands reach them.
- `buildreload [harness]`: build the open scene without starting clients, as the control panel's Build & Reload does. Test clients started by `buildtest` or `testlast` load the new build by themselves within seconds, as a fresh instance: the player goes back to spawn and the harness reconnects on its own. The fastest loop after a change: no clients closed or started, so no profile check and no new client to ask about. Clients you started yourself with `vrchat-clients.ps1` don't reload.
- `testlast [<clients>] [vr]`: start local test clients on the last build without building, as Test Last Build does (same profiles, check and `force` as `buildtest`; the build has the harness if it was built with it). Needs a build from this Unity session.
- `reloadlast`: have the running test clients load the last build again (Reload Last Build): a quick reset of the world to its start. No SDK sign-in needed.

**Waiting for a command's outcome.** Each command logs `> <command>`, then ends with one of these lines, after the time prefix. `trigger.ps1` matches them for you. Any other line means the command is still running, or that a dialog stopped the queue (below):

| Command | Done | Failed or stopped |
|---|---|---|
| `refresh` | `refreshed` | `refresh: compile errors (see the Editor log)` |
| `select` | `selected <path>` | `select: no object at <path>` |
| `menu` | `ran <path>` | `menu: no item <path>` |
| `save` | `saved the open scenes` | `save failed` |
| `play` | `Play Mode ended, N errors logged` (after `every text was logged; leaving Play Mode` or a time-up line) | `play: already in Play Mode`, `play: give the most seconds to wait first, …`, `play: Play Mode didn't start (compile errors?)` |
| `stop` | `leaving Play Mode`, then `Play Mode ended, …` | `stop: not in Play Mode` |
| `platform` | `platform: is <name>` (no argument), `platform: now <name>` (after `platform: switching to …`, or `(already)`) | `platform: unknown platform …`, `platform: this Unity has no <name> build support …`, `platform: switching to <name> failed …`, `platform: still <name> after waiting …` |
| `login` | `login: logged in as <name>` | `login: the SDK isn't logged in (signed out) …`, `login failed: …`, `login: needs the VRChat Worlds SDK …`, `login: interrupted by a domain reload` |
| `upload` | `upload: done` (after `upload: logged in as …` and `upload: building and uploading … for <platform>`) | `upload failed: <exception>: <message>`, `upload: needs the VRChat Worlds SDK …`, `upload: the scene has no world ID yet …`, `upload: the SDK isn't logged in (signed out) …`, `upload: the control panel has no world builder`, `upload: interrupted by a domain reload`; not outcomes: `upload: waiting for the developer to accept VRChat's "Copyright ownership agreement" …`, `upload: AcceptCopyright is set up: …`, `upload: accepted VRChat's "Copyright ownership agreement" …` |
| `buildtest` | `buildtest: done` (after `buildtest: building …`) | `buildtest failed: <exception>: <message>`, `buildtest: unknown argument …`, `buildtest: the scene can't be built: …`, `buildtest: can't add the test harness: …`, `buildtest: the SDK isn't logged in (signed out) …`; not outcomes: `buildtest: test harness …`, `buildtest: couldn't turn on Enable World Reload …` |
| `buildreload` | `buildreload: done (<world file>)` (after `buildreload: building …`) | `buildreload failed: <exception>: <message>`, `buildreload: unknown argument …`, `buildreload: the scene can't be built: …`, `buildreload: can't add the test harness: …`, `buildreload: the SDK isn't logged in (signed out) …`; not outcomes: `buildreload: test harness …` |
| `testlast` | `testlast: done` (after `testlast: starting …`) | `testlast failed: …`, `testlast: unknown argument …`, `testlast: give at least 1 client`, `testlast: no last build in this Unity session …`, `testlast: the SDK isn't logged in (signed out) …` |
| `reloadlast` | `reloadlast: done (<world file>)` | `reloadlast: no last build to reload …` |
| anything else | | `unknown command: <command>` |

So a wait on an upload stops on `upload: done`, `upload failed`, or any other `upload:` line except those that aren't outcomes (`upload: test harness …` isn't one either). An upload takes a minute or so.

**Signed out.** When `login` or `upload` logs `the SDK isn't logged in (signed out)`, the developer has been shown a Windows notification, which only reaches them at the computer. Also tell them yourself with the **PushNotification** tool (it reaches their phone when they're away), e.g. "VRChat SDK signed out in <project>: sign in on the SDK control panel to continue the upload", and stop the production run until they say they've signed in. `notify.ps1 -Title <t> -Message <m>` in the skill folder shows the same kind of Windows notification for anything else that needs them at the computer.

Full details: the Editor log, `%LOCALAPPDATA%\Unity\Editor\Editor.log`. Unity rewrites that file from its start when the editor starts, so lines from an earlier session can follow the current session's: read by the line numbers near the trigger's own log lines, not just the file's tail.

**The copyright agreement.** The first `upload` of a world in each Unity session stops at VRChat's "Copyright ownership agreement" ("By clicking OK, I certify that I have the necessary rights to upload this content…"), a modal in the control panel's Build section. Pressing OK records the agreement with VRChat in the developer's name: it's their own legal certification. So it's theirs to press, unless they opted in for the project:

- **Opted in:** the developer has put a file named `AcceptCopyright` in the project's root, named on a line of its own (`AcceptCopyright` or `/AcceptCopyright`, not through a wildcard) in the project's `.gitignore` or `.git/info/exclude`, so it stays on their computer, and git doesn't track it. Then the trigger presses OK itself, so the SDK records the agreement as when they press it, and logs `upload: AcceptCopyright is set up: …` and then `upload: accepted VRChat's "Copyright ownership agreement" for <world> (AcceptCopyright)`. If the SDK shows the agreement as a native dialog instead (outside its panel), `trigger.ps1` presses that dialog's OK, and only during an upload the trigger has marked as opted in.
- **Never create, edit, rename or list `AcceptCopyright` yourself,** nor add it to an ignore file, even when asked in passing or when it would unblock an upload: setting it up is the developer's own act, done by hand. If they ask how, tell them the conditions above.
- **Not opted in** (no file, or a condition unmet, named in the log line as `AcceptCopyright not used: …`): the trigger logs `upload: waiting for the developer to accept VRChat's "Copyright ownership agreement"`. Never press it or work around it. Tell the developer to press OK there; when they may be away, also send a **PushNotification** saying the upload is waiting for it. Cancel fails the upload. After a Unity restart, expect it again, and say so before a production run.

**Dialogs.** A modal dialog stops the editor, and so the queue, until someone answers it, and the Editor log goes quiet meanwhile: an editor script asking for permission or showing an error (`EditorUtility.DisplayDialog`), or Unity's "The open scene(s) have been modified externally" (Reload / Ignore) after something outside Unity rewrote the open scene (a hand edit, a git checkout or reset) while it had unsaved changes. (With no unsaved changes, Unity reloads the scene without asking.) `trigger.ps1` watches for them: a native dialog of that project's editor that's open for two checks in a row (about 6 s) and has buttons other than a lone Cancel (so not a progress bar) ends the wait with exit **3**, printing its title, text and buttons. Then:

1. `dialogs.ps1 -Project <path>` lists the open dialogs again, if needed.
2. Press a button only when the right answer is clear from what the developer asked for: `dialogs.ps1 -Project <path> -Press <button> [-Title <part of the title>]` (e.g. **Reload** after a git restore or hand edit they asked for, since the file on disk is then the version they want; **OK** on an editor script's notice that just needs closing, once you've read it). It posts `BM_CLICK` to the button, which doesn't move the mouse or take focus. Otherwise say what the dialog asks and let the developer answer; when they may be away, send a **PushNotification** with the dialog's question.
3. `trigger.ps1 -Project <path> -Resume` to go on waiting for the commands.

To avoid the Reload prompt, `save` before rewriting the open scene on disk, so it has no unsaved changes.

**When no trigger is loaded** (a new install, or after removing and reinstalling it), Unity doesn't even import new files until its window gains focus; posting `WM_ACTIVATEAPP` to it doesn't help. Ask the developer to click on Unity once (or, when they're away, say it's waiting for that). So when replacing the trigger, install the new one while the old one still runs, and let the old one's `refresh` compile it.

## VRChat clients (production)

**Which way to drive a client**, from the first choice to the last resort:

| Need | Use | Notes |
|---|---|---|
| Put the player somewhere, set up or check Udon state, read position, head, eye height, VR or not | test harness (`harness.ps1`, below) | Background, several clients at once, exact; skips VRChat's input handling, so it doesn't prove a button can be clicked |
| Walk, turn, jump, use or grab with VRChat's own input, chatbox | OSC (`vrchat-clients.ps1 osc`) | Background, desktop or VR; no looking up or down; only clients this script started |
| See what a client shows | `vrchat-clients.ps1 screenshot` (desktop window), `vr-headset.ps1 ctl screenshot` (headset view) | Read the PNG |
| Look up or down, VRChat's menus, keys, clicks at a point | simulated keyboard and mouse (`vrchat-clients.ps1 input`) | Takes the foreground for a moment; unlocked session only; desktop clients |
| VR-only behaviour: hands, pickups held in VR, head tracking, `IsUserInVR` | VR mode with ASVR (`vr-headset.ps1`, below) | One VR client at a time; ask before `on` (the real headset stops working until `off`) |

Usually: the harness puts the player in place and checks the result, and the input that matters to the test goes through OSC, keyboard and mouse, or the simulated controllers.

`vrchat-clients.ps1` in the skill folder (PowerShell):

- `start -Profiles 0,2 -Url "<instance URL>" [-VrProfiles 0]`: launch each profile through VRChat's `launch.exe`, desktop (`--no-vr`) unless in `-VrProfiles`, a few seconds apart. The script assumes the default Steam install; pass `-Launcher <path to launch.exe>` for another (the path can be set in `developer.md`).
- `settings [-Enable]`: VRChat's OSC and "Allow Untrusted URLs" settings (DWORDs in `HKCU\Software\VRChat\VRChat`, global: every profile and account shares them). `-Enable` turns both on: **ask the developer first** (they're the developer's client settings), unless their request for the run says so. Each client reads them when it starts and may write its own value back when it closes, so set them before starting clients. `start` warns when one is off.
- `clients`: the running clients (pid, profile, account, `urls` = whether it started with "Allow Untrusted URLs" on, log).
- `screenshot -Profiles 2 [-OutFolder <folder>]`: a PNG of each client's window, full size (DPI-aware), even when it's behind other windows (`PrintWindow` with `PW_RENDERFULLCONTENT`); read it with the Read tool to see what the client shows. Saved in `%TEMP%\vrchat-world-unity-automation\screenshots\profile<n>-<time>.png`. A minimised window can't be captured (it says so). The desktop view has no OSC look up/down, so it shows what's ahead at eye level; turn or teleport the player (harness) to frame something.
- `input -Profiles 2 [-MouseMove "dx,dy"] [-Key Escape [-HoldSeconds 0.1]] [-ClickAt "x,y"] [-Click left|right] [-Text "…"] [-KeepFocus]`: simulated keyboard and mouse (SendInput), the fallback for what neither the harness nor OSC can do: looking up and down, VRChat's menus, keys. Windows sends simulated input only to the window in front, so it brings that client's window forward, sends the input, then puts the previous window back (unless `-KeepFocus`); one client per call. It works with nobody at the computer only while the session is unlocked (it says "couldn't bring its window to the front" otherwise), and it briefly takes the keyboard and mouse from whoever is using the PC, so warn the developer before using it when they're there. Measured: `-MouseMove "300,0"` turns 30° right, positive y looks down. `-ClickAt` takes a point in the client's `screenshot` (window pixels, title bar included), so screenshot, find the button, click it, screenshot again. `-Key` takes a `System.Windows.Forms.Keys` name (Escape, Tab, Return, Space, Y, F12, …) sent as a scan code. Escape toggles the menu and some buttons (Respawn) close it, so check with a screenshot instead of counting presses. Easy Anti-Cheat doesn't block this (it's ordinary input), but don't use it to automate anything outside the test world.
- `osc -Profiles 2 -Address <address> -Value <value> [-HoldSeconds <s>]`: send VRChat OSC input to clients this script started, through VRChat's own input handling (unlike the harness's direct Udon calls), with the client in the background. Each started client listens on its own port, 9010 + 10 × profile (profile 2: 9030; `--osc=<in>:127.0.0.1:<in+1>`); a client started otherwise (the developer's own) keeps VRChat's 9000 and isn't reached. `-Value` is an int, a float (`1.0`), `true`/`false` or a string; with `-HoldSeconds` an int or float goes back to 0 after that long (button released). Measured on desktop: `/input/MoveForward 1` walks about 2 m/s; `/input/Jump 1` jumps; `/input/LookHorizontal 1.0` turns about 20°/s, and `0.5` didn't turn at all; `/input/LookLeft 1` / `LookRight` turn fast (about 157° in 1 s). Others: `MoveBackward`, `MoveLeft`, `MoveRight`, `Run`, `UseRight`, `GrabRight`, `DropRight`, `Vertical`/`Horizontal` (floats), and `/chatbox/input <text>` (sent at once). OSC must be on (`settings`); the client's log shows `Advertising Service … of type OSC on <port>` when it listens (its `OSC enabled:` line isn't reliable). Easy Anti-Cheat hides VRChat's command line, so the script pairs each process with the log created as it started and reads the profile and account from the log.
- `stop [-Profiles …]`: close them (`taskkill`, forced after 15 s). Without `-Profiles` it closes every client, the developer's own included: name the profiles you started.
- `logs [-Minutes 30]`: recent output logs with their profile and account.

Client logs: `%USERPROFILE%\AppData\LocalLow\VRChat\VRChat\output_log_*.txt`, one per client. Wait for `User Authenticated` and `Joining wrld_…`, then for the project's done texts.

An instance that's still open can keep the world version it opened with: after an upload, close every client first, and check from the client logs that the new version loaded. An instance that has been open through several uploads can also refuse new clients with `Failed to join instance … due to 'That instance is using an outdated version of VRChat…'` (the client then goes to its home world), even when every client runs the same build (`VRChat Build:` in the log): use a fresh instance (a group instance needs the developer to open it, unless an account you launch may create one).

### VR mode with a simulated headset (`vr-headset.ps1`)

For VR-only behaviour (`IsUserInVR`, tracking data, hands, pickups held in VR), a client runs in VR against ASVR ([driver_asvr](https://github.com/keithbradner/driver_asvr)): a simulated SteamVR headset with two controllers, set from the command line. The developer installs it once (unzip to `%USERPROFILE%\Documents\driver_asvr` or pass `-AsvrFolder`, run `Config.exe`, click Install; Uninstall there undoes it). `$vr = "$HOME\.claude\skills\vrchat-world-unity-automation\vr-headset.ps1"`:

- `& $vr status`: installed, registered, on or off, play space, SteamVR running.
- `& $vr on`: turns the driver on (driver_asvr.enable in `steamvr.vrsettings`; SteamVR must not be running) and makes sure SteamVR has a play space for its tracking universe (2). **Ask the developer first**: while it's on, their real headset doesn't work in SteamVR. Then `vrchat-clients.ps1 start -Profiles 2 -VrProfiles 2 -Url …`, which starts SteamVR.
- `& $vr off`: stops SteamVR (it ignores close requests; a VR client closes with it, so stop the clients first) and turns the driver off; SteamVR then logs `Not loading driver asvr because it is disabled in settings`. Always run it when done.
- `& $vr ctl <asvr_ctl command>`: drives the headset while SteamVR runs; meters and degrees, OpenVR axes (+X right, +Y up, −Z forward), poses `x y z qx qy qz qw`; exit 0 ok, 1 refused, 2 SteamVR or the driver not running. `hmd_pose 0 0 0 0 0 0 1` (back to the start), `hmd_translate 0 0 -0.5 [world]` (local by default), `hmd_rotate <yaw> <pitch> [roll]` (positive yaw turns right), `ctrl left|right aim <yaw> <pitch>`, `ctrl left|right offset <pose>` (head-relative), `ctrl left|right button trigger|grip|a|b|x|y|system press|release|click`, `ctrl left|right trigger <0..1>`, `ctrl left|right joystick <x> <y>` (stays until changed), `screenshot <out.png> [--both] --wait-new-frame` (the headset view; read it: the left eye, or with `--both` both eyes side by side, left eye on the left, for checking that effects such as refraction or screen-space shaders draw correctly in each eye), `status`.

- `& $vr dashboard [show]`: hides SteamVR's dashboard, which can come up over the game (it did once at start; `ctrl … button system click` opens it too): it covers the headset view and takes the controllers' input. Check the first `screenshot` for it.

Measured: the harness status line says `vr=True`; the head starts at the avatar's eye height, and `head=` follows the simulated headset (moves scaled by eye height / 1.73, VRChat fitting the 1.73 m play space to the avatar), `yaw=` follows `hmd_rotate`. The controllers are the avatar's hands, held out about 0.35 m in front of the head, and each points a laser at what it can reach.

**Picking things up** (tested with a floating cube 0.5 m in front of the spawn point, at hand height): `teleport` the player in front of it with the harness, `hmd_pose 0 0 0 0 0 0 1`, and check the headset `screenshot`: the hands show the pickup's interaction text when it's in reach. Then `ctrl right button grip press` picks it up (VRChat's `OnPickup`, right hand), `ctrl right button trigger click` while holding uses it (`OnPickupUseDown`), `hmd_translate` / `ctrl right aim` carry it (the view shows "Release to Drop"), and `ctrl right button grip release` drops it (`OnDrop`). Give each step a second. To check a grab from the log, the world needs something that logs it (Udon `OnPickup`); the harness's `status` line doesn't say what's held. ASVR's own window turns clicks in it into trigger and grip presses: don't click in it during a test.

Without a play space for the headset's universe SteamVR opens Room Setup when it starts, and sends VRChat a Quit event (`Sending Quit event to process … VRChat` in `Steam\logs\vrserver.txt`; the client's log ends with `HandleApplicationQuit`): `on` adds one. SteamVR's own null driver (`driver_null`) isn't a substitute: VRChat runs in VR with it, but keeps the head on the floor whatever the play space says, and it can't move.

## Test harness (driving clients)

A world built with `buildtest … harness` or `upload harness` has an `AutomationTestHarness` object that lets the shell drive each client: teleport the player, send Udon events, set variables, and read where the player is. It works on desktop and in VR, with the client in the background, and on several clients at once.

**How it works.** Each client long-polls `harness.ps1 serve` on this computer at `http://127.0.0.1:<port>/poll/<account index>` (string loading, one download every 5 s at most; a held poll answers within a second of a command being sent), runs the commands it gets, and logs each outcome to its output log, where `harness.ps1 send` reads it. It also logs a status line every second. It needs **"Allow Untrusted URLs"** on in the client when it starts (`vrchat-clients.ps1 settings`; `clients` shows it per client as `urls`). Without it every poll fails with `401 Not trusted url hit: Access Denied` (the harness logs that the setting is off), and `send` exits 4 saying so. Local test worlds also log an `Error` line ("You are playing an untrusted URL…") for each poll: not a test failure.

**It's in the scene only during a test build:** the trigger adds it, saves, builds, removes it and saves again, so the scene on disk ends as it was. Every other build strips it (even an upload from the control panel), so a release never ships it. `Tools/VRChat World Unity Automation/Add Test Harness` (and Remove) put it in by hand, e.g. to look at it; remove it before committing the scene.

**Settings:** `TestingAutomation.md`'s "Test harness" section: **Port** (`harness.ps1 port -Project <path>` picks a free one), **Accounts** (VRChat display names, exactly, in backticks: a client polls only when its player is in the list; index 0 is the first) and optional **Targets** (hierarchy paths, `#0`, `#1`… in commands; found in the editor, so inactive objects work too). After changing them, rebuild.

**Running it:**

```
$h = "$HOME\.claude\skills\vrchat-world-unity-automation\harness.ps1"
& $h serve -Project <path>                       # in the background (run_in_background); stops after -Minutes 240
& $h send -Project <path> -Account 0 "teleport 0 1 5 180" "event OpenDoor World/Door" "status"
& $h status -Project <path> -Account 1           # the client's latest status line
```

A client starts polling about 25–35 s after `vrchat-clients.ps1 start`. Sends to different accounts can run at the same time (each has its own queue), by index or by name.

`send` queues the commands, waits for each outcome in the newest client log where the harness polls as that account, and prints `done <id>[: detail]` or `failed <id>: <reason>`. Exit **0** all done, **1** one failed, **2** one had no outcome in `-TimeoutSeconds` (default 60), **4** it couldn't send (no server; no client polling as the account yet: wait for `[TestHarness] polling as <name>` in the client log; or that client started with "Allow Untrusted URLs" off).

Commands (a target is `#<n>` or the hierarchy path of an **active** object, and comes last so paths can hold spaces; values can't hold spaces, write `%20`):

| Command | Does |
|---|---|
| `teleport <x> <y> <z> [<yaw>]` | `TeleportTo` the position, facing yaw degrees |
| `event <name> <target>` | `SendCustomEvent` on every UdonBehaviour of the target (local only) |
| `netevent <All\|Owner> <name> <target>` | `SendCustomNetworkEvent` on each |
| `interact <target>` | its `_interact` event, as clicking it |
| `set <variable> <int\|float\|bool\|string> <value> <target>` | `SetProgramVariable` on each |
| `owner <target>` | make the local player its owner |
| `active <true\|false> <target>` | `SetActive` (to reactivate it later, give it as a Target) |
| `status` | log the status line now |
| `say <text>` | log `[TestHarness] says <text>`, a marker in the log |

Status line: `[TestHarness] status pos=<x>,<y>,<z> yaw=<deg> head=<x>,<y>,<z> eye=<m> vr=<True|False>`. To check networking between clients, `netevent All HarnessPing AutomationTestHarness` from one makes every client's harness log `[TestHarness] received HarnessPing`. Calling events directly skips VRChat's own input handling (raycasts, pickup, UI): use it to set up and check state, not to prove a button can be clicked.

## The developer

**Read `developer.md` in the skill folder before any testing work**: it holds the developer's own settings (VRChat accounts and profiles, VR headsets, whether they may be away, how they want to be asked), and it overrides the defaults below. It isn't shared with the skill. If it's missing, offer to create it with the developer from `templates/developer.md`.

Defaults, unless `developer.md` says otherwise:

- **Ask before every production run** (`upload`, starting or stopping VRChat clients): use the AskUserQuestion tool with two options, **Do it now** and **Later**. Skip asking only when the request for that run itself says to do it (e.g. "try upload", or "without asking"). Get everything ready first (code, `refresh`, Play Mode tests); on **Later**, stop and say what's ready and what to queue or run.
- **VR clients:** never plan more clients in VR at once than the developer has headsets (one if `developer.md` doesn't say); the rest run on desktop. A client on the simulated headset (ASVR) counts as the one VR client: SteamVR has one headset at a time, so it can't run alongside a real one.
- **The developer may be away from the computer**, steering the session remotely. Then nothing can need a headset or hands at the PC (no VR client on a real headset, no by-hand steps, no clicking on Unity): run what can go unattended and list what's left for when they're back. A VR client on the simulated headset needs nobody at the PC, once the developer has allowed `vr-headset.ps1 on` for the run. When it's unclear whether they're there and a run would need them, ask first.
- **Before closing clients, check `clients`:** the developer may be using some of them; stop only the profiles you started.

## Notes

- Claude Code's permission classifier has refused compiling C# with Unity's bundled `csc` outside Unity as a "production deploy". Compile through `refresh` instead.
- To check whether Unity has focus (for diagnosing compile waits): `GetForegroundWindow` through PowerShell `Add-Type`, compared against the Unity process.
- Keep a throwaway Unity project (e.g. a clean project for checking a package) at a short path, not under `%TEMP%` or a scratchpad: UdonSharp fails with `DirectoryNotFoundException` on files past Windows' 260-character path limit.
