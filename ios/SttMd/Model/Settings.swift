import Foundation
import Security

/// What a run of the pipeline needs to know, copied out of `Settings` so it
/// can travel off the main actor.
struct Config: Sendable, Equatable {
    var whisperModel: String
    var language: String
    var whisperPrompt: String
    var geminiModel: String
    var geminiKey: String?
    /// `owner/name`
    var repository: String
    var branch: String
    var githubToken: String?
    var meetingsDir: String
    var areasDir: String
    var destination: Destination = .phone
    /// The folder picked for `.folder`, already resolved from its bookmark.
    var folder: URL?

    /// Where the note is written when the destination is a folder on the
    /// phone; nil for GitHub, or for a folder still to be picked.
    var local: LocalVault? {
        switch destination {
        case .phone: LocalVault(root: LocalVault.documents, scoped: false)
        case .folder: folder.map { LocalVault(root: $0, scoped: true) }
        case .github: nil
        }
    }

    var github: GitHub? {
        guard let githubToken, hasRepository else { return nil }
        return GitHub(repository: repository, token: githubToken)
    }

    var hasRepository: Bool {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
    }

    /// `owner/name` out of whatever was pasted: the page's address, the
    /// clone URL or the name itself.
    static func repositoryName(_ typed: String) -> String {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "git@", "www."] where name.lowercased().hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        if name.lowercased().hasPrefix("github.com") {
            name.removeFirst("github.com".count)
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "/: "))
        if name.lowercased().hasSuffix(".git") {
            name.removeLast(4)
        }
        return name.split(separator: "/").prefix(2).joined(separator: "/")
    }
}

/// The user's choices. Plain ones in UserDefaults, keys in the Keychain.
/// Nothing personal ships in the app: the repository, the folders and the
/// vocabulary are typed in once on the phone.
@MainActor
@Observable
final class Settings {
    static let defaultWhisperModel = "large-v3-v20240930_626MB"
    static let defaultGeminiModel = "gemini-3.8-flash"

    /// A value the build was given (`Config.xcconfig`, or the developer's own
    /// `Local.xcconfig`), for a field nobody has typed into yet.
    private static func built(_ key: String) -> String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces)
        return value?.isEmpty == false ? value : nil
    }

    var whisperModel: String { didSet { store(whisperModel, "whisperModel") } }
    var language: String { didSet { store(language, "language") } }
    var whisperPrompt: String { didSet { store(whisperPrompt, "whisperPrompt") } }
    var geminiModel: String { didSet { store(geminiModel, "geminiModel") } }
    var repository: String { didSet { store(repository, "repository") } }
    var branch: String { didSet { store(branch, "branch") } }
    var meetingsDir: String { didSet { store(meetingsDir, "meetingsDir") } }
    var areasDir: String { didSet { store(areasDir, "areasDir") } }
    var destination: Destination { didSet { store(destination.rawValue, "destination") } }
    /// The picked folder's name, to show; nil until one is picked.
    private(set) var folderName: String?
    @ObservationIgnored private var folderBookmark: Data?

    private(set) var hasGeminiKey: Bool
    private(set) var hasGithubToken: Bool

    init() {
        let defaults = UserDefaults.standard
        whisperModel = defaults.string(forKey: "whisperModel") ?? Self.defaultWhisperModel
        language = defaults.string(forKey: "language") ?? "es"
        whisperPrompt = defaults.string(forKey: "whisperPrompt") ?? ""
        geminiModel = defaults.string(forKey: "geminiModel") ?? Self.defaultGeminiModel
        func typed(_ key: String) -> String? {
            let value = defaults.string(forKey: key)
            return value?.isEmpty == false ? value : nil
        }
        repository = typed("repository") ?? Self.built("VaultRepository") ?? ""
        branch = defaults.string(forKey: "branch") ?? ""
        meetingsDir = typed("meetingsDir") ?? Self.built("VaultMeetingsDir") ?? "reuniones/{year}/{month}"
        areasDir = typed("areasDir") ?? Self.built("VaultAreasDir") ?? ""
        hasGeminiKey = Keychain.get("gemini") != nil
        hasGithubToken = Keychain.get("github") != nil
        // Whoever connected GitHub before there was a choice keeps it.
        destination = typed("destination").flatMap(Destination.init(rawValue:)) ?? (Keychain.get("github") != nil ? .github : .phone)
        folderBookmark = defaults.data(forKey: "folderBookmark")
        folderName = typed("folderName")
    }

    /// Remembers a folder picked in the Files sheet. False when iOS would not
    /// give a bookmark to it.
    @discardableResult
    func setFolder(_ url: URL) -> Bool {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return false
        }
        folderBookmark = bookmark
        folderName = url.lastPathComponent
        UserDefaults.standard.set(bookmark, forKey: "folderBookmark")
        UserDefaults.standard.set(url.lastPathComponent, forKey: "folderName")
        return true
    }

    /// The picked folder, wherever it moved. A bookmark iOS calls stale still
    /// resolves; it is renewed so it keeps doing so.
    private var folder: URL? {
        guard let folderBookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folderBookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            if let renewed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                self.folderBookmark = renewed
                UserDefaults.standard.set(renewed, forKey: "folderBookmark")
            }
        }
        return url
    }

    /// Whether a note has somewhere to go.
    var destinationReady: Bool {
        switch destination {
        case .phone: true
        case .folder: folderBookmark != nil
        case .github: hasGithubToken && Config.repositoryName(repository).contains("/")
        }
    }

    /// Both return whether the Keychain took the value.
    @discardableResult
    func setGeminiKey(_ key: String?) -> Bool {
        let saved = Keychain.set(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: "gemini")
        hasGeminiKey = Keychain.get("gemini") != nil
        return saved
    }

    @discardableResult
    func setGithubToken(_ token: String?) -> Bool {
        let saved = Keychain.set(token?.trimmingCharacters(in: .whitespacesAndNewlines), for: "github")
        hasGithubToken = Keychain.get("github") != nil
        return saved
    }

    var config: Config {
        Config(
            whisperModel: whisperModel.trimmingCharacters(in: .whitespaces),
            language: language.trimmingCharacters(in: .whitespaces),
            whisperPrompt: whisperPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            geminiModel: geminiModel.trimmingCharacters(in: .whitespaces),
            geminiKey: Keychain.get("gemini"),
            repository: Config.repositoryName(repository),
            branch: branch.trimmingCharacters(in: .whitespaces),
            githubToken: Keychain.get("github"),
            meetingsDir: meetingsDir.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")),
            areasDir: areasDir.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")),
            destination: destination,
            folder: destination == .folder ? folder : nil
        )
    }

    private func store(_ value: String, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

enum Keychain {
    private static let service = "stt-md"

    static func get(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// `nil` or an empty value removes the key. False when the Keychain
    /// refused to store it.
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var item = base
        item[kSecValueData] = Data(value.utf8)
        // Readable after the first unlock: a note may finish with the phone
        // locked in a pocket.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
