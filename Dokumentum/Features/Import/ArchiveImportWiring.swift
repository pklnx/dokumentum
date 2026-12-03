import DokumentumCore

/// The app's wiring of the backup import (pklnx/dokumentum-legacy#268, pklnx/dokumentum-legacy#293), kept out of `DokumentumApp.init` so tests can reach it: the
/// import's gate (P8), the repair's import events that refresh it and the take-over's, and the mutual exclusion with the
/// export and the take-over of the second fallback.
@MainActor
enum ArchiveImportWiring {
    /// The model's gate, decided from this launch's choice, the store that opened and the repair's record of a
    /// successful CloudKit import of this store, each time it is read. Without a repair (`nil`: a store that is not
    /// on disk) a CloudKit choice stays blocked. **A refused launch is blocked on purpose** (pklnx/dokumentum-legacy#54, PR B): its throwaway
    /// in-memory store would be `.open` by choice, and a backup restored into it is lost.
    static func gate(launchStore: LaunchStore, repair: RepairScheduler?) -> @MainActor () -> ArchiveImportGate {
        {
            guard launchStore.allowsExternalWork else { return .blocked }
            return ArchiveImportGate.decide(
                choice: launchStore.choice, opened: launchStore.opened,
                hasCompletedImport: repair?.hasCompletedImport ?? false)
        }
    }

    /// Reads every model's gate again after each CloudKit import event the repair handled, so "Import" and "Take Over"
    /// enable themselves (pklnx/dokumentum-legacy#54 item 11, N1). The repair holds one closure; this is the only place that sets it, once, for
    /// all models, which it holds weakly.
    static func follow(_ repair: RepairScheduler?, refreshing models: [any ImportGateFollowing]) {
        let followers = models.map(WeakFollower.init)
        repair?.didHandleImport = { _ in
            for follower in followers { follower.model?.refreshGate() }
        }
    }

    /// A model `follow` refreshes, held weakly.
    private struct WeakFollower {
        weak var model: (any ImportGateFollowing)?

        init(_ model: any ImportGateFollowing) {
            self.model = model
        }
    }

    /// Export, import and the take-over of the second fallback exclude each other: the export starts nothing while the
    /// import is busy or a take-over runs, the import nothing while the export or a take-over runs, and the take-over
    /// nothing while the export runs or the import is busy (pklnx/dokumentum-legacy#54 item 11). The capture kinds are those of the app's
    /// original lines: the export holds the import weakly, the import holds the export strongly; the take-over is held
    /// weakly by both and holds both weakly.
    static func exclude(
        export: ArchiveExportModel, import archiveImport: ArchiveImportModel, takeover: FallbackTakeoverModel? = nil
    ) {
        export.isExcluded = { [weak archiveImport, weak takeover] in
            (archiveImport?.isBusy ?? false) || (takeover?.isRunning ?? false)
        }
        archiveImport.isExcluded = { [export, weak takeover] in export.isRunning || (takeover?.isRunning ?? false) }
        takeover?.isExcluded = { [weak export, weak archiveImport] in
            (export?.isRunning ?? false) || (archiveImport?.isBusy ?? false)
        }
    }
}
