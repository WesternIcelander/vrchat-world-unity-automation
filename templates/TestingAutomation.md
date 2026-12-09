# TestingAutomation.md

This project's settings for the vrchat-world-unity-automation skill, specific to this developer. Not in git (listed in the project's `.gitignore` or `.git/info/exclude`).

## Play Mode tests

- **Done texts** (what `play` waits for, `|`-separated): e.g. `[MyTest] done`
- **Most seconds to wait:** e.g. 600
- **Before a run:** e.g. menu items that rebuild test objects, or none

## Production

- **Test instance URL:** `vrchat://launch?id=wrld_…:<instance>~…`
- **Profiles to launch:** e.g. 0, 2 (accounts in the skill's `developer.md`)
- **Done texts on each client:** e.g. the same as Play Mode
- **Expected failures on some clients:** e.g. none

## Test harness

For `buildtest harness` and `upload harness` builds, driven through `harness.ps1` (see the skill's SKILL.md).

- **Port:** (run `harness.ps1 port` to pick one)
- **Accounts:** e.g. `Name 1`, `Name 2` (VRChat display names, exactly; `send -Account 0` is the first)
- **Targets:** e.g. `World/Door`, `World/Hidden Panel` (optional; `#0`, `#1`… in commands, inactive objects too)

## VR checks

With the simulated headset (`vr-headset.ps1`), one client at a time.

- **Profile in VR:** e.g. 2
- **What to check in VR:** e.g. "grab `World/Key` with the right hand; the log says `[Key] picked up`"
- **Where to start:** e.g. `teleport 0 0 -2.5 0`, facing the thing to grab

## Reminders

Anything else to keep in mind when testing this project.
