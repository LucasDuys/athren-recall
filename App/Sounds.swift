import AppKit
import AudioToolbox
import CoreAudio

// Short macOS system sounds for what he just did: a pop when a reply or reference goes into the field, a faint tick when
// the dock lands on an edge. Never for offers that appear while he types. Quiet when sounds are off, the Mac is muted or at
// zero volume, or a call, meeting or dictation has the microphone. Focus is not checked: macOS shows its state only to apps with an extra permission.
enum Sounds {
    enum Event { case inserted, moved, offered }
    static let key = "RecallDockSounds"

    // The system sound and its volume per event; nil: silent.
    static func sound(_ event: Event) -> (name: String, volume: Float)? {
        switch event {
        case .inserted: ("Pop", 0.25)
        case .moved: ("Tink", 0.08)
        case .offered: nil
        }
    }
    static func audible(enabled: Bool, muted: Bool, microphone: Bool) -> Bool { enabled && !muted && !microphone }
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    // Only the installed app plays; tests and agents' copies never make a sound. The audio checks run off the main
    // thread, so a sound never delays the insert it marks.
    static func play(_ event: Event) {
        guard Bundle.main.bundleIdentifier == "nl.athren.recall", let s = sound(event), enabled else { return }
        DispatchQueue.global(qos: .utility).async {
            guard audible(enabled: true, muted: muted(), microphone: microphone()) else { return }
            DispatchQueue.main.async {
                guard let sound = NSSound(named: s.name)?.copy() as? NSSound else { return }
                sound.volume = s.volume
                sound.play()
            }
        }
    }

    private static func device(_ which: AudioObjectPropertySelector) -> AudioObjectID? {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var at = AudioObjectPropertyAddress(mSelector: which, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &at, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }
    // The default output is muted or at zero volume.
    static func muted() -> Bool {
        guard let out = device(kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        var mute = UInt32(0), size = UInt32(4)
        var at = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(out, &at, 0, nil, &size, &mute) == noErr, mute != 0 { return true }
        var volume = Float32(1)
        size = 4
        at.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        return AudioObjectGetPropertyData(out, &at, 0, nil, &size, &volume) == noErr && volume < 0.01
    }
    // Some app records from the default input: a call, a meeting, dictation.
    static func microphone() -> Bool {
        guard let input = device(kAudioHardwarePropertyDefaultInputDevice) else { return false }
        var running = UInt32(0), size = UInt32(4)
        var at = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal,
                                            mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(input, &at, 0, nil, &size, &running) == noErr && running != 0
    }
}
