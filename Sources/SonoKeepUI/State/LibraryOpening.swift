import AppKit
import SonoKeepCore

/// Opens a library file. The first time after an update a large library takes many seconds, and no other window is there
/// yet: that is done beside the main thread, while a small window says what SonoKeep is waiting for.
@MainActor
enum LibraryOpening {
    /// A library that is ready sooner opens without the small window.
    private static let patience = 0.4

    private final class Work: @unchecked Sendable {
        private let finished = DispatchSemaphore(value: 0)
        private var outcome: Result<LibraryDatabase, any Error>?

        init(_ url: URL) {
            DispatchQueue.global(qos: .userInteractive).async {
                self.outcome = Result { try LibraryDatabase(url: url) }
                self.finished.signal()
            }
        }

        /// The library or the error, or nil if it is still at work after `seconds`. Asked until it answers once.
        func result(within seconds: Double) -> Result<LibraryDatabase, any Error>? {
            finished.wait(timeout: .now() + seconds) == .success ? outcome : nil
        }
    }

    /// Returns when the library is open, like `LibraryDatabase(url:)`. Not for a library that is open already.
    static func open(_ url: URL) throws -> LibraryDatabase {
        guard LibraryDatabase.needsPreparation(at: url) else { return try LibraryDatabase(url: url) }
        let work = Work(url)
        if let result = work.result(within: patience) { return try result.get() }

        let app = NSApplication.shared
        let panel = makePanel()
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.close()
        }
        while true {
            // Clicks and keys are taken and dropped. Left waiting, they would make the system say that the app hangs.
            _ = app.nextEvent(matching: input, until: Date(timeIntervalSinceNow: 0.05), inMode: .modalPanel, dequeue: true)
            if let result = work.result(within: 0) { return try result.get() }
        }
    }

    private static let input: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .mouseMoved, .scrollWheel, .keyDown, .keyUp,
    ]

    static func makePanel() -> NSPanel {
        let title = NSTextField(labelWithString: String(localized: "Opening Your Library…"))
        title.font = .preferredFont(forTextStyle: .headline)
        let detail = NSTextField(wrappingLabelWithString: String(localized: "The first time after an update, this can take a minute."))
        detail.isSelectable = false
        detail.textColor = .secondaryLabelColor
        detail.preferredMaxLayoutWidth = 320
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = true
        bar.usesThreadedAnimation = true
        bar.setAccessibilityLabel(title.stringValue)
        bar.startAnimation(nil)

        let stack = NSStackView(views: [title, bar, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 20, bottom: 20, right: 20)
        bar.widthAnchor.constraint(equalToConstant: 320).isActive = true
        // The stack keeps its left margin only: the bar and long lines went up to the right edge of the window.
        for view in stack.arrangedSubviews {
            view.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -20).isActive = true
        }

        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "SonoKeep"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.center()
        return panel
    }
}
