import AppKit
import Testing
@testable import Tokenjar

@MainActor
struct OutsideClickWatchTests {
    final class FakeMonitors {
        var installed: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = []
        var removed = 0
        var watch: OutsideClickWatch {
            OutsideClickWatch(
                install: { mask, handler in self.installed.append((mask, handler)); return self.installed.count },
                remove: { _ in self.removed += 1 }
            )
        }
    }

    @Test func watchesEveryMouseButtonPressWhileShownAndStopsOnce() throws {
        let fake = FakeMonitors()
        var watch = fake.watch
        var closes = 0
        watch.start { closes += 1 }
        watch.start { closes += 1 }
        #expect(fake.installed.count == 1)
        let mask = try #require(fake.installed.first?.0)
        #expect(mask.contains(.leftMouseDown) && mask.contains(.rightMouseDown) && mask.contains(.otherMouseDown))

        let press = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        fake.installed[0].1(press)
        #expect(closes == 1)

        watch.stop()
        watch.stop()
        #expect(fake.removed == 1)
    }
}
