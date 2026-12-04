import CoreAudio
import CoreFoundation
import Darwin
import Foundation

struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct RouteInUse: LocalizedError {
    var errorDescription: String? { "Another copy of the bridge is active. Stop that copy and retry." }
}

func check(_ status: OSStatus, _ operation: String) throws {
    if status != noErr {
        throw BridgeError(message: "\(operation) failed (Core Audio \(status)).")
    }
}

let system = AudioObjectID(kAudioObjectSystemObject)
let inputSelector = kAudioHardwarePropertyDefaultInputDevice
let outputSelector = kAudioHardwarePropertyDefaultOutputDevice
let rateSelector = kAudioDevicePropertyNominalSampleRate

func address(_ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
    -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                               mElement: kAudioObjectPropertyElementMain)
}

func scalar<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) throws -> T {
    var property = address(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) { bytes in
        AudioObjectGetPropertyData(object, &property, 0, nil, &size, bytes.baseAddress!)
    }
    try check(status, "Read audio property \(selector)")
    return value
}

func setScalar<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, to value: T) throws {
    var property = address(selector)
    var data = value
    let status = withUnsafeBytes(of: &data) { bytes in
        AudioObjectSetPropertyData(object, &property, 0, nil, UInt32(bytes.count), bytes.baseAddress!)
    }
    try check(status, "Set audio property \(selector)")
}

func objectIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
    var property = address(selector)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size), "Read audio object list size")
    let count = Int(size) / MemoryLayout<AudioObjectID>.stride
    guard count > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: count)
    let status = ids.withUnsafeMutableBytes { bytes in
        AudioObjectGetPropertyData(object, &property, 0, nil, &size, bytes.baseAddress!)
    }
    try check(status, "Read audio object list")
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
}

func audioString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    let value = try scalar(object, selector, initial: Optional<Unmanaged<CFString>>.none)
    guard let value else { throw BridgeError(message: "Core Audio returned a blank device property.") }
    return value.takeRetainedValue() as String
}

struct Device {
    let id: AudioObjectID
    let uid: String
    let name: String

    init(_ id: AudioObjectID) throws {
        self.id = id
        uid = try audioString(id, kAudioDevicePropertyDeviceUID)
        name = try audioString(id, kAudioObjectPropertyName)
    }
}

func devices() throws -> [Device] {
    try objectIDs(system, kAudioHardwarePropertyDevices).compactMap { try? Device($0) }
}

func defaultDevice(_ selector: AudioObjectPropertySelector) throws -> AudioObjectID {
    try scalar(system, selector, initial: AudioObjectID(0))
}

func hasStreams(_ device: Device, scope: AudioObjectPropertyScope) -> Bool {
    var property = address(kAudioDevicePropertyStreams, scope: scope)
    var bytes: UInt32 = 0
    return AudioObjectGetPropertyDataSize(device.id, &property, 0, nil, &bytes) == noErr && bytes > 0
}

func waitFor(_ message: String, _ condition: () throws -> Bool) throws {
    for _ in 0..<100 {
        if try condition() { return }
        Thread.sleep(forTimeInterval: 0.05)
    }
    throw BridgeError(message: message)
}

func selectDefault(_ device: Device, selector: AudioObjectPropertySelector) throws {
    try setScalar(system, selector, to: device.id)
    try waitFor("Core Audio did not select \(device.name).") {
        try defaultDevice(selector) == device.id
    }
}

private let routeDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Shazam Playback Bridge", isDirectory: true)
private let savedFile = routeDirectory.appendingPathComponent("previous-devices.json")

struct SavedRoute: Codable {
    let inputUID: String
    let outputUID: String
    let loopbackUID: String
    let aggregateUID: String
    let originalLoopbackRate: Float64
    let playbackRate: Float64
    let usesPrivateTap: Bool?
}

