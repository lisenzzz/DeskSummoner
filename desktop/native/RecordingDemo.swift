import CoreGraphics
import Foundation

/// Live-scene recording demo plan. Pure layout, sequence and isolation rules.
/// Window mutation lives in RecordingDemoHost and never touches production history.
enum RecordingDemo {
    static let menuTitle = "录屏演示 · 实景八连召唤"
    static let order = ["fusion", "synchro", "xyz", "ritual", "link", "normal", "tribute", "revive"]
    static let slotCount: [String: Int] = [
        "fusion": 2, "synchro": 3, "xyz": 3, "ritual": 2,
        "link": 3, "normal": 1, "tribute": 2, "revive": 1
    ]
    static let sceneWindows: [String: [String]] = [
        "fusion": ["plan", "notes"],
        "synchro": ["notes", "plan", "code"],
        "xyz": ["plan", "code", "notes"],
        "ritual": ["notes", "plan"],
        "link": ["notes", "plan", "code"],
        "normal": ["memo"],
        "tribute": ["board", "chat"],
        "revive": ["board"]
    ]
    static let bystanders: [String: [String]] = [
        "synchro": ["mail"],
        "ritual": ["code", "mail"]
    ]
    static let introDelay: TimeInterval = 1.0
    static let observeHold: TimeInterval = 1.15
    static let gap: TimeInterval = 0.40
    static let pointerMove: TimeInterval = 0.55
    static let clickHold: TimeInterval = 0.28
    static let xyzTopHold: TimeInterval = 0.70
    static let ritualHold: TimeInterval = 1.22
    static let linkHold: TimeInterval = 1.22
    static let preferredScale: CGFloat = 1.30
    static let minPreferredScale: CGFloat = 1.25
    static let maxScale: CGFloat = 1.35
    static let geoSize = CGSize(width: 600, height: 620)
    static let geoCentre = CGPoint(x: 300, y: 250)
    static let margin: CGFloat = 16
    static let iconSize: CGFloat = 56
    static let windowSize = CGSize(width: 292, height: 208)
    static let watchdog: TimeInterval = 180

    static func scale(safeWidth: CGFloat, safeHeight: CGFloat) -> CGFloat {
        let fitW = max(0, safeWidth - margin * 2) / geoSize.width
        let fitH = max(0, safeHeight - margin * 2) / geoSize.height
        let fit = min(fitW, fitH)
        if fit >= maxScale { return maxScale }
        if fit >= minPreferredScale { return min(preferredScale, fit) }
        return max(0.72, min(fit, maxScale))
    }

    static func centre(safe: CGRect, scale: CGFloat) -> CGPoint {
        let inset = safe.insetBy(dx: margin, dy: margin)
        let boxW = geoSize.width * scale
        let boxH = geoSize.height * scale
        var originX = inset.midX - boxW / 2
        var originY = inset.midY - boxH / 2
        if boxW <= inset.width { originX = min(max(originX, inset.minX), inset.maxX - boxW) }
        if boxH <= inset.height { originY = min(max(originY, inset.minY), inset.maxY - boxH) }
        return CGPoint(x: originX + geoCentre.x * scale, y: originY + geoCentre.y * scale)
    }

    static func scaledBounds(centre: CGPoint, scale: CGFloat) -> CGRect {
        CGRect(
            x: centre.x - geoCentre.x * scale,
            y: centre.y - geoCentre.y * scale,
            width: geoSize.width * scale,
            height: geoSize.height * scale
        )
    }

    /// Overlay-local frames, origin top-left of the screen panel.
    static func clusterFrames(count: Int, safe: CGRect, size: CGSize = windowSize) -> [CGRect] {
        guard count > 0 else { return [] }
        let gap: CGFloat = 18
        let cols = count == 1 ? 1 : min(count, 3)
        let rows = Int(ceil(Double(count) / Double(cols)))
        let totalW = CGFloat(cols) * size.width + CGFloat(cols - 1) * gap
        let totalH = CGFloat(rows) * size.height + CGFloat(rows - 1) * gap
        let originX = safe.midX - totalW / 2
        let originY = safe.midY - totalH / 2 + 12
        return (0..<count).map { index in
            let row = index / cols, col = index % cols
            let rect = CGRect(
                x: originX + CGFloat(col) * (size.width + gap),
                y: originY + CGFloat(row) * (size.height + gap),
                width: size.width,
                height: size.height
            )
            return clamp(rect, in: safe)
        }
    }

