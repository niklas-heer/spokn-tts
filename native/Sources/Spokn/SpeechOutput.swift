import AVFoundation
import os

/// Where generated speech becomes sound. Positions count samples of speech, not
/// of output, so they stay valid at every reading speed.
protocol SpeechOutput: AnyObject {
    /// Samples appended since the last flush.
    var appended: Int { get }
    /// Samples the listener has heard since the last flush.
    var heard: Double { get }
    /// Samples that left the buffer, including those still on their way to the speaker.
    var consumed: Int { get }
    var rate: Float { get set }
    var onInterruption: (() -> Void)? { get set }
    func open(sampleRate: Double) throws
    func append(_ samples: ArraySlice<Float>)
    func play() throws
    func pause()
    /// Drops everything that was appended, without a click.
    func flush()
    func close()
}

/// A single-producer ring buffer the audio thread reads. The lock is held only
/// for index updates and one short copy; the audio thread never allocates.
nonisolated final class SpeechRing: @unchecked Sendable {
    struct Reading { var consumed = 0; var before = 0; var hostTime: UInt64 = 0; var playing = false; var starved = false }
    private struct State {
        var read = 0, write = 0
        var before = 0
        var hostTime: UInt64 = 0
        var playing = false, starved = true
        var gain: Float = 0
        var tailLength = 0, tailRead = 0
    }
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let storage: UnsafeMutablePointer<Float>
    private let tail: UnsafeMutablePointer<Float>
    let capacity: Int
    /// Length of every fade: long enough to hide a cut, too short to hear as one.
    private let fade = 192
    init(capacity: Int) {
        self.capacity = capacity
        storage = .allocate(capacity: capacity); storage.initialize(repeating: 0, count: capacity)
        tail = .allocate(capacity: fade); tail.initialize(repeating: 0, count: fade)
    }
    deinit { storage.deallocate(); tail.deallocate() }
    var reading: Reading {
        lock.withLockUnchecked { Reading(consumed: $0.read, before: $0.before, hostTime: $0.hostTime, playing: $0.playing, starved: $0.starved) }
    }
    var space: Int { lock.withLockUnchecked { capacity - ($0.write - $0.read) } }
    func write(_ samples: ArraySlice<Float>) {
        let start = lock.withLockUnchecked { $0.write }
        // The reader never passes `write`, so these slots are ours until it moves.
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            let first = min(source.count, capacity - start % capacity)
            (storage + start % capacity).update(from: base, count: first)
            if first < source.count { storage.update(from: base + first, count: source.count - first) }
        }
        lock.withLockUnchecked { $0.write = start + samples.count }
    }
    func setPlaying(_ playing: Bool) {
        lock.withLockUnchecked { state in
            guard state.playing != playing else { return }
            if !playing { keepTail(&state) }
            state.playing = playing; state.gain = 0
            state.before = state.read; state.hostTime = 0
        }
    }
    func flush() {
        lock.withLockUnchecked { state in
            if state.playing { keepTail(&state) }
            state.read = 0; state.write = 0; state.before = 0; state.gain = 0; state.starved = true
        }
    }
    /// Copies the next few samples so a pause or jump fades out instead of clicking.
    private func keepTail(_ state: inout State) {
        let count = min(fade, state.write - state.read)
        for index in 0..<count {
            tail[index] = storage[(state.read + index) % capacity] * state.gain * (1 - Float(index) / Float(fade))
        }
        state.tailLength = count; state.tailRead = 0
    }
    func render(_ output: UnsafeMutablePointer<Float>, count: Int, hostTime: UInt64) -> Bool {
        lock.withLockUnchecked { state in
            var filled = 0
            if state.playing {
                filled = min(count, state.write - state.read)
                // Empty blocks after the last sample must not move the clock's anchor,
                // or the final words would never count as heard.
                if filled > 0 { state.before = state.read; state.hostTime = hostTime }
                for index in 0..<filled {
                    if state.gain < 1 { state.gain = min(1, state.gain + 1 / Float(fade)) }
                    output[index] = storage[(state.read + index) % capacity] * state.gain
                }
                state.read += filled
                state.starved = filled < count
                if state.starved { state.gain = 0 }
            }
            for index in filled..<max(filled, count) { output[index] = 0 }
            let fading = min(count, state.tailLength - state.tailRead)
            for index in 0..<max(0, fading) { output[index] += tail[state.tailRead + index] }
            state.tailRead += max(0, fading)
            return filled > 0 || fading > 0
        }
    }
}

