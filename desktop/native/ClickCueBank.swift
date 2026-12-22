import AVFoundation
import AudioToolbox
import Foundation

/// Bundled short UI cues. No recording or network dependency.
/// The host and Settings UI both use this bank on the main thread.
final class ClickCueBank {
    private static let maxBytes = 2 * 1024 * 1024
    private static let minDuration = 0.05
    private static let maxDuration = 2.0
    private static let poolSize = 4
    private static let sampleRate = 48_000

    private enum CueError: LocalizedError {
        case unsupportedFormat, invalidFile, tooLarge, invalidDuration, cannotDecode, cannotPrepare, cannotStore

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: return "只支持 WAV、MP3 或 M4A 音频文件，扩展名和实际格式必须一致。"
            case .invalidFile: return "请选择有效的本地音频文件。"
            case .tooLarge: return "音频文件不能超过 2 MB。"
            case .invalidDuration: return "音效时长必须为 0.05–2 秒。"
            case .cannotDecode: return "无法解码这段音频；请换用其他文件。"
            case .cannotPrepare: return "音效无法准备播放；原音效不变。"
            case .cannotStore: return "无法保存音效；原音效不变。"
            }
        }
    }

    private struct FileFormat {
        let name: String
        let type: AudioFileTypeID
        let hint: String
        static func forExtension(_ ext: String) -> FileFormat? {
            switch ext.lowercased() {
            case "wav": return FileFormat(name: "WAV", type: kAudioFileWAVEType, hint: AVFileType.wav.rawValue)
            case "mp3": return FileFormat(name: "MP3", type: kAudioFileMP3Type, hint: AVFileType.mp3.rawValue)
            case "m4a": return FileFormat(name: "M4A", type: kAudioFileM4AType, hint: AVFileType.m4a.rawValue)
            default: return nil
            }
        }
    }

    private final class Pool {
        let players: [AVAudioPlayer]
        let source: String
        var next = 0

        init(data: Data, hint: String, source: String) throws {
            self.source = source
            var prepared: [AVAudioPlayer] = []
            for _ in 0..<ClickCueBank.poolSize {
                let player = try AVAudioPlayer(data: data, fileTypeHint: hint)
                player.volume = source == "custom" ? 0.58 : 0.82
                // Device availability is transient (e.g. headless tests or a Bluetooth switch).
                // Keep valid decoders and retry playback rather than rejecting a known-good file.
                _ = player.prepareToPlay()
                prepared.append(player)
            }
            self.players = prepared
        }

        func play() -> Bool {
            // Prefer an idle voice. If a burst fills the pool, recycle the oldest voice instead of queuing audio.
            let offset = (0..<players.count).first { !players[(next + $0) % players.count].isPlaying } ?? 0
            let index = (next + offset) % players.count
            let player = players[index]
            if player.isPlaying { player.stop() }
            player.currentTime = 0
            next = (index + 1) % players.count
            return player.play()
        }

        func stop() {
            for player in players {
                player.stop()
                player.currentTime = 0
                _ = player.prepareToPlay()
            }
            next = 0
        }
    }

    private let settings: SettingsStore
    private let managedDirectory: URL
    private var defaults: [ClickSoundKind: Pool] = [:]
    private var customs: [ClickSoundKind: Pool] = [:]
    private var counts: [ClickSoundKind: Int] = [:]
    private var previewCounts: [ClickSoundKind: Int] = [:]
    private var lastKind: ClickSoundKind?
    private var lastSource: String?

    init(settings: SettingsStore, managedDirectory: URL? = nil) {
        self.settings = settings
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.managedDirectory = managedDirectory ?? applicationSupport.appendingPathComponent("SummonPing/ClickSounds", isDirectory: true)
        for kind in ClickSoundKind.allCases {
            defaults[kind] = try? Pool(data: Self.defaultAudio(for: kind), hint: AVFileType.wav.rawValue, source: "default")
        }
        for slot in ClickSoundSlot.allCases {
            if let metadata = settings.customSound(for: slot),
               let url = managedURL(metadata), let format = FileFormat.forExtension(url.pathExtension),
               let bytes = try? Self.readBounded(url),
               (try? Self.validateAudio(url: url, format: format)) != nil,
               let pool = try? Pool(data: bytes, hint: format.hint, source: "custom") {
                customs[kind(for: slot)] = pool
            }
        }
    }

    private func kind(for slot: ClickSoundSlot) -> ClickSoundKind {
        switch slot { case .select: return .select; case .cancel: return .cancel }
    }

    private func activePool(_ kind: ClickSoundKind) -> Pool? { customs[kind] ?? defaults[kind] }

    @discardableResult func play(_ kind: ClickSoundKind) -> Bool {
        guard !settings.muted, settings.clickSoundEnabled else { return false }
        return trigger(kind, preview: false)
    }

    /// Audition is an explicit action, so the click preference does not prevent it; global mute always wins.
    @discardableResult func preview(_ slot: ClickSoundSlot) -> Bool {
        guard !settings.muted else { return false }
        return trigger(kind(for: slot), preview: true)
    }

    private func trigger(_ kind: ClickSoundKind, preview: Bool) -> Bool {
        guard let pool = activePool(kind), pool.play() else { return false }
        if preview { previewCounts[kind, default: 0] += 1 }
        else { counts[kind, default: 0] += 1 }
        lastKind = kind
        lastSource = pool.source
        return true
    }

    private func managedURL(_ metadata: CustomSoundMetadata) -> URL? {
        // Only this bank's private generated filenames, never an original file path or arbitrary directory entry.
        let relative = metadata.managedFileName
        let basename = (relative as NSString).deletingPathExtension
        guard !relative.contains("/"), !relative.contains("\\"), !relative.contains(".."),
              let range = basename.range(of: "^(select|cancel)-[0-9A-Fa-f-]{36}$", options: .regularExpression),
              range == basename.startIndex..<basename.endIndex,
              FileFormat.forExtension((relative as NSString).pathExtension) != nil else { return nil }
        return managedDirectory.appendingPathComponent(relative, isDirectory: false)
    }

    private static func readBounded(_ url: URL) throws -> Data {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw CueError.invalidFile }
        guard size <= maxBytes else { throw CueError.tooLarge }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            while data.count <= maxBytes {
                let chunk = try handle.read(upToCount: maxBytes + 1 - data.count) ?? Data()
                if chunk.isEmpty { break }
                data.append(chunk)
                if data.count > maxBytes { throw CueError.tooLarge }
            }
            guard !data.isEmpty else { throw CueError.invalidFile }
            return data
        } catch let error as CueError { throw error }
          catch { throw CueError.invalidFile }
    }

    private static func validateAudio(url: URL, format: FileFormat) throws -> Double {
        // Ask Core Audio to identify the actual container; neither MIME nor filename alone is enough.
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let audioFile = file else { throw CueError.cannotDecode }
        defer { AudioFileClose(audioFile) }
        var actual: AudioFileTypeID = 0
        var size = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(audioFile, kAudioFilePropertyFileFormat, &size, &actual) == noErr,
              actual == format.type else { throw CueError.unsupportedFormat }

        let reader: AVAudioFile
        do { reader = try AVAudioFile(forReading: url) }
        catch { throw CueError.cannotDecode }
        let rate = reader.processingFormat.sampleRate
        let channels = reader.processingFormat.channelCount
        guard rate.isFinite, rate >= 8_000, rate <= 384_000, (1...8).contains(channels), reader.length > 0 else { throw CueError.cannotDecode }
        let duration = Double(reader.length) / rate
        guard duration.isFinite, duration >= minDuration, duration <= maxDuration else { throw CueError.invalidDuration }
        // Decode all samples into a bounded reusable buffer. A valid header alone isn't sufficient.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 4096) else { throw CueError.cannotDecode }
        var total: AVAudioFramePosition = 0
        do {
            while total < reader.length {
                let frames = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), reader.length - total))
                try reader.read(into: buffer, frameCount: frames)
                guard buffer.frameLength > 0 else { throw CueError.cannotDecode }
                total += AVAudioFramePosition(buffer.frameLength)
                guard Double(total) / rate <= maxDuration else { throw CueError.invalidDuration }
            }
        } catch let error as CueError { throw error }
          catch { throw CueError.cannotDecode }
        guard total == reader.length else { throw CueError.cannotDecode }
        return duration
    }

    func importSound(_ url: URL, for slot: ClickSoundSlot) throws {
        guard let format = FileFormat.forExtension(url.pathExtension) else { throw CueError.unsupportedFormat }
        let authorized = url.startAccessingSecurityScopedResource()
        defer { if authorized { url.stopAccessingSecurityScopedResource() } }
        let data = try Self.readBounded(url)
        let name = "\(slot.rawValue)-\(UUID().uuidString).\(url.pathExtension.lowercased())"
        let stored = managedDirectory.appendingPathComponent(name, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: managedDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard !FileManager.default.fileExists(atPath: stored.path) else { throw CueError.cannotStore }
            try data.write(to: stored, options: .atomic)
        } catch { throw CueError.cannotStore }
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: stored) } }
        let length = try Self.validateAudio(url: stored, format: format)
        let pool: Pool
        do { pool = try Pool(data: data, hint: format.hint, source: "custom") }
        catch { throw CueError.cannotPrepare }
        let metadata = CustomSoundMetadata(managedFileName: name, format: format.name, durationMs: Int((length * 1_000).rounded()))
        let old = settings.customSound(for: slot).flatMap(managedURL)
        let kind = kind(for: slot)
        activePool(kind)?.stop()
        settings.setCustomSound(metadata, for: slot)
        customs[kind] = pool
        committed = true
        if let old = old, old != stored { try? FileManager.default.removeItem(at: old) }
    }

    func resetSound(for slot: ClickSoundSlot) throws {
        let kind = kind(for: slot)
        guard defaults[kind] != nil else { throw CueError.cannotPrepare }
        let old = settings.customSound(for: slot).flatMap(managedURL)
        activePool(kind)?.stop()
        settings.setCustomSound(nil, for: slot)
        customs.removeValue(forKey: kind)
        if let old = old { try? FileManager.default.removeItem(at: old) }
    }

    func status(for slot: ClickSoundSlot) -> String {
        if customs[kind(for: slot)] != nil, let metadata = settings.customSound(for: slot) { return metadata.shortStatus }
        if settings.customSound(for: slot) != nil { return "自定义音效不可用 · 已使用默认" }
        return "默认点选音效"
    }

    func diagnostics() -> [String: Any] {
        var kinds: [String: Any] = [:]
        var sources: [String: String] = [:]
        var playCounts: [String: Int] = [:]
        for kind in ClickSoundKind.allCases {
            let source = activePool(kind)?.source ?? "unavailable"
            let count = counts[kind, default: 0]
            kinds[kind.rawValue] = ["source": source, "playCount": count, "previewCount": previewCounts[kind, default: 0]]
            sources[kind.rawValue] = source
            playCounts[kind.rawValue] = count
        }
        return ["kinds": kinds, "sources": sources, "playCounts": playCounts,
                "successfulPlayCount": playCounts.values.reduce(0, +),
                "successfulPreviewCount": previewCounts.values.reduce(0, +),
                "lastKind": lastKind?.rawValue ?? "", "lastSource": lastSource ?? "",
                "muted": settings.muted, "enabled": settings.clickSoundEnabled]
    }

    func stopAll() {
        for pool in Array(defaults.values) + Array(customs.values) { pool.stop() }
    }

    // Deterministic mono PCM. Fast tactile strike + damped, slightly inharmonic resonators + band-shaped
    // noise + tiny secondary gesture. Positive action climbs into a glassy ping; cancellation settles
    // into a distinctly lower, soft spring release. No looping or melodic phrase.
    private struct Resonator {
        let start: Double, hz: Double, bend: Double, decay: Double, weight: Double
    }

    private static func defaultAudio(for kind: ClickSoundKind) -> Data {
        let duration: Double
        let peak: Double
        let strike: Double
        let resonators: [Resonator]
        switch kind {
        case .select:
            duration = 0.132; peak = 0.22; strike = 0.20
            resonators = [Resonator(start: 0, hz: 995, bend: 70, decay: 0.033, weight: 0.82),
                          Resonator(start: 0, hz: 2070, bend: 80, decay: 0.020, weight: 0.34),
                          Resonator(start: 0.007, hz: 1470, bend: 260, decay: 0.041, weight: 0.63),
                          Resonator(start: 0.014, hz: 3260, bend: 90, decay: 0.017, weight: 0.24),
                          Resonator(start: 0.033, hz: 1820, bend: 35, decay: 0.025, weight: 0.21)]
        case .cancel:
            duration = 0.105; peak = 0.17; strike = 0.27
            resonators = [Resonator(start: 0, hz: 1240, bend: -380, decay: 0.018, weight: 0.44),
                          Resonator(start: 0.005, hz: 810, bend: -260, decay: 0.026, weight: 0.82),
                          Resonator(start: 0.009, hz: 1910, bend: -290, decay: 0.012, weight: 0.23),
                          Resonator(start: 0.020, hz: 490, bend: -65, decay: 0.029, weight: 0.53)]
        case .mode:
            duration = 0.125; peak = 0.15; strike = 0.11
            resonators = [Resonator(start: 0, hz: 760, bend: 30, decay: 0.017, weight: 0.62),
                          Resonator(start: 0, hz: 1660, bend: -40, decay: 0.011, weight: 0.22),
                          Resonator(start: 0.038, hz: 1280, bend: 80, decay: 0.025, weight: 0.64),
                          Resonator(start: 0.042, hz: 2510, bend: 30, decay: 0.014, weight: 0.20)]
        case .merge:
            duration = 0.089; peak = 0.14; strike = 0.23
            resonators = [Resonator(start: 0, hz: 1700, bend: -140, decay: 0.016, weight: 0.52),
                          Resonator(start: 0.008, hz: 1080, bend: 190, decay: 0.025, weight: 0.76),
                          Resonator(start: 0.008, hz: 2780, bend: -55, decay: 0.010, weight: 0.26)]
        }
        let n = Int(duration * Double(sampleRate))
        var samples = [Double](repeating: 0, count: n)
        var seed: UInt32 = 0xa351c97d
        var fast = 0.0, slow = 0.0
        for i in 0..<n {
            let t = Double(i) / Double(sampleRate)
            var sample = 0.0
            for r in resonators where t >= r.start {
                let u = t - r.start
                let attack = min(1, u / 0.0016)
                let phase = 2 * Double.pi * (r.hz * u + r.bend * (u - 0.016 * (1 - exp(-u / 0.016))))
                sample += sin(phase) * attack * exp(-u / r.decay) * r.weight
            }
            seed = 1664525 &* seed &+ 1013904223
            let noise = Double(seed) / Double(UInt32.max) * 2 - 1
            fast += (noise - fast) * 0.57; slow += (noise - slow) * 0.10
            sample += (fast - slow) * strike * min(1, t / 0.0006) * exp(-t / 0.0034)
            // A short cosine taper yields a true zero ending even while resonators still settle.
            let tail = min(1, max(0, (duration - t) / 0.016))
            samples[i] = sample * (0.5 - 0.5 * cos(Double.pi * tail))
        }
        let highest = max(samples.map { abs($0) }.max() ?? 0, 0.001)
        let gain = peak / highest * Double(Int16.max)
        var wav = Data()
        func appendASCII(_ value: String) { wav.append(contentsOf: value.utf8) }
        func appendInteger<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
        }
        let pcmBytes = UInt32(n * 2)
        appendASCII("RIFF"); appendInteger(UInt32(36) + pcmBytes); appendASCII("WAVEfmt ")
        appendInteger(UInt32(16)); appendInteger(UInt16(1)); appendInteger(UInt16(1))
        appendInteger(UInt32(sampleRate)); appendInteger(UInt32(sampleRate * 2)); appendInteger(UInt16(2)); appendInteger(UInt16(16))
        appendASCII("data"); appendInteger(pcmBytes)
        for sample in samples { appendInteger(Int16((sample * gain).rounded())) }
        return wav
    }

    static func selfTest() -> [String: Any] {
        var checks: [String: Bool] = [:]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("summonping-audio-\(UUID().uuidString)", isDirectory: true)
        let suite = "SummonPing.AudioChecks.\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(at: directory) }
        guard let isolated = UserDefaults(suiteName: suite) else { return ["passed": false, "checks": checks] }
        defer { isolated.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: isolated)
        let managed = directory.appendingPathComponent("managed", isDirectory: true)
        let bank = ClickCueBank(settings: settings, managedDirectory: managed)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = ClickSoundKind.allCases.map { defaultAudio(for: $0) }
            checks["allDefaultPoolsAvailable"] = bank.defaults.count == ClickSoundKind.allCases.count
                && bank.defaults.values.allSatisfy { $0.players.count == poolSize }
            checks["distinctDefaultCues"] = Set(data).count == data.count
            for (index, kind) in ClickSoundKind.allCases.enumerated() {
                let url = directory.appendingPathComponent("\(kind.rawValue).wav")
                try data[index].write(to: url)
                let duration = try validateAudio(url: url, format: FileFormat.forExtension("wav")!)
                checks["decode_\(kind.rawValue)"] = duration >= minDuration && duration <= 0.15
            }
            let original = directory.appendingPathComponent("select.wav")
            try bank.importSound(original, for: .select)
            let previous = settings.customSound(for: .select)
            checks["importManagedCopy"] = previous.flatMap(bank.managedURL).flatMap { try? Data(contentsOf: $0) } == data[0]
                && previous?.managedFileName != original.lastPathComponent && bank.customs[.select]?.source == "custom"
            checks["slotIsolation"] = bank.customs[.cancel] == nil
            let loaded = ClickCueBank(settings: settings, managedDirectory: managed)
            checks["reloadManagedCopy"] = loaded.customs[.select]?.source == "custom"
            let invalid = directory.appendingPathComponent("bad.wav")
            try Data([1, 2, 3, 4]).write(to: invalid)
            do { try bank.importSound(invalid, for: .select); checks["rejectInvalid"] = false }
            catch { checks["rejectInvalid"] = settings.customSound(for: .select) == previous }
            let wrongFormat = directory.appendingPathComponent("wrong.mp3")
            try data[0].write(to: wrongFormat)
            do { try bank.importSound(wrongFormat, for: .select); checks["rejectMislabeled"] = false }
            catch { checks["rejectMislabeled"] = settings.customSound(for: .select) == previous }
            let unsupported = directory.appendingPathComponent("wrong.aiff")
            try data[0].write(to: unsupported)
            do { try bank.importSound(unsupported, for: .select); checks["rejectUnsupported"] = false }
            catch { checks["rejectUnsupported"] = settings.customSound(for: .select) == previous }
            let oversized = directory.appendingPathComponent("big.wav")
            try Data(repeating: 0x0, count: maxBytes + 1).write(to: oversized)
            do { try bank.importSound(oversized, for: .select); checks["rejectOversized"] = false }
            catch { checks["rejectOversized"] = settings.customSound(for: .select) == previous }
            settings.muted = true
            checks["muteStopsPlayAndPreview"] = !bank.play(.select) && !bank.preview(.select)
            settings.muted = false; settings.clickSoundEnabled = false
            checks["disabledStopsPlay"] = !bank.play(.select)
            try bank.importSound(directory.appendingPathComponent("cancel.wav"), for: .select)
            checks["replaceManagedCopy"] = settings.customSound(for: .select) != previous && previous.flatMap(bank.managedURL).map { !FileManager.default.fileExists(atPath: $0.path) } == true
            try bank.resetSound(for: .select)
            checks["resetDefault"] = settings.customSound(for: .select) == nil && bank.activePool(.select)?.source == "default"
            checks["noObsoleteCopies"] = (try? FileManager.default.contentsOfDirectory(atPath: managed.path).isEmpty) == true
            bank.stopAll()
        } catch { checks["completed"] = false }
        return ["passed": !checks.isEmpty && checks.values.allSatisfy { $0 }, "checks": checks]
    }
}
