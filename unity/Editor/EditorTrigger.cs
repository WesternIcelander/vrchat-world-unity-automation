using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Threading.Tasks;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.SceneManagement;
#if VRC_WORLDS_SDK && UDON
using System.Reflection;
using UnityEngine.UIElements;
using VRC.Core;
using VRC.SDK3.Editor;
using VRC.SDKBase;
using VRC.SDKBase.Editor.Api;
using VRC.SDKBase.Editor.Elements;
#endif

// Lets the shell drive the open editor with nobody at it. Installed in Assets/VRChatWorldUnityAutomation/ by the
// vrchat-world-unity-automation Claude Code skill. Commands appended to Temp/EditorTrigger/queue.txt run one at a
// time, and what happened is appended to Temp/EditorTrigger/log.txt (and logged with [EditorTrigger]). Commands, one
// per line:
//   refresh                          resolve packages, import changed files and wait for the scripts to compile
//   select <hierarchy path>          select an object in the open scenes, e.g. "World/Table 2"
//   menu <menu path>                 run a menu item, e.g. "Tools/My Tool/Build"
//   save                             save the open scenes
//   play <seconds> [<text>|<text>…]  enter Play Mode; leave it once every text has been logged, or after <seconds>
//   stop                             leave Play Mode
//   platform [windows|android|ios]   switch the build platform (what `upload` builds for), or say which it is
//   login                            check that the VRChat SDK is signed in (from its saved credentials)
//   upload [harness]                 build the open scene and upload it as a new version of its world (the one in
//                                    its PipelineManager), as the VRChat SDK control panel's Build and Upload does;
//                                    with harness, the test harness is built in (a test upload)
//   buildtest [<clients>] [vr] [harness]   build the open scene and start local test clients on it (desktop unless
//                                    vr), as the control panel's Build & Test does; harness builds the test harness in;
//                                    the clients start with world reload on
//   buildreload [harness]            build the open scene without starting clients (Build & Reload): running test
//                                    clients with world reload on load it by themselves
//   testlast [<clients>] [vr]        start local test clients on the last build, without building (Test Last Build)
//   reloadlast                       have running test clients load the last build again (Reload Last Build)
// A modal dialog (e.g. an editor script's error dialog) stops the editor, and so the queue, until someone closes it.
// Entering Play Mode, compiling and switching platform reload the domain, so the state of a command in progress is kept
// in SessionState. `login` and `upload` are compiled only with the VRChat Worlds SDK (VRC_WORLDS_SDK, set by the
// assembly definition) and when the UDON define is set: the SDK's VRC.SDK3.Editor assembly compiles only with it, and
// UDON is per platform, so it can be missing for a moment while the editor switches platform.
//
// SDK sign-in: `login` and `upload` check it first; signed out, they say so and show the developer a Windows
// notification (the agent should also notify them through the session, which reaches them away from the computer).
//
// VRChat's copyright agreement: the SDK asks for it once per Unity session per world, before uploading. It's the
// developer's own certification, so it's left for them, unless they opted in for this project: a file named
// AcceptCopyright in the project's root, named on a line of its own in .gitignore or .git/info/exclude (so it stays on
// their computer) and not tracked by git. Then the trigger presses the agreement's OK itself, so the SDK records the
// agreement with VRChat as when the developer presses it, and logs that it did.
[InitializeOnLoad]
public static class EditorTrigger {
    const string Folder = "Temp/EditorTrigger";
    const string QueuePath = Folder + "/queue.txt";
    const string LogPath = Folder + "/log.txt";

    const string AcceptPath = Folder + "/accept-copyright.txt"; // "yes" while an opted-in upload runs (trigger.ps1)
    const string KeepPath = Folder + "/keep-harness.txt"; // a test build with the harness runs (AutomationTestHarnessSetup)

    const string KeyState = "EditorTrigger.state"; // StateIdle, StateCompile, StatePlay, StatePlatform or StateSdk
    const string KeySdkVerb = "EditorTrigger.sdkVerb"; // the SDK command running (login, upload)
    const string KeyTarget = "EditorTrigger.target"; // the BuildTarget being switched to
    const string KeyDeadline = "EditorTrigger.deadline"; // editor time the command gives up (or, compiling, settles)
    const string KeyStartDeadline = "EditorTrigger.startDeadline"; // editor time Play Mode must have started by
    const string KeyWaitFor = "EditorTrigger.waitFor"; // texts not logged yet, separated by '|'
    const string KeyWaitedAll = "EditorTrigger.waitedAll"; // every text given to play has been logged
    const string KeyPlayed = "EditorTrigger.played"; // Play Mode was seen running
    const string KeyExiting = "EditorTrigger.exiting"; // this has asked Play Mode to end
    const string KeyErrors = "EditorTrigger.errors"; // errors and exceptions logged in Play Mode

    const string StateIdle = "";
    const string StateCompile = "compile";
    const string StatePlay = "play";
    const string StatePlatform = "platform";
    const string StateSdk = "sdk";

    const double PollSeconds = 0.5;
    const double SettleSeconds = 2; // quiet time after a refresh before it counts as done
    const double StartSeconds = 60; // Play Mode must start within this (it won't with compile errors)
    const double PlatformSeconds = 1500; // a platform switch (a reimport) must be done within this
    const int LoginSeconds = 60; // the SDK must be logged in within this of opening its control panel
    const int MaxErrorsLogged = 20;
    const string Prefix = "[EditorTrigger] ";
    const string AcceptFileName = "AcceptCopyright";

