import Testing
import TokenjarCore
@testable import Tokenjar

struct SignInRecheckTests {
    @Test func keepsWaitingOnlyWhileTheLoginIsMissingOrRejected() {
        #expect(SignInRecheck.stillWaiting(after: .notSignedIn))
        #expect(SignInRecheck.stillWaiting(after: .unauthorized))
        #expect(!SignInRecheck.stillWaiting(after: nil))
        #expect(!SignInRecheck.stillWaiting(after: .timeout))
        #expect(!SignInRecheck.stillWaiting(after: .cliNotFound("kimi")))
    }
}
