import DokumentumCore
import DokumentumKit
import SwiftData
import SwiftUI

#if os(macOS)
    import AppKit
#endif

@main
struct DokumentumApp: App {
    /// Finds the root view in UI tests, independent of the language.
    nonisolated static let rootIdentifier = "dokumentum.root"
    /// The library window's scene; a tapped reminder or Spotlight result opens one on the Mac when none is open (pklnx/dokumentum-legacy#12,
    /// part 3; pklnx/dokumentum-legacy#13, part 2).
    nonisolated static let libraryWindowID = "library"

    /// The archive of this launch: CloudKit, local, or in memory for tests and UI tests (`StoreChoice`).
    /// The library reads it through `StoreLibrarySource`.
    let container: ModelContainer
    /// The launch's effective choice, the store that opened and the refusal, if there was one: the footer and the debug
    /// command read it.
    let launchStore: LaunchStore
    /// The refused-store screen's model (pklnx/dokumentum-legacy#54, PR B); `nil` when a store opened. Every window, the Mac's Settings window
    /// included, shows the screen in place of its content.
    let refused: StoreRefusedModel?
    /// Runs the repair passes; `nil` for an in-memory store.
    let repair: RepairScheduler?
    /// The Trash's rule of this launch (pklnx/dokumentum-legacy#16): 30 days; Debug's `-TrashRetentionMinutes` (pklnx/dokumentum-legacy#155's T-D) makes it minutes.
    /// The library, the restore cutoff, the importer and the purge all read it.
    let retention: TrashRetention
    /// The automatic purge of expired trash (pklnx/dokumentum-legacy#16, part 1b): `nil` for a test run, an in-memory store and every
    /// `-UITest*` launch (`TrashPurgeMode.decide`), so none of them deletes anything.
    let trashPurge: TrashPurgeScheduler?
    /// The one debounced "store changed" signal of a store on disk (pklnx/dokumentum-legacy#30): the repair and every window's library
    /// follow it, so the library sees remote changes and CloudKit imports (plan of pklnx/dokumentum-legacy#3, part 5). `nil` for an
    /// in-memory store, which nothing else writes.
    let storeChanges: StoreChangeObserver?
    /// The one importer of the app (plan of pklnx/dokumentum-legacy#4, N2): every window's `ImportController` uses it, so all
    /// imports go through one actor.
    let importer: any DocumentImporting
    /// Runs the processing queue (plan of pklnx/dokumentum-legacy#4, part 5): at launch, after imports, on every activation, after store
    /// changes and at the next claim expiry or backoff end; paused in the background on iOS and when the Mac app
    /// quits (`ProcessingLifecycle`). `nil` for an in-memory store, as the repair.
    let processing: ProcessingScheduler?
    /// "Try again" for a failed document (pklnx/dokumentum-legacy#6, P2): through the scheduler, which runs the queue after the write; for an
    /// in-memory store, which has no scheduler, a queue of its own that only writes (the document then stays
    /// `pending`, as every document of such a store does).
    let retrier: any ProcessingRetrying
    /// The one search index of the app (plan of pklnx/dokumentum-legacy#7, part 2, T9), for every store, in-memory ones included; every
    /// window's library follows it. Built at launch off the main actor, then updated from saves and store changes.
    let search: SearchIndexer
    /// The sync status of a CloudKit store (pklnx/dokumentum-legacy#31): events and the account; `nil` for every other store, which shows
    /// its own "Sync off" line. The footer of every window reads it through `syncStatus`.
    let syncMonitor: CloudSyncMonitor?
    /// Where the sidebar footer's line comes from.
    let syncStatus: SyncStatusSource?
    #if DEBUG
        /// The Sync lab (pklnx/dokumentum-legacy#31, part 2): Debug builds only.
        let syncLab: SyncLab
    #endif
    /// The "Suggestions" settings (#1, part 3): this device's switch and the classifier's availability, for the Mac's
    /// Settings window and the iPhone's settings sheet.
    let suggestionSettings: SuggestionSettings
    /// "Apply Matching Rules to All Documents…" (pklnx/dokumentum-legacy#10, part 2): one run for the app, shown by the Mac's Settings window
    /// and the iPhone's settings sheet.
    let matchingRun: MatchingRunModel
    /// The backup export (pklnx/dokumentum-legacy#17, part 2): one export for the app, shown by the Mac's File › Export Archive… sheet and the
    /// iPhone's settings; on the iPhone with its own continued processing.
    let archiveExport: ArchiveExportModel
    /// The backup import (pklnx/dokumentum-legacy#268, part 2): one import for the app, shown by the Mac's File › Import Archive… sheet and
    /// the iPhone's settings; blocked on a CloudKit store until a CloudKit import of it succeeded in this session
    /// (`ArchiveImportGate`), and never together with the export.
    let archiveImport: ArchiveImportModel
    /// The take-over of the second fallback (pklnx/dokumentum-legacy#54 item 11, part 2): the bar at the top of every window's document list
    /// that offers the documents of `Dokumentum-local.store` that are not in the archive. One for the app, created only
    /// for the launches `FallbackTakeoverLaunch.kind` names (none for a refused, in-memory or fell-back launch, and none
    /// for a `-UITest*` launch but the fixture's), `nil` otherwise. It also releases what was taken over from the
    /// fallback file once the gate's evidence is complete (part 3), never on the fixture's launch.
    let fallbackTakeover: FallbackTakeoverModel?
    /// Deadline reminders (pklnx/dokumentum-legacy#12, part 3): this device's settings, the permission, the scheduler that keeps the
    /// notification center in step, and the router of tapped reminders. The center, the settings suite and the scheduled
    /// set come from `NotificationCenterChoice`: in memory for every test run, every `-UITest*` launch and every
    /// in-memory store, so none of them reaches the system's center or shows a prompt.
    let reminders: Reminders
    /// The system center's delegate, kept alive for the app's lifetime; `nil` on the in-memory center.
    private let notificationDelegate: ReminderNotificationDelegate?
    /// Opens a document from outside the library (pklnx/dokumentum-legacy#13, part 2, generalised from pklnx/dokumentum-legacy#12's reminder router): a tapped
    /// reminder or Spotlight result goes to the library window that was active last.
    let router: DocumentRouter
    /// The Spotlight index of this device (pklnx/dokumentum-legacy#13, part 2): the setting and the indexer. The index, the settings suite and
    /// the state come from `SpotlightIndexChoice`: in memory for every test run, every `-UITest*` launch and every
    /// in-memory store, so none of them reaches the system's index.
    let spotlight: Spotlight
    /// The suite of the classification switch for an in-memory store (tests and UI tests): emptied at each such
    /// launch, so a UI test that turns the switch off never changes this device's real setting.
    nonisolated static let inMemorySettingsSuite = "Dokumentum.InMemoryLaunchSettings"