    static double nextPoll;
    static bool sdkBusy; // an SDK command runs in this domain (a domain reload would have ended it)

    static EditorTrigger() {
        EditorApplication.update += Update;
        Application.logMessageReceived += OnLog;
    }

    static void Update() {
        double now = EditorApplication.timeSinceStartup;
        string state = SessionState.GetString(KeyState, StateIdle);
        if (state == StateCompile) {
            StepCompile(now);
            return;
        }
        if (state == StatePlay) {
            StepPlay(now);
            return;
        }
        if (state == StatePlatform) {
            StepPlatform(now);
            return;
        }
        if (state == StateSdk) {
            if (!sdkBusy) {
                Log(SessionState.GetString(KeySdkVerb, "upload") + ": interrupted by a domain reload");
                Finish();
            }
            return;
        }
        if (now < nextPoll) return;
        nextPoll = now + PollSeconds;
        if (EditorApplication.isCompiling || EditorApplication.isUpdating) return;
        string command = PopCommand();
        if (command != null) Run(command, now);
    }

    // The queue's first non-empty line, removed from the file; null when there's none (or the file is busy).
    static string PopCommand() {
        try {
            if (!File.Exists(QueuePath)) return null;
            string[] lines = File.ReadAllLines(QueuePath);
            int first = 0;
            while (first < lines.Length && lines[first].Trim() == "") first++;
            if (first == lines.Length) {
                File.Delete(QueuePath);
                return null;
            }
            List<string> rest = new List<string>();
            for (int i = first + 1; i < lines.Length; i++) rest.Add(lines[i]);
            File.WriteAllLines(QueuePath, rest.ToArray());
            return lines[first].Trim();
        } catch (IOException) {
            return null;
        }
    }

    static void Run(string command, double now) {
        Log("> " + command);
        int space = command.IndexOf(' ');
        string verb = space < 0 ? command : command.Substring(0, space);
        string arg = space < 0 ? "" : command.Substring(space + 1).Trim();
        switch (verb) {
            case "refresh":
                // Resolving picks up a package added to or removed from Packages/, which an asset refresh doesn't.
                UnityEditor.PackageManager.Client.Resolve();
                AssetDatabase.Refresh();
                SessionState.SetString(KeyDeadline, (now + SettleSeconds).ToString("R", CultureInfo.InvariantCulture));
                SessionState.SetString(KeyState, StateCompile);
                break;
            case "select":
                GameObject found = FindObject(arg);
                if (found == null) {
                    Log("select: no object at " + arg);
                } else {
                    Selection.activeGameObject = found;
                    Log("selected " + arg);
                }
                break;
            case "menu":
                Log(EditorApplication.ExecuteMenuItem(arg) ? "ran " + arg : "menu: no item " + arg);
                break;
            case "save":
                Log(EditorSceneManager.SaveOpenScenes() ? "saved the open scenes" : "save failed");
                break;
            case "play":
                StartPlay(arg, now);
                break;
            case "stop":
                if (EditorApplication.isPlaying) EditorApplication.ExitPlaymode();
                Log(EditorApplication.isPlaying ? "leaving Play Mode" : "stop: not in Play Mode");
                break;
            case "platform":
                StartPlatform(arg, now);
                break;
            case "reloadlast":
                ReloadLast();
                break;
            case "login":
            case "upload":
            case "buildtest":
            case "buildreload":
            case "testlast":
#if VRC_WORLDS_SDK && UDON
                if (verb == "login") Login();
                else if (verb == "upload") Upload(arg);
                else if (verb == "buildreload") BuildReload(arg);
                else if (verb == "testlast") TestLast(arg);
                else BuildTest(arg);
#else
                Log(verb + ": needs the VRChat Worlds SDK (com.vrchat.worlds) and the UDON define for this platform");
#endif
                break;
            default:
                Log("unknown command: " + command);
                break;
        }
    }

    static void StartPlay(string arg, double now) {
        if (EditorApplication.isPlayingOrWillChangePlaymode) {
            Log("play: already in Play Mode");
            return;
        }
        int space = arg.IndexOf(' ');
        string secondsText = space < 0 ? arg : arg.Substring(0, space);
        double seconds = GetNumber(secondsText);
        if (seconds <= 0) {
            Log("play: give the most seconds to wait first, e.g. play 600 [ArchiveTest] done");
            return;
        }
        SessionState.SetString(KeyWaitFor, space < 0 ? "" : arg.Substring(space + 1).Trim());
        SessionState.SetString(KeyStartDeadline, (now + StartSeconds).ToString("R", CultureInfo.InvariantCulture));
        SessionState.SetString(KeyDeadline, (now + StartSeconds + seconds).ToString("R", CultureInfo.InvariantCulture));
        SessionState.SetBool(KeyPlayed, false);
        SessionState.SetBool(KeyWaitedAll, false);
        SessionState.SetBool(KeyExiting, false);
        SessionState.SetInt(KeyErrors, 0);
        SessionState.SetString(KeyState, StatePlay);
        EditorApplication.EnterPlaymode();
    }

    // ---- platform ----

