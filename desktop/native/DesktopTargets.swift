import AppKit
import ApplicationServices

enum DesktopGeometry {
    static func local(_ rect: CGRect, screen: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: rect.minY - (primaryHeight - screen.maxY), width: rect.width, height: rect.height)
    }
    static func subtract(_ rect: CGRect, by other: CGRect) -> [CGRect] {
        let i = rect.intersection(other)
        guard !i.isNull, i.width > 0, i.height > 0 else { return [rect] }
        var result: [CGRect] = []
        if i.minY > rect.minY { result.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: i.minY - rect.minY)) }
        if i.maxY < rect.maxY { result.append(CGRect(x: rect.minX, y: i.maxY, width: rect.width, height: rect.maxY - i.maxY)) }
        if i.minX > rect.minX { result.append(CGRect(x: rect.minX, y: i.minY, width: i.minX - rect.minX, height: i.height)) }
        if i.maxX < rect.maxX { result.append(CGRect(x: i.maxX, y: i.minY, width: rect.maxX - i.maxX, height: i.height)) }
        return result
    }
    static func json(_ r: CGRect) -> [String: Double] { ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height] }
}

final class DesktopInventory {
    private(set) var diagnostics: [[String: Any]] = []
    private var iconCache: [String: String] = [:]
    private var dockItems: [AXUIElement] = []
    private var dockPID: pid_t = 0
    private var lastDockScan: TimeInterval = 0
    private var recentActivation: [String: Date] = [:]
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    var trusted: Bool { AXIsProcessTrusted() }

