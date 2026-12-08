using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using UdonSharp;
using UdonSharpEditor;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.SceneManagement;
using VRC.SDKBase;

// Adds the AutomationTestHarness to the open scene for a test build, and takes it out again (vrchat-world-unity-automation
// Claude Code skill). The editor trigger calls Add and Remove by reflection around `buildtest harness` and
// `upload harness`; this assembly (Assembly-CSharp-Editor) can reference the Udon# class, the trigger's can't.
//
// Settings come from TestingAutomation.md in the project's root, its "Test harness" section:
//   - **Port:** 39660
//   - **Accounts:** `Name 1`, `Name 2`          (display names; each polls /poll/<its index>)
//   - **Targets:** `World/Door`, `World/Hidden`  (optional; "#0", "#1"… in commands, inactive objects too)
//
// Every build of a scene that isn't one of those test builds has the harness stripped (OnProcessScene), so an upload
// from the control panel never ships it, even if it was left in the scene.
[InitializeOnLoad]
public class AutomationTestHarnessSetup : IProcessSceneWithReport {
    const string Folder = "Assets/VRChatWorldUnityAutomation/TestHarness";
    const string ScriptPath = Folder + "/AutomationTestHarness.cs";
    const string ProgramPath = Folder + "/AutomationTestHarness.asset";
    const string SettingsFile = "TestingAutomation.md";
    const string KeepPath = "Temp/EditorTrigger/keep-harness.txt"; // written by the trigger for a test build
    const string ObjectName = "AutomationTestHarness";

    static AutomationTestHarnessSetup() {
        EditorApplication.delayCall += EnsureProgramAsset;
    }

    // Udon# needs a program asset per script. Made here once (compiling it is asynchronous: it's ready a moment later).
    static void EnsureProgramAsset() {
        if (AssetDatabase.LoadAssetAtPath<UdonSharpProgramAsset>(ProgramPath) != null) return;
        MonoScript script = AssetDatabase.LoadAssetAtPath<MonoScript>(ScriptPath);
        if (script == null) return;
        UdonSharpProgramAsset asset = ScriptableObject.CreateInstance<UdonSharpProgramAsset>();
        asset.sourceCsScript = script;
        AssetDatabase.CreateAsset(asset, ProgramPath);
        AssetDatabase.SaveAssets();
        ClearConsole();
        UdonSharpProgramAsset.CompileAllCsPrograms(true);
        Debug.Log("[TestHarness] created its Udon# program asset");
    }

    // Udon# won't compile while the Console lists a compile error, even a stale one.
    static void ClearConsole() {
        typeof(Editor).Assembly.GetType("UnityEditor.LogEntries").GetMethod("Clear").Invoke(null, null);
    }

