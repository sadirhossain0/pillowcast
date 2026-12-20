import AppKit
import SwiftUI

/// Back, forward, Home and Search for the browse window, shared with the Go menu.
/// Back and forward also follow a two-finger swipe, ⌘[ and ⌘], and a mouse's back and forward buttons.
@MainActor @Observable
final class BrowserNavigation {
    static let shared = BrowserNavigation()

    var canGoBack = false
    var canGoForward = false
    @ObservationIgnored var back: () -> Void = {}
    @ObservationIgnored var forward: () -> Void = {}
    @ObservationIgnored var home: () -> Void = {}
    @ObservationIgnored var search: () -> Void = {}

    @ObservationIgnored private var monitor: Any?
    /// Horizontal travel of the trackpad gesture in progress, in points; positive when the fingers move right.
    @ObservationIgnored private var travel: CGFloat = 0
    @ObservationIgnored private var tracking = false

    /// How far the fingers travel sideways before it counts as a swipe.
    private static let swipeDistance: CGFloat = 90

    private init() {}

    func startWatchingGestures() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe, .otherMouseUp]) { [weak self] event in
            guard let self, Self.isBrowseWindow(event.window) else { return event }
            switch event.type {
            case .swipe:
                // Three-finger swipes, when the trackpad is set up to swipe between pages that way.
                if event.deltaX > 0 { back() } else if event.deltaX < 0 { forward() }
                return event
            case .otherMouseUp:
                // Buttons 4 and 5 on a mouse are back and forward.
                if event.buttonNumber == 3 { back(); return nil }
                if event.buttonNumber == 4 { forward(); return nil }
                return event
            default:
                scrolled(event)
                return event
            }
        }
    }

    private static func isBrowseWindow(_ window: NSWindow?) -> Bool {
        window?.identifier?.rawValue.hasPrefix("main") == true
    }

    /// A two-finger sideways swipe goes back or forward, like Safari: only once whatever is under the pointer
    /// can't scroll any further that way, so rows of posters still scroll sideways.
    private func scrolled(_ event: NSEvent) {
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, event.hasPreciseScrollingDeltas else { return }
        // Momentum after the fingers lift doesn't count.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.began) {
            travel = 0
            tracking = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                && !Self.canScrollSideways(under: event, fingersRight: Self.fingersRight(event) > 0)
        }
        guard tracking else { return }
        if event.phase.contains(.changed) {
            travel += Self.fingersRight(event)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            tracking = false
            guard event.phase.contains(.ended) else { return }
            if travel > Self.swipeDistance { back() } else if travel < -Self.swipeDistance { forward() }
        }
    }

    /// Sideways movement of the fingers, positive to the right, whichever way the scroll direction is set.
    private static func fingersRight(_ event: NSEvent) -> CGFloat {
        event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
    }

    /// True when a horizontal scroll view under the pointer can still move the way this swipe pushes it.
    private static func canScrollSideways(under event: NSEvent, fingersRight: Bool) -> Bool {
        guard let content = event.window?.contentView,
              var view = content.hitTest(content.convert(event.locationInWindow, from: nil)) else { return false }
        while true {
            if let scroll = view as? NSScrollView, let document = scroll.documentView {
                let visible = scroll.contentView.bounds
                let width = document.frame.width
                if width > visible.width + 1 {
                    // Fingers moving right reveal what's to the left.
                    if fingersRight, visible.minX > 1 { return true }
                    if !fingersRight, visible.maxX < width - 1 { return true }
                }
            }
            guard let parent = view.superview else { return false }
            view = parent
        }
    }
}

/// The Go menu: Back, Forward, Home and Search.
struct GoCommands: Commands {
    private var navigation: BrowserNavigation { BrowserNavigation.shared }

    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") { navigation.back() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!navigation.canGoBack)
            Button("Forward") { navigation.forward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!navigation.canGoForward)
            Divider()
            Button("Home") { navigation.home() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Search") { navigation.search() }
                .keyboardShortcut("f", modifiers: .command)
        }
    }
}
