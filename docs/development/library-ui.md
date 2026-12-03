# Library UI

The library window: the source seam, settings, notes, favorites, fixtures, menus, the trash and saved views.
The other topics: [index.md](./index.md).

## Library UI

The library window (step 2, pklnx/dokumentum-legacy#3) is one `NavigationSplitView`: three columns on the Mac, a navigation stack on
the iPhone. Its code is in `Dokumentum/Features/Library/` and `Dokumentum/Features/Detail/`.

**The source seam.** The views never see `@Model` objects. `LibraryModel` (`@MainActor @Observable`) reads
values from a `LibrarySource`: `snapshot()` (rows, tags, correspondents, types), `changes` and
`loadPDF(instanceID:)`. The app's source is `StoreLibrarySource` (DokumentumCore), which reads the documents
only through `DocumentListQuery` and the open document's PDF off the main actor (`DocumentFileLoader`).
Sidebar filters, counts and the tag tree are pure Kit code over these values (`LibrarySelection`,
`LibraryCounts`, `TagTree`). Edits go through `DocumentEditor`, the trash through `DocumentTrash`.

**When the library reads again.** `changes` fires at once after any save of a context of the app's container
(an edit, a trash move, an import), and after every debounced signal of the app's one `StoreChangeObserver`
(pklnx/dokumentum-legacy#30). That observer adds what arrives without a context of the app: the CloudKit mirroring's remote changes
(`NSPersistentStoreRemoteChange` of the store) and, through `RepairScheduler`, the end of each CloudKit import
of its own store. The repair follows the same observer. It exists for stores on disk only; an in-memory store
follows its own saves. A local save therefore reads the library once more after the debounce (5 s); a read is light.

**Thumbnails and the processing state** (pklnx/dokumentum-legacy#6, part 4; maintainer decisions P1 and P2). Every row on the iPhone and
the Mac shows its first page's thumbnail at the leading edge (`RowThumbnail`), a fixed 40 × 56 pt, with a neutral
grey placeholder until it is there; it is decorative and hidden from VoiceOver, so a row's sentence is unchanged.
The source loads it (`LibrarySource.loadThumbnail`, `ThumbnailLoader` in Core: the document by key and its
thumbnail by key in a short-lived context, decoded off the main actor at 168 px, the decoded images kept by
`instanceID`, at most 300; `ThumbnailLoaderSQLTests`). A document without a thumbnail is looked for again at each
read of the library (`LibraryModel.revision`), so one that arrives by sync shows. Misses are not remembered: on a
store on disk every save, a local one too, posts `NSPersistentStoreRemoteChange`, so a remembered miss would have to
be forgotten at nearly every read anyway (review N3 of pklnx/dokumentum-legacy#135). The fixed size keeps the Mac's row
heights (pklnx/dokumentum-legacy#81): the hidden measuring copy shows the placeholder and loads nothing, and measures the same height. The
processing state is shown only in the detail (`ProcessingStatusBar`, above the PDF or its placeholder): "Text
recognition pending", "Recognising text…", "Suggesting metadata…" (`classify`, #1 part 3: the text is there and the
classification step will suggest metadata, on this device or the other) or "Text recognition failed", and for a failed
document "Try again"
(`LibraryModel.retryProcessing`, which reads the library again at once); not for a trashed document, which is not
processed until it is restored. Nothing for a processed document; the rows
show no state. The line's text is primary on the window's background, not on a material, and its identifier names
the state (`documentDetail.processing.pending|running|classify|failed`, `documentDetail.processing.retry`).

**Settings** (#1, part 3; maintainer decisions P3–P6, plan review N8). The Mac's Settings window (⌘,, the `Settings`
scene) and, on the iPhone, a sheet from the sidebar's toolbar (gear, `settings.open`, "Done" `settings.done`) show
`SettingsView` with four sections, "Suggestions", "Matching" (pklnx/dokumentum-legacy#10, part 2, see [matching.md](./matching.md)), "Reminders" (pklnx/dokumentum-legacy#12, part
3) and "Spotlight" (pklnx/dokumentum-legacy#13, part 2). On the Mac each section is a pane of its own behind a toolbar tab, in that order
(the standard `Settings` `TabView`; maintainer decision on PR pklnx/dokumentum-legacy#231, after the four sections in one form ran under the
Dock of a small display): the tabs carry the section titles with the symbols `sparkles`, `arrow.triangle.branch`, `bell`
and `magnifyingglass`; each pane is a grouped form 480 points wide and as tall as its section. On the iPhone the sections
are one list. `LibrarySmokeTests` opens each Mac tab by its position before its checks (tests read no localized text).
"Suggestions":
the switch (`settings.suggestions.switch`), under it a note on the
model's availability (`settings.suggestions.availability`: getting ready, or "Not available:" with the reason: the
device is not eligible, Apple Intelligence is off with where to turn it on, or another reason), and below it what
suggestions do, the privacy statement (`settings.suggestions.privacy`) and the per-device consequence (N8): on the
Mac in the section's footer, on the iPhone in a row without a background below the section (in the footer the iPhone
audit reported "Dynamic Type font sizes are partially unsupported" on them, pklnx/dokumentum-legacy#139). The app's
one `SuggestionSettings` holds the switch (`ClassificationSettings`, the key the queue reads; a change requests a
queue run) and the classifier's availability, the same value the queue decides on; a settings view follows its changes
while it is shown and reads it again when it appears. While the model is unavailable the switch is disabled and keeps
its stored value; while it is getting ready the switch works. The note and the texts below are primary text, medium weight
(the audit fails regular-weight and secondary text in light on the Mac). The suite is `DokumentumApp.settingsSuite`:
a store on disk keeps the switch in the queue's suite (the device's real setting; `SuggestionSettingsTests` pins it),
an in-memory launch (unit tests, `-UITestSeed`, `-UITestEmptyStore`) in a suite of its own
(`DokumentumApp.inMemorySettingsSuite`) that each such launch empties, so an in-memory launch never changes the
device's real setting. A `-UITestLocalStore` launch is on disk and uses the real setting; no UI test turns the switch
there. `-UITestClassifierAvailability <case>` (Debug builds: `available`, `notReady`,
`deviceNotEligible`, `appleIntelligenceNotEnabled`, `other`) fixes the classifier's availability for the queue and the
settings; `LibrarySmokeTests` uses it for the disabled switch with its reason and for the working switch. On the
Mac it opens a document first: the audit covers the library window behind the Settings window too, and its "No
document selected" placeholder is the audit's known false positive in light.

**Notes in the info panel** (pklnx/dokumentum-legacy#14, part 2; maintainer answers Q3 and Q4). The info panel's "Notes" section, after
"Deadline", shows the note and "Add Notes…" (no note) or "Edit Notes…". The list never shows anything of a note, and
neither does the detail's PDF area.
- **Rendering** (`NoteText`, in the app because Foundation's Markdown parser is not guaranteed on Linux): inline
  Markdown only (`AttributedString(markdown:)` with `.inlineOnlyPreservingWhitespace`): bold, italic, `code`,
  strikethrough and `[text](url)` links format, line breaks stay as typed, and headings, lists and tables show as typed.
  Bare URLs and mail addresses become links: the parser links them itself, and `NSDataDetector` does so for any it
  leaves and for the plain-text fallback. If the parser fails, the note shows as plain text,
  never as an empty section.
- **Links** open only with `http`, `https` and `mailto` (Kit `NoteLinks`): any other link (`file:`, `javascript:`,
  `data:`, `dokumentum:`, a custom scheme) loses its link and shows as its text, and the section's `openURL` action
  drops such a URL as well. The system opens a link in the user's browser or mail app; the app sends nothing. A link's
  text can differ from its target, but the user wrote both. Links to other documents are not in this step.
- **The editor** (`NotesEditor`, with its rules in `NotesDraft`): a `TextEditor` with Cancel and Save, on the iPhone a
  page pushed in the Info sheet's own stack, on the Mac a sheet over the window. A line under it names the supported
  Markdown. The caps are `NoteLimits`' 2,000 characters and 8,000 bytes (lowered by G1, [data-model.md](./data-model.md)). From
90 % of the character cap (1,800) a counter shows "%lld of %lld characters"; above the character cap the line
  "Notes can have at most %lld characters." and above the byte cap "The notes are too long to save." show, and Save is
  disabled. Cancel after a change asks "Discard Changes?" ("Discard Changes", "Keep Editing"); a change that only adds
  trailing whitespace is none. Save goes through `DocumentEditor.apply(.notes(_:))`, which stores the text as typed
  with only the trailing whitespace and newlines cut (`NoteLimits.stored`), so a blank note is `""`, and refuses a note
  over a cap (`.tooLong`). A failed save shows "The notes could not be saved." in the editor and keeps the draft. A
  trashed document shows its note and offers no edit, like every other field (its links do not open there either:
  the panel is disabled).
- **Concurrent edits** of one note on both devices: the last writer wins, for the whole note, with no merge (risk R4).
  A note edit inside a background writer's window makes that writer back off (`RowState.DocumentRow.notes`, part 1).
- Matching rules, the classifier and detection never read notes.
- Tests: `NotesEditingTests` (app host: the links, the `openURL` rule, the plain-text fallback, the counter and caps,
  Cancel, a save and a failed save), Core `DocumentEditorNotesTests` (with the processing queue's back-off), UI
  `EditingSmokeTests` (Add Notes…, the rendered note and its link element, the audit of the editor and the section;
  screenshots `notes-editor` and `notes`).

**Favorites and archive serial numbers** (pklnx/dokumentum-legacy#14, part 3, pklnx/dokumentum-legacy#244; plan §4 and §5, Revision 1 R1.5 and R1.7; maintainer
answers Q1, Q2, Q4, Q5, Q7 and Q8).
- **Favorites.** A star in the detail's toolbar on both devices, next to Show Info ("Add to Favorites" / "Remove from
  Favorites", `star` / `star.fill`, `documentDetail.favorite`), and a "Favorite" switch in the info panel's first
  section, after "In Inbox". Both go through `DocumentEditor.apply(.favorite(_:))`, which writes only `isFavorite`.
  The sidebar's "Favorites" row (`LibrarySelection.favorites`, `star`, after All Documents) lists the favorites that are
  not trashed in list order, with their count (`LibraryCounts.favorites`); on the Mac it is Go › Favorites (⌘5, after
  Deadlines' ⌘4). The search's "Favorites" chip (`SearchToken.favorites`) is suggested like the Inbox chip, when a word
  of its localized name starts with the text, and not while the search looks in the Trash; in the Trash a Favorites
  chip finds trashed favorites (the scope alone decides trashed or not). A row shows a filled star after the title
  (decorative, secondary), and VoiceOver ends the row's sentence with "favorite". A trashed favorite keeps the flag,
  and a restore brings it back. A Favorites chip in a saved view is this build's own chip now (part 4 read it as "set
  by a newer version"), and a search in Favorites with the scope "this list" saves the Favorites chip. Favorites are
  not in Spotlight and have no Shortcuts parameter.
- **The archive serial number, by hand only** (Q1): never on import. The info panel's first section has the archive
  serial number's row, whose visible label is "ASN" (maintainer decision, fix round of pklnx/dokumentum-legacy#259: "Archive Serial Number"
  wrapped onto two lines on the Mac and the iPhone; "ASN" is the same in every language), while VoiceOver keeps the
  full name, "Archive Serial Number" / „Archiv-Seriennummer“: the field's name — on the Mac its hidden label, on the
  iPhone its accessibility label, which says the same because the iPhone leaves a hidden label out — and the menu's
  label text, which are the row's and the menu's accessibility name. The row has a field ("ASN 42", or the prompt
  "None") and,
  without a number, "Assign Next Number", with one a menu with "Assign Next Number" and "Remove Number". The field
  reads digits, leading zeros and an "ASN" prefix (`SerialNumber(query:)`) and saves on Return or when it loses
  focus, as the title does; an empty field removes the number. The row's second line and the field show it as
  "ASN 42" (Q2, no padding); VoiceOver reads it after the date.
- **The three guards** (Revision 1 R1.5; `DocumentEditor`):
  1. "Assign Next Number" (`.assignNextSerialNumber`) takes the highest number in the store plus one, trashed and
     expired documents included, with one fetch (`archiveSerialNumber` from 1 to 999,999, highest first, limit 1): a
     stored value outside the range, which reads as none, never makes the next one invalid. Past 999,999 it is
     `.noSerialNumberLeft`, shown as "Enter a number from 1 to 999999." (the screen shows the bound without
     grouping; the string formats it through `%lld`, review N2 of pklnx/dokumentum-legacy#259). **It reads every row**, a hidden copy's number
     included (pklnx/dokumentum-legacy#339): that can only raise the next number, never cause a clash, and keeps the one-query pin.
  2. A typed number (`.serialNumber(_:)`) another document has is refused (`.serialNumberInUse`, "ASN 42 is already
     used by “…”.", the oldest holder named, in the library or in the Trash). Records with the document's own
     `instanceID` are skipped: a copy holds the same number. **Only the shown copy holds a number** (pklnx/dokumentum-legacy#339): of the copies
     of another document, the pick (`DocumentCopies`) counts, and a hidden copy's number counts for nothing while that copy
     stays hidden. The editor writes the pick too.
  3. A holder whose time in the Trash has run out still reserves the number (Q8) but is never named, since nobody can
     find it (T11): `.serialNumberReserved`, "ASN 42 is still reserved by a document whose time in the Trash has run
     out. …". The editor reads expiry with the library's own rule and moment (`DocumentEditor.expiring(by:at:)`).
  A number outside 1…999,999, or a text that is not a number, is "Enter a number from 1 to 999999."; a failed save
  "The number could not be saved.". The line sits under the field until the next number edit or another document;
  the field shows the stored number again.
- **A collision across devices is shown, never rewritten.** Kit `SerialNumberCollisions` finds the documents that
  share a number over the library's documents that have not expired, trashed ones included, copies sharing an
  `instanceID` counted once. Each one's info shows "ASN 42 is also used by “…”. Assign the next number to one of
  them."; "Assign Next Number" on one of them is the fix. Nothing renumbers a document: not the editor, the repair, the
  processing queue or a reload (`SerialNumberTwoStoreTests`).
- **Search** (plan §7; [search.md](./search.md), "The search field"): the number's forms "ASN 42" and "ASN42" are metadata (`SearchFields`), so
  "42", "ASN 42" and "asn42" find the document; `LibrarySearch.textMatches` adds the documents whose number a text
  like "0042" names. A text that is only a number with the "ASN" prefix matches by the number only, so "ASN 2" does
  not also list every numbered document with a "2024" in its text; digits alone also match words, as everywhere.
  Find Documents and a saved view's text go through the same matching. Spotlight has the keyword "ASN 42" (item
  format 3).
- Two devices editing one document's flag or number: the last writer wins per field. An edit inside a background
  writer's window makes it back off (`RowState.DocumentRow`, part 1).
- Tests: Kit `FavoritesSelectionTests`, `SerialNumberCollisionsTests`, `SerialNumberSearchTests`; Core
  `DocumentEditorSerialNumberTests` (the guards, the one-fetch SQL, the queue's back-off), `SerialNumberTwoStoreTests`
  (no renumbering), `SpotlightIndexerSerialNumberTests`; app host `FavoritesLibraryTests`, `SerialNumberEditingTests`,
  `SerialNumberRowTests` (the Mac: the row's visible label "ASN" and VoiceOver's full name, fix round of pklnx/dokumentum-legacy#259), a case
  in `FindDocumentsIntentTests`; UI `LibrarySmokeTests` (the Favorites row, its count and rows; screenshot
  `favorites`), `EditingSmokeTests` (the star, "Assign Next Number" gives ASN 4, the row's label and VoiceOver's
  name; screenshot `serial-number`), `SearchSmokeTests` ("ASN 2"; screenshot `search-asn`) and, on the Mac,
  `MenuCommandsSmokeTests` (⌘5; screenshot `6-favorites`).

**Fixtures.** `Dokumentum/Features/Fixtures/` is `#if DEBUG` only, so a Release build contains no sample data
(checked with `strings` on its binary). `FixtureCatalog` has the sample documents, with fixed `id`s and
`instanceID`s (`5EED…`), and `SyntheticPDF` draws their PDFs; no real document is read. Each PDF sample gets its
thumbnail as the importer makes it; the samples are processed except "Medical invoice" (pending), the letter without
a title (`classify`, for "Suggesting metadata…"), the annual
statement with the long title and "Scanned receipt" (failed; the receipt is not a PDF), for the detail's status
line. `LibrarySmokeTests` audits the failed line over the annual statement's PDF, not over a placeholder, whose
description is a known false positive of the audit in light. Four samples have a deadline relative to "today"
(`AppDay`, see [deadlines.md](./deadlines.md)): the medical invoice overdue by 2 days, the water bill due in 2, the account statement in
10, and the car insurance in 30, done. The electricity bill's text says "Zahlbar bis <today + 14>", the due-date
suggestion of pklnx/dokumentum-legacy#12 part 2b. Every other sample date stays on the fixed anchor. The car insurance has a note with bold
text, a Markdown link and a bare URL (`FixtureCatalog.carInsuranceNote`, pklnx/dokumentum-legacy#14 part 2); its word "Schadenfreiheitsklasse"
is in no other field of any sample, for `SearchSmokeTests`. The electricity bill and the car insurance are favorites
(pklnx/dokumentum-legacy#14 part 3); the account statement has ASN 1, the car insurance ASN 2, and the Golf inspection and the water bill
both ASN 3, a collision; so "Assign Next Number" gives ASN 4.
- On a refused launch (pklnx/dokumentum-legacy#54, PR B) the library window's root shows the refused screen in place of the library, and the
  Mac's Settings window shows it too (`LibraryRootView`, `StoreRefusedView`; `data-model.md`, "The downgrade guard"). The
  window's `handlesExternalEvents` sits on the outermost view, so a refused window takes an external event as a library
  window does, and no second window opens.
- `-UITestSeed YES`: an in-memory store with the samples. UI tests, screenshots and a look at the app use it;
  nothing is saved. `-UITestToday yyyy-MM-dd` (Debug builds): fixes "today" (`AppDay`); `UITestApp` passes the
  runner's local day in every launch. `-UITestEmptyStore YES`: an empty in-memory store. `-UITestLocalStore <name>`: a new local
  store on disk in a temporary folder, removed when the app quits; with `-UITestRefusedStore <reason>` (`tooNew`,
  `incompatible`, `unreadable`) the folder holds a store that the guard refuses. `-UITestFailingSaves YES` (in-memory stores
  only): every save of the info panel's editor fails and is rolled back, for the "The title could not be saved."
  line under the title field. `-UITestSyncStatus <case>` (Debug builds): the sidebar footer shows an injected
  sync status (`UITestSyncStatus.Case`: `checking`, `on`, `storageFull`, `noAccount`, `offline`, …) in place of the
  store's own line, for the UI test and screenshots of the states real CloudKit cannot produce in a test.
  `-UITestUndoNoticeSeconds <n>` (Debug builds): the undo notice's time in seconds; without it a `-UITest*` launch keeps
  the notice until it is closed (see "The trash in the window").
- The debug command "Add Sample Documents" (the Debug menu on the Mac, the sidebar's toolbar menu on the
  iPhone) writes the samples into the open store, with fresh `instanceID`s; a second run adds nothing. With a
  store on disk it asks first.
- To look at the app with sample data: Mac,
  `open -n build/Build/Products/Debug/Dokumentum.app --args -UITestSeed YES -ApplePersistenceIgnoreState YES`;
  iPhone simulator, `xcrun simctl launch <udid> space.pklnx.Dokumentum -UITestSeed YES`.

**Stale window state (T5 of pklnx/dokumentum-legacy#3).** In an unsigned local build, the Mac app under its real bundle ID opened no window
after the root view's type changed: restoration state for that ID names the old type. Hence one stable root,
`LibraryRootView`, in `WindowGroup(id: "library")`, and `-ApplePersistenceIgnoreState YES` in every UI test
launch (`UITestApp`) and in the command above. Every launch argument comes as a `-key value` pair: a bare flag
takes the next argument as its value, and a left-over `YES` is opened as a document, after which SwiftUI opens
no window. On the maintainer's signed, sandboxed build (pklnx/dokumentum-legacy#1, step 9, 2026-11-11) the window opened after an update
from the old root (`main` after pklnx/dokumentum-legacy#48) to `LibraryRootView`. The container's `Saved Application State` stayed empty in both
runs, though, so that run did not show whether the scene id overrides a stale state.

**Mac menus (PQ15).** Go: Inbox ⌘1, All Documents ⌘2, Trash ⌘3, Deadlines ⌘4 (pklnx/dokumentum-legacy#12, part 2a: after Trash, so the
shortcuts stay in order; the place is part of the maintainer's string check). Document: Show Info ⌘I. Edit: Find… ⌘F
(the search field, see [search.md](./search.md), "The search field"), Move to Trash ⌘⌫. File: Import Documents… ⌘O (off while an export runs or its end is shown, pklnx/dokumentum-legacy#350), Empty Trash… ⌘⇧⌫ (asks first), Export Archive… (pklnx/dokumentum-legacy#17, part 2, no shortcut; off while an export runs or the import is busy, pklnx/dokumentum-legacy#280), Import Archive… (pklnx/dokumentum-legacy#268, part 2, no shortcut; off while an export runs or its end is shown, pklnx/dokumentum-legacy#350); Import Documents…, Export Archive… and Import Archive… are also off while the window shows a sheet, an alert or a panel (pklnx/dokumentum-legacy#368); see [backup.md](./backup.md), "Backup export" and "A window that already shows something". Each item is disabled when it has
nothing to act on (`@FocusedValue` of the focused window). ⌘⌫ while a text field is edited stays with the
field (`CommandDeleteRouting`), so the field must lose the focus when the user turns to the list: a click on a
document row, the selected one too, and a change of the selection give the list the focus (`DocumentListView`;
without it ⌘⌫ emptied the title instead of trashing the document, review of pklnx/dokumentum-legacy#74). `MenuCommandsSmokeTests`
drives them through the menu bar's key equivalents.

Each focused action is tied to its window (pklnx/dokumentum-legacy#353): `ArchiveExportAction`, `ArchiveImportAction` and `ImportActions` (the
⌘O panel) keep their window's object itself (not its address, which a later window can reuse), compare it with `===`
and are equal only for the same window. Do not make a focused action's `==` always `true`: each window's closure
calls its own window, and with an action that was equal to every other the menu acted on the window that had used it
first, not on the key one. Known exception, a possible follow-up: the three Debug actions (`RunSearchBenchmarkAction`,
`AddSampleDocumentsAction`, `ShowSyncLabAction`) still compare equal. `RunSearchBenchmarkAction` also exists in a local
`SEARCH_BENCHMARK` build; nothing ships with it.

**The trash in the window** (pklnx/dokumentum-legacy#3, part 4; pklnx/dokumentum-legacy#16, part 2, maintainer decisions Q3–Q7, plan review N5). A row moves to the
trash from its context menu, its swipe action and its accessibility action; the open document from Edit › Move to
Trash (⌘⌫) on the Mac and from the detail's menu on the iPhone. Every entry goes through `LibraryTrash.moveToTrash`.
- **"N days left"** (`LibraryModel.daysLeft(of:)`, Kit `TrashRetention.daysLeft`, clamped to 1–30, on the library's
  `today`, so `-UITestToday` fixes it and the day change updates it): in a trashed row's line ("In the Trash since
  7 Nov 2026 · 12 days left") and its VoiceOver label, and in the trashed detail's bar, whose element
  `documentDetail.trashed.daysLeft` has the number as its value. On the Mac the row's identity includes it (`RowInputs`),
  so the table measures a row again when it changes. No footnote in the Trash and no "Delete Now…" (Q6, Q7).
- **The undo notice** (`TrashUndoNotice.swift`): after every move, a bar at the bottom of the list column,
  "“<title>” moved to the Trash", with Undo and a close button (`trash.undoNotice`, `trash.undoNotice.undo`,
  `trash.undoNotice.close`), on both devices. One notice per window, for the latest move (Q4): a new move replaces it,
  and Undo restores only that document, through `DocumentTrash.restore`, without changing the selection. A document
  gone, restored elsewhere or expired meanwhile is not restored; the library is read again and the notice ends. It ends
  after 8 seconds (Q3), with Undo, the close button, Esc (the Mac's exit command; a hardware keyboard's Esc through the
  close button's `.cancelAction` on the iPhone), another sidebar selection (`LibraryModel.selectionDidChange`, so also while the list is not on screen), the next move or Empty Trash. A move that replaces the notice keeps a focus or hover hold that is still on. The timer is
  held while the notice has the keyboard focus or the pointer is over it, and while VoiceOver or Switch Control runs
  (`accessibilityVoiceOverEnabled`, `accessibilitySwitchControlEnabled`), when it stays until closed; when the last
  hold ends, the full 8 seconds start again. With Reduce Motion it fades in instead of sliding up. VoiceOver hears
  "“<title>” moved to the Trash. Undo is available."; after a move of the open document the announcement waits 0.7 s,
  for the iPhone's pop back to the list, which would cut it off. No ⌘Z (Q5). The time, the sleep and the announcement
  are injected (`TrashUndoNoticeTiming`): unit tests end the timer with a signal (`LibraryTrashUndoTests`), unit test
  runs get no timer, and a `-UITest*` launch keeps the notice until closed unless `-UITestUndoNoticeSeconds` sets a
  time. `TrashSmokeTests` undoes a move, closes a notice with the sidebar's change and, on the iPhone, after the detail
  menu with the close button, and reads "30" days left in the trashed detail.

**The take-over of the second fallback** (pklnx/dokumentum-legacy#54 item 11, part 2; plan §3, maintainer decisions Q1–Q5). When the archive
opens again after launches that ran on the second fallback (`Dokumentum-local.store`), a bar at the top of the document
list offers its documents that are not in the archive. Code: `Features/Takeover/` (`FallbackTakeoverModel`,
`FallbackTakeoverText`, `FallbackTakeoverNotice`); the Core side is part 1 ([data-model.md](./data-model.md),
"Inspecting and taking over the second fallback").
- **Which launches** (`FallbackTakeoverLaunch.kind`, B3): a launch that was not refused, whose choice is on disk with its
  own fallback file (`LaunchResult.fallbackURL`), and whose store opened as asked: CloudKit for the CloudKit choice,
  local for the local one. Never the fallback launch itself, a CloudKit choice that opened locally, an in-memory store,
  a fallback that is the store's own file, a test run, or a launch with a `-UITest*` argument in any build, except
  Debug's `-UITestLocalStore <name>` with `-UITestFallbackArchive <mode>`, which gets the fixture's model, whose
  `allowsRelease` is `false`. The app holds one model (`DokumentumApp.fallbackTakeover`), passed to every library
  window through the environment, so a take-over started in one Mac window shows its progress in all.
- **The bar** (`FallbackTakeoverNotice`, a top inset of `DocumentListView` below the indexing line, outside the empty
  state's overlay, for every sidebar selection; styled like the Deadlines' reminder notice). The model inspects once per
  launch, off the main actor; nothing shows while it runs, for an absent fallback or one that cannot be read (Q1), with
  nothing to offer, or while the take-over record cannot be read (plan rev 5, N3). The offer: "This device has a separate
  archive with N documents that are not in your main archive." (N = pending + changed, the Trash included), the second
  line (with or without "sync to iCloud and use storage there"), and "Take Over", with no confirmation, no "Not Now" and
  no dismiss (Q4). Then "Preparing to take over…" until the first document and "Taking over 3 of 7" with a bar and
  Cancel, which stops between two documents (what was saved stays). The end lists what was taken over (forks
  included) or why nothing was, the Trash, the documents changed in both archives (taken over as a second copy, Q3)
  and those that stay, with "OK". "OK" after a run that took over nothing hides the bar for the rest of the session
  (N3); after one that took over something it inspects again, so the bar shows what is left or goes. Identifiers
  `fallbackTakeover.notice`, `.takeOver`, `.availability`, `.progress`, `.cancel`, `.result`, `.ok`.
- **The bar's height is bounded** (review B1 and B2 of pklnx/dokumentum-legacy#433 and their delta reviews). The phase's button sits at the
  bar's foot and always shows; everything else scrolls above it in one scroll view (`BoundedScroll`): in an offer
  with "Take Over" off, first the reason, never cut (it wraps in full and scrolls with the rest when the room is short),
  then a divider, then the notice and the second line. The scroll view's height follows the list column, measured
  outside every inset of the column (measured on the list, it shrank with the bar's own inset):
  - **a tall column**, where half the column, less the button and the padding, holds one line of text: the whole bar
    takes at most half the column. On the iPhone in portrait the column is the room under the title and the search
    field, down to the home indicator (517 pt on the iPhone 18 Pro simulator at AccessibilityXXXL, where the bar is 258.7 pt);
  - **a short column** (the iPhone in landscape: 250 pt at the default size, 214 pt at AccessibilityL, 170 pt at
    AccessibilityXXXL): the bar may take more than half, as long as the list keeps one document row at the current text
    size (72 pt at the default size, scaled with the body style; review B's delta 2, D2);
  - **where even that leaves no line** (AccessibilityL and XXXL in landscape): the words come first, one full line of
    the first sentence and the button, and the list scrolls in what is left.

  The threshold is one line of the bar's text, measured at the current size: below it, half the column would show a
  button without its words, which says neither what "Take Over" takes over nor why it is off. So the button always
  shows with at least one full line of the first sentence, in both orientations and at every text size. The bar never
  sets the Mac window's minimum size (with sentences at their fixed vertical size it raised it to about 2,700 pt in
  English and 3,350 pt in German). Debug builds give the measured column, row and line as the scroll view's
  accessibility value, for the UI tests.
- **The Deadlines notice's height is bounded too** (pklnx/dokumentum-legacy#434). Its sentence ("Allow notifications so …") sits in the same
  `BoundedScroll`, limited by the same rule (`FallbackTakeoverNotice.textHeightLimit`: half the list column, or what
  leaves the list one row in a short one). At the accessibility sizes the button sits below the sentence, at the
  notice's foot, so it always shows. Measured before: the Mac window's minimum height rose to 996 pt (German) and
  861 pt (English), and the iPhone's notice took 661 pt of 874 pt at AccessibilityXXXL.
- **The notice shares the column with the take-over bar** (pklnx/dokumentum-legacy#437). With both showing, the notice's sentence is limited
  to half the column less the bar's measured height (`textHeightLimit(… otherHeight:)`), never less than one line, so
  its button stays reachable. The bar reports its height as it changes; the last value stays when the bar goes, and
  the notice counts it only while the bar shows. Measured on the iPhone 18 Pro simulator at AccessibilityXXXL in portrait (column
  517 pt, bar 258 pt): each limited on its own, the two filled the column and the first row started at its bottom
  (840 pt); now the notice is 206 pt (one line, 121 pt button) and the list keeps 52 pt in the column. The indexing
  line, between the two, is not part of the bound: while it shows at that size, its line comes off the list's room as
  well. Test: `DeadlineReminderNoticeSmokeTests`, "SharesTheColumnWithTheTakeoverBar".
- **The notice's button keeps its whole label** (pklnx/dokumentum-legacy#439). `NoticeRowLayout` gives the button its ideal width. Beside the
  sentence it stays top-aligned, on the sentence's first line (a scroll view gives a `.firstTextBaseline` row no
  baseline), as long as the sentence keeps at least 160 pt. Below that the row stacks: the button sits below the
  sentence at its leading edge. That happens on the Mac (content column from 260 pt, inner width about 228 pt: a
  137 pt button left 76 pt of sentence in English and a 156 pt button 52 pt in German, 150 pt high, 358 pt of window
  minimum height), on the iPhone where the sentence would keep under 160 pt (German at XXXL on the iPhone 18 Pro simulator,
  earlier on narrower iPhones; the label stays on one line instead of wrapping beside the sentence), and at the
  accessibility sizes. Before, the Mac label was cut at 104 of 108.5 pt (English) and 107 of 126.2 pt (German). Tests:
  `testButtonLabelIsNotTruncated…` and `testButtonIsOnTheSentencesFirstLine…` (on the Mac the first-line branch is not
  reached in the default window).
- **The progress counts the offered documents** (review B of pklnx/dokumentum-legacy#433, B1). The take-over exports every pick of the
  fallback, also those taken over before, and the importer counts all of them; `FallbackArchive.takeOver` counts only
  the offered ones (pending and changed), so a run after a cancelled or failed one shows "1 of 1" for an offer of 1.
- **"Take Over" off, with its reason** (B5, Q5). A local archive is always on. A syncing archive: no iCloud account →
  "Sign in to iCloud to take them over."; restricted, could not be determined or temporarily unavailable (iCloud off
  is one of these) → "iCloud is not available. You can take them over once it is available."; otherwise a blocked
  import gate (P8, the backup import's) → "Wait until iCloud has finished syncing. Then you can take them over." The
  account is read live from the sync monitor, so the button turns on when iCloud is back; the gate is read when the
  offer appears, at every CloudKit import event (`ArchiveImportWiring.follow`, one closure for the backup import and
  the take-over, N1) and on the tap, and Core reads it again before it writes. A run Core finds blocked writes nothing
  and goes back to the offer.
- **Exclusion.** The take-over and the backup export and import exclude each other (`ArchiveImportWiring.exclude`):
  "Take Over" is off while the export runs or the import is busy, with the line "Close the archive import first. Then
  you can take them over." ("Schließe zuerst den Archiv-Import. Dann kannst du sie übernehmen."), the same for the
  export (maintainer decision of 2026-11-24 on pklnx/dokumentum-legacy#433). The account's reasons come before it, the gate's after it.
- **The release** (part 3) has no UI. The same model runs Core's release pass quietly after each inspection and each
  run, and on a syncing archive after each successful export of its store: a local archive releases at once, a
  syncing one after two observed exports in two launches ([data-model.md](./data-model.md), "Inspecting and taking
  over the second fallback", "The release"). Passes never run beside an inspection or a take-over. The UI-test
  fixture's launch never releases (`allowsRelease`). The released documents leave the fallback file only; the bar
  counts only what is offered, so a release changes nothing it shows.

**Saved views in the window** (pklnx/dokumentum-legacy#15, part 4; maintainer decision Q6, Revision 1 N4–N6). The code is
`SavedViewRows.swift` (the sidebar section, its menus and alerts), `SaveViewButton.swift`, `LibraryModel` ("Saved
views") and Core `SavedViewEditor`.
- **Saving.** While a search is active, "Save View…" (`search.saveView`) is in the list's toolbar on the Mac and in a
  bar over the results on the iPhone, whose navigation bar shows only the field and its close button while the field
  has the focus (measured in `SearchSmokeTests`). Its
  alert asks for the name (`savedView.name`), prefilled with the search's text or else the first chip's name (cut to
  100 characters), and Save puts the view after the others (`SavedViewOrder.appended`). Kit
  `LibrarySearch.savedViewCriteria(in:view:)` decides what is stored: with the scope "this list", the Inbox, a tag, a
  correspondent or a type becomes a chip before the search's own, and inside a saved view its chips and text combine
  with the search's (chips added once, texts joined); the scope All Documents stores the search alone. A view always
  looks in documents that are not trashed. The button is disabled with the scope "this list" in the Trash or
  Deadlines, inside a view this build cannot use, over a cap, and for a source that writes no views. Changing a view's
  criteria means saving a new one.
- **The sidebar.** "Views" (`Section`) after Library, only when there are views: each row has the name ("Untitled view"
  for `""`), the symbol `line.3.horizontal.decrease.circle` and no count (Q6), identifier `sidebar.savedView.<id>`.
  Selecting one is `LibrarySelection.savedView(instanceID)`; the selection itself matches nothing, and
  `LibrarySearch.apply` lists the view through Kit `SavedViewListing`: documents not trashed, with every chip (a tag with
  its subtree) and, with a text, among the index's answer for it. `LibraryModel` asks the index for a view's text when
  the view or its text changes and again after every index update, keeps only the newest answer (a generation, as the
  search field), and lists nothing until it comes; the "Indexing texts…" line shows for such a view too. The search
  field then searches inside the view (scope "this list").
- **Rename, move, delete.** A row's context menu, and the same named accessibility actions: "Rename…", "Move Up", "Move
  Down", "Delete View…"; on the iPhone also a trailing swipe for Delete, on the Mac drag to reorder (`onMove`). A rename
  writes only `name`, a move only `sortOrder` (one record, or every changed one on a renumbering), so neither ever
  rewrites `filter`: a newer build's string stays byte for byte. Delete asks "Delete “…”?" with "The documents in this
  view are not deleted." and has no undo. A failed save shows "The view could not be saved." and is rolled back.
- **A view that lists nothing and says why** (`LibraryModel.savedViewNotice`, `savedView.notice`): a chip whose tag,
  correspondent or type is not in the archive (deleted, not arrived yet, or a tombstone whose chain ends nowhere;
  a merged one follows its chain, `LibraryMapping`), a view a newer build set, and one that cannot be read. (A
  Favorites chip read as "set by a newer version" until pklnx/dokumentum-legacy#14's part 3 gave this build that chip.) Such a view is listed and can be renamed, moved
  and deleted; it shows no documents, so it never shows more than it asked for, and the next read that has the record
  shows it again. Not while the search looks in All Documents, which is not the view's list.
- **Deleted elsewhere.** When the selected view is gone after a read (deleted on this or the other device), the
  selection falls back to All Documents, with the search kept, and no alert (N6). A view that turns newer or unreadable
  while selected stays selected and shows its notice.
- **Two devices.** Fields merge one by one, the last writer winning per field: a rename on one device and a move on the
  other both survive (`SavedViewConvergenceTests`, a seeded model of two replicas, 500 rounds). Two renames: the last
  one wins. A view deleted on one device and renamed on the other is gone, back with its new name, or back holding only
  the name (`filter == ""`, `sortOrder` 0), which reads as "This view cannot be read." and can be deleted (N5). Which
  one CloudKit gives is pklnx/dokumentum-legacy#155's case C4, not recorded yet; none loses a document.
- **Fixtures.** The sample library has one view, "Stadtwerke Tax" (`5EED0004-…-000000000001`: Stadtwerke Musterstadt
  and the tag Tax, no text), listing the electricity bill and the water bill; "Add Sample Documents" writes it once, its
  chips naming the store's own records.
