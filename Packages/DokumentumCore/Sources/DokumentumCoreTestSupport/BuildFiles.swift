import DokumentumTestSupport
import Foundation

/// Helpers for the PDF build into a file (pklnx/dokumentum-legacy#451).
extension TestSupport {
    /// A build root for a `DocumentImporter` in a test: a new temporary folder (`makeTemporaryDirectory()`), never
    /// `<tmp>/PDFBuild`. Each import removes its own folder in it; the root goes when the test process exits.
    public static func makeBuildRoot() throws -> URL {
        try makeTemporaryDirectory()
    }

    /// What is directly in `root` (the build folders left there), by name; empty when `root` does not exist.
    public static func entries(in root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []).sorted()
    }

    /// Whether `data`'s bytes are backed by a file, as `Data(contentsOf:options: .alwaysMapped)` gives them, and not
    /// by anonymous memory (a copy in the heap). Reads the memory region of the first byte with `vm_region_64` and
    /// `VM_REGION_EXTENDED_INFO` (available on iOS, the iOS simulator and macOS): a region whose pager is external is
    /// a file's. `false` for empty bytes and for bytes Data keeps inline.
    public static func isFileBacked(_ data: Data) -> Bool {
        data.withUnsafeBytes { buffer -> Bool in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return false }
            let start = vm_address_t(UInt(bitPattern: base))
            var address = start
            var size: vm_size_t = 0
            var info = vm_region_extended_info_data_t()
            var count = mach_msg_type_number_t(
                MemoryLayout<vm_region_extended_info_data_t>.size / MemoryLayout<natural_t>.size)
            var object: mach_port_t = 0
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { info in
                    vm_region_64(mach_task_self_, &address, &size, VM_REGION_EXTENDED_INFO, info, &count, &object)
                }
            }
            // The region found starts above the bytes when they are not in a region at all.
            guard result == KERN_SUCCESS, address <= start, start < address + size else { return false }
            return info.external_pager != 0
        }
    }
}
