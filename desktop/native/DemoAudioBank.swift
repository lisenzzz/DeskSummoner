import AVFoundation
import Foundation

/// Recording-demo SFX and Japanese voice output.
/// Uses only bundled summon-studio tracks and the original clip plan.
/// Manual summon playback stays on the frozen WebAudio engines.
final class DemoAudioBank {
    static let mixRate = 48_000.0
    static let startDelay = 0.03
    static let allowedScenes = ["fusion", "synchro", "xyz", "ritual", "link", "normal", "tribute", "revive"]
    static let allowedVersions = ["full", "quick", "reduced"]

    struct Clip {
        var role: String
        var at: Double
        var from: Double
        var to: Double
        var gain: Double
        var fadeIn: Double
        var fadeOut: Double
    }

    struct Track {
        var samples: [Float]
        var rate: Double
        var duration: Double { Double(samples.count) / rate }
    }

    struct Rendered {
        var sfx: [Float]
        var voice: [Float]
        var mixed: [Float]
        var sampleRate: Double
        var clips: [Clip]
        var peaks: [String: Double]
        var duration: Double
    }

    private let resourceRoot: URL
    private var tracks: [String: Track] = [:]
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configObserver: NSObjectProtocol?
    private var playGeneration = 0
    private(set) var warmed = false
    private(set) var lastError: String?
    private(set) var lastDiagnostics: [String: Any] = [:]
    private var muted = false
    private var playing = false
    private var outputPeak: Float = 0

    init(resourceRoot: URL) {
        self.resourceRoot = resourceRoot
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        stopEngine()
    }

    func warmup() throws {
        if warmed { return }
        tracks["fusion.sfx"] = try loadTrack(file: "summon-studio/audio-data.js", key: "sfx")
        tracks["fusion.voice"] = try loadTrack(file: "summon-studio/audio-data.js", key: "voice")
        for scene in Self.allowedScenes where scene != "fusion" {
            tracks["\(scene).sfx"] = try loadTrack(file: "summon-studio/audio/\(scene).js", key: "sfx")
            tracks["\(scene).voice"] = try loadTrack(file: "summon-studio/audio/\(scene).js", key: "voice")
        }
        warmed = true
        lastError = nil
    }

    func bundledPlan(scene: String, version: String) throws -> (dur: Double, clips: [Clip]) {
        guard Self.allowedScenes.contains(scene), Self.allowedVersions.contains(version) else {
            throw Failure("演示音频场景或版本无效")
        }
        if scene == "fusion" {
            return try parseFusion(version: version)
        }
        return try parseScene(scene: scene, version: version)
    }

    func render(scene: String, version: String, clips: [Clip]? = nil, from: Double = 0) throws -> Rendered {
        try warmup()
        let plan = try bundledPlan(scene: scene, version: version)
        let useClips = try validated(clips ?? plan.clips, scene: scene)
        guard let sfxTrack = tracks["\(scene).sfx"], let voiceTrack = tracks["\(scene).voice"] else {
            throw Failure("演示音轨未预热")
        }
        let duration = max(plan.dur, useClips.map { $0.at + max(0, $0.to - $0.from) }.max() ?? plan.dur)
        let frames = max(1, Int((duration * Self.mixRate).rounded(.up)))
        var sfx = [Float](repeating: 0, count: frames)
        var voice = [Float](repeating: 0, count: frames)
        for clip in useClips {
            if clip.role == "voice" {
                mix(clip: clip, track: voiceTrack, from: from, into: &voice)
            } else {
                mix(clip: clip, track: sfxTrack, from: from, into: &sfx)
            }
        }
        var mixed = [Float](repeating: 0, count: frames)
        for i in 0..<frames { mixed[i] = sfx[i] + voice[i] }
        return Rendered(
            sfx: sfx, voice: voice, mixed: mixed, sampleRate: Self.mixRate, clips: useClips,
            peaks: ["sfx": peak(sfx), "voice": peak(voice), "mixed": peak(mixed)],
            duration: duration
        )
    }

    func setMuted(_ value: Bool) {
        muted = value
        if value { stopPlayback(keepEngine: true) }
    }

