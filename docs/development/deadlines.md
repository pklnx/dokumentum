# Deadlines and reminders

Deadlines, due-date suggestions and reminders.
The other topics: [index.md](./index.md).

## Deadlines

pklnx/dokumentum-legacy#12, part 2a (plan of pklnx/dokumentum-legacy#12, Revision 2, §6 and §8; maintainer decisions Q1 and Q7): one deadline per document, with an
optional label, its overview and its editing; pklnx/dokumentum-legacy#12, part 2b (pklnx/dokumentum-legacy#216): the due-date suggestion from the text ("Due-date
suggestions" below). Reminders are part 3 (pklnx/dokumentum-legacy#217): "Reminders" below. The fields and the read rule:
[data-model.md](./data-model.md).

**"Today" is a day** (plan review B2). `AppDay.today()` (`Dokumentum/App/AppDay.swift`) is the local day as a Kit
`DeadlineDay`, in the device's current time zone; in Debug builds `-UITestToday yyyy-MM-dd` fixes it (`UITestToday`,
ten characters exactly, otherwise ignored), and `UITestApp` passes the runner's local day in every launch. The status,
the count, the sample deadlines, "Add Deadline"'s default and the Trash's retention (pklnx/dokumentum-legacy#16, part 1a,
`AppDay.retentionMoment()`, see [sync.md](./sync.md), "The trash and its retention") read it; unit tests pass their own day
(`LibraryModel(today:)`, `FixtureLibrarySource(today:)`, `FixtureSeeder.write(…today:)`). `LibraryModel` reads it again
at each read of the library, at `NSCalendarDayChanged` and on the iPhone at `UIApplication.significantTimeChangeNotification`
(`observeDayChanges`, run by the root view), and when the window's scene becomes active (review N4 of pklnx/dokumentum-legacy#219: whether iOS
delivers the day change to an app suspended across midnight is not documented). Day arithmetic is
integer arithmetic on the Gregorian day number (`DeadlineDay.dayNumber`, `adding(days:)`, `days(until:)`), so a daylight
saving change cannot shift a status.

**The list.** The sidebar's Library section has "Deadlines" after All Documents (`LibrarySelection.upcoming`,
`calendar.badge.clock`, `sidebar.deadlines`); the Mac's Go menu has it as ⌘4. It lists every open deadline (not done)
of a document that is not in the trash, in `LibraryDocument.deadlineOrder`: by day, so the overdue ones come first, then
by title (`localizedStandardCompare`), then by `instanceID`. `LibrarySelection.filter` sorts each selection by its
`order`; every other list keeps `listOrder`. A search inside Deadlines keeps that order; Deadlines is not a search token.
- **The count (Q7)** is `LibraryCounts.deadlines`: open deadlines that are overdue or due at most the lead time ahead
  (with 3 days a deadline in 3 days counts, one in 4 does not); the list shows the others too. The lead time is this
  device's reminder lead time (part 3, "Reminders" below), read through `LibraryModel`'s `deadlineLeadDays` at each
  count; a change of the setting recounts every window (`leadTimeMayHaveChanged`). Without the app's reminders (unit
  tests) it is `LibraryCounts.defaultDeadlineLeadDays` (3). VoiceOver reads the row's value as "2 overdue or due soon",
  not "documents".
