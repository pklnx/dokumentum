import DokumentumCore
import Foundation

/// Picked photos wait on disk between their uses (pklnx/dokumentum-legacy#73, item 2): `importPhotos` loads one photo, stages it here off the
/// main actor and lets its bytes go before it loads the next, so the picked photos' bytes in memory do not grow with
/// the selection. The folder of a pick is `<root>/<UUID>/` (`StagingFolder`).
enum PhotoStaging {
    /// `<tmp>/PhotoImport`, the app's root. The launch removes leftovers there where the temporary folder is the
    /// app's own (`StagingFolder.removesLeftoversAtLaunch`).
    static var defaultRoot: URL {
        FileManager.default.temporaryDirectory.appending(path: "PhotoImport", directoryHint: .isDirectory)
    }

    /// Makes a pick's folder; `ImportController` takes one, tests pass a temporary root.
    typealias Factory = @Sendable () throws -> StagingFolder

    /// A folder under `defaultRoot`.
    static let defaultFactory: Factory = { try StagingFolder(root: defaultRoot) }

    /// What staging one photo gave.
    enum StageResult: Sendable {
        /// Written; its pages.
        case staged(StagedImageFile, [PhotoCleanupModel.PageSource])
        /// ImageIO cannot read it; not written.
        case unreadable
        /// Its file could not be written (a full disk).
        case notWritten
    }

    /// Makes a pick's folder with `factory`, off the main actor.
    @concurrent
    nonisolated static func makeFolder(_ factory: Factory) async throws -> StagingFolder {
        try factory()
    }

    /// Reads the photo's pages from the bytes it has (no file is read back) and, when ImageIO can read it, writes it
    /// as file `index` of `folder`, off the main actor. `image` is its place among the staged photos, which its pages
    /// name.
    @concurrent
    nonisolated static func stage(_ data: Data, index: Int, image: Int, in folder: StagingFolder) async -> StageResult {
        guard let pages = PhotoCleanupModel.pageSources(of: data, image: image) else { return .unreadable }
        do {
            return .staged(try folder.stage(data, index: index), pages)
        } catch {
            Log.importing.error("Photo not staged: \(Log.code(of: error), privacy: .public)")
            return .notWritten
        }
    }

    /// Removes a pick's folder, off the main actor.
    @concurrent
    nonisolated static func remove(_ folder: StagingFolder) async {
        folder.remove()
    }
}