    @discardableResult
    func play(scene: String, version: String, clips: [Clip]?, muted playMuted: Bool) -> [String: Any] {
        muted = playMuted
        do {
            let rendered = try render(scene: scene, version: version, clips: clips)
            var report = makeDiagnostics(scene: scene, version: version, rendered: rendered, started: false)
            if muted {
                stopPlayback(keepEngine: true)
                lastDiagnostics = report
                return report
            }
            try startEngineIfNeeded()
            guard let player, let engine, engine.isRunning else {
                throw Failure(lastError ?? "演示音频引擎未能启动")
            }
            playGeneration += 1
            let generation = playGeneration
            player.stop()
            outputPeak = 0
            let format = AVAudioFormat(standardFormatWithSampleRate: Self.mixRate, channels: 1)!
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rendered.mixed.count)) else {
                throw Failure("演示音频缓冲无法创建")
            }
            buffer.frameLength = AVAudioFrameCount(rendered.mixed.count)
            rendered.mixed.withUnsafeBufferPointer { src in
                buffer.floatChannelData![0].update(from: src.baseAddress!, count: rendered.mixed.count)
            }
            let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: Self.startDelay))
            player.scheduleBuffer(buffer, at: when, options: []) { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.playGeneration == generation else { return }
                    self.playing = false
                }
            }
            player.play()
            playing = true
            report = makeDiagnostics(scene: scene, version: version, rendered: rendered, started: true)
            lastDiagnostics = report
            lastError = nil
            return report
        } catch {
            lastError = error.localizedDescription
            stopPlayback(keepEngine: false)
            let failed: [String: Any] = [
                "scene": scene, "version": version, "backend": "avaudioengine",
                "web_audio_muted": true, "muted": muted, "started": false,
                "error": error.localizedDescription, "acoustic_loopback_verified": false
            ]
            lastDiagnostics = failed
            return failed
        }
    }

    func stop() {
        playGeneration += 1
        stopPlayback(keepEngine: false)
        playing = false
    }

    func recoverAfterIdleOrDeviceChange() {
        stopPlayback(keepEngine: false)
        do { try startEngineIfNeeded() } catch { lastError = error.localizedDescription }
    }

    func diagnosticsSnapshot() -> [String: Any] {
        var snap = lastDiagnostics
        snap["warmed"] = warmed
        snap["playing"] = playing
        snap["engine_running"] = engine?.isRunning ?? false
        snap["output_peak"] = Double(outputPeak)
        snap["error"] = lastError as Any? ?? NSNull()
        snap["muted"] = muted
        return snap
    }

    private func makeDiagnostics(scene: String, version: String, rendered: Rendered, started: Bool) -> [String: Any] {
        [
            "scene": scene,
            "version": version,
            "backend": "avaudioengine",
            "web_audio_muted": true,
            "muted": muted,
            "started": started,
            "state": started ? "running" : (muted ? "muted" : "scheduled"),
            "sample_rate": rendered.sampleRate,
            "duration": rendered.duration,
            "peaks": rendered.peaks,
            "clip_count": rendered.clips.count,
            "sfx_clips": rendered.clips.filter { $0.role == "sfx" }.count,
            "voice_clips": rendered.clips.filter { $0.role == "voice" }.count,
            "scheduled_clips": rendered.clips.map {
                ["role": $0.role, "scene_at": $0.at, "source_from": $0.from, "source_to": $0.to, "gain": $0.gain]
            },
            "start_delay": Self.startDelay,
            "acoustic_loopback_verified": false,
            "error": NSNull()
        ]
    }

    private func startEngineIfNeeded() throws {
        if engine == nil || player == nil { try buildEngine() }
        guard let engine else { throw Failure("演示音频引擎缺失") }
        if !engine.isRunning {
            try engine.start()
        }
        if configObserver == nil {
            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.recoverAfterIdleOrDeviceChange() }
            }
        }
    }

    private func buildEngine() throws {
        stopEngine()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.mixRate, channels: 1)!
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let channel = buffer.floatChannelData?[0] else { return }
            var peak: Float = 0
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channel[i])) }
            DispatchQueue.main.async { self?.outputPeak = max(self?.outputPeak ?? 0, peak) }
        }
        self.engine = engine
        self.player = player
    }

    private func stopPlayback(keepEngine: Bool) {
        player?.stop()
        playing = false
        if !keepEngine { stopEngine() }
    }

    private func stopEngine() {
        if let engine {
            engine.mainMixerNode.removeTap(onBus: 0)
            engine.stop()
        }
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        player = nil
        engine = nil
    }

    private func validated(_ clips: [Clip], scene: String) throws -> [Clip] {
        guard clips.count <= 8 else { throw Failure("演示音频片段过多") }
        return try clips.map { clip in
            guard clip.role == "sfx" || clip.role == "voice" else { throw Failure("演示音频角色无效") }
            guard clip.at.isFinite, clip.from.isFinite, clip.to.isFinite, clip.gain.isFinite,
                  clip.fadeIn.isFinite, clip.fadeOut.isFinite else { throw Failure("演示音频参数无效") }
            guard clip.to > clip.from, clip.from >= 0, clip.at >= 0, clip.gain >= 0, clip.gain <= 1.5 else {
                throw Failure("演示音频剪辑超出范围")
            }
            guard let track = tracks["\(scene).\(clip.role)"], clip.to <= track.duration + 0.05 else {
                throw Failure("演示音频剪辑超出原轨长度")
            }
            return clip
        }
    }

    private func mix(clip: Clip, track: Track, from: Double, into bus: inout [Float]) {
        var startAt = clip.at
        var offset = clip.from
        if from > clip.at {
            offset += from - clip.at
            startAt = from
        }
        if offset >= clip.to { return }
        let len = clip.to - offset
        let fadeIn = max(clip.fadeIn, 0.005)
        let holdStart = max(len - clip.fadeOut, 0.01)
        let startFrame = Int((startAt * Self.mixRate).rounded())
        let frameCount = Int((len * Self.mixRate).rounded())
        for i in 0..<frameCount {
            let dest = startFrame + i
            if dest < 0 || dest >= bus.count { continue }
            let t = Double(i) / Self.mixRate
            let env: Double
            if t < fadeIn { env = clip.gain * (t / fadeIn) }
            else if t < holdStart { env = clip.gain }
            else if len > holdStart { env = clip.gain * max(0, 1 - (t - holdStart) / (len - holdStart)) }
            else { env = 0 }
            let srcTime = offset + t
            bus[dest] += Float(sample(track, at: srcTime) * env)
        }
    }

    private func sample(_ track: Track, at time: Double) -> Double {
        let pos = time * track.rate
        let i = Int(pos)
        if i < 0 || i >= track.samples.count { return 0 }
        let frac = pos - Double(i)
        let a = Double(track.samples[i])
        let b = i + 1 < track.samples.count ? Double(track.samples[i + 1]) : a
        return a + (b - a) * frac
    }

    private func peak(_ samples: [Float]) -> Double {
        Double(samples.reduce(0) { max($0, abs($1)) })
    }

    private func loadTrack(file: String, key: String) throws -> Track {
        let url = resourceRoot.appendingPathComponent(file)
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let b64 = extractBase64(text, key: key), let data = Data(base64Encoded: b64) else {
            throw Failure("包内音轨无法读取")
        }
        return try decodeWAV(data)
    }

    private func extractBase64(_ text: String, key: String) -> String? {
        let needle = "\(key):\""
        guard let start = text.range(of: needle) else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private func decodeWAV(_ data: Data) throws -> Track {
        guard data.count > 44, data[0..<4] == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else {
            throw Failure("包内音轨不是 WAV")
        }
        var offset = 12
        var channels = 0, rate = 0, bits = 0, format = 0
        var pcm = Data()
        while offset + 8 <= data.count {
            let cid = String(data: data[offset..<offset + 4], encoding: .ascii) ?? ""
            let size = Int(data[offset + 4]) | Int(data[offset + 5]) << 8 | Int(data[offset + 6]) << 16 | Int(data[offset + 7]) << 24
            let start = offset + 8
            let end = min(data.count, start + size)
            if cid == "fmt ", size >= 16 {
                format = Int(data[start]) | Int(data[start + 1]) << 8
                channels = Int(data[start + 2]) | Int(data[start + 3]) << 8
                rate = Int(data[start + 4]) | Int(data[start + 5]) << 8 | Int(data[start + 6]) << 16 | Int(data[start + 7]) << 24
                bits = Int(data[start + 14]) | Int(data[start + 15]) << 8
            } else if cid == "data" {
                pcm = data[start..<end]
            }
            offset = start + size + (size & 1)
        }
        guard format == 1, channels == 1, bits == 16, rate > 0, pcm.count >= 2 else {
            throw Failure("包内音轨格式不受支持")
        }
        let count = pcm.count / 2
        var samples = [Float](repeating: 0, count: count)
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<count { samples[i] = Float(src[i]) / 32768 }
        }
        return Track(samples: samples, rate: Double(rate))
    }

    private func parseFusion(version: String) throws -> (Double, [Clip]) {
        let text = try String(contentsOf: resourceRoot.appendingPathComponent("summon-studio/gx-fusion.js"), encoding: .utf8)
        guard let block = versionBlock(text, version: version) else { throw Failure("融合音频计划缺失") }
        let dur = firstNumber(block, key: "dur") ?? 0
        var clips: [Clip] = []
        if let voice = objectClip(block, key: "voice") {
            clips.append(Clip(role: "voice", at: voice.at, from: voice.from, to: voice.to, gain: 1, fadeIn: 0.015, fadeOut: 0.04))
        }
        for item in arrayClips(block, key: "sfx") {
            clips.append(Clip(role: "sfx", at: item.at, from: item.from, to: item.to, gain: 0.85, fadeIn: item.fadeIn ?? 0.01, fadeOut: item.fadeOut ?? 0.04))
        }
        return (dur, clips)
    }

    private func parseScene(scene: String, version: String) throws -> (Double, [Clip]) {
        let text = try String(contentsOf: resourceRoot.appendingPathComponent("summon-studio/scenes/\(scene).js"), encoding: .utf8)
        guard let versions = text.range(of: "versions:") else { throw Failure("场景音频计划缺失") }
        let tail = String(text[versions.lowerBound...])
        guard let block = versionBlock(tail, version: version) else { throw Failure("场景音频版本缺失") }
        let dur = firstNumber(block, key: "dur") ?? firstNumber(text, key: "dur") ?? 0
        var clips: [Clip] = []
        for item in arrayClips(block, key: "voice") {
            clips.append(Clip(role: "voice", at: item.at, from: item.from, to: item.to, gain: item.gain ?? 1, fadeIn: item.fadeIn ?? 0.012, fadeOut: item.fadeOut ?? 0.04))
        }
        for item in arrayClips(block, key: "sfx") {
            clips.append(Clip(role: "sfx", at: item.at, from: item.from, to: item.to, gain: item.gain ?? 0.85, fadeIn: item.fadeIn ?? 0.012, fadeOut: item.fadeOut ?? 0.04))
        }
        return (dur, clips)
    }

    private struct RawClip {
        var at: Double
        var from: Double
        var to: Double
        var gain: Double?
        var fadeIn: Double?
        var fadeOut: Double?
    }

    private func versionBlock(_ text: String, version: String) -> String? {
        guard let start = text.range(of: "\(version):") else { return nil }
        let rest = text[start.upperBound...]
        var depth = 0
        var started = false
        var end = rest.startIndex
        for idx in rest.indices {
            let ch = rest[idx]
            if ch == "{" { depth += 1; started = true }
            if ch == "}" {
                depth -= 1
                if started && depth == 0 { end = rest.index(after: idx); break }
            }
        }
        return started ? String(rest[..<end]) : nil
    }

    private func firstNumber(_ text: String, key: String) -> Double? {
        let pattern = "\\b\(key):\\s*([0-9.]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Double(text[range])
    }

    private func objectClip(_ text: String, key: String) -> RawClip? {
        guard let start = text.range(of: "\(key):") else { return nil }
        let rest = String(text[start.upperBound...].prefix(180))
        guard rest.contains("{"), let at = firstNumber(rest, key: "at"),
              let from = firstNumber(rest, key: "from"), let to = firstNumber(rest, key: "to") else { return nil }
        return RawClip(at: at, from: from, to: to, gain: firstNumber(rest, key: "gain"), fadeIn: firstNumber(rest, key: "fadeIn"), fadeOut: firstNumber(rest, key: "fadeOut"))
    }

    private func arrayClips(_ text: String, key: String) -> [RawClip] {
        guard let start = text.range(of: "\(key):") else { return [] }
        let rest = text[start.upperBound...]
        guard let open = rest.firstIndex(of: "["), let close = rest[open...].firstIndex(of: "]") else { return [] }
        let body = String(rest[open...close])
        var clips: [RawClip] = []
        var search = body.startIndex
        while let objStart = body[search...].firstIndex(of: "{"), let objEnd = body[objStart...].firstIndex(of: "}") {
            let obj = String(body[objStart...objEnd])
            if let at = firstNumber(obj, key: "at"), let from = firstNumber(obj, key: "from"), let to = firstNumber(obj, key: "to") {
                clips.append(RawClip(at: at, from: from, to: to, gain: firstNumber(obj, key: "gain"), fadeIn: firstNumber(obj, key: "fadeIn"), fadeOut: firstNumber(obj, key: "fadeOut")))
            }
            search = body.index(after: objEnd)
        }
        return clips
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

extension DemoAudioBank.Clip {
    static func from(_ raw: [String: Any]) -> DemoAudioBank.Clip? {
        func num(_ key: String) -> Double? {
            if let value = raw[key] as? Double { return value }
            if let value = raw[key] as? NSNumber { return value.doubleValue }
            return nil
        }
        guard let role = raw["role"] as? String, let at = num("at"), let from = num("from"), let to = num("to") else { return nil }
        return DemoAudioBank.Clip(
            role: role, at: at, from: from, to: to,
            gain: num("gain") ?? (role == "voice" ? 1 : 0.85),
            fadeIn: num("fadeIn") ?? 0.012,
            fadeOut: num("fadeOut") ?? 0.04
        )
    }
}
