using UdonSharp;
using UnityEngine;
using VRC.SDK3.StringLoading;
using VRC.SDKBase;
using VRC.Udon;
using VRC.Udon.Common.Interfaces;

// Test harness for the vrchat-world-unity-automation Claude Code skill. Added to the scene only for test builds (the
// editor trigger's `buildtest harness` and `upload harness`), and stripped from every other build.
//
// Each client long-polls the skill's harness.ps1 server on this computer, at the URL for its account (VRCUrls can't be
// made at runtime, so there's one per account), runs the commands it gets, and logs the outcome of each to its output
// log. It also logs its player's position every second. The server answers each poll with every command waiting, one
// per line, "<id> <verb> <arguments>", or with nothing after about 20 s. Targets (<target>) are "#<n>" (the nth entry of
// `targets`, found in the editor, so inactive objects work too) or a hierarchy path to an active object, and come last
// so paths can hold spaces. Values can't hold spaces: write %20 for one.
//   teleport <x> <y> <z> [<yaw>]                         TeleportTo the position, facing yaw degrees
//   event <name> <target>                                 SendCustomEvent on every UdonBehaviour of the target
//   netevent <All|Owner> <name> <target>                  SendCustomNetworkEvent on every UdonBehaviour of the target
//   interact <target>                                     as clicking it: the _interact event
//   set <variable> <int|float|bool|string> <value> <target>   SetProgramVariable on every UdonBehaviour of the target
//   owner <target>                                        make the local player its owner
//   active <true|false> <target>                          SetActive
//   status                                                log the status line now
//   say <text>                                            log the text (a marker)
// Network check: "netevent All HarnessPing AutomationTestHarness" makes every client's harness log "received HarnessPing".
// Logs "[TestHarness] done <id>[: <detail>]" or "[TestHarness] failed <id>: <reason>" for each command.
// NoVariableSync (not None) so it can receive network events: HarnessPing.
[UdonBehaviourSyncMode(BehaviourSyncMode.NoVariableSync)]
public class AutomationTestHarness : UdonSharpBehaviour {
    public string[] accounts;
    public VRCUrl[] pollUrls;
    public GameObject[] targets;

    const string Prefix = "[TestHarness] ";
    const float StatusSeconds = 1;
    const float RetrySeconds = 5;

    VRCUrl pollUrl;
    int errors;

    void Start() {
        VRCPlayerApi local = Networking.LocalPlayer;
        if (local == null) return;
        string name = local.displayName;
        for (int i = 0; i < accounts.Length && i < pollUrls.Length; i++) {
            if (accounts[i] == name) pollUrl = pollUrls[i];
        }
        if (pollUrl == null) {
            Debug.Log(Prefix + name + " isn't in the harness's accounts; not polling");
        } else {
            Debug.Log(Prefix + "polling as " + name + " on " + pollUrl.Get());
            SendCustomEventDelayedSeconds(nameof(_Poll), 1);
        }
        SendCustomEventDelayedSeconds(nameof(_Status), StatusSeconds);
    }

    // A network event every client's harness logs, to check networking: "netevent All HarnessPing AutomationTestHarness"
    // from one client, then look for "received HarnessPing" in the others' logs.
    public void HarnessPing() {
        Debug.Log(Prefix + "received HarnessPing");
    }

    public void _Status() {
        LogStatus();
        SendCustomEventDelayedSeconds(nameof(_Status), StatusSeconds);
    }

    void LogStatus() {
        VRCPlayerApi local = Networking.LocalPlayer;
        if (local == null) return;
        Vector3 head = local.GetTrackingData(VRCPlayerApi.TrackingDataType.Head).position;
        Debug.Log(Prefix + "status pos=" + Vec(local.GetPosition()) + " yaw=" + Num(local.GetRotation().eulerAngles.y)
            + " head=" + Vec(head) + " eye=" + Num(local.GetAvatarEyeHeightAsMeters()) + " vr=" + local.IsUserInVR());
    }

    public void _Poll() {
        VRCStringDownloader.LoadUrl(pollUrl, (IUdonEventReceiver)this);
    }

