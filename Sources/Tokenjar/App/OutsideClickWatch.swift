import AppKit

/// Closes the popover on a press outside Tokenjar while it is shown. A transient popover closes only when another app or
/// window takes the press, so a press on empty menu bar space would leave it open. A global monitor sees presses sent to
/// other apps (never Tokenjar's own, which `.transient` and the status item handle) and needs no Accessibility access
/// for mouse events.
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
