import CryptoKit
import Foundation

/// Where a meeting's note ends up.
enum Destination: String, CaseIterable, Sendable {
    /// The app's own Documents folder, which the Files app shows under
    /// "En mi iPhone › stt-md". Works with nothing set up.
    case phone
    /// A folder the user picks, usually in iCloud Drive: point the Mac app at
    /// the same one and the phone's notes show up there.
    case folder
    /// A git repository on GitHub, for whoever keeps the vault in git.
    case github

    var label: String {
        switch self {
        case .phone: "En el iPhone"
        case .folder: "En una carpeta que eliges"
        case .github: "En un repositorio git"
        }
    }

    var detail: String {
        switch self {
        case .phone: "Se ven en Archivos → En mi iPhone → stt-md. No hay que configurar nada."
        case .folder: "Elige una carpeta de iCloud Drive y apunta el stt-md del Mac a la misma: las notas del teléfono aparecen ahí."
        case .github: "Para quien tiene su vault en git. Cada nota entra con un commit."
        }
    }
}

/// A folder of Markdown reachable from the phone: the app's Documents, or a
/// folder picked in the Files sheet. Like the GitHub repository, the phone
/// only ever adds files to it.
struct LocalVault: Sendable, Equatable {
    var root: URL
    /// A picked folder lives outside the app and has to be opened with its
    /// security scope each time.
    var scoped: Bool

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    struct File: Sendable, Equatable {
        /// Relative to the root, with `/` between folders.
        var path: String
        var isDirectory: Bool
    }

    /// The same digest for the same text, to key the phone's copy of a note
    /// the way a blob's sha does for GitHub.
    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func access<T>(_ body: () throws -> T) rethrows -> T {
        let opened = scoped && root.startAccessingSecurityScopedResource()
        defer { if opened { root.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    private func url(_ path: String) -> URL {
        root.appending(path: path, directoryHint: .notDirectory)
    }

    /// Adds the note at `path`. A file already there is this same note from
    /// an attempt that died before it could say so, and counts as done.
    func create(_ path: String, content: String) throws {
        try access {
            let target = url(path)
            if FileManager.default.fileExists(atPath: target.path) { return }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Coordinated, so iCloud Drive sees the new file and uploads it.
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { coordinated in
                do {
                    try Data(content.utf8).write(to: coordinated, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
        }
    }

    /// A file's text; nil when it is not there. Coordinated, so a file iCloud
    /// has not brought to the phone yet is downloaded first.
    func read(_ path: String) throws -> String? {
        try access {
            let target = url(path)
            guard FileManager.default.fileExists(atPath: target.path) else { return nil }
            var text: String?
            var coordinationError: NSError?
            var readError: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: target, options: [], error: &coordinationError) { coordinated in
                do {
                    text = try String(contentsOf: coordinated, encoding: .utf8)
                } catch {
                    readError = error
                }
            }
            if let coordinationError { throw coordinationError }
            if let readError { throw readError }
            return text
        }
    }

    /// Every file and folder under the root, hidden ones aside (`.git`,
    /// `.obsidian`), as paths relative to it.
    func tree() throws -> [File] {
        try access {
            let base = root.resolvingSymlinksInPath().path
            guard let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return [] }
            var files: [File] = []
            for case let item as URL in walker {
                let full = item.resolvingSymlinksInPath().path
                guard full.hasPrefix(base) else { continue }
                let relative = String(full.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !relative.isEmpty else { continue }
                let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                files.append(File(path: relative, isDirectory: isDirectory))
            }
            return files
        }
    }

    /// The meeting notes under `meetingsDir`, with their text.
    func meetings(_ meetingsDir: String) throws -> [(path: String, markdown: String)] {
        let folder = FolderPattern(meetingsDir)
        return try tree()
            .filter { !$0.isDirectory && folder.contains($0.path) }
            .compactMap { file in try read(file.path).map { (path: file.path, markdown: $0) } }
    }
}

extension Vocabulary {
    /// The vault's vocabulary when the folder is one the Mac app keeps: it is
    /// the one that publishes `.stt-md/vocabulary.json`. Without that index
    /// the folder is just notes, and the summary picks its own tags.
    static func read(from vault: LocalVault, areasDir: String) throws -> Vocabulary? {
        guard let index = try vault.read(indexPath) else { return nil }
        let entries = try vault.tree().map { GitHub.TreeEntry(path: $0.path, type: $0.isDirectory ? "tree" : "blob") }
        var vocabulary = Vocabulary.from(tree: entries, areasDir: areasDir)
        struct Index: Decodable { var tags: [String] }
        vocabulary.tags = (try? JSONDecoder().decode(Index.self, from: Data(index.utf8)).tags) ?? []
        return vocabulary
    }
}
