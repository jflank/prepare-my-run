import AVFoundation
import AudioToolbox

/// Spoken cues and vibration during a run. Works with the phone locked
/// (needs the `audio` background mode). Other audio, like music, is turned
/// down while a cue plays and comes back afterward.
@MainActor
final class RunVoice: NSObject, AVSpeechSynthesizerDelegate {
    /// UserDefaults key for the mute switch in the run panel.
    static let enabledKey = "voiceCues"

    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    private var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func say(_ text: String) {
        #if DEBUG
        print("[run] say: \(text)\(isEnabled ? "" : " (muted)")")
        #endif
        guard isEnabled else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        synthesizer.speak(AVSpeechUtterance(string: text))
    }

    /// Vibrates even when muted, so an off-route warning is never silent.
    func buzz() {
        AudioServicesPlayAlertSound(kSystemSoundID_Vibrate)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        // Let music come back up once nothing more is queued.
        guard !synthesizer.isSpeaking else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