- **Rows** in the Deadlines list (only there) get one more line, "Due 16 Nov 2026 · Pay · Overdue": the day, the label
  and `DeadlineStatus` (Kit): `overdue`, `today` ("Due today") or `upcoming` ("Due in 2 days"). Overdue is never colour
  alone: a warning triangle (red) in place of the calendar, the word "Overdue", and semibold primary text; the other
  states are secondary text, as the row's other lines. The row's VoiceOver sentence ends with the same words ("…, Due 16
  November 2026, Pay, Overdue"). The row's identity on the Mac (`RowInputs`) includes the status, so a new day
  re-measures it.

**The detail's deadline bar** (`DeadlineBar`, under the processing line): for an open deadline of a document that is not
in the trash, the same line in callout medium, primary on the window's background, its identifier naming the status
(`documentDetail.deadline.overdue|today|upcoming`), and two buttons, "Mark as Done" (`documentDetail.deadline.markDone`,
writes `.deadlineDone(true)`; the document then leaves Deadlines) and "Edit…" (`documentDetail.deadline.edit`, opens the
info panel). Nothing for a done deadline, none, or a document in the trash, whose edits are refused
(`DeadlineBar.shownDeadline(of:)`). The buttons stand next to the line while it fits on one line beside
them (`ViewThatFits`), under it otherwise (the iPhone, large text sizes). The two buttons stand side by side up to the
default text size and one under the other from xLarge on, and their labels wrap: side by side with "Als erledigt
markieren" the iPhone audit reported "Text clipped", and a row held at full width (`fixedSize`) "Dynamic Type font sizes
are partially unsupported" (pklnx/dokumentum-legacy#219 fix round 1). Without a deadline the same bar shows the due-date suggestion (below).

**The info panel's "Deadline" section** (after the correspondent and type): without a deadline "Add Deadline"
(`documentInfo.deadline.add`: the offered suggestion's day and kind, else 7 days after today with no label,
`LibraryModel.addDeadline`); with one a date-only picker
"Due Date" limited to the years 1000–9999 (so the stored day is always ten characters, review N8), the label field
(saved on Return, on focus loss, on a selection change and when the panel closes, only if changed, as the title:
`TitleDraft`, through `LibraryModel.commitDeadlineLabel`), the "Completed" switch and "Remove Deadline". The picker
sends a day-only edit and the label field a label-only edit (review N1 of pklnx/dokumentum-legacy#219), so neither carries a value from the
panel's snapshot that a sync may have changed meanwhile. Identifiers `documentInfo.deadline.date|label|done|remove`.
A picker date is read as its day in the current time zone; a day is shown as noon of it (`DeadlineText`).

**Editing** (`DocumentEditor`, Core; plan §6). Six changes, each with the editor's usual rules (the same value writes
nothing, a gone or trashed document is refused, `touch()`, one save, rolled back on failure):
- `.deadline(day, label:)`: a day other than the one the document reads is a new deadline: it writes the day, the label,
  `deadlineSetAt` = now and clears `deadlineDoneAt` in one save. The day it already reads writes only a changed label
  and leaves the stored day string byte for byte (N8: a later build's `2026-11-27T14:00` survives).
- `.deadlineDay(day)`: the day alone (the picker): a new day is a new deadline as above, and the stored label stays.
- `.deadlineLabel(label)`: the label alone (the label field): it carries no day, so it never writes the day,
  `deadlineSetAt` or `deadlineDoneAt`, however stale the caller's view; `.noDeadline` without a deadline.
- `.deadlineDone(Bool)`: writes only `deadlineDoneAt` (now, or `nil`); `.noDeadline` for a document without one.
- `.clearDeadline(dismissing:)`: empties `deadlineDay`, `deadlineLabel`, `deadlineSetAt` and `deadlineDoneAt`. With a
  day it also dismisses suggestions up to it in the same save (N9: "Remove Deadline" passes the removed day when it
  is the text's suggestion, `LibraryModel.removeDeadline`).
- `.dismissDeadlineSuggestion(day)` (part 2b): writes only `deadlineDismissedDay`, by the rule below; "Dismiss" on the
  suggestion.
- **`deadlineDismissedDay` is only ever raised by this device's writes** (re-review N3): every write stores
  `max(stored, new)` (`DocumentEditor.raises`); a stored value that does not read as a day counts as none, and an equal
  day keeps the stored string as it is. A dismissal of a day at or before the stored one writes nothing and does not
  save. **The limit (pklnx/dokumentum-legacy#220, review N5):** a CloudKit import does not go through the editor. Two devices that dismiss
  different days while apart may end with the earlier one (the last writer wins per field), so the later candidate is
  offered once more; one more Dismiss settles it. A merge rule for the import would be a follow-up.

`DocumentEditorDeadlineTests` (Core) pins these, with SQL proof under `swift test` that a label edit and a done toggle
update only their own column, and that a label edit with a stale view of the day writes only the label. The mapping (`DocumentListQuery` → `DocumentSummary` → `LibraryMapping` →
`LibraryDocument`) carries `deadline` and `dismissedSuggestionDay`; they are columns of the document row, so the list
read still names no text, file or thumbnail table (`DocumentListQuerySQLTests`).

**Due-date suggestions** (pklnx/dokumentum-legacy#12, part 2b; plan §5 and T7; maintainer decision Q2). A due date in the text is only ever
suggested: nothing automatic (processing, repair, rules, the classifier, detection) writes a deadline, so pklnx/dokumentum-legacy#11's order
user > rules > Apple Intelligence > detection is untouched, and **Apple Intelligence proposes no deadlines** (T8).
- **The detector** (`DueDateDetector`, Kit; its rules are in its doc comment). Text only: the first five pages with
  text (`DetectionLimits.dueDatePages`), `IssueDateDetector`'s folding and date forms (`DateScanner`, `Window`, shared
  module-internal helpers; the issue date's behaviour is unchanged). A date counts with a cue between the previous date
  of its line and itself, or when it ends its line under a line that ends with a cue. The cues, all for every document:
  payment (`zahlbar bis|am|spätestens`, `fällig am|bis|zum`, `Fälligkeit`, `Fälligkeitsdatum`, `Zahlungsziel`, `due`,
  `due date`, `due by`, `payment due`, `payable by`, `pay by`), cancellation (`Kündigung bis|zum`, `kündbar bis|zum`,
  `cancel by`), expiry (`gültig bis`, `Ablauf`, `Ablaufdatum`, `expires`, `expiry date`, `expiration date`, `valid
  until`) and deadline (`Frist`, `…frist`, `spätestens`, `bis spätestens`, `Abgabe bis`, `einzureichen bis`,
  `Rückmeldung bis`, `deadline`, `respond by`, `reply by`, `no later than`; a bare `bis` only without another cue). A
  specific kind wins over `deadline`, and among specific ones the cue closest to the date. Fix round 1 of pklnx/dokumentum-legacy#220: a bare
  `bis` counts only right before the date (N2); a date whose own text names it as another date (an issue-date label such
  as `Rechnungsdatum` or `ausgestellt am`, or an issue-date cue that is no due cue, such as `Vertragsbeginn:` or `Termin
  am`) is never due, whatever cue stands earlier on its line (N1); `Due to …` is no cue, and the previous-line cue
  applies only to a date alone on its line, not to a place line (N3). Never either date of a
  range (`gültig vom 01.01. bis 31.12.2026` is a pinned miss), never a date inside a number or code, never a date
  without a cue (`Rechnungsdatum`, `Datum`, a birth date). The window is `createdAt` − 60 to + 1,095 days
  (`dueWindowBefore`, `dueWindowAfter`); a two-digit year is `20yy` unless that is after the window's last year, then
  `19yy` (review N4: `31.12.28` in a 2026 letter is 2028). The result is one candidate per day, in day order, each
  with its kind. Out of scope (follow-ups): relative deadlines ("innerhalb von 14 Tagen") and appointments (`Termin`);
  known detector limits are collected in #24.
- **The rule** (review B3, `DueDateDetector.suggestion`): the earliest candidate that is today or later and **after**
  `deadlineDismissedDay` ("dismissed up to this day"). So the tax notice's two candidates are offered one after the
  other, and two dismissals leave none; a later day (a new scan) is offered again, an earlier one never.
- **Where it runs: in the detail, on demand** (T7), never in the text write. `LibrarySource.loadDeadlineSuggestion`:
  `StoreLibrarySource` reads the one document and its `DocumentText` by key in a context of its own, off the main actor
  (`DocumentTextLoader`, Core), for a processed (`done`) document outside the trash; `FixtureLibrarySource` uses the
  sample's text. A read whose task was cancelled (the detail started a newer one) stops after the fetch and does not run
  the detector, so a burst of library reads does not stack detector runs (pklnx/dokumentum-legacy#220, review N6). Nothing is stored, so both devices compute the same suggestion from the synced text, and documents
  processed before this build get one too. The detail reads it again with each read of the library
  (`LibraryModel.deadlineSuggestionKey`: the document, the library's `revision`, the day).
- **The offer** (`DueDateDetector.offers`, `LibraryModel.deadlineSuggestion`): only while the document has no deadline
  (open or done), is processed and not in the trash, checked against the library's current values, so a dismissal or a
  new deadline hides it at once. The loader also reads it while a deadline is set, for N9 below.
- **The bar** (`DeadlineBar`, without a deadline, for a source that takes edits): "Found in the text: Payment due 28
  Nov 2026" (per kind "Payment due …", "Cancel by …", "Expires …", "Deadline …"; VoiceOver reads the long date), the
  identifier `documentDetail.deadlineSuggestion.<yyyy-MM-dd>`, and two buttons: **"Add Deadline"**
  (`documentDetail.deadlineSuggestion.add`) sets the day through `DocumentEditor` with the kind's localized name as
  the label ("Payment", "Cancellation", "Expiry", "Deadline"), and **"Dismiss"** (`…dismiss`) writes
  `.dismissDeadlineSuggestion(day)`, which syncs; the text is then read again for a later candidate.
- **N9:** "Remove Deadline" on the day the text suggests dismisses that day in the same save
  (`.clearDeadline(dismissing:)`), so removing a deadline right after adding the suggestion does not offer it again. A
  deadline on another day is removed without a dismissal.
- **The sample** "Electricity bill October" has no deadline and its text says "Zahlbar bis <today + 14>"
  (`FixtureCatalog.electricityBillDueLine`), relative to `AppDay` like the sample deadlines.
- **Tests.** Kit: `DueDateDetectorTests` (every cue kind in German and English, the previous line, a bare `bis`,
  ranges, numbers and codes, dates that are never due, the window at −61/−60 and +1,095/+1,096 days, `31.12.28`,
  the order and kinds, five pages, the rule, the tax notice, the offer) and `SyntheticLettersTests` (every letter's
  `due`, with new letters: a contract, an ID renewal, a tax notice with two candidates, a reminder). Core:
  `DocumentTextLoaderTests` (the rule on a store, the tax notice dismissed twice through the editor, which documents,
  nothing written, SQL proof that only that document and its text row are read), `DocumentEditorDeadlineTests` (the
  dismissal writes only its column, the `max` rule, trashed, rollback), and `DetectionLetterTests` (the due dates of
  every letter rendered as a text PDF). App: `DeadlineSuggestionTests` (the bill's text relative to two days, offered
  without a deadline only, Add, the info panel's Add, Dismiss, N9). UI: `EditingSmokeTests` sees the bill's suggestion
  for `-UITestToday` + 14, audits it over the PDF, measures its contrast on the Mac, adds it (the bar then shows the
  deadline), finds the bill in Deadlines and marks it done. Screenshots `9-deadline-suggestion`, `10-deadline-added`.

**Tests.** Kit: `DeadlineDayTests` (day numbers), `DeadlineStatusTests` (around midnight and both daylight saving
changes in Berlin), `LibrarySelectionTests` (open only, the order under shuffles, the other lists' order, the count with
3, 0 and 10 days). App: `DeadlineLibraryTests` (`AppDay` with and without the argument, the seeded deadlines relative to
two days, the list's order and count, the seam, Done and the info panel's edits, the day change). UI:
`LibrarySmokeTests.testSidebarFiltersAndOpensAPDF` opens Deadlines (count 2, the three rows in day order, neither the done
car insurance nor a document without a deadline; the overdue row's sentence ends with the status word of the bar, whose
identifier is `…overdue`), audits the medical invoice's overdue bar over its PDF (over the water bill's "Still
downloading" the audit fails the placeholder's description, its known false positive in light), measures both bars'
contrast on the Mac, opens the info panel through "Edit…", and marks the water bill done (count 1). A combined static text
reads its text as the label on the iPhone and as the value on the Mac, so the test takes whichever is set. Screenshots
`14-deadlines`, `15-deadline-overdue`, `16-deadline-bar`, `17-deadline-info`. `MenuCommandsSmokeTests` (Mac) drives
⌘4.

## Reminders

pklnx/dokumentum-legacy#12, part 3 (pklnx/dokumentum-legacy#217; plan of pklnx/dokumentum-legacy#12, Revision 2, §3, §4, §7–§9; re-review 2's N1–N3; maintainer decisions Q3–Q7): local
notifications of deadlines on the iPhone and the Mac, at most once per deadline and device, with a missed one caught up
once. Kit holds the rule (`Packages/DokumentumKit/Sources/DokumentumKit/Reminders/`), Core the store's side
(`…/DokumentumCore/Reminders/`), the app the settings, the permission, the router and the system's center.

**Settings, per device, never synced (Q3, Q4).** `ReminderSettings` (Kit): on (default), the lead time (on the due day,
1, 2, 3, 7 or 14 days before; default 3) and the time of day (default 09:00). `ReminderSettingsModel` keeps them in the
launch's settings suite (keys `reminders.isOn`, `reminders.leadDays`, `reminders.minuteOfDay`). The settings' "Reminders"
section (`ReminderSettingsSection`, after "Matching") has the switch, the two pickers, the permission's status line
("allowed", "Allow Notifications", or turned off with a button to the system's settings; shown with its button only
while the switch is on, maintainer decision on review B N4 of pklnx/dokumentum-legacy#222) and the footnote: a reminder
shows the document's title, its due day and the deadline's label, never the document's text, and the lock screen follows
"Show Previews" (Q5). Identifiers `settings.reminders.switch`, `…lead.<days>`, `…time.<HHmm>`,
`…status.authorized|notDetermined|denied`, `…allow`, `…openSettings`, `…footnote`: the pickers' and the status line's
identifiers name their value, so UI tests read no localized text.

**The rule** (`ReminderPlanner`, Kit; pure). Identifiers are `deadline.<instanceID>.<yyyy-MM-dd>` (`ReminderIdentifier`),
so a new day is a new identifier and adding one again replaces it. For each identifier at a reconcile:
1. nothing unless reminders are on, the status is `.authorized`, `.provisional` or `.ephemeral`, the deadline is open
   and its document not in the trash;
2. a **fired** identifier is never planned again: fired means in delivered, **or in this device's scheduled set `S` and
   no longer pending** (R1). An `S` entry leaves only with this device's own withdrawal or by pruning, so an entry that is
   no longer pending was delivered by the system; no time is compared;
3. the due moment `E`: the lead moment (day − lead days at the time) if it is after `setAt` (or `setAt` is `nil`), else
   the due day at the time if that is after `setAt`, else nothing. So a deadline set inside the lead window reminds on
   its due day on both devices, from the synced `setAt`, and one set on its due day after the time not at all;
4. `E` after `now`: planned at `E`;
5. **catch-up (Q6):** `E` passed and the due day is today or later: planned at `C`, the start of the minute after
   `now` + 60 s; a pending moment `P` with `now < P ≤ C` is kept (N1), so frequent saves never push it back;
6. the 60 earliest moments, tie-broken by identifier (`ReminderLimits.pending`; the system holds 64). One left out is
   not in `S`, so a later reconcile picks it up, by catch-up once its moment has passed.

Triggers are floating components (year, month, day, hour, minute; Gregorian, no zone): 09:00 is 09:00 wherever the
device is. A time in the spring-forward gap moves on (02:30 → 03:30, `.nextTimePreservingSmallerComponents`), the
repeated hour takes its first occurrence, and the trigger gets the resolved components. **Edge cases:** the clock set
back changes nothing while the identifier's `S` entry is still there; once a reconcile has pruned it (more than a day
after its day) and its banner is gone, setting the clock back to before the due day catches it up once more (review A
N1 of pklnx/dokumentum-legacy#222; the plan's day of grace). Done before the moment and undone after it catches up once; done or undone after
it fired: nothing; a request that left pending while notifications were turned off counts as fired, though nothing was
shown (the rule prefers a miss to a second reminder). A failed save of `S` (a full disk) is healed at the next
reconcile only for identifiers still pending or delivered: one delivered and removed meanwhile can remind once more,
and an unsaved withdrawal reads as fired and that reminder may be missed (review A N2).

**`S`** (`ScheduledSet`, `ScheduledSetStoring`): an identifier is inserted only after its `add` succeeded and removed
with every withdrawal of a still-pending request. It is **pruned by the identifier's day only**: an entry goes when its
day is before today − 1 (the day of grace keeps a westward zone change from bringing back a day just pruned). So an
empty read (the local fallback store) never erases what has fired, and removing and adding the same day again does not
remind again. Per device and never synced: in the app a JSON file `<Application Support>/Dokumentum/Reminders/Scheduled.json`
(`ScheduledSetFile`, Core), **excluded from backup** (the file and its folder, set again after each atomic write), so a
backup or a new device brings no stale `S`; a missing file is empty, an unreadable one ends the reconcile with no change,
one that is no list starts empty.

**The reconcile** (`ReminderReconciler`, Kit actor, behind `NotificationScheduling`; one at a time, a request during a
run is served by exactly one more run):
1. reads the deadlines (`ReminderStoreReader`, Core: the `Document` rows with a deadline day, in a context of its own;
   never a text, file or thumbnail table). **A read that throws ends the reconcile with no change** (R2);
2. reads pending and delivered, **then** takes `now` (N5), the calendar (Gregorian in the current zone), the status, the
   settings and `S`; every pending or delivered `deadline.` identifier counts as scheduled;
3. plans by the rule, and diffs against the pending requests **with the `deadline.` prefix only**: withdraws what is
   not planned and removes it from `S`; reads delivered again and keeps in `S` every withdrawn identifier found there
   (re-review 2, N1: the system delivered it meanwhile); adds what is missing or changed (trigger, title, body) and
   inserts its identifier into `S` once `add` returned; never adds an identifier in delivered;
4. removes delivered reminders of deadlines that are gone, done, trashed or moved, so a deadline done on the iPhone
   clears the Mac's banner; **with reminders off or without authorization it leaves delivered notifications alone**
   (re-review 2, N3) and withdraws every prefixed pending request;
5. prunes `S` and saves it. Logs carry counts only (`Log.reminders`).

The texts come from the app (`ReminderTexts`): the title is the document's display title, the body "Due today", "Due
tomorrow" or "Due 27 Nov 2026" relative to **the moment's day** (N6), with " · <label>"; thread `deadlines`; `userInfo`
carries the `instanceID`.

**When it reconciles** (`ReminderScheduler`, Core, for every store): at launch; after every save of a context of the
app's container; after each debounced store change (other devices' changes, and the end of each CloudKit import of
its own store through `RepairScheduler`); at `NSCalendarDayChanged`, `NSSystemTimeZoneDidChange`,
`NSSystemClockDidChange` (and on the iPhone the significant time change); after a settings change or an answer to the
permission; when the scene becomes active.
The scheduler never asks for permission.

**The permission (Q4).** Only `ReminderAuthorization` (app) calls `requestAuthorization`, only while the status is
`notDetermined`, and only from a user action on this device: saving a deadline's day here (by hand or from a
suggestion; `LibraryModel.savesADeadline`, after the editor saved) while reminders are on, turning the switch on, or
"Allow Notifications" in the settings or in the Deadlines list's notice (`DeadlineReminderNotice`, shown while the list
has open deadlines, reminders are on and the system has not been asked; the Mac usually gets its deadlines by sync and
relies on it). Never at launch, after a sync or in the background. Allowing later catches up what is inside the lead
time.

**A tapped reminder** (`DocumentRouter`, pklnx/dokumentum-legacy#13 part 2's generalisation of the reminder router; see [spotlight.md](./spotlight.md)): the
system center's delegate (`ReminderNotificationDelegate`, set at launch for the system center only) hands the
`instanceID` to the router with the reason `.reminder`; the library window that was active last takes it
(`LibraryModel.open(_:for:)`: Deadlines and the document, ending a search; a done deadline's document in All
Documents, a trashed one in the Trash). On the Mac with no library window, one opens and takes it. While the app is in
front, a reminder shows as a banner (`willPresent`).

**Which center (N10, N2; D7).** `NotificationCenterChoice` (Core) decides at launch, and `ReminderEnvironment` (app)
builds the center, the settings suite and `S` together:
- **in memory** for every test run (`TestEnvironment.isRunningTests`), every launch with an argument that starts with
  `-UITest` (`-UITestLocalStore` included, which `StoreChoice.isUITestLaunch` does not cover), and every in-memory store
  (`-SearchBenchmark`): `InMemoryNotificationCenter` (Kit), the suite `Dokumentum.InMemoryReminderSettings` and an `S` in
  memory, **all emptied at every such launch** (a stale `S` would read as fired). Without `-UITestNotifications` the
  center answers `notDetermined` and a request `denied`; `UITestApp` passes `-UITestNotifications authorized` in every
  launch (`UITestNotifications`, Debug builds);
- **system** otherwise: `SystemNotificationCenter` (`Dokumentum/Platform/`, the app's only `UserNotifications` code,
  which refuses to start in a test run), this device's suite and `ScheduledSetFile`.

So no test and no UI-test launch reaches the system's notification center, shows a permission prompt, or writes this
device's reminder state. No entitlement, capability, Info.plist or privacy-manifest change: local notifications need
none, and `UserDefaults` is declared already.

**Tests.** Kit (`swift test`, Linux too; fixed instants in Berlin, New York and Tokyo):
- `ReminderRuleCaseTests`: the plan's twelve §3 cases and probes A–F, through the reconciler on the in-memory center,
  which delivers by floating components in its current calendar;
- `ReminderPlannerTests`: each lead time, `setAt`, the states that plan nothing, fired, the catch-up's minute and N1,
  09:00 across both Berlin changes, the gap and the repeated hour, the cap's order, identifiers, pruning;
- `ReminderReconcilerTests`: idempotence, a moved day and new texts, done/trashed/deleted, off and not authorized (N3),
  authorization later, a failing add, an unreadable `S`, pruning, N5, re-review N1, the body (N6), a relaunch, two
  devices, the cap filling in, coalescing, and 30 days of hourly steps with every event at most once.

Core: `NotificationCenterChoiceTests` (every `-UITest*` argument, the prefix, an in-memory store, this run),
`ScheduledSetFileTests` (round trip, excluded from backup, missing, unreadable, no list), `ReminderSQLTests` (the reader,
no large table), `ReminderSchedulerTests` (launch, an editor save, another device's writes through the observer, an
import's end, the day/zone/clock notifications, settings, authorization later, an empty fallback store between two
launches, and zero requests for permission). App: `ReminderAppTests` (the test host on the in-memory center, N2's empty
start for every in-memory launch, `-UITestNotifications`, the permission flow, a sync never asks, the settings suite, the
count from the lead time, the router, texts in English and German). UI: `LibrarySmokeTests`' settings step checks the
section (on, 3 days, 09:00, allowed, the footnote), its contrast on the Mac and the audit; screenshot `18-settings-reminders`.

**Not verified here** (agents never use the system center): delivery on hardware, a tap's navigation, how the system
treats floating components with a non-Gregorian user calendar, and whether Migration Assistant honours
`isExcludedFromBackup`. The optional M1 (about 5 minutes, signed Debug builds on both devices) covers delivery, the tap
and done on one device clearing the other's banner.