    static bool TryGetTarget(string name, out BuildTargetGroup group, out BuildTarget target) {
        switch (name.ToLowerInvariant()) {
            case "windows":
            case "pc":
                group = BuildTargetGroup.Standalone;
                target = BuildTarget.StandaloneWindows64;
                return true;
            case "android":
            case "quest":
                group = BuildTargetGroup.Android;
                target = BuildTarget.Android;
                return true;
            case "ios":
                group = BuildTargetGroup.iOS;
                target = BuildTarget.iOS;
                return true;
        }
        group = BuildTargetGroup.Unknown;
        target = BuildTarget.NoTarget;
        return false;
    }

    static string PlatformName(BuildTarget target) {
        switch (target) {
            case BuildTarget.StandaloneWindows:
            case BuildTarget.StandaloneWindows64:
                return "windows";
            case BuildTarget.Android:
                return "android";
            case BuildTarget.iOS:
                return "ios";
        }
        return target.ToString();
    }

    static void StartPlatform(string arg, double now) {
        BuildTarget active = EditorUserBuildSettings.activeBuildTarget;
        if (arg == "") {
            Log("platform: is " + PlatformName(active));
            return;
        }
        BuildTargetGroup group;
        BuildTarget target;
        if (!TryGetTarget(arg, out group, out target)) {
            Log("platform: unknown platform " + arg + " (windows, android or ios)");
            return;
        }
        if (active == target) {
            Log("platform: now " + PlatformName(target) + " (already)");
            return;
        }
        if (!BuildPipeline.IsBuildTargetSupported(group, target)) {
            Log("platform: this Unity has no " + PlatformName(target) + " build support (add the module in Unity Hub)");
            return;
        }
        Log("platform: switching to " + PlatformName(target) + " (a reimport; can take minutes the first time)");
        SessionState.SetString(KeyTarget, target.ToString());
        SessionState.SetString(KeyStartDeadline, (now + PlatformSeconds).ToString("R", CultureInfo.InvariantCulture));
        SessionState.SetString(KeyDeadline, (now + SettleSeconds).ToString("R", CultureInfo.InvariantCulture));
        SessionState.SetString(KeyState, StatePlatform);
        if (!EditorUserBuildSettings.SwitchActiveBuildTarget(group, target)) {
            Log("platform: switching to " + PlatformName(target) + " failed (see the Editor log)");
            Finish();
        }
    }

    // Done once the target is active and the editor has stopped importing and compiling for a moment.
    static void StepPlatform(double now) {
        if (EditorApplication.isCompiling || EditorApplication.isUpdating) {
            SessionState.SetString(KeyDeadline, (now + SettleSeconds).ToString("R", CultureInfo.InvariantCulture));
            return;
        }
        string wanted = SessionState.GetString(KeyTarget, "");
        bool active = EditorUserBuildSettings.activeBuildTarget.ToString() == wanted;
        if (active && now >= GetTime(KeyDeadline)) {
            Log("platform: now " + PlatformName(EditorUserBuildSettings.activeBuildTarget));
            Finish();
        } else if (!active && now > GetTime(KeyStartDeadline)) {
            Log("platform: still " + PlatformName(EditorUserBuildSettings.activeBuildTarget) + " after waiting for "
                + wanted + " (see the Editor log)");
            Finish();
        }
    }

    // ---- notifications and the copyright opt-in (no SDK needed) ----

    // Shows the developer a Windows notification (a toast, through Windows PowerShell) without waiting for it.
    static void Notify(string title, string message) {
        string script =
            "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null;"
            + "[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null;"
            + "$x = New-Object Windows.Data.Xml.Dom.XmlDocument;"
            + "$x.LoadXml('<toast><visual><binding template=\"ToastGeneric\"><text>" + XmlText(title) + "</text><text>"
            + XmlText(message) + "</text></binding></visual></toast>');"
            + "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("
            + "'{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe')"
            + ".Show((New-Object Windows.UI.Notifications.ToastNotification $x))";
        try {
            System.Diagnostics.ProcessStartInfo start = new System.Diagnostics.ProcessStartInfo("powershell.exe",
                "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand "
                + Convert.ToBase64String(System.Text.Encoding.Unicode.GetBytes(script)));
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            System.Diagnostics.Process.Start(start);
        } catch (Exception e) {
            Debug.LogWarning(Prefix + "couldn't show a notification: " + e.Message);
        }
    }

    // Escaped for XML inside a single-quoted PowerShell string.
    static string XmlText(string text) {
        return System.Security.SecurityElement.Escape(text).Replace("'", "''");
    }

    // Whether the developer opted in to having the copyright agreement accepted for them in this project: the file
    // AcceptCopyright in the project's root, named on a line of its own ("AcceptCopyright" or "/AcceptCopyright") in
    // .gitignore or .git/info/exclude, and not tracked by git. Otherwise why not, or null when there's no such file.
    static bool CopyrightOptIn(out string why) {
        string root = Directory.GetCurrentDirectory();
        if (!File.Exists(Path.Combine(root, AcceptFileName))) {
            why = null;
            return false;
        }
        string gitDir = GitDirectory(root);
        bool named = NamesFile(Path.Combine(root, ".gitignore"))
            || (gitDir != null && NamesFile(Path.Combine(gitDir, "info", "exclude")));
        if (!named) {
            why = AcceptFileName + " isn't named on a line of its own in .gitignore or .git/info/exclude";
            return false;
        }
        if (GitTracks(root)) {
            why = AcceptFileName + " is tracked by git";
            return false;
        }
        why = null;
        return true;
    }

    static bool NamesFile(string ignoreFile) {
        if (!File.Exists(ignoreFile)) return false;
        foreach (string raw in File.ReadAllLines(ignoreFile)) {
            string line = raw.Trim();
            if (line == AcceptFileName || line == "/" + AcceptFileName) return true;
        }
        return false;
    }