private func restoreRoute(_ saved: SavedRoute, createdID: AudioObjectID? = nil) throws {
    let available = try devices()
    // Versions 0.2.x can leave recovery state for a private audio tap.
    let aggregateID = saved.usesPrivateTap == true ? nil :
        available.first { $0.uid == saved.aggregateUID }?.id ?? createdID
    let loopback = available.first { $0.uid == saved.loopbackUID }
    var errors: [String] = []

    func attempt(_ operation: () throws -> Void) {
        do { try operation() } catch { errors.append(error.localizedDescription) }
    }

    func restoreDefault(_ selector: AudioObjectPropertySelector, from temporaryID: AudioObjectID?, to oldUID: String) throws {
        guard let temporaryID, try defaultDevice(selector) == temporaryID else {
            return
        }
        let scope = selector == inputSelector ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        let previous = available.first { $0.uid == oldUID && hasStreams($0, scope: scope) }
        let fallback = available.first {
            let transport = try? scalar($0.id, kAudioDevicePropertyTransportType, initial: UInt32(0))
            return transport == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, scope: scope)
        }
        guard let device = previous ?? fallback else {
            throw BridgeError(message: "Reconnect your previous audio device or select one in System Settings, then retry Restore Audio.")
        }
        try selectDefault(device, selector: selector)
    }

    attempt { try restoreDefault(outputSelector, from: aggregateID, to: saved.outputUID) }
    if saved.inputUID != saved.loopbackUID {
        attempt { try restoreDefault(inputSelector, from: loopback?.id, to: saved.inputUID) }
    }

    var aggregateRemoved = aggregateID == nil
    if let aggregateID {
        attempt {
            guard try defaultDevice(outputSelector) != aggregateID else { return }
            try check(AudioHardwareDestroyAggregateDevice(aggregateID), "Remove the temporary output")
            try waitFor("The temporary output is still active.") {
                let remaining = try objectIDs(system, kAudioHardwarePropertyDevices)
                return !remaining.contains(aggregateID)
            }
            aggregateRemoved = true
        }
    }
    if aggregateRemoved, let loopback, saved.originalLoopbackRate != saved.playbackRate {
        attempt {
            let current = try scalar(loopback.id, rateSelector, initial: Float64(0))
            if abs(current - saved.playbackRate) < 0.1 {
                try setScalar(loopback.id, rateSelector, to: saved.originalLoopbackRate)
                try waitFor("BlackHole's previous sample rate could not be restored.") {
                    try abs(scalar(loopback.id, rateSelector, initial: Float64(0)) - saved.originalLoopbackRate) < 0.1
                }
            }
        }
    }
    guard errors.isEmpty, aggregateRemoved else {
        let detail = errors.joined(separator: "\n")
        throw BridgeError(message: "\(detail)\nChoose Restore Audio to retry.")
    }
    try FileManager.default.removeItem(at: savedFile)
}

func configure(_ saved: SavedRoute, output: Device, loopback: Device, aggregateID: inout AudioObjectID) throws {
    if abs(saved.originalLoopbackRate - saved.playbackRate) >= 0.1 {
        try setScalar(loopback.id, rateSelector, to: saved.playbackRate)
        try waitFor("BlackHole did not switch to \(saved.playbackRate) Hz.") {
            try abs(scalar(loopback.id, rateSelector, initial: Float64(0)) - saved.playbackRate) < 0.1
        }
    }

    let destinations: [[String: Any]] = [
        [kAudioSubDeviceUIDKey: output.uid, kAudioSubDeviceDriftCompensationKey: 0],
        [kAudioSubDeviceUIDKey: loopback.uid, kAudioSubDeviceDriftCompensationKey: 1]
    ]
    let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Shazam Playback Bridge",
        kAudioAggregateDeviceUIDKey: saved.aggregateUID,
        kAudioAggregateDeviceMainSubDeviceKey: output.uid,
        kAudioAggregateDeviceIsPrivateKey: 0,
        kAudioAggregateDeviceIsStackedKey: 1,
        kAudioAggregateDeviceSubDeviceListKey: destinations
    ]
    try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID),
              "Create the temporary Multi-Output Device")
    try waitFor("The headphone output and BlackHole did not become ready together.") {
        let active = try? objectIDs(aggregateID, kAudioAggregateDevicePropertyActiveSubDeviceList)
        return active?.contains(output.id) == true && active?.contains(loopback.id) == true
    }
    try selectDefault(Device(aggregateID), selector: outputSelector)
    try selectDefault(loopback, selector: inputSelector)
}

