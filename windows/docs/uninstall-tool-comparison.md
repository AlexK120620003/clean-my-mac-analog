# Uninstall Tool vs CleanAnalog Uninstaller

This note compares CrystalIDEA Uninstall Tool 3.8.1 with the CleanAnalog Uninstaller. Uninstall Tool was studied from the outside only. Sources: its install folder (file names and version info), its language files (feature names), its preferences file, read-only registry and service queries, and the public website. It was not run, decompiled or patched. No text or assets were copied.

## How Uninstall Tool works (observed)

**Parts it installs**
- The main program and a helper program.
- Explorer context-menu extensions. A COM shell extension is registered under `exefile` and `Msi.Package` (ContextMenuHandlers) for "Install and trace". A sparse MSIX package adds the Windows 11 menu entries.
- A Control Panel applet and a taskbar pinning helper.
- A scheduled task per user, running with the highest privileges, so the program can start elevated without a UAC prompt.
- A kernel minifilter driver, `CisUtMonitor` (file-system filter, "FSFilter Activity Monitor" group, starts on demand). Its description says it tracks newly created files and registry items.

**Finding leftovers ("Uninstall Wizard")**
- It runs the program's own uninstaller first. A setting chooses whether the wizard asks, runs automatically or is off.
- After the uninstaller exits, it scans for what is left. Results come in a tree with two groups: file system and registry, each with an item count. The user ticks items, reviews them and finishes. There is a removal log, and the list can be exported to XML.
- The method is not public. From the feature set it matches on the install folder, publisher and product names in common data folders and Software keys, and on the program's own entries.

**Install Tracker**
- "Install and trace" starts a setup under the driver. The driver logs created files, folders and keys, renames, deleted keys, set values, and started or ended processes.
- Tracing stops by itself when every setup process has ended. If the user says the install did not succeed, it can revert what was traced.
- One trace can create several program entries. The user can append data to a trace, undo a trace, or view it as XML. Dependent items are remembered.
- Uninstalling a traced program removes exactly the traced items.

**Forced uninstall**
- "Force Removal" removes a program without its uninstaller. There is also a batch version. Both require ticking a box that the user understands the risk.
- When an uninstaller fails, it offers to clean up anyway.
- It can end running processes of the program. Locked files are deleted at the next restart.

**Other**
- Batch uninstall, with a maximum batch size.
- "Remove entry" removes only the list entry.
- Categories: apps, system components, hidden entries, Store apps and recently installed programs.
- A startup manager and an HTML export of the list.

**Backup and undo**
- No sign of registry backups (.reg export) or of System Restore points was found in the files, settings or site. Removed files can go to the Recycle Bin. Removed registry items appear to be gone for good.

## What CleanAnalog does now

**Deep trace scan (`Core/Apps/Traces.cs`)**
- It runs after a successful uninstall, for Force removal, for batch uninstall, and as a dry-run preview.
- **Files:** the install folder, AppData, ProgramData and Start menu folders (existing leftover finder), plus shortcuts on both desktops and in both Start menus that point into the install folder.
- **Registry:**
  - the stale Uninstall entry;
  - `Software\<Product>` and `Software\<Vendor>\<Product>` in HKCU and in HKLM (64-bit and 32-bit views);
  - Uninstall entries of other programs that point into the folder and whose uninstaller is gone;
  - App Paths;
  - COM classes (CLSID) served from the folder;
  - `Applications\<exe>`;
  - ProgIDs whose open command or icon points in;
  - shell verbs and context-menu, drag-drop and property-sheet handlers on `*`, Directory, Folder, Drive and the desktop background.
- **Services** whose binary is in the folder, or that are named after the program and whose binary is gone.
- **Scheduled tasks** whose action runs from the folder.
- **Firewall rules** for programs in the folder, read from the registry rule store.
- **Install Tracker records:** every item tracked for the program.

Each trace has a reason and a confidence level (High, Medium or Low). Only High items that are not protected start selected.

**Protection (`Core/Apps/RegistryProtection.cs`)**
- Registry keys are refused unless they pass a hard list. The rules:
  - Only keys under `Software` qualify.
  - Microsoft keys qualify only for an Uninstall or App Paths entry, and not for KB updates or Windows programs.
  - File-extension keys (`.mp4`) are never removed; only the ProgID itself is.
  - Class tables (Interface, TypeLib, AppID) and well-known Windows CLSIDs are never removed.
  - On shared roots such as `*` and `Directory`, only a non-Windows verb or handler qualifies.
  - Microsoft, Windows, Classes, Policies and hardware vendors are protected.
  - Shared vendor keys (Google, Adobe, Oracle, JetBrains, game launchers and others) are protected at vendor level, while their product subkeys still qualify.
