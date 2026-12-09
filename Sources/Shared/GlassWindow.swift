#if os(macOS)
import AppKit
import SwiftUI

package struct GlassWindowBackdrop: ViewModifier {
    @Environment(\.panelGlassSettings) private var glass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    package init() {}

    package func body(content: Content) -> some View {
        if glass.style == .solid || reduceTransparency {
            content.background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        } else {
            content.modifier(ControlCenterCard())
        }
    }
}

@MainActor
package enum GlassWindow {
    private static var windows: [String: NSWindowController] = [:]
    private static var observers: [String: NSObjectProtocol] = [:]

    package static func open<Content: View>(
        id: String, title: String, size: CGSize, minimum: CGSize, frameName: String,
        @ViewBuilder content: (@escaping () -> Void) -> Content
    ) {
        NSApp.activate()
        if let existing = windows[id] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let glass = PanelGlassSettings()
        let appearance = glass.resolvedAppearance(PanelAppearance.load())
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appKitAppearance
        let view = content { [weak window] in window?.close() }
            .padding(.top, 28)
            .modifier(GlassWindowBackdrop())
            .environment(\.panelGlassSettings, glass)
            .preferredColorScheme(appearance.colorScheme)
        window.contentView = NSHostingView(rootView: view)
        window.contentMinSize = minimum
        window.setContentSize(size)
        window.center()
        window.setFrameUsingName(frameName)
        window.setFrameAutosaveName(frameName)
        let controller = NSWindowController(window: window)
        windows[id] = controller
        observers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            Task { @MainActor in
                if let observer = observers.removeValue(forKey: id) {
                    NotificationCenter.default.removeObserver(observer)
                }
                windows.removeValue(forKey: id)
            }
        }
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}
#endif
