import CoreGraphics
import CryptoKit
import DokumentumCoreTestSupport
import DokumentumKit
import DokumentumTestSupport
import Foundation
import SwiftData
import Testing

@testable import DokumentumCore

/// Shared by the exporter's tests (pklnx/dokumentum-legacy#17, part 1).
enum ArchiveExportFixtures {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-16 13:32:00 UTC: the folder is `Dokumentum Archive 2026-11-16 1332`.
    static let exportedAt = Date(timeIntervalSince1970: 1_794_835_920)
    static let folderName = "Dokumentum Archive 2026-11-16 1332"

    static func exporter(hooks: ArchiveExporter.Hooks = .init()) -> ArchiveExporter {
        ArchiveExporter(appVersion: "26.11.1", appBuild: "42", now: { exportedAt }, timeZone: utc, hooks: hooks)
    }

    /// Exports `container` into a new temporary folder; the report and the folder the user chose.
    static func export(
        _ container: ModelContainer, hooks: ArchiveExporter.Hooks = .init(), into parent: URL? = nil
    ) async throws -> (report: ArchiveExportReport, parent: URL) {
        let parent = try parent ?? TestSupport.makeTemporaryDirectory()
        let report = try await exporter(hooks: hooks).export(from: container, into: parent)
        return (report, parent)
    }

    /// The JSON object of a file, read with `JSONSerialization` alone.
    static func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any], "\(url.path)")
    }

    static func array(at url: URL) throws -> [[String: Any]] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]], "\(url.path)")
    }

    /// The `document.json` objects of `documents/` or `trash/`, by `instanceID`.
    static func documents(in folder: URL, trash: Bool = false) throws -> [String: (name: String, json: [String: Any])] {
        let parent = folder.appending(path: trash ? "trash" : "documents")
        var found: [String: (name: String, json: [String: Any])] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: parent.path) {
            let json = try object(at: parent.appending(path: name).appending(path: "document.json"))
            found[try #require(json["instanceID"] as? String)] = (name, json)
        }
        return found
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An A4 PDF whose pages are images of random gray pixels: about `bytesPerPage` each, which no compression
    /// shrinks, so it lands in external storage and its size is what the memory measurement needs.
    static func noisePDF(pages: Int, bytesPerPage: Int) -> Data {
        let side = Int(Double(bytesPerPage).squareRoot())
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { return Data() }
        for _ in 0..<pages {
            var pixels = [UInt8](repeating: 0, count: side * side)
            pixels.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                let image = CGImage(
                    width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { return Data() }
            context.beginPDFPage(nil)
            context.draw(image, in: mediaBox)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
