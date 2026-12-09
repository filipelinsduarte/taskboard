#if os(macOS)
import AppKit
import Observation
import SwiftUI

enum V2NavDirection {
    case next
    case previous
}

/// Manages NSEvent monitoring for Tinder-style trackpad two-finger horizontal swipes,
/// `.swipe` events, and Left/Right/Esc keyboard navigation while the full detail view is open.
@MainActor
@Observable
final class V2SwipeNavigator {
    private enum AxisLock {
        case none, horizontal, vertical
    }

    var dragOffset: CGFloat = 0

    var dragRotation: Angle {
        Angle.degrees(Double(dragOffset) / 42.0)
    }

    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var axisLock: AxisLock = .none
    private var gestureCommitted = false
    private var lastGestureWasHorizontal = false

    private var canGoPrevious: () -> Bool = { false }
    private var canGoNext: () -> Bool = { false }
    private var onPrevious: () -> Void = {}
    private var onNext: () -> Void = {}
    private var onClose: () -> Void = {}
    private var onMarkDone: () -> Void = {}
    private var isModalPresented: () -> Bool = { false }

    private let swipeThreshold: CGFloat = 60

    static func isEditableTextInputFocused(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if let text = responder as? NSText {
            return text.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable
        }
        return false
    }

    func configure(
        canGoPrevious: @escaping () -> Bool,
        canGoNext: @escaping () -> Bool,
        onPrevious: @escaping () -> Void,
        onNext: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onMarkDone: @escaping () -> Void = {},
        isModalPresented: @escaping () -> Bool = { false }
    ) {
        self.canGoPrevious = canGoPrevious
        self.canGoNext = canGoNext
        self.onPrevious = onPrevious
        self.onNext = onNext
        self.onClose = onClose
        self.onMarkDone = onMarkDone
        self.isModalPresented = isModalPresented
    }

    func start() {
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
                guard let self else { return event }
                return self.handlePointerEvent(event)
            }
        }
    }

    func stop() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        lastGestureWasHorizontal = false
        resetGesture(animated: false)
    }

    private func handlePointerEvent(_ event: NSEvent) -> NSEvent? {
        let targetWindow = event.window ?? NSApp.keyWindow
        if isModalPresented() || targetWindow?.isSheet == true || targetWindow?.attachedSheet != nil {
            return event
        }
        switch event.type {
        case .swipe:
            return handleSwipe(event)
        case .scrollWheel:
            return handleScrollWheel(event)
        default:
            return event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let targetWindow = event.window ?? NSApp.keyWindow
        if isModalPresented() || targetWindow?.isSheet == true || targetWindow?.attachedSheet != nil {
            return event
        }
        if Self.isEditableTextInputFocused(in: targetWindow) {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Cmd+D marks the current task done and auto-advances forward
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "d" {
            onMarkDone()
            return nil
        }

        guard modifiers.isEmpty else { return event }

        switch event.keyCode {
        case 123: // Left arrow
            if canGoPrevious() { onPrevious() }
            return nil
        case 124: // Right arrow
            if canGoNext() { onNext() }
            return nil
        case 53: // Escape
            onClose()
            return nil
        default:
            return event
        }
    }

    private func handleSwipe(_ event: NSEvent) -> NSEvent? {
        if event.deltaX < 0 {
            if canGoNext() { onNext() }
            return nil
        } else if event.deltaX > 0 {
            if canGoPrevious() { onPrevious() }
            return nil
        }
        return event
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        let isHorizontalDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)

        // Ignore inertial momentum so a single swipe never moves multiple cards,
        // and consume horizontal momentum so the detail ScrollView never eats it.
        if !event.momentumPhase.isEmpty {
            let consume = axisLock == .horizontal || lastGestureWasHorizontal || isHorizontalDelta
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                lastGestureWasHorizontal = false
            }
            return consume ? nil : event
        }

        guard event.hasPreciseScrollingDeltas else {
            return isHorizontalDelta ? nil : event
        }

        switch event.phase {
        case .mayBegin:
            lastGestureWasHorizontal = false
            return isHorizontalDelta ? nil : event

        case .began:
            accumulatedX = 0
            accumulatedY = 0
            axisLock = .none
            gestureCommitted = false
            lastGestureWasHorizontal = false
            return isHorizontalDelta ? nil : event

        case .changed:
            if gestureCommitted {
                return (axisLock == .horizontal || isHorizontalDelta) ? nil : event
            }
            accumulatedX += event.scrollingDeltaX
            accumulatedY += event.scrollingDeltaY

            if axisLock == .none {
                let absX = abs(accumulatedX)
                let absY = abs(accumulatedY)
                if absX > 4 || absY > 4 {
                    axisLock = absX > absY ? .horizontal : .vertical
                } else {
                    // Consume early horizontal movement before axis lock so ScrollView doesn't eat it.
                    return isHorizontalDelta ? nil : event
                }
            }

            guard axisLock == .horizontal else {
                return isHorizontalDelta ? nil : event
            }

            // Interactive rubber-band drag feedback while finger moves horizontally
            let tryingNext = accumulatedX < 0
            let canMove = tryingNext ? canGoNext() : canGoPrevious()
            let scale: CGFloat = canMove ? 0.65 : 0.22
            let clamped = max(-96, min(96, accumulatedX * scale))
            dragOffset = clamped

            if accumulatedX <= -swipeThreshold, canGoNext() {
                gestureCommitted = true
                lastGestureWasHorizontal = true
                dragOffset = 0
                onNext()
            } else if accumulatedX >= swipeThreshold, canGoPrevious() {
                gestureCommitted = true
                lastGestureWasHorizontal = true
                dragOffset = 0
                onPrevious()
            }
            return nil

        case .ended, .cancelled:
            let wasHorizontal = axisLock == .horizontal || isHorizontalDelta
            lastGestureWasHorizontal = wasHorizontal
            resetGesture(animated: true)
            return wasHorizontal ? nil : event

        default:
            return isHorizontalDelta ? nil : event
        }
    }

    private func resetGesture(animated: Bool) {
        accumulatedX = 0
        accumulatedY = 0
        axisLock = .none
        gestureCommitted = false
        if animated {
            withAnimation(V2Theme.spring) {
                dragOffset = 0
            }
        } else {
            dragOffset = 0
        }
    }
}
#endif
