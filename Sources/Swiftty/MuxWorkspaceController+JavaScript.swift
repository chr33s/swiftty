import AppKit
import SwiftMuxProtocol
import SwifttyJS
import UserNotifications

extension MuxWorkspaceController {
  func handleAutomation(_ data: Data) {
    guard data.count <= 64 << 10,
      let action = try? JSONDecoder().decode(JavaScriptAction.self, from: data)
    else { return }
    switch action.kind {
    case .badge:
      NSApp.dockTile.badgeLabel = action.text.flatMap { $0.isEmpty ? nil : $0 }
    case .status:
      if let status = action.status { automationStatus.update(status) }
    case .statusReset: automationStatus.removeAll()
    case .tabIcon:
      guard let raw = action.id, let tab = TabID(raw) else { return }
      // Subscription replay includes tabs in workspaces we may show later.
      automationTabIcons[tab] = action.text
      refreshChrome()
    case .paneIcon:
      guard let raw = action.id, let pane = PaneID(raw) else { return }
      let name = action.text.flatMap { $0.isEmpty ? nil : $0 }
      guard automationPaneIcons[pane] != name else { return }
      automationPaneIcons[pane] = name
      refreshChrome()
    case .notification:
      automationNotify(action.title ?? "Swiftty", action.text ?? "")
    default: break
    }
  }

  /// Whether `js:` key bindings run here; otherwise their keys pass on to
  /// the terminal (`Keybindings.Binding.applies`).
  var performsJavaScriptActions: Bool {
    holdsLease && features.contains(.javaScriptKeyActions)
  }

  /// A `js:name` key binding: the service runs the `config.js` handler
  /// for `pane`. False (the key passes on) without control or JavaScript,
  /// or from a worker that predates `js:` bindings.
  func performJavaScriptAction(_ name: String, pane: PaneID) -> Bool {
    guard performsJavaScriptActions else { return false }
    command(.automationAction(pane: pane, name: name))
    return true
  }

  func updateAutomationFocus() {
    guard holdsLease, features.contains(.javaScript),
      window?.isKeyWindow == true, let pane = activePane,
      pane != automationFocusedPane
    else { return }
    automationFocusedPane = pane
    command(.automationFocus(pane))
  }

  func windowDidBecomeKey(_ notification: Notification) {
    placeWindowControls()
    automationFocusedPane = nil
    updateAutomationFocus()
  }
}

@MainActor
enum JavaScriptNotifications {
  private static let delegate = JavaScriptNotificationDelegate()
  static func deliver(title: String, message: String) {
    // The development command-line executable has no notification identity.
    guard Bundle.main.bundleURL.pathExtension == "app" else {
      NSLog("Swiftty notification — %@: %@", title, message)
      return
    }
    Task {
      let center = UNUserNotificationCenter.current()
      center.delegate = delegate
      do {
        guard try await center.requestAuthorization(options: [.alert, .sound])
        else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        try await center.add(
          UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
          )
        )
      } catch { NSLog("Swiftty notification: %@", String(describing: error)) }
    }
  }
}

private final class JavaScriptNotificationDelegate: NSObject,
  UNUserNotificationCenterDelegate
{
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
