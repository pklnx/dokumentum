# Matching rules

Rules on tags, correspondents and document types.
The other topics: [index.md](./index.md).

## Matching rules

pklnx/dokumentum-legacy#10, part 1b (plan of pklnx/dokumentum-legacy#10, Revision 1; re-review N1–N4). A tag, correspondent or document type can carry a rule that
assigns it from a document's text, as in paperless-ngx. Part 2 (pklnx/dokumentum-legacy#200) adds the rule sheet and the Settings action
("The rule sheet and 'Apply now'" below).

**Model.** The rule is two fields on the record it assigns (`matchModeRaw`, the frozen enum `MatchMode`, `""` for no
rule; `matchPattern`, as typed; schema V2, [data-model.md](./data-model.md)). There is no rule entity, so sync has nothing new
to link or repair. Only live records' rules apply: a tombstone's rule is ignored, and the repair's same-name merge
does not carry a rule over to the keeper (T10, R4).

**Matching** (`DokumentumKit/Matching/`, Foundation only, tested on Linux too). `MatchingRules.evaluate(text:rules:
budget:)` is a pure function of the text and the set of rules, never of their order (T7, a permutation test pins it):
- **The text** is the document's extracted text only, never the title or the file name (T9).
- **Word modes** (`MatchingPattern`): the words are the search's (`SearchTokenizer`'s scanning, a hyphen at a line end
  joins; `SearchNormalizer`'s folding of case, diacritics and width, ß → ss), compared **whole** ("Amt" is not in
  "Samt", P4). A word with ä, ö or ü also has the folded form of its transcription, on both sides, and two words are
  equal when their forms share one: "Mueller" matches "Müller", "Müller" matches "Muller", and "Poet", "Neue" and
  "Michael" match only themselves (N2; never detranscribed). `any`: one term occurs; `all`: every term, in any order;
  `exact`: the whole pattern as consecutive words. Terms are split at whitespace; `"…"`, `„…“` and `“…”` hold a phrase
  (consecutive words), an unclosed quote runs to the end. An empty pattern, `none` and `unknown` never match.
