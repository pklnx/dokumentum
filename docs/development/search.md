# Search

The search index, the indexer, the benchmark and the search field.
The other topics: [index.md](./index.md).

## Search

Step 6 (pklnx/dokumentum-legacy#7). Part 1 (pklnx/dokumentum-legacy#121) adds the index and its rules in `DokumentumKit/Search`, Foundation only, so
`kit-linux` runs every test of it. Part 2 (pklnx/dokumentum-legacy#122) adds the indexer that builds and updates it and the
benchmark (`DokumentumCore/Search`); part 3 (pklnx/dokumentum-legacy#123) adds the search field in the library (see "The search field"
below).

- **Normalisation** (`SearchNormalizer.normalizedWord`): NFKC, then Foundation's case, diacritic and width
  folding with `locale: nil` (the device language never changes a result), then a table for what folding
  leaves alone (æ → ae, œ → oe, ø → o, ł → l, đ → d, þ → th, ß/ẞ → ss), then NFC, so equal words have equal
  bytes. İ, I and i become `i`; the dotless ı stays `ı`. The tests pin the outputs.
- **Words** (`SearchTokenizer`): maximal runs of letters, digits and combining marks; everything else
  separates (hyphen, U+2011, slash, apostrophe, the form feed between pages). "12.03.2024" is three words. A
  hyphen (`-`, U+2010 or a soft hyphen) at a line end joins the word only before a lowercase letter
  ("Steuer-\nbescheid" → `steuerbescheid`, "Kfz-\nSteuer" stays two). The line end may also be a form feed (a
  page end), alone or with one line break before or after it ("Steuer-\fbescheid", "Steuer-\n\fbescheid" and
  "Steuer-\f\nbescheid" → `steuerbescheid`); two line breaks or two form feeds separate. A soft hyphen inside a
  word is removed ("Steuer\u{AD}bescheid" → `steuerbescheid`). Plain ASCII words are only lowercased;
  other words are normalised once per distinct form (`SearchNormalizer.Cache`, kept until `mergeOverflow`).
- **Matching** (P1): every term of a query must match, each in any field. A term matches a word that starts
  with it; from 4 characters (`SearchIndex.infixMinimumLength`) also one that contains it. The 4 counts
  the characters of the word as typed (not bytes: `θην` does not find "Αθήνα"), and it holds for every
  alternative form (`SearchTerm.allowsInfix`), so "Mül" does not infix-match "Schmueller" through `muel`. An
  alternative also needs 4 characters of its own, so "muel" does not infix-match "Formular" through `mul`
  (pklnx/dokumentum-legacy#132). The trade-off: "muel" also no longer finds "Schmüller" (indexed `schmuller`) by infix; it still finds
  "Schmueller", "Mueller", "Müller" and "Müll", and "Müll"/"muell" infix-match "Schmüller". Transcriptions: the
  index also stores the *a/o/u* form of every word with *ae/oe/ue* (`mueller` → also `muller`; a side effect is
  `steuer` → also `steur`); a query term also tries its *a/o/u* form and, typed with ä/ö/ü, its *ae/oe/ue*
  form. So "Müller", "Mueller" and "muller" find each other in every direction.
- **`SearchIndex`** (a value type): `setMetadata(_:for:)` (title, correspondent, type, tag display paths and the notes
  (pklnx/dokumentum-legacy#14, part 2) as `SearchFields`, so a note's words are found as a title's are; equal fields are skipped and it returns `false`), `setText(_:for:)` (replaces the previous
  text), `remove(_:)`, `mergeOverflow()`, `search(_:)`/`matches(_:)` (a set of `instanceID`s, trashed
  documents included), `statistics`. Inside: postings per token, a forward index per document and field, a
  sorted vocabulary for prefixes, a `\0`-separated vocabulary buffer scanned with `memchr`/`memcmp` for
  infixes, and an unsorted overflow for tokens new since the last merge. The index merges the overflow
  itself when it holds more than `max(2,000, a quarter of the sorted vocabulary)` tokens; the owner calls
  `mergeOverflow()` at the end of each batch of updates. Tokens without postings are dropped at a merge.
- **`LibrarySearch`**: text, filter tokens (`SearchToken`: tag with subtree, correspondent, type, Inbox) and
  scope (`SearchScope`: the sidebar's selection or All Documents). `apply` keeps the list order; the scope
  alone decides trashed or not, and tokens use `LibrarySelection.matchesIgnoringTrash`, so "Trash + Tag:
  Steuer" lists the trashed documents tagged Steuer. A text of punctuation only is no text. `suggestions`
  offers tags, correspondents, types and the Inbox (never in the Trash) whose name has a word starting with
  each term, tags first, at most 8.
- **`DocumentSearching`**: what the library calls (`search`, `state`, and `updates()`, one stream per
  subscriber); the indexer of part 2 conforms, and an FTS5 index would conform unchanged.
- **`SyntheticCorpus`**: a seeded archive (SplitMix64, integer arithmetic only, the same on every platform;
  a test pins its checksum) with the plan's distribution of 1 to 100 pages, 10 % Inbox, 1 % trashed, 40 tags
  on two levels, 60 correspondents, 12 types, and three texts at the 500,000-byte cap. Texts are made on
  demand (`text(of:)`). 5,000 documents are about 37 MB of text, 324,000 tokens and 2.2 million postings.
- **Measured** on the build machine, not asserted in any test: building the index over 5,000 synthetic
  documents takes 1.4 s optimised and 7.7 s unoptimised; the slowest of 24 queries × 5 runs takes 2.3 ms
  optimised and 14 ms unoptimised. The device measurement is part 2's benchmark.

### The indexer

- **`SearchIndexer`** (Core) is a plain actor that makes its own `ModelContext`s on the app's container,
  as `ProcessingQueue` does, and only reads. `DokumentumApp` creates one for every store, in-memory ones
  included (`start(storeChanges:)` with the shared `StoreChangeObserver`'s stream, `nil` in memory), and
  every window's `LibraryModel` subscribes to it (`observeSearchIndex()`, `searchIndexState`; the search
  field of part 3 queries it).
- **Build** at launch, in this order: the newest history token; the metadata of every document through
  the light list query (`StoreLibrarySource.read`, no text, no blob), so titles and names are found at
  once; the texts, from the text rows' identifiers, in batches of 1 MB of text, each batch one actor call
  that reads rows by identifier in groups of 25 with a fresh context per group (queries wait for one
  batch at most, and at most 25 rows are in memory); then the history since the step-1 token and the
  metadata again, so nothing saved during the build is missed; then `.ready`. Each batch yields
  `.building(indexed:total:)`.
- **Updates** start after `.ready`; events that come during the build leave one pending event. Each update reads
  the history, the changed text rows and the metadata **off the actor**, in fresh contexts, and then applies them
  in one actor call (pklnx/dokumentum-legacy#132, N-d), so a query typed while the processing queue writes texts waits only for that
  call: about 2 ms for the metadata compare of 5,000 documents in a Debug build on the Mac (`setMetadata` with equal
  fields, measured for pklnx/dokumentum-legacy#123), plus tokenising the changed texts. Events:
  `ModelContext.didSave` of any context of the container at once, and the shared observer's debounced
  stream (remote changes the mirroring saves, the end of each CloudKit import of its own store). On each event:
  - **texts** through SwiftData's persistent history since the indexer's token (`StoreSearchHistory`):
    a `DocumentText` inserted or updated in `extractedText` or `document` (a relink), or a `Document`
    updated in `text`, is read again by key and its document's text replaced; a deleted text clears it.
    An unlinked text is indexed once its link arrives. The history records another container's saves on
    the same file (as the mirroring writes) and works for in-memory stores;
  - **metadata** by re-reading the list query; `SearchIndex.setMetadata` skips equal fields, so a tag
    rename, a merge, a classification or a trash move re-tokenises only the documents it changed;
    documents that are gone are removed.
- **History errors:** an expired token (`SwiftDataError.historyTokenExpired`) rebuilds. Any other error
  is logged once per code; the first one of a launch rebuilds, later ones keep the index and the token,
  and the next event reads the history again.
- **Failed text reads** (pklnx/dokumentum-legacy#132, N-c): a text row whose read fails keeps what is indexed for it and goes into a
  retry set (held with the index, so a rebuild starts without it); the token still advances, since re-reading
  the history would repeat every other change. The next history read reads the set's rows again by key, before
  the new changes. A group of 25 whose read fails is read again row by row, so only the rows that really fail
  stay; a row leaves the set when it is read, gone or deleted (a deleted row is not read). Documents whose relinked text could not be read
  are kept and retried the same way, and the build's failed groups are read again in its last history read.
  Each error code is logged once. A row that keeps failing costs one failed read per event; with no further
  event (a save or a remote change) the retry waits, as the history does.
- **Rebuild:** a fresh index is built aside through the same steps while the old one answers queries
  (state `.building`), then replaces it in one assignment. Until then both are in memory: about 2 × 66 MB
  for 5,000 documents (the plan review's measurement R-b on the Mac).
- **`updates()`** returns a new stream per call (one per subscriber, newest state only), like
  `StoreChangeObserver.changes()`. It yields after each batch, each applied event and each rebuild.
- **Copies sharing an `instanceID`** (pklnx/dokumentum-legacy#344, part 1b-R of #32, review B2): the metadata is the **pick's**
  (`StoreLibrarySource.read` collapses the list, `SearchStoreReader.metadata` reads it), and the text indexed is that of the
  **owner**, the pick (`CopyOrder.pick`: the later `modifiedAt` in whole milliseconds, then a row with a token, then the
  smaller token) **among the copies that link a text row**. This is the index's own blob fallback, and a **narrow** one: the
  importer links a text row at import (with the default empty text), so almost every copy links a text, and the fallback
  covers only a text row that has **not arrived** yet. It does not step over a copy whose text is empty; the loaders do
  (`DocumentTextLoader` and the Spotlight contents fall back on an empty text too, [sync-repair.md](./sync-repair.md)).
  Read the owner rule as "the copy that links a text", never as "the copy that has text". `Contents.owners` stores the
  owner's text row with its copy's `modifiedAt` and token, compared by the same key as the pick; **the existing owner wins a
  tie**, because the index has no fetch order, so for legacy rows without tokens that tie on `modifiedAt` the index may
  differ from the readers (with tokens on both copies the comparison is strict, and the running index and a rebuild agree
  whenever the stored key is current).
  **The owner is decided again** when it can have changed, because the pick reads `modifiedAt`, which changes with every
  edit, where the old key (`createdAt`) never did:
  - a `Document` update that lists `modifiedAt` or `tiebreaker` (`TextChange.documentCopies`; the editor, the move, the
    restore and the repair `touch` each save one, `CopyWriterHistoryTests`; a processing write lists only
    `processingStateRaw` and names nothing);
  - a **deleted owning text row** (the gap N6 of pklnx/dokumentum-legacy#339 closed: before, the other copy's text was indexed only at the next
    launch; the purge of a trashed pick makes it visible, [data-model.md](./data-model.md)); the purge deletes the owning
    `Document` and its text goes by the cascade (`thePurgeOfTheOwningDocumentIndexesTheOtherCopysTextAtOnce`).

  Both lead to a **light read** (`SearchStoreReader.ownerChoices`): the `Document` rows of that `instanceID` with their text
  link (`text?.persistentModelID`), **never a text row**, in groups of 500. If the pick among the linking copies is the text
  row that already is the owner, only the stored key is refreshed; **a text row is read only when the owning row changes**.
  So an edit of a document without copies, an edit of the owner, and a repair merge that touches 300 to 1,500 documents read
  no text row. **Which test pins what:** `SearchIndexerSQLTests` pins the SQL of `ownerChoices` alone (it names no text, file
  or thumbnail row); the spy tests of `SearchIndexerOwnerTests` pin "no text read on an edit" (the edit of the owner, the
  edit without copies, the merge of 300 documents). A failed light read goes into the retry set and is read
  again with the next history read. **The rows of an `instanceID` that has a decision follow it** instead of comparing with
  the stored key, which can be stale. **Not verified:** which attributes the real CloudKit mirroring lists for a remote
  update (the Sync lab's search probe checks it, #41). If it lists `modifiedAt` on other remote updates, the light read
  runs more often and still reads no text. **If it lists `modifiedAt` less often**, a remote edit that moves the pick leaves
  the index on the old copy's text until the next launch, because no event reaches the light read (delta N10). **Not decided
  again:** an owning text that is unlinked, not deleted (a remote delete can arrive as a nullify first), clears the owner
  without a new decision, and the other copy's text is indexed at the next launch. Copies exist only until the dedupe (#32).
- **Memory:** the index of 5,000 synthetic documents (37 MB of text) costs about 66 MB of
  `phys_footprint` on the Mac (R-b); the benchmark reports the figure of the device it runs on.
- **Tests:** `SearchIndexerTests` (build, a later text write, metadata edits, an early text linked later,
  a change during the build, two subscribers, a persistent history error, a query answered while an update's
  history read is held), `SearchIndexerRetryTests` (a failed text read found after the next event, a failing
  row that does not hold its group, a failed read during the build, a failed relink read, a deleted retry row),
  `SearchIndexerRemoteTests`
  (another container's write with the remote change, an expired history with the rebuild swap) and
  `SearchIndexerSQLTests` (`swift test` only: the metadata read names no large table; an update reads the
  changed text row by key; the owner decision reads no text, file or thumbnail row) and `SearchIndexerOwnerTests` (the
  owner follows the pick after an edit with no text change, a `modifiedAt` that drops below the other copy's, a deleted
  owning text, a merge of 300 documents that reads no text row, a legacy tie, a failed light read retried).

### The benchmark

- **`SearchBenchmark`** (Core) opens its own in-memory container (never the app's store), writes a
  `SyntheticCorpus` into it through the real models, builds the index with the real `SearchIndexer`, and
  runs `SearchBenchmark.queries` (30) 5 times each through the library's path: `search`, then
  `LibrarySearch.apply` over the library's snapshot, timed on the main actor from the call to the
  ordered list. The report (text and JSON) has per query the median and the maximum and the hits, the
  overall maximum (**pass: under 200 ms**), the build times, the index's size, and `phys_footprint`
  before and after the build and its delta. The runner and the corpus are in the packages without a
  condition; the app's entry points are under `#if DEBUG || SEARCH_BENCHMARK`.
- `SearchBenchmarkTests` runs it with 300 documents and checks the report and every hit count against
  an index built straight from the corpus. **No time assertion.**
- **Debug app:** the launch argument `-SearchBenchmark <count>` (1…20,000; missing or out of range is
  5,000) opens an empty in-memory store (`SearchBenchmarkArgument`, so no repair, processing or real
  index runs beside it) and shows the benchmark over the library: progress, then the report with
  **Copy**. It logs the summary (`Log.search`) and writes `SearchBenchmark.json` to the app's temporary
  folder. On the Mac also **Debug › Run Search Benchmark** (5,000 documents, on its own store too).
- **In the simulator:**

  ```sh
  xcrun simctl install <device> <DerivedData>/Build/Products/Debug-iphonesimulator/Dokumentum.app
  xcrun simctl launch <device> space.pklnx.Dokumentum -SearchBenchmark 5000
  # when the report shows:
  cat "$(xcrun simctl get_app_container <device> space.pklnx.Dokumentum data)/tmp/SearchBenchmark.json"
  ```
- **On the iPhone (M1 of pklnx/dokumentum-legacy#7):** a Debug build from Xcode with `-SearchBenchmark 5000` under Edit Scheme ›
  Run › Arguments; wait for the report (writing the corpus plus 20–40 s of indexing are normal in Debug),
  tap Copy and paste it into a comment on pklnx/dokumentum-legacy#7. Pass: the overall max under 200 ms.
- **Release measurement (T12)**, only if a Debug run misses: locally and uncommitted, (1) add
  `SWIFT_ACTIVE_COMPILATION_CONDITIONS[config=Release] = $(inherited) SEARCH_BENCHMARK` to
  `Config/Project.xcconfig`; (2) Edit Scheme › Run › Info: Build Configuration **Release**, Arguments
  `-SearchBenchmark 5000`; (3) run on the iPhone and copy the report; (4) revert both
  (`git checkout Config/Project.xcconfig`, the scheme back to Debug). If Release misses too, the plan's
  contingency is an FTS5 index behind `DocumentSearching` (T13).
- **M2 of pklnx/dokumentum-legacy#7** checks on two devices that the mirroring's imports reach the history: a word imported on
  the Mac is found on the iPhone, without relaunching it, once its text was processed.

### The search field

Part 3 (pklnx/dokumentum-legacy#123), in `DocumentListView` and `LibraryModel`:

- **Field:** `.searchable` on the list column, prompt "Search". On the iPhone it sits in the list's navigation
  bar (`navigationBarDrawer`, always shown); on the Mac in the window's toolbar. The Mac's **Edit › Find… (⌘F)**
  (`LibraryCommands`) puts the focus into it (`LibraryModel.focusSearch`, `.searchFocused`): `.searchable` adds no
  Find item and does not answer ⌘F by itself (measured on macOS 27). `SearchSmokeTests` checks that the menu bar
  has exactly one Find item (by title, in English or German) and that ⌘F focuses the field.
- **Query:** each change of the text runs `DocumentSearching.search` at once, no debounce (T10); each query has a
  generation, and an answer that comes after a newer query started is dropped. Until the answer comes the list
  keeps the previous result. Each `updates()` element of the index runs the active query again. The result goes
  through `LibrarySearch.apply`: the usual rows in the usual order (P4).
- **Scope** (`.searchScopes`, shown while the search is presented): the selected list's name or All Documents;
  none while All Documents is the list. The scope applies only to an active search; an empty field shows the
  selected list. On the Mac the segments carry `search.scope.selection`/`search.scope.all`; the iPhone's scope bar
  is a system segmented control (`scopeBar`) whose segments keep only their titles.
- **Chips** (`SearchToken`, `SearchTokenLabel`): suggested while typing through `.searchSuggestions` with
  `.searchCompletion(token)` ("Tag: Auto › Golf", "Correspondent: …", "Type: …", "Inbox", "Favorites" (pklnx/dokumentum-legacy#14, part
  3); not `suggestedTokens`, which the Mac does not show). Picking one drops the words typed for it. Chips combine
  with each other and the text; they work in the Trash, which offers no Inbox or Favorites chip.
- **Archive serial numbers** (pklnx/dokumentum-legacy#14, part 3): "42", "0042", "ASN 42" and "asn42" find the document with ASN 42; a text
  with the "ASN" prefix matches by the number only (`LibrarySearch.textMatches`; "Favorites and archive serial
  numbers" in [library-ui.md](./library-ui.md)). A chip whose record is gone is dropped at the next
  read.
- **Empty result:** "No Results for “x”" (or "No Results" for chips alone), `search.empty`; the Mac's
  `PlaceholderView`, the iPhone's `ContentUnavailableView`.
- **Indexing line:** "Indexing texts… 12 of 40" (`search.indexing`) over the results while the index is
  `.building` and a search is active (P5). In the primary colour on the list's background; the Mac uses 15 pt
  semibold (`.title3`), because the audit failed the line at 10 pt medium in dark mode ("not high enough unless font
  size is larger") and at 13 pt medium and semibold in light mode, although its pixels measure 14.94:1.
  `SearchSmokeTests` also measures its contrast from its pixels (`assertTextContrast`).
- **Sidebar (P7):** the search stays when another list is chosen on the Mac. On the iPhone it ends when the
  stack goes back to the sidebar (`selection` becomes `nil`).
- **`-UITestHoldSearchIndex YES`** (Debug, in-memory stores only): the index stops after its first text batch and
  stays `.building`, so `SearchSmokeTests` sees and audits the indexing line; the sample texts all fit in that
  batch.
- **Tests:** `LibraryModelSearchTests` (text and scope, chips incl. the Trash, generations, index updates, the
  indexing line, the sidebar) and `SearchSmokeTests` (UISmoke, iPhone and Mac: a word from one text, the scope,
  a chip, ⌘F and a sidebar change on the Mac; audited).
