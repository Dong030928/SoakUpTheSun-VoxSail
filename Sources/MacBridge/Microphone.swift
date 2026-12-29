import AVFoundation
import Accelerate
import Combine
import CoreAudio
import CryptoKit
import SailCore

private enum MicrophoneProcessingError: Error { case voiceProcessingUnavailable }

/// Persist only an opaque local identifier. Core Audio object numbers can be recycled
/// across reconnects and names need not be unique.
public struct Microphone: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let isDefault: Bool
    let device: AudioDeviceID

    init(uid: String, name: String, device: AudioDeviceID, isDefault: Bool) {
        id = Data(SHA256.hash(data: Data(("VoxSail.microphone." + uid).utf8))).base64EncodedString()
        self.name = name
        self.isDefault = isDefault
        self.device = device
    }

    public static func available() -> [Self] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let primary = number(system, kAudioHardwarePropertyDefaultInputDevice)
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
            size > 0 && size < 1_000_000, Int(size).isMultiple(of: MemoryLayout<AudioDeviceID>.size)
        else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let result = devices.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, bytes.baseAddress!)
        }
        guard result == noErr else { return [] }
        let inputs: [Self] = devices.compactMap { device in
            guard device != kAudioObjectUnknown, number(device, kAudioDevicePropertyDeviceIsAlive) == 1,
                hasInput(device), let uid = string(device, kAudioDevicePropertyDeviceUID), !uid.isEmpty,
                let name = string(device, kAudioObjectPropertyName), !name.isEmpty
            else { return nil }
            return Self(uid: uid, name: name, device: device, isDefault: primary == device)
        }
        let grouped = Dictionary(grouping: inputs, by: \.id)
        return inputs.filter { grouped[$0.id]?.count == 1 }.sorted {
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func title(in devices: [Self]) -> String {
        let twins = devices.filter { $0.name == name }
        let number = twins.count > 1 ? " · \((twins.firstIndex(of: self) ?? 0) + 1)" : ""
        return name + number + (isDefault ? "（默认）" : "")
    }

    static func resolve(_ id: String?, in devices: [Self]) throws -> AudioDeviceID? {
        guard let id else { return nil }
        let choices = devices.filter { $0.id == id }
        guard choices.count == 1, let selected = choices.first, selected.device != kAudioObjectUnknown else {
            throw SailError("所选麦克风不可用。请接回设备或在「语音与快捷键」重新选择。")
        }
        return selected.device
    }

    static func selection(_ id: String?) throws -> AudioDeviceID? {
        guard id != nil else { return nil }
        return try resolve(id, in: available())
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func hasInput(_ device: AudioObjectID) -> Bool {
        var prop = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &prop, 0, nil, &size) == noErr
            && size >= MemoryLayout<AudioStreamID>.size
    }
    private static func number(_ device: AudioObjectID, _ key: AudioObjectPropertySelector) -> UInt32? {
        var prop = address(key)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &prop, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    private static func string(_ device: AudioObjectID, _ key: AudioObjectPropertySelector) -> String? {
        var prop = address(key)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &prop, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// Route only this engine's input. Never write system-wide default device or volume properties.
@MainActor struct MicrophoneRoute {
    let engine: AVAudioEngine
    private let selected: AudioDeviceID?
    private let id: String?

    init(_ id: String?, voiceProcessing: Bool = false) throws {
        guard VoiceInput.micStatus == .authorized else { throw SailError("请先允许麦克风权限。") }
        self.id = id
        selected = try Microphone.selection(id)
        engine = AVAudioEngine()
        if let selected {
            let audio = engine.inputNode.auAudioUnit
            do { try audio.setDeviceID(selected) } catch { throw SailError("无法使用所选麦克风。请在「语音与快捷键」检查设备。") }
            guard audio.deviceID == selected else { throw SailError("麦克风切换未生效，已取消录音。") }
        }
        // Enable VoiceProcessingIO before AVAudioEngine negotiates client formats.
        // Never switch away from an explicitly selected device to do this.
        if voiceProcessing {
            guard selected == nil else { throw MicrophoneProcessingError.voiceProcessingUnavailable }
            do { try engine.inputNode.setVoiceProcessingEnabled(true) }
            catch { throw MicrophoneProcessingError.voiceProcessingUnavailable }
        }
        let hardware = engine.inputNode.inputFormat(forBus: 0)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, format.sampleRate > 0, hardware.channelCount > 0, format.channelCount > 0 else {
            throw SailError("没有可用的麦克风。请在「语音与快捷键」选择输入设备。")
        }
    }

    func start(voiceProcessing: Bool = false) throws {
        // start() performs preparation and reports audio-unit failures as errors.
        if !voiceProcessing { engine.prepare() }
        do {
            try engine.start()
            if let selected {
                guard engine.inputNode.auAudioUnit.deviceID == selected, try Microphone.selection(id) == selected else {
                    throw SailError("所选麦克风已变化，已停止录音。")
                }
            }
        } catch {
            engine.stop()
            if voiceProcessing && selected == nil && VoiceInput.micStatus == .authorized {
                throw MicrophoneProcessingError.voiceProcessingUnavailable
            }
            throw (error as? SailError) ?? SailError("无法启动麦克风。请核对权限和输入设备。")
        }
    }
}

/// Captured samples never leave the input callback. Only a scalar measurement crosses to the UI.
struct LevelReading: Equatable, Sendable {
    let rms: Double
    let peak: Double

    init?(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0, buffer.format.channelCount > 0 else {
            return nil
        }
        var maximum: Float = 0
        var loudest: Float = 0
        for index in 0..<Int(buffer.format.channelCount) {
            let channel = buffer.format.isInterleaved ? channels[0].advanced(by: index) : channels[index]
            let count = vDSP_Length(buffer.frameLength)
            let stride = vDSP_Stride(buffer.stride)
            var rms: Float = 0
            var peak: Float = 0
            vDSP_rmsqv(channel, stride, &rms, count)
            vDSP_maxmgv(channel, stride, &peak, count)
            guard rms.isFinite && peak.isFinite else { return nil }
            loudest = max(rms, loudest)
            maximum = max(peak, maximum)
        }
        self.rms = Double(min(1, loudest))
        self.peak = Double(min(1, maximum))
    }
    var decibels: Double { 20 * log10(max(0.00001, rms)) }
}

struct LevelSummary: Sendable {
    var peak: Double = 0
    var loudest: Double = -100
    var count = 0
    mutating func ingest(_ sample: LevelReading) {
        count += 1
        peak = max(sample.peak, peak)
        loudest = max(sample.decibels, loudest)
    }
    var report: String {
        if count == 0 { return "没有收到音频。请检查设备连接和麦克风权限。" }
        if peak >= 0.99 { return "输入接近满幅，可能失真。请离麦克风远一些再试。" }
        if loudest < -55 { return "几乎没有声音。请检查是否静音，或换一个输入设备。" }
        if loudest < -40 { return "声音较轻。请靠近麦克风，或提高输入音量。" }
        return "已收到声音。最高电平约 \(Int(loudest.rounded())) dBFS。"
    }
}

/// A separate, five-second local level test. It has no connection to transcription,
/// command handling or the WebRTC session.
@MainActor public final class MicrophoneCheck: ObservableObject {
    @Published public private(set) var active = false
    @Published public private(set) var seconds = 0
    @Published public private(set) var level: Double = 0
    @Published public private(set) var report = ""
    private var token = UUID()
    private var engine: AVAudioEngine?
    private var observation: NSObjectProtocol?
    private var timer: Task<Void, Never>?
    private var summary = LevelSummary()
    public init() {}

    public func start(_ id: String?) {
        cancel()
        guard VoiceInput.micStatus == .authorized else {
            report = "请先在「系统权限」中允许麦克风。"
            return
        }
        let run = token
        do {
            let route = try MicrophoneRoute(id)
            let input = route.engine.inputNode
            engine = route.engine
            input.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
                guard let sample = LevelReading(buffer) else { return }
                Task { @MainActor [weak self] in
                    guard let self, token == run, active else { return }
                    summary.ingest(sample)
                    level = max(0, min(1, (sample.decibels + 65) / 65))
                }
            }
            try route.start()
            active = true
            seconds = 5
            observation = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: route.engine, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.token == run else { return }
                    self.cancel()
                    self.report = "录音设备已变化，请重新试音。"
                }
            }
            timer = Task { [weak self] in
                let clock = ContinuousClock()
                let start = clock.now
                for elapsed in 1...5 {
                    do { try await clock.sleep(until: start.advanced(by: .seconds(elapsed))) } catch { return }
                    guard let self, token == run else { return }
                    seconds = 5 - elapsed
                    if elapsed == 5 {
                        let result = summary.report
                        cancel()
                        report = result
                    }
                }
            }
        } catch {
            cancel()
            report = error.localizedDescription
        }
    }
    public func cancel() {
        token = UUID()
        timer?.cancel()
        timer = nil
        if let observation { NotificationCenter.default.removeObserver(observation) }
        observation = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        active = false
        seconds = 0
        report = ""
        level = 0
        summary = LevelSummary()
    }
}
