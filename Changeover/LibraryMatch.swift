import Foundation

/// #0143 — what one file already in the Plex library looks like to us.
/// `durationSeconds` is `nil` today and exists so adding it later is not a
/// wire change: HandBrake writes the `moov` atom at the *end* of the file, so
/// measuring a 1–2 GB library copy over SMB is a seek to its tail for a number
/// the size already implies.
nonisolated struct LibraryFile: Equatable, Sendable, Codable {
    let name: String
    let sizeBytes: Int64?
    let modified: Date?
    var durationSeconds: Int?

    init(name: String, sizeBytes: Int64? = nil, modified: Date? = nil, durationSeconds: Int? = nil) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.modified = modified
        self.durationSeconds = durationSeconds
    }
}

/// #0187 — one file already filed as an extra of this film.
///
/// Plex keeps extras in named subfolders of the movie's own folder, so
/// "already have this featurette" is a question about the filesystem rather
/// than about Plex's database — which the app cannot query the way it queries
/// a `{tmdb-ID}` folder. #0185 said the question was unanswerable and resolved
/// the doubt towards keeping the disc. It is answerable; it just needed
/// looking at.
nonisolated struct LibraryExtraFile: Equatable, Sendable, Codable {
    /// The Plex extras folder it sits in, e.g. `Behind The Scenes`.
    let folderName: String
    let file: LibraryFile
}

/// One folder in `Movies/` carrying the movie's `{tmdb-ID}` tag.
nonisolated struct LibraryEntry: Equatable, Sendable, Codable {
    /// As on disk — which is not necessarily `MovieMetadata.folderName`: a
    /// copy filed under an older or renamed title carries the same tag.
    let folderName: String
    let folderPath: String
    /// Video files only, name-sorted.
    let files: [LibraryFile]
    /// #0187 — what is already filed in this folder's Plex extras subfolders.
    /// Empty when nothing is, and when the probe was not asked to look.
    var extras: [LibraryExtraFile] = []

    init(folderName: String, folderPath: String, files: [LibraryFile],
         extras: [LibraryExtraFile] = []) {
        self.folderName = folderName
        self.folderPath = folderPath
        self.files = files
        self.extras = extras
    }
}

/// #0143 — the answer to "is this film already in Plex?".
///
/// `.unreachable` is a distinct case on purpose and is **never** collapsed
/// into `.absent`: "not there" may only ever be said after a successful
/// listing. A drive that is not mounted must not read as a clean library.
nonisolated enum LibraryLookup: Equatable, Sendable, Codable {
    case absent
    /// At least one matched folder holding at least one video file.
    case present([LibraryEntry])
    /// The root is missing or unmounted, the listing threw, or it timed out.
    case unreachable(reason: String)
}

