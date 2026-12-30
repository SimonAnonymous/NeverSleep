import Foundation

/// System authorization and the user's in-app preference are independent.
public enum NoticePermission: String, Codable, Sendable {
    case unknown, allowed, blocked, unavailable
}

public enum ReminderRoute: Equatable, Sendable {
    case off, system, menu
}

extension Preferences {
    public var reminderRoute: ReminderRoute {
        if notify { return .system }
        return menuReminder == true ? .menu : .off
    }

    public mutating func selectReminder(_ route: ReminderRoute, permission: NoticePermission) {
        // A rejected request must not turn off a previously selected menu reminder.
        if route == .system && permission != .allowed { return }
        notify = route == .system
        menuReminder = route == .menu ? true : nil
    }
}
