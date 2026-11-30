import CoreAudio

@main
struct PlaybackFramesTests {
    static func main() {
        verify("interleaved stereo", channels: [2, 2],
               inputs: [[9, 9], [0.25, -0.5, 0.75, -1]], expected: [0.25, -0.5, 0.75, -1])
        verify("separate channels", channels: [2, 1, 1],
               inputs: [[9, 9], [0.25, 0.75], [-0.5, -1]], expected: [0.25, -0.5, 0.75, -1])
        verify("mono tap", channels: [2, 1],
               inputs: [[9, 9], [0.25, 0.75]], expected: [0.25, 0.25, 0.75, 0.75])
        verify("short tap buffer", channels: [2, 2],
               inputs: [[9, 9], [0.25, -0.5]], expected: [0.25, -0.5, 0, 0])
        verify("silent tap with BlackHole input present", channels: [2, 2],
               inputs: [[9, 9], []], expected: [0, 0, 0, 0])
        precondition(PlaybackFrames(inputs: [2, 4], firstTapBuffer: 1) == nil)
    }

    private static func verify(_ name: String, channels: [UInt32], inputs: [[Float32]], expected: [Float32]) {
        var inputList = AudioBufferList.allocate(maximumBuffers: inputs.count)
        var outputList = AudioBufferList.allocate(maximumBuffers: 1)
        defer {
            inputList.unsafeMutablePointer.deallocate()
            outputList.unsafeMutablePointer.deallocate()
        }
        inputList.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(inputs.count)
        outputList.unsafeMutablePointer.pointee.mNumberBuffers = 1
        let samples = inputs.map { values -> UnsafeMutablePointer<Float32>? in
            guard !values.isEmpty else { return nil }
            let pointer = UnsafeMutablePointer<Float32>.allocate(capacity: values.count)
            values.withUnsafeBufferPointer { pointer.initialize(from: $0.baseAddress!, count: $0.count) }
            return pointer
        }
        defer { for pointer in samples { pointer?.deallocate() } }
        for index in inputs.indices {
            inputList[index] = AudioBuffer(mNumberChannels: channels[index],
                                           mDataByteSize: UInt32(inputs[index].count * MemoryLayout<Float32>.stride),
                                           mData: samples[index].map { UnsafeMutableRawPointer($0) })
        }
        let frames = PlaybackFrames(inputs: channels, firstTapBuffer: 1)!
        var actual = [Float32](repeating: 9, count: expected.count)
        actual.withUnsafeMutableBytes { bytes in
            outputList[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            frames.copy(inputList.unsafePointer, to: outputList.unsafeMutablePointer)
        }
        precondition(actual == expected, "\(name): expected \(expected), got \(actual)")
        print("Passed \(name)")
    }
}