    public override void OnStringLoadSuccess(IVRCStringDownload result) {
        if (errors > 0) Debug.Log(Prefix + "reached the server again");
        errors = 0;
        string[] lines = result.Result.Split('\n');
        for (int i = 0; i < lines.Length; i++) {
            string line = lines[i].Trim();
            if (line.Length > 0) Run(line);
        }
        // VRChat starts one string download every 5 s at most, so this waits in its queue when needed.
        _Poll();
    }

    public override void OnStringLoadError(IVRCStringDownload result) {
        // Logged the first time, then once a minute, so a stopped server doesn't flood the log.
        if (errors % 12 == 0) {
            // 401 "Not trusted url hit: Access Denied": the client started with "Allow Untrusted URLs" off.
            string why = result.ErrorCode == 401 ? "; VRChat's \"Allow Untrusted URLs\" is off in this client" : "";
            Debug.Log(Prefix + "can't reach the server (" + result.ErrorCode + " " + result.Error + why
                + "); retrying every " + RetrySeconds + " s");
        }
        errors++;
        SendCustomEventDelayedSeconds(nameof(_Poll), RetrySeconds);
    }

    // ---- Commands ----

    void Run(string line) {
        string id = Word(line, 0);
        string verb = Word(line, 1);
        Debug.Log(Prefix + "got " + line);
        string error;
        if (verb == "teleport") error = Teleport(line);
        else if (verb == "event") error = ForBehaviours(line, 3, "event", Word(line, 2), "");
        else if (verb == "netevent") error = ForBehaviours(line, 4, "netevent", Word(line, 3), Word(line, 2));
        else if (verb == "interact") error = ForBehaviours(line, 2, "event", "_interact", "");
        else if (verb == "set") error = Set(line);
        else if (verb == "owner") error = Owner(line);
        else if (verb == "active") error = Active(line);
        else if (verb == "status") {
            LogStatus();
            error = "";
        } else if (verb == "say") {
            Debug.Log(Prefix + "says " + Rest(line, 2));
            error = "";
        } else error = "unknown command " + verb;
        if (error.Length > 0 && !error.StartsWith("+")) {
            Debug.Log(Prefix + "failed " + id + ": " + error);
        } else {
            Debug.Log(Prefix + "done " + id + (error.Length > 1 ? ": " + error.Substring(1) : ""));
        }
    }

    // Each command returns "" when done, "+<detail>" when done with a detail to log, or a reason it failed.

    string Teleport(string line) {
        float x = ParseNumber(Word(line, 2));
        float y = ParseNumber(Word(line, 3));
        float z = ParseNumber(Word(line, 4));
        if (float.IsNaN(x) || float.IsNaN(y) || float.IsNaN(z)) return "teleport needs <x> <y> <z> [<yaw>]";
        string yawText = Word(line, 5);
        float yaw = yawText.Length > 0 ? ParseNumber(yawText) : 0;
        if (float.IsNaN(yaw)) return "yaw isn't a number: " + yawText;
        Networking.LocalPlayer.TeleportTo(new Vector3(x, y, z), Quaternion.Euler(0, yaw, 0));
        return "";
    }

    string ForBehaviours(string line, int targetWord, string kind, string eventName, string audience) {
        if (eventName.Length == 0) return kind + " needs an event name";
        GameObject target = FindTarget(Rest(line, targetWord));
        if (target == null) return "no target " + Rest(line, targetWord);
        UdonBehaviour[] behaviours = target.GetComponents<UdonBehaviour>();
        if (behaviours.Length == 0) return target.name + " has no UdonBehaviour";
        if (kind == "netevent" && audience != "All" && audience != "Owner") return "netevent needs All or Owner";
        for (int i = 0; i < behaviours.Length; i++) {
            if (kind == "netevent") {
                behaviours[i].SendCustomNetworkEvent(
                    audience == "All" ? NetworkEventTarget.All : NetworkEventTarget.Owner, eventName);
            } else {
                behaviours[i].SendCustomEvent(eventName);
            }
        }
        return "+" + eventName + " sent to " + behaviours.Length + " behaviour(s) on " + target.name;
    }

