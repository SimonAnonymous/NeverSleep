import AppKit

/// A status item can move between menu bar slots without changing the button's
/// local bounds. AppKit may leave an already presented popover at the old slot.
@MainActor
final class MenuBarAnchor: NSObject {
    private weak var button: NSStatusBarButton?
    private weak var popover: NSPopover?
    private var pending = false

    init(button: NSStatusBarButton, popover: NSPopover) {
        self.button = button
        self.popover = popover
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: button)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func changed(_ note: Notification) {
        // Ignore layout events from the popover itself. The status window may
        // be replaced when the menu bar changes displays.
        if let window = note.object as? NSWindow, window !== button?.window { return }
        guard !pending else { return }
        pending = true
        // Wait for the button and window to finish a single layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            guard let popover = self.popover, popover.isShown,
                  let button = self.button, button.window != nil, !button.bounds.isEmpty else { return }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }
}