    // Adds the harness to the active scene (replacing one already there) and marks the scene changed. Returns
    // "added …" or the reason it couldn't.
    public static string Add() {
        string text;
        try {
            text = File.ReadAllText(SettingsFile);
        } catch (IOException) {
            return "no " + SettingsFile + " in the project's root";
        }
        Match port = Regex.Match(text, @"^\s*-\s*\*\*Port:\*\*\s*(\d+)", RegexOptions.Multiline);
        if (!port.Success) return SettingsFile + " has no \"- **Port:** <number>\" line (its Test harness section)";
        List<string> accounts = Names(text, "Accounts");
        if (accounts.Count == 0) {
            return SettingsFile + " has no \"- **Accounts:** `name`, `name`…\" line (its Test harness section)";
        }
        List<GameObject> targets = new List<GameObject>();
        foreach (string path in Names(text, "Targets")) {
            GameObject found = FindInScene(path);
            if (found == null) return "no target object at " + path + " (Targets in " + SettingsFile + ")";
            targets.Add(found);
        }
        if (AssetDatabase.LoadAssetAtPath<UdonSharpProgramAsset>(ProgramPath) == null) {
            EnsureProgramAsset();
            return "its Udon# program asset was just created and is compiling; try again in a moment";
        }

        RemoveAll();
        Scene scene = SceneManager.GetActiveScene();
        GameObject go = new GameObject(ObjectName);
        SceneManager.MoveGameObjectToScene(go, scene);
        AutomationTestHarness harness = UdonSharpUndo.AddComponent<AutomationTestHarness>(go);
        harness.accounts = accounts.ToArray();
        harness.pollUrls = new VRCUrl[accounts.Count];
        for (int i = 0; i < accounts.Count; i++) {
            harness.pollUrls[i] = new VRCUrl("http://127.0.0.1:" + port.Groups[1].Value + "/poll/" + i);
        }
        harness.targets = targets.ToArray();
        try {
            UdonSharpEditorUtility.CopyProxyToUdon(harness);
        } catch (System.InvalidOperationException) {
            Object.DestroyImmediate(go);
            return "Udon# is still compiling the harness; try again in a moment";
        }
        EditorSceneManager.MarkSceneDirty(scene);
        return "added to " + scene.name + " for " + accounts.Count + " accounts, port " + port.Groups[1].Value
            + (targets.Count > 0 ? ", " + targets.Count + " targets" : "");
    }

    [MenuItem("Tools/VRChat World Unity Automation/Add Test Harness")]
    static void AddFromMenu() {
        Debug.Log("[TestHarness] " + Add());
    }

    [MenuItem("Tools/VRChat World Unity Automation/Remove Test Harness")]
    static void RemoveFromMenu() {
        Debug.Log("[TestHarness] " + Remove());
    }

    // Removes every harness from the open scenes. Returns "removed N".
    public static string Remove() {
        int count = RemoveAll();
        return "removed " + count;
    }

    static int RemoveAll() {
        int count = 0;
        foreach (AutomationTestHarness harness in Object.FindObjectsOfType<AutomationTestHarness>(true)) {
            GameObject go = harness.gameObject;
            EditorSceneManager.MarkSceneDirty(go.scene);
            Object.DestroyImmediate(go);
            count++;
        }
        return count;
    }

    // The `quoted` names on the "- **<label>:**" line.
    static List<string> Names(string text, string label) {
        List<string> names = new List<string>();
        Match line = Regex.Match(text, @"^\s*-\s*\*\*" + label + @":\*\*(.*)$", RegexOptions.Multiline);
        if (!line.Success) return names;
        foreach (Match name in Regex.Matches(line.Groups[1].Value, "`([^`]+)`")) names.Add(name.Groups[1].Value);
        return names;
    }

    // An object in the open scenes by hierarchy path, active or not.
    static GameObject FindInScene(string path) {
        string[] parts = path.Split('/');
        for (int s = 0; s < SceneManager.sceneCount; s++) {
            foreach (GameObject root in SceneManager.GetSceneAt(s).GetRootGameObjects()) {
                if (root.name != parts[0]) continue;
                Transform current = root.transform;
                for (int i = 1; i < parts.Length && current != null; i++) current = current.Find(parts[i]);
                if (current != null) return current.gameObject;
            }
        }
        return null;
    }

    // ---- Stripping from other builds ----

    public int callbackOrder => -10000; // before Udon#'s own scene processing

    public void OnProcessScene(Scene scene, BuildReport report) {
        // Entering Play Mode isn't a build. (The report can't tell: it's null for asset bundle builds too.)
        if (EditorApplication.isPlayingOrWillChangePlaymode) return;
        if (File.Exists(KeepPath)) return;
        foreach (GameObject root in scene.GetRootGameObjects()) {
            foreach (AutomationTestHarness harness in root.GetComponentsInChildren<AutomationTestHarness>(true)) {
                Debug.Log("[TestHarness] stripped from the build of " + scene.name + " (not a test build)");
                Object.DestroyImmediate(harness.gameObject);
            }
        }
    }
}
