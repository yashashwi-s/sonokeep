import AppKit

/// Gives the second click of a double click to the album the first one opened, also when opening it closed a panel in
/// a row above and the album is no longer under the pointer.
@MainActor
final class AlbumDoubleClickKeeper {
    nonisolated(unsafe) private var monitor: Any?
    private let addMonitor: (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any?
    nonisolated(unsafe) private let removeMonitor: (Any) -> Void
    private var windowNumber = 0
    private var play: (() -> Void)?
    private var tookMouseDown = false

    init(
        addMonitor: @escaping (NSEvent.EventTypeMask, @escaping (NSEvent) -> NSEvent?) -> Any? = { mask, handler in
            NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
        },
        removeMonitor: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) }
    ) {
        self.addMonitor = addMonitor
        self.removeMonitor = removeMonitor
    }

    deinit {
        if let monitor {
            removeMonitor(monitor)
        }
    }

    var isWaiting: Bool { play != nil }

    /// `click` is the event that opened the album. Anything but a mouse click (VoiceOver, a key) has no second click.
    func keep(after click: NSEvent?, play: @escaping () -> Void) {
        release()
        guard let click, click.type == .leftMouseUp else { return }
        windowNumber = click.windowNumber
        self.play = play
        monitor = addMonitor([.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    /// Returns nil for the clicks it takes. The system counts two clicks as one double click only when they are close
    /// in time and place, so the first click it does not count that way ends the wait.
    func handle(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseUp {
            guard tookMouseDown else { return event }
            tookMouseDown = false
            if event.clickCount == 2 { play?() }
            return nil
        }
        guard event.type == .leftMouseDown else { return event }
        guard event.clickCount > 1, event.windowNumber == windowNumber else {
            release()
            return event
        }
        tookMouseDown = true
        return nil
    }

    func release() {
        if let monitor { removeMonitor(monitor) }
        monitor = nil
        play = nil
        tookMouseDown = false
    }
}