    // The repository's git directory (its common one, for a worktree), or null.
    static string GitDirectory(string root) {
        string dotGit = Path.Combine(root, ".git");
        if (Directory.Exists(dotGit)) return dotGit;
        if (!File.Exists(dotGit)) return null;
        string text = File.ReadAllText(dotGit).Trim();
        if (!text.StartsWith("gitdir:")) return null;
        string dir = text.Substring(7).Trim();
        if (!Path.IsPathRooted(dir)) dir = Path.GetFullPath(Path.Combine(root, dir));
        string common = Path.Combine(dir, "commondir");
        if (File.Exists(common)) dir = Path.GetFullPath(Path.Combine(dir, File.ReadAllText(common).Trim()));
        return dir;
    }

    // Whether git tracks AcceptCopyright; true too when git can't say (not installed, …), to stay on the safe side.
    static bool GitTracks(string root) {
        try {
            System.Diagnostics.ProcessStartInfo start = new System.Diagnostics.ProcessStartInfo("git",
                "ls-files --error-unmatch -- " + AcceptFileName);
            start.WorkingDirectory = root;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            using (System.Diagnostics.Process git = System.Diagnostics.Process.Start(start)) {
                git.StandardOutput.ReadToEnd();
                git.StandardError.ReadToEnd();
                if (!git.WaitForExit(10000)) return true;
                return git.ExitCode != 1;
            }
        } catch (Exception) {
            return true;
        }
    }

    static void SetAcceptFile(bool optedIn) {
        try {
            Directory.CreateDirectory(Folder);
            if (optedIn) File.WriteAllText(AcceptPath, "yes");
            else if (File.Exists(AcceptPath)) File.Delete(AcceptPath);
        } catch (IOException) {
        }
    }

#if VRC_WORLDS_SDK && UDON
    // ---- SDK commands ----

    static async void Login() {
        BeginSdk("login");
        try {
            if (await EnsureLoggedIn("login")) Log("login: logged in as " + APIUser.CurrentUser.displayName);
        } catch (Exception e) {
            Log("login failed: " + e.GetType().Name + ": " + FirstLine(e.Message));
        } finally {
            EndSdk();
        }
    }

    // Opens the SDK control panel if needed, waits for it to log in, then builds and uploads through its public
    // builder API. The SDK's build checks (the project's own IVRCSDKBuildRequestedCallbacks too) can still cancel it.
    // With "harness", the test harness goes into the build (a test upload; see AddHarness).
    static async void Upload(string arg) {
        BeginSdk("upload");
        bool optedIn = false;
        bool harness = false;
        string outcome = null;
        try {
            if (arg != "" && arg != "harness") {
                outcome = "upload: unknown argument " + arg + " (only harness)";
                return;
            }
            PipelineManager pipeline = UnityEngine.Object.FindObjectOfType<PipelineManager>();
            if (pipeline == null || string.IsNullOrEmpty(pipeline.blueprintId)) {
                outcome = "upload: the scene has no world ID yet; upload it once from the control panel";
                return;
            }
            if (!await EnsureLoggedIn("upload")) return;
            Log("upload: logged in as " + APIUser.CurrentUser.displayName);
            IVRCSdkWorldBuilderApi builder;
            if (!VRCSdkControlPanel.TryGetBuilder(out builder)) {
                outcome = "upload: the control panel has no world builder";
                return;
            }
            outcome = CheckBuilder(builder, "upload");
            if (outcome != null) return;
            VRCWorld world = await VRCApi.GetWorld(pipeline.blueprintId, true);
            if (arg == "harness") {
                outcome = AddHarness("upload");
                if (outcome != null) return;
                harness = true;
            } else {
                KeepHarness(false);
            }
            Log("upload: building and uploading " + world.Name + " (" + pipeline.blueprintId + ") for "
                + PlatformName(EditorUserBuildSettings.activeBuildTarget) + (harness ? " with the test harness" : ""));
            // The SDK asks for its copyright ownership agreement once per Unity session per world, as a modal in the
            // control panel's Build section that waits for OK. The SDK keeps the worlds agreed to this session in
            // this SessionState key (VRCCopyrightAgreement, not public API: if it moves, the note just shows anyway).
            string agreed = SessionState.GetString("VRCSdkControlPanel.CopyrightAgreement.ContentList", "");
            if (Array.IndexOf(agreed.Split(';'), world.ID) < 0) {
                string why;
                optedIn = CopyrightOptIn(out why);
                if (optedIn) {
                    Log("upload: AcceptCopyright is set up: the trigger will press OK on VRChat's \"Copyright "
                        + "ownership agreement\" for " + world.Name + " on the developer's behalf");
                    SetAcceptFile(true);
                    AcceptCopyrightWhenShown(world.Name);
                } else {
                    Log("upload: waiting for the developer to accept VRChat's \"Copyright ownership agreement\" (OK in "
                        + "the control panel's Build section; asked once per Unity session per world)"
                        + (why != null ? "; AcceptCopyright not used: " + why : ""));
                }
            }
            await builder.BuildAndUpload(world);
            outcome = "upload: done";
        } catch (Exception e) {
            outcome = "upload failed: " + e.GetType().Name + ": " + FirstLine(e.Message);
        } finally {
            if (optedIn) SetAcceptFile(false);
            if (harness) RemoveHarness("upload");
            if (outcome != null) Log(outcome);
            EndSdk();
        }
    }

