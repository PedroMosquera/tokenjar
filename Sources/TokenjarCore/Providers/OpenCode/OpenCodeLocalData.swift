import Foundation

/// Where opencode keeps its files on this Mac, and how the Go key or login token is found among them.
enum OpenCodeLocalData {
    /// `account.profileDir` when set, else `$XDG_DATA_HOME/opencode`, else `~/.local/share/opencode`.
    static func dataDirectory(for account: AccountConfig, paths: AppPaths, environment: [String: String]) -> URL {
        if let dir = account.profileDir, !dir.isEmpty { return paths.expand(dir) }
        if let xdg = environment["XDG_DATA_HOME"], xdg.hasPrefix("/") {
            return URL(fileURLWithPath: xdg).appending(path: "opencode")
        }
        return paths.home.appending(path: ".local/share/opencode")
    }

    static func databaseFile(in dataDirectory: URL) -> URL { dataDirectory.appending(path: "opencode.db") }

    /// opencode's auth.json entries that may hold a Go key, most specific first.
    static let defaultAuthEntries = ["opencode-go", "opencode"]

    /// The first of `apiKeys`, which can be the login token when no key exists. Missing key: `FetchError.notSignedIn`.
    static func apiKey(for account: AccountConfig, paths: AppPaths, dataDirectory: URL) throws -> String {
        guard let key = apiKeys(for: account, paths: paths, dataDirectory: dataDirectory).first else { throw FetchError.notSignedIn }
        return key
    }

