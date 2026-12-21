import AppKit

/// Calls `close` on a press outside Tokenjar: `.transient` misses a press on empty menu bar space. Global mouse monitors
/// see only other apps' events and need no Accessibility access.
struct OutsideClickWatch {
    private let install: (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any?
    private let remove: (Any) -> Void
    private var monitor: Any?

    init(
        install: @escaping (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any? = { NSEvent.addGlobalMonitorForEvents(matching: $0, handler: $1) },
        remove: @escaping (Any) -> Void = NSEvent.removeMonitor
    ) {
        self.install = install
        self.remove = remove
    }

    mutating func start(close: @escaping () -> Void) {
        guard monitor == nil else { return }
        monitor = install([.leftMouseDown, .rightMouseDown, .otherMouseDown]) { _ in close() }
    }

    mutating func stop() {
        guard let monitor else { return }
        remove(monitor)
        self.monitor = nil
    }
}
