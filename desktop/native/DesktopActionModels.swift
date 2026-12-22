import Foundation
import CoreGraphics

/// The eight categories are operations, not material-count/level rules.
enum SummonType: String, Codable, CaseIterable {
    case fusion, synchro, xyz, ritual, link, normal, tribute, revive
    var title: String {
        switch self {
        case .fusion: return "融合"
        case .synchro: return "同调"
        case .xyz: return "超量"
        case .ritual: return "仪式"
        case .link: return "连接"
        case .normal: return "通常"
        case .tribute: return "上级"
        case .revive: return "苏生"
        }
    }
}

enum DesktopTargetKind: String, Codable {
    case win, dock, newWindow, grave, graveApp
}

/// Only identities selected in the current desktop flow are accepted.
struct DesktopTarget: Codable, Equatable {
    let id: String
    let app: String
    let kind: DesktopTargetKind
    init(id: String, app: String, kind: DesktopTargetKind) {
        self.id = id; self.app = app; self.kind = kind
    }
    init?(payload: [String: Any]) {
        guard let id = payload["id"] as? String, let app = payload["app"] as? String,
              let raw = payload["kind"] as? String, let kind = DesktopTargetKind(rawValue: raw),
              !app.isEmpty, !id.isEmpty else { return nil }
        switch kind {
        case .win:
            guard id.hasPrefix("window:"), UInt32(id.dropFirst(7)) != nil else { return nil }
        case .dock:
            guard id == "dock:\(app)" else { return nil }
        case .newWindow:
            guard id == "new:\(app)" else { return nil }
        case .grave:
            guard id.hasPrefix("grave:"), UUID(uuidString: String(id.dropFirst(6))) != nil else { return nil }
        case .graveApp:
            guard id.hasPrefix("grave-app:"), UUID(uuidString: String(id.dropFirst(10))) != nil else { return nil }
        }
        self.init(id: id, app: app, kind: kind)
    }
    var windowID: UInt32? { kind == .win ? UInt32(id.dropFirst(7)) : nil }
    var graveID: UUID? {
        switch kind {
        case .grave: return UUID(uuidString: String(id.dropFirst(6)))
        case .graveApp: return UUID(uuidString: String(id.dropFirst(10)))
        default: return nil
        }
    }
    static func application(_ id: String) -> DesktopTarget {
        DesktopTarget(id: "dock:\(id)", app: id, kind: .dock)
    }
    static func newWindow(_ app: String) -> DesktopTarget {
        DesktopTarget(id: "new:\(app)", app: app, kind: .newWindow)
    }
    static func grave(_ id: UUID, app: String) -> DesktopTarget {
        DesktopTarget(id: "grave:\(id.uuidString)", app: app, kind: .grave)
    }
    static func graveApp(_ id: UUID, app: String) -> DesktopTarget {
        DesktopTarget(id: "grave-app:\(id.uuidString)", app: app, kind: .graveApp)
    }
}

/// A missing document recovery credential never authorizes closing by itself.
/// "close" is an explicit in-session choice for otherwise safe normal close.
enum DesktopCloseFallback: String, Codable { case minimize, close }
enum DesktopCloseCapability: String { case recoverable, fallback, blocked }
enum DesktopPendingCloseStatus { case closed, open, awaitingConfirmation, unknown }
enum DesktopMergeStatus: String { case ready, expand, blocked }
struct DesktopMergePreview {
    let status: DesktopMergeStatus
    let detail: String
    let scope: [DesktopWindowSnapshot]
}

/// CG/AX coordinates, with the primary display's top-left as the origin.
/// The pid/launch time and actual window ID must be revalidated before a write.
struct DesktopWindowSnapshot: Codable, Equatable {
    let id: UInt32?
    let pid: Int32
    let launchDate: Date?
    let app: String
    let appName: String
    let title: String
    let appURL: String?
    let documentURL: String?
    let frame: CGRect
    let minimized: Bool
    var target: DesktopTarget {
        if let id = id { return DesktopTarget(id: "window:\(id)", app: app, kind: .win) }
        return .application(app)
    }
    var label: String { title.isEmpty || title == appName ? appName : "\(appName) · \(title)" }
}

struct DesktopWindowResponse {
    let success: Bool
    let detail: String
    let window: DesktopWindowSnapshot?
    init(_ success: Bool, _ detail: String, window: DesktopWindowSnapshot? = nil) {
        self.success = success; self.detail = detail; self.window = window
    }
}

/// Deliberately bounded to explicitly selected text and source information.
/// No screenshot, keystroke synthesis, or background clipboard access.
struct DesktopContext {
    let appName: String
    let title: String
    let url: String?
    let selectedText: String?
}

struct DesktopActionStep: Codable, Equatable {
    let label: String
    let success: Bool
    let detail: String
    init(_ label: String, _ success: Bool, _ detail: String) {
        self.label = label; self.success = success; self.detail = detail
    }
    init(_ label: String, _ response: DesktopWindowResponse) {
        self.init(label, response.success, response.detail)
    }
}

struct DesktopActionReceipt: Codable {
    let operation: String
    let summary: String
    let steps: [DesktopActionStep]
    let timestamp: Date
    init(operation: String, summary: String, steps: [DesktopActionStep], timestamp: Date = Date()) {
        self.operation = operation; self.summary = summary; self.steps = steps; self.timestamp = timestamp
    }
    var passed: Bool { !steps.isEmpty && steps.allSatisfy(\.success) }
    var successful: Int { steps.filter(\.success).count }
    var shortDescription: String {
        let failures = steps.filter { !$0.success }
        if failures.isEmpty { return summary }
        let reason = failures.first.map { "\($0.label)：\($0.detail)" } ?? ""
        return "\(summary) · \(reason)"
    }
}

struct DesktopGraveEntry: Codable, Identifiable {
    var id = UUID()
    let window: DesktopWindowSnapshot
    let date: Date
    var restored: DesktopWindowSnapshot? = nil
}

struct DesktopSavedScene: Codable, Identifiable {
    var id = UUID()
    var name: String
    let date: Date
    let targets: [DesktopTarget]
    let windows: [DesktopWindowSnapshot]
}

struct DesktopActionMenuItem {
    let label: String
    let identifier: String
    let enabled: Bool
    init(_ label: String, _ identifier: String, enabled: Bool = true) {
        self.label = label; self.identifier = identifier; self.enabled = enabled
    }
}