    // Builds the open scene and starts local test clients on it, as the control panel's Build & Test does: no upload,
    // no world ID needed. Arguments: the number of clients (0 to 8, default 1; 0 only builds), "vr" to let them start in VR (otherwise
    // they start on desktop), and "harness" to build the test harness in (see AddHarness). These set the panel's own
    // "Number of Clients" and "Force Non-VR" settings, which stay set afterwards. The SDK launches the clients itself,
    // with profiles 0, 1, 2… in turn.
    // The clients are started with the panel's "Enable World Reload" on (VRCSettings.WatchWorlds, which also stays
    // set), so `buildreload` and `reloadlast` can load a new build into them later.
    static async void BuildTest(string arg) {
        BeginSdk("buildtest");
        bool harness = false;
        string outcome = null;
        try {
            int clients;
            bool vr, withHarness;
            outcome = ParseClients("buildtest", arg, true, out clients, out vr, out withHarness);
            if (outcome != null) return;
            if (!await EnsureLoggedIn("buildtest")) return;
            IVRCSdkWorldBuilderApi builder;
            if (!VRCSdkControlPanel.TryGetBuilder(out builder)) {
                outcome = "buildtest: the control panel has no world builder";
                return;
            }
            outcome = CheckBuilder(builder, "buildtest");
            if (outcome != null) return;
            outcome = SetClientSettings("buildtest", clients, vr);
            if (outcome != null) return;
            if (withHarness) {
                outcome = AddHarness("buildtest");
                if (outcome != null) return;
                harness = true;
            } else {
                KeepHarness(false);
            }
            Log("buildtest: building " + SceneManager.GetActiveScene().name + " and starting " + clients
                + (clients == 1 ? " client" : " clients") + (vr ? " (VR allowed)" : " on desktop")
                + (harness ? " with the test harness" : ""));
            await builder.BuildAndTest();
            outcome = "buildtest: done";
        } catch (Exception e) {
            outcome = "buildtest failed: " + e.GetType().Name + ": " + FirstLine(e.Message);
        } finally {
            if (harness) RemoveHarness("buildtest");
            if (outcome != null) Log(outcome);
            EndSdk();
        }
    }

    // Builds the open scene without starting clients, as the control panel's Build & Reload does: test clients started
    // with world reload on (buildtest, testlast) load the new build by themselves. "harness" builds the test harness in.
    static async void BuildReload(string arg) {
        BeginSdk("buildreload");
        bool harness = false;
        string outcome = null;
        try {
            if (arg != "" && arg != "harness") {
                outcome = "buildreload: unknown argument " + arg + " (only harness)";
                return;
            }
            if (!await EnsureLoggedIn("buildreload")) return;
            IVRCSdkWorldBuilderApi builder;
            if (!VRCSdkControlPanel.TryGetBuilder(out builder)) {
                outcome = "buildreload: the control panel has no world builder";
                return;
            }
            outcome = CheckBuilder(builder, "buildreload");
            if (outcome != null) return;
            if (arg == "harness") {
                outcome = AddHarness("buildreload");
                if (outcome != null) return;
                harness = true;
            } else {
                KeepHarness(false);
            }
            Log("buildreload: building " + SceneManager.GetActiveScene().name + " for the running test clients"
                + (harness ? " with the test harness" : ""));
            SetTestBuildType();
            string path = await builder.Build();
            outcome = "buildreload: done (" + path + ")";
        } catch (Exception e) {
            outcome = "buildreload failed: " + e.GetType().Name + ": " + FirstLine(e.Message);
        } finally {
            if (harness) RemoveHarness("buildreload");
            if (outcome != null) Log(outcome);
            EndSdk();
        }
    }

    // Starts local test clients on the last build without building, as the control panel's Test Last Build does.
    // Arguments as buildtest's, without harness: the last build has the harness or not.
    static async void TestLast(string arg) {
        BeginSdk("testlast");
        string outcome = null;
        try {
            int clients;
            bool vr, withHarness;
            outcome = ParseClients("testlast", arg, false, out clients, out vr, out withHarness);
            if (outcome != null) return;
            if (clients == 0) {
                outcome = "testlast: give at least 1 client";
                return;
            }
            string last = LastBuildPath();
            if (last == null) {
                outcome = "testlast: no last build in this Unity session (buildtest or buildreload first)";
                return;
            }
            if (!await EnsureLoggedIn("testlast")) return;
            IVRCSdkWorldBuilderApi builder;
            if (!VRCSdkControlPanel.TryGetBuilder(out builder)) {
                outcome = "testlast: the control panel has no world builder";
                return;
            }
            outcome = SetClientSettings("testlast", clients, vr);
            if (outcome != null) return;
            Log("testlast: starting " + clients + (clients == 1 ? " client" : " clients")
                + (vr ? " (VR allowed)" : " on desktop") + " on " + last);
            await builder.TestLastBuild();
            outcome = "testlast: done";
        } catch (Exception e) {
            outcome = "testlast failed: " + e.GetType().Name + ": " + FirstLine(e.Message);
        } finally {
            if (outcome != null) Log(outcome);
            EndSdk();
        }
    }

    // The SDK's last built world file in this Unity session (what testlast starts), or null when there's none.
    static string LastBuildPath() {
        string path = SessionState.GetString("VRC.SDK3.Editor_patToLastBuild", "");
        return path != "" && File.Exists(path) ? path : null;
    }

