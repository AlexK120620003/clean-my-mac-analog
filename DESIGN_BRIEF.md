# CleanAnalog: design brief

A personal macOS maintenance app (working name **CleanAnalog**) that covers the feature set of a commercial Mac cleaner: junk cleanup, disk space visualization, app uninstaller, startup items, system monitor, maintenance tasks, privacy and security checks. Free, for one user, no accounts, no upsells.

## 1. Output we need from design

- A design system: color tokens (light and dark), typography scale, spacing, radii, elevation, icon usage. Name tokens semantically (`background.primary`, `surface.card`, `text.secondary`, `accent`, `risk.safe`, `risk.review`, `risk.caution`) so they map 1:1 to SwiftUI color assets and `Font` styles.
- Reusable components (list in section 4), each with its states (default, hover, pressed, disabled, selected, focused).
- Every screen in section 5, in both light and dark mode, with realistic mock data (sample data in section 6).
- Key states per screen: empty, scanning (progress), results, confirmation, done, permission missing, error.
- **Implementation target: native SwiftUI on macOS 14+.** The designs are the visual spec; developers rebuild them in SwiftUI. So please stay close to what SwiftUI does natively: `NavigationSplitView` sidebar, `Table`, `List`, `Toggle`, `Picker`, sheets, popovers, `.regularMaterial` backgrounds, Swift Charts style graphs. Custom visuals are welcome where they matter (Space Map, Monitor, Overview hero), keep the rest system-like.
- Icons: use **SF Symbols** and write the symbol name next to each icon in the spec (e.g. `trash`, `externaldrive`, `cpu`, `memorychip`, `bolt.horizontal`), app icon can be custom.
- Please annotate key measurements (paddings, row heights, corner radii) on at least one screen per layout pattern.

## 2. Platform and layout

- macOS desktop app. Default window 1200 x 780, minimum 960 x 640. Resizable.
- Layout: left sidebar navigation (collapsible), main content area, optional right detail panel.
- Native feel: system font (SF Pro), translucent sidebar (system material), macOS-style traffic lights area at top left, 13px base text, comfortable density. Respect system light/dark mode and accent color.
- Plus a menu bar popover (about 360 x 480), implemented as a SwiftUI `MenuBarExtra` window.

## 3. Product tone and principles

- **Calm and trustworthy, not alarmist.** No red "your Mac is in danger" banners, no fake urgency. This is a tool for an engineer.
- **Review before delete.** Nothing is removed without the user seeing what, how much, and why.
- **Every item explains itself.** Each result row has a short reason ("Build cache, Xcode regenerates it") and a risk level.
- **Risk levels** are a core visual element: `Safe` (pre-selected), `Review` (not pre-selected), `Caution` (not pre-selected, warning text). Use color plus icon plus label, never color alone.
- **Reversible by default.** Show where things go ("Moved to Trash" vs "Deleted permanently") and offer Undo / Reveal in Trash where possible.
- **Honest numbers.** Sizes on APFS are estimates: show "about 12.4 GB" for estimates and the measured result after cleanup.
- Visual character: clean, spacious, soft surfaces, one accent color, subtle motion (progress, number count-up). Data visualization is a hero element on the Space Map and Monitor screens.

## 4. Shared components

1. **Sidebar** with sections: Overview; Cleanup (System Junk, Large & Old Files, Duplicates, Downloads & Installers, Cloud); Space Map; Applications (Uninstaller, Updates, Leftovers); Performance (Startup Items, Maintenance, Monitor); Protection (Privacy, Security); History; Settings. Each item can show a badge with size found (e.g. "8.2 GB").
2. **Module header**: title, one-line description, primary action (Scan / Rescan), last scanned time.
3. **Scan progress**: animated indicator, current path in monospace (truncated in the middle), counters (items found, size found), Cancel.
4. **Results review layout**: left column with categories (checkbox, name, size, risk badge), right column with item table for the selected category (checkbox, icon, name, path, size, last used, risk badge, reason, "Reveal in Finder" on hover). Sticky footer: "Selected 1,284 items, about 9.6 GB" + primary button "Clean" / "Move to Trash".
5. **Risk badge**: Safe / Review / Caution.
6. **Confirmation dialog**: summary of what will happen (count, size, destination Trash vs permanent), list of categories, checkbox "Don't ask for Safe items again", Cancel / Confirm. Variant that warns admin password will be requested.
7. **Result summary**: freed space (estimated vs measured), counts succeeded / skipped / failed with expandable details, buttons Undo (if Trash), View in History.
8. **Toast** with Undo.
9. **Permission callout**: inline banner when Full Disk Access is missing, explaining which items are hidden and a button "Open System Settings".
10. **Empty state** ("Nothing to clean here") and **error state**.
11. **Stat tile** and **sparkline** for monitor metrics.
12. **Search and filter bar** (text search, size filter, date filter, type filter).
13. **Detail drawer** (right panel) for an app or startup item.
14. **Toggle row** (for startup items and settings).

