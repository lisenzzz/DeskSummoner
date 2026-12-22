import AppKit
import ApplicationServices
import CoreGraphics
import Darwin

/// Resolves public CG window identities to public AX elements before touching a window.
/// Unknown/ambiguous identities, unsupported windows, and stale snapshots are intentionally not operated on.
@MainActor
final class DesktopWindowController {
    var allowedApps: Set<String>?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let timeout: Float = 0.25
    private var knownApplicationURLs: [String: URL] = [:]

    private struct CGRecord {
        let id: UInt32
        let pid: pid_t
        let title: String?
        let frame: CGRect
        let layer: Int
        let onScreen: Bool?
    }

    private struct AXRecord {
        let element: AXUIElement
        let explicitID: UInt32?
        let title: String
        let document: String?
        let frame: CGRect
        let minimized: Bool
        let standard: Bool
    }

    private struct Identity: Hashable {
        let pid: pid_t
        let id: UInt32
    }

    /// References are only populated after an unambiguous public CG+AX identity match.
    /// They are useful when a minimized window temporarily disappears from CG's all-window list.
    private struct Remembered {
        let element: AXUIElement
        let launchDate: Date
        let title: String
        let document: String?
        let minimized: Bool
        let lastSeenCG: Date
    }
    private var remembered: [Identity: Remembered] = [:]

    /// A stale WindowServer surface is never closure evidence by itself.
    /// Retain the exact original AX object from a real accepted Close request
    /// and observe only that object's public destruction notification.
    private final class CloseWitness {
        let element: AXUIElement
        let launch: Date
        let created = Date()
        var accepted = false
        var sawConfirmation = false
        var destroyed = false
        var firstStaleProof: Date?
        private var observer: AXObserver?

        init(element: AXUIElement, launch: Date, pid: pid_t) {
            self.element = element; self.launch = launch
            var candidate: AXObserver?
            let callback: AXObserverCallback = { _, source, notification, context in
                guard let context = context, notification as String == kAXUIElementDestroyedNotification else { return }
                let witness = Unmanaged<CloseWitness>.fromOpaque(context).takeUnretainedValue()
                if CFEqual(source, witness.element) { witness.destroyed = true }
            }
            guard AXObserverCreate(pid, callback, &candidate) == .success, let candidate = candidate else { return }
            guard AXObserverAddNotification(candidate, element, kAXUIElementDestroyedNotification as CFString,
                                            Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
            observer = candidate
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), CFRunLoopMode.commonModes)
        }