    string Set(string line) {
        string variable = Word(line, 2);
        string type = Word(line, 3);
        string text = Word(line, 4).Replace("%20", " ");
        GameObject target = FindTarget(Rest(line, 5));
        if (target == null) return "no target " + Rest(line, 5);
        object value;
        if (type == "string") {
            value = text;
        } else if (type == "bool") {
            if (text != "true" && text != "false") return "not a bool: " + text;
            value = text == "true";
        } else if (type == "int") {
            float number = ParseNumber(text);
            if (float.IsNaN(number) || number != Mathf.Round(number)) return "not an int: " + text;
            value = (int)number;
        } else if (type == "float") {
            float number = ParseNumber(text);
            if (float.IsNaN(number)) return "not a number: " + text;
            value = number;
        } else {
            return "set needs a type: int, float, bool or string";
        }
        UdonBehaviour[] behaviours = target.GetComponents<UdonBehaviour>();
        if (behaviours.Length == 0) return target.name + " has no UdonBehaviour";
        for (int i = 0; i < behaviours.Length; i++) behaviours[i].SetProgramVariable(variable, value);
        return "+" + variable + " set on " + behaviours.Length + " behaviour(s) of " + target.name;
    }

    string Owner(string line) {
        GameObject target = FindTarget(Rest(line, 2));
        if (target == null) return "no target " + Rest(line, 2);
        Networking.SetOwner(Networking.LocalPlayer, target);
        return "";
    }

    string Active(string line) {
        string state = Word(line, 2);
        if (state != "true" && state != "false") return "active needs true or false";
        GameObject target = FindTarget(Rest(line, 3));
        if (target == null) return "no target " + Rest(line, 3);
        target.SetActive(state == "true");
        return "";
    }

    GameObject FindTarget(string target) {
        if (target.Length == 0) return null;
        if (target.StartsWith("#")) {
            float index = ParseNumber(target.Substring(1));
            if (float.IsNaN(index)) return null;
            int i = (int)index;
            if (targets == null || i < 0 || i >= targets.Length) return null;
            return targets[i];
        }
        return GameObject.Find(target);
    }

    // ---- Text ----

    // The nth space-separated word of the line ("" when there's none).
    string Word(string line, int n) {
        int start = WordStart(line, n);
        if (start < 0) return "";
        int end = line.IndexOf(' ', start);
        return end < 0 ? line.Substring(start) : line.Substring(start, end - start);
    }

    // The line from its nth word on ("" when there's none).
    string Rest(string line, int n) {
        int start = WordStart(line, n);
        return start < 0 ? "" : line.Substring(start).Trim();
    }

    int WordStart(string line, int n) {
        int i = 0;
        for (int word = 0; ; word++) {
            while (i < line.Length && line[i] == ' ') i++;
            if (i >= line.Length) return -1;
            if (word == n) return i;
            while (i < line.Length && line[i] != ' ') i++;
        }
    }

    // Parses "-12.5" and the like whatever the client's culture (float.Parse follows it, and some use a comma). NaN when
    // it isn't a number.
    float ParseNumber(string text) {
        float number = 0;
        if (text.Length == 0) return float.NaN;
        int i = 0;
        bool negative = false;
        if (text[0] == '-' || text[0] == '+') {
            negative = text[0] == '-';
            i = 1;
        }
        bool digits = false;
        float scale = 0;
        for (; i < text.Length; i++) {
            char c = text[i];
            if (c >= '0' && c <= '9') {
                digits = true;
                if (scale == 0) {
                    number = number * 10 + (c - '0');
                } else {
                    number += (c - '0') * scale;
                    scale /= 10;
                }
            } else if ((c == '.' || c == ',') && scale == 0) {
                scale = 0.1f;
            } else {
                return float.NaN;
            }
        }
        if (!digits) return float.NaN;
        return negative ? -number : number;
    }

    string Num(float value) {
        return value.ToString("F2").Replace(',', '.');
    }

    string Vec(Vector3 v) {
        return Num(v.x) + "," + Num(v.y) + "," + Num(v.z);
    }
}