    // Parses "[<clients>] [vr] [harness] [force]" (harness only when allowHarness). Null when fine, else the outcome.
    static string ParseClients(string verb, string arg, bool allowHarness, out int clients, out bool vr,
        out bool harness) {
        clients = 1;
        vr = false;
        harness = false;
        foreach (string word in arg.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)) {
            int number;
            if (word == "vr") {
                vr = true;
            } else if (word == "harness" && allowHarness) {
                harness = true;
            } else if (word == "force") {
                // trigger.ps1's check for clients already on profiles 0…n-1 was overridden; nothing to do here.
            } else if (int.TryParse(word, out number) && number >= 0 && number <= 8) {
                clients = number;
            } else {
                return verb + ": unknown argument " + word + " (give the number of clients, 0 to 8, vr, "
                    + (allowHarness ? "harness " : "") + "and/or force)";
            }
        }
        return null;
    }

    // Sets the panel's "Number of Clients", "Force Non-VR" and "Enable World Reload". Null when set, else the outcome.
    static string SetClientSettings(string verb, int clients, bool vr) {
        if (!SetSdkSetting("NumClients", clients) || !SetSdkSetting("ForceNoVR", !vr)) {
            return verb + ": can't set the SDK's Build & Test settings (VRCSettings.NumClients, ForceNoVR)";
        }
        if (!SetSdkSetting("WatchWorlds", true)) {
            Log(verb + ": couldn't turn on Enable World Reload (VRCSettings.WatchWorlds); buildreload won't reach "
                + "these clients");
        }
        return null;
    }

    // Sets VRC_SdkBuilder.ActiveBuildType to Test, as the control panel's Build & Reload does before it builds. Found
    // by name, as it isn't public API; if it's gone, the build goes ahead anyway.
    static void SetTestBuildType() {
        foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            if (!assembly.GetName().Name.StartsWith("VRCSDKBase-Editor")) continue;
            foreach (Type type in assembly.GetTypes()) {
                if (type.Name != "VRC_SdkBuilder") continue;
                MemberInfo[] members = type.GetMember("ActiveBuildType", BindingFlags.Public | BindingFlags.Static);
                Type buildType = type.GetNestedType("BuildType");
                if (members.Length == 0 || buildType == null) return;
                object test = Enum.Parse(buildType, "Test");
                if (members[0] is PropertyInfo) ((PropertyInfo)members[0]).SetValue(null, test);
                else if (members[0] is FieldInfo) ((FieldInfo)members[0]).SetValue(null, test);
                return;
            }
        }
    }
#endif

    // Has the test clients started with world reload on load the last build again, as the control panel's Reload Last
    // Build does: they watch the world file, so this updates its time. No SDK sign-in needed.
    static void ReloadLast() {
        string path = EditorPrefs.GetString("lastVRCPath", "");
        if (path == "" || !File.Exists(path)) {
            Log("reloadlast: no last build to reload (buildtest or buildreload first)");
            return;
        }
        File.SetLastWriteTimeUtc(path, DateTime.UtcNow);
        Log("reloadlast: done (" + path + ")");
    }