        func stopObserving() {
            guard let observer = observer else { return }
            AXObserverRemoveNotification(observer, element, kAXUIElementDestroyedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), CFRunLoopMode.commonModes)
            self.observer = nil
        }

        deinit { stopObserving() }
    }
    private var closeWitnesses: [Identity: CloseWitness] = [:]
    // Only surfaces positively retired by staleCloseProven are omitted from
    // CG/AX matching; raw WindowServer diagnostics still see them.
    private var retiredClosedSurfaces: [Identity: Date] = [:]

    init(allowedApps: Set<String>? = nil) { self.allowedApps = allowedApps }
    var trusted: Bool { AXIsProcessTrusted() }
    func allows(_ app: String) -> Bool { !app.isEmpty && (allowedApps?.contains(app) ?? true) }

    /// Finder and some long-running system GUI applications expose no
    /// NSRunningApplication.launchDate. The documented same-user Darwin
    /// BSD process start timestamp is an equally specific PID incarnation;
    /// never substitute a guessed time or PID alone.
    func incarnation(_ app: NSRunningApplication) -> Date? {
        if let launch = app.launchDate { return launch }
        let pid = app.processIdentifier
        guard pid > 0, !app.isTerminated else { return nil }
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        let copied = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard copied == expected, info.pbi_pid == UInt32(pid),
              info.pbi_uid == getuid(), info.pbi_start_tvsec > 0, info.pbi_start_tvusec < 1_000_000 else { return nil }
        let start = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        guard start.timeIntervalSinceNow < 60, !app.isTerminated else { return nil }
        return start
    }

    private func appKey(_ app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
    }
    private func valid(_ app: NSRunningApplication, matching key: String? = nil) -> Bool {
        guard !app.isTerminated, app.processIdentifier != ownPID, app.activationPolicy == .regular else { return false }
        let identifier = appKey(app)
        guard let key = key else { return allows(identifier) }
        if identifier == key { return allows(key) }
        // Dock may have identified an app without a bundle identifier by its on-disk URL.
        return allows(key) && app.bundleIdentifier == nil && app.bundleURL?.absoluteString == key
    }
    private func running(_ key: String) -> [NSRunningApplication] {
        guard allows(key) else { return [] }
        if key.hasPrefix("pid:"), let pid = pid_t(key.dropFirst(4)), let app = NSRunningApplication(processIdentifier: pid), valid(app, matching: key) {
            return [app]
        }
        return NSWorkspace.shared.runningApplications.filter { valid($0, matching: key) }
    }
    func name(_ app: String) -> String {
        guard allows(app) else { return "应用" }
        if let name = running(app).first?.localizedName { return name }
        if let url = applicationURL(app) { return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
        return "应用"
    }
    private func launchableBundle(_ url: URL) -> Bundle? {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL,
              let bundle = Bundle(url: url),
              (bundle.object(forInfoDictionaryKey: "LSUIElement") as? NSNumber)?.boolValue != true,
              (bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? NSNumber)?.boolValue != true
        else { return nil }
        return bundle
    }
    /// A real Dock item supplies its exact application URL. LaunchServices
    /// can omit unlaunched apps outside the Applications directories; retain
    /// a verified local bundle identity rather than guessing by its name.
    func rememberApplicationURL(_ app: String, _ url: URL) {
        guard allows(app) else { return }
        let local = url.standardizedFileURL
        guard knownApplicationURLs[app] != local, let bundle = launchableBundle(local),
              bundle.bundleIdentifier == app || (bundle.bundleIdentifier == nil && app == url.absoluteString) else { return }
        knownApplicationURLs[app] = local
    }
    func applicationURL(_ app: String) -> URL? {
        guard allows(app) else { return nil }
        if let url = running(app).first?.bundleURL, url.isFileURL,
           url.pathExtension.lowercased() == "app" { return url }
        if let url = knownApplicationURLs[app], let bundle = launchableBundle(url),
           bundle.bundleIdentifier == app || (bundle.bundleIdentifier == nil && app == url.absoluteString) { return url }
        // Only launch a known bundle identifier (or a verified bundle URL for identifier-less Dock items).
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app),
           launchableBundle(url)?.bundleIdentifier == app,
           !(app == Bundle.main.bundleIdentifier) { return url }
        if let url = URL(string: app), url.isFileURL, url.pathExtension.lowercased() == "app",
           let bundle = launchableBundle(url), bundle.bundleIdentifier == nil { return url }
        return nil
    }

    private func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    private func element(_ object: CFTypeRef?) -> AXUIElement? {
        guard let object = object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(object, to: AXUIElement.self)
    }
    private func appElement(_ app: NSRunningApplication) -> AXUIElement {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, timeout)
        return root
    }
    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = value(element, kAXPositionAttribute), let s = value(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p, to: AXValue.self), .cgPoint, &position),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &size) else { return nil }
        let rect = CGRect(origin: position, size: size)
        return finite(rect) ? rect : nil
    }
    private func finite(_ r: CGRect) -> Bool {
        r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
    }
    private func sameFrame(_ lhs: CGRect, _ rhs: CGRect, tolerance t: CGFloat = 3) -> Bool {
        abs(lhs.minX-rhs.minX) <= t && abs(lhs.minY-rhs.minY) <= t && abs(lhs.width-rhs.width) <= t && abs(lhs.height-rhs.height) <= t
    }
    private func document(_ element: AXUIElement) -> String? {
        let raw = value(element, kAXDocumentAttribute)
        let url = raw as? URL ?? (raw as? String).flatMap(URL.init(string:))
        return url.map { normalized($0).absoluteString }
    }
    private func normalized(_ url: URL) -> URL { url.isFileURL ? url.standardizedFileURL : url }
    private func recoveryURL(_ string: String?) -> URL? {
        guard let string = string, let url = URL(string: string), let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "file", url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" {
            var isDirectory: ObjCBool = false
            guard url.path.hasPrefix("/"), FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
            // Only existing files (including a document package), not arbitrary folders.
            if isDirectory.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) { return nil }
            return normalized(url)
        }
        if (scheme == "http" || scheme == "https"), let host = url.host, !host.isEmpty, url.user == nil, url.password == nil { return url }
        return nil
    }
    private func cgRecords(onScreen: Bool = false, includeAuxiliary: Bool = false) -> [CGRecord] {
        let options: CGWindowListOption = onScreen ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        guard let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let retired = retiredSurfaceExclusions(rows: rows, onScreen: onScreen)
        return rows.compactMap { row in
            guard let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  !retired.contains(Identity(pid: pid, id: id)), pid != ownPID,
                  let app = NSRunningApplication(processIdentifier: pid), valid(app),
                  let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  (0...3).contains(layer) || (includeAuxiliary && layer > 3),
                  let raw = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
            // Minimized windows can retain a CG identifier with a zero-sized
            // surface. Preserve that identity evidence in the all-window list.
            if onScreen && (!finite(rect) || ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) < 0.01) { return nil }
            let name = row[kCGWindowName as String] as? String
            return CGRecord(id: id, pid: pid, title: name?.isEmpty == false ? name : nil, frame: rect, layer: layer,
                            onScreen: (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue)
        }
    }
    /// A closed NSWindow can leave a stale offscreen CG row that shadows
    /// a newly reopened equal-title/equal-frame AX window. Retire only that
    /// independently proven exact identity, never an unknown surface.
    private func retiredSurfaceExclusions(rows: [[String: Any]], onScreen: Bool) -> Set<Identity> {
        guard !retiredClosedSurfaces.isEmpty else { return [] }
        func identity(_ row: [String: Any]) -> Identity? {
            guard let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            return Identity(pid: pid, id: id)
        }
        let present = Set(rows.compactMap(identity))
        let visibleRows: [[String: Any]]? = onScreen ? rows :
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        let visible = visibleRows.map { Set($0.compactMap(identity)) }
        var excluded = Set<Identity>()
        for (key, launch) in Array(retiredClosedSurfaces) {
            guard let owner = NSRunningApplication(processIdentifier: key.pid), !owner.isTerminated else {
                retiredClosedSurfaces.removeValue(forKey: key); continue
            }
            guard let currentLaunch = incarnation(owner) else { continue } // unverifiable: don't filter
            guard currentLaunch == launch else {
                retiredClosedSurfaces.removeValue(forKey: key); continue
            }
            if visible?.contains(key) == true || rows.contains(where: {
                identity($0) == key && ($0[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true
            }) {
                // The identity is genuinely onscreen again. Never suppress a
                // newly presented/reused window ID.
                retiredClosedSurfaces.removeValue(forKey: key); continue
            }
            if !onScreen && !present.contains(key) {
                // .optionAll proves the old surface is gone. A later reuse
                // starts as any other new CG identity.
                retiredClosedSurfaces.removeValue(forKey: key); continue
            }
            // Only a reliable onscreen read can establish ongoing offscreen
            // retirement. If the read failed, preserve the raw row for safety.
            if !onScreen, present.contains(key), visible != nil { excluded.insert(key) }
        }
        return excluded
    }
    private func axElements(_ app: NSRunningApplication) -> [AXUIElement]? {
        guard trusted, valid(app) else { return nil }
        return value(appElement(app), kAXWindowsAttribute) as? [AXUIElement]
    }
    private func axRecord(_ element: AXUIElement, pid: pid_t) -> AXRecord? {
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success, actualPID == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        let role = value(element, kAXRoleAttribute) as? String
        let subrole = value(element, kAXSubroleAttribute) as? String
        let minimized = (value(element, kAXMinimizedAttribute) as? NSNumber)?.boolValue ?? false
        let standard = role == kAXWindowRole && subrole == kAXStandardWindowSubrole
        // Some AppKit objects become temporarily AXUnknown while in the Dock.
        // They can only participate in the historically anchored non-destructive
        // minimized restoration path; fresh CG matching still requires standard.
        // Verified on the real Mac: AppKit changes an ordinary minimized
        // document window's AXSubrole from AXStandardWindow to AXDialog, even
        // though its CG ID, document and window frame are unchanged.
        let minimizedUnknown = minimized && (role == kAXWindowRole || role == "AXUnknown" || role == nil) &&
            (subrole == "AXUnknown" || subrole == "AXMinimizedWindow" || subrole == kAXDialogSubrole || subrole == nil)
        guard standard || minimizedUnknown, let rect = frame(element) else { return nil }
        return AXRecord(element: element,
            explicitID: (value(element, "AXWindowNumber") as? NSNumber)?.uint32Value,
            title: value(element, kAXTitleAttribute) as? String ?? "",
            document: document(element), frame: rect, minimized: minimized, standard: standard)
    }
    private func axRecords(_ app: NSRunningApplication) -> [AXRecord] {
        axElements(app)?.compactMap { axRecord($0, pid: app.processIdentifier) } ?? []
    }
    private func sameWindowTitle(_ row: CGRecord, _ title: String) -> Bool {
        guard let cgTitle = row.title else { return true }
        if cgTitle == title { return true }
        // Chrome's public CG surface is named for the active tab, whereas
        // AX adds the browser's own product suffix. This is an exact
        // equivalence for Chrome only; the two-way frame and PID proof in
        // match() still applies (no fuzzy title or geometry-only fallback).
        return NSRunningApplication(processIdentifier: row.pid)?.bundleIdentifier == "com.google.Chrome" &&
            title == cgTitle + " - Google Chrome"
    }
    private func identityMatches(_ row: CGRecord, _ ax: AXRecord) -> Bool {
        if let explicit = ax.explicitID { return row.id == explicit }
        if !sameFrame(row.frame, ax.frame) { return false }
        return sameWindowTitle(row, ax.title)
    }
    private func snapshot(_ app: NSRunningApplication, _ record: AXRecord, id: UInt32, key: String? = nil) -> DesktopWindowSnapshot {
        DesktopWindowSnapshot(id: id, pid: app.processIdentifier, launchDate: incarnation(app), app: key ?? appKey(app),
            appName: app.localizedName ?? "应用", title: record.title, appURL: app.bundleURL?.absoluteString,
            documentURL: record.document, frame: record.frame, minimized: record.minimized)
    }
    @discardableResult
    private func cache(_ app: NSRunningApplication, id: UInt32, record: AXRecord, hasCG: Bool = true, allowProxyRebind: Bool = false) -> Bool {
        guard let launchDate = incarnation(app) else { return false }
        let identity = Identity(pid: app.processIdentifier, id: id)
        if let previous = remembered[identity], previous.launchDate == launchDate,
           !CFEqual(previous.element, record.element), !allowProxyRebind {
            // CG IDs are process/window-server identities, not permission to replace an
            // already-confirmed old AX object with a newly created one in the same process.
            return false
        }
        if remembered.count > 512 { remembered.removeAll() }
        let previous = remembered[identity]
        // When an already identified minimized object is being expanded CG may
        // not expose a surface immediately. Give that one transition a short
        // identity grace, without refreshing it for subsequent missing rows.
        let expanding = previous?.minimized == true && !record.minimized
        let lastSeen = hasCG || expanding ? Date() : (previous?.lastSeenCG ?? .distantPast)
        remembered[identity] =
            Remembered(element: record.element, launchDate: launchDate, title: record.title,
                       document: record.document, minimized: record.minimized, lastSeenCG: lastSeen)
        return true
    }
    private func match(_ row: CGRecord, app: NSRunningApplication, records: [AXRecord], rows: [CGRecord]) -> AXRecord? {
        let direct = records.filter { $0.standard && $0.explicitID == row.id }
        if direct.count == 1 { return direct[0] }
        if !direct.isEmpty { return nil }
        let candidates = records.filter { $0.standard && $0.explicitID == nil && identityMatches(row, $0) }
        guard candidates.count == 1, let candidate = candidates.first else { return nil }
        // A one-way match is not enough: no other CG ID may match this AX window.
        guard rows.filter({ $0.pid == row.pid && identityMatches($0, candidate) }).count == 1 else { return nil }
        return candidate
    }

    /// A browser legitimately changes its active tab title/document between
    /// separate desktop selections (including after a native fusion). Refresh
    /// an existing AX association only if this is a fresh inventory read and
    /// the same public AX window is still uniquely tied to the same CG ID.
    /// Resolving a previously committed snapshot never uses this fallback;
    /// its saved title/document and process incarnation must still agree.
    private func refreshBrowserInventory(_ row: CGRecord, app: NSRunningApplication,
                                         records: [AXRecord], rows: [CGRecord]) -> AXRecord? {
        guard ["com.apple.Safari", "com.google.Chrome"].contains(app.bundleIdentifier ?? ""),
              let old = remembered[Identity(pid: row.pid, id: row.id)],
              old.launchDate == incarnation(app),
              let live = match(row, app: app, records: records, rows: rows),
              CFEqual(old.element, live.element),
              cache(app, id: row.id, record: live) else { return nil }
        return live
    }
    private func cached(_ id: UInt32, app: NSRunningApplication, records: [AXRecord], rows: [CGRecord], requireCG: Bool) -> AXRecord? {
        let key = Identity(pid: app.processIdentifier, id: id)
        guard let original = remembered[key], original.launchDate == incarnation(app) else { return nil }
        let current = records.filter { CFEqual($0.element, original.element) }
        guard current.count <= 1 else { return nil }
        // AXWindows can vend a different proxy while the old AX reference is
        // still live. The fallback below separately ties the new proxy to the
        // same CG ID and unique previously-associated document.
        // A Space change can remove a full-screen NSWindow from AXWindows
        // without destroying its original AX object. Re-read that exact object
        // only while its original CG surface is still alive and off screen.
        var record = current.first
        if record == nil,
           let row = rows.first(where: { $0.id == id && $0.pid == key.pid && $0.onScreen != true }),
           let direct = axRecord(original.element, pid: key.pid),
           direct.standard, !direct.minimized, direct.title == original.title,
           direct.document == original.document, identityMatches(row, direct),
           !isModal(direct.element) {
            record = direct
        }
        guard let record = record, record.document == original.document,
              record.title == original.title || record.document != nil,
              record.explicitID == nil || record.explicitID == id else { return nil }
        if rows.contains(where: { $0.id == id && $0.pid != app.processIdentifier }) { return nil }
        if rows.contains(where: { $0.id == id && $0.pid == app.processIdentifier }) { return record }
        // A minimized AX window may have no CG surface. A short unminimizing
        // transition can also temporarily omit it; preserve its exact AX object.
        guard !requireCG else { return nil }
        return record.minimized || original.minimized || Date().timeIntervalSince(original.lastSeenCG) < 2 ? record : nil
    }

    /// Re-identify a minimized (or just-expanded) historical window when
    /// AppKit changes its AX proxy. Never used to close windows or infer a fresh
    /// association by title alone, and never accepts an ID owned by another PID.
    private func minimizedProxy(_ id: UInt32, app: NSRunningApplication, records: [AXRecord], rows: [CGRecord]) -> AXRecord? {
        let key = Identity(pid: app.processIdentifier, id: id)
        guard let old = remembered[key], old.launchDate == incarnation(app),
              !old.title.isEmpty else { return nil }
        let ownRows = rows.filter { $0.pid == app.processIdentifier }
        guard !rows.contains(where: { $0.id == id && $0.pid != app.processIdentifier }) else { return nil }
        let row = ownRows.first(where: { $0.id == id })
        let matchingAX: [AXRecord]
        if let document = old.document {
            // Unique exact canonical document across the owning application's
            // AXWindows, not merely a title that could be reused.
            let sameDocument = records.filter { $0.document == document }
            guard sameDocument.count == 1 else { return nil }
            matchingAX = sameDocument.filter { $0.title == old.title }
        } else {
            // Without a document we need a one-window-to-one-CG-ID association,
            // the original exact title, and an already verified historical ID.
            guard ownRows.count == 1, row != nil else { return nil }
            matchingAX = records.filter { $0.title == old.title && $0.document == nil }
            guard records.count == 1 else { return nil }
        }
        guard matchingAX.count == 1, let candidate = matchingAX.first,
              candidate.minimized || old.minimized,
              candidate.explicitID == nil || candidate.explicitID == id,
              !remembered.contains(where: { other, state in
                  other.pid == key.pid && other.id != id && state.launchDate == old.launchDate &&
                      (CFEqual(state.element, candidate.element) ||
                        (candidate.document != nil && state.document == candidate.document))
              }) else { return nil }
        if let row = row {
            if !sameWindowTitle(row, candidate.title) { return nil }
            if let strict = match(row, app: app, records: records, rows: rows),
               !CFEqual(strict.element, candidate.element) { return nil }
            // Exact existing CG ID, unique document or single-window title
            // proof, plus historical AX association. This only repairs a
            // minimized-state proxy, never adopts an unanchored ordinary window.
            return candidate
        }
        // With no CG surface, a still-live previously verified AX reference is
        // essential. A unique document alone is not sufficient.
        guard let direct = axRecord(old.element, pid: app.processIdentifier),
              direct.minimized, direct.document == candidate.document,
              direct.title == candidate.title, sameFrame(direct.frame, candidate.frame),
              direct.explicitID == nil || direct.explicitID == id else { return nil }
        return direct
    }

    private func identified(_ id: UInt32, app: NSRunningApplication, records: [AXRecord], rows: [CGRecord],
                            requireCG: Bool, allowMinimizedRecovery: Bool = true) -> AXRecord? {
        let row = rows.first { $0.id == id && $0.pid == app.processIdentifier }
        if requireCG && row == nil { return nil }
        let live = row.flatMap { match($0, app: app, records: records, rows: rows) }
        let prior = cached(id, app: app, records: records, rows: rows, requireCG: requireCG)
        let historical = remembered[Identity(pid: app.processIdentifier, id: id)]
        if let prior = prior, live == nil || CFEqual(prior.element, live!.element) {
            return cache(app, id: id, record: prior, hasCG: row != nil) ? prior : nil
        }
        if historical == nil, let live = live {
            return cache(app, id: id, record: live, hasCG: row != nil) ? live : nil
        }
        // AX can also hand out a new proxy on activation. For reversible
        // operations accept only a fresh two-way CG/AX match for the SAME
        // PID/launch/CG ID, with unchanged document and title and no other
        // historical window bound to the candidate. Closing uses the strict
        // path (allowMinimizedRecovery=false).
        if allowMinimizedRecovery, let previous = historical, let live = live,
           previous.launchDate == incarnation(app), previous.title == live.title,
           previous.document == live.document,
           !remembered.contains(where: { identity, known in
               identity.pid == app.processIdentifier && identity.id != id &&
                   known.launchDate == previous.launchDate && CFEqual(known.element, live.element)
           }),
           cache(app, id: id, record: live, hasCG: true, allowProxyRebind: true) {
            return live
        }
        if allowMinimizedRecovery,
           let repaired = minimizedProxy(id, app: app, records: records, rows: rows),
           live == nil || CFEqual(live!.element, repaired.element),
           cache(app, id: id, record: repaired, hasCG: row != nil, allowProxyRebind: true) {
            return repaired
        }
        return nil
    }

    // Additional anchors for selection only. Keep match() and the final
    // close / native merge proofs independent and deliberately stricter.
    private func selectionAnchor(_ row: CGRecord, app: NSRunningApplication, records: [AXRecord],
                                 rows: [CGRecord]) -> AXRecord? {
        guard row.layer == 0, row.frame.width > 1, row.frame.height > 1,
              remembered[Identity(pid: row.pid, id: row.id)] == nil else { return nil }
        let candidates = records.filter { identityMatches(row, $0) }
        let candidate: AXRecord
        if row.onScreen == true {
            // Without screen-recording permission, CG may omit every title.
            // Same-size full-screen surfaces on other Spaces don't establish
            // which window is here. Also require the current app's focused
            // fullscreen AX object and exactly one matching ON-screen row.
            guard app.isActive, let focused = element(value(appElement(app), kAXFocusedWindowAttribute)),
                  let exact = candidates.first(where: { CFEqual(focused, $0.element) }),
                  exact.standard, !exact.minimized, (value(exact.element, "AXFullScreen") as? Bool) == true,
                  rows.filter({ $0.pid == row.pid && $0.onScreen == true && identityMatches($0, exact) }).count == 1
            else { return nil }
            candidate = exact
        } else {
            // AppKit may expose a document which was minimized *before*
            // our first inventory as AXDialog. A genuine miniaturized
            // NSWindow still needs a one-to-one CG and AX identity.
            guard candidates.count == 1, let exact = candidates.first, exact.minimized,
                  !exact.title.isEmpty, value(exact.element, kAXRoleAttribute) as? String == kAXWindowRole,
                  value(exact.element, kAXModalAttribute) as? Bool != true,
                  (value(exact.element, "AXSheets") as? [AXUIElement] ?? []).isEmpty,
                  rows.filter({ $0.pid == row.pid && identityMatches($0, exact) }).count == 1 else { return nil }
            candidate = exact
        }
        guard !remembered.contains(where: { key, existing in
            key.pid == row.pid && key.id != row.id && CFEqual(existing.element, candidate.element)
        }), cache(app, id: row.id, record: candidate) else { return nil }
        return candidate
    }

    /// Read metadata from the just-enumerated object without re-enumerating
    /// every AX window for every card. It never authorizes an operation.
    func listedFullScreen(_ window: DesktopWindowSnapshot) -> Bool {
        guard let id = window.id, let entry = remembered[Identity(pid:window.pid, id:id)],
              entry.launchDate == window.launchDate else { return false }
        return value(entry.element, "AXFullScreen") as? Bool == true
    }

    // AXWindows can omit other Spaces, even though a verified window entry
    // still exists in the application's Window menu. These are *candidates*
    // only. They cannot be passed to any write operation until we have read
    // the real AX window with the same CG ID after explicit user activation.
    private func windowMenuLinks(_ owner: NSRunningApplication) -> [String: [AXUIElement]] {
        guard let bar = element(value(appElement(owner), kAXMenuBarAttribute)),
              let menus = value(bar, kAXChildrenAttribute) as? [AXUIElement] else { return [:] }
        var links: [String: [AXUIElement]] = [:]
        for root in menus {
            guard let label = value(root,kAXTitleAttribute) as? String,
                  ["窗口","视窗","視窗","Window","ウインドウ","Fenêtre","Fenster","Ventana"].contains(label),
                  let groups = value(root,kAXChildrenAttribute) as? [AXUIElement] else { continue }
            for group in groups {
                guard let items = value(group,kAXChildrenAttribute) as? [AXUIElement] else { continue }
                for item in items {
                    guard value(item,kAXIdentifierAttribute) as? String == "makeKeyAndOrderFront:",
                          value(item,kAXRoleAttribute) as? String == kAXMenuItemRole,
                          let title = value(item,kAXTitleAttribute) as? String, !title.isEmpty else { continue }
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(item,&pid) == .success, pid == owner.processIdentifier else { continue }
                    links[title,default: []].append(item)
                }
            }
        }
        return links
    }

    func otherSpaceChoices(for app: String, excluding ids: Set<UInt32>) -> [DesktopWindowSnapshot] {
        guard trusted, allows(app) else { return [] }
        let all = cgRecords().filter { $0.layer == 0 && $0.title != nil && $0.frame.width >= 80 && $0.frame.height >= 50 }
        var result: [DesktopWindowSnapshot] = []
        for owner in running(app) where !owner.isHidden {
            let own = all.filter { $0.pid == owner.processIdentifier }
            let missing = own.filter { $0.onScreen != true && !ids.contains($0.id) }
            guard !missing.isEmpty, let launch = incarnation(owner) else { continue }
            let links = windowMenuLinks(owner)
            for r in missing {
                guard let title = r.title, links[title]?.count == 1,
                      own.filter({ $0.title == title }).count == 1 else { continue }
                result.append(DesktopWindowSnapshot(id:r.id, pid:r.pid, launchDate:launch, app:app,
                    appName:owner.localizedName ?? app, title:title, appURL:owner.bundleURL?.absoluteString,
                    documentURL:nil, frame:r.frame, minimized:false))
            }
        }
        return result
    }

    func matchesOtherSpace(_ w: DesktopWindowSnapshot) -> Bool {
        guard let owner = NSRunningApplication(processIdentifier:w.pid), valid(owner,matching:w.app),
              w.launchDate != nil, incarnation(owner) == w.launchDate else { return false }
        let rows = cgRecords().filter { $0.pid == w.pid && $0.layer == 0 && $0.title == w.title }
        return rows.count == 1 && rows[0].id == w.id && sameFrame(rows[0].frame,w.frame)
    }

    /// The only permitted command here is AppKit's window-specific
    /// makeKeyAndOrderFront:. A label alone never authorizes a menu press.
    func locateOtherSpace(_ w: DesktopWindowSnapshot) async -> DesktopWindowSnapshot? {
        func resolved() -> DesktopWindowSnapshot? {
            guard let exact = snapshot(for:w.target), exact.pid == w.pid, exact.launchDate == w.launchDate,
                  exact.title == w.title || (w.app == "com.google.Chrome" && exact.title == w.title + " - Google Chrome"),
                  matchesOtherSpace(w), sameFrame(exact.frame,w.frame) else { return nil }
            return exact
        }
        guard trusted, matchesOtherSpace(w), let owner = NSRunningApplication(processIdentifier:w.pid),
              !owner.isHidden, !appHasModal(owner) else { return nil }
        if let actual = resolved() { return actual }
        guard let choices = windowMenuLinks(owner)[w.title], choices.count == 1,
              let item = choices.first, canPress(item),
              value(item,kAXEnabledAttribute) as? Bool == true, matchesOtherSpace(w),
              !Task.isCancelled else { return nil }
        let status = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard status == .success || status == .cannotComplete else { return nil }
        for _ in 0..<24 {
            if Task.isCancelled { return nil }
            await pause()
            if let exact = resolved() { return exact }
        }
        return nil
    }

    private func allFor(_ app: NSRunningApplication, key: String? = nil, rows: [CGRecord]) -> [DesktopWindowSnapshot] {
        guard valid(app, matching: key), trusted else { return [] }
        let records = axRecords(app)
        let ownRows = rows.filter { $0.pid == app.processIdentifier }
        var result: [DesktopWindowSnapshot] = []
        for row in ownRows {
            if let ax = identified(row.id, app: app, records: records, rows: rows, requireCG: true)
                ?? refreshBrowserInventory(row, app: app, records: records, rows: rows)
                ?? selectionAnchor(row, app: app, records: records, rows: ownRows) {
                result.append(snapshot(app, ax, id: row.id, key: key))
            }
        }
        for (identity, _) in Array(remembered) where identity.pid == app.processIdentifier && !ownRows.contains(where: { $0.id == identity.id }) {
            if let ax = identified(identity.id, app: app, records: records, rows: rows, requireCG: false) {
                result.append(snapshot(app, ax, id: identity.id, key: key))
            }
        }
        return result
    }
    func windows(for app: String) -> [DesktopWindowSnapshot] {
        guard allows(app), trusted else { return [] }
        let rows = cgRecords()
        return running(app).flatMap { allFor($0, key: app, rows: rows) }
    }
    static func visibleFrame(_ screen: NSScreen) -> CGRect {
        let f = screen.visibleFrame
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        return CGRect(x: f.minX, y: primaryHeight-f.maxY, width: f.width, height: f.height)
    }
    func windows(on screen: NSScreen) -> [DesktopWindowSnapshot] {
        guard trusted else { return [] }
        let f = screen.frame, primaryHeight = NSScreen.screens.first?.frame.maxY ?? f.maxY
        let area = CGRect(x: f.minX, y: primaryHeight-f.maxY, width: f.width, height: f.height)
        let visible = cgRecords(onScreen: true).filter { $0.frame.intersects(area) }
        let all = cgRecords()
        var byPID: [pid_t: [AXRecord]] = [:]
        return visible.compactMap { row in
            guard let app = NSRunningApplication(processIdentifier: row.pid), valid(app) else { return nil }
            let records = byPID[row.pid] ?? axRecords(app); byPID[row.pid] = records
            // Use the same exact, two-way identity/rebind logic as an
            // individually selected window. Restored AppKit windows can
            // have a new AX proxy while their actual CG identity is intact;
            // an older cached proxy must not silently omit them from a new
            // same-screen ritual or synchro plan.
            guard let ax = identified(row.id, app: app, records: records, rows: all, requireCG: true)
                    ?? refreshBrowserInventory(row, app: app, records: records, rows: all),
                  ax.standard, !ax.minimized,
                  (value(ax.element, "AXFullScreen") as? NSNumber)?.boolValue != true else { return nil }
            return snapshot(app, ax, id: row.id)
        }
    }
    func snapshot(for target: DesktopTarget) -> DesktopWindowSnapshot? {
        guard allows(target.app), trusted else { return nil }
        if target.kind == .win {
            guard target.id.hasPrefix("window:"), let id = target.windowID else { return nil }
            let rows = cgRecords()
            guard let row = rows.first(where: { $0.id == id }) else {
                // Minimized windows can vanish from CG's all-window list. This only
                // succeeds for an exact cached AX identity previously verified against CG.
                let matches = windows(for: target.app).filter { $0.id == id && $0.minimized }
                return matches.count == 1 ? matches[0] : nil
            }
            guard let app = NSRunningApplication(processIdentifier: row.pid), valid(app, matching: target.app) else { return nil }
            let records = axRecords(app)
            guard let record = identified(id, app: app, records: records, rows: rows, requireCG: true)
                ?? refreshBrowserInventory(row, app: app, records: records, rows: rows)
                ?? selectionAnchor(row, app: app, records: records, rows: rows) else { return nil }
            return snapshot(app, record, id: id, key: target.app)
        }
        guard target.id == "dock:\(target.app)" else { return nil }
        return preferredWindow(target.app)
    }

    private func preferredWindow(_ app: String) -> DesktopWindowSnapshot? {
        let candidates = windows(for: app)
        if let owner = running(app).first(where: { $0.isActive }) ?? running(app).first,
           let focused = element(value(appElement(owner), kAXFocusedWindowAttribute)),
           let exact = candidates.first(where: { candidate in
               guard candidate.pid == owner.processIdentifier, let id = candidate.id,
                     let known = remembered[Identity(pid: candidate.pid, id: id)] else { return false }
               return CFEqual(focused, known.element)
           }) { return exact }
        return candidates.first(where: { !$0.minimized }) ?? candidates.first
    }

    private func resolve(_ saved: DesktopWindowSnapshot, allowMinimizedRecovery: Bool = true) -> (NSRunningApplication, AXRecord)? {
        guard allows(saved.app), trusted, let id = saved.id, let launch = saved.launchDate,
              let app = NSRunningApplication(processIdentifier: saved.pid),
              valid(app, matching: saved.app), incarnation(app) == launch else { return nil }
        let records = axRecords(app), rows = cgRecords()
        var exact = identified(id, app: app, records: records, rows: rows,
                               requireCG: false, allowMinimizedRecovery: allowMinimizedRecovery)
        // A persisted snapshot may outlive this controller instance while the
        // original process/window is still alive. Use the saved PID, launch
        // date, CG ID and exact AX identity/geometry to restore a minimized
        // window without needing a previous in-memory AX proxy. Never used for
        // close; fresh windows still require ordinary standard-window matching.
        if exact == nil, allowMinimizedRecovery,
           let row = rows.first(where: { $0.id == id && $0.pid == saved.pid }) {
            let candidates = records.filter {
                $0.minimized && $0.document == saved.documentURL && $0.title == saved.title && identityMatches(row, $0)
            }
            if candidates.count == 1, let candidate = candidates.first,
               rows.filter({ $0.pid == saved.pid && identityMatches($0, candidate) }).count == 1,
               !remembered.contains(where: { identity, known in
                   identity.pid == saved.pid && identity.id != id && known.launchDate == launch &&
                       CFEqual(known.element, candidate.element)
               }),
               cache(app, id: id, record: candidate, allowProxyRebind: true) {
                exact = candidate
            }
        }
        guard let ax = exact,
              saved.documentURL == ax.document,
              saved.title == ax.title || saved.documentURL != nil else { return nil }
        return (app, ax)
    }
    /// Reads the historically identified exact AX object; CG geometry may be
    /// transiently stale after a minimize or reposition. The saved document and
    /// process incarnation must still match.
    func current(_ saved: DesktopWindowSnapshot) -> DesktopWindowSnapshot? {
        guard let id = saved.id, let (app, record) = resolve(saved) else { return nil }
        return snapshot(app, record, id: id, key: saved.app)
    }
    /// Ambiguous/temporarily unavailable reads aren't proof of closure.
    func definitelyGone(_ saved: DesktopWindowSnapshot) -> Bool {
        guard allows(saved.app), trusted, let id = saved.id, let launchDate = saved.launchDate else { return false }
        guard let app = NSRunningApplication(processIdentifier: saved.pid), !app.isTerminated else { return true }
        guard let liveLaunch = incarnation(app) else { return false }
        if liveLaunch != launchDate { return true }
        guard valid(app, matching: saved.app),
              let old = remembered[Identity(pid: saved.pid, id: id)], old.launchDate == launchDate,
              let all = axElements(app) else { return false }
        return !all.contains(where: { CFEqual($0, old.element) }) &&
            !cgRecords().contains(where: { $0.id == id && $0.pid == saved.pid })
    }

    private func isModal(_ window: AXUIElement) -> Bool {
        // macOS exposes minimized standard windows as AXDialog. They are
        // not active dialog surfaces and must not block expanding their own
        // previously verified identity or manipulating other exact windows.
        if value(window, kAXRoleAttribute) as? String == kAXWindowRole,
           (value(window, kAXMinimizedAttribute) as? NSNumber)?.boolValue == true {
            return false
        }
        if (value(window, kAXModalAttribute) as? NSNumber)?.boolValue == true { return true }
        if value(window, kAXRoleAttribute) as? String == kAXSheetRole { return true }
        if let subrole = value(window, kAXSubroleAttribute) as? String,
           subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole { return true }
        if let sheets = value(window, "AXSheets") as? [AXUIElement], !sheets.isEmpty { return true }
        if let children = value(window, kAXChildrenAttribute) as? [AXUIElement] {
            return children.prefix(80).contains { value($0, kAXRoleAttribute) as? String == kAXSheetRole }
        }
        return false
    }
    private func detectedModal(_ app: NSRunningApplication) -> Bool? {
        guard let all = axElements(app) else { return nil }
        if all.contains(where: { isModal($0) }) { return true }
        if let focused = element(value(appElement(app), kAXFocusedWindowAttribute)) {
            return isModal(focused)
        }
        return false
    }
    private func appHasModal(_ app: NSRunningApplication) -> Bool { detectedModal(app) != false }
    /// AXDialog alone does not prove modality: some applications expose small
    /// always-on-top auxiliary surfaces this way. Only the geometry writer has
    /// this narrowly verified exception; appHasModal remains strict everywhere
    /// else (including recoverable close).
    private func hasVerifiedNoSheet(_ window: AXUIElement) -> Bool {
        var rawSheets: CFTypeRef?
        let sheetsStatus = AXUIElementCopyAttributeValue(window, "AXSheets" as CFString, &rawSheets)
        if sheetsStatus == .success {
            guard let sheets = rawSheets as? [AXUIElement], sheets.isEmpty else { return false }
        } else if sheetsStatus != .attributeUnsupported && sheetsStatus != .noValue {
            return false
        }
        var rawChildren: CFTypeRef?
        let childStatus = AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &rawChildren)
        if childStatus == .success {
            guard let children = rawChildren as? [AXUIElement], children.count <= 80 else { return false }
            return children.allSatisfy { child in
                guard let role = value(child, kAXRoleAttribute) as? String else { return false }
                return role != kAXSheetRole
            }
        }
        return sheetsStatus == .success && (childStatus == .attributeUnsupported || childStatus == .noValue)
    }

    private func layoutModalBlock(_ app: NSRunningApplication) -> String? {
        guard let all = axElements(app) else { return "无法核验应用的模态窗口；未调整布局。" }
        var allLayers: [CGRecord]?
        func blocking(_ candidate: AXUIElement) -> Bool {
            let role = value(candidate, kAXRoleAttribute) as? String
            let subrole = value(candidate, kAXSubroleAttribute) as? String
            let modal = (value(candidate, kAXModalAttribute) as? NSNumber)?.boolValue
            if modal == true || role == kAXSheetRole || subrole == kAXSystemDialogSubrole { return true }
            if role == kAXWindowRole,
               (value(candidate, kAXMinimizedAttribute) as? NSNumber)?.boolValue == true {
                return false
            }
            guard subrole == kAXDialogSubrole else { return isModal(candidate) }
            // Only a specifically non-modal AXWindow/AXDialog, without
            // sheets and exactly one same-PID CG geometry match, can qualify.
            var pid: pid_t = 0
            guard role == kAXWindowRole, modal == false,
                  AXUIElementGetPid(candidate, &pid) == .success, pid == app.processIdentifier,
                  hasVerifiedNoSheet(candidate), let bounds = frame(candidate) else { return true }
            if allLayers == nil { allLayers = cgRecords(includeAuxiliary: true) }
            let matching = allLayers!.filter { $0.pid == pid && sameFrame($0.frame, bounds, tolerance: 1) }
            guard matching.count == 1, let match = matching.first, match.layer > 3 else { return true }
            if let explicit = (value(candidate, "AXWindowNumber") as? NSNumber)?.uint32Value, explicit != match.id { return true }
            return false
        }
        if all.contains(where: blocking) { return "应用存在模态窗口、确认提示或无法核验的对话框；未调整布局。" }
        if let focused = element(value(appElement(app), kAXFocusedWindowAttribute)), blocking(focused) {
            return "应用存在模态窗口、确认提示或无法核验的对话框；未调整布局。"
        }
        return nil
    }

    private enum LayoutEligibility {
        case eligible(NSRunningApplication, AXRecord)
        case blocked(DesktopWindowResponse)
    }
    private func layoutEligibility(_ window: DesktopWindowSnapshot) -> LayoutEligibility {
        guard let (app, ax) = resolve(window) else { return .blocked(failedIdentity()) }
        if ax.minimized {
            return .blocked(result(app, ax, saved: window, success: false, "窗口仍为最小化；未调整布局。"))
        }
        guard ax.standard else {
            return .blocked(result(app, ax, saved: window, success: false, "目标不是已核验的标准窗口；未调整布局。"))
        }
        if let reason = layoutModalBlock(app) {
            return .blocked(result(app, ax, saved: window, success: false, reason))
        }
        return .eligible(app, ax)
    }
    /// Read-only: uses the very same eligibility gate as each layout write.
    func layoutPreflight(_ window: DesktopWindowSnapshot) -> DesktopWindowResponse {
        switch layoutEligibility(window) {
        case .blocked(let response): return response
        case .eligible(let app, let ax):
            let allowed = settable(ax.element, kAXSizeAttribute) && settable(ax.element, kAXPositionAttribute)
            return result(app, ax, saved: window, success: allowed,
                          allowed ? "窗口身份、模态状态及布局权限已核验。" : "应用不允许调整这个窗口的位置或大小。")
        }
    }
    func layoutPreflight(_ target: DesktopTarget) -> DesktopWindowResponse {
        guard let window = snapshot(for: target) else { return failedIdentity() }
        return layoutPreflight(window)
    }

    private func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &result) == .success && result.boolValue
    }
    private func failedIdentity() -> DesktopWindowResponse {
        DesktopWindowResponse(false, trusted ? "窗口已变化或无法唯一确认；未操作。" : "需要辅助功能授权；未操作。")
    }
    private func waitSync(attempts: Int = 6, _ condition: () -> Bool) -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return condition()
    }
    private func result(_ app: NSRunningApplication, _ ax: AXRecord, saved: DesktopWindowSnapshot, success: Bool, _ detail: String) -> DesktopWindowResponse {
        let latest = axRecord(ax.element, pid: saved.pid)
            .map { snapshot(app, $0, id: saved.id!, key: saved.app) }
        return DesktopWindowResponse(success, detail, window: latest)
    }

    private func isFrontmost(_ app: NSRunningApplication) -> Bool {
        valid(app) && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private func isExactFrontmost(_ window: DesktopWindowSnapshot, app: NSRunningApplication) -> Bool {
        guard isFrontmost(app), let (_, record) = resolve(window), !record.minimized else { return false }
        let root = appElement(app)
        if let focus = element(value(root, kAXFocusedWindowAttribute)), CFEqual(focus, record.element) { return true }
        return cgRecords(onScreen: true).first(where: { $0.pid == app.processIdentifier })?.id == window.id
    }

    /// The fallback asks LaunchServices to activate the *already running* app.
    /// It does not create another application instance; the PID and exact local
    /// bundle must still match before the following AX raise.
    private final class ActivationCompletion: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<NSRunningApplication?, Never>?
        init(_ continuation: CheckedContinuation<NSRunningApplication?, Never>) { self.continuation = continuation }
        func finish(_ value: NSRunningApplication?) {
            lock.lock()
            let pending = continuation; continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    private func activateExisting(_ app: NSRunningApplication, key: String) async -> Bool {
        guard valid(app, matching: key), let url = app.bundleURL,
              let launchDate = incarnation(app),
              applicationURL(key)?.standardizedFileURL == url.standardizedFileURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true; config.createsNewApplicationInstance = false
        let activated: NSRunningApplication? = await withCheckedContinuation { continuation in
            let completion = ActivationCompletion(continuation)
            NSWorkspace.shared.openApplication(at: url, configuration: config) { activated, _ in
                completion.finish(activated)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { completion.finish(nil) }
        }
        return activated?.processIdentifier == app.processIdentifier && activated.flatMap { incarnation($0) } == launchDate &&
            activated.map { valid($0, matching: key) } == true
    }

    func raise(_ original: DesktopWindowSnapshot) async -> DesktopWindowResponse {
        var window = original
        var resolved: (NSRunningApplication, AXRecord)?
        // Focus and app activation can transiently rebuild AX/CG proxies.
        // Retry only the same saved exact identity before performing any write.
        for _ in 0..<7 {
            if let candidate = resolve(window), !appHasModal(candidate.0) {
                resolved = candidate; break
            }
            await pause()
        }
        guard let (app, ax) = resolved else { return failedIdentity() }
        if ax.minimized {
            let outcome = setMinimized(window, false)
            guard outcome.success, let refreshed = outcome.window else { return outcome }
            window = refreshed
        }
        if isExactFrontmost(window, app: app) {
            return DesktopWindowResponse(true, "所选窗口已在前台。", window: current(window))
        }

        func attemptRaise() async -> Bool {
            // Yield to the main run loop; the app activation notifications and
            // window server ordering are asynchronous.
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let (_, fresh) = resolve(window), !appHasModal(app), !fresh.minimized else { return false }
            _ = AXUIElementPerformAction(fresh.element, kAXRaiseAction as CFString)
            for _ in 0..<6 {
                if isExactFrontmost(window, app: app) { return true }
                await pause()
            }
            return isExactFrontmost(window, app: app)
        }
        _ = app.activate()
        var verified = await attemptRaise()
        if !verified, current(window) != nil, !appHasModal(app),
           await activateExisting(app, key: window.app) {
            verified = await attemptRaise()
        }
        return DesktopWindowResponse(verified,
            verified ? "已前置所选窗口。" : "已请求前置，但未能确认窗口成为前台。",
            window: current(window))
    }

    func setFrame(_ window: DesktopWindowSnapshot, _ frame: CGRect) -> DesktopWindowResponse {
        guard finite(frame), frame.width >= 50, frame.height >= 50 else { return DesktopWindowResponse(false, "目标窗口位置或大小无效。") }
        let app: NSRunningApplication, ax: AXRecord
        switch layoutEligibility(window) {
        case .blocked(let response): return response
        case .eligible(let owner, let record): app = owner; ax = record
        }
        if sameFrame(ax.frame, frame, tolerance: 5) { return result(app, ax, saved: window, success: true, "窗口布局已匹配。") }
        var size = frame.size, position = frame.origin
        guard settable(ax.element, kAXSizeAttribute), settable(ax.element, kAXPositionAttribute),
              let sizeValue = AXValueCreate(.cgSize, &size), let positionValue = AXValueCreate(.cgPoint, &position) else {
            return result(app, ax, saved: window, success: false, "应用不允许调整这个窗口的位置或大小。")
        }
        // Move towards the requested top-left before growing the window. macOS
        // may clamp a size-first change to the space remaining below/right of
        // its previous origin. Reposition after resizing and retry once if
        // the app/window server adjusted the first attempt.
        func write(_ attribute: String, value: AXValue) -> DesktopWindowResponse? {
            switch layoutEligibility(window) {
            case .blocked(let response):
                return DesktopWindowResponse(false, response.detail + " 已停止后续操作。", window: response.window)
            case .eligible(_, let fresh):
                guard CFEqual(fresh.element, ax.element) else {
                    return DesktopWindowResponse(false, "窗口在调整中发生变化；已停止后续操作。", window: current(window))
                }
                _ = AXUIElementSetAttributeValue(fresh.element, attribute as CFString, value)
                return nil
            }
        }
        for _ in 0..<2 {
            if let failure = write(kAXPositionAttribute, value: positionValue) { return failure }
            if let failure = write(kAXSizeAttribute, value: sizeValue) { return failure }
            if let failure = write(kAXPositionAttribute, value: positionValue) { return failure }
            if waitSync({ self.frame(ax.element).map { sameFrame($0, frame, tolerance: 6) } ?? false }) {
                guard let verified = current(window), sameFrame(verified.frame, frame, tolerance: 6) else {
                    return DesktopWindowResponse(false, "最终窗口身份/布局无法核验。")
                }
                return DesktopWindowResponse(true, "位置及大小已核验。", window: verified)
            }
        }
        return DesktopWindowResponse(false, "窗口限制或拒绝了布局，未能达到目标位置及大小。", window: current(window))
    }

    func setMinimized(_ window: DesktopWindowSnapshot, _ minimized: Bool) -> DesktopWindowResponse {
        guard let (app, ax) = resolve(window), !appHasModal(app) else { return failedIdentity() }
        if ax.minimized == minimized { return result(app, ax, saved: window, success: true, minimized ? "窗口已最小化。" : "窗口已展开。") }
        guard settable(ax.element, kAXMinimizedAttribute),
              AXUIElementSetAttributeValue(ax.element, kAXMinimizedAttribute as CFString, minimized ? kCFBooleanTrue : kCFBooleanFalse) == .success else {
            return result(app, ax, saved: window, success: false, "应用不允许改变这个窗口的最小化状态。")
        }
        let verified = waitSync(attempts: minimized ? 8 : 32) {
            guard (self.value(ax.element, kAXMinimizedAttribute) as? NSNumber)?.boolValue == minimized else { return false }
            // On expansion wait for AppKit's temporary AXDialog classification
            // to become a standard window before subsequent layout writes.
            return minimized || (self.value(ax.element, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole)
        }
        return result(app, ax, saved: window, success: verified,
                      verified ? (minimized ? "窗口已最小化。" : "窗口已展开。") : "未能核验窗口的最小化状态。")
    }

    private func pause() async { try? await Task.sleep(nanoseconds: 120_000_000) }
    private func activateApp(_ url: URL, app: String) async -> NSRunningApplication? {
        guard allows(app), applicationURL(app)?.standardizedFileURL == url.standardizedFileURL else { return nil }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true; config.createsNewApplicationInstance = false
        let running: NSRunningApplication? = await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: config) { running, _ in continuation.resume(returning: running) }
        }
        guard let running = running, valid(running, matching: app) else { return nil }
        return running
    }
    func open(_ target: DesktopTarget) async -> DesktopWindowResponse {
        guard allows(target.app) else { return DesktopWindowResponse(false, "应用不在本次允许的范围内。") }
        if target.kind == .win {
            for _ in 0..<7 {
                if let selected = snapshot(for: target) { return await raise(selected) }
                await pause()
            }
            return failedIdentity()
        }
        guard target.id == "dock:\(target.app)" else { return failedIdentity() }
        if let selected = preferredWindow(target.app) { return await raise(selected) }
        var owner = running(target.app).first(where: { $0.isActive }) ?? running(target.app).first
        if let app = owner { _ = app.activate() }
        else if let url = applicationURL(target.app) { owner = await activateApp(url, app: target.app) }
        guard let owner = owner, valid(owner, matching: target.app) else {
            return DesktopWindowResponse(false, "未找到可打开的应用。")
        }
        for _ in 0..<18 {
            if let selected = preferredWindow(target.app) { return await raise(selected) }
            if isFrontmost(owner) && !trusted { break }
            await pause()
        }
        if !isFrontmost(owner), await activateExisting(owner, key: target.app) {
            for _ in 0..<6 {
                if let selected = preferredWindow(target.app) { return await raise(selected) }
                if isFrontmost(owner) { break }
                await pause()
            }
        }
        let active = isFrontmost(owner) && valid(owner, matching: target.app)
        return DesktopWindowResponse(active, active ? "应用已打开/激活，暂无可操作窗口。" : "应用存在，但未能确认已激活。")
    }

    /// For normal summon only: the target is a whole running application, so a
    /// minimized window with no historical cache may be selected when public
    /// CG/AX evidence unambiguously identifies it within that app.
    private func normalMinimizedWindow(in owner: NSRunningApplication, key: String) -> DesktopWindowSnapshot? {
        guard trusted, valid(owner, matching: key) else { return nil }
        let records = axRecords(owner), rows = cgRecords().filter { $0.pid == owner.processIdentifier }
        let minimized = records.filter { $0.minimized }
        var matched: [(CGRecord, AXRecord)] = []
        for ax in minimized {
            var candidates = rows.filter { identityMatches($0, ax) }
            if candidates.isEmpty, ax.explicitID == nil, records.count == 1, rows.count == 1,
               let only = rows.first, !finite(only.frame), !ax.title.isEmpty,
               only.title == nil || only.title == ax.title {
                // A genuinely minimized single window may retain only an empty
                // CG surface. Both lists are singletons for this selected PID.
                candidates = [only]
            }
            guard candidates.count == 1, let row = candidates.first else { continue }
            let reverse = records.filter { identityMatches(row, $0) }
            guard reverse.count == 1 || (reverse.isEmpty && records.count == 1 && !finite(row.frame)) else { continue }
            matched.append((row, ax))
        }
        let root = appElement(owner)
        var selected: (CGRecord, AXRecord)?
        // Focused/main AX windows reflect the app's own recent-window choice.
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let indicated = element(value(root, attribute)),
               let exact = matched.first(where: { CFEqual($0.1.element, indicated) }) {
                selected = exact; break
            }
        }
        if selected == nil && matched.count == 1 { selected = matched[0] }
        guard let (row, ax) = selected, cache(owner, id: row.id, record: ax) else { return nil }
        return snapshot(owner, ax, id: row.id, key: key)
    }

    /// Normal summon differs from the generic dock opener: a hidden/background
    /// process should become visible, including a minimised window that the
    /// app has not previously exposed to this selection controller.
    func openBackgroundApplication(_ target: DesktopTarget) async -> DesktopWindowResponse {
        guard target.kind == .dock, target.id == "dock:\(target.app)", allows(target.app) else { return failedIdentity() }
        let candidates = running(target.app)
        guard !candidates.isEmpty else {
            // A genuine listed app may quit while the picker/animation is active.
            // The normal app registry/known local bundle provides the existing launch fallback.
            return await open(target)
        }
        let prior = preferredWindow(target.app)
        let owner = prior.flatMap { saved in candidates.first { $0.processIdentifier == saved.pid } } ??
            candidates.first(where: { !$0.isHidden }) ?? candidates.first!
        guard valid(owner, matching: target.app) else { return failedIdentity() }
        let pid = owner.processIdentifier
        if owner.isHidden { _ = owner.unhide() }
        _ = owner.activate()
        await pause()

        func active() -> Bool {
            valid(owner, matching: target.app) && !owner.isHidden && isFrontmost(owner)
        }
        func visible() -> Bool {
            // A GUI process can own 30pt menu-bar backing surfaces even when
            // every actual window is hidden/minimized. Do not count those.
            cgRecords(onScreen: true).contains { $0.pid == pid && $0.frame.width >= 80 && $0.frame.height >= 50 }
        }
        func currentVisible() -> DesktopWindowSnapshot? {
            preferredWindow(target.app).flatMap { $0.pid == pid && !$0.minimized ? $0 : nil }
        }
        func verifiedAppResponse() -> DesktopWindowResponse {
            let isActive = active(), isVisible = visible()
            let detail = isActive
                ? (isVisible ? "应用已激活，并已显示窗口。" : "应用已激活，暂无可见窗口。")
                : "未能确认后台应用已恢复到前台。"
            return DesktopWindowResponse(isActive, detail, window: isVisible ? currentVisible() : nil)
        }

        // Prefer a verified existing window. If it remains minimized but had
        // never been cached in this process, recover only an unambiguous
        // app-specific minimized candidate; otherwise let AppKit reopen.
        let known = preferredWindow(target.app).flatMap { $0.pid == pid ? $0 : nil }
        if let selected = known ?? normalMinimizedWindow(in: owner, key: target.app) {
            let raised = await raise(selected)
            if raised.success && active() && visible() { return raised }
            if active() && visible() { return verifiedAppResponse() }
            if !selected.minimized {
                // raise already requests system activation on failure. A visible
                // app may have a modal; do not issue a duplicate reopen request.
                for _ in 0..<5 {
                    if active() { return verifiedAppResponse() }
                    await pause()
                }
                if visible() { return verifiedAppResponse() }
            }
        } else if active() && visible() { return verifiedAppResponse() }

        // No verified visible window: ask the exact existing local app bundle to
        // reopen, with createsNewApplicationInstance=false; this is ordinary
        // Finder/Dock behaviour, not a guessed AX write.
        if valid(owner, matching: target.app) {
            _ = await activateExisting(owner, key: target.app)
            for _ in 0..<10 {
                if active() && visible() { return verifiedAppResponse() }
                await pause()
            }
            return verifiedAppResponse()
        }
        return await open(target)
    }

    private func recoverable(_ saved: DesktopWindowSnapshot) -> (NSRunningApplication, AXRecord, AXUIElement)? {
        guard recoveryURL(saved.documentURL) != nil, let (app, ax) = resolve(saved, allowMinimizedRecovery: false),
              ax.standard, !ax.minimized, let id = saved.id,
              let row = cgRecords().first(where: { $0.id == id && $0.pid == saved.pid }),
              let strict = match(row, app: app, records: axRecords(app), rows: cgRecords()),
              CFEqual(strict.element, ax.element), !appHasModal(app),
              (value(ax.element, kAXEditedAttribute) as? NSNumber)?.boolValue != true,
              let close = element(value(ax.element, kAXCloseButtonAttribute)) else { return nil }
        return (app, ax, close)
    }

    func isRecoverable(_ window: DesktopWindowSnapshot) -> Bool { recoverable(window) != nil }
    func closeRecoverable(_ window: DesktopWindowSnapshot) async -> DesktopWindowResponse {
        guard let (app, ax, close) = recoverable(window), let id = window.id else {
            return DesktopWindowResponse(false, "窗口无可验证的恢复文档、已有修改/提示或无法安全关闭；已跳过。")
        }
        guard AXUIElementPerformAction(close, kAXPressAction as CFString) == .success else {
            return DesktopWindowResponse(false, "应用拒绝关闭；未强制处理。")
        }
        for _ in 0..<25 {
            if app.isTerminated {
                remembered.removeValue(forKey: Identity(pid: window.pid, id: id))
                return DesktopWindowResponse(true, "已确认窗口关闭；可按记录恢复。", window: window)
            }
            if detectedModal(app) == true { return DesktopWindowResponse(false, "应用出现保存或其他确认提示，请手动处理；已停止。") }
            if let all = axElements(app), !all.contains(where: { CFEqual($0, ax.element) }),
               !cgRecords().contains(where: { $0.id == id && $0.pid == window.pid }) {
                remembered.removeValue(forKey: Identity(pid: window.pid, id: id))
                return DesktopWindowResponse(true, "已确认窗口关闭；可按记录恢复。", window: window)
            }
            await pause()
        }
        return DesktopWindowResponse(false, "未能确认窗口已关闭；未强制操作。")
    }

    private func reopen(_ url: URL, app: String) async -> Bool {
        guard allows(app), let application = applicationURL(app) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true; config.createsNewApplicationInstance = false
        let opened: NSRunningApplication? = await withCheckedContinuation { continuation in
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: config) { running, _ in
                continuation.resume(returning: running)
            }
        }
        return opened.map { valid($0, matching: app) } ?? false
    }

    func restore(_ window: DesktopWindowSnapshot) async -> DesktopWindowResponse {
        guard allows(window.app) else { return DesktopWindowResponse(false, "应用不在本次允许的范围内。") }
        if let raw = window.appURL, let url = URL(string: raw) { rememberApplicationURL(window.app, url) }
        var found: DesktopWindowSnapshot?
        if let (app, ax) = resolve(window), let id = window.id {
            found = snapshot(app, ax, id: id, key: window.app)
        } else if let url = recoveryURL(window.documentURL) {
            let same = { self.windows(for: window.app).filter { $0.documentURL == url.absoluteString } }
            let existing = same()
            if existing.count == 1 { found = existing[0] }
            else if existing.count > 1 { return DesktopWindowResponse(false, "有多个相同文档窗口，不能确定恢复对象；已跳过。") }
            else if await reopen(url, app: window.app) {
                for _ in 0..<30 {
                    let candidates = same()
                    if candidates.count == 1 { found = candidates[0]; break }
                    if candidates.count > 1 { return DesktopWindowResponse(false, "文档已打开，但恢复窗口不唯一；未调整布局。") }
                    await pause()
                }
            }
        } else {
            let appOnly = await open(.application(window.app))
            return DesktopWindowResponse(false, appOnly.success ? "应用已打开，但原窗口没有可验证的文档，无法恢复原窗口。" : appOnly.detail)
        }
        guard var current = found else { return DesktopWindowResponse(false, "已尝试恢复文档，但未能找到并核验对应窗口。") }
        if current.minimized {
            let response = setMinimized(current, false)
            guard response.success, let new = response.window else { return response }
            current = new
        }
        let placement = setFrame(current, window.frame)
        if let new = placement.window { current = new }
        let state = setMinimized(current, window.minimized)
        if let new = state.window { current = new }
        let success = placement.success && state.success
        return DesktopWindowResponse(success, success ? "原窗口文档、布局及最小化状态已恢复。" : "窗口已打开，但布局或最小化状态仅部分恢复。", window: current)
    }

    func context(for target: DesktopTarget) -> DesktopContext {
        let fallback = DesktopContext(appName: name(target.app), title: "", url: nil, selectedText: nil)
        guard let saved = snapshot(for: target), let (app, ax) = resolve(saved) else { return fallback }
        var selected: String?
        // Only read AXSelectedText on a focused descendant of this exact selected window.
        if let focus = element(value(appElement(app), kAXFocusedUIElementAttribute)) {
            var parent: AXUIElement? = focus
            for _ in 0..<22 {
                guard let current = parent else { break }
                if CFEqual(current, ax.element) {
                    if value(focus, kAXSubroleAttribute) as? String != "AXSecureTextField",
                       let text = value(focus, kAXSelectedTextAttribute) as? String, !text.isEmpty {
                        selected = String(text.prefix(2000))
                    }
                    break
                }
                let next = element(value(current, kAXParentAttribute))
                if let next = next, CFEqual(next, current) { break }
                parent = next
            }
        }
        if selected == nil {
            // An inactive selected window can retain its user's text selection
            // without exposing that element as AXFocusedUIElement. Read only
            // the selection property within the exact window (never AXValue /
            // full document text), with a strict traversal and time budget.
            let deadline = Date().addingTimeInterval(0.22)
            var queue: [(AXUIElement, Int)] = [(ax.element, 0)]
            var visited = 0
            while !queue.isEmpty, visited < 64, Date() < deadline {
                let (candidate, depth) = queue.removeFirst()
                visited += 1
                if (value(candidate, "AXHidden") as? NSNumber)?.boolValue == true { continue }
                if value(candidate, kAXSubroleAttribute) as? String == "AXSecureTextField" { continue }
                if let text = value(candidate, kAXSelectedTextAttribute) as? String, !text.isEmpty {
                    selected = String(text.prefix(2000)); break
                }
                if depth < 7, let children = value(candidate, kAXChildrenAttribute) as? [AXUIElement] {
                    queue.append(contentsOf: children.prefix(32).map { ($0, depth + 1) })
                }
            }
        }
        return DesktopContext(appName: saved.appName, title: String(saved.title.prefix(300)),
                              url: recoveryURL(saved.documentURL)?.absoluteString, selectedText: selected)
    }
}

