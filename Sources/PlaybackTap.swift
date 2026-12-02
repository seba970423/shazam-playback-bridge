import CoreAudio
import CoreFoundation
import Darwin
import Foundation

final class PlaybackTap {
    private var tapID: AudioObjectID
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?

    @available(macOS 14.2, *)
    init(output: Device) throws {
        var pid = getpid()
        var processID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        try check(AudioObjectGetPropertyData(system, &property, UInt32(MemoryLayout<pid_t>.size),
                                             &pid, &size, &processID), "Find the bridge’s audio process")
        guard processID != kAudioObjectUnknown else {
            throw BridgeError(message: "Core Audio could not identify the bridge’s audio process.")
        }

        let description = CATapDescription(excludingProcesses: [processID], deviceUID: output.uid, stream: 0)
        description.name = "Shazam Playback Bridge"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var created = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &created), "Create the system audio tap")
        tapID = created
    }

    deinit { stop() }

    @available(macOS 14.2, *)
    func sampleRate() throws -> Float64 {
        try format().mSampleRate
    }

    @available(macOS 14.2, *)
    private func format() throws -> AudioStreamBasicDescription {
        try scalar(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
    }

    @available(macOS 14.2, *)
    func start(loopback: Device, aggregateUID: String) throws {
        let tapFormat = try format()
        guard isFloatPCM(tapFormat), (1...2).contains(tapFormat.mChannelsPerFrame) else {
            throw BridgeError(message: "Select a mono or stereo listening output to route to Shazam.")
        }
        let tapUID = try audioString(tapID, kAudioTapPropertyUID)
        let loopbackInput = try channelCounts(loopback.id, scope: kAudioDevicePropertyScopeInput)
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Shazam Playback Bridge",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: loopback.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: loopback.uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID,
                                              kAudioSubTapDriftCompensationKey: true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
                  "Connect the audio tap to BlackHole")
        try waitFor("The audio tap and BlackHole did not become ready together.") {
            let alive = try? scalar(aggregateID, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))
            let channels = try? channelCounts(aggregateID, scope: kAudioDevicePropertyScopeInput)
            return alive == 1 && channels?.reduce(0, +) == loopbackInput.reduce(0, +) + tapFormat.mChannelsPerFrame
        }

        let inputs = try channelCounts(aggregateID, scope: kAudioDevicePropertyScopeInput)
        let outputs = try channelCounts(aggregateID, scope: kAudioDevicePropertyScopeOutput)
        let outputStreams = try objectIDs(aggregateID, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        // The aggregate lists subdevice inputs first and appends the tap stream.
        // Only copy the tap buffers. Copying BlackHole's own input would feed it back into itself.
        guard inputs.starts(with: loopbackInput), outputs == [2],
              let outputStream = outputStreams.first, outputStreams.count == 1,
              try isFloatPCM(scalar(outputStream, kAudioStreamPropertyVirtualFormat,
                                    initial: AudioStreamBasicDescription())),
              let frames = PlaybackFrames(inputs: inputs, firstTapBuffer: loopbackInput.count) else {
            throw BridgeError(message: "Core Audio reported an unexpected layout for BlackHole 2ch and the audio tap.")
        }
        try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil) { _, input, _, output, _ in
            frames.copy(input, to: output)
        }, "Install the audio forwarding callback")
        guard let ioProc else {
            throw BridgeError(message: "Core Audio did not create an audio forwarding callback.")
        }
        let status = AudioDeviceStart(aggregateID, ioProc)
        guard status == noErr else {
            throw BridgeError(message: "Could not start the system audio tap (Core Audio \(status)). Check the bridge’s permission in System Settings → Privacy & Security → Screen & System Audio Recording.")
        }
    }

    func stop() {
        if let ioProc {
            AudioDeviceStop(aggregateID, ioProc)
            AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            self.ioProc = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if #available(macOS 14.2, *), tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }
}

private func channelCounts(_ device: AudioObjectID, scope: AudioObjectPropertyScope) throws -> [UInt32] {
    var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size), "Read audio stream layout size")
    guard size >= MemoryLayout<AudioBufferList>.size else { return [] }
    let data = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { data.deallocate() }
    try check(AudioObjectGetPropertyData(device, &property, 0, nil, &size, data), "Read audio stream layout")
    return UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to: AudioBufferList.self)).map(\.mNumberChannels)
}

private func isFloatPCM(_ format: AudioStreamBasicDescription) -> Bool {
    format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32 &&
        format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
}

struct PlaybackFrames: Sendable {
    private enum Layout: Sendable { case stereo, mono, separateChannels }
    private let layout: Layout
    private let inputCount: Int
    private let firstTapBuffer: Int

    init?(inputs: [UInt32], firstTapBuffer: Int) {
        switch Array(inputs.dropFirst(firstTapBuffer)) {
        case [2]: layout = .stereo
        case [1]: layout = .mono
        case [1, 1]: layout = .separateChannels
        default: return nil
        }
        inputCount = inputs.count
        self.firstTapBuffer = firstTapBuffer
    }

    // Called on the Core Audio I/O thread. No allocation, locks, or device queries.
    func copy(_ input: UnsafePointer<AudioBufferList>, to output: UnsafeMutablePointer<AudioBufferList>) {
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        guard outputs.count == 1, outputs[0].mNumberChannels == 2, let destination = outputs[0].mData else { return }
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard inputs.count == inputCount else { return }

        let first = inputs[firstTapBuffer]
        guard let firstData = first.mData else { return }
        let outputBytes = Int(outputs[0].mDataByteSize)
        let sampleBytes = MemoryLayout<Float32>.stride
        if layout == .stereo {
            guard first.mNumberChannels == 2 else { return }
            let frameBytes = 2 * sampleBytes
            let bytes = min(Int(first.mDataByteSize), outputBytes) / frameBytes * frameBytes
            memcpy(destination, firstData, bytes)
            return
        }

        guard first.mNumberChannels == 1 else { return }
        let right = layout == .mono ? first : inputs[firstTapBuffer + 1]
        guard right.mNumberChannels == 1, let rightData = right.mData else { return }
        let frames = min(Int(first.mDataByteSize), Int(right.mDataByteSize), outputBytes / 2) / sampleBytes
        let interleaved = destination.assumingMemoryBound(to: Float32.self)
        let leftSamples = firstData.assumingMemoryBound(to: Float32.self)
        let rightSamples = rightData.assumingMemoryBound(to: Float32.self)
        for frame in 0..<frames {
            interleaved[2 * frame] = leftSamples[frame]
            interleaved[2 * frame + 1] = rightSamples[frame]
        }
    }
}
