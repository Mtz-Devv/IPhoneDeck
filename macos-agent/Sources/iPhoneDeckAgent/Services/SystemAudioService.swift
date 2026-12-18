import AppKit
import CoreAudio
import Foundation

/// Fast, zero-AppleEvent macOS system output volume and input microphone mute control via CoreAudio HAL,
/// with graceful MainActor AppleScript fallback for non-standard virtual/HDMI audio devices.
final class SystemAudioService: @unchecked Sendable {
    private let lock = NSLock()
    private var savedMicVolumeScalar: Float32 = 0.75

    struct AudioSnapshot: Sendable, Equatable {
        let outputVolume: Int
        let isMicMuted: Bool
    }

    func readSnapshot() -> AudioSnapshot {
        let outVol: Int
        if let outDevice = defaultDevice(isInput: false),
           let scalar = readDeviceVolumeScalar(device: outDevice, isInput: false) {
            let muted = readDeviceMute(device: outDevice, isInput: false) ?? false
            outVol = muted ? 0 : Int((scalar * 100.0).rounded())
        } else {
            outVol = 50
        }

        let micMuted: Bool
        if let inDevice = defaultDevice(isInput: true) {
            if let hwMute = readDeviceMute(device: inDevice, isInput: true), hwMute {
                micMuted = true
            } else if let inScalar = readDeviceVolumeScalar(device: inDevice, isInput: true) {
                micMuted = inScalar <= 0.01
            } else {
                micMuted = false
            }
        } else {
            micMuted = false
        }

        return AudioSnapshot(
            outputVolume: min(100, max(0, outVol)),
            isMicMuted: micMuted
        )
    }

    func adjustOutputVolume(deltaPercent: Int) async -> (Bool, String) {
        if let device = defaultDevice(isInput: false),
           let currentScalar = readDeviceVolumeScalar(device: device, isInput: false) {
            let currentPct = Int((currentScalar * 100.0).rounded())
            let newPct = min(100, max(0, currentPct + deltaPercent))
            let newScalar = Float32(newPct) / 100.0
            if newPct > 0 {
                _ = writeDeviceMute(device: device, isInput: false, muted: false)
            }
            if writeDeviceVolumeScalar(device: device, isInput: false, volume: newScalar) {
                return (true, "Volumen: \(newPct)%")
            }
        }
        return await fallbackAppleScriptVolume(deltaPercent: deltaPercent)
    }

    func toggleMicMute() async -> (Bool, String) {
        if let device = defaultDevice(isInput: true) {
            let currentMute = readDeviceMute(device: device, isInput: true)
            let currentScalar = readDeviceVolumeScalar(device: device, isInput: true)
            let isCurrentlyMuted = (currentMute == true) || ((currentScalar ?? 0.5) <= 0.01)

            if !isCurrentlyMuted {
                if let currentScalar, currentScalar > 0.05 {
                    lock.withLock { savedMicVolumeScalar = currentScalar }
                }
                let mutedHw = writeDeviceMute(device: device, isInput: true, muted: true)
                let mutedVol = writeDeviceVolumeScalar(device: device, isInput: true, volume: 0.0)
                if mutedHw || mutedVol {
                    return (true, "Micrófono silenciado")
                }
            } else {
                let restoreScalar = lock.withLock { max(0.25, savedMicVolumeScalar) }
                let unmutedHw = writeDeviceMute(device: device, isInput: true, muted: false)
                let unmutedVol = writeDeviceVolumeScalar(device: device, isInput: true, volume: restoreScalar)
                if unmutedHw || unmutedVol {
                    let pct = Int((restoreScalar * 100.0).rounded())
                    return (true, "Micrófono activado (\(pct)%)")
                }
            }
        }
        return await fallbackAppleScriptMicToggle()
    }

    // MARK: - CoreAudio HAL Helpers

    private func defaultDevice(isInput: Bool) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func readDeviceVolumeScalar(device: AudioObjectID, isInput: Bool) -> Float32? {
        let scope: AudioObjectPropertyScope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        let candidateElements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

        for element in candidateElements {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            var volume: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr {
                return min(1.0, max(0.0, volume))
            }
        }
        return nil
    }

    private func writeDeviceVolumeScalar(device: AudioObjectID, isInput: Bool, volume: Float32) -> Bool {
        let scope: AudioObjectPropertyScope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var clamped = min(1.0, max(0.0, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        var wroteAny = false

        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { continue }
            if AudioObjectSetPropertyData(device, &address, 0, nil, size, &clamped) == noErr {
                wroteAny = true
            }
        }
        return wroteAny
    }

    private func readDeviceMute(device: AudioObjectID, isInput: Bool) -> Bool? {
        let scope: AudioObjectPropertyScope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            var muteVal: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muteVal) == noErr {
                return muteVal != 0
            }
        }
        return nil
    }

    private func writeDeviceMute(device: AudioObjectID, isInput: Bool, muted: Bool) -> Bool {
        let scope: AudioObjectPropertyScope = isInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var raw: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var wroteAny = false

        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: scope,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { continue }
            if AudioObjectSetPropertyData(device, &address, 0, nil, size, &raw) == noErr {
                wroteAny = true
            }
        }
        return wroteAny
    }

    // MARK: - MainActor AppleScript Fallbacks

    @MainActor
    private func fallbackAppleScriptVolume(deltaPercent: Int) -> (Bool, String) {
        let sign = deltaPercent >= 0 ? "+ \(deltaPercent)" : "- \(abs(deltaPercent))"
        let source = """
        set curVol to output volume of (get volume settings)
        set newVol to curVol \(sign)
        if newVol > 100 then set newVol to 100
        if newVol < 0 then set newVol to 0
        set volume output volume newVol
        return newVol as string
        """
        var err: NSDictionary?
        let out = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue
        guard err == nil, let out else {
            return (false, "Error ajustando volumen")
        }
        return (true, "Volumen: \(out)%")
    }

    @MainActor
    private func fallbackAppleScriptMicToggle() -> (Bool, String) {
        var err: NSDictionary?
        let curStr = NSAppleScript(source: "return (input volume of (get volume settings)) as string")?
            .executeAndReturnError(&err).stringValue
        let cur = Int(curStr ?? "0") ?? 0
        if cur > 0 {
            lock.withLock { savedMicVolumeScalar = Float32(cur) / 100.0 }
            _ = NSAppleScript(source: "set volume input volume 0")?.executeAndReturnError(&err)
            return (err == nil, "Micrófono silenciado")
        } else {
            let restore = lock.withLock { max(25, Int((savedMicVolumeScalar * 100.0).rounded())) }
            _ = NSAppleScript(source: "set volume input volume \(restore)")?.executeAndReturnError(&err)
            return (err == nil, "Micrófono activado (\(restore)%)")
        }
    }
}