// MARK: - Explicit window actions (normal / tribute / revive / native merge)
extension DesktopWindowController {
    /// A document URL alone is not enough to promise a browser window's full
    /// tab/private state. The first adapter only promises non-browser document
    /// reopening via the original application's public URL handler.
    func recoveryAvailable(_ saved: DesktopWindowSnapshot) -> Bool {
        guard allows(saved.app), recoveryURL(saved.documentURL) != nil else { return false }
        let browsers: Set<String> = ["com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome",
                                     "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser",
                                     "company.thebrowser.browser", "com.operasoftware.opera"]
        guard !browsers.contains(saved.app.lowercased()) else { return false }
        if let url = saved.appURL.flatMap(URL.init(string:)) { rememberApplicationURL(saved.app, url) }
        return applicationURL(saved.app) != nil
    }

    /// This is deliberately stricter than the geometry/activation identity
    /// fallbacks. For a destructive close, the current CG row and AX window
    /// must independently and unambiguously agree, including minimized cases.
    private func explicitCloseCandidate(_ saved: DesktopWindowSnapshot) -> (NSRunningApplication, AXRecord, AXUIElement)? {
        guard let id = saved.id, let (owner, ax) = resolve(saved, allowMinimizedRecovery: false),
              !appHasModal(owner) else { return nil }
        let rows = cgRecords().filter { $0.pid == saved.pid }
        var records = axRecords(owner)
        guard let row = rows.first(where: { $0.id == id }) else { return nil }
        if row.onScreen != true, !records.contains(where: { CFEqual($0.element, ax.element) }) {
            // AXWindows can omit a different full-screen Space. Require the
            // live original AX object *and* a unique independent CG match.
            guard let direct = cached(id, app: owner, records: records, rows: rows, requireCG: true),
                  CFEqual(direct.element, ax.element), isFullScreenElement(direct.element),
                  direct.title == saved.title, direct.document == saved.documentURL,
                  sameFrame(direct.frame, row.frame), identityMatches(row, direct),
                  !records.contains(where: { identityMatches(row, $0) }),
                  rows.filter({ identityMatches($0, direct) }).count == 1 else { return nil }
            records.append(direct)
        }
        if ax.minimized {
            guard value(ax.element, kAXRoleAttribute) as? String == kAXWindowRole,
                  identityMatches(row, ax),
                  rows.filter({ identityMatches($0, ax) }).count == 1,
                  records.filter({ identityMatches(row, $0) }).count == 1,
                  records.contains(where: { CFEqual($0.element, ax.element) }) else { return nil }
        } else {
            guard ax.standard, let strict = match(row, app: owner, records: records, rows: rows),
                  CFEqual(strict.element, ax.element) else { return nil }
        }
        guard let close = element(value(ax.element, kAXCloseButtonAttribute)),
              value(close, kAXRoleAttribute) as? String == kAXButtonRole,
              (value(close, kAXEnabledAttribute) as? NSNumber)?.boolValue != false,
              canPress(close) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(close, &pid) == .success, pid == saved.pid else { return nil }
        return (owner, ax, close)
    }

