import AppKit
import ApplicationServices
import SailCore

/// The screen already supplied the name and hit point. Resolve just that hit,
/// never enumerate a window's controls, or read a field's contents.
enum ControlActivation {
    enum Route: Equatable { case pointer, press, reject }

    /// The navigator resolves the label on an OCR frame, then checks the
    /// pixels on a newer frame which normally contains no OCR results.
    /// Automatic input pins the actual event recipient, even for the front window.
    static func candidate(_ item: PlanItem, verified frame: Snapshot, recipient: UInt32?) -> String? {
        guard case .click(let spot, .single) = item.action,
              let label = item.target, (1...100).contains(label.trimmed.count), !item.needsPermission,
              !frame.focus.secure, !frame.focus.isDesktop, frame.focus.window != 0,
              recipient == frame.focus.window else { return nil }
        if !frame.words.isEmpty {
            guard let hit = try? WordLocator.locate(label, in: frame.words, partial: false),
                  !hit.requiresReview, hit.area.contains(spot) else { return nil }
        }
        return label
    }

    static func route(label: String, title: String?, enabled: Bool?, supportsPress: Bool) -> Route {
        if enabled == false { return .reject }
        guard let title, !title.trimmed.isEmpty else { return .pointer }
        guard !label.trimmed.isEmpty, title.trimmed == label.trimmed else { return .reject }
        return enabled == true && supportsPress ? .press : .pointer
    }

    private static let roles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, kAXMenuItemRole, "AXLink"
    ]

    private static func eligible(_ element: AXUIElement, pid: pid_t) throws -> String? {
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else {
            throw SailError("控件所属应用已改变，未发送点击。")
        }
        AXUIElementSetMessagingTimeout(element, 0.07)
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent"] as CFArray
        var response: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &response) == .success,
              let row = response as? [AnyObject], row.count == 3 else { return nil }
        guard (row[1] as? String) != kAXSecureTextFieldSubrole, (row[2] as? Bool) != true
        else { throw SailError("不能操作受保护的控件。") }
        return row[0] as? String
    }

    @MainActor static func perform(
        label: String, at point: CGPoint, in focus: Focus, beforeSend: () throws -> Void
    ) throws -> Bool {
        let app = AXUIElementCreateApplication(focus.process)
        AXUIElementSetMessagingTimeout(app, 0.07)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              var control = hit, var role = try eligible(control, pid: focus.process) else { return false }
        // A label painted inside a button can be the hit-test result. Never
        // follow an arbitrary ancestor chain looking for a clickable container.
        if role == kAXStaticTextRole || role == kAXImageRole {
            guard let parent = AccessibilityProbe.attribute(control, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            control = parent as! AXUIElement
            guard let container = try eligible(control, pid: focus.process) else { return false }
            role = container
        }
        guard roles.contains(role),
              case .bounds(let area) = AccessibilityProbe.frame(of: control), area.contains(point) else {
            return false
        }
        var values: CFArray?
        let keys = [kAXEnabledAttribute, kAXTitleAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(control, keys, [], &values) == .success,
              let row = values as? [AnyObject], row.count == 2 else { return false }
        let enabled = row[0] as? Bool
        let title = row[1] as? String
        var actions: CFArray?
        let canPress = AXUIElementCopyActionNames(control, &actions) == .success &&
            (actions as? [String])?.contains(kAXPressAction) == true
        switch route(label: label, title: title, enabled: enabled, supportsPress: canPress) {
        case .pointer: return false
        case .reject: throw SailError("控件名称或可用状态已改变，未发送点击。")
        case .press:
            try beforeSend()
            // An AX timeout can mean that the target already received the
            // operation. Never synthesize a second click in that case.
            guard AXUIElementPerformAction(control, kAXPressAction as CFString) == .success else {
                throw SailError("无法确认控件是否响应，已停止重复点击。")
            }
            return true
        }
    }
}
