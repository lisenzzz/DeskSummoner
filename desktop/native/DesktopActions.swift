import AppKit
import Foundation
import CoreGraphics

/// Coordinates explicit user actions. The adapter revalidates native window identities before writes.
/// Only recovery metadata is stored; fusion's text lives in memory (and the explicitly written pasteboard).
@MainActor
final class DesktopActions {
    private struct Undo: Codable {
        var windows: [DesktopWindowSnapshot]
        var newlyOpened: [DesktopWindowSnapshot]
        var recipeID: UUID? = nil
        // Optional to decode builds 1–6. New records identify the actual post-action state
        // so a later manual move/minimize is never silently overwritten.
        var applied: [DesktopWindowSnapshot]? = nil
    }
    private struct Stack: Codable {
        var original: [DesktopWindowSnapshot]
        var top: Int
        var stateOnly: Bool? = nil  // new groups simply hide/reveal selected windows
    }
    private struct PendingAttempt: Codable {
        var id = UUID()
        let window: DesktopWindowSnapshot
        let date: Date
        let recoverable: Bool
        var status: String
    }
    private struct PendingBatch: Codable {
        var remaining: [DesktopWindowSnapshot]
        var waiting: PendingAttempt?
        let fallback: String
        // Only exact identities explicitly authorized as fallback at commit time.
        // A legacy pending queue without this key grants no unrecoverable close.
        var allowedUnrecoverableIDs: Set<String>? = nil
    }
    private struct SceneProgress: Codable {
        var window: DesktopWindowSnapshot?
        var completed: Bool
    }
    private struct Store: Codable {
        var graveyard: [DesktopGraveEntry] = []
        var sessions: [DesktopSavedScene] = []
        var recipes: [DesktopSavedScene] = []
        var synchro: Undo?
        var ritual: Undo?
        var xyz: Stack?
        var aiTarget: String?
        // Optional keys preserve old on-disk files without migration or silent data loss.
        var pendingClose: PendingBatch?
        var synchroHistory: [Undo]?
        var ritualHistory: [Undo]?
        var xyzHistory: [Stack]?
        var sceneProgress: [String: [String: SceneProgress]]?
    }

    let controller: DesktopWindowController
    private let storageURL: URL
    private var store = Store()
    private var storageReadFailure = false
    private var fusionText: String?
    private(set) var busy = false
    private(set) var lastReceipt: DesktopActionReceipt?
    private var executionExpected: [String: DesktopWindowSnapshot] = [:]
    private var latestClosedIDs: [UUID] = []
    var latestClosedCount: Int { latestClosedIDs.filter { id in graveyard.contains { $0.id == id && (controller.recoveryAvailable($0.window) || $0.restored.flatMap(live) != nil) } }.count }
    var graveyard: [DesktopGraveEntry] { recentGraves(store.graveyard) }
    var sessions: [DesktopSavedScene] { store.sessions }
    var recipes: [DesktopSavedScene] { store.recipes }
    static let knownAI = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.openai.codex"]
    var aiTarget: String {
        get { store.aiTarget ?? Self.knownAI.first(where: { controller.allows($0) && controller.applicationURL($0) != nil }) ?? "" }
        set { store.aiTarget = newValue.isEmpty ? nil : newValue }
    }

    init(controller: DesktopWindowController? = nil, storageURL: URL? = nil) {
        self.controller = controller ?? DesktopWindowController()
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.storageURL = storageURL ?? base.appendingPathComponent("SummonPing Desktop", isDirectory: true).appendingPathComponent("desktop-actions.json")
        if FileManager.default.fileExists(atPath: self.storageURL.path) {
            do { store = try JSONDecoder().decode(Store.self, from: Data(contentsOf: self.storageURL)) }
            catch { storageReadFailure = true } // never overwrite data we could not read
        }
    }

    private func recentGraves(_ entries: [DesktopGraveEntry]) -> [DesktopGraveEntry] {
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        return Array(entries.filter { $0.date >= cutoff }.sorted { $0.date > $1.date }.prefix(100))
    }
    private func persist() -> DesktopActionStep? {
        guard !storageReadFailure else { return DesktopActionStep("本地记录", false, "无法读取原记录；未覆盖旧文件") }
        do {
            store.graveyard = recentGraves(store.graveyard)
            let data = try JSONEncoder().encode(store)
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: storageURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
            return nil
        } catch { return DesktopActionStep("本地记录", false, "本次记录未写入磁盘；当前会话仍可操作") }
    }

    /// A preflight record is committed atomically before a system write. On failure the
    /// in-memory plan remains the same as the previous durable plan.
    private func commit(_ update: (inout Store) -> Void) -> DesktopActionStep? {
        let before = store
        update(&store)
        if let error = persist() { store = before; return error }
        return nil
    }

    private func receipt(_ op: String, _ summary: String, _ steps: [DesktopActionStep], save: Bool = false) -> DesktopActionReceipt {
        var actual = steps
        if save, let error = persist() { actual.append(error) }
        let ok = actual.filter(\.success).count
        let outcome = actual.isEmpty ? "未执行" : (ok == actual.count ? "完成" : (ok > 0 ? "部分完成" : "未完成"))
        let result = DesktopActionReceipt(operation: op, summary: "\(summary) · \(outcome)", steps: actual)
        lastReceipt = result
        return result
    }
    private func rejected(_ op: String, _ text: String) -> DesktopActionReceipt {
        receipt(op, "未执行", [DesktopActionStep("操作", false, text)])
    }
    private func label(_ target: DesktopTarget) -> String {
        controller.snapshot(for: target)?.label ?? controller.name(target.app)
    }
    private func unique(_ targets: [DesktopTarget]) -> [DesktopTarget] {
        var seen = Set<String>()
        return targets.filter { seen.insert($0.id + "\u{1F}" + $0.app).inserted }
    }
    private func sameWindow(_ a: DesktopWindowSnapshot, _ b: DesktopWindowSnapshot) -> Bool {
        guard let id = a.id, b.id == id, a.app == b.app, a.pid == b.pid else { return false }
        guard a.launchDate != nil, a.launchDate == b.launchDate else { return false }
        if a.documentURL != nil || b.documentURL != nil { return a.documentURL == b.documentURL }
        return a.title == b.title
    }
    private func uniqueWindows(_ windows: [DesktopWindowSnapshot]) -> [DesktopWindowSnapshot] {
        var result: [DesktopWindowSnapshot] = []
        for window in windows where !result.contains(where: { sameWindow($0, window) }) { result.append(window) }
        return result
    }
    private func live(_ old: DesktopWindowSnapshot) -> DesktopWindowSnapshot? {
        guard old.id != nil, controller.allows(old.app), let current = controller.current(old), sameWindow(old, current) else { return nil }
        return current
    }
    private func explicitWindow(_ target: DesktopTarget) -> DesktopWindowSnapshot? {
        guard target.kind == .win, controller.allows(target.app), let id = target.windowID else { return nil }
        if let saved = executionExpected[target.id] {
            guard saved.id == id, saved.app == target.app else { return nil }
            return live(saved)
        }
        guard executionExpected.isEmpty, let current = controller.snapshot(for: target), current.id == id, current.app == target.app else { return nil }
        return current
    }
    private func existing(_ target: DesktopTarget) -> DesktopWindowSnapshot? {
        if target.kind == .win { return explicitWindow(target) }
        guard target.kind == .dock else { return nil }
        return controller.snapshot(for: target) ?? controller.windows(for: target.app).first
    }
    private func selectedWindows(_ targets: [DesktopTarget], steps: inout [DesktopActionStep]) -> [DesktopWindowSnapshot] {
        var result: [DesktopWindowSnapshot] = []
        for t in targets {
            guard let window = explicitWindow(t) else { steps.append(DesktopActionStep(controller.name(t.app), false, "该项不是可核验的明确窗口；未处理")); continue }
            if !result.contains(where: { sameWindow($0, window) }) { result.append(window) }
        }
        return result
    }
    private func allowedSnapshot(_ window: DesktopWindowSnapshot) -> Bool { controller.allows(window.app) }
    private func selectedBy(_ window: DesktopWindowSnapshot, targets: [DesktopTarget]) -> Bool {
        targets.contains { $0.app == window.app && ($0.kind == .dock || $0.windowID == window.id) }
    }

    /// Accept an already-verified source directly, without repeatedly raising existing windows.
    /// The layout itself does not require intermediate focus changes. Only a verified unminimize,
    /// if necessary, is performed here; the final target receives the single final raise.
    private func readyWindow(_ window: DesktopWindowSnapshot, preserveExisting: Bool, steps: inout [DesktopActionStep]) -> DesktopWindowSnapshot? {
        guard !preserveExisting && window.minimized else {
            steps.append(DesktopActionStep(window.label, true, preserveExisting ? "已确认当前窗口及布局" : "已确认所选窗口"))
            return window
        }
        let response = controller.setMinimized(window, false)
        steps.append(DesktopActionStep(window.label, response))
        let latest = live(window) ?? response.window.flatMap { sameWindow(window, $0) ? $0 : nil }
        guard let latest = latest, !latest.minimized else {
            if response.success { steps.append(DesktopActionStep(window.label, false, "未能再次核验窗口已展开")) }
            return nil
        }
        return latest
    }

    /// The layout's required state is geometry/visibility, not ownership of the global keyboard focus.
    /// A strict focus failure may be acknowledged as an optional handoff only if the exact window
    /// is still independently verified and visible. Ordinary open/AI actions retain strict receipts.
    private func courtesyFocus(_ window: DesktopWindowSnapshot) async -> DesktopActionStep {
        let response = await controller.raise(window)
        if response.success { return DesktopActionStep(window.label, response) }
        if let current = live(window), !current.minimized {
            return DesktopActionStep(window.label, true, "窗口已排列／展开，系统保留当前焦点。")
        }
        return DesktopActionStep(window.label, response)
    }

    /// Collect real current windows and distinguish a newly opened one from those that existed before the action.
    private func resolve(_ targets: [DesktopTarget], preserveExisting: Bool = false, steps: inout [DesktopActionStep]) async -> (windows: [DesktopWindowSnapshot], before: [DesktopWindowSnapshot], new: [DesktopWindowSnapshot]) {
        var selected: [DesktopWindowSnapshot] = [], before: [DesktopWindowSnapshot] = [], fresh: [DesktopWindowSnapshot] = []
        for target in targets {
            guard controller.allows(target.app) else { steps.append(DesktopActionStep("选择项", false, "该应用不在操作范围内")); continue }
            if let prior = existing(target), prior.id != nil {
                // Save the state before an unminimize, even if a later step is only partially successful.
                before.append(prior)
                if let ready = readyWindow(prior, preserveExisting: preserveExisting, steps: &steps) { selected.append(ready) }
                continue
            }
            guard target.kind == .dock else {
                steps.append(DesktopActionStep(controller.name(target.app), false, "所选原窗口已失效或无法核验；未打开其他窗口")); continue
            }
            let otherPrior = controller.windows(for: target.app)
            let response = await controller.open(target)
            steps.append(DesktopActionStep(controller.name(target.app), response))
            let window = response.window ?? existing(target)
            guard let window = window, window.id != nil, controller.allows(window.app), window.app == target.app else {
                steps.append(DesktopActionStep(controller.name(target.app), false, "无可验证的目标窗口")); continue
            }
            // A launch can produce a verified window without winning the foreground. The failed
            // activation is still included in the receipt, but must not invalidate usable material.
            if let old = otherPrior.first(where: { sameWindow($0, window) }) { before.append(old) }
            else { fresh.append(window) }
            if let ready = readyWindow(window, preserveExisting: preserveExisting, steps: &steps) { selected.append(ready) }
        }
        return (uniqueWindows(selected), uniqueWindows(before), uniqueWindows(fresh))
    }

