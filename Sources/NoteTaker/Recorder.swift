import AVFoundation
import CoreAudio

/// Records the microphone and all system audio (the call) into separate files.
/// Each source writes parts named `<source>-<ms from start>.m4a`. A device change starts a new part,
/// so switching to AirPods mid-call loses no audio, and so does every 5 minutes: an .m4a is only
/// readable once closed, so a crash loses at most the part being written.
final class Recorder {
    private let dir: URL
    private let startedAt: Date
    private let engine = AVAudioEngine()
    private let ioQueue = DispatchQueue(label: "notetaker.system-audio")
    private var micFile: Part?
    private var sysFile: Part?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var engineObserver: NSObjectProtocol?
    private var outputListener: AudioObjectPropertyListenerBlock?

    /// Part offsets count from `start`, the meeting start, so they line up with the Meet speaker timeline.
    init(dir: URL, start: Date) {
        self.dir = dir
        startedAt = start
    }

    func start() throws {
        try startMic()
        try startSystem()
        engineObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in try? self?.restartMic() }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { try? self?.restartSystem() }
        }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        outputListener = listener
    }

    func stop() {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        if let outputListener {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, outputListener)
        }
        stopMic()
        stopSystem()
    }

    // MARK: Microphone

    private func startMic() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw RecorderError.noMicrophone }
        let file = try Part("mic", format: format, recorder: self)
        micFile = file
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in file.write(buffer) }
        try engine.start()
    }

    private func stopMic() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        micFile = nil
    }

    private func restartMic() throws {
        guard micFile != nil else { return }
        stopMic()
        try startMic()
    }

    // MARK: System audio (Core Audio process tap, macOS 14.4+)

    private func startSystem() throws {
        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tap.uuid = UUID()
        tap.muteBehavior = .unmuted
        tap.isPrivate = true
        try check(AudioHardwareCreateProcessTap(tap, &tapID), "create the system audio tap")

        let outputUID = try Self.defaultOutputUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NoteTaker system audio",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tap.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), "create the capture device")

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = Self.address(kAudioTapPropertyFormat)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd), "read the system audio format")
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw RecorderError.coreAudio("read the system audio format", 0) }

        let file = try Part("sys", format: format, recorder: self)
        sysFile = file
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else { return }
            file.write(buffer)
        }, "start the system audio capture")
        try check(AudioDeviceStart(aggregateID, procID), "start the system audio capture")
    }

    private func stopSystem() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        ioQueue.sync {}
        procID = nil
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
        sysFile = nil
    }

    private func restartSystem() throws {
        guard sysFile != nil else { return }
        stopSystem()
        try startSystem()
    }

    // MARK: Helpers

    /// One source's current file; replaced every 5 minutes. Only touched from that source's audio thread.
    private final class Part {
        private let source: String
        private let format: AVAudioFormat
        private unowned let recorder: Recorder
        private var file: AVAudioFile
        private var opened = Date()

        init(_ source: String, format: AVAudioFormat, recorder: Recorder) throws {
            self.source = source
            self.format = format
            self.recorder = recorder
            file = try recorder.newPart(source, format: format)
        }

        func write(_ buffer: AVAudioPCMBuffer) {
            if Date().timeIntervalSince(opened) > 300, let next = try? recorder.newPart(source, format: format) {
                file = next
                opened = Date()
            }
            try? file.write(from: buffer)
        }
    }

    fileprivate func newPart(_ source: String, format: AVAudioFormat) throws -> AVAudioFile {
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: 96_000,
        ]
        return try AVAudioFile(
            forWriting: dir.appendingPathComponent("\(source)-\(ms).m4a"),
            settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved
        )
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device), "find the output device")
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address = Self.address(kAudioDevicePropertyDeviceUID)
        try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid), "find the output device")
        guard let uid else { throw RecorderError.coreAudio("find the output device", 0) }
        return uid.takeRetainedValue() as String
    }
}

enum RecorderError: LocalizedError {
    case noMicrophone
    case coreAudio(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "No microphone is available, or NoteTaker has no microphone permission."
        case let .coreAudio(step, status): "Could not \(step) (Core Audio error \(status)). Check System Audio Recording permission in System Settings."
        }
    }
}

private func check(_ status: OSStatus, _ step: String) throws {
    if status != noErr { throw RecorderError.coreAudio(step, status) }
}