// The app accesses mutable routing state only on its serial audio queue.
// The file lock coordinates with the original command-line bridge.
final class AudioBridge: @unchecked Sendable {
    private var routeLock: Int32?

    var hasSavedRoute: Bool {
        FileManager.default.fileExists(atPath: savedFile.path)
    }

    func enable() throws -> String {
        try lock()
        defer { if !hasSavedRoute { unlock() } }
        try restoreSavedRoute()

        let available = try devices()
        guard let loopback = available.first(where: { $0.name == "BlackHole 2ch" || $0.uid == "BlackHole2ch_UID" }),
              hasStreams(loopback, scope: kAudioDevicePropertyScopeInput),
              hasStreams(loopback, scope: kAudioDevicePropertyScopeOutput) else {
            throw BridgeError(message: "Install BlackHole 2ch and restart macOS, then try again.")
        }
        let inputID = try defaultDevice(inputSelector)
        let outputID = try defaultDevice(outputSelector)
        guard let input = available.first(where: { $0.id == inputID }),
              let output = available.first(where: { $0.id == outputID }),
              output.id != loopback.id else {
            throw BridgeError(message: "Select your headphones or speakers in System Settings → Sound, then try again.")
        }

        let saved = SavedRoute(
            inputUID: input.uid, outputUID: output.uid, loopbackUID: loopback.uid,
            aggregateUID: "local.shazam-playback.\(UUID().uuidString)",
            originalLoopbackRate: try scalar(loopback.id, rateSelector, initial: Float64(0)),
            playbackRate: try scalar(output.id, rateSelector, initial: Float64(0)),
            usesPrivateTap: nil
        )
        guard saved.originalLoopbackRate > 0, saved.playbackRate > 0 else {
            throw BridgeError(message: "Core Audio could not determine the current sample rates.")
        }

        // Write the recovery state before any changes to the system devices.
        try JSONEncoder().encode(saved).write(to: savedFile, options: .atomic)
        var aggregateID = AudioObjectID(0)
        do {
            try configure(saved, output: output, loopback: loopback, aggregateID: &aggregateID)
        } catch {
            let setupError = error
            do {
                try restoreRoute(saved, createdID: aggregateID == 0 ? nil : aggregateID)
            } catch {
                throw BridgeError(message: "\(setupError.localizedDescription)\n\n\(error.localizedDescription)")
            }
            throw setupError
        }
        return output.name
    }

    func disable(onQuit: Bool = false) throws {
        guard hasSavedRoute || routeLock != nil else { return }
        do {
            try lock()
        } catch is RouteInUse where onQuit {
            return
        }
        defer { unlock() }
        try restoreSavedRoute()
    }

    private func lock() throws {
        guard routeLock == nil else { return }
        try FileManager.default.createDirectory(at: routeDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(routeDirectory.appendingPathComponent("route.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw BridgeError(message: "The audio route lock could not be opened.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            Darwin.close(fd)
            if error == EWOULDBLOCK { throw RouteInUse() }
            throw BridgeError(message: "The audio route could not be locked (errno \(error)).")
        }
        routeLock = fd
    }

    private func unlock() {
        if let routeLock {
            Darwin.close(routeLock)
            self.routeLock = nil
        }
    }

    private func restoreSavedRoute() throws {
        guard hasSavedRoute else { return }
        let saved = try JSONDecoder().decode(SavedRoute.self, from: Data(contentsOf: savedFile))
        guard saved.aggregateUID.hasPrefix("local.shazam-playback.") else {
            throw BridgeError(message: "The saved audio route has an unexpected device identifier.")
        }
        try restoreRoute(saved)
    }
}
