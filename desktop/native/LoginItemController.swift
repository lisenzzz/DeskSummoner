import Foundation
import ServiceManagement

/// SMAppService is the source of truth; never register in response to launch or reading settings.
final class LoginItemController {
    private let service = SMAppService.mainApp
    private(set) var failure: String?
    private(set) var lastErrorCode: Int?

    var status: SMAppService.Status { service.status }

    var requested: Bool { status == .enabled || status == .requiresApproval }
    var statusKey: String {
        switch status {
        case .enabled: return "enabled"
        case .notRegistered: return "notRegistered"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown"
        }
    }

    var statusText: String {
        switch status {
        case .enabled: return "已启用，登录后静默常驻菜单栏。"
        case .notRegistered: return "未启用。"
        case .requiresApproval: return "等待系统批准：系统设置 → 通用 → 登录项。"
        case .notFound: return "系统未找到此应用的登录项。"
        @unknown default: return "暂时无法获取登录项状态。"
        }
    }

    func setEnabled(_ enabled: Bool) {
        failure = nil; lastErrorCode = nil
        guard enabled != requested else { return }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            lastErrorCode = (error as NSError).code
            failure = "登录项更新失败（错误 \((error as NSError).code)），已保留系统当前状态。"
        }
    }
}
