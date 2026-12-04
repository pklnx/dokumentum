# Backup export and import

The archive export and import; the folder format itself is in [archive-format.md](./archive-format.md).
The other topics: [index.md](./index.md).

## Backup export

pklnx/dokumentum-legacy#17, part 1 (pklnx/dokumentum-legacy#269; plan of pklnx/dokumentum-legacy#17, Revision 2, sections 1–3; maintainer decisions of 2026-11-16: an own format 1.0 without
a compatibility claim, trashed documents in `trash/`, folder names by date and title). The format is
[archive-format.md](./archive-format.md); the export in the app, the Mac's read-write entitlement and the strings are
part 2 (pklnx/dokumentum-legacy#270, below); the import is "Backup import" below (pklnx/dokumentum-legacy#268), the dedupe by `id` #32.

- **Kit** (`Archive/ArchiveFolder*.swift`, Foundation only, so it is tested on Linux too): the `Codable` records
  (`ArchiveManifest`, `ArchiveDocumentRecord`, `ArchiveTagRecord`, `ArchiveMetadataRecord`, `ArchiveSavedViewRecord`;
  each writes every key, an absent optional as `null`), `ArchiveFormat` (file names, the encoder and decoder, the top-level
  folder name, `propertiesNotInJSON`, the README), `ArchiveDate` (ISO 8601 UTC with milliseconds, rounded down,
  with its own proleptic Gregorian arithmetic, so no calendar or era is involved), `ArchiveFolderNames` and the reader
  `ArchiveFolder.read(at:)`, which follows chains with the repair's `MetadataChains`.
- **Core** (`Archive/ArchiveExporter.swift`): `ArchiveExporter.export(from:into:progress:)`, `@concurrent`, reads only
  and never saves. **Memory (N1):** a first read in a fresh context takes the documents' `instanceID`s in keeper order
  (`DocumentCopies.picks`, one per `instanceID`: the pick, pklnx/dokumentum-legacy#339) and the repair's assignment of unlinked files and texts
  (`RepairPlanner.relinkBlobs` over the documents and the unlinked records, per kind); then each document is fetched by
  `instanceID` in a **fresh `ModelContext`** (`autosaveEnabled = false`) with its file and text and written, inside one
  `autoreleasepool` with nothing awaited, so one PDF is in memory at a time. **Deletes during the export (N2):** a
  document gone when its turn comes is skipped and counted (`gone`). **Metadata after the documents (N3)**, tombstones
  included. Cancellation is checked between documents and before the rename; progress is documents handled of all.
- **Writing (N11):** `<name>.partial` is created with `createDirectory(withIntermediateDirectories: false)`, so an
  existing one (a killed export's) is never reused: the next free ` 2`, ` 3` is taken. `manifest.json` comes last; then
  the folder is renamed with `renamex_np(…, RENAME_EXCL)`, so an existing folder of the final name, also an empty one,
  is never replaced, and the next ` 2`, ` 3` is tried; a volume that answers `ENOTSUP` (SMB, exFAT can) gets a check of
  the name and `moveItem`, which fails on an existing target too. Every write, the folders included, goes through
  `NSFileCoordinator` (iCloud Drive), as the import's reads do; the rename is a coordinated move (`.forMoving`,
  `item(at:didMoveTo:)`). **On an error or a cancellation the export removes only the folder it created** (coordinated,
  `.forDeleting`), and a failure to remove it is logged. A killed process leaves `….partial`, which the README and the
  format call incomplete.
- **No free-space check** (it would need the disk-space reason in the privacy manifest) and no file-timestamp read; the
  model's `createdAt` and `modifiedAt` keep `check-privacy-manifest.py` quiet. The log (category `archive`) holds counts
  and error codes; the folder's path is `.private`.
- **Seams** (`ArchiveExporter.Hooks`): `write` replaces each file write (a test fails one), `beforeDocument` runs before
  each document's read (a test deletes it there), `exclusiveRenameUnsupported` takes the `ENOTSUP` path.
- **Memory, measured** (`ArchiveExportMeasurement`, Core, off unless `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT` names
  `build:<documents>x<bytes>` or `measure:<documents>x<bytes>`, with `DOKUMENTUM_MEASURE_ARCHIVE_DIR`): one process
  writes a store on disk whose PDFs are random gray pixels (external storage), a fresh one exports it. Peak = lifetime
  maximum `phys_footprint` (`proc_pid_rusage`) minus `phys_footprint` before the store opened; the build machine, debug
  `swift test`, 2026-11-16: **20 documents × 5 MB: 7.4 MB; 40 documents × 2.5 MB: 5.0 MB** (95.5 MB of PDFs written each
  time). The peak follows one PDF, not the count. The plan's 200 × 5 MB was scaled to these two (coordinator decision:
  test data stays within 200 MB per run, store and export together). `DOKUMENTUM_MEASURE_ARCHIVE_EXPORT=sample` writes
  a small synthetic export into the directory, for a look in the Finder.
- **Tests:** Kit `ArchiveFolderNamesTests` (a slash, a colon, the reserved characters, control characters, a leading dot,
  trailing dots and spaces, a cut before a space, 200 emoji and family emoji at 255 bytes, the decomposed bound, an
  empty title, equal titles, titles differing in case or normalization with a shared hex prefix, a date near midnight in
  four time zones, the top-level name) and `ArchiveFolderTests` (dates rounded down with 0.5 ms and more, before 1970,
  read back, signed years, refused forms; the encoder's nulls and sorted keys; the reader's refusals, a later minor
  version, unresolved references, chains). Core `ArchiveExporterTests` reads every file with `JSONSerialization` alone
  and compares each field with the model property (B4): every field seeded at its default and at a distinct value,
  completeness against `Schema(DokumentumMigrationPlan.current.models)` with `propertiesNotInJSON`, copies sharing an
  `instanceID` for every entity, records sharing only an `id`, tombstones and chains, unlinked and younger-copy files and
  texts, the repair's assignment written once, the trash (also past 30 days), serial numbers as stored, "readable without
  the app" (PDFKit, UTF-8, names, `pdfSHA256`) and a PDF in external storage on a store on disk.
  `ArchiveExporterWritingTests`: a cancellation from the progress callback and an error through the `write` seam (in a
  document, the metadata, the manifest) leave nothing but the user's own folders; an existing final name, an existing
  empty folder (also on the `ENOTSUP` path) and an existing `….partial` are never replaced or reused; a document
  deleted during the export; progress.

**In the app** (pklnx/dokumentum-legacy#17, part 2, pklnx/dokumentum-legacy#270; plan §4):
- **The model** (`Features/Export/ArchiveExportModel.swift`): one `ArchiveExportModel` for the app
  (`DokumentumApp.archiveExport`), so one export runs at a time and every window shows it. `start(into:)` returns
  whether it started (`false` while an export runs or the import is busy; a refused start registers no second
  continued task), `isIdle` is true when there is nothing to show. It runs `ArchiveExporter.export` inside the picked
  folder's security-scoped access; its progress arrives through a stream (`.running(progress)`), Cancel cancels the task
  (the exporter removes its folder), and it ends in `.finished(report)`, `.cancelled`, `.stoppedInBackground` (the
  iPhone's expiry) or `.failed(<the system's description>)`.
- **Mac:** File › "Export Archive…" (`ArchiveExportCommands`, after the File menu's import and export group; disabled
  without a library window, while an export runs and while the import is busy) opens a folder panel (`fileImporter` with `.folder`, its button "Export" and a message of
  its own) and then the window's sheet (`ArchiveExportSheet`): the progress with Cancel, then the result with "Show in
  Finder" (`NSWorkspace.activateFileViewerSelecting`) and "Done", or the cancellation or the failure with "Done". Every
  window shows the sheet while the export is not idle (below). The panel sits in the `.background` of the window's last modifier, on a view
  of its own: its message and button reach no other panel (on the window's content, now outside `ImportSupport`, they gave
  the ⌘O files panel the "Export" button; `testExportOpensTheFolderPanelOnMac` caught it), so each panel belongs to a view
  of its own (`ArchiveExportSmokeTests` opens both). Writing into the picked
  folder needs `user-selected.read-write` (see [setup.md](./setup.md), "The project").
  The menu item acts on the key window (pklnx/dokumentum-legacy#353): `ArchiveExportAction` is equal to another only for the same window (it
  keeps the window's `ArchiveExportWindowState` itself and compares it with `===`; an address would be reused once the
  window closes). With an action that was equal to every other, the menu kept the closure it got first, and the next
  export started in the first window that had used it, not in the key one.
- **Two windows: one export for the whole app (pklnx/dokumentum-legacy#293, part 1; pklnx/dokumentum-legacy#280, item 2; maintainer decision of 2026-11-21).** The
  phase is shared by every window, and every window shows it. `ArchiveExportWindow` has a small child view,
  `ArchiveExportPresenter`, in its `.background`: `onChange(of: model.isIdle, initial: true)` sets the window's
  `isShowingSheet` as soon as the model leaves idle, so a window opened meanwhile (⌘N) shows the running export or the
  result at once. The observation sits in the child view so that the library window itself is not re-rendered at every
  progress step. A sheet whose model is idle has nothing to show and closes itself (`.onAppear` and
  `.onChange(of: model.isIdle)` in `ArchiveExportSheet`): the two directions make the sheet a function of the shared
  phase. "Done" in one window sets that window's `isShowingSheet` to `false`, its `onDismiss` calls `dismiss()`, and
  every other window's sheet closes through its `.onChange`. The sheet cannot be closed while the export runs, and
  Cancel is in every window's sheet (the export is the app's), so no window is trapped.
  The window that started the export has `startedHere` (in `ArchiveExportWindowState`, the result of `start`, reset in
  the sheet's `onDismiss`: `ArchiveSheetClosingTests` starts an export from one hosted window, then the next from
  another, and looks at the first one's flag; the UI test of two windows does the same by the File menu, below); every other window shows "An export is already running." in its sheet under the progress line
  (`ArchiveExportSheet.showsRunningNote`, identifier `archiveExport.running`; the view passes `model.isRunning`, so all four
  rows of its table are what the view uses). `startedHere` is read in the window's
  `body`, not only in the sheet's closure: read only there, the sheet kept the value of its first evaluation and both
  windows showed the note (found by the UI test). The File menu item is off while an export runs
  (`ArchiveTransferState.isExportRunning`; the two import items are off while its end is shown too, below); a menu item carries no note, so the note is in the sheet. The command
  shows the sheet instead of opening a panel whenever the model is not idle, an old result included. A folder picked in
  a window whose panel was open before another window started is dropped, not queued, for as long as the model is not
  idle: `ArchiveExportModel.panelAnswered` (the Mac's panels only) starts only when `isIdle`, so it replaces neither a
  running export nor a result that is still shown, and that window shows what the model has (the note while it runs). A
  panel failure is recorded only while idle, too, so it does not replace a result. If the panel answers after "Done" the
  model is idle and the folder starts an export. If the import refuses the start, the model stays idle
  and nothing shows (maintainer decision P4 of pklnx/dokumentum-legacy#293). A picker failure shows its sheet in every window: one export, one
  result. One limit, stated and not changed: the self-closed sheet's `onDismiss` calls `dismiss()` after its
  animation, so a new export that another window had started and ended inside that animation would lose its result
  (only `folderWithoutPicker` in a UI test can do that).
- **A window that already shows something (pklnx/dokumentum-legacy#280, review B1; plan Q3).** The export starts in any window, so its
  sheet can come while another window shows a sheet, an alert or a panel of its own: the import's sheet
  (`ArchiveImportWindow`), the photo cleanup and the notice of `ImportSupport`, `EmptyTrashConfirmation`, the notes
  editor (in the inspector), the matching rule's sheet, a folder panel. Measured in hosted windows: a `.sheet` on a view
  *above* the export's modifier is closed when the export starts in another window, and its `onDismiss` runs (an
  import result shown in one window was cleared for the whole app, a photo cleanup lost); a sheet *below* it, in the
  inspector, an alert, and a folder panel are not closed. So `ArchiveExportWindow` is the last modifier of
  `LibraryRootView`, outside every other presentation of the window, and the export's sheet waits for the others and
  appears when they close; above a folder panel it stacks, because a panel cannot end under a sheet, and it is
  there again afterwards (measured once; no unit test opens a system panel, so no test pins it). `LibraryRootView`
  carries a comment that the order must stay; `ArchiveSheetClosingTests` pins the behaviour of the modifier in that
  place for a sheet, an alert and an inspector's sheet (it composes the window itself), and the Mac UI test
  `testExportInAnotherWindowWaitsBehindTheImportsResult` pins the order in `LibraryRootView` itself (window 1 shows the
  import's result, window 2 starts the export, window 1 keeps `archiveImport.sheet` and shows the export's sheet after
  the import's "Done"; with `ArchiveExportWindow` moved above `ArchiveImportWindow` it fails).
  **The reverse (pklnx/dokumentum-legacy#350): a presentation that arrives while the export's sheet is up.** Measured in hosted windows
  composed like `LibraryRootView`, and in the app: where the arriving presentation sits decides.
  - A sheet *inside* the `.inspector` modifier (`ArchiveImportWindow` sits there) is held by SwiftUI: it does not show
    while the export's sheet is up, and appears after "Done"; the same with the inspector closed and open.
  - An alert is held in the same way (`EmptyTrashConfirmation`, the notice of `ImportSupport`), while the export runs
    and while its result is shown. They need nothing.
  - A sheet *between* the inspector and the export's modifier takes the export sheet's place: a plain sheet, a
    `.sheet(item:)` and the real photo cleanup of `ImportSupport` all do (12 of 12). While the export runs, the
    export sheet's `onDismiss` runs at once and `startedHere` becomes false; when the arriving sheet closes, the
    export's sheet comes back, and a window that started the export then also shows "An export is already running.".
    With the result shown, the arriving sheet replaces it and clears it for the whole app. That a plain sheet "closes
    itself again", as this file said before, was not reproduced.
  The photo cleanup cannot be stopped at the source (the picked photos load asynchronously, and the export can start in
  any window meanwhile), so it is held: `ArchiveExportWindowState.isSheetOnScreen` is set when the export sheet's
  content appears and cleared in `sheetDismissed`, after the dismissal, not at "Done". `ArchiveExportWindow` puts its
  state into the environment (`archiveExportWindow`), and `ImportSupport` (Mac) gives the cleanup's `sheet(item:)` a
  binding whose getter reads the flag live and returns `nil` while it is set. The setter is unchanged: SwiftUI does not
  write `nil` through it for a held cleanup (measured), `controller.cleanup` stays set, and the same cleanup shows after
  "Done" (about 500 ms after the flag changes: SwiftUI reads the binding again). The flag stays false while the export's
  sheet waits behind a cleanup that is shown, so a shown cleanup is never closed by an export. The two other ways in are
  stopped at the source: File › Import Documents… (⌘O) and File › Import Archive… are off while the export is shown,
  that is while it runs or its end is shown (`ArchiveTransferState.isExportShown`, the app's export is not idle; every
  window shows the sheet then, so ⌘O is also off while a window's export sheet waits behind its cleanup or import
  sheet). Under the export's sheet ⌘O's panel was lost and left the window's files panel stuck, and an archive import
  started unseen. Off, not queued (maintainer decision, 2026-11-22, question 1 of pklnx/dokumentum-legacy#350): a queued panel would open later
  without the user asking. Empty Trash… stays on: its confirmation is held and appears after "Done" (maintainer decision, 2026-11-22,
  question 2 of pklnx/dokumentum-legacy#350). Tests:
  `ArchiveSheetClosingTests.aPhotoCleanupThatArrivesUnderTheExportsSheetWaitsForIt` (running and result shown) and
  `aShownPhotoCleanupStaysWhenAnotherWindowStartsAnExport` (hosted, with the real `ImportSupport`), and the Mac UI test
  `ArchiveExportSmokeTests.testImportItemsAreOffWhileTheExportsSheetIsUp`. Not covered: the Debug-only Run Search
  Benchmark sheet (`SearchBenchmarkPresenter`, inside the export's modifier) and the Add Sample Documents
  confirmation dialog, which can be reached from the Debug menu under the export's sheet (the dialog was not
  measured); Sync Lab… opens a window, not a sheet. The iPhone has no export sheet; nothing changes.
  **Any sheet of the window (pklnx/dokumentum-legacy#368).** A files or folder panel asked for while the window shows any sheet or alert is
  lost the same way, and the window's panel stays stuck: no panel after the sheet closes, and "+" › Files… in that
  window opens none either; a new window (⌘N) is not affected. Measured in a Mac UI test (plan of pklnx/dokumentum-legacy#368) with ⌘O under
  the photo cleanup, the archive import's sheet in each state (the check, the summary,
  the progress, the result), the matching rule's sheet, the notes editor, the Empty Trash… confirmation (an alert that
  macOS shows as a sheet) and the Debug-only Run Search Benchmark sheet; File › Import Archive… and Export Archive…
  lost their folder panels under the cleanup in the same way. The window's sheets and alerts, for the list: the photo
  cleanup and the import notice (`ImportSupport`), the archive import's sheet (`ArchiveImportWindow`), the export's
  sheet (`ArchiveExportWindow`), the matching rule (`SidebarView`), the notes editor (`DocumentInfoView`), Run Search
  Benchmark (Debug), the alerts (Empty Trash…, the saved views' alerts, Save View, the info panel's new name, Add
  Sample Documents in Debug) and the files and folder panels themselves. The Photos picker of "+" › Photos… was not
  measured; if macOS shows it as a sheet of the window, it counts like the others. Sync Lab… opens a window, and the
  sync footer's detail is a popover. So the rule of pklnx/dokumentum-legacy#350 is extended, at the source and not queued (the maintainer's
  decisions of 2026-11-22 on pklnx/dokumentum-legacy#368): File › Import Documents… (⌘O), Import Archive… and Export Archive… are off while
  the window shows any sheet, alert or panel of its own, the files and folder panels included, and on again when it
  closes. `WindowSheetTracking` (`Platform/WindowSheetTracking.swift`, applied in `LibraryRootView`) puts a view with
  no size into the window's background that counts the window's `willBeginSheet` and `didEndSheet` notifications
  (SwiftUI's sheets and alerts post them too) and publishes `windowShowsSheet` as a focused value; the three items
  read it, and the menu reads the focused window's value while one of its sheets is key. It counts rather than reading
  `attachedSheet` in the handlers, where it is still `nil`; a sheet on a sheet belongs to the sheet's window and counts
  once; a held inspector sheet or alert that is withdrawn posts nothing, and an inner sheet that takes an outer one's
  place posts the end, then the begin (measured in the plan review of pklnx/dokumentum-legacy#368). The count starts from `attachedSheet`
  when the view joins a window and starts again from the new window's when it moves. `isExportShown` stays: it covers
  the moment before a window's export sheet is on screen. Empty Trash… and the cleanup's gate of pklnx/dokumentum-legacy#350 are unchanged.
  Tests: `WindowSheetTrackingTests` (hosted: a sheet, an alert, a sheet on a sheet, a held inspector sheet and a held
  alert withdrawn, an inner sheet that takes the outer's place, a sheet up before the view joins, a view that moves to
  another window) and the Mac UI test `MenuCommandsSmokeTests.testPanelItemsAreOffWhileTheWindowShowsASheet` (the
  photo cleanup, the archive import's result and the Empty Trash… confirmation: ⌘O under each, the three items off,
  then on after it closes, and ⌘O opens the files panel; a fourth row, the files panel itself: the three items off
  while it is up, on after Esc, pklnx/dokumentum-legacy#383). Not covered: dropping files onto a window that shows a sheet
  (no panel is involved), and a photo cleanup that arrives while the files panel is open (not measured).
- **iPhone:** one scene (no iPad, no `UIApplicationSupportsMultipleScenes`), so the two-window behavior of pklnx/dokumentum-legacy#280 does
  not apply. The settings' last section, "Backup" (`ArchiveExportSettingsSection`): "Export Archive" opens the folder
  picker (iCloud Drive or On My iPhone), then the progress with Cancel and the result in the section, its lists in
  sections of their own, and a row on what the export does. The Mac's Settings window has no such section.
- **The result** keeps "Without PDF" (each with its reason: not downloaded to this device yet, or no PDF stored) and
  "Without text" apart (re-review note 1), each document by its folder in the archive (`documents/…`, `trash/…`).
- **Continued processing on the iPhone** (`Platform/ArchiveExportBackground.swift`, re-review N-R6): each export
  registers its own `continued.<UUID>` (the Info.plist's `continued.*` covers it; the plist and its pin are unchanged)
  through the app's `SystemBackgroundTasks`, whose process-wide set registers an identifier once, and submits it only
  when the registration succeeded, with `.fail`. Started, it shows "Exporting archive" and the documents done of all.
  Its expiry cancels the export, and the task completes once the export has ended, so the partial folder is removed
  first. Refused, the export runs in the foreground only.
  **Fast export, late launch (pklnx/dokumentum-legacy#280, item 1):** the registered handler keeps its request's own terminal outcome and
  final progress (two integers), even after the result was dismissed or another export started. A launch after success
  reports that final count once (when the total is positive), then completes with success; a failure, cancellation or
  expiry completes without success. A refused request's launch also completes without success, even if the foreground
  export succeeded. A launch can precede submission's return; pending submissions are launchable, and a returning
  submission changes only its own record. Only the current request's attached handle can expire the export. Expiration
  captures the owner, request and handle weakly; end clears the live handle and cancellation closure before completion.
  Registered handlers retain no report, folder URL or export closure after end.
  The late terminal branch logs exactly `Continued export late launch: <identifier> success=<true|false>` at notice
  level (identifier and Boolean public). The real task remains the maintainer's #41 check: export a small archive on a
  signed iPhone build; Console shows `Continued export late launch:` for that export's `continued.…` identifier with
  `success=true`, the backup opens, and no failure notice appears. Without the line, record "not reproduced"; absence
  of a failure notice alone does not distinguish the fix from the old code. Cancel/failure before launch are pinned by
  the tests, not a timed device gesture. No new user-facing strings.
- **Failure line** (`ArchiveExportText.failureDescription`): the system's description of the error. A folder that
  does not exist makes the exporter fail on its own `<name>.partial` directly in it; that error is shown for the
  chosen folder instead (the system's wording and language, pklnx/dokumentum-legacy#280). The folder is recognised by comparing path
  components, so a folder URL with or without a trailing slash matches, and `/tmp/Export2` is not `/tmp/Export`.
  Every other error keeps its own description. The
  end lines (result, cancellation, failure) are one element each with an explicit label, their sentences joined with
  a space for VoiceOver.
- **Texts** (`ArchiveExportText`): the strings in the catalog with German; the README, the top-level folder name and
  the `Untitled` fallback stay English on every device (as every name and key of the format). All of them go to the
  maintainer's string check with screenshots.
- **UI tests:** `-UITestArchiveExport <mode>` (Debug, in-memory stores, `UITestArchiveExport`) exports into
  `<tmp>/DokumentumUITestExport` of the app without the system's picker: `folder` (the real export; with the samples the
  medical invoice first loses its text record and the scanned receipt moves to the Trash), `missing` (the real export into
  a folder that does not exist, which fails), `hold` (2 of 9 until Cancel). `ArchiveExportSmokeTests` (Mac and iPhone):
  the result with both lists, an empty archive's result without lists, the progress and Cancel, the failure, and on the
  Mac the folder panel with its button and message and the import's ⌘O panel after it; contrast measured on the Mac (its
  sheet is not audited: an audit of a sheet covers the window it dims), the audit on the iPhone. Screenshots `export-*`.
  On the Mac `testSecondWindowShowsTheExportAndDoneClosesBoth` (pklnx/dokumentum-legacy#280): the first window starts the export with `hold`,
  `⌘N` opens a second window, which is in front; both windows show the sheet and the progress (two of each), the note
  exists once, not in the window that started the export, and its contrast is measured, File › Export Archive… is off,
  Cancel shows the cancellation in both, and "Done" in one window closes both sheets. Screenshot
  `export-7-second-window` of the window with the note, for the string check. The test raises no window by a click on a
  place that depends on where macOS put it: the new window is in front, and `testExportInAnotherWindowWaitsBehind…`
  clicks a place of the first window's title bar that the second window's frame does not cover. The same test then starts
  the next export from the File menu of the key window (pklnx/dokumentum-legacy#353): in round 2 from the second window, whose note is not
  there but in the first, and in round 3 from the first window, raised, whose note is in the second. It fails with
  `ArchiveExportAction.==` always `true` (round 2) and without the reset of `startedHere` (round 2). Cancel and Done of
  these rounds are clicked app-wide: a window can come to the front when its sheet appears, so the other window can
  lie over the key window's button. `testImportShortcutAndImportArchiveActOnTheKeyWindow` (pklnx/dokumentum-legacy#353): after ⌘N, ⌘O opens
  the files panel in the second window and not in the first, and File › Import Archive… shows its sheet in the key
  window, also the next time, from the other window after "Done".
  `⌘N` and `hold` need no panel and no file access, so no dialog appears (the spike of pklnx/dokumentum-legacy#280: two windows with two sheets in every run).
- **Tests:** app host `ArchiveExportModelTests` (progress and result, Cancel, a failure, a failure in a missing
  folder that names the chosen folder and not the exporter's `….partial` (pklnx/dokumentum-legacy#280), the live export read back by
  `ArchiveFolder.read`, the result texts in English and German, the sentence for an export that iOS stopped, and
  the continued processing with the fake scheduler of `BackgroundProcessingTests`: its own identifier registered
  before its submission, progress, the expiry, `.fail`, a new identifier per export).
  Late-launch coverage (pklnx/dokumentum-legacy#280, L1–L7) uses a test-local scheduler that forwards registration/submission to the strict
  fake and retains each accepted launch handler to deliver a recording handle: one trace proves final-report-before-
  completion, including dismissal and empty/no-progress exports; failure and cancellation stay unsuccessful; two
  exports retain their own opposite outcomes and progress; expiry waits through a held cleanup and remains unsuccessful
  even if the exporter returns success; stale expiration cannot cancel the next export; refused registration never
  submits and refused submission cannot turn foreground success into a late success; held submission returns cannot
  revive an ended export or clear the next request. Counter-proofs restore the old false completion, clear the saved
  outcome/progress, reverse report/completion, report a zero total, return true on failure, attach an old launch to the
  current request or use its progress/expiry, reuse one outcome, complete during expiry, omit the expiry/identity
  guards, ignore refusals, require accepted before launch, clear current on an old submission error, or reset the
  outcome on submission return.
  One export for the whole app (pklnx/dokumentum-legacy#280): a second start returns `false` and leaves the first export its folder, the import's refusal returns
  `false`, a stale "Done" does not clear a running export, `isIdle` through every phase and under observation, a
  refused start asks for no second continued task, the trailing slash in the chosen folder and the folders that are
  not it, also in the live export.
  App host `ArchiveSheetClosingTests` (macOS; hosted in a window): the export's and the import's sheet call `close`
  when the model is idle at the start, and when another window dismisses the shown result or summary. The dismissal
  tests wait for the hosted view's own `.onAppear` before `dismiss()`, so the two modifiers are told apart: removing
  `.onChange` fails both dismissal tests, and an `.onAppear` that closes unconditionally fails both ("closed while it
  showed the summary/result"); removing `.onAppear` fails the idle tests. Two `NSWindow`s hosting
  `ArchiveExportWindow` both have an `attachedSheet` while the model runs and none after "Done" (pklnx/dokumentum-legacy#280; removing
  `ArchiveExportPresenter` fails it), a four-row table pins when the note shows, and an export that another window
  starts closes no sheet, alert or inspector sheet that a window shows (`anotherWindowsExportWaitsBehind…`: the
  window's sheet stays and its `onDismiss` does not run, the export appears after it closes; the sheet's row fails with
  `ArchiveExportWindow` below the other sheet; no row for the folder panel, which a unit test must not open, and
  `testExportOpensTheFolderPanelOnMac` covers it), and a window that started an export carries the note for the next
  one that another window starts (`aWindowThatStartedAnExport…`: it fails without the reset in the sheet's `onDismiss`),
  and the menu actions of two windows are not equal, of one window they are (`theMenuActionsOfTwoWindowsAreNotEqual…`;
  it pins the contract, the UI tests pin the menu), and each action keeps its window's object alive
  (`aMenuActionKeepsItsWindowObject`). `ArchiveExportModelTests` also has `panelAnswered` (macOS): while running or
  with a shown result a folder and a failure change nothing. The real sheets in two windows
  of the running app are in `ArchiveExportSmokeTests` (above); the earlier pklnx/dokumentum-legacy#293 attempt, where a File menu command in
  the second window showed no second sheet, does not apply: the presenter needs no command there.

## Backup import

pklnx/dokumentum-legacy#268, part 1 (pklnx/dokumentum-legacy#282; plan of pklnx/dokumentum-legacy#268, Revision 3; maintainer decisions of 2026-11-16: P1 a present document is never
overwritten, P2 the existing record of the same name is used, P3 damaged documents are listed and the rest imported,
P4 an equal `contentHash` under another `instanceID` is imported, P5 trashed documents are imported and purged by the
normal rule, P8 the gate). What an import does to each record is normative in
[archive-format.md](./archive-format.md), "Importing a folder"; this section is how it is built. The app's side (the
menu command, the folder panel, the sheet, the strings, the gate's use) is part 2.

- **Kit** (`Archive/ArchiveImportPlan.swift`, Foundation only, tested on Linux too): `ArchiveImportPlan`, pure decisions
  over snapshots. `metadata(kind:archive:chainEnd:store:)` gives each archive tag, correspondent or type `present`,
  `used(<store record>)`, `joined(<a tag this run inserts>)` or `insert(parent:)`, by the repair's same-name rule
  (`MetadataName.normalized`, tags top down under the record their parent ended at, the keeper-order first of several,
  tombstones on neither side matched, a mapped chain's tombstone not inserted; a tag whose parent is a mapped tombstone,
  also one in a parent cycle of a corrupt archive, goes under the record the chain ended at and is matched there by name
  like any other, whichever of the two is older, pklnx/dokumentum-legacy#289); `unit(for:store:)` decides a document with its file and text by
  the document's `instanceID` and then its `id` (pklnx/dokumentum-legacy#381: `StoreDocuments.ids`, an `id` with whether every entry of it is
  in the Trash here, gives `anotherCopy` or `anotherCopyInTrash`, listed with `present` and `presentInTrash` and
  counted in `anotherCopies`); `groups(_:)` is the import order as groups of one `id`, each at its oldest member, with
  `isFirst` set on the plain order (`order(_:)` is the groups one after another); `filter(_:mapped:)` rewrites a saved view's filter only
  where a chip names a mapped record (`SavedViewCriteria.init(reading:tokens:)`, so a filter over a cap is not dropped).
  `ArchiveIntegrity`: the refusal by the folder's kind (`read(at:)`: a folder without a manifest is "not an archive",
  not "incomplete"), a document's damage (`damage(of:)`, and the size and SHA-256 the store layer read), the manifest's
  counts and duplicate `instanceID`s. `ArchiveImportSummary` is what the user confirms.
- **Core** (`Archive/ArchiveImporter.swift`): `check(_:progress:)` reads only (the folder through one coordinated
  read, the PDF of each document that would be inserted once, the store) and returns the folder with its summary; `run(_:progress:)` writes and returns an
  `ArchiveImportReport`, never throwing: `end` is `.finished`, `.cancelled`, `.failed(code:)` or `.noRoom` (a group's
  save had no room on the device, #61; [data-model.md](./data-model.md), "Room before a save"), and whatever it says,
  what was saved stays. The run decides everything again in the same synchronous step as each save, because sync can
  change the store after the summary. `unit(for:isFirst:in:claimed:)` reads the documents with the archive's
  `instanceID` or its `id` in one fetch, no blobs (by `instanceID` first, so a store row with the archive's
  `instanceID` under another `id` is present), and takes the trash state from the picks (`DocumentCopies`). **A group
  of one `id`** (pklnx/dokumentum-legacy#381) is one synchronous step (`decide`, used by the check and the run alike): decide every member,
  read the files of each member to insert (coordinated reads; a damaged member drops out), decide those again in the
  same context (a fetch reads the store, so a row of the `id` that another save committed during the reads is seen),
  build, save. A member is inserted only if it is `.insert` at both decisions: one that was not at the first keeps its
  first unit, because its files were never read. At the second decision a member also sees the file and text records
  of the earlier members to insert (`Claimed`), so the second of two members with one file or text `instanceID` is a
  conflict, as it is when the first was saved before it. **Residual:** a row of the `id` that commits after the second
  decision and before the save gives two rows of one `id`, as before pklnx/dokumentum-legacy#381; the window of every synchronous
  decide-then-save (`RepairRun`, `ProcessingQueue`). The dedupe reduces such rows: a local store runs it since pklnx/dokumentum-legacy#384
  and deletes at once; a CloudKit store waits for 3e, and until then they stay.
- **Saves, in order (not atomic, resumable by repetition):** all tags to insert with their parents, one save; the
  correspondents, one save; the document types, one save; one save per group of one `id` that inserts anything (each
  document with its file, text and a thumbnail rendered from the PDF; a group of one in an archive without copies),
  oldest first, each in a fresh `ModelContext` inside one `autoreleasepool` with nothing awaited; the saved views, one
  save. A kill leaves whole groups only; importing the folder again finds them
  present or matches them again by name (the mapping is computed from the store each time and kept nowhere). No
  rollback: it would be a delete. Residual: if the user renames or deletes a used record between two imports of one
  folder, the second inserts the archive's record (an unused tag of the old name); documents stay as they are.
- **A used record is never written over (T6).** Measured (`ArchiveImportLinkMeasurement`, pinned): a save that links
  a new document to a tag, correspondent or type already in the store lists that record in `changedModelsArray` and
  runs an `UPDATE` on its table (the row's version, for the inverse relationship), and so does a new tag for its
  existing parent. A context that saves over a row changed since it read it writes back the whole row
  (`RowStates.swift`, pklnx/dokumentum-legacy#56). So `saveChecked` reads every existing metadata row the step linked again in another
  context right before each save (`RowState`, by row key; every captured row, not only those in
  `changedModelsArray`, so the guard does not rest on the measurement) and compares every field with what the step
  read; on a difference, or when the row is gone, it discards the step's work and does it again in a fresh context
  (`redone` in the report; after five attempts the import ends `.failed` and can be repeated). A used record that was
  deleted by a document's turn, or between the document's read and its save, drops that reference, counted
  (`droppedReferences`); one that became a tombstone is still linked (the repair re-points it). **Residual:** the
  re-read is not atomic with the save. `run` is off the main actor, so a main-actor or mirroring save can commit
  between `rowStates` and `context.save()`, and the stale row is then written back whole. It is the window of every
  background writer, the one `RepairRun` and `ProcessingQueue` accept (`RowStates.swift`).
- **Cancellation** is checked before each group of one `id` and before the saved views. The three metadata saves come before
  the first check, so a cancel during that phase still inserts the tags, correspondents and document types (the
  import is resumable; the documents and views follow with the next import). The view counters (`insertedSavedViews`,
  `rewrittenSavedViews`, `unrewrittenSavedViews`) are set after the views' save succeeded.
- **Processing:** `processingStateRaw` as stored; a row that is not `done` gets this device's claim
  (`processingDeviceID`, `processingClaimedAt` = now), as `DocumentImporter` writes it, so the queue takes it without
  another device working on it too; a `done` row gets none.
- **Followers need no code:** the search index, Spotlight, the reminders and the repair follow the saves
  (`StoreChangeObserver`). **Device-local state** is keyed by `instanceID`, which the import restores, so it applies to
  an imported record again: the trash purge's sightings (`TrashSightings`, with `deletedAt`), the processing queue's
  failure counters and claim sightings (`ProcessingFailures`, `ClaimSightings`), the reminders' scheduled set and the
  Spotlight state. A trashed document is purged by the normal rule: `max(deletedAt, first seen here)` plus the
  retention and the grace period. The dedupe's sightings (`DedupeSightings`, pklnx/dokumentum-legacy#363) are keyed by the group's `id`: the
  import adds no row to an `id` the store holds, so it never changes a group's fingerprint and never restarts a settle
  (pklnx/dokumentum-legacy#381), outside the named window: on a CloudKit store, a row of the `id` that commits between the second decision and
  the save lands beside the import's insert, and that group's settle starts with the import's row in it, or restarts if
  the dedupe had already seen the group.
- **CloudKit.** The inserts are additive: every record is exported once with its assets, so iCloud use grows by about
  the archive's size. **The gate (P8)** is `ArchiveImportGate.decide(choice:opened:hasCompletedImport:)`: on a CloudKit
  store the import is blocked until a CloudKit import of this store succeeded in this session
  (`RepairScheduler.hasCompletedImport`); a CloudKit choice that opened locally, and a store without an identifier
  (the scheduler then counts no event), stay blocked for the launch; a local store has no gate. The app applies it
  (part 2). Residual: one successful import event does not prove a new device's first download complete, and two
  devices can import one folder before they sync, so copies sharing an `instanceID` can still arise (#32).
- **Files:** the folder is read inside one coordinated read (`NSFileCoordinator`), each `document.pdf` and `text.txt`
  in a coordinated read of its own, so a file in iCloud Drive that is not downloaded yet is downloaded first (it can
  take long; the check reports progress per group). The check reads the PDF of each document that would be inserted once (a present, conflicting or
  duplicate document's is not read), the run once more.
- **Seams** (`ArchiveImporter.Hooks`): `read` replaces a file read, `afterMetadata` runs after the three metadata
  saves, `beforeDocument` before each group's turn, once per member in import order (a row a test writes there is
  seen by the group's decisions), `beforeSave` after a step changed its context and before its check and save, once
  per save. `Step.document(UUID)` names a group's one save by the `instanceID` of its first member in import order,
  whether or not that member is inserted. The progress moves forward by a whole group (`done += group.count`; the
  total is still the number of folders), and `saves` counts one per group that inserted anything. For a group of one
  all of this is as before pklnx/dokumentum-legacy#381. A seam that throws ends the import `.failed` with every earlier save kept: what a kill
  there leaves.
- **Committed-save observation** (pklnx/dokumentum-legacy#54 item 11, part 1): `afterSave(Step, inserted:)` runs after a successful save,
  outside the synchronous decide/build/save step, and is awaited before the next group. It receives only document
  instanceIDs that save actually inserted (empty for metadata and views), never members skipped at either decision.
  Counters are updated before the hook, so a throwing observer keeps the committed group in the failed report.
  The fallback take-over uses it to write its evidence; a failed record write stops before the next group.
  `FallbackArchive.takeOver` exports into an owned temporary folder, rewrites changed picks with content-derived fork
  identities, checks the folder and reads the import gate again before importing. Every end cleans the temporary
  folder and refreshes inspection. The take-over writes into the archive only through the import; its release
  (part 3) deletes rows of the fallback file only.
  The fingerprint, record and extra-copy residuals are in
  [data-model.md](./data-model.md#inspecting-and-taking-over-the-second-fallback).
- **Memory, measured** (`ArchiveImportMeasurement`, Core, off unless `DOKUMENTUM_MEASURE_ARCHIVE_IMPORT` names
  `build:<documents>x<bytes>` or `measure:<documents>x<bytes>`, with `DOKUMENTUM_MEASURE_ARCHIVE_DIR`): one process
  writes an archive whose PDFs are random gray pixels, a fresh one checks it and imports it into a new store on disk.
  Peak = lifetime maximum `phys_footprint` (`proc_pid_rusage`) minus `phys_footprint` before the store opened; the build machine,
  debug `swift test`, 2026-11-16: **10 documents × 4.8 MB: 7.2 MB after the check, 11.6 MB after the import; 20 documents
  × 2.4 MB: 4.8 MB and 9.6 MB** (47.7 MB of PDFs each time). The peak follows one PDF (its bytes, the store's copy and
  the thumbnail's render), not the count. **Groups of one `id` (pklnx/dokumentum-legacy#381)** hold all their members' PDFs and thumbnails
  until their one save, so the import's peak follows the largest group's PDF bytes plus about one PDF's overhead
  (`build:<documents>x<bytes>x<group>` gives every `<group>` consecutive documents one `id`). The build machine, debug
  `swift test`, 2026-11-22, the same archive of **10 documents × 4.8 MB (47.7 MB of PDFs)**: 10 `id`s (as before pklnx/dokumentum-legacy#381) 11.7 MB
  after the import, 10 saves; **5 groups of 2, 16.8 MB, 5 saves**; one `id` (one group of 10), 55.4 MB, 1 save; the
  check 7.4 to 7.5 MB in all three. (The plan review measured 16.6 MB for 5 groups of 2 and 53.7 MB for one group with
  PDFs of 4.6 MB.) The check's peak stays at one PDF: it drops the bytes after the hash. An exported archive holds
  several rows of one `id` only from a sync race (two rows, rarely three) that the dedupe has not reduced yet: a local
  store runs it since pklnx/dokumentum-legacy#384 and deletes at once; a CloudKit store waits for 3e, and until then such pairs stay and are
  exported as they are. A hand-made archive with one very large group could end an iPhone import at that group every
  time; every earlier group stays saved, and the Mac imports it. **No cap:** a cap would need either a list of its own
  (new strings, which the coordinator ruled out for pklnx/dokumentum-legacy#381) or a split of the group, which brings back the half group a
  kill must not leave.
- **Tests:** Kit `ArchiveImportPlanTests` (present, the same name per kind, normalized names, an empty name, a store
  tombstone, the keeper-order first, two archive records of one name, the tag tree: another parent, a matched, a present
  and an inserted parent, cycles and missing parents, a mapped tombstone in a cycle in either order, with the store's
  same-name child and with two such tags of one name, two parents ending at one record; tombstones of mapped and other
  chains; a second plan inserts nothing; the units; another copy of an `id` the store holds, and in the Trash only when
  every entry is (pklnx/dokumentum-legacy#381); the order; a group at its oldest member, and `isFirst` on the plain order in the three-folder
  shape where grouping moves the younger folder of an `instanceID` first; the filters: byte for byte, rewritten, two chips into
  one, newer and unreadable, over a cap; the refusals, a later minor version, counts, duplicates, damage). Core
  `ArchiveImporterTests` (the round trip export → import → export with the repair applying nothing and a second import
  saving nothing; P2 with every field of the used records equal before and after; a second import after P2; a mapped
  chain's tombstone; saved views; the export after a P2 import; records sharing only an `id` with a store row skipped,
  and inserted in one save into a store without the `id` (pklnx/dokumentum-legacy#381); a store row of the archive's `instanceID` under
  another `id`; two members of a group with one file or text `instanceID`; a present document without a file; a foreign file or text as a conflict; present rows never updated; live against tombstone; claims; a file
  record without a PDF; each damage, the hash checked again at the write, wrong counts, the refusals, an unresolved
  reference, 1.7 with unknown keys, a second folder of an `instanceID`), `ArchiveImportGateTests` (the table, and the
  scheduler's flag after import events with and without a store identifier), `ArchiveImporterWritingTests` (on disk: a
  kill after the metadata and after k documents and the second import; tags and parents in one save; the same mapping
  after a kill; a repair run between metadata and documents; an edit of a used record between the importer's read and
  its save, for a document per kind and for the tags; a used record deleted in that window; the check covering every
  captured row; the give-up after five attempts for a document and for the tags; a record that arrives between `check`
  and `run`; a deleted used record and one that became a tombstone; a cancellation, and one after the last document; a
  failed save of the saved views; a cancelled check; an error through the `read` seam; device-local state; external
  storage; the queue finishing the imported rows; pklnx/dokumentum-legacy#381: a kill inside a group, a row of the `id` arriving between check
  and run or during a group's reads, and a member that turns into an insert only at the second decision),
  `DedupeReimportTests` (pklnx/dokumentum-legacy#381: after the dedupe a re-import inserts nothing; an older copy against an edited keeper, a
  newer retitled copy, a trashed keeper, an `id` with one live and one trashed entry, an `id` with a trashed pick and a
  live row under it (pklnx/dokumentum-legacy#391), after a purge of one `instanceID` and of every row, and a member left out of a first
  import) and `ArchiveImportLinkMeasurement` (T6).

**In the app** (pklnx/dokumentum-legacy#268, part 2, pklnx/dokumentum-legacy#283; maintainer decisions of 2026-11-17: an export that is inconsistent in itself is
imported with a warning shown before the user confirms; a saved view whose filter is empty after the import is listed
with the views that may not show what the user expects):
- **The model** (`Features/Import/ArchiveImportModel.swift`): one `ArchiveImportModel` for the app
  (`DokumentumApp.archiveImport`). `start(from:)` runs `ArchiveImporter.check` (reads only) and ends in
  `.ready(summary)`, in `.refused(refusal)` for a folder that is not imported at all, in `.cancelled(nil)` or in
  `.failed`; `confirm()` runs `ArchiveImporter.run` on exactly the checked folder and ends in `.finished(report)`,
  `.cancelled(report)`, `.stoppedInBackground(report)` (the iPhone's expiry), `.failed(code, report)` or
  `.noRoom(report)` (#61: "The import stopped: there is not enough free storage on this device. …", with the number of
  documents that stay, or "No documents were imported."; the fallback take-over's run ends `.noRoom` likewise, with its
  own line). Cancel
  cancels the task; what an import saved stays, and importing the folder again continues. The summary's Cancel, and
  closing the Mac's sheet on it, import nothing.
- **Cancel the check does not observe (pklnx/dokumentum-legacy#293, part 1).** The check observes a cancellation at one place only, between
  two documents (`ArchiveImporter.check`); a Cancel that arrives later (after the last document, while the progress
  drains) would have ended in the summary. The check's task turns a success into `.cancelled(nil)` when it was cancelled
  by then, and `checkEnded` releases the scope. Only successes: a refusal or failure the check threw first ends as itself.
  A cancellation still lasts until the check's current read ends (not inside the folder read or a PDF's coordinated
  read), so scope and "busy" last until then.
- **The iPhone's settings are closed (pklnx/dokumentum-legacy#293, part 1; maintainer decisions P2 and B1).** Nothing else dismisses the
  summary on the iPhone, so the folder's scope and the export's block would stay with nobody looking.
  `ArchiveImportModel.settingsClosed()`, called from the settings sheet's `onDismiss` (`SettingsButton`), cancels a
  waiting summary (scope released, idle) and a running check (cancelled as above, scope released); a running import is
  left alone (it has its continued processing, and Cancel is the user's own), and a result holds no scope. Reopened
  after a check was cancelled so, the settings show "The import was cancelled. No documents were imported." although
  the user did not press Cancel, and the line stays until the next import; the check's progress may show until its
  current read ends. `onDismiss` covers "Done" and the swipe; were the settings sheet ever taken away by replacing its
  presenter, it might not fire. The Mac's sheet cannot be closed while a check or import runs, which is why the rule is
  the iPhone's.
- **Wiring (`Features/Import/ArchiveImportWiring.swift`).** The gate's closure, `RepairScheduler.didHandleImport` that
  refreshes it, and the mutual exclusion are functions the app calls from `DokumentumApp.init` (`gate`, `follow`,
  `exclude`), so tests reach them. The repair holds one `didHandleImport` closure: `follow(_:refreshing:)` sets it once
  for every model whose gate follows the import events (`ImportGateFollowing`: the backup import and the take-over of
  the second fallback, pklnx/dokumentum-legacy#54 item 11, part 2), held weakly, and nothing else assigns it. `exclude` also takes the
  take-over: while it runs, the export and the import start nothing, and it starts nothing while the export runs or the
  import is busy ([library-ui.md](./library-ui.md), "The take-over of the second fallback").
- **The gate (P8)** is `ArchiveImportGate.decide` on the launch's choice, the opened store and
  `RepairScheduler.hasCompletedImport`, read through one closure (`DokumentumApp`). The model reads it when the
  summary appears and **again in `confirm()`**, the only way to `run`: an import never starts on a gate that is
  blocked at that moment. `RepairScheduler.didHandleImport` refreshes it at each CloudKit import event, so "Import"
  enables itself. Blocked, the summary says why and "Import" is off; a local or in-memory store has no gate.
- **Export and import exclude each other.** `ArchiveImportModel.isExcluded` is the export running,
  `ArchiveExportModel.isExcluded` the import being busy (from the check to the import's end, the waiting summary
  included); each `start` (and `confirm`) does nothing then. On the Mac the two File menu items read the focused
  window's `archiveTransfer`: Export Archive… is off while the export runs or the import is busy; Import Archive… is off
  while the export runs or its end is shown (`isExportShown`, pklnx/dokumentum-legacy#350), and so is Import Documents… (⌘O). All three are
  also off while the window shows a sheet, an alert or a panel (`windowShowsSheet`, pklnx/dokumentum-legacy#368, above). On the iPhone the
  other row's button is off.
- **Security scope and reads.** The picked folder's security-scoped access begins with the check and ends once on
  every path: a refusal, a failure, a cancellation, the summary left, the import's end (`ArchiveImportModel.Access`;
  the tests count it). The importer's reads are coordinated inside it (part 1): the folder's records in one read,
  each PDF and text in its own, so iCloud Drive downloads what is not local yet. The Mac needs no new entitlement
  (`user-selected.read-write` is there since the export).
- **Mac:** File › "Import Archive…" (`ArchiveImportMenuItem`, in the export's group of the File menu, below "Export
  Archive…") opens a folder panel (button "Import", a message of its own) and then the window's sheet
  (`ArchiveImportSheet`): the check's progress with Cancel, the summary with "Cancel" and "Import", the import's
  progress with Cancel, then the result with its lists and "Done", or a refusal, the cancellation or the failure
  with "Done". While an import is under way or its end is shown, the command shows the sheet. The panel's modifier
  (`ArchiveImportWindow`) sits on the split view, inside the export's, which is the window's last modifier (`ArchiveImportSmokeTests` opens both panels).
  As the export's sheet it closes itself when the shared model is idle (another window dismissed the summary or the
  result; a start refused after the panel shows no sheet), with the same two limits (a late `onDismiss`, an old result in
  a third window). Its action (`ArchiveImportAction`) compares by window too, as the export's does (pklnx/dokumentum-legacy#353), so the
  menu acts on the key window.
- **iPhone:** the import's rows follow the export's in the settings' "Backup" section
  (`ArchiveImportSettingsRows`): "Import Archive" opens the folder picker, then the same steps in the section, the
  lists in sections of their own, and a second text below the section.
- **The summary** (`ArchiveImportSummaryLines`): one line per count that is not 0 (new, already present, in the
  Trash here, damaged, with a conflict, more than once in the folder); the **warning** for a folder whose manifest
  counts do not match or that holds an identity twice; the count of references the folder cannot resolve; on a store
  that syncs, what the import means for iCloud and the one-device warning; the gate's text; and the existing tags,
  correspondents and document types the import would use, by name.
- **The result** (`ArchiveImportResultSections`): the count of imported documents, then each list under a heading
  with its count: already present, in the Trash here, damaged (with the reason), in conflict, more than once in the
  folder, imported without PDF, imported without text, the existing records used (with the note that colours and
  matching rules were not taken over), and the saved views whose filter this build cannot read, an empty filter
  among them. Documents are named by title and their folder in the archive. The lists show after every end that
  has a report (`Phase.resultReport`): a finished, a failed, a cancelled, a system-stopped and a no-room import show what it did
  until then under the end's line (the failure with "N documents stay" and its description, the cancellation, the
  stop), maintainer decision of 2026-11-20. A failure or a cancellation before the import began has no report and no
  lists.
- **Continued processing on the iPhone** (`Platform/ArchiveImportBackground.swift`): as the export's, with its own
  request per import, asked for when the user confirms; the check asks for none. Its expiry cancels the import, and
  what was imported stays. The real task is the maintainer's device check.
- **Texts** (`ArchiveImportText`): the strings in the catalog with German, plural forms where a count stands in a
  sentence; each refusal has a text of its own. All of them go to the maintainer's string check with screenshots.
- **UI tests:** `-UITestArchiveImport <mode>` (Debug, in-memory stores, `UITestArchiveImport`) imports an archive the
  app itself exports into `<tmp>/DokumentumUITestImport` from a second in-memory store with the samples, without the
  system's picker: `plain`, `lists` (five more documents, same-name metadata, a view with an empty filter, one PDF
  overwritten and one folder copied; the importing store gets a conflicting file record and the receipt in the Trash,
  so with the samples every list is filled and the summary warns), `blocked` (the gate), `hold` (the import's progress
  until Cancel), `checking` (the check's progress until Cancel), `unresolved` (the folder lacks the "Tax" tag and the
  manifest counts one tag less, so only the line for unresolved references shows, no warning), `failed` and
  `cancelledLists` (`lists`' real check and import, whose report then ends failed with the code `UITest`, or
  cancelled, so the lists show under that end), and `empty`, `partial`, `newer`, `unreadable` (the folders the real
  check refuses). `ArchiveImportSmokeTests` (Mac and iPhone): the summary with the warning and the result with every
  list, a plain import into an empty archive, the blocked gate with "Import" off, both progresses with Cancel (the
  iPhone's Cancel of the import measured), the unresolved line without a warning, a failed and a cancelled import with
  their lists, the four refusals with four texts, export and import excluding each other, closing the settings with a
  summary waiting and during a check (iPhone), and the folder panel (Mac) or picker (iPhone); contrast measured on
  both devices, and the iPhone's summary and result with their lists audited without the audit's contrast check,
  scoped to `archiveImport.*` (the accepted-issues list in [ui-tests.md](./ui-tests.md) says why). Screenshots
  `import-*`.
- **Tests:** app host `ArchiveImportModelTests` (the phases with both progresses; Cancel in the check and in the
  import; the summary left without importing; each refusal; failures; the gate blocked, opening, read again at
  confirm, and decided as the app decides it; the exclusion in both directions; the security scope counted on every
  path; the live import of a folder the exporter wrote, and its second import; the texts in English and German;
  `Phase.resultReport` for every phase; the UI-test hook off with a store on disk; an expired import followed by a
  user's cancel, the scope counted for both expiry paths; each step starting without the last one's progress; the
  settings' close (a summary let go, a check cancelled whether or not it observes it, an import and a result left
  alone); a Cancel the check does not observe; and the continued processing with the fake scheduler) and
  `ArchiveImportWiringTests` (the gate through a real `RepairScheduler` with a stub runner and injected events, the
  model following the event, a missing repair, a store that fell back, and the exclusion). That `DokumentumApp.init`
  calls `gate` and `follow` is read in review, not tested; a missing `exclude` call is caught by
  `testImportAndExportExcludeEachOther`.
