import AppKit
import ScreenCaptureKit

/// Short-lived, opt-in snapshots of the visible cards of one application.
/// There is no desktop stream, disk cache, or prompt during ordinary selection.
@MainActor
final class WindowPreviews {
    struct Request: Equatable {
        let session: Int
        let type: SummonType
        let app: String
        let number: Int
    }

    private(set) var request: Request?
    private var listed: [String: DesktopWindowSnapshot] = [:]
    private var otherSpaceIDs: Set<String> = []
    private var requested: Set<String> = []
    private var queue: [DesktopWindowSnapshot] = []
    private var job: Task<Void, Never>?
    private var generation = 0

    static var access: String {
        guard #available(macOS 14, *) else { return "unsupported" }
        return CGPreflightScreenCaptureAccess() ? "enabled" : "off"
    }

    func reset() {
        generation &+= 1
        job?.cancel()
        job = nil
        queue.removeAll()
        listed.removeAll()
        otherSpaceIDs.removeAll()
        requested.removeAll()
        request = nil
    }

    func open(_ request: Request, windows: [DesktopWindowSnapshot], pending: Set<String>) {
        reset()
        self.request = request
        self.otherSpaceIDs = pending
        for w in windows where w.app == request.app && w.id != nil {
            listed[w.target.id] = w
        }
    }

    func enqueue(_ ids: [String], for token: Request, controller: DesktopWindowController,
                 send: @escaping (String, String) -> Void) {
        guard #available(macOS 14, *), request == token, !ids.isEmpty, ids.count <= 8,
              Self.access == "enabled" else { return }
        for id in ids {
            if let window = listed[id], requested.insert(id).inserted { queue.append(window) }
        }
        guard job == nil, !queue.isEmpty else { return }
        let epoch = generation
        job = Task { @MainActor [weak self] in
            guard let self, self.generation == epoch else { return }
            defer { if self.generation == epoch { self.job = nil } }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                else { return }
            while self.generation == epoch, !Task.isCancelled, !self.queue.isEmpty {
                let original = self.queue.removeFirst()
                @MainActor func valid() -> Bool {
                    if self.otherSpaceIDs.contains(original.target.id) { return controller.matchesOtherSpace(original) }
                    return controller.current(original)?.title == original.title
                }
                guard let id = original.id, let owner = NSRunningApplication(processIdentifier: original.pid),
                      !owner.isTerminated, controller.incarnation(owner) == original.launchDate,
                      let target = content.windows.first(where: {
                          $0.windowID == id && $0.owningApplication?.processID == original.pid
                      }), valid(), original.app == token.app else { continue }
                let size = target.frame.size
                guard size.width > 0, size.height > 0 else { continue }
                let scale = min(360 / size.width, 220 / size.height, 1)
                let config = SCStreamConfiguration()
                config.width = max(2, Int(size.width * scale))
                config.height = max(2, Int(size.height * scale))
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                config.scalesToFit = true
                let filter = SCContentFilter(desktopIndependentWindow: target)
                guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                      self.generation == epoch, !Task.isCancelled, !owner.isTerminated,
                      valid(),
                      let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg,
                          properties: [.compressionFactor: 0.78]), jpeg.count <= 160_000 else { continue }
                send(original.target.id, "data:image/jpeg;base64," + jpeg.base64EncodedString())
            }
        }
    }
}