/// #0143 — the pure half of the library check: no filesystem at all.
///
/// Plex naming here is strict and the `{tmdb-ID}` tag is unique per film
/// (`MovieMetadata.folderName`, `LibraryPaths.resolve`), so "is this film in
/// the library?" is a tag match over one directory listing. Matching on the
/// tag rather than the whole folder name also catches a copy filed under a
/// different title — TMDB renamed it, or an older tool named it.
nonisolated enum LibraryMatch {

    /// Folder names carrying **exactly** `{tmdb-<id>}`, in listing order.
    ///
    /// The closing brace is what makes this prefix-safe: `{tmdb-78}` must
    /// never match `Blade Runner 2049 (2017) {tmdb-780}`, and `{tmdb-178}`
    /// must never match `{tmdb-78}`. Both would file a new encode on top of
    /// a different film's warning — or, worse, suppress the warning for the
    /// film that really is there.
    static func folders(in names: [String], tmdbID: String) -> [String] {
        let tag = tag(for: tmdbID)
        return names.filter { $0.contains(tag) }
    }

    /// The exact substring a folder for `tmdbID` must contain.
    static func tag(for tmdbID: String) -> String { "{tmdb-\(tmdbID)}" }

    /// Plex's own video extension set, not ours — a library copy this app
    /// never wrote (an `.mkv` from an older tool) still counts as "already
    /// there".
    static let videoExtensions: Set<String> = ["mp4", "m4v", "mkv", "avi", "mov", "ts"]

    static func isVideoFile(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Turns matched folders and their raw file listings into a lookup.
    ///
    /// A matched folder holding no video file — empty, or only a poster and a
    /// `.nfo` — is **not** a duplicate: nothing there would be overwritten,
    /// so warning about it would be a stop-and-ask with nothing behind it.
    /// The `{edition-…}` tag a filename carries, or `nil` for an untagged
    /// file — Plex's unnamed default, which is the ordinary release.
    static func edition(ofFileName name: String) -> String? {
        guard let open = name.range(of: "{edition-"),
              let close = name.range(of: "}", range: open.upperBound..<name.endIndex)
        else { return nil }
        let value = String(name[open.upperBound..<close.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// Whether this folder already holds the cut the disc in the drive is.
    ///
    /// The `{tmdb-…}` tag alone is the wrong question once editions exist:
    /// The Jackal and The Jackal collector's edition share a film and a
    /// folder, so matching on the id would call the second disc a duplicate
    /// of the first and — with automatic ripping on — eject it as one.
    ///
    /// Compared case- and punctuation-insensitively, because the name comes
    /// from a volume label on one side and a filename on the other, and
    /// "Collector's Edition" must match "Collectors Edition".
    static func holdsEdition(_ wanted: String?, in entries: [LibraryEntry]) -> Bool {
        let want = MenuArchive.fold(wanted ?? "")
        for entry in entries {
            for file in entry.files where MenuArchive.fold(edition(ofFileName: file.name) ?? "") == want {
                return true
            }
        }
        return false
    }

    /// #0250 — a library answer, narrowed to one cut of the film.
    ///
    /// The probe is by `{tmdb-…}` folder, so it answers "does Plex have this
    /// film". The question a file is judged by is "does Plex have **this
    /// edition** of it": a folder holding only the Special Edition is not a
    /// duplicate of the plain cut, and on a disc of two cuts the first job's
    /// file would otherwise make the second read as already in Plex and be
    /// dropped. One definition, applied wherever an answer is read.
    static func narrowed(_ check: LibraryCheck, toEdition edition: String?) -> LibraryCheck {
        guard case .done(let tmdbID, .present(let entries)) = check else { return check }
        return holdsEdition(edition, in: entries) ? check : .done(tmdbID: tmdbID, .absent)
    }

    static func lookup(folders: [(name: String, path: String, files: [LibraryFile])]) -> LibraryLookup {
        lookup(foldersWithExtras: folders.map { ($0.name, $0.path, $0.files, []) })
    }

    /// #0187 — the same, carrying what each folder's Plex extras subfolders
    /// hold.
    ///
    /// A folder whose only videos are extras is still **not** a duplicate: the
    /// film is not there, nothing would be overwritten, and treating it as one
    /// would refuse a rip on the strength of a featurette. So the `videos`
    /// test is unchanged and `extras` rides alongside it.
    /// Named apart from `lookup(folders:)` rather than overloading it: an
    /// empty literal cannot choose between two overloads, and
    /// `lookup(folders: [])` is a real call in the tests.
    static func lookup(
        foldersWithExtras folders: [(name: String, path: String, files: [LibraryFile], extras: [LibraryExtraFile])]
    ) -> LibraryLookup {
        let entries: [LibraryEntry] = folders.compactMap { folder in
            let videos = folder.files
                .filter { isVideoFile($0.name) }
                .sorted { $0.name < $1.name }
            guard !videos.isEmpty else { return nil }
            return LibraryEntry(folderName: folder.name, folderPath: folder.path,
                                files: videos,
                                extras: folder.extras
                                    .filter { isVideoFile($0.file.name) }
                                    .sorted { ($0.folderName, $0.file.name) < ($1.folderName, $1.file.name) })
        }
        return entries.isEmpty ? .absent : .present(entries)
    }
}
