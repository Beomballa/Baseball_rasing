import AVFoundation
import UIKit

/// 화면의 소리·진동 요청을 받는다. 설정을 확인한 뒤 오디오 전용 작업 대기열로 전달한다.
@MainActor final class GameSound {
    static let shared = GameSound()
    private let output = GameAudioOutput()
    private let impact = UIImpactFeedbackGenerator(style: .heavy)
    private var observers: [NSObjectProtocol] = []
    /// 비활성·오디오 중단 때 재생을 멈추고, 앱 복귀 시 다시 준비한다.
    private init() {
        for name in [
            UIApplication.willResignActiveNotification, AVAudioSession.interruptionNotification,
            AVAudioSession.mediaServicesWereResetNotification, UIAccessibility.voiceOverStatusDidChangeNotification,
        ] {
            let invalidates = name != UIAccessibility.voiceOverStatusDidChangeNotification
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.output.stop(invalidateSession: invalidates) }
                })
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.prepare() }
            })
    }
    /// 경기 시작 전에 소리와 진동을 준비하되 메인 스레드에서 음원을 읽지 않는다.
    func prepare() {
        guard canPlay else {
            #if DEBUG
            profileBlocked(kind: "prepare")
            #endif
            return
        }
        output.prepare()
        impact.prepare()
    }
    private var canPlay: Bool {
        (UserDefaults.standard.object(forKey: "bm-sound-enabled") as? Bool ?? true) && active
    }
    // 단위 테스트와 비활성 앱에서는 실제 소리·진동을 발생시키지 않는다.
    private var active: Bool {
        UIApplication.shared.applicationState == .active
            && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }
    /// 저장된 음량을 0~1로 제한하며 누락·비정상 값은 기본값 0.9로 읽는다.
    static func volume(_ stored: Double?) -> Float {
        guard let stored, stored.isFinite else { return 0.9 }
        return Float(max(0, min(1, stored)))
    }
    private var volume: Float {
        #if DEBUG
        // UI 자동화의 실행 인자는 문자열이다. QA 진단에서만 읽고 저장된 음량은 덮어쓰지 않는다.
        if GameAudioOutput.profileEnabled,
           let argument = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["bm-sound-volume"] as? String,
           let value = Double(argument) {
            return Self.volume(value)
        }
        #endif
        return Self.volume(UserDefaults.standard.object(forKey: "bm-sound-volume") as? Double)
    }
    func play(_ cue: GameSoundCue) {
        guard canPlay else {
            #if DEBUG
            profileBlocked(kind: String(describing: cue))
            #endif
            return
        }
        output.play(cue, volume: volume)
    }
    /// 타격 진동은 소리 설정과 별도로 적용하고, 타격음은 소리 설정을 따른다.
    func contact() {
        if active, UserDefaults.standard.object(forKey: "bm-haptics-enabled") as? Bool ?? true {
            impact.impactOccurred(intensity: 0.9)
            impact.prepare()
        }
        play(.contact)
    }
    func updateVolume() { output.updateVolume(volume) }
    /// 확정 판정 문자열만 콜로 변환한다. 예상 결과로 음성을 만들지 않는다.
    func announce(outcome: String) {
        guard let call = UmpireCall(outcome: outcome) else { return }
        announce(call)
    }
    /// 이전 콜을 정리하고, 화면 읽기 기능 사용 중에는 안내 음성이 겹치지 않게 한다.
    func announce(_ call: UmpireCall) {
        output.stopVoice()
        guard canPlay, UserDefaults.standard.object(forKey: "bm-umpire-voice-enabled") as? Bool ?? true,
            !UIAccessibility.isVoiceOverRunning
        else {
            #if DEBUG
            let reason: String
            if !canPlay { reason = playbackBlockReason }
            else if !(UserDefaults.standard.object(forKey: "bm-umpire-voice-enabled") as? Bool ?? true) { reason = "voice-disabled" }
            else { reason = "voiceover-active" }
            output.profileBlocked(kind: call.rawValue, reason: reason)
            #endif
            return
        }
        output.announce(call, volume: volume)
    }
    func stopVoice() { output.stopVoice() }
    func stop() { output.stop() }

    #if DEBUG
    private var playbackBlockReason: String {
        if !(UserDefaults.standard.object(forKey: "bm-sound-enabled") as? Bool ?? true) { return "sound-disabled" }
        if UIApplication.shared.applicationState != .active { return "app-inactive" }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return "unit-test-host" }
        return "guard-rejected"
    }
    private func profileBlocked(kind: String) {
        output.profileBlocked(kind: kind, reason: playbackBlockReason)
    }
    /// QA 화면이 명시적으로 요청할 때만 직렬 출력 대기열의 사본을 읽는다.
    func outputProfileSnapshot() async -> String {
        let events = await output.profileSnapshot()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(events) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
    func resetOutputProfile() async { await output.resetProfile() }
    #endif
}
