import Foundation

/// Finds accounts already present on this Mac, at first run and at later launches. Reads only file existence and
/// non-secret structure (which entries exist in opencode's auth.json and which logins in its opencode.db); never reads secrets.
public enum AccountDiscovery {
    /// `environment` supplies XDG_DATA_HOME for opencode's data directory and `systemApplications` is /Applications;
    /// tests pass their own.
    public static func discover(
        paths: AppPaths, cli: CLILocator, environment: [String: String] = ProcessInfo.processInfo.environment,
        systemApplications: URL = URL(fileURLWithPath: "/Applications")
    ) -> [AccountConfig] {
        let fm = FileManager.default
        var accounts: [AccountConfig] = []
        if isDirectory(paths.home.appending(path: ".claude")) {
            accounts.append(AccountConfig(id: "claude", provider: .claude, label: claudeLabel(paths: paths)))
        }
        if fm.fileExists(atPath: paths.home.appending(path: ".codex/auth.json").path) {
            accounts.append(AccountConfig(id: "codex", provider: .codex, label: "ChatGPT"))
        }
        let authFile = openCodeAuthFile(paths: paths, environment: environment)
        let entries = topLevelKeys(of: authFile)
        let authPath = portablePath(authFile, home: paths.home)
        let dataDirectory = authFile.deletingLastPathComponent()
        let databaseKeys = OpenCodeLocalData.keyCredentialNames(dataDirectory: dataDirectory)
        // An account that names no file is read from both stores in order, so it is the one to write whenever the Go login
        // is only in the database: a file credential naming `opencode` would never look there.
        if entries.contains("opencode-go") {
            accounts.append(AccountConfig(id: "opencode-go", provider: .opencodeGo, label: "Go", credential: .file(path: authPath, key: "opencode-go")))
        } else if databaseKeys.contains("opencode-go") {
            accounts.append(AccountConfig(id: "opencode-go", provider: .opencodeGo, label: "Go"))
        } else if entries.contains("opencode") {
            accounts.append(AccountConfig(id: "opencode-go", provider: .opencodeGo, label: "Go", credential: .file(path: authPath, key: "opencode")))
        } else if databaseKeys.contains("opencode") || OpenCodeLocalData.signedInToOpenCode(dataDirectory: dataDirectory) {
            accounts.append(AccountConfig(id: "opencode-go", provider: .opencodeGo, label: "Go"))
        }
        if entries.contains("opencode") || OpenCodeLocalData.credentialNames(dataDirectory: dataDirectory).contains("opencode") {
            accounts.append(AccountConfig(
                id: "opencode-zen", provider: .opencodeZen, label: "Zen", credential: .file(path: authPath, key: "opencode"), showInMenuBar: false
            ))
        }
        if cli.locate("agy") != nil {
            accounts.append(AccountConfig(id: "antigravity", provider: .antigravity, label: "Google"))
        }
        if cli.locate("gh") != nil {
            accounts.append(AccountConfig(id: "copilot", provider: .copilot, label: "GitHub"))
        }
        if cli.locate("higgsfield") != nil {
            accounts.append(AccountConfig(id: "higgsfield", provider: .higgsfield, label: "Higgsfield", showInMenuBar: false))
        }
        if cli.locate("kimi") != nil {
            accounts.append(AccountConfig(id: "kimi", provider: .kimi, label: "Kimi Code"))
        }
        // Devin Desktop is the renamed Windsurf. Its app bundles and data folders are only checked for existence.
        let devinMarkers = [
            systemApplications.appending(path: "Devin.app"), paths.home.appending(path: "Applications/Devin.app"),
            systemApplications.appending(path: "Windsurf.app"), paths.home.appending(path: "Applications/Windsurf.app"),
            paths.home.appending(path: "Library/Application Support/Devin"), paths.home.appending(path: "Library/Application Support/Windsurf"),
        ]
        if devinMarkers.contains(where: { fm.fileExists(atPath: $0.path) }) {
            accounts.append(AccountConfig(id: "devin", provider: .devin, label: "Devin", showInMenuBar: false))
        }
        let cursorMarkers = [
            systemApplications.appending(path: "Cursor.app"), paths.home.appending(path: "Applications/Cursor.app"),
            systemApplications.appending(path: "Grok Build.app"), paths.home.appending(path: "Applications/Grok Build.app"),
            paths.home.appending(path: "Library/Application Support/Cursor"), paths.home.appending(path: "Library/Application Support/Grok Build"),
        ]
        if cursorMarkers.contains(where: { fm.fileExists(atPath: $0.path) }) {
            accounts.append(AccountConfig(id: "cursor", provider: .cursor, label: "Grok Build", showInMenuBar: false))
        }
        return accounts
    }