    /// Every key worth trying, best first, without repeats: opencode 1.x keeps logins in auth.json and 2.x in opencode.db,
    /// so a Mac can hold a stale key in one and the live one in the other. A `.file` credential joins the database only
    /// when the file is opencode's own auth.json, since another file is another login. Last comes the access token of a
    /// live `opencode auth login`, which opencode 2.5 stores as OAuth and no longer as a key.
    static func apiKeys(for account: AccountConfig, paths: AppPaths, dataDirectory: URL, now: Date = Date()) -> [String] {
        let authFile = dataDirectory.appending(path: "auth.json")
        let database = databaseFile(in: dataDirectory)
        var candidates: [String?] = []
        switch account.credential {
        case .file(let path, let entry):
            let file = paths.expand(path)
            candidates.append(apiKey(inAuthFile: file, entries: [entry]))
            if file.standardizedFileURL.path == authFile.standardizedFileURL.path {
                candidates.append(apiKey(inDatabase: database, entry: entry))
                candidates.append(openCodeAccessToken(inDatabase: database, now: now))
            }
        case nil:
            for entry in defaultAuthEntries {
                candidates.append(apiKey(inAuthFile: authFile, entries: [entry]))
                candidates.append(apiKey(inDatabase: database, entry: entry))
            }
            candidates.append(openCodeAccessToken(inDatabase: database, now: now))
        }
        var seen = Set<String>()
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Names of the logins opencode 2.x holds in its database, from the `integration_id` column alone: no value is read.
    static func credentialNames(dataDirectory: URL) -> Set<String> {
        credentialNames(dataDirectory: dataDirectory, keysOnly: false)
    }

    /// The same, for logins that are an API key or a well-known token: the ones `apiKeys` can use. Only the login's
    /// type is read from the stored value, never the secret.
    static func keyCredentialNames(dataDirectory: URL) -> Set<String> {
        credentialNames(dataDirectory: dataDirectory, keysOnly: true)
    }

    private static func credentialNames(dataDirectory: URL, keysOnly: Bool) -> Set<String> {
        let sql = keysOnly
            ? "SELECT DISTINCT integration_id FROM credential WHERE active = 1 AND json_valid(value) AND json_extract(value, '$.type') IN ('api', 'key', 'wellknown')"
            : "SELECT DISTINCT integration_id FROM credential WHERE active = 1"
        var names = Set<String>()
        guard let db = try? ReadOnlySQLite(url: databaseFile(in: dataDirectory)), (try? db.tableExists("credential")) == true else { return names }
        try? db.query(sql) { row in
            if let name = row.text(0) { names.insert(name) }
        }
        return names
    }

    /// Whether `apiKeys` has a live `opencode auth login` to fall back on. Reads the expiry, never the token.
    static func signedInToOpenCode(dataDirectory: URL, now: Date = Date()) -> Bool {
        var found = false
        queryOpenCodeLogin(inDatabase: databaseFile(in: dataDirectory), column: "1", now: now) { _ in found = true }
        return found
    }

    /// The access token of the newest active, unexpired opencode OAuth login. Read-only: opencode refreshes it whenever it
    /// runs, and an expired one counts as no login. Other providers' OAuth logins, such as "openai", are never selected.
    private static func openCodeAccessToken(inDatabase url: URL, now: Date) -> String? {
        var token: String?
        queryOpenCodeLogin(inDatabase: url, column: "json_extract(value, '$.access')", now: now) { token = $0.text(0) }
        return token
    }

    private static func queryOpenCodeLogin(inDatabase url: URL, column: String, now: Date, row: (ReadOnlySQLite.Row) -> Void) {
        guard FileManager.default.fileExists(atPath: url.path),
              let db = try? ReadOnlySQLite(url: url), (try? db.tableExists("credential")) == true else { return }
        try? db.query("""
            SELECT \(column) FROM credential
            WHERE integration_id = 'opencode' AND active = 1 AND json_valid(value) AND json_extract(value, '$.type') = 'oauth'
              AND json_extract(value, '$.expires') > ?1
            ORDER BY time_updated DESC LIMIT 1
            """, [.int(Int64(now.timeIntervalSince1970 * 1_000))]) { row($0) }
    }

    /// The secret of the newest active API-key or well-known login of that name. The type filter and the extraction run in
    /// SQL, so this query never reads an OAuth login's tokens.
    private static func apiKey(inDatabase url: URL, entry: String) -> String? {
        guard FileManager.default.fileExists(atPath: url.path),
              let db = try? ReadOnlySQLite(url: url), (try? db.tableExists("credential")) == true else { return nil }
        var secret: String?
        try? db.query("""
            SELECT CASE json_extract(value, '$.type') WHEN 'wellknown' THEN json_extract(value, '$.token') ELSE json_extract(value, '$.key') END
            FROM credential
            WHERE integration_id = ?1 AND active = 1 AND json_valid(value) AND json_extract(value, '$.type') IN ('api', 'key', 'wellknown')
            ORDER BY time_updated DESC LIMIT 1
            """, [.text(entry)]) { row in secret = row.text(0) }
        return secret
    }

    private static func apiKey(inAuthFile url: URL, entries names: [String]) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.userInfo[AuthEntries.namesKey] = names
        guard let file = try? decoder.decode(AuthEntries.self, from: data) else { return nil }
        for name in names {
            if let key = file.entries[name]?.apiKey { return key }
        }
        return nil
    }

    /// Decodes only the entries named in `userInfo[namesKey]`, so other entries, including OAuth tokens,
    /// are never materialized.
    private struct AuthEntries: Decodable {
        static let namesKey = CodingUserInfoKey(rawValue: "tokenjar.authEntryNames")!

        struct Entry: Decodable {
            var type: String?
            var key: String?
            var token: String?

            /// opencode stores the env var name in `key` and the secret in `token` for well-known logins. 1.x names an
            /// API-key login `api` and 2.x names it `key`.
            var apiKey: String? {
                switch type {
                case "api", "key": key
                case "wellknown": token
                default: nil
                }
            }
        }

        struct Name: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        var entries: [String: Entry] = [:]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Name.self)
            for name in decoder.userInfo[Self.namesKey] as? [String] ?? [] {
                entries[name] = try? container.decodeIfPresent(Entry.self, forKey: Name(stringValue: name))
            }
        }
    }
}
