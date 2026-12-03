extension ArchiveFormat {
    /// `README.txt` of every archive folder (pklnx/dokumentum-legacy#17; its text goes to the maintainer's string check with part 2, pklnx/dokumentum-legacy#270).
    /// English on every device, as the folder and file names and the JSON keys it explains, so one archive reads the
    /// same wherever it was exported. Plain ASCII, so any editor shows it.
    public static let readme = """
        Dokumentum Archive
        ==================

        This folder is a backup of a Dokumentum archive, exported by the app: every document
        with its PDF and its details, the documents in the Trash, and the tags, correspondents,
        document types and saved views. It can be read without the app.

        Layout
        ------
        manifest.json           What this folder is: format "dokumentum-archive", its version,
                                when it was exported, by which app version, and how many records
                                it holds. It is written last: a folder without it, or with
                                "complete" other than true, is not a whole backup.
        tags.json               All tags, correspondents, document types and saved views.
        correspondents.json
        document-types.json
        saved-views.json
        documents/              One folder per document: "<date> <title> (<id>)".
          document.pdf          The PDF.
          document.json         Its details (title, dates, tags, notes, deadline, ...).
          text.txt              Its recognized text, when it has one; pages are separated by
                                a form feed character.
        trash/                  The documents that were in the Trash, laid out the same way.

        All JSON files are UTF-8. Dates are UTC (ISO 8601). In document.json, "pdfSHA256" is
        the SHA-256 checksum of document.pdf and "pdfByteCount" its size, so the backup can be
        checked with any tool; "contentHash" is the checksum of the file as it was first
        imported, which can differ from document.pdf.

        A folder whose name ends in ".partial" is an export that did not finish (the app was
        stopped while it ran). It is not a whole backup and can be deleted.

        The format is described in full at
        https://github.com/pklnx/dokumentum/blob/main/docs/development/archive-format.md
        """
}