    /// The suite of the classification switch (pklnx/dokumentum-legacy#139, review N1 of pklnx/dokumentum-legacy#159): for a store on disk the processing queue's
    /// (`ProcessingFailures`' suite, which the queue's `ClassificationSettings` defaults to, `ProcessingQueue.init`),
    /// so the settings write the key the queue reads; for an in-memory store `inMemorySettingsSuite`.
    static func settingsSuite(isOnDisk: Bool) -> String? {
        isOnDisk ? ProcessingFailures().defaultsSuite : inMemorySettingsSuite
    }
    #if os(iOS)
        /// The processing queue's background tasks (plan of pklnx/dokumentum-legacy#6, part 5): continued processing after a user's import,
        /// the processing task when the app goes to the background. `nil` where `processing` is.
        let background: BackgroundProcessing?
        /// Imports what the share extension queued (plan of pklnx/dokumentum-legacy#4, part 4): at launch and on every activation, on
        /// the one importer. `nil` without the app group, and in runs that stay away from real data.
        let shareQueue: ShareQueueImporter?
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG && os(macOS)
            UITestAppearance.apply(arguments: ProcessInfo.processInfo.arguments)
        #endif
        // Photos a crash or a kill left staged (pklnx/dokumentum-legacy#73, item 2), PDFs it left half built (pklnx/dokumentum-legacy#451), and text layers it
        // left half written (#44), before any window exists; only where the temporary folder is the app's own (not
        // the unsigned Mac build's, shared with other Dokumentum processes).
        if StagingFolder.removesLeftoversAtLaunch {
            StagingFolder.removeLeftovers(in: PhotoStaging.defaultRoot)
            StagingFolder.removeLeftovers(in: DocumentImporter.defaultBuildRoot)
            StagingFolder.removeLeftovers(in: DocumentStage.defaultWorkRoot)
        }
        // The store of this launch. Only the effective choice is in scope here: on a refused launch it is the throwaway
        // in-memory one (`ArchiveStore.refusedLaunchChoice`), so everything below that keys on `choice.isOnDisk` stays
        // off. What the launch asked for is decided in `openStore` alone (pklnx/dokumentum-legacy#54, PR B).
        let launch = Self.openStore()
        let choice = launch.choice
        container = launch.container
        launchStore = LaunchStore(
            choice: choice, opened: launch.opened, refusal: launch.refusal.map { StoreRefused($0.reason) })
        #if os(iOS)
            // A refused launch nobody can see ends at once; decided at `didFinishLaunching`, before anything else runs.
            if let refusal = launch.refusal { RefusedLaunchExit.install(reason: refusal.reason) }
        #endif
        refused = launch.refusal.map { refusal in
            StoreRefusedModel(
                refusal: refusal,
                closeApp: {
                    #if os(macOS)
                        NSApplication.shared.terminate(nil)
                    #else
                        exit(0)
                    #endif
                })
        }
        // Only a CloudKit store creates the CloudKit container (T3): without the entitlement it traps.
        let syncMonitor = CloudSyncMonitor.forStore(launchStore.opened, makeProvider: { CloudKitAccountStatus() })
        self.syncMonitor = syncMonitor
        #if DEBUG
            syncStatus = SyncStatusSource.forLaunch(
                launchStore, monitor: syncMonitor,
                injected: UITestSyncStatus.status(arguments: ProcessInfo.processInfo.arguments))
        #else
            syncStatus = SyncStatusSource.forLaunch(launchStore, monitor: syncMonitor)
        #endif
        // The dedupe's settings (pass 6, pklnx/dokumentum-legacy#363): the trash purge's mode for this launch (`TrashPurgeMode.decide`; none, in
        // a test run, an in-memory store or a `-UITest*` launch, is `.never`), seven days, and the CloudKit switch,
        // which a Release build cannot turn on (`DedupeGate.cloudKitAllowedInRelease`).
        #if DEBUG
            let dedupe = DedupeArguments.launch(
                choice: choice, opened: launchStore.opened, arguments: ProcessInfo.processInfo.arguments,
                isRunningTests: TestEnvironment.isRunningTests)
        #else
            let dedupe = DedupeLaunch.release(
                choice: choice, opened: launchStore.opened, arguments: ProcessInfo.processInfo.arguments,
                isRunningTests: TestEnvironment.isRunningTests)
        #endif
        // The repair (pklnx/dokumentum-legacy#2, part 3) for the stores on disk only: in-memory stores of tests and UI tests never start
        // it. A launch run now, then after store changes and CloudKit imports.
        let storeChanges = choice.isOnDisk ? StoreChangeObserver(container: container) : nil
        self.storeChanges = storeChanges
        if let storeChanges {
            repair = RepairScheduler.start(for: container, observer: storeChanges, dedupe: dedupe)
        } else {
            repair = nil
        }
        #if DEBUG
            let retention = TrashRetentionArgument.retention(arguments: ProcessInfo.processInfo.arguments)
        #else
            let retention = TrashRetention.standard
        #endif
        self.retention = retention
        // The trash purge (pklnx/dokumentum-legacy#16, part 1b), next to the repair: its mode from the choice and the opened store together
        // (B1); never for a test run, an in-memory store or a `-UITest*` launch.
        if let storeChanges,
            let mode = TrashPurgeMode.decide(
                choice: choice, opened: launchStore.opened, arguments: ProcessInfo.processInfo.arguments,
                isRunningTests: TestEnvironment.isRunningTests)
        {
            trashPurge = TrashPurgeScheduler.start(
                for: container, mode: mode, changes: storeChanges.changes(), retention: retention)
        } else {
            trashPurge = nil
        }
        #if DEBUG
            search = SearchIndexer(
                container: container,
                hooks: UITestHoldSearchIndex.hooks(for: container, arguments: ProcessInfo.processInfo.arguments))
        #else
            search = SearchIndexer(container: container)
        #endif
        search.start(storeChanges: storeChanges?.changes())
        let deviceID = DeviceIdentity.processingDeviceID()
        // The classification step's model (#1): the on-device model; a Debug launch can fix its availability.
        #if DEBUG
            let classifier = UITestClassifierAvailability.classifier(
                FoundationModelsClassifier(), arguments: ProcessInfo.processInfo.arguments)
        #else
            let classifier: any DocumentClassifying = FoundationModelsClassifier()
        #endif
        // The duplicate check skips documents that have left the Trash (pklnx/dokumentum-legacy#16, part 1a, Q8), by `AppDay`'s day, the one
        // the library and the restore cutoff use (`-UITestToday` honoured); the closure runs off the main actor.
        let documentImporter = DocumentImporter(
            container: container, deviceID: deviceID, retention: retention, moment: { AppDay.retentionMoment() })
        #if DEBUG
            let takeoverInterval = ProcessingTakeoverArgument.seconds(arguments: ProcessInfo.processInfo.arguments)
        #else
            let takeoverInterval: TimeInterval? = nil
        #endif
        // The processing queue (pklnx/dokumentum-legacy#4, part 5), for the stores on disk only, like the repair.
        if let storeChanges {
            // The classification step (#1) with the on-device model. Created here, before the share queue below
            // imports anything, so the first launch's cut-off (P9) comes before those documents.
            let processing = ProcessingScheduler.start(
                for: container, observer: storeChanges, deviceID: deviceID, takeoverInterval: takeoverInterval,
                classifier: classifier)
            #if os(macOS)
                // Quitting is a known interruption: the running attempt is given back (pklnx/dokumentum-legacy#97 point 4).
                ProcessingLifecycle.pauseWhenTerminating(processing)
            #endif
            self.processing = processing
            retrier = processing
        } else {
            processing = nil
            retrier = ProcessingQueue(container: container, deviceID: deviceID, failures: ProcessingFailures())
        }
        // The switch lives where the queue reads it (`ProcessingQueue`: the failure counter's suite); a store that runs
        // no queue gets a suite of its own that each launch empties. A change of the switch requests a run.
        let settingsSuite = Self.settingsSuite(isOnDisk: choice.isOnDisk)
        if !choice.isOnDisk {
            UserDefaults().removePersistentDomain(forName: Self.inMemorySettingsSuite)
        }
        let scheduler = processing
        suggestionSettings = SuggestionSettings(
            classifier: classifier, settings: ClassificationSettings(defaultsSuite: settingsSuite),
            requestRun: { scheduler?.requestRun() })
        matchingRun = MatchingRunModel(container: container)
        // The export's own continued-processing requests on the iPhone (plan §4), through the app's one scheduler of
        // background tasks, whose process-wide set registers each identifier once (pklnx/dokumentum-legacy#194).
        #if os(iOS)
            let exportBackground: ArchiveExportBackground? = ArchiveExportBackground(tasks: SystemBackgroundTasks())
        #else
            let exportBackground: ArchiveExportBackground? = nil
        #endif
        #if DEBUG
            archiveExport =
                UITestArchiveExport.model(container: container, launchStore: launchStore, background: exportBackground)
                ?? ArchiveExportModel(container: container, background: exportBackground)
        #else
            archiveExport = ArchiveExportModel(container: container, background: exportBackground)
        #endif
        // The backup import (pklnx/dokumentum-legacy#268, part 2). Its gate (P8) is decided from this launch's choice, the store that opened
        // and the repair's record of a successful CloudKit import, each time it is read: when the summary appears,
        // when the user confirms, and at every CloudKit import event, so "Import" enables itself.
        let repairScheduler = repair
        let gateChoice = choice
        let importGate = ArchiveImportWiring.gate(launchStore: launchStore, repair: repairScheduler)
        #if os(iOS)
            let importBackground: ArchiveImportBackground? = ArchiveImportBackground(tasks: SystemBackgroundTasks())
        #else
            let importBackground: ArchiveImportBackground? = nil
        #endif
        #if DEBUG
            let archiveImport =
                UITestArchiveImport.model(
                    container: container, deviceID: deviceID, launchStore: launchStore, background: importBackground)
                ?? ArchiveImportModel(
                    container: container, deviceID: deviceID, gate: importGate, syncs: gateChoice == .cloudKit,
                    background: importBackground)
        #else
            let archiveImport = ArchiveImportModel(
                container: container, deviceID: deviceID, gate: importGate, syncs: gateChoice == .cloudKit,
                background: importBackground)
        #endif
        self.archiveImport = archiveImport
        // The take-over of the second fallback (pklnx/dokumentum-legacy#54 item 11, part 2), for the eligible launches only (B3). Its "Take
        // Over" follows the same gate as the backup import, and the account of a CloudKit store (B5).
        let takeoverKind = FallbackTakeoverLaunch.kind(
            launchStore: launchStore, fallbackURL: launch.fallbackURL, storeURL: container.configurations.first?.url,
            arguments: ProcessInfo.processInfo.arguments, isRunningTests: TestEnvironment.isRunningTests)
        var fallbackTakeover: FallbackTakeoverModel?
        if let takeoverKind, let fallbackURL = launch.fallbackURL {
            let liveInputs = FallbackTakeoverModel.Inputs(
                syncs: gateChoice == .cloudKit, syncOff: { [syncMonitor] in syncMonitor?.status.syncOffReason },
                gate: importGate)
            // The release gate's archive (part 3): a CloudKit archive waits for observed exports of its own store.
            let releaseArchive: FallbackReleaseGate.Archive =
                gateChoice == .cloudKit
                ? .cloudKit(storeIdentifier: ArchiveStore.storeIdentifier(of: container) ?? "") : .local
            // Both exports under one iCloud account: each pass reads the monitor's current one.
            let releaseAccount: @Sendable () async -> String? = { [syncMonitor] in
                await MainActor.run { FallbackTakeoverModel.currentAccount(syncMonitor) }
            }
            #if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                fallbackTakeover = FallbackTakeoverModel.live(
                    fallbackURL: fallbackURL, primary: container, deviceID: deviceID,
                    inputs: UITestFallbackArchive.inputs(arguments: arguments) ?? liveInputs,
                    allowsRelease: takeoverKind.allowsRelease, archive: releaseArchive, account: releaseAccount,
                    hooks: UITestFallbackArchive.hooks(arguments: arguments))
            #else
                fallbackTakeover = FallbackTakeoverModel.live(
                    fallbackURL: fallbackURL, primary: container, deviceID: deviceID, inputs: liveInputs,
                    allowsRelease: takeoverKind.allowsRelease, archive: releaseArchive, account: releaseAccount)
            #endif
        }
        self.fallbackTakeover = fallbackTakeover
        // One closure on the repair refreshes both gates at each CloudKit import event (N1).
        ArchiveImportWiring.follow(repairScheduler, refreshing: [archiveImport] + (fallbackTakeover.map { [$0] } ?? []))
        // Export, import and the take-over exclude each other.
        ArchiveImportWiring.exclude(export: archiveExport, import: archiveImport, takeover: fallbackTakeover)
        #if DEBUG
            // The fixture's `busy` mode: excluded as if a backup import or export were busy.
            if let excluded = UITestFallbackArchive.excluded(arguments: ProcessInfo.processInfo.arguments) {
                fallbackTakeover?.isExcluded = excluded
            }
        #endif
        fallbackTakeover?.start()
        // Reminders (pklnx/dokumentum-legacy#12, part 3): the center, suite and scheduled set chosen together; the delegate only for the
        // system's center, set before the app finishes launching so a tap that launched it is not missed.
        let reminderEnvironment = ReminderEnvironment.make(
            NotificationCenterChoice.current(storeIsOnDisk: choice.isOnDisk))
        ReminderEnvironment.launched = reminderEnvironment
        let router = DocumentRouter()
        self.router = router
        let reminders = Reminders(
            environment: reminderEnvironment, container: container, storeChanges: storeChanges?.changes(),
            router: router)
        if let system = reminderEnvironment.center as? SystemNotificationCenter {
            let delegate = ReminderNotificationDelegate(router: reminders.router)
            system.setDelegate(delegate)
            notificationDelegate = delegate
        } else {
            notificationDelegate = nil
        }
        reminders.start()
        self.reminders = reminders
        // Spotlight (pklnx/dokumentum-legacy#13, part 2): the index, suite and state chosen together; the system index's delegate is set
        // before the app finishes launching (`Spotlight.init`).
        let spotlightEnvironment = SpotlightEnvironment.make(
            SpotlightIndexChoice.current(storeIsOnDisk: choice.isOnDisk))
        SpotlightEnvironment.launched = spotlightEnvironment
        let spotlight = Spotlight(
            environment: spotlightEnvironment, container: container,
            storeIdentity: SpotlightIndexer.Configuration.storeIdentity(
                opened: launchStore.opened, url: container.configurations.first?.url))
        spotlight.start(storeChanges: storeChanges?.changes())
        self.spotlight = spotlight
        #if DEBUG
            // `-UITestOpenDocument <reason>:<instanceID>`: the same request a Spotlight result or a reminder makes.
            UITestOpenDocument.open(arguments: ProcessInfo.processInfo.arguments, router: router)
        #endif
        #if os(iOS)
            // Launch registers the processing task, before the app finishes launching (T13, N4); each continued
            // request registers its own identifier just before it is submitted (pklnx/dokumentum-legacy#194). Every user import goes
            // through the importer below, which asks for a continued-processing task; a CloudKit import never does.
            if let processing {
                let container = container
                let background = BackgroundProcessing(
                    scheduler: processing, tasks: SystemBackgroundTasks(),
                    openDocuments: { instanceIDs in
                        do {
                            return try OpenDocuments.count(in: container, among: instanceIDs)
                        } catch {
                            Log.processing.error("Open documents not counted: \(Log.code(of: error), privacy: .public)")
                            return 0
                        }
                    },
                    applicationIsInForeground: { UIApplication.shared.applicationState != .background })
                background.register()
                if let storeChanges {
                    background.followStoreChanges(storeChanges.changes())
                }
                self.background = background
                importer = BackgroundImportNotifying(base: documentImporter) { background.userImported($0) }
            } else {
                background = nil
                importer = documentImporter
                // A refused launch has no queue, but a pending processing task may launch the app: it needs a handler.
                if launchStore.refusal != nil { BackgroundProcessing.registerIdle(tasks: SystemBackgroundTasks()) }
            }
            shareQueue = ShareQueueImporter.forApp(importer: importer, launchStore: launchStore)
            shareQueue?.requestRun()
        #else
            importer = documentImporter
        #endif
        // The App Intents (pklnx/dokumentum-legacy#13, part 3, B3): the system runs them in this process, outside any test's override, on the
        // launch's container, importer, search index and router.
        IntentServices.launched = IntentServices(
            container: container, importer: importer, searcher: search, router: router, refusal: launchStore.refusal)
        #if DEBUG
            // Through the app's importer (on iOS the one that asks for continued processing) and the app's schedulers.
            syncLab = SyncLab(
                container: container, launchStore: launchStore, deviceID: deviceID, importer: importer,
                processing: processing, repair: repair, search: search, monitor: syncMonitor,
                takeoverInterval: takeoverInterval, classificationSuite: settingsSuite, retention: retention,
                moment: { AppDay.retentionMoment() }, trashPurge: trashPurge, fallbackTakeover: fallbackTakeover)
        #endif
    }

    var body: some Scene {
        // An explicit id and one stable root type (`LibraryRootView`): the Mac's saved window state
        // names the scene, and a root type it does not know opened no window in an unsigned local build
        // (plan of pklnx/dokumentum-legacy#3, T5). Whether the explicit id prevents that is checked on the maintainer's Mac.
        WindowGroup(id: Self.libraryWindowID) {
            // One source per window: each window's model reads its own change events. Creating them reads
            // nothing: the library is read when the window appears, then after each save.
            LibraryRootView(
                source: StoreLibrarySource(container: container, storeChanges: storeChanges?.changes()),
                launchStore: launchStore, importer: importer, searcher: search, retrier: retrier,
                syncStatus: syncStatus, reminders: reminders, router: router, spotlight: spotlight,
                retention: retention, refused: refused
            )
            #if os(iOS)
                .environment(shareQueue)
            #endif
            #if DEBUG
                .environment(syncLab)
            #endif
            // The iPhone's settings sheet reads it (`SettingsButton`).
            .environment(suggestionSettings)
            .environment(matchingRun)
            .environment(archiveExport)
            .environment(archiveImport)
            // The take-over bar of every window's document list (pklnx/dokumentum-legacy#54 item 11, part 2).
            .environment(fallbackTakeover)
            .environment(reminders)
            .environment(spotlight)
        }
        // A new window for an external event, when one is needed, is a library window, never the Mac's Settings
        // (plan §4, B2, T13); an open library window takes the event (`LibraryRootView`).
        .handlesExternalEvents(matching: ["*"])
        // A launch is an activation too; the share queue and the processing queue each run one at a time and
        // queue one more run. The background pauses processing on iOS (`ProcessingLifecycle`).
        .onChange(of: scenePhase) { _, phase in
            // The account may have changed while the app was in the background (pklnx/dokumentum-legacy#31, T4).
            if phase == .active { syncMonitor?.sceneBecameActive() }
            // The permission may have changed in the system's settings; a missed reminder is caught up (pklnx/dokumentum-legacy#12, part 3).
            if phase == .active { reminders.sceneBecameActive() }
            // Expired trash may have become due while the app was in the background (pklnx/dokumentum-legacy#16, part 1b).
            if phase == .active { trashPurge?.sceneBecameActive() }
            #if os(iOS)
                if phase == .active { shareQueue?.requestRun() }
                // A batch that failed while the iPhone was locked (protection class `.complete`, Q6) is pushed again.
                if phase == .active { spotlight.sceneBecameActive() }
            #endif
            #if os(iOS)
                ProcessingLifecycle.scenePhaseChanged(to: phase, scheduler: processing, background: background)
            #else
                ProcessingLifecycle.scenePhaseChanged(to: phase, scheduler: processing)
            #endif
        }
        // On the scene, not the view, so the root view keeps its type.
        .modelContainer(container)
        #if os(macOS)
            // The system default (900 × 450) cuts "All Documents" in the sidebar.
            .defaultSize(width: 1100, height: 720)
            .commands {
                LibraryCommands()
                TrashCommands()
                ImportCommands()
                ArchiveExportCommands()
                #if DEBUG
                    DebugCommands()
                #endif
            }
        #endif
        #if os(macOS)
            // The Mac's Settings window (⌘,), with the "Suggestions" section (#1, part 3).
            Settings {
                // A refused launch shows the refused screen here too: every pane reads the throwaway launch's suites, so a
                // change would be lost silently (pklnx/dokumentum-legacy#54, PR B).
                if let refused {
                    StoreRefusedView(model: refused)
                        .frame(width: 460, height: 320)
                } else {
                    SettingsView(
                        model: suggestionSettings, matching: matchingRun, reminders: reminders, spotlight: spotlight)
                }
            }
        #endif
        #if DEBUG && os(macOS)
            // The Sync lab's own window (pklnx/dokumentum-legacy#31, part 2), from Debug › Sync Lab….
            Window(Text(verbatim: "Sync Lab"), id: SyncLabWindow.id) {
                SyncLabView(lab: syncLab)
            }
            .modelContainer(container)
        #endif
    }
}
