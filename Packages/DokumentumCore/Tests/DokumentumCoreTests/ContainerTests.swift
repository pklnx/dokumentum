import DokumentumCore
import DokumentumCoreTestSupport
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

struct ContainerTests {
    /// A container a test drops lives on until the end of the run, so an autosave or a task that outlives its
    /// test never finds the container gone. Without `ContainerKeeper` every reference here is `nil` after the
    /// block.
    @Test @MainActor func containersLiveUntilTheEndOfTheRun() throws {
        weak var inMemory: ModelContainer?
        weak var onDisk: ModelContainer?
        weak var kept: ModelContainer?
        try autoreleasepool {
            let first = try TestSupport.makeContainer()
            inMemory = first
            let second = try TestSupport.makeContainerOnDisk()
            onDisk = second
            let made = ArchiveStore.makeContainer(for: .inMemory(seed: false)).requireOpened()
            let third = TestSupport.keepAlive(made.container)
            kept = third
        }
        #expect(inMemory != nil)
        #expect(onDisk != nil)
        #expect(kept != nil)
    }

    /// The kept stores' files stay open, and the iOS simulator starts a test process with a soft limit of 2,560 open
    /// files, which the Core tests' stores used up (pklnx/dokumentum-legacy#384, fix round 2). Once a container is kept, the process may open
    /// `openFileLimit` files. *Counter-proof (iOS simulator):* without the raise the soft limit stays at 2,560.
    @Test func aKeptContainerRaisesTheOpenFileLimit() throws {
        try TestSupport.makeContainer()
        var limit = rlimit()
        #expect(getrlimit(RLIMIT_NOFILE, &limit) == 0)
        #expect(limit.rlim_cur >= min(ContainerKeeper.openFileLimit, limit.rlim_max), "soft limit \(limit.rlim_cur)")
    }

    @Test func theHelpersNeverSync() throws {
        for container in [try TestSupport.makeContainer(), try TestSupport.makeContainerOnDisk()] {
            #expect(container.configurations.first?.cloudKitContainerIdentifier == nil)
        }
        #expect(try TestSupport.makeContainer().configurations.first?.isStoredInMemoryOnly == true)
        let disk = try #require(try TestSupport.makeContainerOnDisk().configurations.first)
        #expect(
            disk.url.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path)
                || disk.url.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }
}