    func execute(_ type: SummonType, targets: [DesktopTarget], screen: NSScreen, closeFallback: DesktopCloseFallback = .minimize, expected: [String: DesktopWindowSnapshot] = [:], aiHandoff: Bool = false, allowedUnrecoverableIDs: Set<String>? = nil) async -> DesktopActionReceipt {
        if busy { return DesktopActionReceipt(operation: type.rawValue, summary: "正在处理上一项操作", steps: [DesktopActionStep("操作", false, "请稍候")]) }
        let chosen = unique(targets)
        guard !chosen.isEmpty else { return rejected(type.rawValue, "尚未选择目标") }
        busy = true; executionExpected = expected
        defer { busy = false; executionExpected = [:] }
        switch type {
        case .normal: return await normal(chosen)
        case .tribute: return await tribute(chosen, fallback: closeFallback, allowedUnrecoverableIDs: allowedUnrecoverableIDs)
        case .revive: return await revive(chosen, screen: screen)
        case .fusion: return aiHandoff ? await fusion(chosen) : await merge(chosen)
        case .synchro: return await synchro(chosen, screen: screen)
        case .xyz: return await xyz(chosen, screen: screen)
        case .link: return await link(chosen)
        case .ritual: return await ritual(chosen, screen: screen, saved: nil)
        }
    }