    /// Keep only app identifiers and local activation timestamps, in memory.
    func noteActivation(_ application: NSRunningApplication?) {
        guard let app = application, app.activationPolicy == .regular,
              !app.isTerminated, app.processIdentifier != ownPID else { return }
        recentActivation[app.bundleIdentifier ?? "pid:\(app.processIdentifier)"] = Date()
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private func axFrame(_ element: AXUIElement) -> CGRect? {
        guard let pv = attribute(element, kAXPositionAttribute), let sv = attribute(element, kAXSizeAttribute),
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(pv, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(sv, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
    private func icon(_ key: String, image: NSImage?) -> String {
        if let cached = iconCache[key] { return cached }
        let picture = image ?? NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil)!
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        picture.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let result = "data:image/png;base64," + (rep.representation(using: .png, properties: [:])?.base64EncodedString() ?? "")
        iconCache[key] = result; return result
    }
    func appMetadata(_ key: String, name: String? = nil, appURL: String? = nil) -> [String: String] {
        let running = key.hasPrefix("pid:")
            ? pid_t(key.dropFirst(4)).flatMap { NSRunningApplication(processIdentifier: $0) }
            : NSRunningApplication.runningApplications(withBundleIdentifier: key).first
        let candidate = running?.bundleURL ?? appURL.flatMap(URL.init(string:))
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: key)
        let image = running?.icon ?? candidate.flatMap { $0.isFileURL ? NSWorkspace.shared.icon(forFile: $0.path) : nil }
        let label = name ?? running?.localizedName ?? candidate?.deletingPathExtension().lastPathComponent ?? key
        return ["name": label, "icon": icon(key, image: image)]
    }
    private func scanDock() {
        guard trusted, let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { dockItems = []; return }
        let now = Date.timeIntervalSinceReferenceDate
        if !dockItems.isEmpty, app.processIdentifier == dockPID, now - lastDockScan < 4 { return }
        dockPID = app.processIdentifier; lastDockScan = now
        let root = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(root, 0.15)
        var queue: [(AXUIElement, Int)] = [(root, 0)], found: [AXUIElement] = [], visited = 0
        while !queue.isEmpty && visited < 180 {
            let (element, depth) = queue.removeFirst(); visited += 1
            let subrole = attribute(element, kAXSubroleAttribute) as? String ?? ""
            if subrole == "AXApplicationDockItem" { found.append(element); continue }
            if depth < 5, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children.map { ($0, depth + 1) }) }
        }
        dockItems = found
    }
    func snapshot(screen: NSScreen, session: Int, excludingForeground: NSRunningApplication? = nil) -> [String: Any] {
        let frame = screen.frame, primary = NSScreen.screens.first?.frame.height ?? frame.height
        let desktop = CGRect(origin: .zero, size: frame.size)
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var apps: [String: [String: String]] = [:], windows: [[String: Any]] = [], covers: [CGRect] = []
        diagnostics = raw.prefix(60).map { row in
            let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1
            let app = NSRunningApplication(processIdentifier: pid)
            return ["pid": pid, "owner": row[kCGWindowOwnerName as String] ?? "", "layer": row[kCGWindowLayer as String] ?? -999,
                    "bounds": row[kCGWindowBounds as String] ?? [:], "policy": app?.activationPolicy.rawValue ?? -999,
                    "pid_int32_cast": row[kCGWindowOwnerPID as String] is Int32, "id_uint32_cast": row[kCGWindowNumber as String] is UInt32]
        }
        let vf = screen.visibleFrame
        let safe = CGRect(x: vf.minX - frame.minX, y: frame.maxY - vf.maxY, width: vf.width, height: vf.height)
        var dockBounds = CGRect.null
        if safe.maxY < frame.height - 4 { dockBounds = CGRect(x: 0, y: safe.maxY, width: frame.width, height: frame.height - safe.maxY) }
        else if safe.minX > 4 { dockBounds = CGRect(x: 0, y: 0, width: safe.minX, height: frame.height) }
        else if safe.maxX < frame.width - 4 { dockBounds = CGRect(x: safe.maxX, y: 0, width: frame.width - safe.maxX, height: frame.height) }
        for (index, row) in raw.enumerated() {
            guard let pid = row[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let dictionary = row[kCGWindowBounds as String] as? [String: Any],
                  let globalRect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
                  let layer = row[kCGWindowLayer as String] as? Int,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { continue }
            let local = DesktopGeometry.local(globalRect, screen: frame, primaryHeight: primary)
            let clipped = local.intersection(desktop)
            if clipped.isNull || clipped.width < 1 || clipped.height < 1 { continue }
            let app = NSRunningApplication(processIdentifier: pid)
            // Dock/Notification Center own screen-sized transparent tracking surfaces. Their CG bounds
            // are not visual occlusion; Dock application hit regions come from Accessibility below.
            if app?.bundleIdentifier == "com.apple.dock" || app?.bundleIdentifier == "com.apple.notificationcenterui" { continue }
            var visible = [clipped]
            for cover in covers { visible = visible.flatMap { DesktopGeometry.subtract($0, by: cover) }; if visible.isEmpty { break } }
            if let app = app, app.activationPolicy == .regular, layer >= 0 && layer <= 3, globalRect.width >= 80, globalRect.height >= 50, !visible.isEmpty {
                let key = app.bundleIdentifier ?? "pid:\(pid)", name = app.localizedName ?? "应用"
                apps[key] = ["name": name, "icon": icon(key, image: app.icon)]
                let title = row[kCGWindowName as String] as? String ?? name
                var source = CGRect(x: local.minX + 82, y: local.minY + 7, width: 16, height: 16)
                if !visible.contains(where: { $0.contains(source) }), let r = visible.filter({ $0.width >= 24 && $0.height >= 24 }).max(by: { $0.width * $0.height < $1.width * $1.height }) { source = CGRect(x: r.minX + 5, y: r.minY + 5, width: 16, height: 16) }
                if let id = row[kCGWindowNumber as String] as? UInt32 {
                    windows.append(["kind": "win", "id": "window:\(id)", "key": "window:\(id)", "app": key, "title": title, "z": raw.count - index,
                                    "rect": DesktopGeometry.json(local), "visible": visible.map(DesktopGeometry.json), "source": DesktopGeometry.json(source), "icon": ["x": source.midX, "y": source.midY]])
                }
            }
            // Higher system surfaces also block selection through to a window below them.
            let regularApp = app?.activationPolicy == .regular
            let compactSystemSurface = clipped.width < frame.width * 0.95 || clipped.height < frame.height * 0.95
            if layer >= 0 && layer <= 100 && (regularApp || compactSystemSurface) { covers.append(clipped) }
        }
        scanDock()
        var dock: [[String: Any]] = []
        for element in dockItems {
            guard let rect = axFrame(element), rect.width > 2, rect.height > 2 else { continue }
            let local = DesktopGeometry.local(rect, screen: frame, primaryHeight: primary)
            if !local.intersects(desktop) { continue }
            let rawURL = attribute(element, kAXURLAttribute)
            let url = (rawURL as? URL) ?? (rawURL as? String).flatMap(URL.init(string:))
            guard let url = url, url.pathExtension.lowercased() == "app" else { continue }
            let bundle = Bundle(url: url), key = bundle?.bundleIdentifier ?? url.absoluteString
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: key).first
            let name = running?.localizedName ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            apps[key] = ["name": name, "icon": icon(key, image: running?.icon ?? NSWorkspace.shared.icon(forFile: url.path))]
            dock.append(["kind": "dock", "id": "dock:\(key)", "key": "dock:\(key)", "app": key, "appURL": url.absoluteString, "running": running != nil && running?.isTerminated != true, "rect": DesktopGeometry.json(local), "source": DesktopGeometry.json(local), "icon": ["x": local.midX, "y": local.midY]])
        }
        // Normal summon is app-level, not screen geometry or Dock membership.
        // NSWorkspace includes hidden/minimized applications and apps without a visible window,
        // and works without Accessibility permission.
        let foreground = excludingForeground ?? NSWorkspace.shared.frontmostApplication
        let foregroundKey = foreground.map { $0.bundleIdentifier ?? "pid:\($0.processIdentifier)" }
        var backgroundByKey: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated &&
            app.activationPolicy == .regular && app.processIdentifier != ownPID {
            let key = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
            guard app.processIdentifier != foreground?.processIdentifier, key != foregroundKey else { continue }
            if let previous = backgroundByKey[key] {
                // Prefer a non-hidden instance of the same app. Otherwise choose a stable PID.
                if previous.isHidden != app.isHidden {
                    if previous.isHidden { backgroundByKey[key] = app }
                    continue
                }
                if previous.processIdentifier <= app.processIdentifier { continue }
            }
            backgroundByKey[key] = app
        }
        let sortedBackground = backgroundByKey.sorted { left, right in
            let a = recentActivation[left.key] ?? .distantPast
            let b = recentActivation[right.key] ?? .distantPast
            if a != b { return a > b }
            let leftName = left.value.localizedName ?? left.key
            let rightName = right.value.localizedName ?? right.key
            let order = leftName.localizedStandardCompare(rightName)
            return order == .orderedSame ? left.key < right.key : order == .orderedAscending
        }
        var backgroundApps: [[String: Any]] = []
        for (key, app) in sortedBackground {
            let name = app.localizedName ?? (app.bundleURL.map { $0.deletingPathExtension().lastPathComponent }) ?? key
            let image = app.icon ?? app.bundleURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
            apps[key] = ["name": name, "icon": icon(key, image: image)]
            var row: [String: Any] = ["kind": "dock", "id": "dock:\(key)", "key": "dock:\(key)", "app": key,
                                      "title": name, "hidden": app.isHidden, "pid": app.processIdentifier]
            if let url = app.bundleURL { row["appURL"] = url.absoluteString }
            backgroundApps.append(row)
        }
        var payload: [String: Any] = ["session": session, "windows": windows, "dock": dock, "backgroundApps": backgroundApps,
                                      "apps": apps, "accessibility": trusted]
        if let app = foreground, app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != ownPID,
           let key = foregroundKey {
            var row: [String: Any] = ["id": "dock:\(key)", "key": "dock:\(key)", "kind": "dock", "app": key,
                                      "title": app.localizedName ?? key, "pid": app.processIdentifier]
            if let url = app.bundleURL { row["appURL"] = url.absoluteString }
            apps[key] = appMetadata(key, name: app.localizedName, appURL: app.bundleURL?.absoluteString)
            payload["foregroundApp"] = row; payload["apps"] = apps
        }
        if !dockBounds.isNull { payload["dockBounds"] = DesktopGeometry.json(dockBounds) }
        return payload
    }
}
