import AVFoundation
import UIKit

/// 음원 준비·재생 상태는 아래 작업 대기열에서 한 번에 하나씩 접근한다.
/// 컴파일러 대신 개발자가 동시 접근 안전성을 보장한다. 외부에서 전달하는 대기열도 순차 실행 방식이어야 한다.
final class GameAudioOutput: @unchecked Sendable {
    private let queue: DispatchQueue
    /// 테스트용 대기열도 순차 실행 방식으로 지정하며, 재생 상태는 이 대기열 안에서만 변경한다.
    init(queue: DispatchQueue = DispatchQueue(label: "dev.bm.audio", qos: .userInitiated)) { self.queue = queue }
    private var players: [GameSoundCue: AVAudioPlayer] = [:]
    private var voices: [GameRecording: AVAudioPlayer] = [:]
    private var sessionReady = false
    // 화면 사건보다 0.15초 이상 늦어진 요청은 버려 뒤늦은 타격·포구음을 방지한다.
    private static let maximumRequestAge: TimeInterval = 0.15
    // 포구 효과음 다음에 심판 콜이 들리도록 기존 0.14초 간격을 유지한다.
    private static let umpireDelay: TimeInterval = 0.14
    private static let crowdVolumeRatio: Float = 0.65
    #if DEBUG
    /// QA의 출력 경로 관측만 기록한다. 재생 성공·미터 값은 실제 스피커 청취의 증거가 아니다.
    struct ProfileEvent: Codable, Sendable {
        let requestID: String
        let kind: String
        let requestedAt: Double
        let queueAge: Double
        let status: String
        let sessionReady: Bool
        let prepared: Bool?
        let playbackAccepted: Bool?
        let scheduledDelay: Double
        let volume: Float?
        let duration: Double?
        let routeTypes: [String]
        let sessionCategory: String
        let sessionErrorCode: String?
        var sampleStatus: String?
        var sampledAt: Double?
        var currentTime: Double?
        var isPlaying: Bool?
        var averagePower: Float?
    }
    static let profileEnabled = Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa"
        && ProcessInfo.processInfo.arguments.contains("-app-entry-verification")
        && ProcessInfo.processInfo.arguments.contains("-manager-audio-output-profile")
    private var profileEvents: [ProfileEvent] = []
    private var profilePrepared: [String: Bool] = [:]
    private var profileCurrentRequest: [String: String] = [:]
    private var profileSessionError: String?
    #endif

