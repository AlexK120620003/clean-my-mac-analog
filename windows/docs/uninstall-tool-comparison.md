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

**Install Tracker v2 (`Core/Apps/InstallTrace.cs`, `InstallRecord.cs`, `src/CleanAnalog.Tracer/`)**
- It needs no driver. It uses Windows event tracing (ETW), the same kernel events Process Monitor reads: Microsoft-Windows-Kernel-Process (process start and stop), Microsoft-Windows-Kernel-File (new files and folders, files replaced on open, deletes, renames) and Microsoft-Windows-Kernel-Registry (keys created and deleted, values set and deleted).
- Event tracing needs administrator rights, so a small helper, `CleanAnalog.Tracer.exe`, sits next to `CleanAnalog.exe`. It starts with one UAC prompt per tracked install through the closed command `PrivilegedCommand.StartInstallTracer`. The command only runs the helper next to the app, and the log must be a `.jsonl` file inside `%LOCALAPPDATA%\CleanAnalog`. The helper checks its arguments again.
- The helper writes one JSON line per event to `modules\uninstaller\traces\` and translates kernel names (`\Device\HarddiskVolume3\…`, `\REGISTRY\USER\<sid>\…`) into `C:\…` and `HKCU\…`. It stops when CleanAnalog sets a named stop event, 15 seconds after the setup's last process ends, when CleanAnalog exits, or after 4 hours.
- **Process tree.** Only changes made by the setup the user started, and by every process it starts at any depth, count.
- **Windows Installer heuristic.** MSI work is done by the Windows Installer service (`msiexec.exe /V`), which is not a child of the setup. So changes by any `msiexec.exe` process, including ones running before tracing began and their children, count only while a setup process runs and for 15 seconds after the last one ends. An unrelated MSI install at the same moment would be recorded too. The confirmation asks the user to close other setups first.
- **Noise filter.** Items created and deleted again, Temp, Prefetch, caches, crash dumps, logs, Package Cache, Windows Installer's own data, Explorer state, AppCompat, tracing keys and CleanAnalog's own data are dropped. Only the topmost new folder or key is kept.
- **Values in existing keys.** For each value set in a key that already existed, Windows reports whether the value existed before. A new value is recorded by key and name, for example `HKCU\…\Run › VendorTray`. Uninstall then removes just that value and leaves the key. A changed value is only reported. Values in keys Windows relies on (Winlogon, Image File Execution Options, Policies, Shell Folders, Installer and servicing data) are never removed.
- **Services, tasks and firewall rules** are written by Windows services, not by the setup. They come from a quick before-and-after list of services, tasks, rules and Uninstall entries.
- If the user declines the UAC prompt or the helper cannot start, the older before-and-after snapshot tracker (`InstallTracker.cs`) runs instead.
- The record is saved per new Uninstall entry in `modules\uninstaller\tracked\`. Uninstalling that program later lists every tracked item as High confidence.

**Closing the running program (`Core/Apps/RunningPrograms.cs`)**
- Before uninstall, Force removal and batch uninstall, CleanAnalog lists processes whose program file is inside the install folder.
- It shows them, asks, and asks each window to close (like clicking X). If some do not close, it asks again before ending them.
- It never touches CleanAnalog itself, critical processes, Windows processes, services (they stop when their service is removed), or processes in another user's session.
- Each process is checked again just before it is ended, so a reused process id is never touched. Dry run only reports.

**Locked files at restart (`Core/Apps/RebootDeletes.cs`)**
- Files that are in use are not moved half-way. They are reported as in use.
- CleanAnalog can then offer to delete them early in the next restart, with `MoveFileEx(…, MOVEFILE_DELAY_UNTIL_REBOOT)` through the helper (closed command `ScheduleDeleteAtRestart`, one UAC prompt).
- This is permanent. It skips the Recycle Bin and cannot be undone, so it has its own confirmation that lists the items and says so.
- Only file traces the scan already found with high confidence, or that the Install Tracker recorded, qualify. They must not be protected, and SafetyPolicy must allow each item and every file and folder inside it as a permanent removal. Links (junctions, symlinks) are refused. Dry run only reports.
- CleanAnalog keeps its own list (`modules\uninstaller\pending-restart.json`). The Uninstaller shows "N items will be removed after restart" with **Cancel deletion**. Cancelling runs `CancelDeleteAtRestart`, which takes only CleanAnalog's own delete entries out of `PendingFileRenameOperations` and leaves every other entry alone. After a restart the list is compared with what is left, and the result is journaled.
**Force removal (`Core/Apps/ForcedUninstall.cs`)**
- It plans removal for a program whose uninstaller is missing, failed, or that the user chooses. Store apps, Windows components and shared Microsoft runtimes are refused.
- Warnings cover MSI programs, an unknown folder, and an uninstaller that still works.
- The user then sees the same trace review as after an uninstall.

**Batch uninstall:** select several programs with Ctrl or Shift. Their uninstallers run one after another, then one review lists everything they left.

## Comparison

| Area | Uninstall Tool | CleanAnalog before | CleanAnalog now |
|---|---|---|---|
| Runs the program's own uninstaller | Yes | Yes | Yes |
| Leftover files and folders | Yes | Yes (AppData, ProgramData, Start menu) | Yes, plus the install folder and shortcuts that point in |
| Registry leftovers | Yes | Software keys, Uninstall entry, App Paths, ProgIDs, CLSIDs, context-menu handlers | The same, plus single values a tracked setup added to existing keys |
| Services, scheduled tasks, firewall rules | Not clearly shown | No | Yes |
| Why each item matched | Partly (tree) | Yes, files only | Yes, every item, with a confidence level |
| Protected keys and items | Not documented | Files only (safety policy) | Hard list for the registry, services, tasks and rules, checked twice |
| Registry backup before deleting | None found | n/a | A .reg export for every key |
| Undo | Recycle Bin for files | Recycle Bin for files | Files, registry, services, tasks and firewall rules |
| Install Tracker | Kernel driver, live log | Before-and-after snapshot | Live event tracing (ETW) of the setup's process tree, no driver; snapshot fallback without admin rights |
| Revert a failed install | Yes | No | No (the record is shown, nothing is reverted) |
| Forced uninstall | Yes, with a risk checkbox | No | Yes, with a plan and warnings |
| Batch uninstall | Yes | No | Yes |
| Ends running processes | Yes | No | Yes: asks, closes windows politely, then ends what is left only if the user agrees again |
| Deletes locked files at restart | Yes | No | Yes, for high-confidence or tracked files only, with a separate "permanent" confirmation and Cancel before restart |
| Dry run | No | Yes | Yes (on by default) |
| Admin rights | Scheduled task skips UAC | Per task UAC | Per task UAC: one for tracing, one for all HKLM keys or values, one for restart deletion |

## Limits and honest stubs

- **Install Tracker v2 is event tracing, not a driver.**
  - Under heavy load Windows can drop events. The helper counts lost events, and the result says when the record may be incomplete.
  - A rename event does not carry the new name. When a file created during the install is renamed, the helper looks for the one new entry in the same folder. If that is not clear, the new name is not recorded. Renames of files that existed before are only reported.
  - Files that existed and were replaced are reported as changed, never removed. Their old content is not saved, so there is no "revert a failed install".
  - The Windows Installer heuristic can record work from another MSI install that runs at the same time. Changes the installer service makes more than 15 seconds after the setup ends are not recorded.
  - Only fixed and removable drives with a letter are traced. Network shares, other users' hives and app hives are ignored.
  - 64-bit Windows only. On other systems, and when the user declines UAC, the snapshot tracker runs. It sees only new top-level folders and keys, not values added to existing keys.
  - It was built and unit-tested on synthetic events. The real helper was not run on this PC during development.
- **Closing programs.** Ending a process runs without administrator rights, so an elevated process may refuse with "Access is denied". It is reported, and its files can be deleted at restart. Services are never ended this way; they stop when the service is removed.
- **Deletion at restart is permanent** and cannot be undone. After the restart it can only be reported. Folders are scheduled file by file (at most 5,000 entries in all). Another program may remove the entries before the restart; the list then shows them as not removed.
- **Several UAC prompts.** All HKLM keys share one prompt, and so do all HKLM values. Tracing and restart deletion ask once each. Each service, task, firewall rule and Program Files folder asks once.
- **Firewall rule undo** recreates the name, direction, action, program, protocol and local ports. Other properties (profiles, remote addresses, interface types) are not restored.
- **Service undo** recreates the binary path, start type and display name. The account, dependencies and recovery options are not restored.
- **Program Files folder undo** is "Show in Recycle Bin", because restoring it needs administrator rights.
- **Store apps** are not force-removed. Use Settings for them.
- **Matching is heuristic.** Medium and Low items are never preselected, and protected items can never be selected.
- **Not tested on real services, keys or processes.** Tests use an in-memory registry, fake elevated runners, fake processes and synthetic trace events. Demo mode uses a fake registry, services, tasks, processes, installer and trace log.