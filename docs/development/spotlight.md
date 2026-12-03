# Spotlight and Shortcuts

Spotlight indexing, opening a document from outside, and the App Intents.
The other topics: [index.md](./index.md).

## Spotlight

Step 12 (pklnx/dokumentum-legacy#13). Part 1 (pklnx/dokumentum-legacy#223) is the index engine in `DokumentumKit/Spotlight` and `DokumentumCore/Spotlight`, with
an in-memory index only. Part 2 (pklnx/dokumentum-legacy#224) adds the system adapter (`Dokumentum/Platform/SystemSpotlightIndex.swift`, the
only file that imports CoreSpotlight, with its mapping test), the app's wiring, the setting in the settings and opening
a result (below, "The app"); part 3 (pklnx/dokumentum-legacy#225) the App Intents ("Shortcuts", after this section). Nothing here changes the schema: the setting and the state are per
device and never synced (T1).

- **What an item holds** (`SpotlightItem`, Kit; Q1): one item per document that is not in the trash, with the
  `instanceID` as its identifier (the app's handle of a document, T2), the domain `documents`, `UTType.pdf`,
  `expirationDate = .distantFuture` (the system's default is one month, after which items would drop out silently),
  the display title ("Untitled document" for an empty one), the description correspondent · type · document date
  (medium, the configured locale; **never text of the document**), the correspondent, the type and every tag's display
  path as keywords (as `SearchFields`), the notes, a blank line and the recognised text as `textContent` (together at
  most 200,000 UTF-8 bytes, `SpotlightLimits.textBytes`, cut by `TextBudget.head`, so a long text is cut after the
  note; searchable, never shown; notes since format 2, pklnx/dokumentum-legacy#14 part 2 and maintainer answer Q7), the archive serial number
  as one more keyword, "ASN 42" (format 3, pklnx/dokumentum-legacy#14 part 3, Q7), the document date, `createdAt`, `modifiedAt` and the stored
  thumbnail. Deadlines, favorites, the PDF and the original file name are not indexed. The fingerprint's canonical bytes
  include the notes and the number, so a note or number edit pushes its item. Formats 2, 3 and 4 each re-index every
  item once (format 4, pklnx/dokumentum-legacy#344: the item follows the pick of the copies and its empty slots fall back on another copy).
  The settings' footnote names the notes and the archive serial number (pklnx/dokumentum-legacy#14, part 3; from the review of pklnx/dokumentum-legacy#254, N3), so
  whoever keeps private details in notes learns before turning Spotlight on that they make a document
  findable.
  `SpotlightItem.formatVersion` is bumped by **every** change of this mapping, a new field read or a new cap included.
- **Copies sharing an `instanceID`** give one item, from the **pick** (`CopyOrder.pick`, pklnx/dokumentum-legacy#344: the copy modified last, then
  the smaller token): the list collapse (`DocumentCopies.collapse`, among `.all` and `.trash` together, before the mapping)
  gives its title, dates and `modifiedAt`, and `SpotlightStoreReader.contents` reads its text and thumbnail through its own
  relationships at each push, never cached per text row, so when the pick goes, the next event pushes the other copy's content.
  A document whose pick is trashed is not live. **Each slot falls back on its own** (N14, N8): when the pick's text is empty,
  or its thumbnail is missing or has no data, the first other copy, in pick order, with a non-empty text, or with a thumbnail
  with data, gives that slot; another copy's blob is read only for an empty slot of the pick (`CopyBlobFallbackSQLTests`).
  The search indexer's gap (N6) is closed too: its owner is decided again when the owning text is deleted ([search.md](./search.md)),
  and Spotlight never held it (it compares fingerprints and reads the contents again).
- **`SpotlightIndexing`** (Kit) is the index in plain values: `isAvailable`, `lastClientState`, `beginBatch`, `index`,
  `delete`, `deleteAll`, `endBatch(expected:new:)` and `abandonBatch()`, with the header's rules (a batch is committed
  with its client state; `endBatch` fails with `mismatchedClientState` when `expected` is not the stored state;
  `deleteAll` resets it to `nil`; `beginBatch` must not be called again before the open batch has ended, so every
  successful `beginBatch` is followed by `endBatch` or `abandonBatch()`). **`InMemorySpotlightIndex`** (Kit actor)
  follows them: a `beginBatch` on an open batch throws `batchAlreadyOpen` and counts in `batchViolations` (the tests
  assert none), and `abandonBatch()` drops the staged batch. It records every call and has hooks to fail or hold a
  call (`Checkpoint.pass()` in the async hook), report "unavailable" and drop everything as the system can. How part
  2's `SystemSpotlightIndex` abandons a batch is checked in M1.
- **`SpotlightIndexChoice`** (Core, T7, T8): `.inMemory` whenever tests run, whenever any launch argument starts with
  `-UITest` (`-UITestLocalStore` included, which is on disk) and whenever the store is in memory (`-SearchBenchmark`);
  `.system` otherwise. The rule has no `#if DEBUG`. It repeats `NotificationCenterChoice`'s rule in a type of its own.
  So no test, no UI-test launch and no in-memory launch reaches `CSSearchableIndex`.
- **The setting** (`SpotlightSettings`, Q2): a `Bool` (`spotlight.enabled`) in a `UserDefaults` suite, **on** when
  nothing is stored. Part 2 picks the suite with the index (`Dokumentum.InMemorySpotlightSettings` for `.inMemory`).
- **The state** (`SpotlightState`, Kit; `SpotlightStateFile`, Core):
  `<Application Support>/Dokumentum/Spotlight/State.json`, excluded from backup (the file and its folder), with a
  generation, the store identity (`ArchiveStore.opened` and the store file's path relative to Application Support, or
  its name outside it; never the absolute path, which on iOS can change across app updates, pklnx/dokumentum-legacy#226 review N3), the format
  version, the locale, the last client state written, the batch count, the history position, the pending full pass's
  position `T`, and `fingerprints` (`instanceID` → SHA-256 over the canonical bytes of title, correspondent, type, tag
  paths, the three dates, the inbox flag and the format version, `SpotlightFingerprint`). The in-memory index uses
  `InMemorySpotlightStateStore`.
- **`SpotlightIndexer`** (Core actor) only reads the store, in fresh contexts. One pass runs at a time and one more
  waits. Events: the launch (`start`), `ModelContext.didSave` of any context of the container, the
  `StoreChangeObserver`'s stream (remote changes, its own store's CloudKit import ends), `setEnabled(_:)`,
  `reindexAll()`, `refresh(identifiers:)` (the system's re-index of some items, a stale result opened) and
  `requestPass()` (iOS scene activation, part 2). `setEnabled` with the stored value changes nothing, so "on" while
  on runs no full pass with `deleteAll` (pklnx/dokumentum-legacy#226 review, N3). `reindexAllAndWait()` and `refreshAndWait(identifiers:)`
  return once a pass that started after the request has ended (or at once when the indexer is not running): the
  delegate acknowledges then. A pass:
  1. **Check.** Nothing when the index is unavailable. With the setting off: `deleteAll`, then the state removed, only
     while there is a state, so later saves make no call; a failed delete keeps the state, so the next pass (at the
     latest the next launch) deletes again. Otherwise a **full pass** when there is no state, the fetched client state
     is not the recorded one (a system drop, a reinstall, a restored backup, a lost state write), the store identity
     (the archive or the local fallback), the format version or the locale changed, the history position is missing
     or expired, or `reindexAll()` / `setEnabled(true)` / a mismatch asked for one. A pending full pass is resumed.
  2. **Diff** (`SpotlightPlanner`, Kit, pure): upserts for new and changed fingerprints and for the documents the
     history names; deletes for fingerprints with no live document (gone, trashed, now a copy's). The history is read
     through `StoreSearchHistory.spotlightChanges` (one type with the search's mapping, N1): a `DocumentText` inserted
     or updated in `extractedText` or `document`, a `DocumentThumbnail` inserted or updated in `document`, a
     `Document` updated in `text` or `thumbnail` (a text row deleted on its own nullifies `Document.text`, recorded as
     such an update, so the item loses its text). The metadata comes from the light list query; edits, tag renames,
     trash and restore change fingerprints, the processing queue's text write only the history.
  3. **Batches** of up to 100 items or 4 MB of text (`SpotlightBatcher`) and of 500 deletes, read in groups of 25 by
     key. Each is `beginBatch`, `index`/`delete`, `endBatch(expected:new:)`; `expected` is what `lastClientState()`
     returned at the pass's start, then each written batch's new state (`generation/count`), never anything from the
     file. **The state is written only after a batch ended successfully**, with its fingerprints and client state; a
     failed batch leaves it as it was, and the next event pushes it again. Before a batch begins, its identifiers are
     noted in the state's `inFlight` (no committed write); the note goes once the batch ended successfully, and every
     pass asks for the noted identifiers again (pklnx/dokumentum-legacy#231 review A, N1). A batch that was begun and is then left (a failed
     `index` or `delete`, a stop) is abandoned, never left open. A mismatch makes the next pass full. The
     history position moves on only once every change it named is in a written batch.
  4. **Full pass (B1).** The newest history position `T` (before the metadata read), `deleteAll`, then **before batch
     1** a reset state (new generation, no fingerprints, no history position, `pendingFullPass = T`, client state
     `nil`); every live document in batches; then `T` as the history position and an incremental pass from it. A
     failure or a quit at any point leaves fingerprints that list exactly what Spotlight has: the next pass resumes
     (pushing what has no fingerprint yet) or starts over.

  Turning the setting off bumps an epoch: a running pass stops before its next write (an open batch is abandoned, not
  ended; no state is written), and the next pass removes everything. `Log.spotlight` (category `spotlight`) logs each pass's kind, outcome and counts and
  failures by code only, never a title, a text or an identifier.
- **Tests** (every one on `InMemorySpotlightIndex`): Kit `SpotlightPlannerTests` (diff, order, batches, the item's
  attributes, the text cap, the canonical bytes) and `InMemorySpotlightIndexTests`; Core `SpotlightIndexChoiceTests`,
  `SpotlightIndexerTests` (import, cap, each edit, tag rename, text write, thumbnail, trash/restore/Empty Trash, copies,
  the next launch, failing batches and deletes, mismatch, the setting (also off and on while a pass is held inside `index`), a text row deleted on its own, unavailable, refresh),
  `SpotlightIndexerReindexTests` (every trigger from 250 indexed documents; B1: batch 1 fails, a quit after batch 1, a
  failed reset write, `expected` after a system drop), `SpotlightIndexerRemoteTests` (a second container's insert, text,
  thumbnail and trash after the remote change), `SpotlightIndexerSQLTests` (`swift test` only: the metadata read names
  no large table; a push reads texts and thumbnails by key) and `SpotlightStateFileTests` (the file, the setting, the
  store identity). Holds use `Checkpoint.pass()` in async hooks only, so the strict-pool step cannot hang on them.
- **This Mac:** building and launching a Debug app that contains App Shortcuts (part 3) lets the system register its
  App Intents metadata, as for every app LaunchServices knows; "Add File" and "Find Documents" may then appear in this
  Mac's Shortcuts and Spotlight. That is no index write, donation or prompt by the app's code (N7).

### The app

pklnx/dokumentum-legacy#13, part 2 (pklnx/dokumentum-legacy#224; plan §2, §4, §5; B2, N8, T13; maintainer decisions Q1, Q2, Q5, Q6).

- **Which index (D5).** `SpotlightEnvironment` (app) builds the index, the settings suite and the state together from
  `SpotlightIndexChoice`: in memory for every test run, every `-UITest*` launch and every in-memory store
  (`InMemorySpotlightIndex`, the suite `Dokumentum.InMemorySpotlightSettings`, **emptied at every such launch**, and
  `InMemorySpotlightStateStore`); otherwise `SystemSpotlightIndex`, this device's suite and `SpotlightStateFile`. So no
  test, no UI-test launch and no in-memory launch writes this device's Spotlight index or state.
  `SystemSpotlightIndex.init` refuses a test run (as `SystemNotificationCenter`'s), and `AppHostTests` asserts that the
  test host launched in memory and created none. `check-project.py` allows `import CoreSpotlight` only in
  `SystemSpotlightIndex.swift` and `SystemSpotlightIndexMappingTests.swift`.
- **`SystemSpotlightIndex`** wraps one named `CSSearchableIndex` (`documents`), on iOS with the protection class
  `.complete` (Q6: unreadable while the iPhone is locked; a batch that fails then is pushed again at the next scene
  activation or save), on the Mac `init(name:)`. The batch mapping: `beginIndexBatch`, `indexSearchableItems`,
  `deleteSearchableItems(withIdentifiers:)`, `endIndexBatch(expectedClientState:newClientState:)` (a mismatch becomes
  `mismatchedClientState`), `fetchLastClientState`, `deleteAllSearchableItems`. **`abandonBatch()`** ends the open
  batch with an expected client state that cannot match (`abandoned/<random UUID>`): the end fails with a mismatch and
  the batch is ended. Whether the system drops what `index` and `delete` already journaled is not in the header and
  cannot be checked by hand (pklnx/dokumentum-legacy#231 review A, N1), so the engine does not rely on it: before each batch begins, its
  identifiers go into the state's `inFlight` list (cleared once the batch ended successfully), and every pass asks for
  them again, so each is pushed when live and deleted otherwise; a trashed document never stays in Spotlight (Q5), also
  after a quit between `index` and the end. Each `SpotlightItem` becomes a
  `CSSearchableItem` with every attribute of the item, `expirationDate = .distantFuture` and the domain; an empty text
  sets no `textContent`.
- **The re-index delegate (N8).** `SpotlightReindexDelegate` hands the system's "reindex all" to
  `reindexAllAndWait()` and "reindex these" to `refreshAndWait(identifiers:)`, always through the app's named index,
  and calls the acknowledgement only after that returns, so the state is written first. `SystemSpotlightIndex` holds
  it (`indexDelegate` is weak); it is set in `DokumentumApp.init`, before the app finishes launching.
- **Events** (`Spotlight`, app): the launch, every save and store change (`SpotlightIndexer.start`), the switch (only
  a real change reaches the indexer), the iPhone's scene activation (`requestPass()`; not on the Mac, which has no
  protection class), the delegate, and a result whose document is gone.
- **The setting (Q2).** The settings' "Spotlight" section (`SpotlightSettingsSection`, after "Reminders"): "Show
  Documents in Spotlight", on by default and per device; on a device that cannot index
  (`CSSearchableIndex.isIndexingAvailable()` is `false`) the switch is disabled with "Spotlight is not available on this
  device."; the footnote says what Spotlight finds (title, correspondent, document type, tags and the text), that the
  index stays on this device and is not synced, and that turning it off removes the documents. As the other sections:
  the Mac's footer (its own tab), the iPhone's row without a background, primary text in callout medium. Identifiers
  `settings.spotlight.switch`, `…unavailable`, `…footnote`. `-UITestSpotlightUnavailable YES` (Debug) gives a launch an
  in-memory index that cannot index.
- **Opening a result (plan §4, B2).** A tapped result is an `NSUserActivity` of type `CSSearchableItemActionType`
  (`com.apple.corespotlightitem`) with the `instanceID` under `CSSearchableItemActivityIdentifier`;
  `SpotlightContinuation` reads it (the two values written out, so it needs no CoreSpotlight; the mapping test compares
  them with the framework's). `.onContinueUserActivity` on every library window hands it to **`DocumentRouter`**, pklnx/dokumentum-legacy#12's
  `ReminderRouter` generalised: a request carries its reason (`.reminder`, `.spotlight`, `.shortcut`), the library
  window that was active last takes it, on the Mac with none open a window opens, and on a cold start it waits for the
  first window. `LibraryModel.open(_:for:)` (formerly `openFromReminder`) ends a search and selects the document: a
  reminder in Deadlines (All Documents once its deadline is done), a Spotlight result or a shortcut in **All
  Documents**, a trashed document in the **Trash** (Q5). A **gone** document (deleted meanwhile, or never on this
  device) opens nothing and shows no message; its identifier goes to `refresh(identifiers:)`, which deletes the stale
  item.
- **Which window (B2, T13).** The library `WindowGroup` has `.handlesExternalEvents(matching: ["*"])`, so a new window
  for an external event is a library window and never the Mac's Settings; `LibraryRootView` has
  `.handlesExternalEvents(preferring: ["*"], allowing: ["*"])`, so an open library window takes the activity and no
  second window opens. The same match sends any other external event (an opened URL or file) to an open window; the app
  handles none today. Both app Info.plists list `NSUserActivityTypes = [com.apple.corespotlightitem]`, which
  `onContinueUserActivity` needs; `check-project.py` pins it in both and its absence in the extension's.
- **`-UITestOpenDocument <reason>:<instanceID>`** (Debug): at launch, the request a tapped result (`spotlight`: the same
  `NSUserActivity`, through the same continuation) or reminder (`reminder`) makes. One value, because macOS opens a
  left-over bare argument as a document.
- **Tests.** App: `SystemSpotlightIndexMappingTests` (the item's attributes as objects, never indexed; the constants;
  the abandon state; the delegate acknowledges only after the pass), `SpotlightEnvironmentTests` (every `-UITest*`
  argument in memory, the suite emptied at launch; the system choice computed only), `AppHostTests` (+1: the host
  launched in memory and created no `SystemSpotlightIndex`), `SpotlightContinuationTests`, `DocumentRouterTests` (pklnx/dokumentum-legacy#12's
  router test moved, plus the reason, a cold start and the active window), `LibraryModelOpenTests` (All Documents, the
  Trash, gone, the search ended; the reminder's rule stays in `ReminderAppTests`), `SpotlightSettingsTests` (the suite,
  off removes every item, "on" while on reaches nothing, unavailable, the texts in German). Core:
  `SpotlightIndexerAcknowledgementTests` (the waits, a waiting caller released when the indexer stops, N3's
  `setEnabled`), `SpotlightIndexerInFlightTests` (a failed end or a quit mid-batch, then the document trashed: no item
  left, on the in-memory index both staging and journaling each call) and `SpotlightStateFileTests` (the identity of a
  moved container). UI (no new test method): `LibrarySmokeTests`' settings step checks the section (on, enabled, the
  footnote, the audit, the Mac's contrast; screenshot `19-settings-spotlight`; on the Mac in its tab), and with
  `-UITestSpotlightUnavailable YES` the disabled switch and its note; on the iPhone "Reminders" is audited first, its
  switch dragged to just below the navigation bar, then "Spotlight" at the end of the list. And `SearchSmokeTests`
  launches once more with `-UITestOpenDocument spotlight:<the Golf inspection>`: the iPhone's stack shows its detail,
  the Mac's third column lists it in All Documents and its info panel's title is the Golf inspection's (a List row's
  `isSelected` does not report the selection there; screenshot `open-from-spotlight`).
- **Manual check M1** (about 5 minutes, the maintainer's signed Debug builds, after part 3; not run by agents, who never
  touch the system index): Spotlight on the iPhone ("Autohaus": the Golf inspection with its thumbnail and the
  correspondent · type · date line, no text excerpt or summary; a tap opens it) and on the Mac ("Stadtwerke" with a
  library window open: it opens in that window and **no second window appears**); the switch off (the result is gone)
  and on (back within seconds); the Shortcuts of part 3; with `.complete`, a 30-second check that the locked iPhone
  shows nothing from Dokumentum.

## Shortcuts

Step 12 (pklnx/dokumentum-legacy#13), part 3 (pklnx/dokumentum-legacy#225; plan §6; B3, N6, T6, T10; maintainer decisions Q3, Q4). Three App Intents and two App
Shortcuts, in `Dokumentum/Features/Intents/`. No schema change, no entitlement (App Shortcuts are not SiriKit), no
extension.

- **In the app process (T6).** The intents are in the app target, so the system runs them in the running app, or
  launches it (in the background on the iPhone, with its window on the Mac). There is no App Intents extension: that
  would be a second process with the store open (plan §3.2; CLAUDE.md). They use the app's one container, its one
  `DocumentImporter` (imports stay serialised) and its one `SearchIndexer`, and not the share queue (the Mac has no app
  group, and the in-process importer gives the result to return). The intents and the query declare
  `allowedExecutionTargets = .main`.
- **`IntentServices` (B3, review N1).** The container, the importer, the search index and the `DocumentRouter`.
  `current` is `override ?? launched`, read on the main actor and awaited in `perform()`: `launched` is set once in
  `DokumentumApp.init` (the system calls `perform()` on a task of its own, outside any `withValue`); `override` is a
  task-local for tests. An intent without services throws "Dokumentum is not ready." and never traps.
  `AppHostTests` reads `current` outside any `withValue` and finds the launch's container and router.
- **`DocumentEntity`**: the `instanceID` as its identifier (the Spotlight item's, T2), built from `LibraryDocument`,
  never a model object; properties title (the display title, "Untitled document" for an empty one), correspondent,
  document type, tag paths, date, added and Inbox; shown with its title, correspondent · date and the stored thumbnail
  (read only when the system asks, `ThumbnailLoader.data`). Its texts (title, correspondent) are shown as they are
  (`LocalizedStringResource.verbatim`: looked up in a table that does not exist, so a title such as "Inbox" is never
  translated and a `%` is never a format).
- **`DocumentQuery`** (`EntityStringQuery`) reads the light list query in a fresh context (`IntentLibrary`), with
  copies sharing an `instanceID` collapsed to the pick (the copy modified last, pklnx/dokumentum-legacy#344), as Spotlight does. `entities(for:)`: the live
  documents asked for; a trashed or gone one is "not found". `entities(matching:)` and Find Documents: the library's
  search with the scope All Documents (`SearchIndexer.search`, then `LibrarySearch.apply`), in list order, the first 50
  and the count of all matches; it **waits until the index is `.ready`** (subscribed to `updates()` before it reads the
  state), so a background launch answers with the texts too; a cancelled intent ends the wait. A text without a term
  finds nothing. `suggestedEntities()`: the 10 newest Inbox documents by when they were added.
- **The intents.**

  | Intent | Parameters | Result | Runs |
  |---|---|---|---|
  | Add File | a file (PDF or image), an optional title | the new document and "Added “X” to the Inbox."; a duplicate of a document not in the trash: that document and "“X” is already in the archive."; of a trashed one: no document and "“X” is already in the archive, in the Trash."; of one that has left the Trash (day 30, pklnx/dokumentum-legacy#16 part 1a, Q8): the file imports as a new document, with "Added “X” to the Inbox." A given title is set (after the import's commit) only on a new document. A failure throws the import's own message (`ImportNoticeStrings.app`). | in the background |
  | Find Documents | a search text, also an archive serial number ("ASN 42", "0042"; pklnx/dokumentum-legacy#14 part 3, which also names notes and the number in its description) | the first 50 documents; "Found N documents." with N all matches, over 50 followed by "Showing the first 50."; none: "No documents found." | in the background |
  | Open Document | a document | `DocumentRouter.open(_:for: .shortcut)`: All Documents, or the Trash for a document trashed meanwhile; a gone one opens nothing (Q5) | in the foreground |

  Add File takes no tags, correspondent or type (Q3): the matching rules and the suggestions fill them, as for every
  import. The dialogs come from `IntentDialogText`, a pure function tested on its own: an `IntentDialog`'s text has no
  public accessor (review N6).
- **App Shortcuts (Q4).** `DokumentumShortcuts`: Add File ("Add a file to …", "Add to …") and Find Documents ("Find
  documents in …", "Search …"), each with the app's name. **No phrase takes a parameter**, so the system never asks
  `suggestedEntities()` for a phrase and the app never calls `updateAppShortcutParameters()`; `check-project.py` fails
  `lint` for that call, `IntentDonationManager`, the word `donate` (`donate()`, `donate ()`, `.donate(…)`) or
  `callAsFunction(donate` outside comments (`//` and `/* */` are not searched). Known limit (review N1 of pklnx/dokumentum-legacy#235): running
  an intent as `try await intent()` donates through `callAsFunction`'s default argument, and no word search finds that
  form; the review has to.
  The German phrases are in `Dokumentum/AppShortcuts.xcstrings`: the metadata processor writes one entry per
  `AppShortcut(...)` into the table `AppShortcuts`, keyed by its first phrase, with all its phrases as the values. So
  the catalog has two entries, "Add a file to ${applicationName}" and "Find documents in ${applicationName}", each
  with an English and a German `stringSet` (the German values in the order of the English ones). That is the form
  Xcode's string sync writes, so a build leaves the file unchanged; one key per phrase would be rewritten into this
  form, and the German phrases would go to `needs_review` (pklnx/dokumentum#51). A compiled set is looked up under
  `#!SET#!_<first phrase>[<index>]`, which `DokumentumShortcutsTests` reads. The German set has as many values as the
  English one: the project translates the phrases one to one (the catalog format would allow other counts), and
  `check-localization.py` checks it, as well as the match of the catalog with the phrases in
  `DokumentumShortcuts.swift` and that no phrase is `needs_review`. The intents' titles, parameters, summaries and
  dialogs are in `Localizable.xcstrings`.
- **Never the system in tests (D5).** Every test calls `perform()` through `IntentServices.$override.withValue` against
  an in-memory container: never through Shortcuts, Siri or the system, so nothing is donated, registered or indexed.
  The intents' importer reads the Trash's retention at a fixed moment (`IntentTestSupport.moment`), and
  `IntentTestSupport.trash` moves documents 10 days before it, so no test depends on the day it runs.
  Building a Debug app registers its App Shortcuts metadata with the system (see "Spotlight", "This Mac").
- **Tests** (app): `AddFileIntentTests` (a PDF, a title, an image, a duplicate with a title, a trashed duplicate, the file of
  an expired document as a new document (pklnx/dokumentum-legacy#16, part 1a), three failures, at the same time as a picker import of the same bytes, no services), `FindDocumentsIntentTests` (a word in
  a text, a correspondent in list order, the trash, 60 matches, a text without a term, the wait while the index build is
  held, a cancelled wait), `DocumentQueryTests` (by identifier, the entity's values, the suggestions, copies, the
  override), `OpenDocumentIntentTests` (the router's request, no window open, All Documents), `IntentDialogTextTests`
  (every dialog in English and German, the empty title, 0, 1, 50 and 60 matches, the error, verbatim texts),
  `DokumentumShortcutsTests` (the app's `Metadata.appintents`: the two shortcuts and their phrases, no placeholder but
  the app's name, the German phrases, the three actions and their parameters) and `AppHostTests` (+1, B3).
- **Manual check M1** (with "Spotlight"'s, after this part; the maintainer's signed Debug builds, about 5 minutes): on
  the iPhone, Shortcuts › "Find Documents" with "Autohaus" → the golf inspection, a tap opens it; once more with
  Dokumentum force-quit first (review N2: `launched` is set before the system calls `perform()` on a background
  launch); "Add File" with a PDF from Files → it is in the Inbox. On the Mac, "Find Documents" once. Not run by agents,
  who never run a Shortcut.
