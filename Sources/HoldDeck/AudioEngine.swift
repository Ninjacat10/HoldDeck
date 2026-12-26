import AudioToolbox
import CoreAudio
import Foundation
import HoldDeckCore

/// Permission to hear what the Mac plays ("System Audio Recording"). macOS has no public way to
/// ask about it, so this goes through the private TCC framework.
enum AudioPermission {
    enum Status { case allowed, denied, notAsked }
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static var status: Status {
        // Without the check, just try: the engine notices if it hears nothing.
        guard let f = library.flatMap({ dlsym($0, "TCCAccessPreflight") }) else { return .allowed }
        switch unsafeBitCast(f, to: Preflight.self)(service, nil) {
        case 0: return .allowed
        case 1: return .denied
        default: return .notAsked
        }
    }

    static func ask(_ done: @escaping (Bool) -> Void) {
        guard let f = library.flatMap({ dlsym($0, "TCCAccessRequest") }) else { done(true); return }
        unsafeBitCast(f, to: Request.self)(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ start: T) -> T? {
        var a = address(selector), value = start, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) } == noErr ? value : nil
    }

    static func process(_ pid: pid_t) -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid, object = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != 0 ? object : nil
    }

    static func uid(_ device: AudioObjectID) -> String? {
        var a = address(kAudioDevicePropertyDeviceUID)
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

struct EngineError: Error, CustomStringConvertible {
    let description: String
    init(_ step: String, _ status: OSStatus = 0) { description = status == 0 ? step : "\(step) (\(status))" }
}

/// Routes everything other apps play through the deck: a tap takes their sound and mutes the
/// original, and a private device plays the result to the current output. When this stops, for any
/// reason including a crash, macOS plays the originals again.
final class AudioEngine {
    private(set) var dsp: DeckDSP?
    private var tap = AudioObjectID(0), device = AudioObjectID(0), io: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "HoldDeck.engine", qos: .userInteractive)
    private var starting = false
    private var outputListener: AudioObjectPropertyListenerBlock?
    /// Set to listen only to these processes. Used by the self-test.
    var only: [AudioObjectID]?
    var onStop: (() -> Void)?

    var isRunning: Bool { dsp != nil }

    init() {
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Headphones came or went: let go at once; the next touch starts on the new output.
            guard let self, self.isRunning else { return }
            self.stop()
            self.onStop?()
        }
        outputListener = changed
        var a = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(HAL.system, &a, .main, changed)
    }

    /// Setting up takes a moment, so it happens away from the main thread.
    func start(_ done: @escaping (Error?) -> Void) {
        guard !isRunning, !starting else { return }
        starting = true
        let only = only
        queue.async {
            let result = Result { try Self.build(only: only) }
            DispatchQueue.main.async {
                self.starting = false
                switch result {
                case .success(let made):
                    (self.dsp, self.tap, self.device, self.io) = made
                    done(nil)
                case .failure(let error): done(error)
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        Self.tearDown(tap, device, io)
        (dsp, tap, device, io) = (nil, 0, 0, nil)
    }

    private static func tearDown(_ tap: AudioObjectID, _ device: AudioObjectID, _ io: AudioDeviceIOProcID?) {
        if device != 0 {
            if let io { AudioDeviceStop(device, io); AudioDeviceDestroyIOProcID(device, io) }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }

    private static func build(only: [AudioObjectID]?) throws -> (DeckDSP, AudioObjectID, AudioObjectID, AudioDeviceIOProcID?) {
        guard let output = HAL.get(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)), output != 0,
              let uid = HAL.uid(output) else { throw EngineError("No sound output") }
        let description: CATapDescription
        if let only {
            description = CATapDescription(stereoMixdownOfProcesses: only)
        } else {
            // Leaving ourselves out is what prevents feedback, so do not go on without it.
            guard let me = HAL.process(getpid()) else { throw EngineError("Could not set up audio") }
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        }
        description.uuid = UUID()
        description.name = "HoldDeck"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tap = AudioObjectID(0), device = AudioObjectID(0), io: AudioDeviceIOProcID?
        do {
            var status = AudioHardwareCreateProcessTap(description, &tap)
            guard status == noErr, tap != 0 else { throw EngineError("Could not listen to the music", status) }
            let parts: [String: Any] = [
                kAudioAggregateDeviceNameKey: "HoldDeck",
                kAudioAggregateDeviceUIDKey: "HoldDeck-" + UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            ]
            status = AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device)
            guard status == noErr, device != 0 else { throw EngineError("Could not set up audio", status) }
            var rate = 0.0
            for _ in 0..<50 where rate <= 0 {
                rate = HAL.get(device, kAudioDevicePropertyNominalSampleRate, 0.0) ?? 0
                if rate <= 0 { usleep(10_000) }
            }
            guard rate > 0 else { throw EngineError("The sound output is not ready") }
            let dsp = DeckDSP(sampleRate: rate)
            status = AudioDeviceCreateIOProcIDWithBlock(&io, device, nil) { _, input, _, output, _ in
                render(dsp, input, output)
            }
            guard status == noErr, io != nil else { throw EngineError("Could not set up audio", status) }
            status = AudioDeviceStart(device, io)
            guard status == noErr else { throw EngineError("Could not start audio", status) }
            return (dsp, tap, device, io)
        } catch {
            tearDown(tap, device, io)
            throw error
        }
    }

    private static func render(_ dsp: DeckDSP, _ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        let outs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        guard outs.count > 0, let outData = outs[0].mData, outs[0].mNumberChannels > 0 else { return }
        let channels = Int(outs[0].mNumberChannels)
        let frames = Int(outs[0].mDataByteSize) / 4 / channels
        let outL = outData.assumingMemoryBound(to: Float.self)
        let outR = channels > 1 ? outL + 1 : outs.count > 1 ? outs[1].mData?.assumingMemoryBound(to: Float.self) ?? outL : outL

        // A headset's microphone would come first; the tap is always last.
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var inL: UnsafePointer<Float>?, inR: UnsafePointer<Float>?, stride = 1
        if let last = ins.last, let data = last.mData, last.mNumberChannels > 0,
           Int(last.mDataByteSize) / 4 / Int(last.mNumberChannels) >= frames {
            stride = Int(last.mNumberChannels)
            inL = UnsafePointer(data.assumingMemoryBound(to: Float.self))
            inR = stride > 1 ? inL! + 1 : inL
        }
        dsp.process(frames: frames, inL: inL, inR: inR, inStride: stride, outL: outL, outR: outR, outStride: channels)
    }
}
