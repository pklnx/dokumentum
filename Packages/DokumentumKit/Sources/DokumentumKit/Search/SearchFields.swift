import Foundation

/// The metadata of one document the search finds it by (plan of pklnx/dokumentum-legacy#7, Approach 2): title, correspondent and type
/// names, each tag's display path, so a document tagged "Steuer › 2024" is found by "steuer", and the notes (pklnx/dokumentum-legacy#14,
/// part 2), so a word of a note finds its document as a word of the title does, and the archive serial number (pklnx/dokumentum-legacy#14,
/// part 3) in its forms "ASN 42" and "ASN42", so "42", "ASN 42" and "asn42" find it. Equal fields
/// need no new tokenising: `SearchIndex.setMetadata` compares them.
public struct SearchFields: Sendable, Hashable {
    public var title: String
    public var correspondent: String
    public var documentType: String
    /// Sorted, so the same tags in another order are the same fields.
    public var tagPaths: [String]
    /// The notes as stored, Markdown included: its words are tokenised like the title's.
    public var notes: String
    /// The archive serial number, `nil` for none. "0042" is found through `LibrarySearch.textMatches`, not the index.
    public var serialNumber: SerialNumber?

    public init(
        title: String, correspondent: String = "", documentType: String = "", tagPaths: [String] = [],
        notes: String = "", serialNumber: SerialNumber? = nil
    ) {
        self.title = title
        self.correspondent = correspondent
        self.documentType = documentType
        self.tagPaths = tagPaths.sorted()
        self.notes = notes
        self.serialNumber = serialNumber
    }

    /// The fields of a library row. A tag the tree does not have is indexed by its name from
    /// `unlistedTagNames` (a tombstone the sidebar does not list, as the row shows it); a tag in neither is left
    /// out.
    public init(_ document: LibraryDocument, tree: TagTree, unlistedTagNames: [UUID: String] = [:]) {
        let paths = document.tagIDs.compactMap { id -> String? in
            if tree.tags[id] != nil { return tree.displayPath(of: id) }
            return unlistedTagNames[id]
        }
        self.init(
            title: document.title, correspondent: document.correspondent?.name ?? "",
            documentType: document.documentType?.name ?? "", tagPaths: paths, notes: document.notes,
            serialNumber: document.serialNumber)
    }

    /// Each field on its own, so a hyphen at the end of one never joins it to the next.
    var parts: [String] {
        [title, correspondent, documentType] + tagPaths + [notes] + (serialNumber?.searchForms ?? [])
    }
}