#if VRC_WORLDS_SDK && UDON

    // The builder finds the scene's descriptor only when the control panel draws it, which it doesn't with Unity in
    // the background: IsValidBuilder does the same lookup. Null when the scene can be built, else the outcome line.
    static string CheckBuilder(IVRCSdkWorldBuilderApi builder, string verb) {
        MethodInfo validate = builder.GetType().GetMethod("IsValidBuilder");
        if (validate == null) return null;
        object[] parameters = { null };
        if ((bool)validate.Invoke(builder, parameters)) return null;
        return verb + ": the scene can't be built: " + FirstLine((string)parameters[0] ?? "(no reason given)");
    }

    // ---- The test harness ----
    // AutomationTestHarnessSetup (Assets/VRChatWorldUnityAutomation/TestHarness/Editor, in Assembly-CSharp-Editor,
    // which this assembly can't reference) adds the harness to the open scene and takes it out; it also strips it
    // from every build unless the keep file exists. So a test build adds it, saves, writes the keep file, builds, then
    // deletes the keep file, removes the harness and saves again: the scene on disk ends as it was.

    // Null when the harness is in and saved, else the outcome line.
    static string AddHarness(string verb) {
        string result = CallHarness("Add");
        if (result == null) return verb + ": the test harness isn't installed (Assets/" + "VRChatWorldUnityAutomation/"
            + "TestHarness; run install.ps1)";
        if (!result.StartsWith("added")) return verb + ": can't add the test harness: " + result;
        if (!EditorSceneManager.SaveOpenScenes()) {
            CallHarness("Remove");
            return verb + ": can't add the test harness: saving the scene failed";
        }
        KeepHarness(true);
        Log(verb + ": test harness " + result);
        return null;
    }

    static void RemoveHarness(string verb) {
        KeepHarness(false);
        string result = CallHarness("Remove") ?? "isn't installed";
        EditorSceneManager.SaveOpenScenes();
        Log(verb + ": test harness " + result);
    }

    static void KeepHarness(bool keep) {
        try {
            if (keep) File.WriteAllText(KeepPath, "yes");
            else if (File.Exists(KeepPath)) File.Delete(KeepPath);
        } catch (IOException) {
        }
    }

    // Calls AutomationTestHarnessSetup.<method>() and returns what it says; null when it isn't there.
    static string CallHarness(string method) {
        foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            Type type = assembly.GetType("AutomationTestHarnessSetup");
            if (type == null) continue;
            MethodInfo info = type.GetMethod(method, BindingFlags.Public | BindingFlags.Static);
            if (info == null) return null;
            return (string)info.Invoke(null, null);
        }
        return null;
    }

    // Sets a static property of the SDK's VRCSettings (the control panel's saved settings). Found by name, as its
    // namespace isn't public API.
    static bool SetSdkSetting(string name, object value) {
        foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
            if (!assembly.GetName().Name.StartsWith("VRCSDKBase-Editor")) continue;
            foreach (Type type in assembly.GetTypes()) {
                if (type.Name != "VRCSettings") continue;
                PropertyInfo property = type.GetProperty(name, BindingFlags.Public | BindingFlags.Static);
                if (property == null || !property.CanWrite) return false;
                property.SetValue(null, value);
                return true;
            }
        }
        return false;
    }

    static void BeginSdk(string verb) {
        sdkBusy = true;
        SessionState.SetString(KeySdkVerb, verb);
        SessionState.SetString(KeyState, StateSdk);
    }

    static void EndSdk() {
        sdkBusy = false;
        Finish();
    }

    // Logs the SDK in from its saved credentials, which the control panel only does from its drawing code, which
    // doesn't run while Unity is in the background: so this opens the panel, starts the login itself and keeps the
    // panel repainting until it's done. Signed out (no saved credentials, or they no longer work): logs it, notifies
    // the developer and returns false.
    static async Task<bool> EnsureLoggedIn(string verb) {
        EditorApplication.ExecuteMenuItem("VRChat SDK/Show Control Panel");
        if (!APIUser.IsLoggedIn && !ApiCredentials.Load()) {
            SignedOut(verb);
            return false;
        }
        for (int i = 0; i < LoginSeconds * 2 && !APIUser.IsLoggedIn; i++) {
            if (VRCSdkControlPanel.window != null) {
                VRCSdkControlPanel.InitAccount();
                VRCSdkControlPanel.window.Repaint();
            }
            await Task.Delay(500);
        }
        if (APIUser.IsLoggedIn) return true;
        SignedOut(verb);
        return false;
    }

    static void SignedOut(string verb) {
        Log(verb + ": the SDK isn't logged in (signed out); log in on the control panel (VRChat SDK > Show Control "
            + "Panel). The developer was shown a notification");
        Notify("VRChat SDK signed out", "Unity automation needs the VRChat SDK signed in for " + verb + " in "
            + Path.GetFileName(Directory.GetCurrentDirectory()) + ". Sign in on the VRChat SDK control panel.");
    }

    // Presses OK on the SDK's copyright agreement modal once it shows, for an opted-in project (CopyrightOptIn). Only
    // a modal whose text is VRCCopyrightAgreement.AgreementText, with its action button reading OK, is pressed. Gives
    // up when the upload ends (the accept file is gone) or after 15 minutes.
    static async void AcceptCopyrightWhenShown(string worldName) {
        DateTime giveUp = DateTime.Now.AddMinutes(15);
        Button pressed = null;
        int sinceSubmit = 0;
        while (DateTime.Now < giveUp && File.Exists(AcceptPath)) {
            await Task.Delay(250);
            Modal modal = FindCopyrightModal();
            if (modal == null) {
                if (pressed != null) {
                    Log("upload: accepted VRChat's \"Copyright ownership agreement\" for " + worldName
                        + " (AcceptCopyright)");
                    return;
                }
                continue;
            }
            Button ok = modal.Q<Button>("modal-action-button");
            if (ok == null || ok.text != "OK") {
                Log("upload: the copyright agreement's OK button wasn't found; waiting for the developer to press it");
                Notify("VRChat upload waiting", "Press OK on the copyright agreement in the VRChat SDK control panel.");
                return;
            }
            if (pressed == null || sinceSubmit >= 8) {
                Press(ok, pressed != null);
                pressed = ok;
                sinceSubmit = 0;
            } else {
                sinceSubmit++;
            }
        }
    }

    // The visible copyright agreement modal in the control panel, or null.
    static Modal FindCopyrightModal() {
        if (VRCSdkControlPanel.window == null || VRCSdkControlPanel.window.rootVisualElement == null) return null;
        foreach (Modal modal in VRCSdkControlPanel.window.rootVisualElement.Query<Modal>().ToList()) {
            if (!modal.IsOpen) continue;
            foreach (Label label in modal.Query<Label>().ToList()) {
                if (label.text == VRCCopyrightAgreement.AgreementText) return modal;
            }
        }
        return null;
    }

    // Presses a UI Toolkit button as a keyboard submit would (the Button's own handling of it); a second try, when
    // the first didn't close the modal, invokes its Clickable directly.
    static void Press(Button button, bool again) {
        if (!again) {
            using (NavigationSubmitEvent submit = NavigationSubmitEvent.GetPooled()) {
                submit.target = button;
                button.SendEvent(submit);
            }
            return;
        }
        MethodInfo simulate = typeof(Clickable).GetMethod("SimulateSingleClick",
            BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
        if (simulate == null || button.clickable == null) return;
        ParameterInfo[] parameters = simulate.GetParameters();
        object[] args = new object[parameters.Length];
        using (NavigationSubmitEvent submitAgain = NavigationSubmitEvent.GetPooled()) {
            submitAgain.target = button;
            for (int i = 0; i < parameters.Length; i++) {
                if (typeof(EventBase).IsAssignableFrom(parameters[i].ParameterType)) args[i] = submitAgain;
                else if (parameters[i].ParameterType == typeof(int)) args[i] = 0;
                else args[i] = parameters[i].HasDefaultValue ? parameters[i].DefaultValue : null;
            }
            simulate.Invoke(button.clickable, args);
        }
    }
#endif

    static void StepCompile(double now) {
        if (EditorApplication.isCompiling || EditorApplication.isUpdating) {
            SessionState.SetString(KeyDeadline, (now + SettleSeconds).ToString("R", CultureInfo.InvariantCulture));
            return;
        }
        if (now < GetTime(KeyDeadline)) return;
        Log(EditorUtility.scriptCompilationFailed ? "refresh: compile errors (see the Editor log)" : "refreshed");
        Finish();
    }

    static void StepPlay(double now) {
        bool played = SessionState.GetBool(KeyPlayed, false);
        if (!played) {
            if (EditorApplication.isPlaying) {
                SessionState.SetBool(KeyPlayed, true);
                Log("Play Mode started");
            } else if (!EditorApplication.isPlayingOrWillChangePlaymode && now > GetTime(KeyStartDeadline)) {
                Log("play: Play Mode didn't start (compile errors?)");
                Finish();
            }
            return;
        }
        if (!EditorApplication.isPlaying) {
            if (EditorApplication.isPlayingOrWillChangePlaymode) return;
            Log("Play Mode ended, " + SessionState.GetInt(KeyErrors, 0) + " errors logged");
            Finish();
            return;
        }
        if (SessionState.GetBool(KeyExiting, false)) return;
        string waitFor = SessionState.GetString(KeyWaitFor, "");
        bool waited = SessionState.GetBool(KeyWaitedAll, false);
        if (waited) {
            Log("every text was logged; leaving Play Mode");
        } else if (now > GetTime(KeyDeadline)) {
            Log(waitFor == "" ? "time up; leaving Play Mode" : "timed out waiting for: " + waitFor);
        } else {
            return;
        }
        SessionState.SetBool(KeyExiting, true);
        EditorApplication.ExitPlaymode();
    }

    // In Play Mode: counts errors (logging the first few) and crosses off the texts being waited for, logging the line
    // that held each.
    static void OnLog(string message, string stackTrace, LogType type) {
        if (SessionState.GetString(KeyState, StateIdle) != StatePlay) return;
        if (message.StartsWith(Prefix)) return;
        if (type == LogType.Error || type == LogType.Exception || type == LogType.Assert) {
            int errors = SessionState.GetInt(KeyErrors, 0) + 1;
            SessionState.SetInt(KeyErrors, errors);
            if (errors <= MaxErrorsLogged) Log("error: " + FirstLine(message));
        }
        string waitFor = SessionState.GetString(KeyWaitFor, "");
        if (waitFor == "") return;
        string[] texts = waitFor.Split('|');
        bool changed = false;
        for (int i = 0; i < texts.Length; i++) {
            if (texts[i] == "" || !message.Contains(texts[i])) continue;
            Log("logged: " + FirstLine(message));
            texts[i] = "";
            changed = true;
        }
        if (!changed) return;
        string left = string.Join("|", texts);
        SessionState.SetString(KeyWaitFor, left);
        // A single crossed-off text leaves "", the same as no texts given, so record it separately.
        if (left.Replace("|", "") == "") SessionState.SetBool(KeyWaitedAll, true);
    }

    static void Finish() {
        SessionState.SetString(KeyState, StateIdle);
        SessionState.EraseString(KeyWaitFor);
        SessionState.EraseString(KeyDeadline);
        SessionState.EraseString(KeyStartDeadline);
        SessionState.EraseString(KeyTarget);
        SessionState.EraseString(KeySdkVerb);
        SessionState.EraseBool(KeyPlayed);
        SessionState.EraseBool(KeyWaitedAll);
        SessionState.EraseBool(KeyExiting);
        SessionState.EraseInt(KeyErrors);
    }

    // An object in the open scenes by its hierarchy path ("Parent/Child"), inactive ones included.
    static GameObject FindObject(string path) {
        string[] names = path.Split('/');
        for (int s = 0; s < SceneManager.sceneCount; s++) {
            Scene scene = SceneManager.GetSceneAt(s);
            if (!scene.isLoaded) continue;
            foreach (GameObject root in scene.GetRootGameObjects()) {
                if (root.name != names[0]) continue;
                Transform t = root.transform;
                for (int i = 1; i < names.Length && t != null; i++) t = t.Find(names[i]);
                if (t != null) return t.gameObject;
            }
        }
        return null;
    }

    static double GetTime(string key) {
        return GetNumber(SessionState.GetString(key, ""));
    }

    // A number written in the invariant culture (the editor's own may use a decimal comma), 0 if it isn't one.
    static double GetNumber(string text) {
        double number;
        return double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out number) ? number : 0;
    }

    static string FirstLine(string text) {
        int end = text.IndexOf('\n');
        return end < 0 ? text : text.Substring(0, end).TrimEnd('\r');
    }

    static void Log(string text) {
        try {
            Directory.CreateDirectory(Folder);
            File.AppendAllText(LogPath, DateTime.Now.ToString("HH:mm:ss") + " " + text + "\n");
        } catch (IOException) {
        }
        Debug.Log(Prefix + text);
    }
}