    private func normal(_ targets: [DesktopTarget]) async -> DesktopActionReceipt {
        guard targets.count == 1, let target = targets.first, controller.allows(target.app) else { return rejected("normal", "通常只打开一项") }
        let result: DesktopWindowResponse
        let summary: String
        switch target.kind {
        case .newWindow:
            guard controller.canOpenNewWindow(target.app) else { return rejected("normal", "该应用不支持已验证的新窗口操作") }
            result = await controller.openNewWindow(target); summary = "通常 · 新窗口"
        case .dock:
            let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == target.app && !$0.isTerminated }
            result = running ? await controller.openBackgroundApplication(target) : await controller.open(target)
            summary = running ? "通常 · 切回应用" : "通常 · 启动应用"
        case .win:
            guard let exact = explicitWindow(target) else { return rejected("normal", "原窗口已失效；未打开其它窗口") }
            result = await controller.raise(exact); summary = "通常 · 切回窗口"
        default: return rejected("normal", "该记录只用于苏生")
        }
        return receipt("normal", summary, [DesktopActionStep(controller.name(target.app), result)])
    }

    private func pendingStatus(_ attempt: PendingAttempt) -> String {
        switch controller.pendingCloseStatus(attempt.window) {
        case .closed: return "closed"
        case .open: return "open"
        case .awaitingConfirmation: return "awaitingConfirmation"
        case .unknown: return "unknown"
        }
    }

    private func recordClosed(_ attempt: PendingAttempt, into value: inout Store) {
        // Close was independently confirmed. The grave includes both reliable recovery
        // and explicitly closed app-only records; no missing credential is fabricated.
        var entry = DesktopGraveEntry(window: attempt.window, date: Date())
        entry.id = attempt.id
        if !value.graveyard.contains(where: { $0.id == attempt.id }) { value.graveyard.insert(entry, at: 0) }
        value.graveyard = recentGraves(value.graveyard)
    }
    private func finalizeWaiting(_ attempt: PendingAttempt, steps: inout [DesktopActionStep]) -> Bool {
        if let error = commit({ value in
            recordClosed(attempt, into: &value)
            value.pendingClose?.waiting = nil
            if value.pendingClose?.remaining.isEmpty == true { value.pendingClose = nil }
        }) { steps.append(error); return false }
        let available = attempt.recoverable && controller.recoveryAvailable(attempt.window)
        if available, !latestClosedIDs.contains(attempt.id) { latestClosedIDs.append(attempt.id) }
        steps.append(DesktopActionStep(attempt.window.label, true, available ? "已核验关闭；可从墓地恢复原窗口" : "已核验关闭；仅保留应用入口"))
        return true
    }

    /// Read-only AX/CG status observation; never clicks, closes, or continues the queue.
    /// Polling returns a new receipt only when the persisted pending state actually changes.
    func reconcilePendingClosures() -> DesktopActionReceipt? {
        guard !busy, let attempt = store.pendingClose?.waiting else { return nil }
        let status = pendingStatus(attempt)
        var steps: [DesktopActionStep] = []
        if status == "closed" {
            guard finalizeWaiting(attempt, steps: &steps) else { return nil }
        } else if status != attempt.status {
            guard commit({ $0.pendingClose?.waiting?.status = status }) == nil else { return nil }
            let text = status == "open" ? "窗口仍打开；如已取消保存提示，可主动重试后续操作" : status == "awaitingConfirmation" ? "原应用仍有确认提示；请手动处理" : "窗口身份暂无法核验；待处理记录保留"
            steps.append(DesktopActionStep(attempt.window.label, false, text))
        } else { return nil }
        if store.pendingClose != nil { steps.append(DesktopActionStep("待处理队列", false, "后续关闭未自动执行；请从菜单栏主动重试")) }
        return receipt("tribute.reconcile", "上级 · 更新关闭状态", steps)
    }

    private struct PreparedWindow {
        let original: DesktopWindowSnapshot
        let exitedFullScreen: Bool
        let expandedMinimized: Bool
        let afterPrepare: DesktopWindowSnapshot
    }

    private func confirmedExpectedScope(_ targets: [DesktopTarget]) -> [DesktopWindowSnapshot]? {
        guard !targets.isEmpty, executionExpected.count == targets.count else { return nil }
        var result: [DesktopWindowSnapshot] = []
        var seen = Set<String>()
        for target in targets {
            guard target.kind == .win, controller.allows(target.app), let id = target.windowID,
                  seen.insert(target.id).inserted,
                  let saved = executionExpected[target.id],
                  saved.id == id, saved.app == target.app, saved.launchDate != nil,
                  let current = live(saved),
                  current.title == saved.title, current.documentURL == saved.documentURL else { return nil }
            result.append(current)
        }
        guard uniqueWindows(result).count == targets.count else { return nil }
        return result
    }

    private func isUnmodifiedSincePrepare(_ item: PreparedWindow) -> DesktopWindowSnapshot? {
        guard let current = live(item.original),
              sameWindow(current, item.afterPrepare),
              current.title == item.afterPrepare.title,
              current.documentURL == item.afterPrepare.documentURL,
              current.minimized == item.afterPrepare.minimized,
              !controller.isFullScreen(current),
              sameFrame(current.frame, item.afterPrepare.frame) else { return nil }
        return current
    }

    private func rollbackPrepared(_ prepared: [PreparedWindow], steps: inout [DesktopActionStep]) async {
        guard !prepared.isEmpty else { return }
        let minimizedFirst = prepared.reversed().filter { $0.expandedMinimized && !$0.exitedFullScreen }
        let fullScreenRest = prepared.reversed().filter { $0.exitedFullScreen }
        for item in minimizedFirst + fullScreenRest {
            guard let current = isUnmodifiedSincePrepare(item) else {
                if live(item.original) != nil {
                    steps.append(DesktopActionStep("回滚 · \(item.original.label)", false, "窗口在准备后已被修改；为保留当前状态，未回滚"))
                } else {
                    steps.append(DesktopActionStep("回滚 · \(item.original.label)", false, "窗口身份已失效或变化；未回滚"))
                }
                continue
            }
            if item.expandedMinimized {
                let res = controller.setMinimized(current, true)
                steps.append(DesktopActionStep("回滚 · \(item.original.label)", res.success,
                    res.success ? "已回滚恢复最小化状态" : "回滚最小化失败：\(res.detail)"))
            }
            if item.exitedFullScreen {
                guard let latest = isUnmodifiedSincePrepare(item) else {
                    steps.append(DesktopActionStep("回滚 · \(item.original.label)", false, "窗口在回滚前发生变化；未恢复全屏"))
                    continue
                }
                let res = await controller.setFullScreen(latest, true)
                steps.append(DesktopActionStep("回滚 · \(item.original.label)", res.success,
                    res.success ? "已回滚恢复全屏状态" : "回滚全屏失败：\(res.detail)"))
            }
        }
    }

    private func prepareExitFullScreen(_ windows: [DesktopWindowSnapshot], indices: [Int],
                                       steps: inout [DesktopActionStep]) async -> (updated: [DesktopWindowSnapshot], prepared: [PreparedWindow])? {
        guard !indices.isEmpty else { return (windows, []) }
        for index in indices {
            let w = windows[index]
            guard let current = live(w), current.title == w.title, current.documentURL == w.documentURL else {
                steps.append(DesktopActionStep(w.label, false, "退出全屏前原窗口身份已变化；未操作"))
                return nil
            }
            let check = controller.fullScreenPreflight(current, fullScreen: false)
            guard check.success else {
                steps.append(DesktopActionStep(w.label, check))
                return nil
            }
        }
        var updated = windows
        var prepared: [PreparedWindow] = []
        for index in indices {
            let w = updated[index]
            guard let current = live(w), current.title == w.title, current.documentURL == w.documentURL else {
                steps.append(DesktopActionStep(w.label, false, "退出全屏前原窗口身份已变化；已停止并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return nil
            }
            guard controller.isFullScreen(current) else {
                steps.append(DesktopActionStep(w.label, false, "原窗口全屏状态已意外变化；已停止并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return nil
            }
            let response = await controller.setFullScreen(current, false)
            steps.append(DesktopActionStep(w.label, response))
            guard response.success,
                  let settled = response.window ?? live(current),
                  sameWindow(current, settled),
                  settled.title == current.title,
                  settled.documentURL == current.documentURL,
                  !settled.minimized,
                  !controller.isFullScreen(settled) else {
                if let partial = live(current), !controller.isFullScreen(partial), !partial.minimized {
                    prepared.append(PreparedWindow(original: current, exitedFullScreen: true, expandedMinimized: false, afterPrepare: partial))
                }
                await rollbackPrepared(prepared, steps: &steps)
                return nil
            }
            prepared.append(PreparedWindow(original: current, exitedFullScreen: true, expandedMinimized: false, afterPrepare: settled))
            updated[index] = settled
        }
        return (updated, prepared)
    }

    private func tribute(_ targets: [DesktopTarget], fallback: DesktopCloseFallback, allowedUnrecoverableIDs: Set<String>?) async -> DesktopActionReceipt {
        guard controller.trusted else { return rejected("tribute", "需要辅助功能权限") }
        guard store.pendingClose == nil else { return rejected("tribute", "已有关闭任务待处理；请先处理原应用提示或从菜单重试/取消待处理") }
        var steps: [DesktopActionStep] = []
        var selected = selectedWindows(targets, steps: &steps)
        guard selected.count == targets.count, !selected.isEmpty else { return receipt("tribute", "上级 · 目标无法全部核验，未关闭", steps) }
        let selectedIDs=Set(selected.map{ $0.target.id })
        let allowed: Set<String>
        if fallback == .close {
            if let explicit=allowedUnrecoverableIDs { allowed=explicit.intersection(selectedIDs) }
            else { allowed=Set(selected.filter { controller.closeCapability($0) == .fallback }.map { $0.target.id }) }
        } else { allowed=[] }
        var needExitIndices: [Int] = []
        for (index, window) in selected.enumerated() {
            let capability = controller.closeCapability(window)
            if capability == .blocked { break }
            let authorizedFallback = fallback == .close && allowed.contains(window.target.id)
            if capability == .fallback && !authorizedFallback && !window.minimized && controller.isFullScreen(window) {
                needExitIndices.append(index)
            }
        }
        var prepared: [PreparedWindow] = []
        if !needExitIndices.isEmpty {
            guard confirmedExpectedScope(targets) != nil else {
                steps.append(DesktopActionStep("全屏准备", false, "需要收起的全屏窗口缺少完整已确认的窗口范围；未退出全屏，未关闭或收起任何窗口"))
                return receipt("tribute", "上级 · 未执行", steps)
            }
            guard let outcome = await prepareExitFullScreen(selected, indices: needExitIndices, steps: &steps) else {
                return receipt("tribute", "上级 · 全屏准备失败，未关闭或收起窗口", steps)
            }
            selected = outcome.updated
            prepared = outcome.prepared
        }
        let batch = PendingBatch(remaining: selected, waiting: nil, fallback: fallback.rawValue, allowedUnrecoverableIDs: allowed)
        if let error = commit({ $0.pendingClose = batch }) {
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("tribute", "上级 · 未能保存关闭计划", steps + [error])
        }
        latestClosedIDs = []
        return await processPending(steps, operation: "tribute")
    }

    private func processPending(_ initial: [DesktopActionStep], operation: String) async -> DesktopActionReceipt {
        var steps = initial, closed = 0, recoverable = 0, minimized = 0
        guard store.pendingClose != nil else { return rejected(operation, "没有待处理关闭任务") }
        if let waiting = store.pendingClose?.waiting {
            switch pendingStatus(waiting) {
            case "closed":
                guard finalizeWaiting(waiting, steps: &steps) else { return receipt(operation, "上级 · 关闭状态未保存", steps) }
                closed += 1; if waiting.recoverable && controller.recoveryAvailable(waiting.window) { recoverable += 1 }
            case "open":
                // Explicit menu action authorizes retry of the still verified original window.
                if let error = commit({ value in value.pendingClose?.remaining.insert(waiting.window, at: 0); value.pendingClose?.waiting = nil }) { return receipt(operation, "上级 · 重试未开始", steps + [error]) }
            default:
                steps.append(DesktopActionStep(waiting.window.label, false, "原窗口仍有确认提示或身份不确定；未重试关闭"))
                return receipt(operation, "上级 · 等待处理", steps)
            }
        }
        while let batch = store.pendingClose, let original = batch.remaining.first {
            guard let window = live(original) else {
                // A user-initiated retry can discard a positively gone, never-attempted item.
                // It is not counted as our close and never acquires a fabricated grave record.
                if operation == "tribute.retry",controller.definitelyGone(original){
                    steps.append(DesktopActionStep(original.label,false,"原窗口已不存在；未计为本次关闭，重试剩余明确目标"))
                    if let error=commit({value in value.pendingClose?.remaining.removeFirst();if value.pendingClose?.remaining.isEmpty==true{value.pendingClose=nil}}){steps.append(error);break}
                    continue
                }
                steps.append(DesktopActionStep(original.label, false, "关闭前原窗口已失效或无法核验；后续操作暂停"))
                break
            }
            let capability = controller.closeCapability(window)
            if capability == .blocked {
                steps.append(DesktopActionStep(window.label, false, "窗口状态不安全；未关闭，后续操作暂停"))
                break
            }
            let authorizedFallback = batch.fallback == DesktopCloseFallback.close.rawValue && batch.allowedUnrecoverableIDs?.contains(original.target.id) == true
            if capability == .fallback && !authorizedFallback {
                let outcome = controller.setMinimized(window, true)
                let explanation = batch.fallback == DesktopCloseFallback.close.rawValue
                    ? "此窗口没有明确授权不可恢复关闭；仅收起，未关闭"
                    : "无可靠原窗恢复入口；按默认策略仅收起"
                steps.append(DesktopActionStep(window.label, outcome.success, outcome.success ? explanation : outcome.detail))
                guard outcome.success else { break }
                minimized += 1
                if let error = commit({ value in
                    value.pendingClose?.remaining.removeFirst()
                    if value.pendingClose?.remaining.isEmpty == true { value.pendingClose = nil }
                }) { steps.append(error); break }
                continue
            }
            let waiting = PendingAttempt(window: window, date: Date(), recoverable: capability == .recoverable, status: "requested")
            // Never ask the system to close until this exact recovery / pending record is durable.
            if let error = commit({ value in value.pendingClose?.remaining.removeFirst(); value.pendingClose?.waiting = waiting }) { steps.append(error); break }
            let result = await controller.closeWindow(window, allowUnrecoverable: authorizedFallback)
            let status = pendingStatus(waiting)
            if status == "closed" {
                guard finalizeWaiting(waiting, steps: &steps) else { break }
                closed += 1; if waiting.recoverable && controller.recoveryAvailable(waiting.window) { recoverable += 1 }
            } else {
                if let error=commit({ $0.pendingClose?.waiting?.status = status }){steps.append(error)}
                steps.append(DesktopActionStep(window.label, false, result.success ? "关闭请求已提交，尚不能独立核验原窗口已消失" : result.detail))
                break
            }
        }
        if store.pendingClose?.remaining.isEmpty == true, store.pendingClose?.waiting == nil { _ = commit({ $0.pendingClose = nil }) }
        let waitingCount = (store.pendingClose?.remaining.count ?? 0) + (store.pendingClose?.waiting == nil ? 0 : 1)
        if waitingCount > 0 { steps.append(DesktopActionStep("待处理", false, "\(waitingCount) 项未执行/未核验；请先处理提示，再从菜单主动重试")) }
        return receipt(operation, "上级 · 已关闭 \(closed) 个 · 可恢复 \(recoverable) 个\(minimized>0 ? " · 仅收起 \(minimized) 个" : "")\(waitingCount>0 ? " · \(waitingCount) 项待处理" : "")", steps)
    }

    private func snapshotWithOriginalLayout(_ current: DesktopWindowSnapshot, _ original: DesktopWindowSnapshot) -> DesktopWindowSnapshot {
        DesktopWindowSnapshot(id: current.id, pid: current.pid, launchDate: current.launchDate, app: current.app, appName: current.appName, title: current.title, appURL: current.appURL, documentURL: current.documentURL, frame: original.frame, minimized: original.minimized)
    }

    private func restoreGrave(_ id: UUID, appOnly: Bool, screen: NSScreen, steps: inout [DesktopActionStep]) async {
        guard let entry = graveyard.first(where: { $0.id == id }) else { steps.append(DesktopActionStep("墓地", false, "该记录不存在或已超出保存期限")); return }
        guard controller.allows(entry.window.app) else { steps.append(DesktopActionStep(entry.window.label, false, "该应用不在操作范围内")); return }
        if appOnly {
            let response = await controller.open(.application(entry.window.app))
            steps.append(DesktopActionStep(entry.window.appName, response.success, response.success ? "仅打开应用；不表示恢复原窗口" : response.detail))
            return
        }
        let start = steps.count
        var recovered: DesktopWindowSnapshot?
        if let known = entry.restored, let current = live(known) {
            let desired = snapshotWithOriginalLayout(current, entry.window)
            _ = restoreLive(desired, screen: screen, steps: &steps)
            recovered = live(current) ?? current
        } else if let known=entry.restored,!controller.definitelyGone(known){
            steps.append(DesktopActionStep(entry.window.label,false,"先前恢复的精确窗口暂无法核验；避免重复打开，未另开窗口"));return
        } else if controller.recoveryAvailable(entry.window) {
            let response = await controller.restore(entry.window)
            steps.append(DesktopActionStep(entry.window.label, response))
            if let result = response.window, result.app == entry.window.app,result.id != nil { recovered = result }
            else if response.success {steps.append(DesktopActionStep(entry.window.label,false,"已请求恢复，但无法核验原窗口身份"))}
        } else {
            steps.append(DesktopActionStep(entry.window.label, false, "原窗口无可靠恢复入口；只能明确选择打开应用")); return
        }
        if let recovered = recovered {
            if let error = commit({ value in if let i = value.graveyard.firstIndex(where: { $0.id == id }) { value.graveyard[i].restored = recovered } }) { steps.append(error) }
            else if steps.count>start,steps[start...].allSatisfy({$0.success}){latestClosedIDs.removeAll{$0==id}}
        }
    }
    private func revive(_ targets: [DesktopTarget], screen: NSScreen) async -> DesktopActionReceipt {
        guard targets.count == 1, let target = targets.first, let id = target.graveID,
              target.kind == .grave || target.kind == .graveApp,
              let entry = graveyard.first(where: { $0.id == id }), entry.window.app == target.app else { return rejected("revive", "苏生必须选择一条真实墓地记录") }
        if let error = persist() { return receipt("revive", "苏生 · 未开始恢复", [error]) }
        var steps: [DesktopActionStep] = []
        await restoreGrave(id, appOnly: target.kind == .graveApp, screen: screen, steps: &steps)
        return receipt("revive", target.kind == .graveApp ? "苏生 · 仅打开应用" : "苏生 · 恢复指定窗口", steps)
    }

    private func merge(_ targets: [DesktopTarget]) async -> DesktopActionReceipt {
        guard controller.trusted else { return rejected("fusion", "需要辅助功能权限") }
        var steps: [DesktopActionStep] = []
        let exact = selectedWindows(targets, steps: &steps)
        guard targets.count >= 2, exact.count == targets.count, Set(exact.map(\.app)).count == 1 else {
            return receipt("fusion", "融合 · 未合并", steps + [DesktopActionStep("合并范围", false, "请选择同一应用的至少两个可核验窗口")])
        }
        let precise = exact.map(\.target)
        let minimizedIndices = exact.indices.filter { exact[$0].minimized }
        let fullScreenIndices = exact.indices.filter { !exact[$0].minimized && controller.isFullScreen(exact[$0]) }
        if minimizedIndices.isEmpty && fullScreenIndices.isEmpty {
            let preview = controller.mergePreview(precise)
            guard preview.status == .ready, preview.scope.count == exact.count,
                  preview.scope.allSatisfy({ candidate in exact.contains { sameWindow(candidate, $0) } }) else {
                return receipt("fusion", "融合 · 未合并", [DesktopActionStep("原生合并范围", false, preview.status == .ready ? "原生范围不是此处明确选择的窗口" : preview.detail)])
            }
            let result = await controller.mergeWindows(precise)
            return receipt("fusion", "融合 · 原生窗口合并", [DesktopActionStep(exact[0].appName, result)])
        }

        guard let confirmed = confirmedExpectedScope(targets), confirmed.count == exact.count else {
            steps.append(DesktopActionStep("合并范围", false, "所选包含全屏或最小化窗口，缺少完整已确认的窗口范围；未退出全屏或展开，未合并"))
            return receipt("fusion", "融合 · 未合并", steps)
        }
        let (prepPreview, prepCount) = controller.selectionMergePreview(precise)
        guard prepPreview.status == .ready, prepCount > 0, prepPreview.scope.count == confirmed.count,
              prepPreview.scope.allSatisfy({ candidate in confirmed.contains { sameWindow(candidate, $0) } }) else {
            let detail = prepPreview.status == .ready ? "原生准备范围不是此处明确选择的窗口；未操作" : prepPreview.detail
            return receipt("fusion", "融合 · 未合并", steps + [DesktopActionStep("原生合并范围", false, detail)])
        }

        for index in minimizedIndices {
            let check = controller.minimizePreflight(confirmed[index], minimized: false)
            guard check.success else {
                steps.append(DesktopActionStep(confirmed[index].label, check))
                return receipt("fusion", "融合 · 准备预检失败，未合并", steps)
            }
        }
        for index in fullScreenIndices {
            let check = controller.fullScreenPreflight(confirmed[index], fullScreen: false)
            guard check.success else {
                steps.append(DesktopActionStep(confirmed[index].label, check))
                return receipt("fusion", "融合 · 准备预检失败，未合并", steps)
            }
        }

        var working = confirmed
        var prepared: [PreparedWindow] = []

        // Expand selected minimized windows first before exiting full screen.
        for index in minimizedIndices {
            let w = working[index]
            guard let current = live(w), current.title == w.title, current.documentURL == w.documentURL, current.minimized else {
                steps.append(DesktopActionStep(w.label, false, "展开前原窗口身份或最小化状态已变化；已停止并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("fusion", "融合 · 准备失败，未合并", steps)
            }
            let response = controller.setMinimized(current, false)
            steps.append(DesktopActionStep(w.label, response))
            guard response.success else {
                if let partial = live(current), !partial.minimized {
                    prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: partial))
                }
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("fusion", "融合 · 准备失败，未合并", steps)
            }
            guard let settled = await controller.waitWindowSettled(current, requireOnscreen: false) else {
                let observed = live(current) ?? response.window ?? current
                if !observed.minimized {
                    prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: observed))
                }
                steps.append(DesktopActionStep(w.label, false, "窗口展开后未能核验布局稳定；已停止合并并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("fusion", "融合 · 准备失败，未合并", steps)
            }
            prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: settled))
            working[index] = settled
        }

        if !fullScreenIndices.isEmpty {
            guard let outcome = await prepareExitFullScreen(working, indices: fullScreenIndices, steps: &steps) else {
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("fusion", "融合 · 全屏准备失败，未合并", steps)
            }
            working = outcome.updated
            prepared.append(contentsOf: outcome.prepared)
        }

        var verifiedStrict = false
        var lastStrict: DesktopMergePreview?
        var allOnActiveSpace = false
        var allIntact = false
        for attempt in 0..<12 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 120_000_000) }
            var currentAll: [DesktopWindowSnapshot] = []
            allIntact = true
            allOnActiveSpace = true
            for w in working {
                guard let liveW = live(w), liveW.title == w.title, liveW.documentURL == w.documentURL,
                      !liveW.minimized, !controller.isFullScreen(liveW) else {
                    allIntact = false; break
                }
                if !controller.isOnActiveSpace(liveW) { allOnActiveSpace = false }
                currentAll.append(liveW)
            }
            guard allIntact else { continue }
            let strict = controller.mergePreview(precise)
            lastStrict = strict
            if allOnActiveSpace,
               strict.status == .ready,
               strict.scope.count == working.count,
               strict.scope.allSatisfy({ candidate in currentAll.contains { sameWindow(candidate, $0) } }) {
                verifiedStrict = true
                break
            }
        }

        guard verifiedStrict else {
            let reason: String
            if !allIntact {
                reason = "准备完成后所选窗口身份或状态已变化；已停止合并并回滚本次准备。"
            } else if !allOnActiveSpace {
                reason = "所选窗口退出全屏或展开后位于不同的桌面空间（Space），无法在当前空间安全合并；已回滚本次准备。"
            } else if let last = lastStrict {
                switch last.status {
                case .expand:
                    reason = "准备后原生合并范围包含未选窗口（共 \(last.scope.count) 个）；为避免扩大范围已停止合并并回滚本次准备。"
                case .ready:
                    reason = "准备后原生合并范围不再与所选窗口一致；已停止合并并回滚本次准备。"
                case .blocked:
                    reason = "\(last.detail) 已回滚本次准备的窗口。"
                }
            } else {
                reason = "准备后未能通过严格原生合并安全核验；已回滚本次准备。"
            }
            steps.append(DesktopActionStep("原生合并核验", false, reason))
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("fusion", "融合 · 准备后未通过合并核验", steps)
        }

        let result = await controller.mergeWindows(precise)
        steps.append(DesktopActionStep(working[0].appName, result))
        if !result.success {
            let noMergeMutation = !result.detail.contains("已独立核验移动") && working.allSatisfy { w in
                guard let current = live(w) else { return false }
                return current.title == w.title && current.documentURL == w.documentURL &&
                    !current.minimized && !controller.isFullScreen(current)
            }
            if noMergeMutation {
                await rollbackPrepared(prepared, steps: &steps)
            }
        }
        return receipt("fusion", "融合 · 原生窗口合并", steps)
    }

    private func isAI(_ id: String) -> Bool { Self.knownAI.contains(id) || (!aiTarget.isEmpty && id == aiTarget) }
    private func copyFusion(_ text: String) -> DesktopActionStep {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(text, forType: .string)
        return DesktopActionStep("融合上下文", copied, copied ? "已复制，需手动粘贴；未发送" : "无法写入剪贴板")
    }
    private func fusion(_ targets: [DesktopTarget]) async -> DesktopActionReceipt {
        // The last clicked AI is the explicit destination. Other AI windows
        // may themselves be selected source material (e.g. Claude + ChatGPT).
        let selectedAI = targets.last.flatMap { isAI($0.app) && controller.allows($0.app) ? $0.app : nil }
        let destination = selectedAI ?? aiTarget
        let sources = targets.filter { $0.app != destination }
        var steps: [DesktopActionStep] = [], parts: [String] = [], seen = Set<String>()
        var left = 20_000
        for target in sources {
            guard target.kind == .win || target.kind == .dock else {steps.append(DesktopActionStep("来源",false,"该项不属于明确选择的窗口或应用"));continue}
            guard controller.allows(target.app) else { steps.append(DesktopActionStep("来源", false, "该应用不在操作范围内")); continue }
            guard target.kind != .win || existing(target) != nil else { steps.append(DesktopActionStep(controller.name(target.app), false, "来源窗口已失效")); continue }
            // Context adapter is bounded to AX selected text/URL/metadata; never reads existing pasteboard.
            let context = controller.context(for: target)
            var fields = ["来源：\(String(context.appName.prefix(300)))"]
            if !context.title.isEmpty { fields.append("窗口：\(String(context.title.prefix(500)))") }
            if let url = context.url, !url.isEmpty { fields.append("网址／文档：\(String(url.prefix(2_000)))") }
            if let text = context.selectedText, !text.isEmpty { fields.append("选中文字：\n\(String(text.prefix(12_000)))") }
            let joined = fields.joined(separator: "\n")
            if seen.insert(joined).inserted, left > 0 {
                let bounded = String(joined.prefix(left)); parts.append(bounded); left -= bounded.count + 8
                steps.append(DesktopActionStep("来源 · \(controller.name(target.app))", true, context.selectedText?.isEmpty == false ? "已整理选中文字与可用来源信息" : "已整理可用来源信息；无可用选中文字"))
            }
        }
        guard !parts.isEmpty else { return receipt("fusion", "融合 · 没有可交接来源", steps + [DesktopActionStep("上下文", false, "请选择至少一个非 AI 来源窗口或应用")]) }
        let text = "以下是我选择的桌面上下文，请根据需要使用这些来源：\n\n" + parts.enumerated().map { "【来源 \($0.offset + 1)】\n\($0.element)" }.joined(separator: "\n\n")
        fusionText = text
        steps.append(copyFusion(text))
        if !destination.isEmpty, controller.allows(destination), controller.applicationURL(destination) != nil {
            if selectedAI != nil { aiTarget = destination }
            let target = targets.last(where: { $0.app == destination }) ?? .application(destination)
            let response = await controller.open(target)
            steps.append(DesktopActionStep("AI · \(controller.name(destination))", response))
        } else {
            steps.append(DesktopActionStep("AI", false, "没有可用的默认 AI；可手动粘贴到其他应用"))
        }
        return receipt("fusion", "融合 · 上下文交接（不自动发送）", steps, save: selectedAI != nil)
    }

    /// Undo never reopens closed windows or closes newly opened ones. Persistent link/grave recovery is explicit.
    private func fittingFrame(_ rect: CGRect, on screen: NSScreen) -> CGRect {
        let titleBar = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(36, rect.height))
        if NSScreen.screens.map({ DesktopWindowController.visibleFrame($0) }).contains(where: { $0.intersection(titleBar).width >= min(80, rect.width) && $0.intersection(titleBar).height >= min(24, titleBar.height) }) { return rect }
        let visible = DesktopWindowController.visibleFrame(screen)
        let width = min(rect.width, visible.width), height = min(rect.height, visible.height)
        return CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    }
    private func restoreLive(_ original: DesktopWindowSnapshot, screen: NSScreen, steps: inout [DesktopActionStep]) -> Bool {
        guard var current = live(original) else {
            steps.append(DesktopActionStep(original.label, false, controller.definitelyGone(original) ? "原窗口已关闭或身份变化；未重新打开" : "暂不能核验原窗口；已保留恢复记录"))
            return false
        }
        var ok = true
        let frame = fittingFrame(original.frame, on: screen)
        if current.minimized && current.frame != frame {
            let unmin = controller.setMinimized(original, false); steps.append(DesktopActionStep(original.label, unmin)); ok = ok && unmin.success
            if let latest = unmin.window, sameWindow(original, latest) { current = latest }
            else if let latest = live(original) { current = latest }
        }
        if current.frame != frame {
            let response = controller.setFrame(original, frame); steps.append(DesktopActionStep(original.label, response)); ok = ok && response.success
            if let latest = response.window, sameWindow(original, latest) { current = latest }
            else if let latest = live(original) { current = latest }
        }
        if current.minimized != original.minimized {
            let response = controller.setMinimized(original, original.minimized); steps.append(DesktopActionStep(original.label, response)); ok = ok && response.success
        }
        if ok { steps.append(DesktopActionStep(original.label, true, frame == original.frame ? "已恢复原布局与收起状态" : "原显示位置不可用，已调整到当前显示器")) }
        return ok
    }
    private func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX-b.minX) <= 6 && abs(a.minY-b.minY) <= 6 && abs(a.width-b.width) <= 6 && abs(a.height-b.height) <= 6
    }
    private func sameState(_ a: DesktopWindowSnapshot, _ b: DesktopWindowSnapshot) -> Bool {
        sameWindow(a,b) && sameFrame(a.frame,b.frame) && a.minimized == b.minimized
    }
    private func restoreUndo(_ value: Undo, screen: NSScreen, steps: inout [DesktopActionStep]) -> Undo? {
        var remaining: [DesktopWindowSnapshot] = [], fresh: [DesktopWindowSnapshot] = [], retryWritten: [DesktopWindowSnapshot] = []
        for window in value.windows {
            if let applied = value.applied {
                // New records only undo actual writes, and do not overwrite later manual changes.
                guard let written = applied.first(where: { sameWindow($0, window) }) else { continue }
                if let current = live(window), !sameState(current, written) {
                    steps.append(DesktopActionStep(window.label, false, "窗口在本次操作后已改变；为保留手动调整，不覆盖")); continue
                }
            }
            if !restoreLive(window, screen: screen, steps: &steps), !controller.definitelyGone(window) {
                remaining.append(window)
                if let current=live(window) ?? value.applied?.first(where:{sameWindow(window,$0)}){retryWritten.append(current)}
            }
        }
        // Only build 1–6 legacy plans may include freshly opened windows; no new organization
        // implicitly opens windows or restores prior unrelated work.
        for window in value.newlyOpened {
            guard let current = live(window) else {
                if controller.definitelyGone(window) { steps.append(DesktopActionStep(window.label, true, "本次新开窗口已不存在")) }
                else { steps.append(DesktopActionStep(window.label, false, "暂不能核验本次新开窗口；已保留恢复记录")); fresh.append(window) }
                continue
            }
            if current.minimized { steps.append(DesktopActionStep(window.label, true, "本次新开窗口已收起")); continue }
            let result = controller.setMinimized(current, true)
            steps.append(DesktopActionStep(window.label, result)); if !result.success { fresh.append(window) }
        }
        return remaining.isEmpty && fresh.isEmpty ? nil : Undo(windows: remaining, newlyOpened: fresh, recipeID: value.recipeID,
            applied: value.applied == nil ? nil : retryWritten)
    }

    private func protectOrganisation(_ op: String, steps: inout [DesktopActionStep]) -> Bool {
        guard controller.trusted else { steps.append(DesktopActionStep("辅助功能", false, "需要辅助功能权限")); return false }
        if let error = persist() { steps.append(error); return false }
        return true
    }
    private func archiveUndo(_ value: inout Store, ritual: Bool) {
        if ritual {
            if let old = value.ritual { var history = value.ritualHistory ?? []; history.insert(old, at:0); value.ritualHistory = history }
        } else if let old = value.synchro { var history = value.synchroHistory ?? []; history.insert(old, at:0); value.synchroHistory = history }
    }
    private func recordActualChanges(_ original: [DesktopWindowSnapshot], intended: [DesktopWindowSnapshot]) -> Undo? {
        var before: [DesktopWindowSnapshot] = [], after: [DesktopWindowSnapshot] = []
        for window in original {
            // Unknown reads retain the exact planned snapshot as a guarded recovery record;
            // it cannot silently overwrite a state that does not match the intended write.
            let current = live(window) ?? intended.first(where: { sameWindow(window,$0) })
            if let current = current, !sameState(current, window) { before.append(window); after.append(current) }
        }
        return before.isEmpty ? nil : Undo(windows: before, newlyOpened: [], applied: after)
    }
    private func tileFrames(_ n: Int, screen: NSScreen) -> [CGRect] {
        let r = DesktopWindowController.visibleFrame(screen).insetBy(dx: 6, dy: 6)
        guard n > 0 else { return [] }
        if n == 1 { return [r] }
        let gap: CGFloat = 8
        if n == 3 {
            let left = (r.width - gap) * 0.52, right = r.width - gap - left, half = (r.height - gap) / 2
            return [CGRect(x: r.minX, y: r.minY, width: left, height: r.height), CGRect(x: r.minX + left + gap, y: r.minY, width: right, height: half), CGRect(x: r.minX + left + gap, y: r.minY + half + gap, width: right, height: half)]
        }
        let columns = max(2, Int(ceil(sqrt(Double(n))))), rows = Int(ceil(Double(n) / Double(columns)))
        let h = (r.height - CGFloat(rows - 1) * gap) / CGFloat(rows)
        return (0..<n).map { i in
            let row = i / columns, col = i % columns, count = min(columns, n - row * columns)
            let w = (r.width - CGFloat(count - 1) * gap) / CGFloat(count)
            return CGRect(x: r.minX + CGFloat(col) * (w + gap), y: r.minY + CGFloat(row) * (h + gap), width: w, height: h)
        }
    }
    private func currentScreenWindows(_ screen: NSScreen) -> [DesktopWindowSnapshot] {
        let area = DesktopWindowController.visibleFrame(screen)
        let otherAreas = NSScreen.screens.filter { $0 != screen }.map { DesktopWindowController.visibleFrame($0) }
        func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let i = a.intersection(b)
            return i.isNull ? 0 : i.width * i.height
        }
        return controller.windows(on: screen).filter { window in
            let local = overlap(area, window.frame)
            return allowedSnapshot(window) && local > 0 && otherAreas.allSatisfy { local > overlap($0, window.frame) }
        }
    }
    private func settledScreenWindows(_ screen: NSScreen) async -> [DesktopWindowSnapshot] {
        // An immediately replayed recipe or a new arrangement may follow
        // an AppKit unminimize animation. Give that transition a short,
        // asynchronous settle before capturing the explicit affected screen.
        // Warm currently visible exact identities, then take the latest
        // screen-only snapshot (do not include a window the user just moved
        // to another display or Space).
        _ = currentScreenWindows(screen)
        try? await Task.sleep(nanoseconds: 180_000_000)
        return currentScreenWindows(screen)
    }
    private func hideCandidates(_ current: [DesktopWindowSnapshot], excluding: [DesktopWindowSnapshot], targets: [DesktopTarget], savedIntents: [DesktopWindowSnapshot] = []) -> [DesktopWindowSnapshot] {
        current.filter { window in
            allowedSnapshot(window) && !window.minimized && !selectedBy(window, targets: targets)
                && !excluding.contains(where: { sameWindow($0, window) })
                && !savedIntents.contains(where: { intended in intended.app == window.app && intended.documentURL != nil && intended.documentURL == window.documentURL })
        }
    }
    private func hideOthers(_ current: [DesktopWindowSnapshot], excluding: [DesktopWindowSnapshot], targets: [DesktopTarget], savedIntents: [DesktopWindowSnapshot] = [], steps: inout [DesktopActionStep]) -> [DesktopWindowSnapshot] {
        var changed: [DesktopWindowSnapshot] = []
        for window in hideCandidates(current, excluding: excluding, targets: targets, savedIntents: savedIntents) {
            guard let exact = live(window), !exact.minimized else { continue }
            let result = controller.setMinimized(window, true)
            steps.append(DesktopActionStep(window.label, result))
            if result.success || result.window?.minimized == true || live(window)?.minimized == true { changed.append(window) }
        }
        return changed
    }

    private func synchro(_ targets: [DesktopTarget], screen: NSScreen) async -> DesktopActionReceipt {
        var steps: [DesktopActionStep] = []
        guard protectOrganisation("synchro", steps: &steps) else { return receipt("synchro", "同调 · 未开始新布局", steps) }
        let selected = selectedWindows(targets, steps: &steps)
        guard !selected.isEmpty else { return receipt("synchro", "同调 · 没有可排列窗口", steps) }
        // No enumeration or manipulation of non-selected windows, even if a different
        // organization remains active. Older recovery records are preserved but not executed.
        var count = selected.count
        while count > 1 && tileFrames(count,screen:screen).contains(where: { $0.width < 210 || $0.height < 145 }) { count -= 1 }
        let chosenInitial = Array(selected.prefix(count)), frames = tileFrames(count, screen: screen)
        if count < selected.count {
            for window in selected.dropFirst(count) { steps.append(DesktopActionStep(window.label, false, "本显示器没有足够空间安全排列此窗；保持原样")) }
        }

        let fullScreenIndices = chosenInitial.indices.filter { !chosenInitial[$0].minimized && controller.isFullScreen(chosenInitial[$0]) }
        let minimizedIndices = chosenInitial.indices.filter { chosenInitial[$0].minimized }

        if !fullScreenIndices.isEmpty {
            guard confirmedExpectedScope(targets) != nil else {
                steps.append(DesktopActionStep("全屏准备", false, "所选包含全屏窗口，缺少完整已确认的窗口范围；未退出全屏，未调整布局"))
                return receipt("synchro", "同调 · 未开始新布局", steps)
            }
        }
        for window in chosenInitial where controller.isApplicationHidden(window) {
            steps.append(DesktopActionStep(window.label, false, "所属应用当前已隐藏，无法在当前桌面真实平铺；未调整布局"))
            return receipt("synchro", "同调 · 未开始新布局", steps)
        }

        let ordinary = chosenInitial.filter { !$0.minimized && !controller.isFullScreen($0) }
        if !ordinary.isEmpty {
            let activeCount = ordinary.filter { controller.isOnActiveSpace($0) }.count
            if activeCount > 0 && activeCount < ordinary.count {
                steps.append(DesktopActionStep("空间核验", false, "所选窗口位于不同的普通桌面空间（Space），macOS 无法将它们真实平铺在一起；未调整布局"))
                return receipt("synchro", "同调 · 跨空间无法平铺", steps)
            }
            if fullScreenIndices.isEmpty && activeCount == 0 {
                steps.append(DesktopActionStep("空间核验", false, "所选窗口不在当前活动桌面空间（Space），无法在当前屏幕真实平铺；未调整布局"))
                return receipt("synchro", "同调 · 跨空间无法平铺", steps)
            }
        }

        if !fullScreenIndices.isEmpty {
            for index in minimizedIndices {
                let check = controller.minimizePreflight(chosenInitial[index], minimized: false)
                guard check.success else {
                    steps.append(DesktopActionStep(chosenInitial[index].label, check))
                    return receipt("synchro", "同调 · 展开准备失败，未调整布局", steps)
                }
            }
        }

        var working = chosenInitial
        var prepared: [PreparedWindow] = []
        if !fullScreenIndices.isEmpty {
            guard let outcome = await prepareExitFullScreen(working, indices: fullScreenIndices, steps: &steps) else {
                return receipt("synchro", "同调 · 全屏准备失败，未调整布局", steps)
            }
            working = outcome.updated
            prepared.append(contentsOf: outcome.prepared)
        }
        for index in minimizedIndices {
            let w = working[index]
            guard let current = live(w), current.title == w.title, current.documentURL == w.documentURL, current.minimized else {
                steps.append(DesktopActionStep(w.label, false, "展开前原窗口身份或状态已变化；已停止并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("synchro", "同调 · 展开准备失败，未调整布局", steps)
            }
            let response = controller.setMinimized(current, false)
            steps.append(DesktopActionStep(w.label, response))
            guard response.success else {
                if let partial = live(current), !partial.minimized {
                    prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: partial))
                }
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("synchro", "同调 · 展开准备失败，未调整布局", steps)
            }
            guard let settled = await controller.waitWindowSettled(current, requireOnscreen: false) else {
                let observed = live(current) ?? response.window ?? current
                if !observed.minimized {
                    prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: observed))
                }
                steps.append(DesktopActionStep(w.label, false, "窗口展开后未能核验布局稳定；已停止并回滚本次准备"))
                await rollbackPrepared(prepared, steps: &steps)
                return receipt("synchro", "同调 · 展开准备失败，未调整布局", steps)
            }
            prepared.append(PreparedWindow(original: current, exitedFullScreen: false, expandedMinimized: true, afterPrepare: settled))
            working[index] = settled
        }
        if !prepared.isEmpty {
            try? await Task.sleep(nanoseconds: 150_000_000)
        }

        let offSpace = working.filter { !controller.isOnActiveSpace($0) }
        if !offSpace.isEmpty {
            let detail = working.count >= 2
                ? "所选窗口位于不同的普通桌面空间（Space），macOS 无法将它们真实平铺在一起；未调整布局\(prepared.isEmpty ? "" : "，已回滚本次准备")。"
                : "所选窗口不在当前活动桌面空间（Space），无法在当前屏幕真实平铺；未调整布局\(prepared.isEmpty ? "" : "，已回滚本次准备")。"
            steps.append(DesktopActionStep("空间核验", false, detail))
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("synchro", "同调 · 跨空间无法平铺", steps)
        }

        let undoOriginals = zip(chosenInitial, working).map { initial, now in initial.minimized ? initial : now }
        let desired = zip(working, frames).map { window, frame in
            DesktopWindowSnapshot(id:window.id,pid:window.pid,launchDate:window.launchDate,app:window.app,appName:window.appName,title:window.title,appURL:window.appURL,documentURL:window.documentURL,frame:frame,minimized:false)
        }
        let planned = Undo(windows: undoOriginals, newlyOpened: [], applied: desired)
        if let error = commit({ value in archiveUndo(&value,ritual:false); value.synchro=planned }) {
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("synchro", "同调 · 未能保存恢复状态，未调整布局", steps+[error])
        }
        var touched: [DesktopWindowSnapshot] = [], written: [DesktopWindowSnapshot] = [], arranged=0
        func record(_ original:DesktopWindowSnapshot,_ observed:DesktopWindowSnapshot?){
            if let observed=observed,!sameState(original,observed){touched.append(original);written.append(observed)}
        }
        for (index, (window, frame)) in zip(working, frames).enumerated() {
            let undoOriginal = undoOriginals[index]
            guard let exact=live(window),sameState(exact,window) else { steps.append(DesktopActionStep(window.label,false,"排列前原窗口身份或布局已变化；保持原样")); continue }
            guard let ready=readyWindow(exact,preserveExisting:false,steps:&steps) else {
                record(undoOriginal,live(undoOriginal));continue
            }
            let result=controller.setFrame(ready,frame); steps.append(DesktopActionStep(window.label,result))
            if result.success {
                arranged += 1
                record(undoOriginal,result.window ?? live(undoOriginal) ?? desired.first(where:{sameWindow(undoOriginal,$0)}))
            } else {
                // macOS may have partially moved/resized a constrained window. Attempt to undo
                // only this selected window immediately; the plan still preserves failed rollback.
                _ = restoreLive(undoOriginal,screen:screen,steps:&steps)
                record(undoOriginal,live(undoOriginal) ?? result.window)
            }
        }
        let actual=touched.isEmpty ? nil : Undo(windows:touched,newlyOpened:[],applied:written)
        if let error=commit({ $0.synchro = actual }) { steps.append(error) }
        if steps.isEmpty { steps.append(DesktopActionStep("布局",false,"未能核验任何排列")) }
        return receipt("synchro", "同调 · 排列 \(arranged) 个所选窗口；未选窗口不动", steps)
    }
    private func xyz(_ targets: [DesktopTarget], screen: NSScreen) async -> DesktopActionReceipt {
        var steps: [DesktopActionStep] = []
        guard protectOrganisation("xyz",steps:&steps) else { return receipt("xyz","超量 · 未开始新叠放",steps) }
        var original=selectedWindows(targets,steps:&steps)
        guard !original.isEmpty else { return receipt("xyz","超量 · 没有可叠放窗口",steps) }
        let fullScreenIndices = original.indices.filter { !original[$0].minimized && controller.isFullScreen(original[$0]) }
        var prepared: [PreparedWindow] = []
        if !fullScreenIndices.isEmpty {
            guard confirmedExpectedScope(targets) != nil else {
                steps.append(DesktopActionStep("全屏准备", false, "所选包含全屏窗口，缺少完整已确认的窗口范围；未退出全屏，未叠放"))
                return receipt("xyz", "超量 · 未开始新叠放", steps)
            }
            guard let outcome = await prepareExitFullScreen(original, indices: fullScreenIndices, steps: &steps) else {
                return receipt("xyz", "超量 · 全屏准备失败，未开始叠放", steps)
            }
            original = outcome.updated
            prepared = outcome.prepared
        }
        let group=Stack(original:original,top:original.count-1,stateOnly:true)
        if let error=commit({ value in
            if let old=value.xyz { var h=value.xyzHistory ?? [];h.insert(old,at:0);value.xyzHistory=h }
            value.xyz=group
        }) {
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("xyz","超量 · 未能保存恢复状态",steps+[error])
        }
        guard let top=original.last, let actual=live(top), let ready=readyWindow(actual,preserveExisting:false,steps:&steps) else {
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("xyz","超量 · 无法显示顶层，未收起其他成员",steps+[DesktopActionStep("顶层",false,"未核验顶层可见")])
        }
        for window in original.dropLast() {
            guard let current=live(window) else { steps.append(DesktopActionStep(window.label,false,"窗口身份已失效，保留恢复记录"));continue }
            if current.minimized { steps.append(DesktopActionStep(window.label,true,"原已收起")) }
            else { steps.append(DesktopActionStep(window.label,controller.setMinimized(current,true))) }
        }
        steps.append(await courtesyFocus(ready))
        return receipt("xyz","超量 · 临时叠放所选窗口；原位置保留",steps)
    }

    private func restoreStackWindow(_ original: DesktopWindowSnapshot, stateOnly: Bool, screen: NSScreen, steps: inout [DesktopActionStep]) -> Bool {
        if !stateOnly { return restoreLive(original,screen:screen,steps:&steps) }
        guard let current=live(original) else { steps.append(DesktopActionStep(original.label,false,controller.definitelyGone(original) ? "窗口已经关闭" : "暂不能核验原窗口，恢复记录保留"));return false }
        if current.minimized == original.minimized { steps.append(DesktopActionStep(original.label,true,"原展开/收起状态已匹配"));return true }
        let result=controller.setMinimized(current,original.minimized);steps.append(DesktopActionStep(original.label,result));return result.success
    }
    private func survivingStack(_ input: Stack) -> Stack? {
        let preferred = input.original.indices.contains(input.top) ? input.original[input.top] : nil
        let remaining = input.original.filter { !controller.definitelyGone($0) }
        guard !remaining.isEmpty else { return nil }
        let top=preferred.flatMap { w in remaining.firstIndex { sameWindow(w,$0) } } ?? min(input.top,remaining.count-1)
        return Stack(original:remaining,top:max(0,top),stateOnly:input.stateOnly)
    }
    var stackControlInfo: (index: Int, total: Int)? {
        guard let group=store.xyz, let current=survivingStack(group) else { return nil }
        return (current.top+1,current.original.count)
    }
    private func expandStack(screen: NSScreen) -> DesktopActionReceipt {
        guard controller.trusted else { return rejected("xyz.expand", "需要辅助功能权限") }
        guard let stack = store.xyz else { return rejected("xyz.expand", "没有活动超量组") }
        if let error=persist() { return receipt("xyz.expand","超量 · 未开始展开",[error]) }
        var steps: [DesktopActionStep] = [], remaining: [DesktopWindowSnapshot] = []
        for window in stack.original where !restoreStackWindow(window,stateOnly:stack.stateOnly==true,screen:screen,steps:&steps) { if !controller.definitelyGone(window) { remaining.append(window) } }
        store.xyz = remaining.isEmpty ? nil : Stack(original: remaining, top: remaining.count - 1,stateOnly:stack.stateOnly)
        return receipt("xyz.expand", "超量 · 展开并还原原状态", steps, save: true)
    }
    /// CG confirms the same exact window is genuinely on-screen, rather than merely
    /// an AX attribute briefly changed during the system's minimize animation.
    private func stackVisible(_ saved: DesktopWindowSnapshot) -> DesktopWindowSnapshot? {
        guard let current=live(saved),!current.minimized,let id=current.id,
              let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]],
              rows.contains(where:{row in
                  (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id &&
                  (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == current.pid &&
                  ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.01 &&
                  ((row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true)
              }) else { return nil }
        return current
    }
    private func waitStackExpanded(_ window:DesktopWindowSnapshot) async -> DesktopWindowSnapshot? {
        for _ in 0..<12 {
            if let exact=live(window),!exact.minimized { return exact }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        return nil
    }
    private func stackPreviousHidden(_ old:DesktopWindowSnapshot) -> Bool {
        // A positively gone original member is not a visible layer; an unknown read is never success.
        if controller.definitelyGone(old) { return true }
        guard let current=live(old),current.minimized else { return false }
        // Avoid declaring a still on-screen transition hidden merely from the AX flag.
        guard let id=current.id,let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else {return false}
        return !rows.contains { row in
            (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id &&
            (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == current.pid &&
            ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0.01 &&
            ((row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true)
        }
    }
    private func verifyStackSwitch(next:DesktopWindowSnapshot,previous:DesktopWindowSnapshot) async -> (visible:Bool,hidden:Bool) {
        for _ in 0..<15 {
            let visible=stackVisible(next) != nil,hidden=stackPreviousHidden(previous)
            if visible && hidden { return (true,true) }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        return (stackVisible(next) != nil,stackPreviousHidden(previous))
    }
    private func nextStack(direction: Int = 1) async -> DesktopActionReceipt {
        let operation = direction < 0 ? "xyz.prev" : "xyz.next"
        guard controller.trusted else { return rejected(operation, "需要辅助功能权限") }
        guard let saved=store.xyz, var stack=survivingStack(saved), stack.original.count>1 else { return rejected(operation, "没有其他仍存在的成员") }
        if let error=commit({ $0.xyz=stack }) { return receipt(operation,"超量 · 未开始切换",[error]) }
        let count=stack.original.count
        var candidate:Int?
        for offset in 1..<count {
            let index=(stack.top+direction*offset+count)%count
            if live(stack.original[index]) != nil {candidate=index;break}
        }
        guard let next=candidate,let nextWindow=live(stack.original[next]) else {return rejected(operation,"没有其他仍存在的成员")}
        let previous=stack.original[stack.top]
        let unfold:DesktopWindowResponse?=nextWindow.minimized ? controller.setMinimized(nextWindow,false) : nil
        guard let ready=await waitStackExpanded(nextWindow) else {
            return receipt(operation,"超量 · 未切换顶层",[DesktopActionStep(nextWindow.label,false,unfold?.detail ?? "无法核验原窗口已展开；未收起之前的顶层")])
        }
        var steps:[DesktopActionStep]=[]
        let hide:DesktopWindowResponse?
        if let old=live(previous),!old.minimized{hide=controller.setMinimized(old,true)}else{hide=nil}
        // Foreground ownership is only a courtesy after the actual visibility switch.
        let focused=await controller.raise(ready)
        let verified=await verifyStackSwitch(next:ready,previous:previous)
        steps.append(DesktopActionStep(nextWindow.label,verified.visible,verified.visible ? "已核验所选顶层窗口真实可见" : "无法核验所选精确窗口当前可见"))
        steps.append(DesktopActionStep(previous.label,verified.hidden,verified.hidden ? "已核验上一层不再可见" : (hide?.detail ?? "无法核验上一层已收起")))
        if verified.visible && verified.hidden {
            stack.top=next
            if let error=commit({$0.xyz=stack}){steps.append(error)}
            if focused.success {steps.append(DesktopActionStep(ready.label,focused))}
            else {steps.append(DesktopActionStep(ready.label,true,"所选窗口已展开并可见，上一层已收起；系统保留当前焦点。"))}
        } else {
            // Do not mark the intended index as a successful switch if either exact state
            // remains unknown. Both original recovery identities are still persisted.
            steps.append(DesktopActionStep("顶层",false,"切换状态未完整核验；保留原叠组记录，可重试或展开"))
        }
        return receipt(operation,"超量 · 切换顶层",steps)
    }
    private func detachStack(_ index: Int?, screen: NSScreen) async -> DesktopActionReceipt {
        guard controller.trusted else { return rejected("xyz.detach", "需要辅助功能权限") }
        guard var stack = store.xyz, !stack.original.isEmpty else { return rejected("xyz.detach", "没有活动超量组") }
        if let error=persist() { return receipt("xyz.detach","超量 · 未开始取除",[error]) }
        let item = index ?? stack.top
        guard stack.original.indices.contains(item) else { return rejected("xyz.detach", "成员已失效") }
        let selected = stack.original[item]; var steps: [DesktopActionStep] = []
        let wasTop = stack.top == item
        let restored = restoreStackWindow(selected,stateOnly:stack.stateOnly==true,screen:screen,steps:&steps)
        if restored || controller.definitelyGone(selected) {
            stack.original.remove(at: item)
            if stack.original.count <= 1 {
                if let last = stack.original.first {
                    let ok = restoreStackWindow(last,stateOnly:stack.stateOnly==true,screen:screen,steps:&steps)
                    store.xyz = ok || controller.definitelyGone(last) ? nil : Stack(original: [last], top: 0,stateOnly:stack.stateOnly)
                } else { store.xyz = nil }
            } else {
                if wasTop { stack.top = min(item, stack.original.count - 1) }
                else if item < stack.top { stack.top -= 1 }
                store.xyz = stack
                if wasTop {
                    let intendedTop = stack.original[stack.top]
                    if let top = live(intendedTop), let ready = readyWindow(top, preserveExisting: false, steps: &steps) {
                        steps.append(await courtesyFocus(ready))
                    } else if live(intendedTop) == nil {
                        steps.append(DesktopActionStep(intendedTop.label, false, "暂不能核验下一顶层窗口，恢复记录已保留"))
                    }
                }
            }
        }
        return receipt("xyz.detach", "超量 · 取除并恢复原布局", steps, save: true)
    }

    private func sceneName(_ prefix: String, _ targets: [DesktopTarget]) -> String {
        let names=targets.map{controller.name($0.app)}
        let date=DateFormatter();date.locale=Locale(identifier:"zh_CN");date.dateFormat="M月d日"
        return "\(names.first ?? prefix) · \(date.string(from:Date()))"+(names.count>1 ? " · \(names.count) 窗口" : "")
    }
    private func link(_ targets: [DesktopTarget]) async -> DesktopActionReceipt {
        guard controller.trusted else { return rejected("link","需要辅助功能权限") }
        var steps:[DesktopActionStep]=[]
        if let error=persist(){return receipt("link","连接 · 未开始保存",[error])}
        var captured=selectedWindows(targets,steps:&steps)
        guard !captured.isEmpty else {return receipt("link","连接 · 无可保存窗口",steps)}
        let needExitIndices = captured.indices.filter { !captured[$0].minimized && controller.isFullScreen(captured[$0]) }
        var prepared: [PreparedWindow] = []
        if !needExitIndices.isEmpty {
            guard confirmedExpectedScope(targets) != nil else {
                steps.append(DesktopActionStep("全屏准备", false, "需要收起的全屏窗口缺少完整已确认的窗口范围；未退出全屏，未保存或收起"))
                return receipt("link", "连接 · 未保存，未收起", steps)
            }
            guard let outcome = await prepareExitFullScreen(captured, indices: needExitIndices, steps: &steps) else {
                return receipt("link", "连接 · 全屏准备失败，未保存或收起", steps)
            }
            captured = outcome.updated
            prepared = outcome.prepared
        }
        let scene=DesktopSavedScene(name:sceneName("工作组",captured.map(\.target)),date:Date(),targets:captured.map(\.target),windows:captured)
        if let error=commit({$0.sessions.insert(scene,at:0)}){
            await rollbackPrepared(prepared, steps: &steps)
            return receipt("link","连接 · 未保存，未收起",steps+[error])
        }
        steps.append(DesktopActionStep("工作组",true,"已保存 \(captured.count) 个可核验窗口"))
        for window in captured {
            guard let current=live(window) else {steps.append(DesktopActionStep(window.label,false,"保存时原窗口已失效；记录保留，未操作"));continue}
            if current.minimized {steps.append(DesktopActionStep(window.label,true,"原已收起"))}
            else {steps.append(DesktopActionStep(window.label,controller.setMinimized(current,true)))}
        }
        return receipt("link","连接 · 保存工作组并收起成员",steps)
    }
    private func previousProgress(_ id:UUID,_ index:Int)->SceneProgress? {store.sceneProgress?[id.uuidString]?[String(index)]}
    private func setSceneProgress(_ id:UUID,_ index:Int,_ progress:SceneProgress)->DesktopActionStep? {
        // Persist after every verified state transition; never lose the exact identity of a
        // partially reopened document merely because the geometry could not yet be written.
        let key=id.uuidString
        var all=store.sceneProgress ?? [:], plan=all[key] ?? [:]
        plan[String(index)]=progress;all[key]=plan
        store.sceneProgress=all
        return persist()
    }
    private func restoreScene(_ scene:DesktopSavedScene, screen:NSScreen, retryOnly:Bool=false) async -> DesktopActionReceipt {
        guard controller.trusted else{return rejected("link.restore","需要辅助功能权限")}
        if let error=persist(){return receipt("link.restore","连接 · 未开始恢复",[error])}
        var steps:[DesktopActionStep]=[]
        for (index,saved) in scene.windows.enumerated() {
            guard controller.allows(saved.app) else{steps.append(DesktopActionStep(saved.label,false,"该应用不在操作范围内"));continue}
            let progress=previousProgress(scene.id,index)
            if retryOnly,progress?.completed==true,let prior=progress?.window,live(prior) != nil {
                steps.append(DesktopActionStep(saved.label,true,"此成员已恢复；重试不会再次打开或排列"));continue
            }
            var resolved:DesktopWindowSnapshot?,ok=false
            let current=progress?.window.flatMap(live) ?? live(saved)
            if let current=current {
                let desired=snapshotWithOriginalLayout(current,saved)
                ok=restoreLive(desired,screen:screen,steps:&steps)
                resolved=live(current) ?? current
            } else if let prior=progress?.window, !controller.definitelyGone(prior) {
                steps.append(DesktopActionStep(saved.label,false,"先前恢复的窗口暂无法核验；为避免重复打开，保持待重试"));continue
            } else if controller.recoveryAvailable(saved) {
                let response=await controller.restore(saved)
                ok=response.success;resolved=response.window
                steps.append(DesktopActionStep(saved.label,response))
            } else {
                steps.append(DesktopActionStep(saved.label,false,"原窗口无可靠重开凭证，未打开其它窗口"))
            }
            if ok&&resolved==nil{ok=false;steps.append(DesktopActionStep(saved.label,false,"无法核验已恢复的精确窗口"))}
            if let error=setSceneProgress(scene.id,index,SceneProgress(window:resolved,completed:ok)){steps.append(error);break}
        }
        // Historical records can contain targets that never had a verified window; do not
        // open an arbitrary app to imply that its missing layout was recovered.
        for target in scene.targets where !scene.windows.contains(where:{target.kind == .dock ? $0.app==target.app : ($0.id==target.windowID&&$0.app==target.app)}){
            steps.append(DesktopActionStep(controller.name(target.app),false,"原工作组此项没有可验证恢复凭证"))
        }
        return receipt(retryOnly ? "link.retry" : "link.restore",retryOnly ? "连接 · 重试未恢复成员" : "连接 · 恢复工作组（记录保留）",steps)
    }
    func renameScene(_ id:UUID,name:String)->DesktopActionReceipt {
        guard !busy else{return rejected("link.rename","正在处理上一项操作")}
        let name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,name.count<=100,store.sessions.contains(where:{$0.id==id}) else{return rejected("link.rename","请输入有效名称，或工作组已失效")}
        if let error=commit({value in if let index=value.sessions.firstIndex(where:{$0.id==id}){value.sessions[index].name=name}}){return receipt("link.rename","连接 · 未改名",[error])}
        return receipt("link.rename","连接 · 工作组已改名",[DesktopActionStep("工作组",true,"未更改任何窗口")])
    }
    private func deleteScene(_ id:UUID)->DesktopActionReceipt {
        guard store.sessions.contains(where:{$0.id==id}) else{return rejected("link.delete","工作组已失效")}
        if let error=commit({value in value.sessions.removeAll{$0.id==id};value.sceneProgress?[id.uuidString]=nil}){return receipt("link.delete","连接 · 未删除记录",[error])}
        return receipt("link.delete","连接 · 已删除工作组记录",[DesktopActionStep("工作组",true,"未关闭或更改任何窗口")])
    }

    private func ritual(_ targets:[DesktopTarget], screen:NSScreen, saved:DesktopSavedScene?) async -> DesktopActionReceipt {
        var steps:[DesktopActionStep]=[]
        guard protectOrganisation("ritual",steps:&steps) else{return receipt("ritual","仪式 · 未开始",steps)}
        let retained=selectedWindows(targets,steps:&steps)
        guard retained.count==targets.count,!retained.isEmpty else{return receipt("ritual","仪式 · 保留项无法全部核验，未收起其他窗口",steps)}
        let current=await settledScreenWindows(screen)
        let candidates=hideCandidates(current,excluding:retained,targets:targets)
        let intended=candidates.map{w in DesktopWindowSnapshot(id:w.id,pid:w.pid,launchDate:w.launchDate,app:w.app,appName:w.appName,title:w.title,appURL:w.appURL,documentURL:w.documentURL,frame:w.frame,minimized:true)}
        let planned=Undo(windows:candidates,newlyOpened:[],recipeID:saved?.id,applied:intended)
        if let error=commit({value in archiveUndo(&value,ritual:true);value.ritual=planned}){return receipt("ritual","仪式 · 恢复状态未保存，未收起窗口",steps+[error])}
        var touched:[DesktopWindowSnapshot]=[],desired:[DesktopWindowSnapshot]=[],hidden=0
        for window in candidates {
            // Recheck screen membership immediately before the write. No application is opened,
            // closed or moved, and the selected preservation set is never written.
            guard let current=live(window),!current.minimized,
                  sameState(current,window),currentScreenWindows(screen).contains(where:{sameWindow($0,current)}) else {
                steps.append(DesktopActionStep(window.label,false,"窗口已离开当前显示器/Space 或状态变化；未收起"));continue
            }
            if retained.contains(where:{sameWindow($0,current)}){continue}
            let result=controller.setMinimized(current,true);steps.append(DesktopActionStep(window.label,result))
            let observed=result.window ?? live(window)
            if let actual=observed,actual.minimized,!sameState(window,actual){hidden+=1;touched.append(window);desired.append(actual)}
            else if result.success,let target=intended.first(where:{sameWindow($0,window)}){hidden+=1;touched.append(window);desired.append(target)}
        }
        let actual=touched.isEmpty ? nil : Undo(windows:touched,newlyOpened:[],applied:desired)
        if let error=commit({$0.ritual=actual}){steps.append(error)}
        steps.append(DesktopActionStep("保留项",true,"已保护 \(retained.count) 个明确选中窗口"))
        return receipt(saved == nil ? "ritual":"ritual.run","仪式 · 保留 \(retained.count) 个 · 收起 \(hidden) 个",steps)
    }
    private func rerunRitual(_ scene:DesktopSavedScene,screen:NSScreen) async -> DesktopActionReceipt {
        // Legacy recipes are preserved and only used when explicitly chosen. The new ritual
        // never launches a saved or dormant app. Restore missing members via a work group first.
        let liveMembers=scene.windows.compactMap(live)
        guard liveMembers.count==scene.windows.count,!liveMembers.isEmpty else{return rejected("ritual.run","旧配方成员已缺失；未重新打开应用或收起其它窗口")}
        return await ritual(liveMembers.map(\.target),screen:screen,saved:scene)
    }

    var menuItems:[DesktopActionMenuItem]{
        var items:[DesktopActionMenuItem]=[]
        if store.pendingClose != nil {
            items.append(DesktopActionMenuItem("上级 · 重试待处理关闭","tribute.retry",enabled:!busy))
            items.append(DesktopActionMenuItem("上级 · 取消未执行关闭","tribute.cancel",enabled:!busy))
        }
        if latestClosedCount>0 {items.append(DesktopActionMenuItem("上级 · 恢复刚关闭的窗口","tribute.reviveBatch",enabled:!busy))}
        if store.synchro != nil {items.append(DesktopActionMenuItem("同调 · 恢复本次布局","synchro.restore",enabled:!busy))}
        for (index,_) in (store.synchroHistory ?? []).prefix(6).enumerated(){items.append(DesktopActionMenuItem("同调 · 恢复较早布局 \(index+1)","synchro.restore.\(index)",enabled:!busy))}
        if let group=store.xyz,let active=survivingStack(group) {
            items.append(DesktopActionMenuItem("超量 · 全部展开","xyz.expand",enabled:!busy))
            items.append(DesktopActionMenuItem("超量 · 上一层","xyz.prev",enabled:!busy&&active.original.count>1))
            items.append(DesktopActionMenuItem("超量 · 下一层","xyz.next",enabled:!busy&&active.original.count>1))
            items.append(DesktopActionMenuItem("超量 · 取除当前","xyz.detach.current",enabled:!busy))
            for (index,member) in group.original.enumerated() where !controller.definitelyGone(member){
                items.append(DesktopActionMenuItem("取除 · \(String(member.label.prefix(45)))","xyz.detach.\(index)",enabled:!busy))
            }
        }
        for(index,_) in (store.xyzHistory ?? []).prefix(6).enumerated(){items.append(DesktopActionMenuItem("超量 · 展开较早叠组 \(index+1)","xyz.expand.\(index)",enabled:!busy))}
        if store.ritual != nil {
            items.append(DesktopActionMenuItem("仪式 · 还原本次","ritual.restore",enabled:!busy))
            items.append(DesktopActionMenuItem("仪式 · 结束并保留桌面","ritual.end",enabled:!busy))
        }
        for(index,_) in (store.ritualHistory ?? []).prefix(6).enumerated(){items.append(DesktopActionMenuItem("仪式 · 还原较早清场 \(index+1)","ritual.restore.\(index)",enabled:!busy))}
        for entry in graveyard.prefix(12){
            let recoverable=controller.recoveryAvailable(entry.window)||entry.restored.flatMap(live) != nil
            let id=(recoverable ? "grave.restore." : "grave.app.")+entry.id.uuidString
            items.append(DesktopActionMenuItem("苏生 · "+String(entry.window.label.prefix(38))+(recoverable ? "" : "（仅开应用）"),id,enabled:!busy&&controller.allows(entry.window.app)&&(recoverable||controller.applicationURL(entry.window.app) != nil)))
        }
        for scene in store.sessions.prefix(12){
            let id=scene.id.uuidString
            items.append(DesktopActionMenuItem(String(scene.name.prefix(54)),"link.restore."+id,enabled:!busy))
            if let progress=store.sceneProgress?[id],progress.count<scene.windows.count||progress.values.contains(where:{!$0.completed}) {
                items.append(DesktopActionMenuItem("重试 · "+String(scene.name.prefix(44)),"link.retry."+id,enabled:!busy))
            }
            items.append(DesktopActionMenuItem("改名 · "+String(scene.name.prefix(44)),"link.rename."+id,enabled:!busy))
            items.append(DesktopActionMenuItem("删除记录 · "+String(scene.name.prefix(40)),"link.delete."+id,enabled:!busy))
        }
        for recipe in store.recipes.prefix(6){items.append(DesktopActionMenuItem("旧配方 · "+String(recipe.name.prefix(45)),"ritual.run.\(recipe.id.uuidString)",enabled:!busy))}
        let aiIDs=Self.knownAI+(aiTarget.isEmpty||Self.knownAI.contains(aiTarget) ? [] : [aiTarget])
        for id in aiIDs where controller.allows(id)&&controller.applicationURL(id) != nil {
            items.append(DesktopActionMenuItem("\(aiTarget==id ? "✓ " : "")AI 交接 · \(controller.name(id))","fusion.target.\(id)",enabled:!busy))
        }
        items.append(DesktopActionMenuItem("AI 交接 · 重新复制最近上下文","fusion.copy",enabled:!busy&&fusionText != nil))
        return items
    }
    func menuAction(_ identifier: String, screen: NSScreen) async -> DesktopActionReceipt {
        if busy { return DesktopActionReceipt(operation: identifier, summary: "正在处理上一项操作", steps: [DesktopActionStep("操作", false, "请稍候")]) }
        busy = true; defer { busy = false }
        if identifier == "tribute.retry" { return await processPending([],operation:identifier) }
        if identifier == "tribute.cancel" {
            guard let pending=store.pendingClose else{return rejected(identifier,"没有待处理关闭任务")}
            var steps:[DesktopActionStep]=[]
            // Cancel never clicks a prompt. If an attempted window did close, preserve its
            // exact grave record; if status is unknown or awaiting, retain just that attempt.
            if let waiting=pending.waiting {
                let status=pendingStatus(waiting)
                if status=="closed" {guard finalizeWaiting(waiting,steps:&steps) else{return receipt(identifier,"上级 · 取消未完成",steps)}}
                else if status=="open" {if let error=commit({$0.pendingClose?.waiting=nil}){return receipt(identifier,"上级 · 取消未完成",[error])}}
            }
            if let error=commit({value in value.pendingClose?.remaining=[];if value.pendingClose?.waiting==nil{value.pendingClose=nil}}){return receipt(identifier,"上级 · 取消未完成",steps+[error])}
            steps.append(DesktopActionStep("取消",true,"未执行关闭队列已取消；未处理系统提示"))
            if store.pendingClose?.waiting != nil {steps.append(DesktopActionStep("待核验关闭",false,"已提交的窗口仍待原应用处理/核验，恢复凭证保留"))}
            return receipt(identifier,"上级 · 取消后续关闭",steps)
        }
        if identifier == "tribute.reviveBatch" {
            if let error=persist(){return receipt(identifier,"苏生 · 未开始恢复",[error])}
            let ids=latestClosedIDs; var steps:[DesktopActionStep]=[]
            guard !ids.isEmpty else{return rejected(identifier,"没有刚关闭的可恢复窗口")}
            for id in ids {
                let start=steps.count
                await restoreGrave(id,appOnly:false,screen:screen,steps:&steps)
                if steps.count>start,steps[start...].allSatisfy({$0.success}){latestClosedIDs.removeAll{$0==id}}
            }
            return receipt(identifier,"苏生 · 恢复最近一批关闭窗口",steps)
        }
        if identifier == "synchro.restore" {
            guard controller.trusted else { return rejected(identifier, "需要辅助功能权限") }
            guard let saved = store.synchro else { return rejected(identifier, "没有活动同调布局") }
            if let error=persist(){return receipt(identifier,"同调 · 未开始恢复",[error])}
            var steps: [DesktopActionStep] = []
            store.synchro = restoreUndo(saved, screen: screen, steps: &steps)
            return receipt(identifier, "同调 · 恢复原布局", steps, save: true)
        }
        if identifier == "xyz.expand" { return expandStack(screen: screen) }
        if identifier == "xyz.next" { return await nextStack() }
        if identifier == "xyz.prev" { return await nextStack(direction:-1) }
        if identifier == "xyz.detach.current" { return await detachStack(nil, screen: screen) }
        if identifier.hasPrefix("xyz.detach."), let n = Int(identifier.dropFirst("xyz.detach.".count)) { return await detachStack(n, screen: screen) }
        if identifier == "ritual.restore" {
            guard controller.trusted else { return rejected(identifier, "需要辅助功能权限") }
            guard let saved = store.ritual else { return rejected(identifier, "没有活动仪式") }
            if let error=persist(){return receipt(identifier,"仪式 · 未开始恢复",[error])}
            var steps: [DesktopActionStep] = []
            store.ritual = restoreUndo(saved, screen: screen, steps: &steps)
            return receipt(identifier, "仪式 · 还原本次桌面变更", steps, save: true)
        }
        if identifier == "ritual.end" {
            guard store.ritual != nil else { return rejected(identifier, "没有活动仪式") }
            if let error=commit({$0.ritual=nil}){return receipt(identifier,"仪式 · 未结束",[error])}
            return receipt(identifier, "仪式 · 保留当前桌面", [DesktopActionStep("仪式", true, "未更改任何窗口")])
        }
        if identifier.hasPrefix("grave.restore."), let id = UUID(uuidString: String(identifier.dropFirst("grave.restore.".count))) {
            if let error = persist() { return receipt(identifier, "苏生 · 未开始恢复", [error]) }
            var steps: [DesktopActionStep] = []; await restoreGrave(id,appOnly:false,screen:screen,steps:&steps)
            return receipt(identifier, "苏生 · 恢复指定墓地记录", steps)
        }
        if identifier.hasPrefix("grave.app."),let id=UUID(uuidString:String(identifier.dropFirst("grave.app.".count))){
            var steps:[DesktopActionStep]=[];await restoreGrave(id,appOnly:true,screen:screen,steps:&steps)
            return receipt(identifier,"苏生 · 仅打开应用",steps)
        }
        if identifier.hasPrefix("synchro.restore."),let index=Int(identifier.dropFirst("synchro.restore.".count)),var history=store.synchroHistory,history.indices.contains(index){
            guard controller.trusted else{return rejected(identifier,"需要辅助功能权限")}
            if let error=persist(){return receipt(identifier,"同调 · 未开始恢复",[error])}
            var steps:[DesktopActionStep]=[]
            if let remained=restoreUndo(history[index],screen:screen,steps:&steps){history[index]=remained}else{history.remove(at:index)}
            store.synchroHistory=history;return receipt(identifier,"同调 · 恢复较早布局",steps,save:true)
        }
        if identifier.hasPrefix("ritual.restore."),let index=Int(identifier.dropFirst("ritual.restore.".count)),var history=store.ritualHistory,history.indices.contains(index){
            guard controller.trusted else{return rejected(identifier,"需要辅助功能权限")}
            if let error=persist(){return receipt(identifier,"仪式 · 未开始恢复",[error])}
            var steps:[DesktopActionStep]=[]
            if let remained=restoreUndo(history[index],screen:screen,steps:&steps){history[index]=remained}else{history.remove(at:index)}
            store.ritualHistory=history;return receipt(identifier,"仪式 · 还原较早清场",steps,save:true)
        }
        if identifier.hasPrefix("xyz.expand."),let index=Int(identifier.dropFirst("xyz.expand.".count)),var history=store.xyzHistory,history.indices.contains(index){
            guard controller.trusted else{return rejected(identifier,"需要辅助功能权限")}
            if let error=persist(){return receipt(identifier,"超量 · 未开始展开",[error])}
            let group=history[index];var remaining:[DesktopWindowSnapshot]=[],steps:[DesktopActionStep]=[]
            for window in group.original where !restoreStackWindow(window,stateOnly:group.stateOnly==true,screen:screen,steps:&steps){if !controller.definitelyGone(window){remaining.append(window)}}
            if remaining.isEmpty{history.remove(at:index)}else{history[index]=Stack(original:remaining,top:remaining.count-1,stateOnly:group.stateOnly)}
            store.xyzHistory=history;return receipt(identifier,"超量 · 展开较早叠组",steps,save:true)
        }
        if identifier.hasPrefix("link.retry."),let id=UUID(uuidString:String(identifier.dropFirst("link.retry.".count))),let scene=store.sessions.first(where:{$0.id==id}){return await restoreScene(scene,screen:screen,retryOnly:true)}
        if identifier.hasPrefix("link.delete."),let id=UUID(uuidString:String(identifier.dropFirst("link.delete.".count))){return deleteScene(id)}
        if identifier.hasPrefix("link.restore."), let id = UUID(uuidString: String(identifier.dropFirst("link.restore.".count))), let scene = store.sessions.first(where: { $0.id == id }) { return await restoreScene(scene, screen: screen) }
        if identifier.hasPrefix("ritual.run."), let id = UUID(uuidString: String(identifier.dropFirst("ritual.run.".count))), let scene = store.recipes.first(where: { $0.id == id }) { return await rerunRitual(scene, screen: screen) }
        if identifier == "fusion.copy" {
            guard let text = fusionText else { return rejected(identifier, "没有最近上下文") }
            return receipt(identifier, "融合 · 重新复制", [copyFusion(text)])
        }
        if identifier.hasPrefix("fusion.target.") {
            let id = String(identifier.dropFirst("fusion.target.".count))
            guard isAI(id) && controller.allows(id) && controller.applicationURL(id) != nil else { return rejected(identifier, "AI 应用不可用") }
            aiTarget = id
            return receipt(identifier, "融合 · 默认 AI 已选择", [DesktopActionStep(controller.name(id), true, "未打开或发送消息")], save: true)
        }
        return rejected(identifier, "该菜单记录不存在或已失效")
    }
}