    func prepare() { queue.async { self.prepareOnQueue() } }
    /// 세션과 플레이어를 재사용한다. 오디오 오류가 나도 경기 진행은 막지 않는다.
    private func prepareOnQueue() {
        if !sessionReady {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                sessionReady = true
            } catch {
                #if DEBUG
                if Self.profileEnabled {
                    let error = error as NSError
                    profileSessionError = error.domain + ":" + String(error.code)
                }
                #endif
                return
            }
        }
        guard players.isEmpty else { return }
        for cue in GameSoundCue.allCases {
            let data = GameSoundPCM.data(for: cue)
            if let data, let player = try? AVAudioPlayer(data: data) {
                let prepared = player.prepareToPlay()
                #if DEBUG
                if Self.profileEnabled { profilePrepared["effect:" + String(describing: cue)] = prepared }
                #endif
                _ = prepared
                players[cue] = player
            }
        }
        for recording in [GameRecording.strike, .ball, .out] {
            if let data = recording.data(), let player = try? AVAudioPlayer(data: data) {
                let prepared = player.prepareToPlay()
                #if DEBUG
                if Self.profileEnabled { profilePrepared["voice:" + recording.rawValue] = prepared }
                #endif
                _ = prepared
                voices[recording] = player
            }
        }
    }
    /// 효과음을 작업 대기열에 예약하며 화면 사건보다 늦어진 요청은 건너뛴다.
    func play(_ cue: GameSoundCue, volume: Float) {
        let requested = ProcessInfo.processInfo.systemUptime
        queue.async {
            self.prepareOnQueue()
            let age = ProcessInfo.processInfo.systemUptime - requested
            // 초기화가 지연되면 화면과 어긋난 소리를 뒤늦게 재생하지 않는다.
            guard self.sessionReady, age < Self.maximumRequestAge else {
                #if DEBUG
                self.profileRequest(key: "effect:" + String(describing: cue), kind: String(describing: cue),
                    requested: requested, age: age, status: self.sessionReady ? "request-expired" : "session-unavailable",
                    accepted: nil, delay: 0, player: nil)
                #endif
                return
            }
            if cue == .contact || cue == .catchBall || cue == .crowd {
                self.duckStands()
            }
            let player = self.players[cue]
            player?.volume = Self.effectVolume(volume, for: cue)
            player?.currentTime = 0
            #if DEBUG
            if Self.profileEnabled { player?.isMeteringEnabled = true }
            #endif
            let accepted = player?.play()
            #if DEBUG
            self.profileRequest(key: "effect:" + String(describing: cue), kind: String(describing: cue),
                requested: requested, age: age, status: player == nil ? "asset-missing" : "play-requested",
                accepted: accepted, delay: 0, player: player)
            #endif
            _ = accepted
        }
    }
    /// 이전 콜을 중지하고 포구음 뒤에 새 콜을 예약한다.
    func announce(_ call: UmpireCall, volume: Float) {
        let requested = ProcessInfo.processInfo.systemUptime
        queue.async {
            self.stopVoiceOnQueue()
            self.duckStands()
            self.prepareOnQueue()
            let age = ProcessInfo.processInfo.systemUptime - requested
            guard self.sessionReady, age < Self.maximumRequestAge,
                let player = self.voices[call.recording]
            else {
                #if DEBUG
                let reason = !self.sessionReady ? "session-unavailable" : age >= Self.maximumRequestAge ? "request-expired" : "asset-missing"
                self.profileRequest(key: "voice:" + call.recording.rawValue, kind: call.rawValue,
                    requested: requested, age: age, status: reason, accepted: nil,
                    delay: Self.umpireDelay, player: nil)
                #endif
                return
            }
            player.volume = volume
            player.currentTime = 0
            #if DEBUG
            if Self.profileEnabled { player.isMeteringEnabled = true }
            #endif
            let accepted = player.play(atTime: player.deviceCurrentTime + Self.umpireDelay)
            #if DEBUG
            self.profileRequest(key: "voice:" + call.recording.rawValue, kind: call.rawValue,
                requested: requested, age: age, status: "play-requested", accepted: accepted,
                delay: Self.umpireDelay, player: player)
            #endif
            _ = accepted
        }
    }
    func updateVolume(_ volume: Float) {
        queue.async {
            for (cue, player) in self.players { player.volume = Self.effectVolume(volume, for: cue) }
            for player in self.voices.values { player.volume = volume }
        }
    }
    /// 관중 소리가 타격·심판 콜을 덮지 않도록 기존 음량 비율을 적용한다.
    static func effectVolume(_ volume: Float, for cue: GameSoundCue) -> Float {
        switch cue {
        case .crowd: volume * crowdVolumeRatio
        case .cleat: volume * 0.24
        case .fabric: volume * 0.09
        case .stands: volume * 0.17
        case .applause: volume * 0.46
        default: volume
        }
    }

    private func duckStands() {
        for cue in [GameSoundCue.stands, .applause] {
            if let layer = players[cue], layer.isPlaying {
                layer.setVolume(0, fadeDuration: 0.045)
            }
        }
    }
    private func stopVoiceOnQueue() {
        #if DEBUG
        if Self.profileEnabled {
            profileCurrentRequest = profileCurrentRequest.filter { !$0.key.hasPrefix("voice:") }
        }
        #endif
        for player in voices.values {
            player.stop()
            player.currentTime = 0
        }
    }
    func stopVoice() { queue.async { self.stopVoiceOnQueue() } }
    /// 중단 시 재생을 멈춘다. 세션 무효화가 필요하면 다음 준비에서 플레이어도 다시 만든다.
    func stop(invalidateSession: Bool = false) {
        queue.async {
            self.stopVoiceOnQueue()
            for player in self.players.values {
                player.stop()
                player.currentTime = 0
            }
            #if DEBUG
            if Self.profileEnabled { self.profileCurrentRequest.removeAll() }
            #endif
            if invalidateSession {
                self.sessionReady = false
                self.players.removeAll()
                self.voices.removeAll()
            }
        }
    }

    #if DEBUG
    /// 모든 진단 상태도 재생 상태와 같은 순차 대기열에서만 접근한다.
    private func profileRequest(key: String, kind: String, requested: Double, age: Double,
                                status: String, accepted: Bool?, delay: Double, player: AVAudioPlayer?) {
        guard Self.profileEnabled else { return }
        let id = UUID().uuidString
        let session = AVAudioSession.sharedInstance()
        profileEvents.append(ProfileEvent(requestID: id, kind: kind, requestedAt: requested, queueAge: age,
            status: status, sessionReady: sessionReady, prepared: profilePrepared[key], playbackAccepted: accepted,
            scheduledDelay: delay, volume: player?.volume, duration: player?.duration,
            routeTypes: session.currentRoute.outputs.map { $0.portType.rawValue }, sessionCategory: session.category.rawValue,
            sessionErrorCode: sessionReady ? nil : profileSessionError))
        if profileEvents.count > 64 { profileEvents.removeFirst(profileEvents.count - 64) }
        guard player != nil, accepted == true else { return }
        profileCurrentRequest[key] = id
        // AVAudioPlayer의 예약 후 진행만 관측한다. 재생을 다시 시작하거나 완료를 기다리지 않는다.
        let sampleDelay = (kind == "fabric" || kind == "cleat") ? 0.08 : 0.20
        queue.asyncAfter(deadline: .now() + sampleDelay) { [weak self] in
            guard let self, let index = self.profileEvents.firstIndex(where: { $0.requestID == id }) else { return }
            self.profileEvents[index].sampledAt = ProcessInfo.processInfo.systemUptime
            guard self.profileCurrentRequest[key] == id else {
                self.profileEvents[index].sampleStatus = "not-current-at-sample"
                return
            }
            let player = key.hasPrefix("voice:")
                ? self.voices.first(where: { "voice:" + $0.key.rawValue == key })?.value
                : self.players.first(where: { "effect:" + String(describing: $0.key) == key })?.value
            guard let player else {
                self.profileEvents[index].sampleStatus = "player-unavailable-at-sample"
                return
            }
            player.updateMeters()
            self.profileEvents[index].sampleStatus = "sampled"
            self.profileEvents[index].currentTime = player.currentTime
            self.profileEvents[index].isPlaying = player.isPlaying
            let power = player.averagePower(forChannel: 0)
            self.profileEvents[index].averagePower = power.isFinite ? power : nil
        }
    }

    func profileBlocked(kind: String, reason: String) {
        guard Self.profileEnabled else { return }
        let requested = ProcessInfo.processInfo.systemUptime
        queue.async {
            self.profileRequest(key: "guard:" + kind, kind: kind, requested: requested,
                age: ProcessInfo.processInfo.systemUptime - requested, status: reason,
                accepted: nil, delay: 0, player: nil)
        }
    }

    func profileSnapshot() async -> [ProfileEvent] {
        guard Self.profileEnabled else { return [] }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.profileEvents) }
        }
    }

    func resetProfile() async {
        guard Self.profileEnabled else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { self.profileEvents.removeAll(); continuation.resume() }
        }
    }
    #endif
}