/// Speech through AVAudioEngine: ring buffer, pitch-preserving speed, output device.
final class EngineOutput: SpeechOutput {
    private var engine = AVAudioEngine()
    private var pitch = AVAudioUnitTimePitch()
    private var ring = SpeechRing(capacity: 24_000 * 8)
    private var sampleRate = 24_000.0
    private var configured = false
    private var observer: NSObjectProtocol?
    private var wantsPlayback = false
    private var clock = SmoothClock()
    private var idle: Task<Void, Never>?
    private(set) var appended = 0
    var onInterruption: (() -> Void)?
    /// Silent output for tests that run on somebody's desk.
    let muted: Bool
    nonisolated static let isSilenced = ProcessInfo.processInfo.environment["SPOKN_SILENT"] != nil
    init(muted: Bool = EngineOutput.isSilenced) { self.muted = muted }
    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var consumed: Int { ring.reading.consumed }
    var rate: Float = 1 { didSet { applyRate() } }
    var heard: Double {
        let reading = ring.reading
        guard configured else { return 0 }
        let delay = (engine.outputNode.presentationLatency + pitch.auAudioUnit.latency) * sampleRate * Double(rate)
        guard reading.playing, reading.hostTime > 0 else { return clock.hold(Double(reading.consumed) - delay) }
        let elapsed = AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: reading.hostTime)
        let measured = Double(reading.before) + elapsed * sampleRate * Double(rate) - delay
        return clock.advance(to: min(measured, Double(reading.consumed)), speed: sampleRate * Double(rate), limit: Double(reading.consumed))
    }
    func open(sampleRate: Double) throws {
        if configured, self.sampleRate == sampleRate { return }
        close()
        self.sampleRate = sampleRate
        ring = SpeechRing(capacity: Int(sampleRate) * 8)
        try configure()
    }
    private func configure() throws {
        engine = AVAudioEngine(); pitch = AVAudioUnitTimePitch()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            throw MacIntegration.CaptureError(message: "The audio format isn't supported.")
        }
        let source = Self.source(format: format, ring: ring)
        engine.attach(source); engine.attach(pitch)
        engine.connect(source, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = muted ? 0 : 1
        applyRate()
        engine.prepare()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        // Headphones plugged in, AirPods connected, display unplugged: the engine
        // stops itself and has to be built again for the new device.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
        configured = true
    }
    nonisolated private static func source(format: AVAudioFormat, ring: SpeechRing) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { silence, time, frames, buffers in
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            guard let output = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            silence.pointee = ObjCBool(!ring.render(output, count: Int(frames), hostTime: time.pointee.mHostTime))
            return noErr
        }
    }
    private func applyRate() {
        pitch.rate = rate
        // At normal speed the untouched voice sounds best.
        pitch.bypass = rate == 1
    }
    private func outputChanged() {
        configured = false
        do {
            try configure()
            if wantsPlayback { try engine.start() }
        } catch { wantsPlayback = false; onInterruption?() }
    }
    func append(_ samples: ArraySlice<Float>) { ring.write(samples); appended += samples.count }
    var space: Int { ring.space }
    func play() throws {
        idle?.cancel(); idle = nil
        wantsPlayback = true
        if !configured { try configure() }
        if !engine.isRunning { try engine.start() }
        ring.setPlaying(true)
    }
    func pause() {
        wantsPlayback = false
        ring.setPlaying(false)
        // Let the fade reach the speaker, then release the audio hardware.
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.wantsPlayback else { return }
            self.engine.pause()
        }
    }
    func flush() { ring.flush(); appended = 0; clock = SmoothClock() }
    func close() {
        idle?.cancel(); idle = nil
        flush(); ring.setPlaying(false)
        wantsPlayback = false
        engine.stop()
    }
}

/// The speed unit pulls speech in uneven blocks, so raw positions jump. This keeps
/// the reading position moving evenly and corrects drift gently.
struct SmoothClock {
    private var position: Double?
    private var updated: UInt64 = 0
    mutating func advance(to measured: Double, speed: Double, limit: Double, now: UInt64 = mach_absolute_time()) -> Double {
        let elapsed = AVAudioTime.seconds(forHostTime: now) - AVAudioTime.seconds(forHostTime: updated)
        updated = now
        guard let previous = position, elapsed < 0.5 else { position = max(0, measured); return position! }
        let predicted = previous + elapsed * speed
        let error = measured - predicted
        // A tenth of a second at normal speed is a real jump. Anything less is jitter.
        let corrected = abs(error) > max(speed, 1) * 0.15 ? measured : predicted + error * min(1, elapsed * 6)
        position = min(max(previous, corrected), max(previous, limit))
        return position!
    }
    mutating func hold(_ measured: Double) -> Double {
        updated = mach_absolute_time()
        position = max(position ?? 0, max(0, measured))
        return position!
    }
}
