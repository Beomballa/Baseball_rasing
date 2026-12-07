import SwiftUI
import AVFoundation

/// 실제 플레이 효과음과 분리한 화면별 배경 음악이다.
enum GameMusicTrack: String, CaseIterable, Sendable {
    case menu, home, matchReady, trainingReady
    var asset: String {
        switch self {
        case .menu: "BaseballMenuMusicV1"
        case .home: "BaseballHomeMusicV1"
        case .matchReady: "BaseballMatchReadyMusicV1"
        case .trainingReady: "BaseballTrainingReadyMusicV1"
        }
    }
    func data() -> Data? {NSDataAsset(name:asset)?.data}
}

/// 가장 앞의 화면이 음악을 정한다. nil 요청은 경기·훈련 중 음악을 멈추는 명시적 요청이다.
struct GameMusicRouting {
    private struct Request {let track:GameMusicTrack?;let priority:Int;let order:Int}
    private var requests:[UUID:Request]=[:]
    private var order=0
    var track:GameMusicTrack? {requests.values.max {($0.priority,$0.order)<($1.priority,$1.order)}?.track}
    mutating func set(_ id:UUID,track:GameMusicTrack?,priority:Int) {order += 1;requests[id]=Request(track:track,priority:priority,order:order)}
    mutating func remove(_ id:UUID) {requests.removeValue(forKey:id)}
}

@MainActor final class GameMusic {
    static let shared=GameMusic()
    private var routing=GameMusicRouting()
    private let output=GameMusicOutput()
    private var observers:[NSObjectProtocol]=[]
    private var interrupted=false
    private init() {
        for name in [UIApplication.willResignActiveNotification,AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) {[weak self] _ in
                Task {@MainActor in self?.output.pause(invalidate:name == AVAudioSession.mediaServicesWereResetNotification)}
            })
        }
        for name in [UIApplication.didBecomeActiveNotification,UserDefaults.didChangeNotification,UIAccessibility.voiceOverStatusDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) {[weak self] _ in
                Task {@MainActor in self?.refresh()}
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName:AVAudioSession.interruptionNotification,object:nil,queue:.main) {[weak self] note in
            let type=note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options=note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task {@MainActor in
                if type == AVAudioSession.InterruptionType.began.rawValue {self?.interrupted=true;self?.output.pause()}
                else if AVAudioSession.InterruptionOptions(rawValue:options).contains(.shouldResume) {self?.interrupted=false;self?.refresh()}
            }
        })
    }
    #if DEBUG
    var verificationTrack: String { routing.track?.rawValue ?? "silence" }
    #endif
    static func volume(_ stored:Double?) -> Float {
        guard let stored,stored.isFinite else {return 0.35};return Float(min(1,max(0,stored)))
    }
    func set(_ id:UUID,track:GameMusicTrack?,priority:Int) {routing.set(id,track:track,priority:priority);refresh()}
    func remove(_ id:UUID) {routing.remove(id);refresh()}
    func refresh() {
        let defaults=UserDefaults.standard
        // 기존에 소리를 꺼 둔 사용자의 선택은 새 음악 설정의 기본값에도 반영한다.
        let enabled=defaults.object(forKey:"bm-music-enabled") as? Bool ?? (defaults.object(forKey:"bm-sound-enabled") as? Bool ?? true)
        let active=UIApplication.shared.applicationState == .active && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        output.update(track:routing.track,volume:Self.volume(defaults.object(forKey:"bm-music-volume") as? Double),enabled:enabled && active && !interrupted && !UIAccessibility.isVoiceOverRunning)
    }
}

private struct GameMusicContext:ViewModifier {
    let track:GameMusicTrack?
    let priority:Int
    @State private var id=UUID()
    func body(content:Content) -> some View {
        content.onAppear {GameMusic.shared.set(id,track:track,priority:priority)}
            .onChange(of:track) {_,track in GameMusic.shared.set(id,track:track,priority:priority)}
            .onDisappear {GameMusic.shared.remove(id)}
    }
}
extension View {
    func gameMusic(_ track:GameMusicTrack?,priority:Int=20) -> some View {modifier(GameMusicContext(track:track,priority:priority))}
}
