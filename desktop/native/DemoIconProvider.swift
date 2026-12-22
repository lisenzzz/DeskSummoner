import AppKit

/// Supplies recording-demo icons from installed apps when available.
/// Bundled PNGs remain the fallback and are original project marks.
enum DemoIconProvider {
    private static let bundles: [String: [String]] = [
        "safari": ["com.apple.Safari"],
        "notes": ["com.apple.Notes"],
        "mail": ["com.apple.mail"],
        "calendar": ["com.apple.iCal"],
        "chat": ["com.apple.MobileSMS"],
        "preview": ["com.apple.Preview"],
        "folder": ["com.apple.finder"],
        "terminal": ["com.apple.Terminal"],
        "claude": ["com.anthropic.claudefordesktop"],
        "code": ["com.microsoft.VSCode", "com.apple.dt.Xcode"]
    ]

    static func dataURL(for app: String) -> String? {
        for identifier in bundles[app] ?? [] {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { continue }
            return pngDataURL(NSWorkspace.shared.icon(forFile: url.path))
        }
        return nil
    }

    private static func pngDataURL(_ image: NSImage) -> String? {
        let size = NSSize(width: 128, height: 128)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + data.base64EncodedString()
    }
}