## 5. Screens

### 5.1 Onboarding and permissions
Shown on first launch. Steps: Welcome (what the app does, "nothing is deleted without your review") > Full Disk Access (why it is needed, which features need it, button "Open System Settings", live status that turns green when granted, illustrated steps) > Admin actions explained (some tasks ask for your password via the standard macOS prompt) > Done.

### 5.2 Overview / Smart Scan
Hero: disk usage bar for the startup volume segmented by category (Apps, Documents, System, Developer, Junk found, Purgeable, Free) with total and free space. Big primary button "Smart Scan". After scan: result cards per area (Junk: 9.6 GB, Large files: 23 items, Startup items: 3 new, Updates: 4, Maintenance: 1 recommended), each with "Review" link, plus a combined "Run safe actions" button. Side strip with live health mini-stats (CPU, memory pressure, battery, disk free).

### 5.3 System Junk
Uses the results review layout. Categories: User Caches, System Caches (admin), Logs, Temporary Files, Xcode, Developer Caches (npm, pnpm, Homebrew, pip, Cargo, Docker), Old Project Builds (node_modules, target, dist), iOS Backups (each backup as a row with device name and date), AI Models & Caches, Mail Attachments, Trash Bins, Broken Preferences.

### 5.4 Space Map
Hero visualization of disk usage: zoomable treemap or sunburst (designer's choice, ideally a toggle). Breadcrumb path at top, click to drill in, back button. Right panel: list of children of the current folder sorted by size with bars. Hover shows name, size, item count. Selection basket: user can add items to a basket and remove them together (to Trash). Show "No access" folders as hatched blocks. Scanning state shows the map filling in progressively.

### 5.5 Large & Old Files
Filter bar: minimum size (50 MB, 100 MB, 500 MB, 1 GB), last opened (any, 3 months, 6 months, 1 year+), kind (video, archive, disk image, document, other). Table grouped by kind or folder, with quick-look preview on space bar. Footer "Move to Trash".

### 5.6 Duplicates and Similar Photos
Groups list: each group shows file name, count, wasted size. Expanding a group shows copies with path, date, and thumbnail for images. Auto-select rules dropdown: keep newest, keep oldest, keep in a chosen folder. Separate tab "Similar Photos" with side-by-side image comparison and "keep best" suggestion. Note banner explaining Photos library is managed by Photos.

### 5.7 Downloads & Installers
Two tabs: Downloads (files with source website, date, size) and Installers (.dmg, .pkg, .zip with "app already installed" hint).

### 5.8 Applications: Uninstaller
Grid or list of apps with icon, name, version, size (app + data), last used, source badge (App Store, Homebrew, Direct). Sort and filter (unused for 6 months, large, by source). Selecting an app opens the detail drawer: app info, leftovers grouped by location (Preferences, Caches, Application Support, Containers, Launch Agents, Helpers) each with confidence (High / Low), sizes, checkboxes. Actions: "Uninstall" (app + selected leftovers), "Reset" (keep app, remove data). Homebrew apps show "Uninstall with Homebrew (recommended)". Apple system apps are visible but locked.

### 5.9 Applications: Updates
List of apps with installed version vs available version, source (Sparkle, Homebrew, App Store), release notes preview. Actions: "Open app to update", "Update with Homebrew", "Open in App Store". macOS update status line at top (read only).

### 5.10 Applications: Leftovers
Data from apps that are no longer installed. Rows grouped by guessed app name, confidence level, size, path. Default nothing selected. Warning text explaining false positives.

### 5.11 Startup Items
Sections: Login Items, Background Items (user agents), System Agents & Daemons (admin). Each row: icon, name, developer, signature status (Signed and notarized / Signed / Unsigned), runs at (login, always, on schedule), enabled toggle, "Broken" badge if the target is missing. Detail drawer: label, plist path, executable path, arguments, "Reveal", "Remove". Items we cannot toggle directly show "Manage in System Settings" link.

### 5.12 Monitor
Dashboard grid: CPU (total and per-core chart, last 60 s), Memory (pressure gauge green/yellow/red, breakdown: app, wired, compressed, cached), Disk (free, purgeable), Battery (charge, health %, cycle count, temperature, condition), Network (up/down speed sparkline, current interface). Below: top processes table (name, icon, CPU %, memory, user) with "Quit" and "Force quit" per row.

### 5.13 Maintenance
Cards for each task: Flush DNS cache, Reindex Spotlight, Thin Time Machine local snapshots (shows snapshot list and size), Free up purgeable space, Free up RAM (with honest note: "rarely useful on modern macOS"), Speed up Mail, Reset home folder permissions, Run periodic scripts. Each card: description, when to use it, "Requires admin" badge, last run, Run button. Running a task shows a log output panel.

### 5.14 Privacy
Browsers list (Chrome, Edge, Brave, Arc, Firefox, Safari) each with data types (history, cookies, cache, downloads list, autofill) as checkboxes with counts and sizes, and "Browser must be closed" state with a Quit button. Other sections: Recent items, Saved Wi-Fi networks (list with remove), App Permissions (per permission type: Camera, Microphone, Screen Recording, Full Disk Access, Accessibility; list of apps with "Reset" and "Open Settings").

### 5.15 Security
Top: protection status checklist (System Integrity Protection, Gatekeeper, FileVault, Firewall, XProtect version, automatic updates) each green/amber with explanation. Below: persistence audit table (everything that auto-starts, system extensions, configuration profiles, browser extensions) with signature status, flags for unsigned items, "Check online" action (hash lookup). Clear note: "This is an audit, not an antivirus."

### 5.16 Cloud
Connected cloud folders (iCloud Drive, Google Drive, OneDrive, Dropbox) with local size vs cloud size. Large locally downloaded files with "Remove download (keep in cloud)" action.

### 5.17 History
Timeline of all operations: date, module, items, freed space, destination (Trash / deleted), status. Totals at top (freed this month, all time) with a small bar chart. Row expands to the list of paths. Export log.

### 5.18 Settings
Sections: General (launch at login, menu bar icon, theme), Cleanup (default action Trash vs delete for safe items, large-file threshold, project folders to scan for old builds), Exclusions (list of paths and apps never touched, add/remove), Permissions (status of Full Disk Access, Automation, admin helper, with fix buttons), Schedule (automatic safe cleanup weekly), Advanced (dry-run mode toggle, open log folder).

### 5.19 Menu bar popover
Compact: CPU and memory pressure mini charts, disk free, trash size with "Empty", battery, network speed, "Smart Scan" button, "Open CleanAnalog". Alerts list (e.g. "Low disk space", "New startup item added").

## 6. Sample data for mocks

- Startup disk "Macintosh HD", 494 GB total, 391 GB used, 103 GB free, 14 GB purgeable.
- Junk found: User Caches 3.1 GB (214 items), Xcode DerivedData 4.8 GB, npm cache 1.2 GB, Homebrew cache 860 MB, Logs 240 MB, iOS backup "Alex's iPhone" 2026-08-14 38.6 GB (Review), Trash 2.3 GB.
- Large files: `Screen Recording 2026-03-11.mov` 4.2 GB, `ubuntu-24.04-desktop-arm64.iso` 3.1 GB, `Power BI export.pbix` 890 MB, `Diploma_draft_final_v7.docx` 54 MB.
- Apps: Visual Studio Code 1.106 (Homebrew, 612 MB, used today), Docker 4.50 (Direct, 2.1 GB + 18 GB data), Figma 125.10 (Direct, 410 MB), Telegram 12.1 (App Store, 180 MB), Parallels Desktop 26 (Direct, 1.2 GB + 64 GB VM).
- Startup items: Docker helper (Signed and notarized, enabled), Google Updater (Signed, enabled), `com.example.updater` (Unsigned, Broken).
- Monitor: CPU 18%, memory pressure Normal (12.4 of 16 GB used), battery 87% health, 412 cycles.

## 7. Out of scope for design

Login, accounts, pricing, upgrade screens, ads, onboarding tours beyond 5.1.
