# Share extension, scan and page cleanup

The share extension and its queue, the page cleanup engine, and scanning.
The other topics: [index.md](./index.md).

## Share extension and queue

On the iPhone, sharing a PDF or an image to Dokumentum (pklnx/dokumentum-legacy#4, part 4) goes through the app group
`group.space.pklnx.dokumentum`. **The extension never opens the store**: it copies each shared file into
the group's queue folder and closes, and the app imports the items at launch and on every activation.

- **The format** is `ShareQueue` (`DokumentumKit`, Foundation and the C library only, tested on Linux), the
  one piece both sides link. `ShareQueue/Items/<UUID>/` holds `payload` (the bytes, always under this name)
  and `item.json` (`version` 1, `originalFileName`, `typeIdentifier`, `createdAt`, `attempts`). The writer
  builds an item in `Incoming/<UUID>/` and renames the folder into `Items/` as its last step, so the reader
  never sees a half-written item; the app removes `Incoming/` leftovers older than a day. The file name is
  data, never a path: it only becomes the title, without path components and control characters (`../../x.pdf`
  gives "x"). An `item.json` of a newer version is left alone; an unreadable one moves to `Failed/`.
- **The extension** (`DokumentumShare/`) takes each attachment's PDF type, else its image type, through
  `loadFileRepresentation` (copied inside the call), else `loadDataRepresentation`. **A lent file that is not
  a regular file is not saved** (pklnx/dokumentum-legacy#87, the maintainer's decision on P1): when `ShareQueue` refuses it as
  `NotARegularFile` (a symbolic link, a folder, a FIFO, a socket or a device), there is no fallback to the
  data, so the extension never reads a link's target (Files lends a link as a link, for example one unpacked
  from a zip). **Once the lent file was opened, a failure does not fall back either** (pklnx/dokumentum-legacy#104, the maintainer's
  decision P1 = A): reading it or writing the queue (a full device, `EDQUOT`, `EIO`) throws `CopyFailed`, and
  the attachment is not saved, because the data would go to the same volume and loading it holds the whole
  file in the extension's memory. Only an attachment that lends no file, or a lent file that cannot be opened
  (gone, `ENOENT`, or `EACCES`), falls back to the data (`ShareQueue.fallsBackToData(afterFileError:)`). The
  order is `ShareQueue.saveAttachment`, tested in Kit; `ShareSaver` reaches the data only through it. It never
  decodes an image, so an attachment that offers only an image object is not saved. An attachment that is not
  saved makes the sheet show "This item cannot be saved" with OK. Otherwise it shows "Saving to Dokumentum…"
  and closes on its own. It does not log
  (`Log` lives in Core). Its strings are in its own catalog, `DokumentumShare/Localizable.xcstrings`.
  `check-project.py` holds it to linking exactly `DokumentumKit` and fails on the words `SwiftData` and
  `DokumentumCore` in its sources.
- **The app** (`ShareQueueImporter`, iOS only) reads `Items/` oldest first and imports each item through the
  app's one `DocumentImporter`. One run at a time: a launch also produces `.active`, and a request during a
  run queues exactly one more run. Before each import it counts an attempt in `item.json` (written
  atomically). **An item is removed only after its document was saved or the importer reported a
  duplicate**; a crash in between imports it again next time, which becomes a duplicate, and then it goes.
  A failure keeps the item; its third failure moves it to `Failed/`, which nothing empties, and the notice
  names it once. **Without room** (#61, [data-model.md](./data-model.md), "Room before a save"): an item the importer
  refuses for room (`.failed(.noRoom)`) stays, its attempt is given back (`ShareQueue.giveBackAttempt`, the same atomic
  rewrite of `item.json`), so a full disk never moves it to `Failed/`, and the run stops before the next item, which
  would meet the same disk. It is a kept entry of the run's report ("… was not imported yet: … It is kept and imported
  the next time you open Dokumentum after freeing up storage."; a run of kept entries only has the title "Not imported
  yet"), at every run that keeps it, and the next run with room imports it. `ImportReport.failures` leaves kept entries
  out (`ImportReport.kept` lists them), and the run's log counts them apart from the items moved to `Failed/`. If the
  give-back fails, the item keeps the usual limit: kept while attempts remain, moved to `Failed/` on its last one with
  the no-room line ("… was not imported: there is not enough free storage …"). Share-queue imports never select or
  open a document (PQ12); duplicates, kept items and items moved to `Failed/` appear as the usual import notice. A run that stays away from real data (`TestEnvironment.isIsolated`)
  and every `-UITestLocalStore` launch refuse the group container (`ArchiveStore.isLiveStorePath`), so unit tests
  and UI-test launches never touch the queue; tests pass a temporary folder.
- **Regular files only, opened once, no symbolic link from the item's folder down** (pklnx/dokumentum-legacy#85, pklnx/dokumentum-legacy#87). Every file is
  opened once (`O_NOFOLLOW`, `O_NONBLOCK`) and checked on the open descriptor (`fstat`); a symbolic link, a
  folder, a FIFO, a socket or a device throws `NotARegularFile`, a missing file `POSIXError(.ENOENT)`, and a
  link swapped in after the open is never followed. The extension copies a lent file from that descriptor with
  `read(2)` and `write(2)` through one 1 MiB buffer, so its memory stays bounded whatever the file's size (a
  150 MB share, pklnx/dokumentum-legacy#95); the app maps a payload copy-on-write from the descriptor (`MAP_PRIVATE`: a write to it
  never reaches the file), so a large item is not held in memory (pklnx/dokumentum-legacy#98). The mapping outlives the item's
  removal and keeps its disk space until released; a payload changed or truncated by another process while
  mapped may crash the app or give it bytes that differ from the file at the open, so that the hash, the PDF
  check and the stored bytes may disagree (it needs group write access; the attempt is counted first, so such
  an item ends in `Failed/`), and mapping relies on the group container having no `NSFileProtectionComplete`.
  Inside an item the app goes only through the descriptor of the item's folder, itself opened without
  following a link (`O_DIRECTORY`, `O_NOFOLLOW`): it reads `payload` and `item.json`, and counts an attempt
  with a new file written in full, synced and renamed over `item.json` in that folder (removed again if the
  rename fails). So an item folder swapped for a link is refused, and nothing is read or written through it.
  A linked `item.json` moves the item to `Failed/`, and an `Items/` entry is read only when it is a real
  folder. Not covered, by design: a symbolic link at `ShareQueue/` or `Items/` is followed (both are reached
  by path, our code creates them, and swapping them needs the same group access), so is one among the folders
  above a lent file (`/var` is a link to `/private/var`), and a hard link counts as a regular file. The item's
  name follows `ShareQueue.itemFileName`: the suggested name, else the lent file's, else the share's date and
  time; the type's extension is added only when the name has no PDF or image extension.
- **Signing.** Agents build the extension unsigned like the app; the simulator gets the group from the
  entitlements file. The app group on a device (both App IDs, the profiles) is the maintainer's (pklnx/dokumentum-legacy#4, M2 and M3).

## Page cleanup engine

Step 4 (pklnx/dokumentum-legacy#5, part 1, pklnx/dokumentum-legacy#110) adds the engine in `DokumentumCore/Cleanup`; the cleanup sheet (part 3, pklnx/dokumentum-legacy#112) builds
on it (see "Scan and cleanup").

- **An edit** (`PageEdit`) is applied in the photo's displayed orientation (EXIF applied when decoding), in
  this order: the perspective crop to four corners (`PageQuad`, normalised 0…1 from the top left,
  `CIPerspectiveCorrection`), the filter (`original`, `enhanced` = `CIDocumentEnhancer`, `grayscale` =
  saturation 0, `blackAndWhite` = enhanced, grey, `CIColorThresholdOtsu`), then clockwise quarter turns. One
  shared `CIContext` without cached intermediates.
- **Corner detection** (`VisionPageCornerDetector`): `VNDetectDocumentSegmentationRequest`, then
  `VNDetectRectanglesRequest` when the first answer is not accepted. Accepted: confidence at least 0.5, a
  convex quad, at least 10 % of the image. The segmentation request returns the whole image with confidence
  0 when there is no page (macOS). On the iOS simulator it does not work (the whole image with confidence 0,
  or wrong corners with confidence 0.97 for an empty desk, varying between runs, pklnx/dokumentum-legacy#110), so the simulator
  build uses the rectangle request only (`targetEnvironment(simulator)`). Tests assert accuracy, not which
  request answered; the one test of the segmentation request runs on macOS and is skipped (`Test.cancel` with
  the reason, not a failure) when it reports confidence 0.
- **The edited import** (`DocumentImporter.importEditedImages`): an `EditedImage` is one picked image with
  the pages it keeps (`EditedPage`: frame and edit; a multi-page TIFF can keep a page per frame). Pages are
  decoded, cleaned and drawn one at a time. A photo is decoded at `min(original, 2400 / longer side of the
  straightened page)`, so a cropped page keeps up to 2400 px on its longer side, then scaled to at most
  2400 px. The straightened page's size is the longer of the corners' opposite edges, not their bounding box,
  which is larger for a tilted page (pklnx/dokumentum-legacy#112, N2). ImageIO decodes a JPEG or HEIC at its full
  size, a half, a quarter or an eighth and scales from there, so a decode just above half a photo costs a full
  decode. A photo above 25 MP is therefore decoded at most at the largest of these fractions with at most 25 MP
  (a 48 MP photo at half, 4000 × 3000 px), and its small crops have fewer than 2400 px (pklnx/dokumentum-legacy#112, N1). Peak footprint
  of one page from a small crop of a 48 MP photo, measured on the build machine: JPEG 139 MiB, HEIC 169 MiB (decoding
  in full: 551 MiB for the JPEG); a 24 MP iPhone photo is decoded in full (JPEG 282 MiB, HEIC 106 MiB). **The duplicate hash is the photo import's:** the original bytes of each image that keeps a page,
  once per image, in order; the edits do not enter it. So the same photos are a duplicate whatever the edits,
  and a TIFF split into frames hashes like `importImages` of the file. An image whose pages were all removed
  leaves the hash.
- **Priority of the decode** (pklnx/dokumentum-legacy#73, #16). `DocumentImporter` builds the PDF through `ImageCoding.atDefaultQuality`
  (a default-QoS thread, the caller suspended meanwhile). ImageIO waits on threads of its own at the default class
  or none; a task started from a tap, or a test, runs at user-initiated, and the Thread Performance Checker
  reported that wait as a priority inversion at `ImageCoding.swift` (HEIC: a lower class; other formats: no
  class). It shows as a runtime warning in the result bundle of the macOS run (`xcresulttool get test-results
  summary`, `runtimeWarnings`), not as a test failure; the Default plan has none now. The other `ImageCoding`
  callers (cleanup previews, scan encoding) showed none there and are unchanged.
- **Rendered test pages** (`TestPage` in `DokumentumCoreTestSupport`): an A4 page with a black marker at the
  top left, a red band at the top right and grey text bars, optionally on tinted paper with a shadow gradient,
  and `TestPage.photographed`, the page warped onto a dark desk at known corners (optionally with EXIF
  orientation 6). `TestPixels.rgb` samples a `CGImage`.

## Scan and cleanup

Step 4 (pklnx/dokumentum-legacy#5): the document scanner on the iPhone (part 2, pklnx/dokumentum-legacy#111) and the photo cleanup on both devices (part 3,
pklnx/dokumentum-legacy#112), both on the engine above and the one `DocumentImporter`.

- **Scanner (iPhone).** "+" → **Scan…** opens VisionKit's `VNDocumentCameraViewController` full screen; it is
  in the menu only where `VNDocumentCameraViewController.isSupported` (`ScanAvailability`; never the simulator
  or the Mac). VisionKit does its own edges, filters, retake and page delete, so a scan has no cleanup of ours.
  `DocumentScannerView` only forwards the camera's three ends; `CameraScan` wraps the scan behind the
  `ScannedPages` seam; `ScanEncoder` encodes the pages (JPEG 0.9, at most 2400 px) one at a time off the main
  actor; `ImportController.importScan` imports them as one `.scan` document, "Scan <date, time>", which opens.
  The camera text is `NSCameraUsageDescription` in `Config/Info-iOS.plist`, German in
  `Dokumentum/InfoPlist.xcstrings` (`check-project.py` requires it there and refuses it as a build setting).
- **Cleanup (iPhone and Mac).** Photos picked with "+" → **Photos…** open the cleanup sheet
  (`PhotoCleanupView`, `PhotoCleanupModel`) instead of importing at once; files, drops, the share extension and
  scans have none (maintainer decision P2). A page per photo, a page per frame of a multi-page TIFF. Each page
  starts with the full photo and the **Enhanced** filter; the detected edges replace the full photo when they
  arrive, unless the user set the corners first (P3). Rotate turns clockwise only; there is no reordering.
  *Save* imports the kept pages through `importEditedImages` ("Photo <date, time>", opened; duplicates by the
  original bytes, P7); *Cancel* imports nothing. Only these two buttons close the sheet.
- **One detection at a time.** One task decodes a page at 1600 px, makes its 240 px thumbnail, detects
  (`VisionPageCornerDetector`) and lets the image go, the selected page first, then the others in order. Save
  and Cancel cancel it; a page still waiting for its detection is saved with the edit it has then (the full
  page), so Save never waits for Vision. Previews (1600 px) are kept only for the selected page and its
  neighbours, plus the selected one with its filter. One preview read at a time: each preview task first awaits
  the task it replaces and checks for cancellation before every read, so however fast the selection changes, the
  tasks in between end without reading. The cleanup's reads and decodes run in `ImageCoding.atDefaultQuality`.
- **Picked photos wait on disk** (pklnx/dokumentum-legacy#73, item 2). `importPhotos` loads the picked photos one after another
  (`loadData()`, `.current`: the same bytes and the same hash as before), and stages each to
  `<tmp>/PhotoImport/<UUID>/<i>` off the main actor (`PhotoStaging.stage`, `StagingFolder`) before it loads the
  next; the photo's pages and sizes come from the bytes it has, so no file is read back. A photo whose file cannot
  be written is left out and counted like one Photos does not hand over; a pick whose folder cannot be created is
  one "could not be read" failure. While a pick loads, "Photos…" is disabled and a second pick is refused
  (`isLoadingPhotos`); a cancelled pick stops before the next photo. The cleanup reads a photo only to decode a
  page, and Save reads each kept photo twice, once for the hash (`ContentHash.sha256(concatenating:)` over the
  sources, bit-identical to the hash over the joined bytes, so earlier photo imports are still duplicates) and once
  for the build (`PDFBuilder` lets the previous photo go before it reads the next). A photo that cannot be read for
  the hash fails the import ("could not be read"); one that cannot be read for the build is left out and counted.
  **The bound:** the picked photos' bytes in memory no longer grow with the selection: one photo while they load,
  at most two while the cleanup is open (one detection read, one preview read; none while it is idle), one at Save
  (for the length of one decode right after Save, a cleanup read that Save stopped can still finish, so three for
  that moment).
- **The PDF is built into a file** (pklnx/dokumentum-legacy#451). Every image import (Photos, image files, drops, the share queue, scans)
  builds its PDF into `<tmp>/PDFBuild/<UUID>/document.pdf` (`DocumentImporter`, a `StagingFolder` per import) with
  the app's own writer (`PDFWriter`): each page's JPEG goes to the file as it is built, and only the objects' offsets
  stay in memory. Quartz's PDF context is not used because it keeps every drawn image until it closes the PDF, into
  memory or into a file alike. PDFKit checks the PDF from the file, and the store gets the file as a mapped `Data`
  (`.alwaysMapped`); Core Data writes its own copy for the external storage without a copy in memory. **The Save
  peak no longer grows with the page count.** Probe on the build machine (macOS 27, an optimised build, 2400 × 1800 px
  photo-like pages at JPEG 0.72, about 0.8 MB each; growth of the lifetime peak footprint over the start, through the
  build, PDFKit's check and the save into an on-disk store): Quartz into `NSMutableData` (before pklnx/dokumentum-legacy#451) 256 MiB for
  100 pages and 1,176 MiB for 500; Quartz into a file 132 and 444 MiB; the own writer 37 and 39 MiB (most of it the
  probe's own page generator). The written file is the same PDF as before for a reader: one JPEG image per page
  (`/DCTDecode`, the JPEG's ICC profile), the same page boxes, the catalog and page keys `TextLayer` accepts. A page
  whose JPEG encode fails is drawn into 8-bit sRGB and encoded once more; only when that fails too is it left out and
  counted (Quartz drew it uncompressed). A build folder that cannot be made, a write that fails (a full disk) or a
  file that cannot be mapped is "could not be saved in the archive", and nothing is stored.
- **What still grows** with the page count. A 240 px thumbnail per page while the cleanup is open: 240 × 180 × 4 =
  172,800 bytes for a 4:3 photo (at most 230,400 for a square one), 86.4 MB for 500 pages. They get no bound: they
  are cleared before the import (`closeCleanupForSave`), so they are not part of the Save peak, and 86 MB is a few
  percent of an iPhone's foreground limit (Apple publishes none; public measurements put it at about 2–3 GB on 4–6 GB
  devices). If a device shows a need, the cheap bound is a thumbnail kept as JPEG data and decoded for display.
  **Processing**, a few seconds after Save, no longer grows with the page count on this device (#44): the import
  hands it its build file (a hard link, "The hand-off" in [processing.md](./processing.md)), which the queue maps,
  and the text layer is drawn and joined in chunks. Only the fallbacks (a document from another device, one taken
  over, one imported before #44, a "Try again", a hand-off that could not be made) still load the stored PDF in
  full, one heap copy.
- **Disk while saving.** The staged photos of the pick, the build file (the PDF's size) and the store's external copy
  (the PDF's size again), until the build folder goes right after the save: for 500 photos of 4.9 MB about 2.5 GB
  plus twice about 400 MB. The build folder goes when its import ends, whatever the outcome; leftovers of a crash go
  at launch, under the same rule as the pick's folders below. The hand-off is a hard link to the build file, so it
  costs no space while the build folder exists and keeps the build file's blocks after it goes: one more copy of the
  PDF on disk until processing has written its text (a copy only when the link fails, and only with room for it,
  the store's copy and 64 MiB: "The hand-off" in [processing.md](./processing.md)). It is not backed up.
- **When the pick's folder goes.** Save removes it once its import returned, whatever the outcome; Cancel, a pick
  in which no photo arrives or none can be read, and a cancelled pick remove it at once, off the main actor. Every
  staged file holds its folder (`StagingFolder`'s `deinit`), so a folder whose pick ended in any other way goes
  with its last reference. Leftovers of a crash or a kill are removed at launch (`DokumentumApp`'s `init`), but only
  where the temporary folder is the app's own: on iOS, and on a sandboxed Mac (`APP_SANDBOX_CONTAINER_ID`). The
  unsigned Mac build (local runs, tests, the pre-merge gate) has no sandbox: its temporary folder is the user's,
  shared with every other Dokumentum process on the machine, so the launch removes nothing there.
- **Geometry.** The large page shows the whole photo **turned by the edit's quarter turns**, as Save gives it,
  with the outline and four handles (44 pt hit areas; VoiceOver: "Top left corner" and so on, named by where
  they show, with an adjustable action that moves the corner by 2 % outwards or inwards). The corners stay in
  the unturned photo's normalised coordinates; `QuadGeometry` maps a view point through the aspect fit and the
  turns. A corner move goes through `PageQuad`'s `init` (clamped to the photo) and is refused when the page
  would not be convex.
- **Launch arguments** (Debug builds, in-memory store only): `-UITestScanSynthetic YES` puts **Scan…** in the
  menu also in the simulator and imports two rendered pages instead of opening the camera;
  `-UITestCleanupSynthetic YES` makes **Photos…** open the cleanup with two rendered photographed pages
  (`SyntheticPhotographedPage`) instead of the Photos picker.
- **What the tests cover.** `PhotoCleanupModelTests` (stub detector, rendered pages: one detection at a time,
  selected first, Save with a pending detection, Cancel, user corners kept, previews; at most two photos' bytes
  while the cleanup is open, also under rapid selection changes, none while idle), `QuadGeometryTests`
  (fit, letterbox, quarter turns, clamping, convexity), `ImportControllerTests` (photos open the cleanup; Save
  imports; left-out counting; the photos loaded and staged one after another, never written on the main thread;
  the pick's folder removed on every end; a second pick refused while one loads; a photo that cannot be staged; a
  cancelled pick), `StagingFolderTests` (the folder goes with its last reference; leftovers removed only where the
  temporary folder is the app's own, also those of the PDF build), `DocumentImporterEditedImageTests` (Save reads one
  photo at a time, a photo that cannot be read at Save, a staged pick is a duplicate of the same photos in memory),
  `ContentHashTests` (the hash over sources). The PDF build (pklnx/dokumentum-legacy#451): `PDFWriterTests` (pages go to the file as they
  come; the file renders like Quartz's from the same JPEGs, sRGB, portrait, Display P3, gray and CMYK input, with
  the allowed catalog and page keys; the file's structure, checked byte by byte by `PDFStructureCheck` without PDFKit,
  which repairs broken offsets and lengths), `PDFBuilderTests` (pages go to the file as they are built, at most one
  JPEG alive; a page that cannot be encoded is retried as 8-bit sRGB, then left out and counted),
  `DocumentImporterImageTests` (the store gets the build file mapped, not a copy in memory; the build folder goes on
  every end; a build that cannot be written stores nothing). **What these tests cannot see** is memory a framework
  keeps for itself (Quartz kept its own copies of the drawn images while the caller's bytes were long gone); the
  structural check catches a builder back on Quartz by the file's format, and the figures above are the evidence for
  the bound. Byte counts are seen through tracked `Data` (`ByteTracker`, in Core's tests and the app's) whose
  deallocator records when the last reference goes. Every test that reaches `importPhotos` stages under a temporary
  root (`TestStagingRoot`), never `<tmp>/PhotoImport`, and every `DocumentImporter` in a test builds under a
  temporary root (`TestSupport.makeBuildRoot()`, `TestStagingRoot.build`), never `<tmp>/PDFBuild`;
  `ScanImportTests` (the scanner behind its seam), and the UI test
  `ScanSmokeTests.testScanAndCleanupLandInInbox`: on the iPhone "+" → Scan… → Inbox, then on both devices
  "+" → Photos… → the sheet with two pages and handles, rotate page 1, remove page 2, Save → one "Photo …"
  document. `ImportSmokeTests` on the iPhone opens the real Photos picker from "+" → Photos…
  (`import.menu` stops being hittable), takes `2-photos-picker`, closes it by its close button (labels by language)
  and finds `import.menu` hittable again; it picks nothing, so it depends on neither the simulator's photos nor
  Apple's private cell identifier (pklnx/dokumentum-legacy#73, part 2). The pick → cleanup → Save flow is covered on both devices by
  `ScanSmokeTests` through `-UITestCleanupSynthetic`; the real pick (that the picker hands over the photos in the
  numbered order, and a large pick) is on the collected acceptance, #41.
- **Only the device check covers** (pklnx/dokumentum-legacy#5, M2): the real camera, its permission prompt and denied access, a real
  multi-page scan; the cleanup on a real photo of a letter (detection with glare, folds, a white table),
  dragging the handles with a finger and with the Mac's pointer, and VoiceOver on the handles.