    static func tileFrames(count: Int, safe: CGRect) -> [CGRect] {
        let inset = safe.insetBy(dx: 86, dy: 72)
        guard count > 0 else { return [] }
        if count == 1 { return [inset] }
        let gap: CGFloat = 10
        if count == 3 {
            let left = (inset.width - gap) * 0.52
            let right = inset.width - gap - left
            let half = (inset.height - gap) / 2
            return [
                CGRect(x: inset.minX, y: inset.minY, width: left, height: inset.height),
                CGRect(x: inset.minX + left + gap, y: inset.minY, width: right, height: half),
                CGRect(x: inset.minX + left + gap, y: inset.minY + half + gap, width: right, height: half)
            ]
        }
        let width = (inset.width - gap) / 2
        return [
            CGRect(x: inset.minX, y: inset.minY, width: width, height: inset.height),
            CGRect(x: inset.minX + width + gap, y: inset.minY, width: width, height: inset.height)
        ]
    }

    static func clamp(_ rect: CGRect, in safe: CGRect) -> CGRect {
        var next = rect
        next.origin.x = min(max(next.origin.x, safe.minX + margin), safe.maxX - margin - next.width)
        next.origin.y = min(max(next.origin.y, safe.minY + margin), safe.maxY - margin - next.height)
        return next
    }

    /// Cocoa global frame → overlay local top-left rect.
    static func overlayLocal(cocoaFrame: CGRect, screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        let quartz = CGRect(
            x: cocoaFrame.minX,
            y: primaryHeight - cocoaFrame.maxY,
            width: cocoaFrame.width,
            height: cocoaFrame.height
        )
        return CGRect(
            x: quartz.minX - screenFrame.minX,
            y: quartz.minY - (primaryHeight - screenFrame.maxY),
            width: quartz.width,
            height: quartz.height
        )
    }

    static func cocoaFrame(overlayLocal: CGRect, screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        let quartzY = overlayLocal.minY + (primaryHeight - screenFrame.maxY)
        return CGRect(
            x: overlayLocal.minX + screenFrame.minX,
            y: primaryHeight - quartzY - overlayLocal.height,
            width: overlayLocal.width,
            height: overlayLocal.height
        )
    }

    static func owns(windowID: String, owned: Set<String>) -> Bool {
        owned.contains(windowID)
    }

