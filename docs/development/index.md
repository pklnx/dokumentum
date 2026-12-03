# Development

How to work on Dokumentum. Product and architecture: [plan.md](./plan.md). TestFlight releases, the CloudKit
Production deploy and the device checklist: [release.md](./release.md). The backup's folder format:
[archive-format.md](./archive-format.md).
Workflow, roles and review rules: `CLAUDE.md` and
[`process.md`](./process.md).

The development docs are split by topic (pklnx/dokumentum-legacy#292). This page only says which file holds what: read the one file your
work concerns, not all of them. Each file describes what exists now and grows with the steps. A reference such as
`docs/development/testing.md`, "Waiting in tests" names the file and the section or the bold paragraph lead in it.

| File | About | Sections and leads to cite |
|---|---|---|
| [setup.md](./setup.md) | Where work runs, the development Mac, the Xcode project and the packages, building and testing, and the Swift toolchain in a cloud session. | Where work runs; Setup on the development Mac; The project; Build and test; Swift toolchain in a cloud session |
| [testing.md](./testing.md) | How tests wait: for signals, never for time; temporary folders, defaults suites, the pre-merge run. | Waiting in tests; Temporary folders; Defaults suites; The pre-merge run |
| [data-model.md](./data-model.md) | The schema versions, the store, the list query, the automatic purge, and the CloudKit rules. | Data model and sync; The automatic purge |
| [sync-repair.md](./sync-repair.md) | The sync status, the repair, concurrent saves and copied records. | The sync status; The repair; Concurrent saves; Copies sharing an `instanceID`; Metadata copies |
| [sync.md](./sync.md) | Across devices: the trash and its retention, the Debug Sync lab and "Export state", the two-device protocol (runs 1 and 2), its results and the known behaviour between the iPhone and the Mac. | The trash and its retention; The Sync lab; Running the protocol; Run 1, short form; Run 2; Results |
| [processing.md](./processing.md) | The processing queue with OCR, detection and classification. | The processing queue |
| [matching.md](./matching.md) | Rules on tags, correspondents and document types. | Matching rules |
| [library-ui.md](./library-ui.md) | The library window: the source seam, settings, notes, favorites, fixtures, menus, the trash and saved views. | Library UI; Settings; Saved views in the window; The trash in the window |
| [ui-tests.md](./ui-tests.md) | Accessibility identifiers and audits, and evidence screenshots. | Accessibility; Evidence screenshots |
| [deadlines.md](./deadlines.md) | Deadlines, due-date suggestions and reminders. | Deadlines; Reminders |
| [look.md](./look.md) | The app icon, the accent colour and the assets. | Look |
| [capture.md](./capture.md) | The share extension and its queue, the page cleanup engine, and scanning. | Share extension and queue; Page cleanup engine; Scan and cleanup |
| [search.md](./search.md) | The search index, the indexer, the benchmark and the search field. | Search; The indexer; The benchmark; The search field |
| [spotlight.md](./spotlight.md) | Spotlight indexing, opening a document from outside, and the App Intents. | Spotlight; Shortcuts |
| [backup.md](./backup.md) | The archive export and import; the folder format itself is in [archive-format.md](./archive-format.md). | Backup export; Backup import |
| [checks.md](./checks.md) | The logging rules, the Linux checks, the pre-merge gate, Xcode Cloud, the release gate and the secret scan. | Logging; Checks; Issue references; The pre-merge gate; Xcode Cloud; Secret scan |

A new section goes into the topic file it belongs to, or into a new file with a row here; this page holds no content
of its own.