- **Regular expressions** (`RegexMatcher`, B2): `NSRegularExpression`, `.caseInsensitive`, on the **NFC** form of the
  text and of the pattern (a PDF's decomposed "München" is found by `München`). Neither is case-folded, so `\S`, `\W`
  and digits mean what they say, and accents and ae/oe/ue count as written (`Müller` does not find "Mueller"; write
  `M(ü|ue)ller`). Only the first match is looked for.
- **Several records of one kind (P2): none.** More than one matching correspondent (or type) leaves the field empty;
  the classifier (#1) or detection (pklnx/dokumentum-legacy#11) may fill it. Every matching tag applies. **A correspondent or type rule whose
  regular expression timed out on a document makes its kind ambiguous on that document**: whether it matches is
  unknown, so none of that kind is set there, and a faster and a slower device never set different values (review A
  of pklnx/dokumentum-legacy#205, N4). A timed-out tag rule only leaves its own tag out.

**Regex safety** (T8). A pattern can arrive by sync, invalid or written by a newer build, so it is validated and
compiled at every use, and a failure means "skipped", never a crash (`MatchingRuleValidation.check`: at most 1,000
characters, and a regular expression must compile and must not use a **back-reference**, `\1`–`\9` or `\k<name>`;
an escaped backslash before a digit is no reference). A back-reference step compares a whole capture, so on a long run
of one character ICU's steps between two progress callbacks take seconds and the guard would stop far beyond its
budget (review B of pklnx/dokumentum-legacy#205, N1: `(a+)\1b` took 1.4 s on 20,000 × "a" and 20 s on 100,000); the editor shows the error,
and a synced rule with one is skipped as invalid. At run time `enumerateMatches(options: .reportProgress)` stops a
match once the **budget** is spent: 100 ms per rule and document on the clock (`MatchingBudget.production`; the clock is
read every 8th progress callback). The rule then does not match that document. The progress block runs once per start
position (an ordinary no-match on a 500,000-byte text calls it about 500,000 times), so a budget that counts callbacks
would time out ordinary rules on long texts: it exists only for the catastrophic-pattern tests (`.progressCallbacks`).
For the editor, `MatchingRuleValidation.probe` runs a regular expression on fixed probe texts (the adversarial inputs
of the plan's P-2 and R-1, and ordinary German and English text) within the budget; the sheet runs it debounced and off
the main actor (`probeConcurrently`). Logging is counts and fixed codes only (`regex.invalid`, `regex.timeout`,
`rules.applied`, `rules.ambiguous`); names and patterns are user data and never logged.

**What a rule writes** (T4, the same for import and bulk): the correspondent and the type **only when the document has
none**; matching tags are **added**; nothing is removed or replaced; `touch()` is never called, so #1's "title and date
only while never edited" still holds after a rule wrote; an outcome that changes nothing writes nothing, so a second
application saves nothing.

**On import: in the text result write** (T3, N6; `ProcessingQueue`). After the stage returned and before the write, a
short context reads the live rule records (`MatchingStore.readRules`: one select per entity with a predicate on the
rule field, so a store without rules reads no row), and they are evaluated on the text the write stores. The write
applies the outcome to the row it fetched, through the shared fill (`MetadataFill`, below); when the live rules it
fetched differ from the snapshot (a rule added, edited, merged or removed in between), it evaluates again on the
fetched ones. Its check reads every metadata row it links again together with the document row, so a rule edited,
renamed or merged in the window makes the write back off, and the next run decides again; a rule edited after the
check applies from the next text write or bulk run, and so does one added between the snapshot and the write of a
store that had none. **Without rule records the rules fetch no more metadata than a text write before pklnx/dokumentum-legacy#10** (its
check, `RowState.read`, reads every tag, correspondent and type as it always did; re-review N4, `ProcessingSQLTests`).
With rules it fetches them exactly once more, in the fill; detection (pklnx/dokumentum-legacy#11) shares that one fetch and needs it only
while the correspondent is empty. `ProcessingReport` counts `rulesApplied` and `rulesAmbiguous`. Older documents are not touched
automatically: "Apply Matching Rules" covers them.

**The shared fill** (`MetadataFill`, `DokumentumCore/Matching/MatchingStore.swift`; plan §4a). The one seam the text
write and the bulk run share, and pklnx/dokumentum-legacy#11's detection extends: one fetch of the live correspondents, types and tags in the
write's context, **rules first**, then detection on the row as the rules left it (on the `done` path); one related-row
map of every metadata row a step links, which the write's check reads again. A link writes the record's inverse
relationship, so a linked row must be one the write read. The rows a document had linked before are not in the map: no
decision of a fill reads them (emptiness is the document row's link, which the check compares). On the `classify` path,
detection fills after the classifier (pklnx/dokumentum-legacy#11's Q3), so the fill's detection step runs in both classification exits as well,
its links merged into the classification write's related rows; the rules stay first. **A record with copies sharing its
`instanceID`** is met through its **pick** everywhere in matching (the fill, the rule snapshot, the editor) and in the
classification write (pklnx/dokumentum-legacy#331): of the rows of an `instanceID`, the one with the smallest token (`MetadataCopies`,
`CopyOrder.pick` with one constant date), taken among **all** rows, tombstones included, before its liveness or rule is
read. The pick's rule applies when the pick is live, whatever a hidden copy holds; a tombstone pick is no rule and never
linked, even next to a live hidden copy (`MatchingStore.picks`, `MetadataFill.picks()` and `live()`). The write's check
reads a key through `RowRecords`, which keeps the pick too (`RowRecords.fetchMetadata` puts it first), so a fill and its
check meet the same row on every device and in every context. Before pklnx/dokumentum-legacy#331 every record with copies was absent (pklnx/dokumentum-legacy#205,
pklnx/dokumentum-legacy#207): the order of a fetch without sort descriptors is not stable between contexts (measured: of two live copies, the
write's context read the younger one first in 3 of 10 runs and the check's context the older one), so a fill that linked
the first copy read could meet another copy in its check and back off for ever. The pick does not depend on that order.
**Only tied copies** (no unique pick: no token on either row, or equal tokens; CloudKit Development data only) stay
absent as before: never a rule, never linked (one counting rule, `MatchingStore.copied`), never captured or checked when
a document already links one, and the classifier's names are resolved as if they did not exist. The pick is taken among
all rows of an `instanceID`, also those without a rule, in the snapshot (a second fetch by `instanceID`, only when rules
exist) as in the fill, so the import path and the bulk run agree (review A of pklnx/dokumentum-legacy#205, N5). **When copies differ** (a rule
edited on one device before the other copy arrived), the pick is shown and applied until the record is saved again (the
maintainer's option (a) on pklnx/dokumentum-legacy#331); a save in the rule sheet writes every copy. A tied rule silently never applies: the
bulk run's report counts it (`copiedRules`, logged as `rules.copied`), the editor refuses the record (`noMetadata`), and
**pklnx/dokumentum-legacy#200's rule sheet shows that state** ("This rule is not applied: “…” exists twice in the archive",
`MatchingRuleEditor.state`) instead of an editor; with pklnx/dokumentum-legacy#331 only for tied copies. See "Metadata copies" in
[sync-repair.md](./sync-repair.md).

**Precedence** (T5, P1; pklnx/dokumentum-legacy#11's Q3): a user's edit > rules > classifier (#1) > detection (pklnx/dokumentum-legacy#11). Correspondent, type and
date: each later step fills only what is still empty when it writes. On the `classify` path detection fills after the
classifier, in the classification write; on the `done` path it fills in the text write after the rules (see
"Detection" in [processing.md](./processing.md)). Tags: the classifier adds its tags unless the document has a
user tag (T13, "Classification" in [processing.md](./processing.md)). A user's edit saved before the write's fetch makes the field non-empty; one
saved in the window makes the write back off. "Rules beat the classifier" holds only for documents whose text is
written after the rule exists: a rule added later and applied by "Apply Matching Rules" fills only empty fields, so it
never replaces a correspondent or type the classifier or detection filled earlier (N5 c).

**On request: "Apply Matching Rules"** (`MatchingRun`, T6, N7). Off the main actor, over every document outside the
trash that has a text record with non-empty text, in any processing state except `unknown`; it never writes the
state. The rules are read once, validated and compiled once per run; an invalid rule and one whose regular expression
ran out of its budget are named in the result. A **tag** rule that timed out is skipped for the rest of the run; a
**correspondent or type** rule is evaluated on every document, each time within its budget, so a time-out leaves only
that document's kind empty (review A of pklnx/dokumentum-legacy#205, B3: skipping it for the rest of the run made the kind ambiguous on every
later document, and the import path, which never skips, decided them differently). A rule edited during a run applies
from the next run (N5 b). Batches of 50, walked by `instanceID`, each in a fresh context: fetch the documents and read
their text rows by key, never a file or thumbnail (`MatchingRunSQLTests`); evaluate, fill, check every changed document
row and every linked metadata row again, and save once per batch. On a mismatch the batch rolls back and its changed
documents are written one by one under the same discipline; a document whose own write meets another save again is
skipped and counted ("run again"). Nothing is ever written to undo. Cancellable between batches, progress per batch,
one run at a time per instance. Memory: texts are capped at 500,000 bytes, so a batch holds at most about 25 MB. Like
paperless's retagger, it adds tags the user removed by hand (R3; the confirmation of part 2 says so).

**Two devices** (T7). Both devices write only through the fill, and the outcome is a deterministic function of the
text, the live rules and the document's current fields; ambiguity gives none on both alike. So with the same rules
both reach the same values in whatever order they run or fetch, and a device that receives the other's result finds
nothing to write (no ping-pong). Concurrent application sets the same correspondent and type (last writer wins with
equal values) and adds tags on both sides (the tag link is the relationship `DocumentEditor` writes). With different
rules (an edit not yet arrived) each device follows its own and last writer wins per field. **An edit on the other
device that has not arrived yet can be overwritten** when a run fills the same field here: #1's M3 case, but for the
bulk run over the whole archive; it belongs to that case on pklnx/dokumentum-legacy#31's two-device protocol (N5 a).

**Editing a rule** (`MatchingRuleEditor`, the model side of part 2's sheet; `StoreLibrarySource.matchingRule` reads
one). It writes only the fields the user changed (a draft can be older than the store), only on a live record, keeps a
newer build's mode (`unknown`) unless the user picks one, refuses what `MatchingRuleValidation.check` refuses, saves
once and rolls back on failure. A record with copies is edited through its pick (pklnx/dokumentum-legacy#331): the sheet shows the pick's rule,
and a save writes the pick's resulting mode and pattern to every row of the `instanceID`, so the copies on this device
agree. `MatchingRuleEditor.state(of:_:)` tells the sheet a record's rule from tied copies (`copies`) and from a gone one
(`gone`: no row, a tombstone pick even next to a live hidden copy, or tied copies without a live row); `rule(of:)` gives
`nil` for both.

**The rule sheet and "Apply now"** (pklnx/dokumentum-legacy#200, part 2; plan §8, §9; maintainer's P3, P4; plan review N8, N9; re-review N5).
Code in `Dokumentum/Features/Matching/` and `Features/Settings/MatchingSettingsSection.swift`.
- **"Edit Matching…"** is in the context menu of every tag, correspondent and type row of the sidebar (a right click on
  the Mac, a long press on the iPhone; `matching.edit`) and a named accessibility action of the row. It opens
  `MatchingRuleSheet` over the library: the record's name as the title, the picker **Match** (radio buttons on the Mac:
  the audit reports a SwiftUI pop-up picker as "Action is missing", measured on this sheet; a menu on the iPhone) with
  the five modes (None, Any word, All words, Exact phrase, Regular expression; a newer build's mode is a sixth option,
  "Set by a newer version of Dokumentum", while it is the stored one), the **Pattern** field (disabled for None and a
  newer mode), a line under the field for a problem, and one explanation per mode (the regular expression's says it
  ignores case only, B2); Cancel and Save. German calls matching "Automatische Zuordnung" and the picker "Zuordnung"
  (maintainer, review of pklnx/dokumentum-legacy#210), so the mode "None" has a key of its own (`None (matching mode)`, "Keine"); the info
  panel's "None" stays "Keiner".
- **The pattern field** (`MatchingPatternField`) is the platform's own text field, because SwiftUI has no modifier for
  smart quotes and dashes: on the iPhone a `UITextField` with autocorrection, auto-capitalisation, spell checking,
  smart quotes, smart dashes and smart insert off, monospaced body text that follows Dynamic Type (`patternFont`: Large's
  body size scaled once; a base at the current size was scaled twice, review of pklnx/dokumentum-legacy#210, B1); on the Mac an
  `NSTextField` whose field editor gets its quote and dash substitution, text replacement and spelling correction
  turned off when it starts editing (the window's shared field editor follows the system's "Use smart quotes and
  dashes" otherwise). `("--` stays `("--` (`EditingSmokeTests`). XCUITest's `typeText` bypasses smart punctuation on the simulator and on
  the Mac (re-review N5: with the settings removed the UI test still passed, pklnx/dokumentum-legacy#200), so `MatchingPatternFieldTests` pins
  them: the `UITextField`'s traits, and the Mac field editor's flags after the field became first responder in a
  window whose field editor had every substitution on.
- **The draft** (`MatchingRuleDraft`): `MatchingRuleValidation.check` on each change; for a regular expression that
  passes it, `probeConcurrently` after 300 ms of quiet, off the main actor, only for the newest pattern. Save is
  disabled while a problem shows and until the probe answered. Save writes only the fields that differ from the ones
  the sheet opened with, through `MatchingRuleEditor` in the main context; a failed save shows "The rule could not be
  saved." until the next change. Tied copies, or a record gone meanwhile (a tombstone pick included), show their state
and no Save.
- **"Apply Matching Rules to All Documents…"** is the settings' second section, "Matching" (the Mac's Settings window
  and the iPhone's settings sheet; `settings.matching.apply`). An alert asks first, with P3's text: empty
  correspondents and types are filled, matching tags added, also ones removed by hand, nothing replaced, also not what
  Apple Intelligence or detection filled, several matches leave the field empty, the trash is not touched
  (`settings.matching.confirm`). Then a progress line with Cancel (`settings.matching.progress`,
  `settings.matching.cancel`) and the result (`settings.matching.result`), built from `MatchingRun.Report`: documents
  changed, stopped or failed, ambiguous and skipped documents, rules not valid or too slow by name, and rules whose
  record has copies. The app holds one `MatchingRunModel` (`DokumentumApp.matchingRun`), so the Settings window and the
  sheet show the same run; the library reads the result through its save notification.
- **Identifiers:** `matching.edit`, `matching.mode`, `matching.mode.<none|any|all|exact|regex|unknown>`,
  `matching.pattern`, `matching.explanation`, `matching.error`, `matching.save`, `matching.cancel`,
  `matching.copies`, `matching.gone`, and the `settings.matching.*` above. The texts under the field, the explanation
  and the result are primary text in callout medium, as the settings' notes (pklnx/dokumentum-legacy#139).
- **Tests:** `MatchingRuleDraftTests` (only changed fields, each problem's line, the debounced probe with
  `ManualDebounce`, copies and gone, a newer mode, a failed save), `MatchingRunModelTests` (asks first, progress,
  Cancel, the real run on the sample library, the result's sentences), `MatchingPatternFieldTests`, and
  `EditingSmokeTests.testEditingAndMatchingRules` (plan review N9: the existing editing test, renamed and extended,
  so the suite keeps its count): an invalid regular expression shows the line and disables Save with the field as
  typed, "Any word" "Autohaus" on Musterbank AG is saved and there again, and "Apply" changes one document ("Golf
  inspection") and raises Musterbank AG's count by one, read relative to the count before; the audit runs on the sheet
  and on the settings with the result.

**Tests.** Kit (also on Linux): `MatchingRulesTests` (every mode with a hit and a miss, normalisation, transcribed
forms, whole words, NFC, ambiguity, permutations), `MatchingPatternTests`, `RegexMatcherTests` (invalid patterns, the
callback budget, the clock budget, an ordinary pattern on a 500,000-byte text), `MatchingRuleValidationTests`. Core:
`MatchingImportTests` (the text write, the windows, N6, the classifier keeping a rule's correspondent),
`MatchingClassifierTagTests` (T13, N1–N3), `MatchingRunTests`, `MatchingRunSQLTests`, `MatchingConvergenceTests`,
`MatchingRuleEditorTests`, and `ProcessingSQLTests` (N4). The catastrophic cases use bounded inputs (26 × "a" + "!"), so
a broken guard fails them after a few seconds and never hangs the suite. **No test runs an ordinary pattern against the
real 100 ms**: that depends on the runner's load (it failed on a CI runner once at 0.188 s; review A of pklnx/dokumentum-legacy#205, B4). The
production budget is pinned as a value (`MatchingBudget.production == .clock(.milliseconds(100))`); ordinary patterns
run under a 10 s clock (`generousBudget` in Kit, `testMatchingBudget` in Core, passed to the queue through
`ProcessingQueue(matchingBudget:)`); time-outs are tested with `.progressCallbacks` or with catastrophic inputs that
take seconds without the guard.