    /// The accounts to add on a launch after the first: `discovered` ones for a provider with no account and not in `removed`.
    public static func adoptNewlyDetected(discovered: [AccountConfig], existing: [AccountConfig], removed: [String]) -> [AccountConfig] {
        let present = Set(existing.map(\.provider))
        let taken = Set(existing.map(\.id))
        return discovered.filter { !present.contains($0.provider) && !removed.contains($0.provider.rawValue) && !taken.contains($0.id) }
    }

    /// False when the file or folder `location` names is missing on this machine; such accounts are hidden. An OpenCode
    /// Go account without a credential is read from opencode's own auth.json and database, as its fetcher does.
    public static func isAvailable(
        _ account: AccountConfig, paths: AppPaths, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let location = location(of: account, paths: paths, environment: environment) else { return true }
        switch account.provider {
        case .claude, .codex, .copilot, .higgsfield, .kimi: return isDirectory(location)
        case .opencodeGo:
            if FileManager.default.fileExists(atPath: location.path) { return true }
            // opencode 2.x has no auth.json; its own file is the only one whose logins the database can stand in for.
            guard location.standardizedFileURL == openCodeAuthFile(paths: paths, environment: environment).standardizedFileURL else { return false }
            let dataDirectory = location.deletingLastPathComponent()
            return !OpenCodeLocalData.keyCredentialNames(dataDirectory: dataDirectory).isDisjoint(with: OpenCodeLocalData.defaultAuthEntries)
                || OpenCodeLocalData.signedInToOpenCode(dataDirectory: dataDirectory)
        case .opencodeZen, .antigravity, .devin, .cursor: return FileManager.default.fileExists(atPath: location.path)
        }
    }

    /// The profile dir or credential file the account reads on this Mac (gh's config folder for Copilot and the CLI's
    /// folder for Higgsfield, whose files are never opened, Kimi Code's folder, whose session logs feed history, and
    /// opencode.db for Zen, which needs no key). nil for Antigravity, Devin and Cursor, which have
    /// no file of their own.
    public static func location(of account: AccountConfig, paths: AppPaths, environment: [String: String]) -> URL? {
        switch account.provider {
        case .claude:
            account.profileDir.map(paths.expand) ?? paths.home.appending(path: ".claude")
        case .codex:
            account.profileDir.map(paths.expand) ?? paths.home.appending(path: ".codex")
        case .copilot:
            account.profileDir.map(paths.expand) ?? paths.home.appending(path: ".config/gh")
        case .higgsfield:
            paths.home.appending(path: ".config/higgsfield")
        case .kimi:
            KimiLocalData.home(for: account, paths: paths)
        case .opencodeZen:
            // First run gives Zen an auth.json credential that its fetcher never reads.
            OpenCodeLocalData.databaseFile(in: OpenCodeLocalData.dataDirectory(for: account, paths: paths, environment: environment))
        case .opencodeGo:
            switch account.credential {
            case .file(let path, _): paths.expand(path)
            case nil: openCodeAuthFile(paths: paths, environment: environment)
            }
        case .antigravity, .devin, .cursor:
            nil
        }
    }

    public static func openCodeAuthFile(paths: AppPaths, environment: [String: String]) -> URL {
        if let xdg = environment["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appending(path: "opencode/auth.json")
        }
        return paths.home.appending(path: ".local/share/opencode/auth.json")
    }

    /// "~/..." for files under home, so a config written on one Mac resolves on the other.
    static func portablePath(_ url: URL, home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(homePath + "/") else { return path }
        return "~/" + path.dropFirst(homePath.count + 1)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Seat types an employer pays for; anything else, or no readable value, is treated as personal.
    private static let workOrganizationTypes: Set<String> = ["claude_enterprise", "claude_team"]

    private static func claudeLabel(paths: AppPaths) -> String {
        struct ClaudeJSON: Decodable {
            struct OAuthAccount: Decodable { var organizationType: String? }
            var oauthAccount: OAuthAccount?
        }
        guard let data = try? Data(contentsOf: paths.home.appending(path: ".claude.json")),
              let type = (try? JSONDecoder().decode(ClaudeJSON.self, from: data))?.oauthAccount?.organizationType
        else { return "Personal" }
        return workOrganizationTypes.contains(type) ? "Work" : "Personal"
    }

    /// Names of the top-level entries; values are never decoded.
    private static func topLevelKeys(of file: URL) -> Set<String> {
        struct KeyNames: Decodable {
            struct Key: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init(stringValue: String) { self.stringValue = stringValue }
                init?(intValue: Int) { nil }
            }
            var names: Set<String>
            init(from decoder: Decoder) throws {
                names = Set(try decoder.container(keyedBy: Key.self).allKeys.map(\.stringValue))
            }
        }
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(KeyNames.self, from: data))?.names ?? []
    }
}