    static func documentLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 5381
        for byte in text.utf8 { hash = ((hash << 5) &+ hash) &+ UInt64(byte) }
        return String(hash, radix: 16)
    }

    enum HideDisposition: String {
        case finished, cancelled, failed, preserve
    }

    /// Esc ends the overlay with hide(), so an unfinished demo must record cancelled.
    /// A prior failure must keep its error; a completed demo may record success.
    static func hideDisposition(completed: Bool, failed: Bool, alreadyCancelled: Bool) -> HideDisposition {
        if alreadyCancelled { return .preserve }
        if completed { return .finished }
        if failed { return .failed }
        return .cancelled
    }

    static func selfTest() -> [String: Any] {
        var checks: [String: Bool] = [:]
        checks["order"] = order == ["fusion", "synchro", "xyz", "ritual", "link", "normal", "tribute", "revive"]
        checks["eight"] = order.count == 8 && Set(order).count == 8
        checks["slots"] = order.allSatisfy { slotCount[$0] == sceneWindows[$0]?.count }
        checks["menu"] = menuTitle == "录屏演示 · 实景八连召唤"
        checks["intro"] = introDelay == 1.0
        checks["observe"] = observeHold >= 1.0
        checks["xyz_top_hold"] = xyzTopHold >= 0.65 && xyzTopHold <= 0.80
        checks["ritual_hold"] = ritualHold >= 1.15 && ritualHold <= 1.30
        checks["link_hold"] = linkHold >= 1.15 && linkHold <= 1.30
        checks["no_effects_only_title"] = !menuTitle.contains("连播八种召唤")
        let laptop = scale(safeWidth: 1440, safeHeight: 805)
        checks["laptop_scale"] = laptop >= 1.24 && laptop <= 1.26
        checks["large_scale"] = scale(safeWidth: 1920, safeHeight: 1000) == maxScale
        let tinySafe = CGRect(x: 0, y: 25, width: 800, height: 500)
        let tiny = scale(safeWidth: tinySafe.width, safeHeight: tinySafe.height)
        let tinyBox = scaledBounds(centre: centre(safe: tinySafe, scale: tiny), scale: tiny)
        checks["tiny_fits"] = tiny < minPreferredScale && tinySafe.insetBy(dx: margin - 0.75, dy: margin - 0.75).contains(tinyBox)
        let safe = CGRect(x: 0, y: 25, width: 1512, height: 887)
        let s = scale(safeWidth: safe.width, safeHeight: safe.height)
        let box = scaledBounds(centre: centre(safe: safe, scale: s), scale: s)
        checks["safe_contains"] = safe.insetBy(dx: margin - 0.5, dy: margin - 0.5).contains(box)
        checks["preferred_band"] = s >= minPreferredScale && s <= maxScale
        let cluster = clusterFrames(count: 3, safe: safe)
        checks["cluster_visible"] = cluster.count == 3 && cluster.allSatisfy { safe.contains($0) }
        let tiles = tileFrames(count: 3, safe: safe)
        checks["tile_visible"] = tiles.count == 3 && tiles.allSatisfy { safe.insetBy(dx: 40, dy: 40).contains($0) }
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let cocoa = CGRect(x: 200, y: 300, width: 292, height: 208)
        let local = overlayLocal(cocoaFrame: cocoa, screenFrame: screen, primaryHeight: 982)
        let back = cocoaFrame(overlayLocal: local, screenFrame: screen, primaryHeight: 982)
        checks["coord_roundtrip"] = abs(back.minX - cocoa.minX) < 0.01 && abs(back.minY - cocoa.minY) < 0.01
        checks["coord_top_left"] = local.minY < screen.height / 2
        var gate = RecordingDemoGate()
        let first = gate.start()
        checks["repeat_blocked"] = first != nil && gate.start() == nil
        gate.cancel()
        checks["cancel_invalidates"] = first.map { !gate.alive($0) } ?? false
        let second = gate.start()
        checks["restart_after_cancel"] = second != nil && second != first
        if let second { gate.finish(second) }
        checks["finish_idle"] = !gate.running
        var sequence = RecordingDemoSequence()
        sequence.begin(session: 7)
        checks["seq_prepare"] = sequence.accept(session: 7, step: 1, kind: "prepare", scene: "fusion")
        checks["seq_dup_rejected"] = !sequence.accept(session: 7, step: 1, kind: "prepare", scene: "fusion")
        checks["seq_wrong_order"] = !sequence.accept(session: 7, step: 3, kind: "execute", scene: "fusion")
        checks["seq_execute"] = sequence.accept(session: 7, step: 2, kind: "execute", scene: "fusion")
        checks["seq_wrong_session"] = !sequence.accept(session: 8, step: 3, kind: "prepare", scene: "synchro")
        sequence.cancel()
        checks["seq_cancel"] = !sequence.accept(session: 7, step: 3, kind: "prepare", scene: "synchro")
        checks["owns_only"] = owns(windowID: "demo-win-1", owned: ["demo-win-1"]) && !owns(windowID: "window:99", owned: ["demo-win-1"])
        checks["revive_same_doc"] = sceneWindows["tribute"]?.contains("board") == true && sceneWindows["revive"] == ["board"]
        let sample = "暖色块  ·  夜航\n竖构图留出字幕\n片尾停在窗边"
        checks["doc_lines"] = documentLines(sample) == ["暖色块  ·  夜航", "竖构图留出字幕", "片尾停在窗边"]
        checks["doc_fingerprint_stable"] = fingerprint(sample) == fingerprint(sample) && fingerprint(sample) != fingerprint(sample + "!")
        checks["hide_esc_cancelled"] = hideDisposition(completed: false, failed: false, alreadyCancelled: false) == .cancelled
        checks["hide_keeps_error"] = hideDisposition(completed: false, failed: true, alreadyCancelled: false) == .failed
        checks["hide_complete_ok"] = hideDisposition(completed: true, failed: false, alreadyCancelled: false) == .finished
        checks["hide_after_cancel_preserves"] = hideDisposition(completed: false, failed: false, alreadyCancelled: true) == .preserve
        checks["hide_error_not_success"] = hideDisposition(completed: false, failed: true, alreadyCancelled: false) != .finished
        let pass = checks.values.allSatisfy { $0 }
        return ["checks": checks, "pass": pass, "count": checks.count]
    }
}

struct RecordingDemoGate {
    private(set) var generation = 0
    private(set) var running = false

    mutating func start() -> Int? {
        guard !running else { return nil }
        running = true
        generation += 1
        return generation
    }

    mutating func cancel() {
        generation += 1
        running = false
    }

    func alive(_ token: Int) -> Bool { running && token == generation }

    mutating func finish(_ token: Int) {
        if token == generation { running = false }
    }
}

struct RecordingDemoSequence {
    private(set) var session = 0
    private(set) var nextStep = 1
    private(set) var active = false
    private var seen = Set<Int>()

    mutating func begin(session: Int) {
        self.session = session
        nextStep = 1
        active = true
        seen = []
    }

    mutating func cancel() {
        active = false
        seen = []
    }

    mutating func accept(session: Int, step: Int, kind: String, scene: String) -> Bool {
        guard active, session == self.session, step == nextStep, !seen.contains(step) else { return false }
        let index = (step - 1) / 2
        guard RecordingDemo.order.indices.contains(index) else { return false }
        let expectedScene = RecordingDemo.order[index]
        let expectedKind = step % 2 == 1 ? "prepare" : "execute"
        guard scene == expectedScene, kind == expectedKind else { return false }
        seen.insert(step)
        nextStep += 1
        return true
    }
}