- The list is checked twice: when the scan runs and again just before deleting. The platform registry editor also refuses to delete a protected key itself.
- Protected items are also: Windows services and critical services, tasks under `\Microsoft\`, and Windows firewall rules (names that start with `@`, programs in the Windows folder).

**Removal and undo (`Core/Apps/TraceRemoval.cs`)**
- **Registry:** every key is exported to a `.reg` file in `%APPDATA%\CleanAnalog\modules\uninstaller\backups\<id>\` before anything is deleted. HKCU keys are then deleted in-process. HKLM keys are deleted by one elevated `reg import` of a generated delete script (one UAC prompt), then each key is checked.
- **Services** are stopped and deleted, **tasks** are exported to XML and then deleted, and **firewall rules** are deleted. Each runs through `PrivilegedCommand` and `ElevatedRunner`.
- **Files** go to the Recycle Bin through `Remover`. A Program Files install folder goes to the Recycle Bin through one elevated command, after a policy check.
- **Undo** re-imports the .reg files, recreates services, tasks and firewall rules, and restores files from the Recycle Bin. The steps are kept in `undo.json` next to the backups.
- Every action is journaled. Dry run (on by default) reports everything and changes nothing.

**Install Tracker (`Core/Apps/InstallTracker.cs`)**
- It needs no driver. It records the names of the top-level folders, Software and Classes keys, Uninstall and App Paths entries, services, tasks, firewall rules, shortcuts and desktop items. It takes one snapshot before the setup runs and one after the user confirms the setup is done.
- The diff keeps only the topmost new item and drops noise: Temp, Microsoft folders, Package Cache, CleanAnalog's own data, and protected keys.
- It is saved per new Uninstall entry in `modules\uninstaller\tracked\`. Uninstalling that program later lists every tracked item as High confidence, even when its name does not match.

**Force removal (`Core/Apps/ForcedUninstall.cs`)**
- It plans removal for a program whose uninstaller is missing, failed, or that the user chooses. Store apps, Windows components and shared Microsoft runtimes are refused.
- Warnings cover MSI programs, an unknown folder, and an uninstaller that still works.
- The user then sees the same trace review as after an uninstall.

**Batch uninstall:** select several programs with Ctrl or Shift. Their uninstallers run one after another, then one review lists everything they left.

## Comparison

| Area | Uninstall Tool | CleanAnalog before | CleanAnalog after this change |
|---|---|---|---|
| Runs the program's own uninstaller | Yes | Yes | Yes |
| Leftover files and folders | Yes | Yes (AppData, ProgramData, Start menu) | Yes, plus the install folder and shortcuts that point in |
| Registry leftovers | Yes | No | Yes: Software keys, Uninstall entry, App Paths, ProgIDs, CLSIDs, context-menu handlers |
| Services, scheduled tasks, firewall rules | Not clearly shown | No | Yes |
| Why each item matched | Partly (tree) | Yes, files only | Yes, every item, with a confidence level |
| Protected keys and items | Not documented | Files only (safety policy) | Hard list for the registry, services, tasks and rules, checked twice |
| Registry backup before deleting | None found | n/a | A .reg export for every key |
| Undo | Recycle Bin for files | Recycle Bin for files | Files, registry, services, tasks and firewall rules |
| Install Tracker | Kernel driver, live log | No | Before-and-after snapshot, no driver |
| Revert a failed install | Yes | No | No (the diff is shown, nothing is reverted) |
| Forced uninstall | Yes, with a risk checkbox | No | Yes, with a plan and warnings |
| Batch uninstall | Yes | No | Yes |
| Ends running processes | Yes | No | No |
| Deletes locked files at restart | Yes | No | No (the item is reported as not removed) |
| Dry run | No | Yes | Yes (on by default) |
| Admin rights | Scheduled task skips UAC | Per task UAC | Per task UAC, one prompt for all HKLM keys |

## Limits and honest stubs

- **Install Tracker sees names only, not every change.**
  - It sees items created at the top levels it lists. Values added to existing keys, files added inside existing folders, and changes to shared keys are not tracked.
  - Anything else that runs during setup is recorded too. The confirmation tells the user to close other setups first.
  - There is no "revert a failed install".
- **No process termination and no delete-at-restart.** A locked file is reported as not removed.
- **Several UAC prompts.** All HKLM keys share one prompt. Each service, task, firewall rule and Program Files folder asks once.
- **Firewall rule undo** recreates the name, direction, action, program, protocol and local ports. Other properties (profiles, remote addresses, interface types) are not restored.
- **Service undo** recreates the binary path, start type and display name. The account, dependencies and recovery options are not restored.
- **Program Files folder undo** is "Show in Recycle Bin", because restoring it needs administrator rights.
- **Store apps** are not force-removed. Use Settings for them.
- **Matching is heuristic.** Medium and Low items are never preselected, and protected items can never be selected.
- **Not tested on real services or keys.** Tests use an in-memory registry and fake elevated runners. Demo mode uses a fake registry, services, tasks and installer.