    func closeCapability(_ saved: DesktopWindowSnapshot) -> DesktopCloseCapability {
        guard explicitCloseCandidate(saved) != nil else { return .blocked }
        return recoveryAvailable(saved) ? .recoverable : .fallback
    }

    private func liveCGIDs(pid: pid_t) -> Set<UInt32>? {
        guard let raw = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return Set(raw.compactMap { row -> UInt32? in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid else { return nil }
            return (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
    }

    private func hasAttachedConfirmation(_ window: AXUIElement, owner: NSRunningApplication) -> Bool {
        if let sheets = value(window, "AXSheets") as? [AXUIElement], !sheets.isEmpty { return true }
        if let children = value(window, kAXChildrenAttribute) as? [AXUIElement],
           children.prefix(80).contains(where: { value($0, kAXRoleAttribute) as? String == kAXSheetRole }) { return true }
        // A focused sheet/modal is attributable only when its ancestor chain
        // reaches this exact window; unrelated dialogs do not prove pending.
        if var focus = element(value(appElement(owner), kAXFocusedWindowAttribute)),
           !CFEqual(focus, window), isModal(focus) {
            for _ in 0..<15 {
                guard let parent = element(value(focus, kAXParentAttribute)), !CFEqual(parent, focus) else { break }
                if CFEqual(parent, window) { return true }
                focus = parent
            }
        }
        return false
    }

    /// CG .optionAll can retain an old offscreen NSWindow surface after the
    /// document/window itself has closed. Check both lists; a missing optional
    /// "onscreen" flag alone does not prove that it is actually offscreen.
    private func staleCGSurfaceIsOffscreen(_ saved: DesktopWindowSnapshot) -> Bool {
        guard let id = saved.id,
              let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let onscreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let sameID = all.filter { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
        guard sameID.count == 1, let row = sameID.first,
              (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == saved.pid,
              (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue != true else { return false }
        return !onscreen.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
    }

    private func noPlausibleClosedWindow(_ saved: DesktopWindowSnapshot, all: [AXUIElement], witness: CloseWitness) -> Bool {
        for candidate in all where !isFinderDesktop(candidate, key: saved.app) {
            if CFEqual(candidate, witness.element) { return false }
            var pid: pid_t = 0
            guard AXUIElementGetPid(candidate, &pid) == .success, pid == saved.pid,
                  value(candidate, kAXRoleAttribute) as? String == kAXWindowRole,
                  let title = value(candidate, kAXTitleAttribute) as? String,
                  !saved.title.isEmpty, !title.isEmpty else { return false }
            if title == saved.title || (value(candidate, "AXWindowNumber") as? NSNumber)?.uint32Value == saved.id { return false }
            if let doc = saved.documentURL, document(candidate) == doc { return false }
            // A tab switch can hide an ordinary surface while its document
            // still exists in another native window's tab controls.
            guard let labels = nativeTabLabels(candidate), !labels.contains(saved.title) else { return false }
        }
        return true
    }

    /// Explicitly isolated fixture diagnostics only. No titles, documents,
    /// file paths or user window attributes are returned.
    func closeObservation(_ saved: DesktopWindowSnapshot) -> [String: Any] {
        guard saved.app.hasPrefix("dev.summonping.qa."), let allowed = allowedApps,
              allowed.contains(saved.app), let id = saved.id, let owner = NSRunningApplication(processIdentifier: saved.pid),
              valid(owner, matching: saved.app), incarnation(owner) == saved.launchDate else { return [:] }
        let witness = closeWitnesses[Identity(pid: saved.pid, id: id)]
        var result: [String: Any] = ["same_incarnation": true, "hidden": owner.isHidden,
            "cg_present": liveCGIDs(pid: saved.pid)?.contains(id) ?? false,
            "cg_offscreen_verified": staleCGSurfaceIsOffscreen(saved),
            "has_close_witness": witness != nil, "accepted": witness?.accepted ?? false,
            "saw_confirmation": witness?.sawConfirmation ?? false, "destroyed_event": witness?.destroyed ?? false]
        if let modal = detectedModal(owner) { result["modal"] = modal }
        if let all = axElements(owner) {
            result["ax_count"] = all.count
            if let witness = witness {
                result["original_in_ax_list"] = all.contains { CFEqual($0, witness.element) }
                result["no_plausible_current_window"] = noPlausibleClosedWindow(saved, all: all, witness: witness)
            }
        }
        if let witness = witness {
            var role: CFTypeRef?
            result["original_role_status"] = Int(AXUIElementCopyAttributeValue(witness.element, kAXRoleAttribute as CFString, &role).rawValue)
            result["stale_proof_started"] = witness.firstStaleProof != nil
        }
        return result
    }

    private func staleCloseProven(_ saved: DesktopWindowSnapshot, owner: NSRunningApplication,
                                  all: [AXUIElement], witness: CloseWitness?) -> Bool {
        guard let witness = witness, witness.launch == saved.launchDate,
              witness.accepted || witness.sawConfirmation,
              !owner.isHidden, incarnation(owner) == witness.launch,
              detectedModal(owner) == false, staleCGSurfaceIsOffscreen(saved),
              noPlausibleClosedWindow(saved, all: all, witness: witness)
        else {
            witness?.firstStaleProof = nil
            return false
        }
        // An invalid original AX object (or independently observed destruction
        // of that exact object) is required in addition to the offscreen CG
        // and complete absence of any plausible window or native tab.
        var role: CFTypeRef?
        let originalStatus = AXUIElementCopyAttributeValue(witness.element, kAXRoleAttribute as CFString, &role)
        guard originalStatus == .invalidUIElement || witness.destroyed else {
            witness.firstStaleProof = nil
            return false
        }
        // Avoid transient AX/CG rebuild windows: the same positive evidence
        // must survive a second observation, after the app leaves its sheet.
        if let since = witness.firstStaleProof, Date().timeIntervalSince(since) >= 0.25,
           let id = saved.id {
            let identity = Identity(pid: saved.pid, id: id)
            retiredClosedSurfaces[identity] = witness.launch
            remembered.removeValue(forKey: identity)
            witness.stopObserving()
            return true
        }
        if witness.firstStaleProof == nil { witness.firstStaleProof = Date() }
        return false
    }

    func pendingCloseStatus(_ saved: DesktopWindowSnapshot) -> DesktopPendingCloseStatus {
        guard allows(saved.app), trusted, let id = saved.id, let launch = saved.launchDate else { return .unknown }
        // A different process incarnation cannot still own the historical window.
        guard let owner = NSRunningApplication(processIdentifier: saved.pid), !owner.isTerminated else { return .closed }
        guard let liveLaunch = incarnation(owner) else { return .unknown }
        if liveLaunch != launch { return .closed }
        guard valid(owner, matching: saved.app),
              let ids = liveCGIDs(pid: saved.pid), let all = axElements(owner) else { return .unknown }
        let witness = closeWitnesses[Identity(pid: saved.pid, id: id)]
        if let (_, record) = resolve(saved) {
            witness?.firstStaleProof = nil
            if hasAttachedConfirmation(record.element, owner: owner) {
                witness?.sawConfirmation = true
                return .awaitingConfirmation
            }
            // A modal whose owner cannot be proven is ambiguous, not a reason
            // to auto-retry a close or to claim it completed.
            if detectedModal(owner) == true { return .unknown }
            return .open
        }
        if ids.contains(id) {
            return staleCloseProven(saved, owner: owner, all: all, witness: witness) ? .closed : .unknown
        }
        witness?.stopObserving()
        if all.isEmpty { return .closed }
        if let remembered = remembered[Identity(pid: saved.pid, id: id)], remembered.launchDate == launch {
            if all.contains(where: { CFEqual($0, remembered.element) }) { return .unknown }
            var role: CFTypeRef?
            let live = AXUIElementCopyAttributeValue(remembered.element, kAXRoleAttribute as CFString, &role)
            if live == .invalidUIElement { return .closed }
            if live == .cannotComplete { return .unknown }
            // A still readable old AX reference can outlive the actual NSWindow;
            // require absence of any plausible same-document/title proxy below.
        }
        if let document = saved.documentURL {
            for candidate in all {
                guard value(candidate, kAXRoleAttribute) as? String == kAXWindowRole else { continue }
                let candidateDoc = self.document(candidate)
                let candidateTitle = value(candidate, kAXTitleAttribute) as? String
                if candidateDoc == document || candidateTitle == saved.title || candidateTitle == nil {
                    return .unknown
                }
            }
            return .closed
        }
        // After process restart a title-only record cannot establish that a
        // similarly named (or renamed) surviving AX proxy is a different one.
        // Only directly exposed distinct AX IDs or a verified old reference
        // without any plausible closed candidate prove absence.
        if all.allSatisfy({ candidate in
            guard let current = (value(candidate, "AXWindowNumber") as? NSNumber)?.uint32Value else { return false }
            return current != id
        }) { return .closed }
        if let remembered = remembered[Identity(pid: saved.pid, id: id)], remembered.launchDate == launch,
           !all.contains(where: { CFEqual($0, remembered.element) }),
           all.allSatisfy({ candidate in
               guard let title = value(candidate, kAXTitleAttribute) as? String else { return false }
               return title != saved.title
           }) { return .closed }
        return .unknown
    }

    func closeWindow(_ saved: DesktopWindowSnapshot, allowUnrecoverable: Bool) async -> DesktopWindowResponse {
        guard let (_, ax, close) = explicitCloseCandidate(saved),
              let id = saved.id, let launch = saved.launchDate else {
            return DesktopWindowResponse(false, "原窗口身份、关闭权限或模态状态无法安全核验；未关闭。")
        }
        let recoverable = recoveryAvailable(saved)
        guard recoverable || allowUnrecoverable else {
            return DesktopWindowResponse(false, "没有可靠的文档恢复入口；需要明确选择仍然关闭。")
        }
        // Edited documents are deliberately not suppressed: the application
        // owns Save/Cancel/Discard confirmation. Never press any of those.
        let key = Identity(pid: saved.pid, id: id)
        if closeWitnesses.count >= 64,
           let oldest = closeWitnesses.min(by: { $0.value.created < $1.value.created })?.key {
            closeWitnesses.removeValue(forKey: oldest)
        }
        let witness = CloseWitness(element: ax.element, launch: launch, pid: saved.pid)
        closeWitnesses[key] = witness
        let request = AXUIElementPerformAction(close, kAXPressAction as CFString)
        witness.accepted = request == .success
        for _ in 0..<26 {
            switch pendingCloseStatus(saved) {
            case .closed:
                return DesktopWindowResponse(true, recoveryAvailable(saved)
                    ? "已确认关闭原窗口；可按记录恢复已保存的文档。"
                    : "已确认关闭原窗口；没有可靠原窗恢复入口。", window: saved)
            case .awaitingConfirmation:
                return DesktopWindowResponse(false, "原应用等待保存或关闭确认，请手动处理；已停止后续关闭。", window: saved)
            case .open, .unknown: break
            }
            if request != .success && request != .cannotComplete { break }
            await pause()
        }
        return DesktopWindowResponse(false, "尚未核验原窗口已关闭；不会强制退出或自动处理提示。", window: saved)
    }

    private func canPress(_ menuOrButton: AXUIElement) -> Bool {
        var actions: CFArray?
        return AXUIElementCopyActionNames(menuOrButton, &actions) == .success &&
            ((actions as? [String])?.contains(kAXPressAction) ?? false)
    }

    private enum NativeMenuAdapter { case finder, safari, fixture }
    private func adapter(for app: String, merging: Bool) -> NativeMenuAdapter? {
        guard allows(app) else { return nil }
        switch app {
        case "com.apple.finder": return .finder
        case "com.apple.Safari" where !merging: return .safari
        default:
            // Real QA fixture apps are never accepted in ordinary production
            // mode; a test controller must expressly allow the exact fixture.
            if app.hasPrefix("dev.summonping.qa."), let allowed = allowedApps,
               allowed.contains(app) { return .fixture }
            return nil
        }
    }

    private func menuAction(_ action: String, section: Set<String>, titles: Set<String>,
                            owner: NSRunningApplication) -> AXUIElement? {
        guard trusted, valid(owner),
              let bar = element(value(appElement(owner), kAXMenuBarAttribute)),
              let headings = value(bar, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let sections = headings.filter {
            value($0, kAXRoleAttribute) as? String == kAXMenuBarItemRole &&
                (value($0, kAXTitleAttribute) as? String).map(section.contains) == true
        }
        guard sections.count == 1, let heading = sections.first,
              let menus = value(heading, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        var found: [AXUIElement] = []
        for menu in menus where value(menu, kAXRoleAttribute) as? String == kAXMenuRole {
            for item in (value(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(100) {
                guard value(item, kAXRoleAttribute) as? String == kAXMenuItemRole,
                      let title = value(item, kAXTitleAttribute) as? String, titles.contains(title),
                      (value(item, kAXEnabledAttribute) as? NSNumber)?.boolValue == true,
                      canPress(item) else { continue }
                var pid: pid_t = 0
                guard AXUIElementGetPid(item, &pid) == .success, pid == owner.processIdentifier else { continue }
                found.append(item)
            }
        }
        return found.count == 1 ? found[0] : nil
    }

    private func nativeNewMenu(_ type: NativeMenuAdapter, owner: NSRunningApplication) -> AXUIElement? {
        let titles: Set<String>
        switch type {
        case .finder: titles = ["New Finder Window", "新建访达窗口", "新建訪達視窗", "新建 Finder 窗口",
                                "新建 Finder視窗", "新增 Finder 視窗", "新 Finder 窗口"]
        case .safari: titles = ["New Window", "新建窗口", "新增視窗", "新建視窗"]
        case .fixture: titles = ["New Window"]
        }
        return menuAction("new-window", section: ["File", "文件", "檔案"], titles: titles, owner: owner)
    }

    func canOpenNewWindow(_ app: String) -> Bool {
        guard let type = adapter(for: app, merging: false), trusted else { return false }
        let owners = running(app)
        guard owners.count == 1, let owner = owners.first, !appHasModal(owner) else { return false }
        return nativeNewMenu(type, owner: owner) != nil &&
            exactWindowScope(owner, key: app, includeMinimized: true, strictCompositorScope: false) != nil
    }

    private func quartzDisplays() -> [CGRect] {
        guard let primary = NSScreen.screens.first else { return [] }
        return NSScreen.screens.map { screen in
            let frame = screen.frame
            return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
    }

    private func isFinderDesktop(_ candidate: AXUIElement, key: String) -> Bool {
        guard key == "com.apple.finder",
              value(candidate, kAXRoleAttribute) as? String == kAXScrollAreaRole else { return false }
        let desktopIDs: Set<String> = ["AXDesktop", "Desktop", "desktop", "桌面"]
        if let subrole = value(candidate, kAXSubroleAttribute) as? String, desktopIDs.contains(subrole) { return true }
        if let identifier = value(candidate, "AXIdentifier") as? String, desktopIDs.contains(identifier) { return true }
        guard let bounds = frame(candidate) else { return false }
        let all = quartzDisplays()
        guard let first = all.first else { return false }
        let union = all.dropFirst().reduce(first) { $0.union($1) }
        // Finder has one AXScrollArea spanning the actual virtual desktop (it
        // is not an AXWindow). Do not broadly ignore arbitrary AXScrollAreas.
        return abs(bounds.width - union.width) <= 2 && abs(bounds.height - union.height) <= 2
    }

    private func isKnownBacking(_ row: CGRecord, onscreen: Set<UInt32>) -> Bool {
        guard row.layer == 0, row.title == nil else { return false }
        // AppKit's menu-bar backing surfaces have the exact display width and
        // start at the top edge of that display. Arbitrary thin windows elsewhere
        // or real AX windows are never filtered.
        if row.frame.height >= 20, row.frame.height <= 34,
           quartzDisplays().contains(where: { screen in
               abs(screen.width - row.frame.width) <= 2 &&
               abs(screen.minX - row.frame.minX) <= 2 &&
               abs(screen.minY - row.frame.minY) <= 4
           }) { return true }
        // An untitled, non-onscreen 64x64 compositor backing often accompanies
        // each menu bar. No similarly sized real AX window is dropped (the
        // caller only invokes this for *unmatched* CG surfaces).
        let displays = quartzDisplays()
        let atDisplayEdge = displays.contains { display in
            let vertical = row.frame.minY >= display.minY - 1 && row.frame.maxY <= display.maxY + 1 &&
                (abs(row.frame.minX - display.minX) <= 1 || abs(row.frame.maxX - display.maxX) <= 1)
            let horizontal = row.frame.minX >= display.minX - 1 && row.frame.maxX <= display.maxX + 1 &&
                (abs(row.frame.minY - display.minY) <= 1 || abs(row.frame.maxY - display.maxY) <= 1)
            return vertical || horizontal
        }
        return abs(row.frame.width - 64) <= 0.5 && abs(row.frame.height - 64) <= 0.5 &&
            atDisplayEdge && row.onScreen != true && !onscreen.contains(row.id)
    }

    /// Unknown CG surfaces are not assumed disposable. New Window may proceed
    /// with them present, but verifies every potential old CG identity survives;
    /// Merge requires its full effect scope to be positively known.
    private func potentialNativeCGIDs(_ owner: NSRunningApplication) -> Set<UInt32> {
        let rows = cgRecords().filter { $0.pid == owner.processIdentifier && $0.layer == 0 }
        let onscreen = Set(cgRecords(onScreen: true).filter { $0.pid == owner.processIdentifier }.map(\.id))
        return Set(rows.filter { !isKnownBacking($0, onscreen: onscreen) }.map(\.id))
    }

    /// A complete native scope must be backed by the current process and AX
    /// list, and all standard/minimized members must map one-to-one to CG IDs.
    /// It omits no other plausible ordinary window.
    private func exactWindowScope(_ owner: NSRunningApplication, key: String, includeMinimized: Bool,
                                  strictCompositorScope: Bool = true) -> [(DesktopWindowSnapshot, AXRecord)]? {
        guard trusted, valid(owner, matching: key), incarnation(owner) != nil,
              let all = axElements(owner) else { return nil }
        let elements = all.filter { !isFinderDesktop($0, key: key) }
        let rows = cgRecords().filter { $0.pid == owner.processIdentifier && $0.layer == 0 }
        var verified: [(DesktopWindowSnapshot, AXRecord)] = []
        let records = elements.compactMap { axRecord($0, pid: owner.processIdentifier) }
        guard records.count == elements.count else { return nil }
        for record in records {
            guard record.standard || (includeMinimized && record.minimized),
                  includeMinimized || !record.minimized else { return nil }
            let candidates = rows.filter { identityMatches($0, record) }
            guard candidates.count == 1, let row = candidates.first,
                  records.filter({ identityMatches(row, $0) }).count == 1,
                  !verified.contains(where: { $0.0.id == row.id }),
                  cache(owner, id: row.id, record: record) else { return nil }
            verified.append((snapshot(owner, record, id: row.id, key: key), record))
        }
        // All real AX windows must map independently. A native merge cannot
        // touch any additional unknown layer-0 surface; only proven AppKit
        // backing surfaces are ignored, after matching every actual AX window.
        if strictCompositorScope {
            let matchedIDs = Set(verified.compactMap { $0.0.id })
            let onscreen = Set(cgRecords(onScreen: true).filter { $0.pid == owner.processIdentifier }.map(\.id))
            guard rows.filter({ !matchedIDs.contains($0.id) }).allSatisfy({ isKnownBacking($0, onscreen: onscreen) }) else {
                return nil
            }
        }
        return verified
    }

    private func sameNativeIdentity(_ old: DesktopWindowSnapshot, _ new: DesktopWindowSnapshot) -> Bool {
        old.id == new.id && old.app == new.app && old.pid == new.pid && old.launchDate == new.launchDate &&
            old.documentURL == new.documentURL && (old.documentURL != nil || old.title == new.title)
    }

    func openNewWindow(_ target: DesktopTarget) async -> DesktopWindowResponse {
        guard target.kind == .newWindow, target.id == "new:\(target.app)",
              let type = adapter(for: target.app, merging: false), trusted else {
            return DesktopWindowResponse(false, "应用没有经过验证的明确新窗口能力。")
        }
        let owners = running(target.app)
        guard owners.count == 1, let owner = owners.first, !appHasModal(owner),
              nativeNewMenu(type, owner: owner) != nil,
              let initial = exactWindowScope(owner, key: target.app, includeMinimized: true, strictCompositorScope: false) else {
            return DesktopWindowResponse(false, "无法核验当前窗口集合或原生新窗口菜单；未操作。")
        }
        if owner.isHidden { _ = owner.unhide() }
        _ = owner.activate()
        await pause()
        guard !appHasModal(owner), let before = exactWindowScope(owner, key: target.app, includeMinimized: true, strictCompositorScope: false),
              initial.count == before.count,
              initial.allSatisfy({ old in before.contains { sameNativeIdentity(old.0, $0.0) } }),
              let item = nativeNewMenu(type, owner: owner) else {
            return DesktopWindowResponse(false, "原窗口集合或新窗口菜单已变化；未操作。")
        }
        let potentialOldIDs = potentialNativeCGIDs(owner)
        let request = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard request == .success || request == .cannotComplete else {
            return DesktopWindowResponse(false, "应用拒绝原生新窗口操作。")
        }
        let oldIDs = Set(before.compactMap { $0.0.id })
        for _ in 0..<25 {
            if let after = exactWindowScope(owner, key: target.app, includeMinimized: true, strictCompositorScope: false) {
                let fresh = after.filter { $0.0.id.map { !oldIDs.contains($0) } == true && !$0.0.minimized }
                if fresh.count == 1, after.count == before.count + 1,
                   potentialOldIDs.isSubset(of: liveCGIDs(pid: owner.processIdentifier) ?? []),
                   before.allSatisfy({ old in after.contains { sameNativeIdentity(old.0, $0.0) } }) {
                    return DesktopWindowResponse(true, "新窗口已打开，原有窗口均已核验保留。", window: fresh[0].0)
                }
            }
            if detectedModal(owner) == true {
                return DesktopWindowResponse(false, "原应用出现确认提示，未能核验新窗口。")
            }
            await pause()
        }
        return DesktopWindowResponse(false, "已请求原生新窗口，但未能确认新身份与旧窗口均保留。")
    }
}

// The native merge adapter never opens/closes individual windows to simulate
// tabs. Only an exact, fully confirmed scope can invoke the app's own menu.
extension DesktopWindowController {
    private struct MergePlan {
        let scope: [DesktopWindowSnapshot]
        let labels: [String]
        let owner: NSRunningApplication
        let adapter: NativeMenuAdapter
        let menu: AXUIElement
    }

    private func nativeMergeMenu(_ type: NativeMenuAdapter, owner: NSRunningApplication) -> AXUIElement? {
        guard type != .safari else { return nil } // no verified Safari privacy grouping
        let titles: Set<String> = type == .fixture ? ["Merge All Windows"] :
            ["Merge All Windows", "合并所有窗口", "合併所有視窗", "合并全部窗口"]
        return menuAction("merge-all-windows", section: ["Window", "窗口", "視窗"], titles: titles, owner: owner)
    }

    /// Only accessibility tab-control labels are read, never file lists,
    /// document contents, browser web content or the user's selected text.
    private func nativeTabLabels(_ window: AXUIElement) -> [String]? {
        let groupRoles: Set<String> = [kAXTabGroupRole, "AXTabBar"]
        let radioLabels: Set<String> = ["Tab Bar", "Tabs", "标签页栏", "标签栏", "标签页", "標籤頁列", "標籤列", "標籤頁"]
        let branchRoles: Set<String> = [kAXWindowRole, kAXGroupRole, kAXSplitGroupRole, kAXToolbarRole,
                                        kAXRadioGroupRole, "AXTabBar", kAXTabGroupRole]
        let tabRoles: Set<String> = [kAXRadioButtonRole, "AXTabButton", "AXTab"]
        func isTabGroup(_ candidate: AXUIElement, role: String) -> Bool {
            if groupRoles.contains(role) { return true }
            if let tabs = value(candidate, "AXTabs") as? [AXUIElement], !tabs.isEmpty { return true }
            guard role == kAXRadioGroupRole || role == kAXGroupRole else { return false }
            return [value(candidate, kAXTitleAttribute) as? String,
                    value(candidate, kAXDescriptionAttribute) as? String]
                .compactMap { $0 }.contains(where: radioLabels.contains)
        }
        func labels(in group: AXUIElement) -> [String]? {
            // AXTabs is an explicit native accessibility relation to actual tabs.
            let explicitTabs = value(group, "AXTabs") as? [AXUIElement]
            var controls: [AXUIElement] = explicitTabs ?? []
            if explicitTabs == nil {
                let children = value(group, kAXChildrenAttribute) as? [AXUIElement] ?? []
                for child in children.prefix(100) {
                    let role = value(child, kAXRoleAttribute) as? String ?? ""
                    if tabRoles.contains(role) || value(child, kAXSubroleAttribute) as? String == "AXTabButton" {
                        controls.append(child)
                    } else if role == kAXGroupRole || role == kAXRadioGroupRole {
                        let nested = value(child, kAXChildrenAttribute) as? [AXUIElement] ?? []
                        controls.append(contentsOf: nested.prefix(100).filter { leaf in
                            let leafRole = value(leaf, kAXRoleAttribute) as? String ?? ""
                            return tabRoles.contains(leafRole) ||
                                value(leaf, kAXSubroleAttribute) as? String == "AXTabButton"
                        })
                    }
                }
            }
            var result: [String] = []
            guard !controls.isEmpty, controls.count <= 100 else { return nil }
            for tab in controls {
                let role = value(tab, kAXRoleAttribute) as? String ?? ""
                guard tabRoles.contains(role) || role == kAXButtonRole ||
                      value(tab, kAXSubroleAttribute) as? String == "AXTabButton" else { return nil }
                let raw = (value(tab, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } ??
                    (value(tab, kAXDescriptionAttribute) as? String)
                guard let raw = raw, !raw.isEmpty, raw.count <= 300 else { return nil }
                result.append(raw)
            }
            return result
        }

        var queue: [(AXUIElement, Int)] = [(window, 0)], visited = 0
        var groups: [[String]] = [], invalidGroup = false
        while !queue.isEmpty, visited < 90 {
            let (candidate, depth) = queue.removeFirst(); visited += 1
            guard let role = value(candidate, kAXRoleAttribute) as? String else { continue }
            if isTabGroup(candidate, role: role) {
                if let tabs = labels(in: candidate) { groups.append(tabs) }
                else { invalidGroup = true }
                continue
            }
            guard depth < 4, branchRoles.contains(role),
                  let children = value(candidate, kAXChildrenAttribute) as? [AXUIElement],
                  children.count <= 90 else { continue }
            queue.append(contentsOf: children.map { ($0, depth + 1) })
        }
        guard queue.isEmpty, !invalidGroup, groups.count <= 1 else { return nil }
        if let tabs = groups.first { return tabs }
        // No tab control exists: a normal single-content window may have the
        // tab bar hidden. The exact window title is its one native label.
        guard let title = value(window, kAXTitleAttribute) as? String,
              !title.isEmpty, title.count <= 300 else { return nil }
        return [title]
    }

    private func makeMergePlan(_ app: String) -> MergePlan? {
        guard let type = adapter(for: app, merging: true), trusted else { return nil }
        let owners = running(app)
        guard owners.count == 1, let owner = owners.first, !owner.isHidden,
              !appHasModal(owner),
              let scope = exactWindowScope(owner, key: app, includeMinimized: false),
              scope.count >= 2, scope.count <= 20,
              let menu = nativeMergeMenu(type, owner: owner) else { return nil }
        // Finder's command targets all compatible windows, not just what a
        // particular display/Space showed. Require the entire verified scope
        // to be presently onscreen, free of full-screen/special windows.
        let onscreen = Set(cgRecords(onScreen: true).filter { $0.pid == owner.processIdentifier }.map(\.id))
        var labels: [String] = []
        for (snapshot, ax) in scope {
            guard let id = snapshot.id, onscreen.contains(id),
                  (value(ax.element, "AXFullScreen") as? NSNumber)?.boolValue != true,
                  let tabs = nativeTabLabels(ax.element) else { return nil }
            labels.append(contentsOf: tabs)
        }
        // Duplicate labels could hide content substitution. Without unique
        // native labels we cannot prove the whole merge preserved content.
        guard labels.count >= scope.count, labels.count <= 100, Set(labels).count == labels.count else { return nil }
        return MergePlan(scope: scope.map { $0.0 }.sorted { $0.id! < $1.id! }, labels: labels.sorted(),
                         owner: owner, adapter: type, menu: menu)
    }

    private func preview(_ targets: [DesktopTarget], plan: MergePlan) -> DesktopMergePreview {
        let exactIDs = Set(plan.scope.compactMap(\.id))
        var chosenIDs = Set<UInt32>()
        for target in targets {
            if target.kind == .dock && target.id == "dock:\(target.app)" { continue }
            guard target.kind == .win, let id = target.windowID, exactIDs.contains(id) else {
                return DesktopMergePreview(status: .blocked, detail: "选中的原窗口不属于已核验的原生合并范围。", scope: [])
            }
            chosenIDs.insert(id)
        }
        if chosenIDs == exactIDs {
            return DesktopMergePreview(status: .ready, detail: "将使用原生菜单合并该应用完整的 \(plan.scope.count) 个窗口（\(plan.labels.count) 个内容标签）。", scope: plan.scope)
        }
        return DesktopMergePreview(status: .expand, detail: "系统只能合并该应用的全部 \(plan.scope.count) 个兼容窗口；请明确确认完整范围。", scope: plan.scope)
    }

    /// Browser merges have a different contract from Finder's app-wide command:
    /// the browser-native tab mover is tied to the exact explicitly selected
    /// window IDs, in exactly one live process. Never expand the scope to other
    /// windows or choose the first process with the same bundle identifier.
    private func browserMergeInputs(_ targets: [DesktopTarget], app: String)
        -> (windows: [DesktopWindowSnapshot], owner: NSRunningApplication)? {
        guard trusted, ["com.apple.Safari", "com.google.Chrome"].contains(app), targets.count >= 2,
              targets.allSatisfy({ $0.kind == .win && $0.app == app }),
              Set(targets.map(\.id)).count == targets.count else { return nil }
        let windows = targets.compactMap { snapshot(for: $0) }
        guard windows.count == targets.count,
              let first = windows.first, let launch = first.launchDate,
              let owner = NSRunningApplication(processIdentifier: first.pid),
              valid(owner, matching: app), incarnation(owner) == launch, !owner.isHidden,
              windows.allSatisfy({ $0.id != nil && $0.pid == first.pid && $0.launchDate == launch && !$0.minimized }),
              !appHasModal(owner) else { return nil }
        return (windows, owner)
    }

    func mergePreview(_ targets: [DesktopTarget]) -> DesktopMergePreview {
        if let app = targets.first?.app,
           ["com.apple.Safari", "com.google.Chrome"].contains(app),
           targets.allSatisfy({ $0.app == app }) {
            guard targets.count >= 2, targets.allSatisfy({ $0.kind == .win }) else {
                return DesktopMergePreview(status: .blocked, detail: "请直接点选至少两个同一浏览器的窗口；只合并明确选中的窗口。", scope: [])
            }
            guard let input = browserMergeInputs(targets, app: app) else {
                return DesktopMergePreview(status: .blocked, detail: "选中浏览器窗口的原生身份或兼容状态无法核验；不会合并其他窗口。", scope: [])
            }
            return app == "com.apple.Safari"
                ? SafariTabMergeAdapter.preview(input.windows, owner: input.owner, controller: self)
                : ChromeTabMergeAdapter.preview(input.windows, owner: input.owner, controller: self)
        }
        guard !targets.isEmpty, let app = targets.first?.app,
              targets.allSatisfy({ $0.app == app }), adapter(for: app, merging: true) != nil else {
            return DesktopMergePreview(status: .blocked, detail: "仅支持已验证的同一应用原生窗口合并；不同应用或未支持的浏览器请使用同调/超量。", scope: [])
        }
        guard let plan = makeMergePlan(app) else {
            return DesktopMergePreview(status: .blocked,
                detail: "原生合并菜单、完整普通窗口范围或真实标签内容无法核验；未操作。", scope: [])
        }
        return preview(targets, plan: plan)
    }

    /// AppKit's native window tab groups retain separate NSWindow objects.
    /// Inactive tabs may therefore remain in AXWindows and CG .optionAll even
    /// though exactly one grouped surface is visible. Do not confuse those
    /// retained identities with separate visible windows.
    private func verifyNativeMerge(_ plan: MergePlan, app: String) -> (DesktopWindowSnapshot, Int)? {
        let owner = plan.owner, pid = owner.processIdentifier
        guard valid(owner, matching: app), let launch = incarnation(owner),
              plan.scope.allSatisfy({ $0.pid == pid && $0.launchDate == launch }),
              let elements = axElements(owner) else { return nil }
        let oldIDs = Set(plan.scope.compactMap(\.id))
        let raw = cgRecords().filter { $0.pid == pid && $0.layer == 0 }
        let visibleRaw = cgRecords(onScreen: true).filter { $0.pid == pid && $0.layer == 0 }
        let visibleIDs = Set(visibleRaw.map(\.id))
        let visible = visibleRaw.filter { !isKnownBacking($0, onscreen: visibleIDs) }
        guard visible.count == 1, let surface = visible.first, oldIDs.contains(surface.id),
              raw.contains(where: { $0.id == surface.id }),
              raw.allSatisfy({ oldIDs.contains($0.id) || isKnownBacking($0, onscreen: visibleIDs) }) else { return nil }

        let windows = elements.filter { !isFinderDesktop($0, key: app) }
        guard !windows.isEmpty, windows.count <= plan.labels.count else { return nil }
        let originalTitles = Set(plan.scope.map(\.title))
        let originalLabels = Set(plan.labels)
        var seenTitles = Set<String>()
        // Inactive tabs may have lost their exposed standard subrole, but
        // must still correspond to a known original window/tab identity.
        // Require original exact document URL for original document windows.
        for window in windows {
            var ownerPID: pid_t = 0
            guard AXUIElementGetPid(window, &ownerPID) == .success, ownerPID == pid,
                  value(window, kAXRoleAttribute) as? String == kAXWindowRole,
                  let title = value(window, kAXTitleAttribute) as? String,
                  (originalTitles.contains(title) || originalLabels.contains(title)),
                  seenTitles.insert(title).inserted else { return nil }
            if let original = plan.scope.first(where: { $0.title == title }), let doc = original.documentURL,
               document(window) != doc { return nil }
            if let explicit = (value(window, "AXWindowNumber") as? NSNumber)?.uint32Value,
               !oldIDs.contains(explicit) { return nil }
        }

        let candidates = windows.compactMap { axRecord($0, pid: pid) }.filter { record in
            record.standard && !record.minimized && sameFrame(record.frame, surface.frame) &&
            (record.explicitID == nil || record.explicitID == surface.id) &&
            (surface.title == nil || surface.title == record.title)
        }
        let root = appElement(owner)
        var active: AXRecord?
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let indicated = element(value(root, attribute)),
               let exact = candidates.first(where: { CFEqual($0.element, indicated) }) {
                active = exact; break
            }
        }
        if active == nil && candidates.count == 1 { active = candidates[0] }
        guard let record = active, let tabs = nativeTabLabels(record.element), tabs.count >= 2,
              tabs.count == plan.labels.count, tabs.sorted() == plan.labels else { return nil }
        // Read-only outcome. Don't rebind the cache to an ambiguous inactive
        // tab proxy or guess which original AX object survived.
        return (snapshot(owner, record, id: surface.id, key: app), tabs.count)
    }

    func mergeWindows(_ targets: [DesktopTarget]) async -> DesktopWindowResponse {
        if let app = targets.first?.app,
           ["com.apple.Safari", "com.google.Chrome"].contains(app),
           targets.allSatisfy({ $0.app == app }) {
            guard let input = browserMergeInputs(targets, app: app) else {
                return DesktopWindowResponse(false, "浏览器选定窗口已变化、不可核验或不兼容；未合并。")
            }
            let preview = app == "com.apple.Safari"
                ? SafariTabMergeAdapter.preview(input.windows, owner: input.owner, controller: self)
                : ChromeTabMergeAdapter.preview(input.windows, owner: input.owner, controller: self)
            let ids = Set(input.windows.compactMap(\.id))
            guard preview.status == .ready, Set(preview.scope.compactMap(\.id)) == ids,
                  preview.scope.count == input.windows.count else {
                return DesktopWindowResponse(false, preview.detail)
            }
            return app == "com.apple.Safari"
                ? await SafariTabMergeAdapter.merge(input.windows, owner: input.owner, controller: self)
                : await ChromeTabMergeAdapter.merge(input.windows, owner: input.owner, controller: self)
        }
        guard let app = targets.first?.app, !targets.isEmpty, targets.allSatisfy({ $0.app == app }),
              let initial = makeMergePlan(app), preview(targets, plan: initial).status == .ready else {
            return DesktopWindowResponse(false, "原生合并能力或全部作用范围未获核验/确认；未操作。")
        }
        _ = initial.owner.activate()
        await pause()
        guard let verified = makeMergePlan(app),
              verified.owner.processIdentifier == initial.owner.processIdentifier,
              incarnation(verified.owner) == incarnation(initial.owner),
              verified.labels == initial.labels,
              verified.scope.count == initial.scope.count,
              initial.scope.allSatisfy({ old in verified.scope.contains { sameNativeIdentity(old, $0) } }),
              preview(targets, plan: verified).status == .ready else {
            return DesktopWindowResponse(false, "确认后原窗口范围或标签内容发生变化；未操作。")
        }
        let request = AXUIElementPerformAction(verified.menu, kAXPressAction as CFString)
        guard request == .success || request == .cannotComplete else {
            return DesktopWindowResponse(false, "原应用拒绝原生合并操作。")
        }
        for _ in 0..<30 {
            if let (surviving, count) = verifyNativeMerge(verified, app: app) {
                return DesktopWindowResponse(true,
                    "已核验原生合并：\(verified.scope.count) 个原窗口成为一个窗口，保留全部 \(count) 个真实标签。", window: surviving)
            }
            if detectedModal(verified.owner) == true {
                return DesktopWindowResponse(false, "原应用出现确认提示，未能核验所有窗口和标签；未自动处理。")
            }
            await pause()
        }
        return DesktopWindowResponse(false, "已请求原生合并，但未能确认原窗口身份和全部真实标签内容均保留。")
    }
}
// MARK: - Full-screen & cross-Space selection preparation
extension DesktopWindowController {
    private func isFullScreenElement(_ element: AXUIElement) -> Bool {
        (value(element, "AXFullScreen") as? NSNumber)?.boolValue == true
    }

    /// Reads public AXFullScreen only after exact verified CG/AX identity resolution.
    func isFullScreen(_ window: DesktopWindowSnapshot) -> Bool {
        guard let (_, ax) = resolve(window) else { return false }
        return isFullScreenElement(ax.element)
    }

    func isApplicationHidden(_ window: DesktopWindowSnapshot) -> Bool {
        guard let (app, _) = resolve(window) else { return false }
        return app.isHidden
    }

    /// Public CoreGraphics on-screen inventory only includes non-minimized,
    /// non-hidden windows belonging to the currently active Space(s).
    func isOnActiveSpace(_ window: DesktopWindowSnapshot) -> Bool {
        guard let id = window.id, let (app, ax) = resolve(window),
              !app.isHidden, !ax.minimized, !isFullScreenElement(ax.element) else { return false }
        return cgRecords(onScreen: true).contains { $0.id == id && $0.pid == window.pid }
    }

    /// Read-only preflight before changing public AXFullScreen on an exact window.
    func fullScreenPreflight(_ window: DesktopWindowSnapshot, fullScreen: Bool) -> DesktopWindowResponse {
        guard trusted else { return DesktopWindowResponse(false, "需要辅助功能授权；未操作。") }
        guard let id = window.id, let launch = window.launchDate,
              let (app, ax) = resolve(window),
              incarnation(app) == launch,
              ax.title == window.title, ax.document == window.documentURL else {
            return failedIdentity()
        }
        guard !app.isHidden else {
            return result(app, ax, saved: window, success: false, "所属应用当前已隐藏；未更改全屏状态。")
        }
        guard !ax.minimized, ax.standard else {
            return result(app, ax, saved: window, success: false, "目标不是可切换全屏的标准窗口；未操作。")
        }
        guard !appHasModal(app), !isModal(ax.element),
              (value(ax.element, kAXModalAttribute) as? NSNumber)?.boolValue != true,
              (value(ax.element, "AXSheets") as? [AXUIElement])?.isEmpty != false else {
            return result(app, ax, saved: window, success: false, "应用或窗口存在模态提示；未更改全屏状态。")
        }
        guard let currentFS = (value(ax.element, "AXFullScreen") as? NSNumber)?.boolValue else {
            return result(app, ax, saved: window, success: false, "窗口未暴露公开全屏属性；未操作。")
        }
        if currentFS == fullScreen {
            return result(app, ax, saved: window, success: true,
                          fullScreen ? "窗口已在全屏状态。" : "窗口已不在全屏状态。")
        }
        guard settable(ax.element, "AXFullScreen") else {
            return result(app, ax, saved: window, success: false, "应用不允许更改这个窗口的全屏状态。")
        }
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(ax.element, &actualPID) == .success, actualPID == window.pid,
              cgRecords().contains(where: { $0.id == id && $0.pid == window.pid }) else {
            return failedIdentity()
        }
        return result(app, ax, saved: window, success: true, "窗口身份、模态状态与全屏写入权限已核验。")
    }

    /// Read-only preflight before changing public AXMinimized on an exact window.
    func minimizePreflight(_ window: DesktopWindowSnapshot, minimized: Bool) -> DesktopWindowResponse {
        guard trusted else { return DesktopWindowResponse(false, "需要辅助功能授权；未操作。") }
        guard let launch = window.launchDate,
              let (app, ax) = resolve(window),
              incarnation(app) == launch,
              ax.title == window.title, ax.document == window.documentURL else {
            return failedIdentity()
        }
        guard !app.isHidden else {
            return result(app, ax, saved: window, success: false, "所属应用当前已隐藏；未更改最小化状态。")
        }
        guard !appHasModal(app) else {
            return result(app, ax, saved: window, success: false, "应用存在模态提示；未更改最小化状态。")
        }
        if ax.minimized == minimized {
            return result(app, ax, saved: window, success: true,
                          minimized ? "窗口已最小化。" : "窗口已展开。")
        }
        guard settable(ax.element, kAXMinimizedAttribute) else {
            return result(app, ax, saved: window, success: false, "应用不允许改变这个窗口的最小化状态。")
        }
        return result(app, ax, saved: window, success: true, "窗口身份、模态状态与展开权限已核验。")
    }

    /// Writes public AXFullScreen and waits for macOS animation and AX/CG geometry to stabilize.
    func setFullScreen(_ window: DesktopWindowSnapshot, _ fullScreen: Bool) async -> DesktopWindowResponse {
        let preflight = fullScreenPreflight(window, fullScreen: fullScreen)
        guard preflight.success else { return preflight }
        guard let id = window.id, let launch = window.launchDate,
              let (app, ax) = resolve(window),
              incarnation(app) == launch,
              ax.title == window.title, ax.document == window.documentURL else {
            return failedIdentity()
        }
        if (value(ax.element, "AXFullScreen") as? NSNumber)?.boolValue == fullScreen {
            return result(app, ax, saved: window, success: true,
                          fullScreen ? "窗口已在全屏状态。" : "窗口已不在全屏状态。")
        }
        let initialFrame = ax.frame
        let status = AXUIElementSetAttributeValue(
            ax.element,
            "AXFullScreen" as CFString,
            fullScreen ? kCFBooleanTrue : kCFBooleanFalse
        )
        guard status == .success || status == .cannotComplete else {
            return result(app, ax, saved: window, success: false,
                          fullScreen ? "应用拒绝恢复全屏状态。" : "应用拒绝退出全屏状态。")
        }

        var lastFrame: CGRect?
        var stableCount = 0
        for attempt in 0..<32 {
            await pause()
            guard !app.isTerminated, incarnation(app) == launch else {
                return DesktopWindowResponse(false, "切换全屏期间原应用已退出或实例变化。")
            }
            if detectedModal(app) == true {
                return DesktopWindowResponse(false, "切换全屏期间应用出现模态提示；已停止。")
            }
            guard let (liveApp, fresh) = resolve(window),
                  fresh.title == window.title, fresh.document == window.documentURL,
                  (value(fresh.element, "AXFullScreen") as? NSNumber)?.boolValue == fullScreen,
                  fresh.standard, !fresh.minimized else {
                lastFrame = nil; stableCount = 0; continue
            }
            let cgMatch = cgRecords().first(where: { $0.id == id && $0.pid == window.pid })
                .map { sameFrame($0.frame, fresh.frame, tolerance: 4) } ?? false
            guard cgMatch else {
                lastFrame = nil; stableCount = 0; continue
            }
            let frameMoved = !sameFrame(fresh.frame, initialFrame, tolerance: 4)
            guard frameMoved || attempt >= 4 else {
                lastFrame = nil; stableCount = 0; continue
            }
            if let previous = lastFrame, sameFrame(previous, fresh.frame, tolerance: 2) {
                stableCount += 1
            } else {
                lastFrame = fresh.frame
                stableCount = 1
            }
            if stableCount >= 2 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !app.isTerminated, incarnation(app) == launch, !appHasModal(liveApp),
                      let (finalApp, finalAX) = resolve(window),
                      finalAX.title == window.title, finalAX.document == window.documentURL,
                      (value(finalAX.element, "AXFullScreen") as? NSNumber)?.boolValue == fullScreen,
                      finalAX.standard, !finalAX.minimized,
                      sameFrame(finalAX.frame, fresh.frame, tolerance: 3) else {
                    lastFrame = nil; stableCount = 0; continue
                }
                let finalSnap = snapshot(finalApp, finalAX, id: id, key: window.app)
                return DesktopWindowResponse(
                    true,
                    fullScreen ? "已核验窗口稳定恢复全屏。" : "已核验窗口稳定退出全屏。",
                    window: finalSnap
                )
            }
        }
        return DesktopWindowResponse(
            false,
            fullScreen ? "已请求恢复全屏，但未能核验窗口稳定进入全屏。" : "已请求退出全屏，但未能核验窗口稳定退出全屏。",
            window: current(window)
        )
    }

    /// Waits for an expanded window's AX/CG geometry to stabilize after unminimizing.
    func waitWindowSettled(_ window: DesktopWindowSnapshot, requireOnscreen: Bool = false) async -> DesktopWindowSnapshot? {
        guard let id = window.id, let launch = window.launchDate else { return nil }
        var lastFrame: CGRect?
        var stableCount = 0
        for _ in 0..<18 {
            guard let (app, ax) = resolve(window),
                  incarnation(app) == launch, !app.isHidden, !appHasModal(app),
                  ax.standard, !ax.minimized, !isFullScreenElement(ax.element),
                  ax.title == window.title, ax.document == window.documentURL else {
                lastFrame = nil; stableCount = 0; await pause(); continue
            }
            let cgMatch = cgRecords().first(where: { $0.id == id && $0.pid == window.pid })
                .map { sameFrame($0.frame, ax.frame, tolerance: 4) } ?? false
            let onscreenOK = !requireOnscreen ||
                cgRecords(onScreen: true).contains(where: { $0.id == id && $0.pid == window.pid && sameFrame($0.frame, ax.frame, tolerance: 4) })
            if cgMatch && onscreenOK {
                if let previous = lastFrame, sameFrame(previous, ax.frame, tolerance: 2) {
                    stableCount += 1
                } else {
                    lastFrame = ax.frame
                    stableCount = 1
                }
                if stableCount >= 2 {
                    return snapshot(app, ax, id: id, key: window.app)
                }
            } else {
                lastFrame = nil; stableCount = 0
            }
            await pause()
        }
        return nil
    }

    private func safariNativeIdentifier(_ element: AXUIElement) -> (base: String, fields: [String: String])? {
        guard let raw = value(element, "AXIdentifier") as? String, !raw.isEmpty,
              let q = raw.firstIndex(of: "?"),
              let parts = URLComponents(string: String(raw[q...]))?.queryItems else { return nil }
        var fields: [String: String] = [:]
        for item in parts {
            guard fields[item.name] == nil else { return nil }
            fields[item.name] = item.value ?? ""
        }
        return (String(raw[..<q]), fields)
    }

    /// Read-only full-window scope collector that includes verified full-screen and
    /// minimized ordinary windows without touching any window state.
    private func preparableFullWindowScope(_ owner: NSRunningApplication, key: String,
                                           strictAllLayer0: Bool) -> [(DesktopWindowSnapshot, AXRecord)]? {
        guard trusted, valid(owner, matching: key), let launch = incarnation(owner),
              let all = axElements(owner) else { return nil }
        let elements = all.filter { !isFinderDesktop($0, key: key) }
        let rows = cgRecords().filter { $0.pid == owner.processIdentifier && $0.layer == 0 }
        var records = elements.compactMap { axRecord($0, pid: owner.processIdentifier) }
        guard records.count == elements.count else { return nil }
        for row in rows where row.onScreen != true {
            guard let known = remembered[Identity(pid: row.pid, id: row.id)], known.launchDate == launch,
                  !records.contains(where: { CFEqual($0.element, known.element) }),
                  let direct = cached(row.id, app: owner, records: records, rows: rows, requireCG: true),
                  isFullScreenElement(direct.element), !isFinderDesktop(direct.element, key: key) else { continue }
            records.append(direct)
        }

        var verified: [(DesktopWindowSnapshot, AXRecord)] = []
        var matchedIDs = Set<UInt32>()

        for record in records {
            guard !isModal(record.element),
                  (value(record.element, kAXModalAttribute) as? NSNumber)?.boolValue != true,
                  (value(record.element, "AXSheets") as? [AXUIElement])?.isEmpty != false else { return nil }
            if !record.minimized {
                guard record.standard else { return nil }
            } else {
                let role = value(record.element, kAXRoleAttribute) as? String
                let subrole = value(record.element, kAXSubroleAttribute) as? String
                guard role == kAXWindowRole,
                      record.standard || subrole == kAXDialogSubrole || subrole == "AXMinimizedWindow" else { return nil }
            }

            let candidates = rows.filter { identityMatches($0, record) }
            if candidates.count == 1, let row = candidates.first,
               records.filter({ identityMatches(row, $0) }).count == 1,
               matchedIDs.insert(row.id).inserted {
                if let prior = remembered[Identity(pid: owner.processIdentifier, id: row.id)],
                   prior.launchDate == launch, !CFEqual(prior.element, record.element) {
                    guard prior.title == record.title, prior.document == record.document,
                          !remembered.contains(where: { other, state in
                              other.pid == owner.processIdentifier && other.id != row.id &&
                                  state.launchDate == launch && CFEqual(state.element, record.element)
                          }) else { return nil }
                }
                guard cache(owner, id: row.id, record: record, hasCG: true, allowProxyRebind: true) else { return nil }
                verified.append((snapshot(owner, record, id: row.id, key: key), record))
                continue
            }

            if record.minimized {
                let cachedMatches = remembered.filter { identity, state in
                    identity.pid == owner.processIdentifier && state.launchDate == launch &&
                        CFEqual(state.element, record.element) &&
                        state.document == record.document &&
                        (state.title == record.title || state.document != nil)
                }
                if cachedMatches.count == 1, let (identity, _) = cachedMatches.first,
                   !rows.contains(where: { $0.id == identity.id && $0.pid != owner.processIdentifier }),
                   matchedIDs.insert(identity.id).inserted {
                    verified.append((snapshot(owner, record, id: identity.id, key: key), record))
                    continue
                }
            }
            return nil
        }

        let visibleRows = cgRecords(onScreen: true).filter { $0.pid == owner.processIdentifier && $0.layer == 0 }
        let onscreen = Set(visibleRows.map(\.id))
        if strictAllLayer0 {
            guard rows.filter({ !matchedIDs.contains($0.id) }).allSatisfy({ row in
                isKnownBacking(row, onscreen: onscreen) ||
                    (!onscreen.contains(row.id) && row.title == nil && !finite(row.frame))
            }) else { return nil }
        } else {
            guard rows.filter({ !matchedIDs.contains($0.id) &&
                (onscreen.contains($0.id) || ($0.frame.width >= 80 && $0.frame.height >= 50)) }).allSatisfy({ row in
                isKnownBacking(row, onscreen: onscreen)
            }) else { return nil }
        }
        return verified
    }

    private func chromeSelectionMergePreview(_ targets: [DesktopTarget]) -> (preview: DesktopMergePreview, prepareCount: Int) {
        guard targets.count >= 2, targets.allSatisfy({ $0.kind == .win && $0.app == "com.google.Chrome" }),
              Set(targets.map(\.id)).count == targets.count else {
            return (DesktopMergePreview(status: .blocked,
                detail: "请直接点选至少两个不重复的 Chrome 窗口；只合并明确选中的窗口。", scope: []), 0)
        }
        guard targets.count <= 16 else {
            return (DesktopMergePreview(status: .blocked,
                detail: "Chrome 原生合并一次最多支持 16 个明确选中的窗口；未操作。", scope: []), 0)
        }
        var windows: [DesktopWindowSnapshot] = []
        var records: [(DesktopWindowSnapshot, AXRecord)] = []
        var owner: NSRunningApplication?
        var launch: Date?
        var seenIDs = Set<UInt32>()

        for target in targets {
            guard let snap = snapshot(for: target),
                  let id = snap.id, let snapLaunch = snap.launchDate,
                  let (app, ax) = resolve(snap),
                  ax.title == snap.title, ax.document == snap.documentURL,
                  !ax.title.isEmpty,
                  seenIDs.insert(id).inserted else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "选中 Chrome 窗口的原生身份无法完整核验；不会合并其他窗口。", scope: []), 0)
            }
            if let existingOwner = owner, let existingLaunch = launch {
                guard app.processIdentifier == existingOwner.processIdentifier, snapLaunch == existingLaunch else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选 Chrome 窗口不属于同一进程实例；无法合并。", scope: []), 0)
                }
            } else {
                owner = app; launch = snapLaunch
            }
            windows.append(snap)
            records.append((snap, ax))
        }
        guard let owner = owner, let launch = launch,
              valid(owner, matching: "com.google.Chrome"), incarnation(owner) == launch,
              !owner.isHidden, !appHasModal(owner) else {
            return (DesktopMergePreview(status: .blocked,
                detail: "Chrome 进程已隐藏、存在模态提示或实例已变化；未操作。", scope: []), 0)
        }

        var fsCount = 0
        var minCount = 0
        var prepareCount = 0
        for (_, ax) in records {
            guard (value(ax.element, kAXModalAttribute) as? NSNumber)?.boolValue != true,
                  (value(ax.element, "AXSheets") as? [AXUIElement])?.isEmpty != false else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "所选 Chrome 窗口存在模态提示或对话框；未操作。", scope: []), 0)
            }
            let fs = isFullScreenElement(ax.element)
            if ax.minimized {
                let role = value(ax.element, kAXRoleAttribute) as? String
                let subrole = value(ax.element, kAXSubroleAttribute) as? String
                guard role == kAXWindowRole,
                      ax.standard || subrole == kAXDialogSubrole || subrole == "AXMinimizedWindow" else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选最小化 Chrome 窗口不是可核验的普通窗口；未操作。", scope: []), 0)
                }
                guard settable(ax.element, kAXMinimizedAttribute) else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选最小化 Chrome 窗口不支持展开；未操作。", scope: []), 0)
                }
                minCount += 1
            } else {
                guard ax.standard, !isModal(ax.element) else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选 Chrome 窗口不是可核验的普通窗口；未操作。", scope: []), 0)
                }
            }
            if fs {
                guard settable(ax.element, "AXFullScreen") else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选全屏 Chrome 窗口不支持退出全屏；未操作。", scope: []), 0)
                }
                fsCount += 1
            }
            if fs || ax.minimized { prepareCount += 1 }
        }
        guard prepareCount > 0 else { return (mergePreview(targets), 0) }

