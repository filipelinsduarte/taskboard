#if os(macOS)
import Foundation

package enum PanelNotification: String {
    case show, hide

    package var name: Notification.Name {
        Notification.Name(PanelGlassSettings.defaultsDomain + "." + rawValue + "Panel")
    }

    package func post() {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil,
                                                                      userInfo: nil, deliverImmediately: true)
    }
}
#endif
