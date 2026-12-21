import Foundation
import Testing
@testable import TokenjarCore

struct OpenCodeLocalDataTests {
    private let openAIOAuth = #""openai":{"type":"oauth","access":"placeholder-access","refresh":"placeholder-refresh","expires":0}"#

    private func key(_ account: AccountConfig, in dir: TemporaryDirectory) throws -> String {
        try OpenCodeLocalData.apiKey(for: account, paths: AppPaths(home: dir.url), dataDirectory: dir.url)
    }

    private func account(_ credential: CredentialRef?) -> AccountConfig {
        AccountConfig(id: "go", provider: .opencodeGo, label: "Go", credential: credential)
    }

    @Test func defaultPrefersTheGoEntryOverTheGenericOne() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode":{"type":"api","key":"sk-generic"},"opencode-go":{"type":"api","key":"sk-go"},\#(openAIOAuth)}"#, to: "auth.json")
        #expect(try key(account(nil), in: dir) == "sk-go")
    }

    @Test func defaultFallsBackToTheGenericEntry() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{\#(openAIOAuth),"opencode":{"type":"api","key":"sk-generic"}}"#, to: "auth.json")
        #expect(try key(account(nil), in: dir) == "sk-generic")
    }

    @Test func oauthEntriesAreNeverUsed() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{\#(openAIOAuth),"opencode-go":{"type":"oauth","access":"placeholder","refresh":"placeholder","expires":0}}"#, to: "auth.json")
        #expect(throws: FetchError.notSignedIn) { try key(account(nil), in: dir) }
        let file = dir.url.appending(path: "auth.json").path
        #expect(throws: FetchError.notSignedIn) { try key(account(.file(path: file, key: "openai")), in: dir) }
    }

    @Test func wellKnownEntryUsesItsToken() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"wellknown","key":"OPENCODE_API_KEY","token":"sk-wellknown"}}"#, to: "auth.json")
        #expect(try key(account(nil), in: dir) == "sk-wellknown")
    }

    @Test func explicitFileAndEntryWinOverTheDefault() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-default"}}"#, to: "auth.json")
        let custom = try dir.write(#"{"work":{"type":"api","key":"  sk-work\n"}}"#, to: "other/keys.json")
        #expect(try key(account(.file(path: custom.path, key: "work")), in: dir) == "sk-work")
    }

    @Test func explicitFileThatIsMissingDoesNotFallBack() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-default"}}"#, to: "auth.json")
        #expect(throws: FetchError.notSignedIn) {
            try key(account(.file(path: dir.url.appending(path: "missing.json").path, key: "opencode-go")), in: dir)
        }
    }

    @Test func noAuthFileIsNotSignedIn() throws {
        let dir = TemporaryDirectory()
        #expect(throws: FetchError.notSignedIn) { try key(account(nil), in: dir) }
    }

    @Test func dataDirectoryPrefersProfileDirThenXDGThenHome() {
        let paths = AppPaths(home: URL(fileURLWithPath: "/Users/placeholder"))
        var account = account(nil)
        #expect(OpenCodeLocalData.dataDirectory(for: account, paths: paths, environment: [:]).path == "/Users/placeholder/.local/share/opencode")
        #expect(OpenCodeLocalData.dataDirectory(for: account, paths: paths, environment: ["XDG_DATA_HOME": "/data"]).path == "/data/opencode")
        #expect(OpenCodeLocalData.dataDirectory(for: account, paths: paths, environment: ["XDG_DATA_HOME": "relative"]).path == "/Users/placeholder/.local/share/opencode")
        account.profileDir = "~/oc"
        #expect(OpenCodeLocalData.dataDirectory(for: account, paths: paths, environment: ["XDG_DATA_HOME": "/data"]).path == "/Users/placeholder/oc")
    }

    // MARK: opencode 2.x keeps its logins in opencode.db

    private func keys(_ account: AccountConfig, in dir: TemporaryDirectory) -> [String] {
        OpenCodeLocalData.apiKeys(for: account, paths: AppPaths(home: dir.url), dataDirectory: dir.url)
    }

    private func database(in dir: TemporaryDirectory, _ build: (OpenCodeFixtureDatabase) throws -> Void) throws {
        let db = try OpenCodeFixtureDatabase(at: dir.url.appending(path: "opencode.db"))
        try db.createCredentialTable()
        try build(db)
        db.close()
    }

    @Test func keyComesFromTheDatabaseWhenAuthJSONHasNone() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-db"}"#) }
        #expect(try key(account(nil), in: dir) == "sk-db")
        #expect(OpenCodeLocalData.credentialNames(dataDirectory: dir.url) == ["opencode-go"])
    }

    @Test func staleAuthKeyIsTriedBeforeTheDatabaseOneAndNeitherIsDropped() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-stale"}}"#, to: "auth.json")
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-fresh"}"#) }
        #expect(keys(account(nil), in: dir) == ["sk-stale", "sk-fresh"])
        let file = dir.url.appending(path: "auth.json").path
        #expect(keys(account(.file(path: file, key: "opencode-go")), in: dir) == ["sk-stale", "sk-fresh"])
    }

    @Test func goEntryOutranksTheGenericOneAcrossBothSources() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode":{"type":"api","key":"sk-generic"}}"#, to: "auth.json")
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-go"}"#) }
        #expect(keys(account(nil), in: dir) == ["sk-go", "sk-generic"])
    }

    @Test func identicalKeysInBothSourcesAreTriedOnce() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-same"}}"#, to: "auth.json")
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-same"}"#) }
        #expect(keys(account(nil), in: dir) == ["sk-same"])
    }

    @Test func databaseOnlyReadsActiveApiRowsAndTheNewestWins() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) {
            try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-old"}"#, updated: 1)
            try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-new"}"#, updated: 2)
            try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-inactive"}"#, active: false, updated: 3)
            try $0.insertCredential("opencode", value: #"{"type":"oauth","access":"placeholder","refresh":"placeholder","expires":0}"#, updated: 4)
        }
        #expect(keys(account(nil), in: dir) == ["sk-new"])
    }

    @Test func databaseNeverFeedsAFileCredentialPointingElsewhere() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-db"}"#) }
        let custom = try dir.write(#"{"work":{"type":"api","key":"sk-work"}}"#, to: "other/keys.json")
        #expect(keys(account(.file(path: custom.path, key: "work")), in: dir) == ["sk-work"])
        #expect(keys(account(.file(path: custom.path, key: "missing")), in: dir) == [])
    }

    @Test func aFileCredentialElsewhereNeverReadsTheDatabaseEvenForTheSameEntryName() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) { try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-db"}"#) }
        let custom = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-file"}}"#, to: "other/keys.json")
        #expect(keys(account(.file(path: custom.path, key: "opencode-go")), in: dir) == ["sk-file"])
    }

    @Test func malformedRowsAreSkippedAndAnOAuthRowYieldsNoKey() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) {
            try $0.insertCredential("opencode-go", value: "not json", updated: 5)
            try $0.insertCredential("opencode-go", value: #"{"type":"key","key":"sk-ok"}"#, updated: 1)
            try $0.insertCredential("opencode", value: #"{"type":"oauth","key":"sk-must-not-be-read","access":"a","refresh":"r","expires":0}"#, updated: 9)
        }
        #expect(keys(account(nil), in: dir) == ["sk-ok"])
        #expect(OpenCodeLocalData.keyCredentialNames(dataDirectory: dir.url) == ["opencode-go"])
    }

    // MARK: opencode 2.5's `auth login` is an OAuth login, read only as a last resort

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func login(access: String = "oc-access", expiresIn: TimeInterval = 3_600) -> String {
        let expires = Int64((Self.now.timeIntervalSince1970 + expiresIn) * 1_000)
        return #"{"type":"oauth","methodID":"device","access":"\#(access)","refresh":"placeholder-refresh","expires":\#(expires)}"#
    }

    private func keys(_ account: AccountConfig, in dir: TemporaryDirectory, now: Date) -> [String] {
        OpenCodeLocalData.apiKeys(for: account, paths: AppPaths(home: dir.url), dataDirectory: dir.url, now: now)
    }

    @Test func opencodeLoginIsTriedAfterEveryKey() throws {
        let dir = TemporaryDirectory()
        _ = try dir.write(#"{"opencode-go":{"type":"api","key":"sk-expired"}}"#, to: "auth.json")
        try database(in: dir) { try $0.insertCredential("opencode", value: login(), updated: 9) }
        #expect(keys(account(nil), in: dir, now: Self.now) == ["sk-expired", "oc-access"])
        let file = dir.url.appending(path: "auth.json").path
        #expect(keys(account(.file(path: file, key: "opencode-go")), in: dir, now: Self.now) == ["sk-expired", "oc-access"])
        #expect(OpenCodeLocalData.signedInToOpenCode(dataDirectory: dir.url, now: Self.now))
    }

    @Test func expiredOrOtherProvidersLoginsAreNeverUsed() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) {
            try $0.insertCredential("opencode", value: login(access: "oc-expired", expiresIn: -60))
            try $0.insertCredential("openai", value: login(access: "openai-access"), updated: 2)
            try $0.insertCredential("opencode", value: login(access: "oc-inactive"), active: false, updated: 3)
        }
        #expect(keys(account(nil), in: dir, now: Self.now) == [])
        #expect(!OpenCodeLocalData.signedInToOpenCode(dataDirectory: dir.url, now: Self.now))
    }

    @Test func aFileCredentialElsewhereNeverReadsTheOpenCodeLogin() throws {
        let dir = TemporaryDirectory()
        try database(in: dir) { try $0.insertCredential("opencode", value: login()) }
        let custom = try dir.write(#"{"work":{"type":"api","key":"sk-work"}}"#, to: "other/keys.json")
        #expect(keys(account(.file(path: custom.path, key: "work")), in: dir, now: Self.now) == ["sk-work"])
    }

    @Test func aDatabaseWithoutACredentialTableIsNotSignedIn() throws {
        let dir = TemporaryDirectory()
        let db = try OpenCodeFixtureDatabase(at: dir.url.appending(path: "opencode.db"))
        try db.createV1Tables()
        db.close()
        #expect(throws: FetchError.notSignedIn) { try key(account(nil), in: dir) }
        #expect(OpenCodeLocalData.credentialNames(dataDirectory: dir.url) == [])
    }
}