        let actionText: String
        if fsCount > 0 && minCount > 0 {
            actionText = "须先展开 \(minCount) 个最小化窗口并退出 \(fsCount) 个全屏窗口"
        } else if fsCount > 0 {
            actionText = "须先退出所选 \(fsCount) 个全屏窗口"
        } else {
            actionText = "须先展开所选 \(minCount) 个最小化窗口"
        }
        return (DesktopMergePreview(
            status: .ready,
            detail: "仅准备所选 \(windows.count) 个 Chrome 窗口：\(actionText)，随后重新核验原生标签与配置后再合并。",
            scope: windows
        ), prepareCount)
    }

    private func safariSelectionMergePreview(_ targets: [DesktopTarget]) -> (preview: DesktopMergePreview, prepareCount: Int) {
        guard targets.count >= 2, targets.allSatisfy({ $0.kind == .win && $0.app == "com.apple.Safari" }),
              Set(targets.map(\.id)).count == targets.count else {
            return (DesktopMergePreview(status: .blocked,
                detail: "请直接点选至少两个不重复的 Safari 窗口；只合并明确选中的窗口。", scope: []), 0)
        }
        var selectedSnapshots: [DesktopWindowSnapshot] = []
        var owner: NSRunningApplication?
        var launch: Date?
        var chosenIDs = Set<UInt32>()

        for target in targets {
            guard let snap = snapshot(for: target),
                  let id = snap.id, let snapLaunch = snap.launchDate,
                  let (app, ax) = resolve(snap),
                  ax.title == snap.title, ax.document == snap.documentURL,
                  chosenIDs.insert(id).inserted else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "选中 Safari 窗口的原生身份无法完整核验；未操作。", scope: []), 0)
            }
            if let existingOwner = owner, let existingLaunch = launch {
                guard app.processIdentifier == existingOwner.processIdentifier, snapLaunch == existingLaunch else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "所选 Safari 窗口不属于同一进程实例；无法合并。", scope: []), 0)
                }
            } else {
                owner = app; launch = snapLaunch
            }
            selectedSnapshots.append(snap)
        }
        guard let owner = owner, let launch = launch,
              valid(owner, matching: "com.apple.Safari"), incarnation(owner) == launch,
              !owner.isHidden, !appHasModal(owner) else {
            return (DesktopMergePreview(status: .blocked,
                detail: "Safari 进程已隐藏、存在模态提示或实例已变化；未操作。", scope: []), 0)
        }
        guard let full = preparableFullWindowScope(owner, key: "com.apple.Safari", strictAllLayer0: false),
              full.count >= 2, full.count <= 12 else {
            return (DesktopMergePreview(status: .blocked,
                detail: "Safari 全部兼容窗口范围无法完整核验（需 2–12 个普通窗口）；未操作。", scope: []), 0)
        }

        var uuids = Set<UUID>()
        var prepareCount = 0
        for (_, ax) in full {
            if (value(ax.element, "AXPrivateBrowsing") as? NSNumber)?.boolValue == true ||
               (value(ax.element, "AXIsPrivate") as? NSNumber)?.boolValue == true {
                return (DesktopMergePreview(status: .blocked,
                    detail: "Safari 包含无痕/私密浏览窗口，不支持原生合并；未操作。", scope: []), 0)
            }
            guard let ident = safariNativeIdentifier(ax.element),
                  ident.base == "SafariWindow",
                  let uuid = ident.fields["UUID"].flatMap(UUID.init(uuidString:)),
                  uuids.insert(uuid).inserted else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "Safari 包含非普通或无法唯一核验的窗口，不支持原生合并；未操作。", scope: []), 0)
            }
            if ident.fields["IsSecure"] == "true" {
                return (DesktopMergePreview(status: .blocked,
                    detail: "Safari 包含无痕/私密浏览窗口，不支持原生合并；未操作。", scope: []), 0)
            }
            guard ident.fields["IsSecure"] == "false" else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "Safari 普通非无痕窗口身份未确认；未操作。", scope: []), 0)
            }
            let fs = isFullScreenElement(ax.element)
            if fs {
                guard settable(ax.element, "AXFullScreen") else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "Safari 全屏窗口不支持退出全屏；未操作。", scope: []), 0)
                }
            }
            if ax.minimized {
                guard settable(ax.element, kAXMinimizedAttribute) else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "Safari 最小化窗口不支持展开；未操作。", scope: []), 0)
                }
            }
            if fs || ax.minimized { prepareCount += 1 }
        }

        let allIDs = Set(full.compactMap { $0.0.id })
        guard chosenIDs.isSubset(of: allIDs) else {
            return (DesktopMergePreview(status: .blocked,
                detail: "选中的 Safari 窗口不属于已核验的全部兼容范围；未操作。", scope: []), 0)
        }
        guard prepareCount > 0 else { return (mergePreview(targets), 0) }

        if chosenIDs == allIDs {
            return (DesktopMergePreview(
                status: .ready,
                detail: "已明确选中 Safari 全部 \(full.count) 个兼容窗口：须先退出全屏/展开其中 \(prepareCount) 个窗口，随后重新核验默认标签组与原生菜单后再合并。",
                scope: selectedSnapshots
            ), prepareCount)
        }
        let other = full.filter { $0.0.id.map { !chosenIDs.contains($0) } == true }.sorted { $0.0.id! < $1.0.id! }
        var expanded = selectedSnapshots
        for (snap, _) in other {
            guard let current = snapshot(for: snap.target),
                  current.id == snap.id, current.pid == snap.pid,
                  current.app == snap.app, current.launchDate == snap.launchDate,
                  sameFrame(current.frame, snap.frame, tolerance: 5),
                  current.title == snap.title else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "Safari 其余兼容窗口的精确身份无法核验；未合并。", scope: []), 0)
            }
            expanded.append(current)
        }
        return (DesktopMergePreview(
            status: .expand,
            detail: "Safari 原生只能合并全部 \(expanded.count) 个兼容窗口（其中 \(prepareCount) 个须先退出全屏/展开）；请明确确认完整范围，确认前不会操作任何未选窗口。",
            scope: expanded
        ), prepareCount)
    }

    private func nativeAppSelectionMergePreview(_ targets: [DesktopTarget], app: String) -> (preview: DesktopMergePreview, prepareCount: Int) {
        let owners = running(app)
        guard owners.count == 1, let owner = owners.first, !owner.isHidden, !appHasModal(owner) else {
            return (DesktopMergePreview(status: .blocked,
                detail: "\(name(app)) 进程不可核验、已隐藏或存在模态提示；未操作。", scope: []), 0)
        }
        guard let full = preparableFullWindowScope(owner, key: app, strictAllLayer0: true),
              full.count >= 2, full.count <= 20 else {
            return (DesktopMergePreview(status: .blocked,
                detail: "\(name(app)) 完整兼容窗口范围无法核验；未操作。", scope: []), 0)
        }

        let byID = Dictionary(uniqueKeysWithValues: full.compactMap { pair in pair.0.id.map { ($0, pair) } })
        let allIDs = Set(byID.keys)
        var chosenIDs = Set<UInt32>()
        var selectedSnapshots: [DesktopWindowSnapshot] = []

        for target in targets {
            if target.kind == .dock && target.id == "dock:\(app)" { continue }
            guard target.kind == .win, let id = target.windowID, let match = byID[id] else {
                return (DesktopMergePreview(status: .blocked,
                    detail: "选中的原窗口不属于已核验的原生合并范围；未操作。", scope: []), 0)
            }
            if chosenIDs.insert(id).inserted {
                selectedSnapshots.append(match.0)
            }
        }

        var prepareCount = 0
        for (_, ax) in full {
            let fs = isFullScreenElement(ax.element)
            if fs {
                guard settable(ax.element, "AXFullScreen") else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "\(name(app)) 全屏窗口不支持退出全屏；未操作。", scope: []), 0)
                }
            }
            if ax.minimized {
                guard settable(ax.element, kAXMinimizedAttribute) else {
                    return (DesktopMergePreview(status: .blocked,
                        detail: "\(name(app)) 最小化窗口不支持展开；未操作。", scope: []), 0)
                }
            }
            if fs || ax.minimized { prepareCount += 1 }
        }
        guard prepareCount > 0 else { return (mergePreview(targets), 0) }

        if chosenIDs == allIDs {
            return (DesktopMergePreview(
                status: .ready,
                detail: "已明确选中 \(name(app)) 全部 \(full.count) 个兼容窗口：须先退出全屏/展开其中 \(prepareCount) 个窗口，随后重新核验原生菜单与真实标签内容后再合并。",
                scope: selectedSnapshots
            ), prepareCount)
        }
        let other = full.filter { $0.0.id.map { !chosenIDs.contains($0) } == true }.sorted { $0.0.id! < $1.0.id! }
        let expanded = selectedSnapshots + other.map { $0.0 }
        return (DesktopMergePreview(
            status: .expand,
            detail: "系统只能合并 \(name(app)) 的全部 \(expanded.count) 个兼容窗口（其中 \(prepareCount) 个须先退出全屏/展开）；请明确确认完整范围，确认前不会操作任何未选窗口。",
            scope: expanded
        ), prepareCount)
    }

    /// Selection-stage preview that never touches any window. Falls back directly to
    /// `mergePreview(_:)` when no selected window is full-screen or minimized.
    func selectionMergePreview(_ targets: [DesktopTarget]) -> (preview: DesktopMergePreview, prepareCount: Int) {
        var hasSelectedPrep = false
        for target in targets {
            guard let snap = snapshot(for: target) else { continue }
            if snap.minimized || isFullScreen(snap) {
                hasSelectedPrep = true
                break
            }
        }
        guard hasSelectedPrep else {
            return (mergePreview(targets), 0)
        }
        guard trusted else {
            return (DesktopMergePreview(status: .blocked, detail: "需要辅助功能权限；未操作。", scope: []), 0)
        }
        guard !targets.isEmpty, let app = targets.first?.app,
              targets.allSatisfy({ $0.app == app }), allows(app) else {
            return (DesktopMergePreview(status: .blocked,
                detail: "仅支持已验证的同一应用原生窗口合并；不同应用或不在允许范围内。", scope: []), 0)
        }
        if app == "com.google.Chrome" {
            return chromeSelectionMergePreview(targets)
        }
        if app == "com.apple.Safari" {
            return safariSelectionMergePreview(targets)
        }
        if adapter(for: app, merging: true) != nil {
            return nativeAppSelectionMergePreview(targets, app: app)
        }
        return (DesktopMergePreview(status: .blocked,
            detail: "仅支持已验证的同一应用原生窗口合并；不同应用或未支持的浏览器请使用同调/超量。", scope: []), 0)
    }
}
