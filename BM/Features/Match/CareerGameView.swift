import SwiftUI
import SwiftData
import SpriteKit
import CryptoKit

/// 경기 화면과 작은 화면/큰 글자 검수에서 같은 주루 준비 컴포넌트를 사용한다.
struct MatchRunningPreparationBar: View {
    let selected: Bool
    let countdown: Int
    let paused: Bool
    let locked: Bool
    let reserve: () -> Void
    let next: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(selected ? "2루 도루 예약" : "1루 대기").font(.subheadline.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text(paused ? "다음 공으로 진행" : "\(countdown)초 뒤 다음 공").font(.caption)
                    .foregroundStyle(GameTheme.boardMuted)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("runningPreparation")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button(selected ? "예약 취소" : "도루 예약", action: reserve)
                .buttonStyle(MatchPixelButtonStyle(primary: selected, fillsWidth: false))
                .accessibilityHint("다음 투구 전에만 변경할 수 있습니다.")
                .accessibilityIdentifier("reserveSteal")
            Button("다음 공", action: next).buttonStyle(MatchPixelButtonStyle(fillsWidth: false))
                .accessibilityIdentifier("runningNextPitch")
        }.disabled(locked).accessibilityElement(children: .contain)
    }
}

// Keep large replay values out of the view's inline storage. Each write still
// replaces SwiftUI state, including writeback from a mutating snapshot refresh.
@propertyWrapper
private struct GameSnapshotState<Value>: DynamicProperty {
    private indirect enum Snapshot {
        case stored(Value)

        var value: Value {
            get { switch self { case .stored(let value): return value } }
            set { self = .stored(newValue) }
        }
    }

    @State private var snapshot: Snapshot

    init(wrappedValue: Value) {
        _snapshot = State(initialValue: .stored(wrappedValue))
    }

    var wrappedValue: Value {
        get { snapshot.value }
        nonmutating set { snapshot = .stored(newValue) }
    }

    var projectedValue: Binding<Value> { $snapshot.value }
}

// Let SwiftUI evaluate each layer after its parent's builder has returned.
private struct GameContentLayer: View {
    let render: @MainActor () -> AnyView
    var body: some View { render() }
}

struct CareerGameView: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let schools: [School]
    var assessmentID:String? = nil
    var historyRecordKey: String? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.careerCompletionNavigation) private var completionNavigation
    @Environment(\.careerMatchVisibility) private var matchVisibility
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var battingSwipe: MatchBattingSwipe?
    @State private var battingGestureRevision: Int?
    private struct GameInformationSnapshot: Identifiable {
        let id = UUID()
        let match: CareerMatch
    }
    @GameSnapshotState private var gameDetailsSnapshot: GameInformationSnapshot? = nil
    @State private var qaLoadedReadState: [String: String] = [:]
    @State private var informationFixtureID: String?
    @State private var informationTab = MatchRecordTab.lineup
    @State private var historySelection = MatchHistorySelection()
    @State private var gameHistory: MatchGameHistory?
    @State private var substitutionJournal: MatchSubstitutionJournal?
    @State private var runnerDetails: MatchRunnerDetails?
    @State private var runnerMarkersHidden = false
    @State private var selectedRunner: InplayBaseRunner?
    @State private var showingResumeRoster = false
    @State private var showingBench = false
    @State private var benchExchange: RecordedExchange?
    @State private var liveEnding: InplayReaction?
    @State private var lastPitchReceipt: ManualMatchResult?
    @State private var showControlGuide = false
    @AppStorage("bm.battingGestureGuide.v1") private var battingGuideSeen = false
    @State private var liveControlsHeight: CGFloat = 110
    private struct Attempt {
        let revision: Int
        let input: MatchInput
        let pitchCode: String
        let pitchTarget: PitchTarget?
        let prevalidation: CareerManualValidationJob?
    }
    private struct PendingSave {
        let attempt: Attempt
        let control: ManualMatchInput
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var clock = MatchInputClock()
    @State private var attempt: Attempt?
    @State private var retrySave: PendingSave?
    private struct RunningRetry { let reserve: Bool?; let pickoff: Bool; let revision: Int }
    @State private var runningRetry: RunningRetry?
    @State private var runningSaving = false
    @State private var runningCountdown = 5
    @State private var runningVoiceOver = UIAccessibility.isVoiceOverRunning
    @GameSnapshotState private var activeRunningEvent: MatchRunningEvent? = nil
    @State private var commitID:UUID?
    @State private var commitTask:Task<Void,Never>?
    private var committing:Bool {commitID != nil}
    private var usesAsyncCommit:Bool {
        #if DEBUG
        !(livePerformanceQA && ProcessInfo.processInfo.arguments.contains("-qa-sync-commit"))
        #else
        true
        #endif
    }
    @State private var battingAction = MatchInput.swing
    @State private var aimX = 0.5
    @State private var aimY = 0.5
    @State private var pitchTarget: PitchTarget?
    @State private var record: CareerMatchRecord?
    @GameSnapshotState private var displaySnapshot = MatchDisplaySnapshot()
    @State private var presentationTeamID:String?
    @AppStorage("bm.fieldPlaybackMode.v1") private var fieldPlaybackRaw = FieldPlaybackMode.system.rawValue
    private var fieldPlaybackMode: FieldPlaybackMode { FieldPlaybackMode(rawValue:fieldPlaybackRaw) ?? .system }
    @State private var error: String?
    @State private var pitchCode = ""
    @State private var weatherNotice = false
    @State private var weatherNoticeEvent: MatchWeather.Stop?
    @State private var weatherSessionKey: String?
    @State private var weatherWait = MatchWeatherWait()
    @State private var weatherSaving = false
    @State private var weatherAnnounced: String?
    @AccessibilityFocusState private var weatherInputFocused: Bool
    @State private var confirmAutomatic = false
    @State private var automaticBoundary: String?
    @State private var scene = BallparkScene(size: CGSize(width: 320, height: 400))

    @GameSnapshotState private var visualSnapshot: CareerMatch? = nil
    @State private var presenting = false
    @State private var plateChange: (change: PlateChange, start: TimeInterval)?
    @State private var walkPlayback: (advance: WalkAdvance, start: TimeInterval)?
    @State private var inningTurn: InningTurn?
    @State private var nextAtPlate: PlateChange.Hitter?
    @State private var foulFollow: InplayFoulTrace.Flight?
    @GameSnapshotState private var activePitchEvent: MatchPitchEvent? = nil
    @GameSnapshotState private var catchComparison: MatchPitchEvent? = nil
    @State private var pitchCameraTask: Task<Void, Never>?
    @State private var judgment: ManualMatchResult?
    @GameSnapshotState private var arrivedSnapshot: CareerMatch? = nil
    @State private var activeHighlights: [BroadcastClip]?
    @AppStorage("bm.instantReplay.v1") private var automaticSlow = true
    @State private var liveCutEventID: String?
    @GameSnapshotState private var instant: BroadcastClip? = nil
    @State private var liveReplayPass = 0
    @State private var fieldFrameReady = false
    @State private var fieldResolved = false
    @State private var fieldHandoff:FieldContactHandoff?
    @State private var fieldPreparation:FieldReplayPreparation?
    @State private var fieldAssetsReady=false
    @State private var fieldAssetsTask:Task<Void,Never>?
    @State private var fieldAssetsToken:UUID?
    @State private var arenaFrame:CGRect = .zero
    @GameSnapshotState private var replay: MatchDetailedPlay? = nil
    @GameSnapshotState private var homeRunReplay: MatchHomeRun? = nil
    @State private var pulse: String?
    @State private var pulseAt = Date.distantPast

    #if DEBUG
    private var livePerformanceQA:Bool {ProcessInfo.processInfo.arguments.contains("-live-career-performance")}
    // 이전 전체 화면 갱신 경로만 재현하는 대조군. 일반 빌드의 시계 관찰에는 쓰지 않는다.
    private var legacyClockQA:Double {ProcessInfo.processInfo.arguments.contains("-qa-legacy-full-view-clock") ? clock.phase:0}
    @MainActor private var liveQAWindowActive:Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.connectedScenes.contains {$0.activationState == .foregroundActive}
    }
    @MainActor private func resolveQA(phase:Double) {
        guard let attempt else {return}
        let control=player.role == .pitcher ? ManualMatchInput(release:phase,pitchTarget:attempt.pitchTarget)
            : ManualMatchInput(x:aimX,y:aimY,timing:attempt.input == .watch ? nil:phase)
        self.attempt=nil;clock.stop()
        commit(PendingSave(attempt:attempt,control:control))
    }
    @MainActor private func runLiveCareerQA() async {
        guard assessmentID == nil, historyRecordKey == nil,
              ProcessInfo.processInfo.arguments.contains("-live-career-autoplay"),livePerformanceQA else {return}
        let holdsScreen=ProcessInfo.processInfo.arguments.contains("-qa-endurance-seconds") || ProcessInfo.processInfo.arguments.contains("-qa-keep-awake")
        let idleBefore=UIApplication.shared.isIdleTimerDisabled
        if holdsScreen {UIApplication.shared.isIdleTimerDisabled=true}
        defer {if holdsScreen {UIApplication.shared.isIdleTimerDisabled=idleBefore}}
        do {
            try await Task.sleep(for:.seconds(15))
            for _ in 0..<180 where !liveQAWindowActive {try await Task.sleep(for:.milliseconds(250))}
            let active=liveQAWindowActive
            let phase=["active":active,"applicationActive":UIApplication.shared.applicationState == .active,
                       "foregroundScene":UIApplication.shared.connectedScenes.contains {$0.activationState == .foregroundActive}]
            try JSONEncoder().encode(phase).write(to:FileManager.default.temporaryDirectory.appendingPathComponent("actual-career-phase-"+player.role.rawValue+".json"),options:.atomic)
            guard active else {return}
            let initialRecordCount=try context.fetch(FetchDescriptor<CareerMatchRecord>()).filter {$0.playerID==player.id}.count
            var replayedEventID:String?
            if ProcessInfo.processInfo.arguments.contains("-qa-replay-saved-play") {
                guard let record,record.completed else {throw NSError(domain:"BM.QA",code:4,userInfo:[NSLocalizedDescriptionKey:"완료된 별도 QA 경기가 필요합니다."])}
                let saved=try record.snapshot()
                let savedPayload=record.payload,savedRevision=record.revision,savedFatigue=player.fatigue,savedDate=player.gameDate
                guard let play=saved.fieldPlays?.first(where:{$0.ownBatter || $0.ownParticipation || player.role == .pitcher}) else {
                    throw NSError(domain:"BM.QA",code:5,userInfo:[NSLocalizedDescriptionKey:"저장된 QA 타구가 없습니다."])
                }
                replayedEventID=play.eventID
                visualSnapshot=saved;presenting=true;fieldResolved=false;replay=play
                while presenting || committing {try await Task.sleep(for:.milliseconds(50))}
                guard record.payload==savedPayload,record.revision==savedRevision,player.fatigue==savedFatigue,player.gameDate==savedDate else {
                    throw NSError(domain:"BM.QA",code:6,userInfo:[NSLocalizedDescriptionKey:"읽기 전용 QA 저장 불일치"])
                }
            } else {
                for _ in 0..<24 {
                    guard !Task.isCancelled,let record,!record.completed,error == nil else {break}
                    let match=try record.snapshot()
                    if player.role == .pitcher && !match.ownPitcherActive {break}
                    let delivery=match.delivery(pitchCode:pitchCode)
                    aimX=delivery.x;aimY=delivery.y;battingAction = .swing
                    begin()
                    let target=player.role == .pitcher ? ManualMatchRules.releaseCenter:MatchDelivery.contactPhase
                    while clock.running && clock.phase<target {try await Task.sleep(for:.milliseconds(10))}
                    if clock.running {resolveQA(phase:target)}
                    while presenting || committing {
                        if fieldResolved && (replay?.pitchEvent != nil || replay?.runningEvent != nil || replay?.review != nil || homeRunReplay?.review != nil) { finishPitchEventPresentation() }
                        try await Task.sleep(for:.milliseconds(50))
                    }
                    if MatchRenderMetrics.lifecycle.contains(where:{$0.name=="career.inplay.resolved"}) {break}
                }
            }
            guard !Task.isCancelled,let record,error == nil else {return}
            if !record.completed {advance(.automatic)}
            try await Task.sleep(for:.seconds(2))
            let snapshot=try record.snapshot(),before=record.payload,beforeFatigue=player.fatigue
            let reopened=try CareerMatchStore.start(player:player,state:calendar,in:context)
            struct Audit:Encodable {let replayedEventID:String?;let sessionStore:String;let active:Bool;let completed:Bool;let inplay:Bool;let sameRecord:Bool;let samePayload:Bool;let sameFatigue:Bool;let recordCountBefore:Int;let recordCount:Int;let canonicalMatch:Data}
            let canonicalEncoder=JSONEncoder();canonicalEncoder.outputFormatting = .sortedKeys
            let audit=Audit(replayedEventID:replayedEventID,sessionStore:try LiveCareerQA.storeURL(arguments:ProcessInfo.processInfo.arguments,bundleID:Bundle.main.bundleIdentifier).lastPathComponent,active:liveQAWindowActive,completed:snapshot.completed,inplay:MatchRenderMetrics.lifecycle.contains {$0.name=="career.inplay.exit"},sameRecord:reopened.id==record.id,samePayload:reopened.payload==before,sameFatigue:player.fatigue==beforeFatigue,recordCountBefore:initialRecordCount,recordCount:try context.fetch(FetchDescriptor<CareerMatchRecord>()).filter {$0.playerID==player.id}.count,canonicalMatch:try canonicalEncoder.encode(snapshot))
            let data=try JSONEncoder().encode(audit)
            try data.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("actual-career-audit-"+player.role.rawValue+".json"),options:.atomic)
            MatchRenderMetrics.mark("career.qa.completed")
            MatchRenderMetrics.exportLive(role:player.role.rawValue+"-actual-session-\(Int(ProcessInfo.processInfo.systemUptime*1000))")
            if ProcessInfo.processInfo.arguments.contains("-qa-keep-awake") {try? await Task.sleep(for:.seconds(300))}
            let args=ProcessInfo.processInfo.arguments
            if let index=args.firstIndex(of:"-qa-endurance-seconds") {
                guard args.indices.contains(index+1),let seconds=Int(args[index+1]),(60...3600).contains(seconds) else {
                    throw NSError(domain:"BM.QA",code:7,userInfo:[NSLocalizedDescriptionKey:"유효한 장시간 QA 길이가 필요합니다."])
                }
                try await runEnduranceQA(record:record,seconds:seconds)
            }
        } catch {self.error=error.localizedDescription}
    }
    @MainActor private func runEnduranceQA(record:CareerMatchRecord,seconds:Int) async throws {
        let saved=try record.snapshot(),payload=record.payload,revision=record.revision,fatigue=player.fatigue,date=player.gameDate
        let fields=saved.fieldPlays ?? [],homers=saved.homeRuns ?? []
        guard !fields.isEmpty || !homers.isEmpty else {throw NSError(domain:"BM.QA",code:8)}
        let session=try LiveCareerQA.storeURL(arguments:ProcessInfo.processInfo.arguments,bundleID:Bundle.main.bundleIdentifier).lastPathComponent
        let role=player.role.rawValue,log=try CareerEnduranceLog(role:role,session:session,seconds:seconds)
        let oldIdle=UIApplication.shared.isIdleTimerDisabled,oldBattery=UIDevice.current.isBatteryMonitoringEnabled
        UIApplication.shared.isIdleTimerDisabled=true;UIDevice.current.isBatteryMonitoringEnabled=true
        defer {UIApplication.shared.isIdleTimerDisabled=oldIdle;UIDevice.current.isBatteryMonitoringEnabled=oldBattery;log.close()}
        var clip=0
        while log.elapsed<Double(seconds),!Task.isCancelled {
            try log.sample(inplay:presenting,clip:clip)
            if ProcessInfo.processInfo.thermalState == .critical {log.reason="thermal-critical";break}
            guard liveQAWindowActive else {try await Task.sleep(for:.seconds(1));continue}
            MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true
            let marker="qa.endurance.\(role).\(clip)"
            MatchRenderMetrics.mark(marker+".begin")
            visualSnapshot=saved;fieldResolved=false;presenting=true
            let item=clip%(fields.count+homers.count)
            if item<fields.count {replay=fields[item]} else {homeRunReplay=homers[item-fields.count]}
            while presenting,log.elapsed<Double(seconds),!Task.isCancelled {
                try log.sample(inplay:true,clip:clip)
                if fieldResolved && (replay?.pitchEvent != nil || replay?.runningEvent != nil || replay?.review != nil || homeRunReplay?.review != nil) {
                    try await Task.sleep(for:.seconds(DeliveryPresentation.receipt(reduced:reduced,match:true)))
                    finishPitchEventPresentation()
                    homeRunReplay=nil
                }
                try await Task.sleep(for:.milliseconds(100))
            }
            let resolved=MatchRenderMetrics.lifecycle.contains {$0.name=="career.inplay.resolved"}
            if presenting {cancelInput();try await Task.sleep(for:.milliseconds(100))}
            MatchRenderMetrics.mark(marker+".end")
            MatchRenderMetrics.exportLive(role:role+"-endurance-clip-\(clip)-\(Int(ProcessInfo.processInfo.systemUptime*1000))")
            log.clips.append(.init(index:clip,at:ProcessInfo.processInfo.systemUptime,resolved:resolved))
            clip+=1
            try await Task.sleep(for:.milliseconds(250))
        }
        try Task.checkCancellation()
        let unchanged=record.payload==payload && record.revision==revision && player.fatigue==fatigue && player.gameDate==date
        let reopened=try CareerMatchStore.start(player:player,state:calendar,in:context)
        let count=try context.fetch(FetchDescriptor<CareerMatchRecord>()).filter {$0.playerID==player.id}.count
        try log.finish(inplay:false,clip:clip,unchanged:unchanged && reopened.id==record.id && reopened.payload==payload && count==1)
    }
    #endif
    private var preparesFieldMotion:Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("-match-render-baseline")
        #else
        true
        #endif
    }
    private var fieldCoversArena:Bool {replay != nil || homeRunReplay != nil}
    private var inputLocked: Bool { displaySnapshot.match?.canContinueWeatherCPU == true || displaySnapshot.match?.weatherInputAllowed == false || weatherSaving || displaySnapshot.match?.continuationInputAllowed == false || !fieldAssetsReady || clock.running || presenting || committing || retrySave != nil || runningSaving || runningRetry != nil }
    private var opponentSide: OpponentBatterSide { (visualSnapshot ?? displaySnapshot.match)?.opponentBatterSide ?? .right }
    private var displayedBatterTurn: String? {
        guard let match=visualSnapshot ?? displaySnapshot.match else {return nil}
        return "\(match.half):\(match.half%2 == 0 ? match.awayOrder:match.homeOrder)"
    }
    private var stadium: StadiumIdentity {
        let snapshot = displaySnapshot.match
        let ownID = presentationTeamID ?? player.schoolID
        return StadiumIdentity(homeTeamID: snapshot?.playerRecords?.home.teamID ?? (snapshot?.isHome == true ? ownID : record?.opponentID ?? ownID))
    }
    private var commonFieldLayout:InplayFieldLayout {InplayStadiumArt.layout(for:stadium)}
    private var renderAppearance: PlayerAppearance {
        let match = displaySnapshot.match
        let fixedTeam = match.flatMap { $0.isHome ? $0.playerRecords?.home.teamID : $0.playerRecords?.away.teamID }
        var appearance = player.appearance.wearing(teamID: fixedTeam ?? presentationTeamID ?? player.schoolID, away: match?.isHome == false)
        appearance.opponentUniformTeamID = match.flatMap { $0.isHome ? $0.playerRecords?.away.teamID : $0.playerRecords?.home.teamID } ?? record?.opponentID
        return appearance
    }
    private func highlightPosition(_ match: CareerMatch) -> String? {
        if historyRecordKey == nil { return player.role == .pitcher ? "P" : player.positionRaw }
        guard match.appearance else { return nil }
        if match.role == PlayerRole.pitcher.rawValue { return "P" }
        let team = match.isHome ? match.playerRecords?.home : match.playerRecords?.away
        return match.fieldStats?.position ?? team?.batting.first { $0.id == player.id.uuidString }?.position
    }
    private var opponentID: String? {
        (visualSnapshot ?? displaySnapshot.match).flatMap { liveOpponentID($0) }
    }
    private var teammateBatterID: String? {
        (visualSnapshot ?? displaySnapshot.match).flatMap { InplayIdentity.teammateAtPlate(in: $0) }
    }
    private var displayedOpponentID: String? {
        teammateBatterID == nil ? opponentID : (visualSnapshot ?? displaySnapshot.match)?.opponentPitcher?.id
    }
    private func configureScene() {
        let look = renderAppearance
        let snapshot = visualSnapshot ?? displaySnapshot.match
        let teammate = teammateBatterID.map { InplayIdentity.teammate($0, wearing: look) }
        let rival = displayedOpponentID
        let pitcherID = player.role == .pitcher ? player.id.uuidString : rival
        let batterID = player.role == .pitcher ? rival : (teammate?.id ?? player.id.uuidString)
        let opponent = player.role == .pitcher
            ? InplayColors(InplayIdentity.opposingBatter(rival, teamID: look.opponentUniformTeamID, away: !look.uniformAway).appearance)
            : rival.map { InplayColors(InplayIdentity.career($0, teamID: look.opponentUniformTeamID ?? "").appearance) }
        let cast = snapshot.map {
            InplayCast.career($0, half: $0.half, order: $0.half.isMultiple(of: 2) ? $0.awayOrder : $0.homeOrder,
                              runners: [], own: look, number: player.jerseyNumber, live: true)
        } ?? InplayCast()
        scene.configure(hand: player.throwingHandRaw, kit: player.kit, role: player.role, appearance: look,
                        jerseyNumber: player.jerseyNumber, batterSide: opponentSide, opponent: opponent, cast: cast,
                        teammateBatter: teammate,
                        pitchingForm: .pitching(pitcherID), battingForm: .batting(batterID),
                        pitchingFinish: InplayForm.pitchingFinish(pitcherID),
                        battingFinish: InplayForm.battingFinish(batterID))
        scene.enableLivePitch(reduced: reduced)
        scene.setStadium(stadium)
        scene.setStadiumBoard(stadiumBoardContent)
        updatePitchRunners()
    }
    private func updatePitchRunners() {
        // 연출이 끝나기 전에는 다음 반이닝의 주자를 미리 보여주지 않는다.
        guard !presenting, let match = displaySnapshot.match else { return }
        scene.setOnDeck(.career(match, own: renderAppearance, number: player.jerseyNumber))
        let placement = match.extraInnings?.placements.first { $0.half == match.half }
        let automatic = !match.completed && placement != nil && placement?.token == match.playerRecords?.earned?.runners[1]?.token
        scene.pitchSituation = match.completed ? .empty : PitchSituation(
            first: match.bases[0], second: match.bases[1] || automatic, third: match.bases[2], outs: match.outs)
        for base in 1...3 {
            let occupied = !match.completed && (match.bases[base - 1] || (base == 2 && automatic))
            scene.setLead(occupied ? match.runnerProfiles?[base - 1] : nil, base: base,
                          battingOwn: match.offense, appearance: renderAppearance, number: player.jerseyNumber,
                          reserved: base == 1 && match.running?.reservation != nil)
        }
    }
    private func prepareFieldAssets() {
        fieldAssetsTask?.cancel()
        let token=UUID(),venue=stadium
        fieldAssetsToken=token;fieldAssetsReady=false
        fieldAssetsTask=Task {@MainActor in
            _ = await InplayStadiumArt.prewarm(venue,layout:commonFieldLayout)
            guard fieldAssetsToken==token,!Task.isCancelled else {return}
            fieldAssetsReady=true;fieldAssetsTask=nil
        }
    }
    private func cancelFieldAssets() {
        fieldAssetsToken=nil;fieldAssetsTask?.cancel();fieldAssetsTask=nil;fieldAssetsReady=false
    }
    private func load() {
        do {
            let saved: CareerMatchRecord
            if let key = historyRecordKey {
                let owner = player.id
                let request = FetchDescriptor<CareerMatchRecord>(predicate: #Predicate {
                    $0.key == key && $0.playerID == owner && $0.completed
                })
                guard let history = try context.fetch(request).first else { throw MatchError.invalidRecord }
                saved = history
            } else if let assessmentID {
                saved = try GoalSpecialStore.displayRecord(player: player, calendar: calendar, id: assessmentID, in: context)
            } else {
                saved = try CareerMatchStore.start(player: player, state: calendar, in: context)
            }
            let match=try displaySnapshot.refresh(saved)
            record = saved
            if qaLoadedReadState.isEmpty { qaLoadedReadState = qaReopenState ?? [:] }
            recordRunningLifecycle("record-loaded")
            // 같은 경기의 소속은 공마다 바뀌지 않는다. 옛 원장만 입장 시 과거 소속을 조회한다.
            presentationTeamID=(match.isHome ? match.playerRecords?.home.teamID:match.playerRecords?.away.teamID)
                ?? (try? calendar.teamID(for:player,on:GameDate(saved.gameDate))) ?? player.schoolID
            if historyRecordKey == nil, pitchCode.isEmpty {
                pitchCode = try PitchSelectionStore.resolve(player: player, available: Set(try saved.snapshot().mastery.keys))
            }
        } catch { self.error = error.localizedDescription }
    }
    private func continueBench() {
        guard !inputLocked, let record else {return}
        do {
            try CareerMatchStore.benchOpportunity(player:player,state:calendar,record:record,revision:record.revision,reserve:false,in:context)
            _ = try displaySnapshot.refresh(record);cancelInput();scene.cancelDelivery();automaticBoundary=nil
        } catch {self.error=error.localizedDescription}
    }
    private var weatherReadsOpen: Bool {
        weatherNotice || runnerDetails != nil || gameDetailsSnapshot != nil || gameHistory != nil || substitutionJournal != nil
            || catchComparison != nil || showingResumeRoster || showingBench || showControlGuide || confirmAutomatic || lastPitchReceipt != nil
    }
    private var weatherEntryKey: String? {
        guard historyRecordKey == nil, assessmentID == nil, scenePhase == .active, !presenting, !fieldCoversArena,
              let record, let stop = displaySnapshot.match?.weather?.pending else { return nil }
        return record.key + "/weather/" + String(stop.id)
    }
    private var weatherTimerKey: String? {
        guard let key = weatherEntryKey, !weatherReadsOpen, selectedRunner == nil, !weatherSaving, fieldAssetsReady,
              displaySnapshot.match?.weather?.pending?.noticeSeen == true,
              displaySnapshot.match?.weatherSameDayEligible == true, !reduced, !runningVoiceOver else { return nil }
        return key
    }
    private func prepareWeatherPresentation() {
        guard let key = weatherEntryKey, key != weatherSessionKey, let stop = displaySnapshot.match?.weather?.pending else { return }
        weatherSessionKey = key; weatherWait = MatchWeatherWait()
        if stop.noticeSeen || reduced || runningVoiceOver { weatherWait.skip() }
        if stop.noticeSeen { weatherAnnounced = key }
        else { weatherNoticeEvent = stop; weatherNotice = true }
    }
    private func announceWeatherReady() {
        guard let key = weatherEntryKey, key != weatherAnnounced, weatherWait.remaining <= 0 else { return }
        weatherAnnounced = key
        UIAccessibility.post(notification: .announcement, argument: "재개 가능 · 경기 재개 버튼을 눌러 주세요.")
    }
    private func performWeather(resume: Bool) {
        guard !weatherSaving, let record, let match = displaySnapshot.match else { return }
        if !resume, weatherNoticeEvent?.resumed == true { return }
        guard let stop = match.weather?.pending else { return }
        guard !resume || weatherWait.remaining <= 0 || reduced || runningVoiceOver else { return }
        weatherSaving = true
        defer { weatherSaving = false }
        do {
            try CareerMatchStore.weatherAction(player: player, state: calendar, record: record,
                revision: record.revision, event: stop.id, resume: resume, in: context)
            _ = try displaySnapshot.refresh(record); error = nil
            if resume { runningCountdown = 5; weatherInputFocused = runningVoiceOver }
            else if weatherWait.remaining <= 0 { announceWeatherReady() }
        } catch { self.error = error.localizedDescription }
    }
    private func selectPitch(_ next: String) {
        guard !inputLocked, let match = displaySnapshot.match, !match.benchWindow, match.ownBenchExit == nil, match.mastery[next] != nil else { return }
        do {
            if assessmentID == nil { try PitchSelectionStore.select(next, player: player, in: context) }
            pitchCode = next; pitchTarget = nil
        } catch { self.error = error.localizedDescription }
    }
    /// 같은 저장 revision을 비교할 QA 계측이다. 실제 화면 배치·진행에는 사용하지 않는다.
    private var qaReopenState: [String: String]? {
        #if DEBUG
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
              ProcessInfo.processInfo.arguments.contains("-qa-reopen-audit"),
              let record, let match = displaySnapshot.match else { return nil }
        return ["revision":String(record.revision),
            "payloadSHA256":SHA256.hash(data:record.payload).map {String(format:"%02x",$0)}.joined(),
            "balls":String(match.balls),"strikes":String(match.strikes),"outs":String(match.outs),
            "half":String(match.half),"awayScore":String(match.awayScore),"homeScore":String(match.homeScore),
            "pitchCount":String(match.pitchLog?.pitches.count ?? -1)]
        #else
        return nil
        #endif
    }
    private var qaReopenReadValue: String {
        guard let current = qaReopenState,
              let data = try? JSONSerialization.data(withJSONObject:["loaded":qaLoadedReadState,"current":current], options:.sortedKeys),
              let value = String(data:data,encoding:.utf8) else { return "" }
        return value
    }

    /// QA 앱에서만 실제 주루 시계·화면 상태를 남긴다. 일반 앱과 판정에는 사용하지 않는다.
    private func recordRunningLifecycle(_ event: String) {
        #if DEBUG
        let args=ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",args.contains("-qa-running-lifecycle"),
              let index=args.firstIndex(of:"-qa-session"),args.indices.contains(index+1),
              let session=UUID(uuidString:args[index+1]),let record,let match=displaySnapshot.match else {return}
        let visible = arrivedSnapshot ?? visualSnapshot ?? match
        var row:[String:Any] = ["event":event,"uptime":ProcessInfo.processInfo.systemUptime,
            "balls":match.balls,"strikes":match.strikes,"outs":match.outs,"half":match.half,
            "awayScore":match.awayScore,"homeScore":match.homeScore,
            "visibleBalls":visible.balls,"visibleStrikes":visible.strikes,"visibleOuts":visible.outs,
            "visibleAwayScore":visible.awayScore,"visibleHomeScore":visible.homeScore,
            "presenting":presenting,"fieldResolved":fieldResolved,
            "phase":String(describing:scenePhase),"voiceOver":runningVoiceOver,"countdown":runningCountdown,
            "revision":record.revision,"pitchCount":match.pitchLog?.pitches.count ?? -1,
            "runningReady":match.canPrepareRunning,"timerAllowed":runningTimerToken != nil,
            "reserved":match.running?.reservation != nil]
        if let state = qaReopenState { row["storedState"] = state }
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("p08-lifecycle-"+session.uuidString+".jsonl")
        if let encoded=try? JSONSerialization.data(withJSONObject:row,options:.sortedKeys) {
            var data=(try? Data(contentsOf:url)) ?? Data();data.append(encoded);data.append(0x0A)
            try? data.write(to:url,options:.atomic)
        }
        #endif
    }
    private var runningTimerToken: String? {
        guard historyRecordKey == nil, assessmentID == nil, scenePhase == .active, !runningVoiceOver,
              !inputLocked, runnerDetails == nil, selectedRunner == nil, gameDetailsSnapshot == nil, gameHistory == nil,
              substitutionJournal == nil, catchComparison == nil, !showingResumeRoster, !showingBench, !showControlGuide, !confirmAutomatic,
              lastPitchReceipt == nil, activeHighlights == nil, displaySnapshot.match?.canPrepareRunning == true,
              let record else { return nil }
        return record.key + "/running/" + String(record.revision)
    }
    /// 예약 저장 실패는 원래 revision으로만 다시 시도한다. 타격·투구 입력으로 대체하지 않는다.
    private func performRunning(reserve: Bool? = nil, pickoff: Bool = false, retry: RunningRetry? = nil, expectedRevision: Int? = nil) {
        guard !runningSaving, !presenting, !committing, attempt == nil, let record else { return }
        if let expectedRevision, record.revision != expectedRevision { return }
        let command = retry ?? RunningRetry(reserve: reserve, pickoff: pickoff, revision: record.revision)
        runningSaving = true
        defer { runningSaving = false }
        do {
            let committed = try CareerMatchStore.running(player: player, state: calendar, record: record,
                revision: command.revision, reserve: command.reserve, pickoff: command.pickoff, in: context)
            let updated = try displaySnapshot.refresh(record, committed: committed)
            recordRunningLifecycle(command.reserve == nil ? "running-advanced":"reservation-saved")
            runningRetry = nil; error = nil; runningCountdown = 5
            if let event = MatchRunningEvent.committedAction(previous: committed.previous, updated: updated) {
                openRunningEvent(event, match: updated)
            } else {
                scene.cancelDelivery()
                updatePitchRunners()
            }
        } catch {
            runningRetry = command
            self.error = error.localizedDescription
        }
    }
    private func openRunningEvent(_ event: MatchRunningEvent, match: CareerMatch) {
        scene.cancelDelivery()
        activePitchEvent = nil; activeRunningEvent = event
        visualSnapshot = event.before.displayMatch(match); presenting = true; fieldResolved = false
        arrivedSnapshot = nil; judgment = nil; fieldHandoff = nil
        replay = event.play; liveReplayPass += 1
    }
    private func runningControls(_ match: CareerMatch) -> some View {
        let revision = record?.revision
        return MatchRunningPreparationBar(selected: match.running?.reservation != nil, countdown: runningCountdown,
            paused: runningVoiceOver, locked: inputLocked,
            reserve: { performRunning(reserve: match.running?.reservation == nil, expectedRevision: revision) }, next: { performRunning(expectedRevision: revision) })
    }

    private func begin() {
        guard fieldAssetsReady else {return}
        #if DEBUG
        if livePerformanceQA {MatchRenderMetrics.mark(player.role == .pitcher ? "career.input.pitch":"career.input."+battingAction.rawValue)}
        #endif
        guard !presenting, !committing, attempt == nil, retrySave == nil, let record, let match = try? displaySnapshot.refresh(record), !match.completed, !match.benchWindow, match.ownBenchExit == nil, match.continuationInputAllowed, match.weatherInputAllowed, player.role != .pitcher || match.ownPitcherActive else { return }
        if match.canPrepareRunning { return }
        if match.coachPickoff { performRunning(pickoff: true); return }
        automaticBoundary = nil
        let input: MatchInput = player.role == .pitcher ? .pitch : battingAction
        let actualCode=match.deliveryPitchCode(requested:pitchCode)
        let delivery = match.delivery(pitchCode: actualCode)
        let target = player.role == .pitcher ? pitchTarget ?? PitchTarget(x: delivery.x, y: delivery.y) : nil
        let prevalidation = player.role == .batter && assessmentID == nil && usesAsyncCommit
            ? CareerMatchStore.prevalidateManual(record: record) : nil
        attempt = Attempt(revision: record.revision, input: input, pitchCode: actualCode,
                          pitchTarget: target, prevalidation: prevalidation)
        let flight = PitchFlightPresentation(delivery: delivery)
        let timeline = MatchInputTimeline(windup: player.role == .batter ? MatchDelivery.windup : 0,
                                          duration: player.role == .batter ? flight.battingDuration : 1.8)
        if player.role == .batter {
            battingGuideSeen = true
            scene.cancelDelivery()
            _ = scene.demonstrate(reduceMotion: reduced, flightDuration: flight.flightDuration, x: delivery.x, y: delivery.y, pitchCode: actualCode, inputTimeline: timeline)
            if input == .watch { scene.awaitBatDecision(action: input.rawValue, reduced: reduced) }
        } else {
            scene.preparePitch(timeline: timeline)
        }
        if player.role == .pitcher { scene.preparePitch(phase: 0, reduced: reduced) }
        clock.start(timeline: timeline) { resolve(timeout: true) }
    }
    private func resolve(timeout: Bool = false) {
        guard let attempt else { return }
        let control = player.role == .pitcher ? ManualMatchInput(release: timeout ? 0 : clock.phase, pitchTarget: attempt.pitchTarget)
            : ManualMatchInput(x: aimX, y: aimY, timing: timeout || attempt.input == .watch ? nil : clock.currentPhase)
        self.attempt = nil; clock.stop()
        commit(PendingSave(attempt: attempt, control: control))
    }
    private func commit(_ pending: PendingSave) {
        guard !committing,let record else { pending.attempt.prevalidation?.cancel(); return }
        guard !record.completed, record.revision == pending.attempt.revision else {
            pending.attempt.prevalidation?.cancel()
            retrySave = nil
            return
        }
        let id=UUID();commitID=id
        if player.role == .batter {
            // An expired batting input has no timing. Hold the take until the saved result arrives.
            scene.awaitBatDecision(action: pending.control.timing == nil ? "watch" : pending.attempt.input.rawValue,
                                   reduced: reduced)
        }
        commitTask=Task { @MainActor in
            defer {if commitID == id {commitID=nil;commitTask=nil}}
            do {
                #if DEBUG
                if livePerformanceQA {MatchRenderMetrics.mark("career.commitBegin")}
                #endif
                let previous:CareerMatch,updated:CareerMatch
                if assessmentID == nil && usesAsyncCommit {
                    let prepared=try await CareerMatchStore.prepareManual(player:player,state:calendar,record:record,
                        revision:pending.attempt.revision,input:pending.attempt.input,pitchCode:pending.attempt.pitchCode,
                        control:pending.control,prevalidation:pending.attempt.prevalidation)
                    try Task.checkCancellation()
                    guard commitID == id else {throw CancellationError()}
                    #if DEBUG
                    if livePerformanceQA, player.role == .batter,
                       ProcessInfo.processInfo.arguments.contains("-qa-def019-shift-save") {
                        MatchRenderMetrics.mark("career.store.qaShiftBegin")
                        try await Task.sleep(for: .milliseconds(50))
                        guard commitID == id else { throw CancellationError() }
                    }
                    #endif
                    let committed=try CareerMatchStore.commitManual(prepared,player:player,state:calendar,record:record,in:context)
                    #if DEBUG
                    MatchRenderMetrics.mark("career.store.displayPublishBegin")
                    #endif
                    previous=committed.previous;updated=try displaySnapshot.refresh(record,committed:committed)
                } else {
                    previous=try record.snapshot()
                    try persist(record,revision:pending.attempt.revision,input:pending.attempt.input,pitchCode:pending.attempt.pitchCode,control:pending.control)
                    updated=try displaySnapshot.refresh(record)
                }
                retrySave=nil
                #if DEBUG
                if livePerformanceQA {MatchRenderMetrics.mark("career.commitEnd")}
                #endif
                let added=Array((updated.fieldPlays ?? []).dropFirst(previous.fieldPlays?.count ?? 0))
                let homeRun=Array((updated.homeRuns ?? []).dropFirst(previous.homeRuns?.count ?? 0)).first {
                    $0.half == previous.half && $0.order == (previous.half%2 == 1 ? previous.homeOrder:previous.awayOrder) && pending.attempt.input != .watch
                }
                if let event = MatchRunningEvent.committedAction(previous: previous, updated: updated) {
                    openRunningEvent(event, match: updated)
                    return
                }
                let pitchEvent = updated.lastManual?.pitchEventSequence.flatMap { sequence in
                    updated.pitchEvents?.events.first { $0.sequence == sequence && $0.direct }
                }
                let walk = pitchEvent == nil ? WalkAdvance.manual(before: previous, after: updated) : nil
                let fieldPlay=homeRun == nil && walk == nil ? pitchEvent?.play ?? added.first { $0.ownBatter || $0.ownParticipation || (player.role == .pitcher && $0.half == previous.half) } : nil
                nextAtPlate = nil
                inningTurn = nil
                if !reduced, !runningVoiceOver, pitchEvent == nil, fieldPlay?.review == nil,
                   fieldPlay?.runningEvent == nil, homeRun == nil {
                    inningTurn = InningTurn.career(before: previous, after: updated, play: fieldPlay,
                                                   own: renderAppearance, number: player.jerseyNumber)
                }
                if !reduced, !runningVoiceOver, pitchEvent == nil,
                   walk != nil || (fieldPlay?.half == previous.half && fieldPlay?.order == previous.benchOrder
                        && fieldPlay?.review == nil && fieldPlay?.runningEvent == nil)
                        || (homeRun != nil && homeRun?.review == nil) {
                    nextAtPlate = PlateChange.careerSuccessor(before: previous, after: updated, own: renderAppearance,
                                                            number: player.jerseyNumber, name: player.name)
                }
                activePitchEvent = pitchEvent
                fieldPreparation?.cancel();fieldPreparation=nil
                let inplay=homeRun.map {InplayReplay.homeRun($0)} ?? fieldPlay.map {InplayReplay.field($0)}
                liveCutEventID = inplay?.eventID
                if let inplay {
                    let fielding:Bool
                    switch inplay {case .field(let p):fielding=(p.half%2 == 0) == previous.isHome
                    case .homeRun(let h):fielding=(h.half%2 == 0) == previous.isHome}
                    fieldPreparation=FieldReplayPreparation(replay:inplay,sprites:FieldReplaySprites(appearance:renderAppearance,
                        jerseyNumber:player.jerseyNumber,ownPosition:player.role == .pitcher ? "P":player.positionRaw,
                        throwingHand:player.throwingHandRaw,ownTeamFielding:fielding,
                        cast: .replay(inplay, in: updated, own: renderAppearance, number: player.jerseyNumber)),layout:commonFieldLayout)
                }
                if let result = updated.lastManual {
                    visualSnapshot = previous; presenting = true; judgment = nil; arrivedSnapshot = nil
                    let showCall: @MainActor () -> Void = {
                        #if DEBUG
                        if livePerformanceQA {MatchRenderMetrics.mark("career.ballArrival")}
                        #endif
                        if let homeRun {
                            var handoff=scene.fieldHandoff;handoff?.sourceFrame=arenaFrame;fieldHandoff=handoff
                            fieldResolved=false;homeRunReplay=homeRun
                        } else if let fieldPlay {
                            fieldResolved=false
                            if fieldPlay.pitchEvent != nil {
                                // 포구 실패를 먼저 보여주고, 저장된 주자의 출발 시점에만 카메라를 전환한다.
                                let started = ProcessInfo.processInfo.systemUptime
                                let departure = fieldPlay.runners.flatMap { runner in
                                    zip(runner.nodes, runner.nodes.dropFirst()).filter { $0.point != $1.point }.map { $0.0.at }
                                }.min() ?? 0
                                judgment = result
                                pitchCameraTask?.cancel()
                                pitchCameraTask = Task { @MainActor in
                                    do { try await Task.sleep(for: .seconds(departure)) } catch { return }
                                    guard presenting, activePitchEvent?.id == pitchEvent?.id else { return }
                                    judgment = nil
                                    fieldHandoff = FieldContactHandoff(startedAt: started, cutAt: ProcessInfo.processInfo.systemUptime,
                                        sourcePoint: CGPoint(x: 0.5, y: 0.7), sourceFrame: arenaFrame)
                                    replay = fieldPlay
                                }
                            } else {
                                var handoff=scene.fieldHandoff;handoff?.sourceFrame=arenaFrame;fieldHandoff=handoff
                                replay=fieldPlay
                            }
                        } else {
                            let announce: @MainActor () -> Void = {
                                judgment = result
                                if result.outcome == "삼진", pitchEvent == nil, !reduced, !runningVoiceOver,
                                   let change = PlateChange.career(before: previous, after: updated, current: pitchBatter(previous),
                                                                   own: renderAppearance, number: player.jerseyNumber, name: player.name) {
                                    plateChange = (change, ProcessInfo.processInfo.systemUptime)
                                }
                                if let advance = walk, !reduced, !runningVoiceOver {
                                    var shown = previous
                                    shown.balls = 0
                                    shown.strikes = 0
                                    arrivedSnapshot = shown
                                    walkPlayback = (advance, ProcessInfo.processInfo.systemUptime)
                                } else {
                                    arrivedSnapshot = pitchEvent.map { $0.after.displayMatch(updated) } ?? updated
                                }
                                pulse = MatchPresentation.countPulse(result.outcome)
                                pulseAt = Date()
                                GameSound.shared.announce(outcome: result.outcome)
                            }
                            if let flight = scene.followFoul(onLanding: announce) {
                                foulFollow = flight
                            } else {
                                announce()
                            }
                        }
                    }
                    let showResult: @MainActor () -> Void = {
                        guard fieldPlay == nil && homeRun == nil else {return}
                        walkPlayback = nil
                        plateChange = nil
                        foulFollow = nil
                        judgment = nil;presenting = false; visualSnapshot = nil; arrivedSnapshot = nil; activePitchEvent = nil
                    }
                    let contact=fieldPlay.flatMap { $0.pitchEvent == nil && FieldContactPresentation.matches($0,previous:previous,action:result.action) ? $0:nil}
                    if player.role == .pitcher {
                        let started = scene.demonstrate(reduceMotion: reduced, flightDuration: PitchFlightPresentation(delivery: previous.delivery(pitchCode: result.pitchCode)).flightDuration,
                                              x: result.x, y: result.y, pitchCode: result.pitchCode ?? "four-seam",
                                              outcome: pitchEvent?.kind == .foulBunt ? "파울" : fieldPlay == nil || pitchEvent != nil ? result.outcome : "안타", preparedRelease: true, matchJudgment: true, fieldPlay:contact, homeRun:homeRun, pitchEvent:pitchEvent, onArrival: showCall, completion: showResult)
                        if !started { showCall(); showResult() }
                    } else {
                        // Saved fair contact drives the barrel motion; localized multi-base labels are not contact flags.
                        scene.finishBat(action: result.action, outcome: pitchEvent?.kind == .foulBunt ? "파울" : walk == nil && added.contains(where: \.ownBatter) ? "안타" : result.outcome,
                                        reduced: reduced, matchJudgment: true, fieldPlay:contact, homeRun:homeRun, pitchEvent:pitchEvent, onArrival: showCall, completion: showResult)
                    }
                }
            } catch is CancellationError {
                // 떠난 화면의 계산 결과는 저장하거나 표시하지 않는다.
            } catch {retrySave=pending;self.error=error.localizedDescription;scene.cancelDelivery()}
        }
    }
    private func finishPitchEventPresentation() {
        liveCutEventID = nil; instant = nil
        pitchCameraTask?.cancel(); pitchCameraTask = nil
        replay = nil; fieldHandoff = nil; presenting = false
        visualSnapshot = nil; arrivedSnapshot = nil; fieldResolved = false; activePitchEvent = nil; activeRunningEvent = nil
        recordRunningLifecycle("presentation-finished")
    }
    private func cancelInput() {
        liveCutEventID = nil; instant = nil
        nextAtPlate = nil
        inningTurn = nil
        walkPlayback = nil
        plateChange = nil
        foulFollow = nil
        pitchCameraTask?.cancel(); pitchCameraTask = nil; activePitchEvent = nil; activeRunningEvent = nil
        fieldPreparation?.cancel();fieldPreparation=nil
        commitTask?.cancel();commitTask=nil;commitID=nil
        attempt?.prevalidation?.cancel()
        retrySave?.attempt.prevalidation?.cancel()
        clock.stop(); pitchTarget = nil; battingSwipe = nil; battingGestureRevision = nil; attempt = nil; judgment = nil; arrivedSnapshot = nil; presenting = false; visualSnapshot = nil; replay=nil;homeRunReplay=nil;fieldHandoff=nil;fieldResolved=false;pulse = nil; scene.cancelDelivery()
    }
    private func persist(_ record:CareerMatchRecord,revision:Int,input:MatchInput,pitchCode:String?,control:ManualMatchInput?) throws {
        if let assessmentID {
            let updated=try GoalSpecialStore.advancePlay(player:player,calendar:calendar,id:assessmentID,revision:revision,input:input,pitchCode:pitchCode,control:control,in:context)
            guard let game=updated.currentGame else {throw MatchError.invalidRecord}
            record.payload=try JSONEncoder().encode(game);record.revision=updated.calendarRevision;record.completed=game.completed
        } else {
            try CareerMatchStore.advance(player:player,state:calendar,record:record,revision:revision,input:input,pitchCode:pitchCode,control:control,in:context)
        }
    }
    private func assessmentResults(_ match:CareerMatch) -> some View {
        GamePanel(title:"ASSESSMENT · 평가 경기 저장",onBoard:true,contentSpacing:12) {
            Text("평가 경기 완료 · "+(match.scoutingPerformance?.inputs?.mode.label ?? "입력 미확인")).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("assessmentGameCompleted")
            Text(player.role == .batter
                 ? "\(match.line.plateAppearances)타석 · \(match.line.hits)안타 · \(match.line.homeRuns)홈런 · \(match.line.walks)볼넷"
                 : "\(match.line.pitchingOuts/3).\(match.line.pitchingOuts%3)이닝 · \(match.line.pitchingStrikeouts)탈삼진 · \(match.line.pitchingWalks)볼넷").font(.subheadline)
            Text("공식 경기/시즌 성적·XP·계약 표본에 합산하지 않습니다. 2경기 완료 시 하루 행동과 피로+8을 한 번 반영합니다.").font(.caption)
            Button("평가전 결과·다음 경기로") {dismiss()}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("assessmentReturn")
        }
    }
    private func advance(_ input: MatchInput) {
        guard !presenting, !committing, attempt == nil, retrySave == nil, let record else { return }
        do {
            try persist(record,revision:record.revision,input:input,pitchCode:pitchCode,control:nil)
            _ = try displaySnapshot.refresh(record)
            automaticBoundary = nil
            _ = scene.demonstrate(reduceMotion: reduced)
        } catch { self.error = error.localizedDescription }
    }
    private var canAdvanceToNextAppearance: Bool {
        assessmentID == nil && displaySnapshot.match?.canAdvanceToNextAppearance == true
    }
    private var nextAppearanceLabel: String {
        player.role == .pitcher ? "다음 내 등판 이닝까지" : "다음 내 타석까지"
    }
    private var automaticMessage: String {
        if assessmentID != nil {
            return "현재 평가 경기의 카운트·주자에서 이어서 진행합니다. 자동 입력을 구분해 평가전 원장에 저장합니다."
        }
        if record?.appearance == false {
            return "팀 경기 결과만 저장합니다."
        }
        if canAdvanceToNextAppearance {
            return player.role == .pitcher
                ? "다음 수비 이닝의 첫 투구 전에 멈춥니다. 투수 교체나 경기 종료가 먼저 오면 그 시점에 멈춥니다."
                : "현재 타석을 마치고 다음 내 타석의 첫 공 전에 멈춥니다. 다음 타석 전에 경기가 끝나면 결과를 저장합니다."
        }
        return "현재 카운트·주자에서 이어서 진행합니다. 실제 출전 성적과 피로를 반영하며 취소할 수 없습니다."
    }
    private func advanceToNextAppearance() {
        guard !inputLocked, attempt == nil, canAdvanceToNextAppearance, let record else { return }
        do {
            let stop = try CareerMatchStore.advanceToNextAppearance(
                player: player, state: calendar, record: record, revision: record.revision, in: context)
            let match = try displaySnapshot.refresh(record)
            cancelInput()
            switch stop {
            case .nextAppearance:
                automaticBoundary = player.role == .pitcher
                    ? "\(match.inningLabel) · 첫 투구 대기" : "\(match.inningLabel) · 내 타석 대기"
            case .benchWindow:
                automaticBoundary = "교체 요청 기회 · 다음 공 대기"
            case .weatherSuspended:
                automaticBoundary = "기상 중단 · 재개 명단 확인"
            case .pitcherReplaced, .gameCompleted:
                automaticBoundary = nil
            }
        } catch { self.error = error.localizedDescription }
    }
    @ViewBuilder private func controls(_ match: CareerMatch, compactPitcher: Bool = false) -> some View {
        if let automaticBoundary {
            Text(automaticBoundary).font(.caption.bold()).foregroundStyle(GameTheme.gold)
                .accessibilityIdentifier("gameAutomaticBoundary")
        }
        if !fieldAssetsReady {
            Text("경기장 준비 중…").font(.caption).accessibilityIdentifier("gameFieldAssetsPreparing")
        }
        // 실기기의 조작부 타입 생성 스택을 줄이되 기존 뷰 배치는 유지한다.
        if (match.weather?.pending != nil && match.weather?.needsCarry != true)
            || match.canContinueWeatherCPU || (match.continuation != nil && !match.continuationInputAllowed) {
            GameContentLayer { AnyView(weatherInputControls(match)) }
        } else {
            GameContentLayer { AnyView(activeInputControls(match, compactPitcher: compactPitcher)) }
        }
    }
    @ViewBuilder private func weatherInputControls(_ match:CareerMatch) -> some View {
        if let stop = match.weather?.pending, match.weather?.needsCarry != true {
            MatchWeatherResumeControls(ready: weatherWait.remaining <= 0 || reduced || runningVoiceOver,
                nextPitch: stop.nextPitch, saving: weatherSaving || !fieldAssetsReady, acknowledged: stop.noticeSeen,
                notice: { weatherNoticeEvent = stop; weatherNotice = true },
                skip: { weatherWait.skip(); announceWeatherReady() }, resume: { performWeather(resume: true) })
        } else if match.canContinueWeatherCPU {
            Button("팀 경기 계속") {
                guard let record, !presenting, !committing, !weatherSaving else { return }
                do {
                    try CareerMatchStore.continueWeatherCPU(player: player, state: calendar, record: record,
                        revision: record.revision, in: context)
                    _ = try displaySnapshot.refresh(record); weatherInputFocused = runningVoiceOver
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(MatchPixelButtonStyle(primary: true)).disabled(!fieldAssetsReady || committing || weatherSaving).accessibilityIdentifier("weatherContinueTeam")
                .accessibilityHint("동료·상대의 경기를 이어가고 내 조작 기회에서 기다립니다.")
        } else if let continuation = match.continuation, !match.continuationInputAllowed {
            Text(continuation.phase == .held ? "경기 보류 저장 완료" : match.ownBenchExit != nil ? "교체 완료 · 남은 경기 자동 진행 준비" : "당일 준비 확인 후 경기 재개")
                .font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
            if match.weather?.needsCarry == true {
                Text(continuation.resumeDate.map { "재개 예정 · " + $0 } ?? "적격자 확인 후 공통 빈 날 배정")
                    .font(.subheadline).accessibilityIdentifier("weatherCarryStatus")
                Button("재개 명단 확인") { showingResumeRoster = true }
                    .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("weatherCarryRoster")
            }
            if continuation.phase == .scheduled {
                Button("경기 재개") {
                    guard let record else { return }
                    do {
                        try CareerMatchStore.resume(player: player, state: calendar, record: record,
                            revision: record.revision, in: context)
                        _ = try displaySnapshot.refresh(record)
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(MatchPixelButtonStyle(primary: true))
                    .disabled(continuation.resumeDate != player.gameDate || (match.requiresResumePreparation && !calendar.hasAction(on: player.gameDate)) || committing || presenting)
                    .accessibilityIdentifier("resumeDeferredGame")
            }
        }
    }
    @ViewBuilder private func activeInputControls(_ match:CareerMatch,compactPitcher:Bool) -> some View {
        if let exit=match.ownBenchExit {
            MatchBenchExitReport(match:match,exit:exit)
            Button("남은 경기 자동 진행") {advance(.automatic)}
                .buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(inputLocked).accessibilityIdentifier("finishAfterBenchExit")
        } else if match.benchWindow {
            Text("교체 요청 기회 · 다음 공 대기").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
            HStack {
                Button("벤치·불펜") {showingBench=true}.buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("openBenchWaiting")
                Button("교체 없이 계속") {continueBench()}.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("continueBenchWindow")
            }.disabled(inputLocked)
        } else if let pending = runningRetry {
            Text("주루 입력을 저장하지 못했습니다.").font(.subheadline)
            Button("같은 주루 입력 다시 저장") { performRunning(retry: pending) }
                .buttonStyle(MatchPixelButtonStyle(primary: true)).accessibilityIdentifier("retryRunningInput")
        } else if match.canPrepareRunning {
            runningControls(match)
        } else if let pending = retrySave {
            Text("직전 입력을 저장하지 못했습니다.").font(.caption)
            Button("같은 입력 다시 저장") { commit(pending) }.buttonStyle(MatchPixelButtonStyle(primary: true)).accessibilityIdentifier("retryGameInput")
        } else if let change=match.ownPitcherChange {
            PitcherChangePanel(change:change,appearance:renderAppearance)
            Text("남겨 둔 주자의 실점은 경기 종료까지 확정됩니다.").font(.caption)
            Button("남은 경기 자동 진행") {advance(.automatic)}
                .buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(inputLocked).accessibilityIdentifier("finishAfterPitcherChange")
        } else if record?.appearance == true {
            GameContentLayer { AnyView(playerInputControls(match, compactPitcher: compactPitcher)) }
        }
    }
    private var trackingFoul: Bool { foulFollow != nil && judgment == nil }
    private var showingFoulBall: Bool {
        if foulFollow != nil { return true }
        guard let judgment, replay == nil, homeRunReplay == nil else { return false }
        if let event = activePitchEvent {
            return event.play == nil && (event.kind == .foul || event.kind == .foulBunt)
        }
        return judgment.outcome == "파울"
    }
    @ViewBuilder private func playerInputControls(_ match:CareerMatch,compactPitcher:Bool) -> some View {
            if player.role == .pitcher {
                let mastery = match.mastery[pitchCode] ?? 60
                let layout = compactPitcher ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 5))
                layout {
                    CareerMatchClockGauge(clock: clock, center: ManualMatchRules.releaseCenter,
                                     good: match.releaseGoodWidth(mastery: mastery),
                                     perfect: match.releasePerfectWidth(mastery: mastery), label: (replay != nil || homeRunReplay != nil) ? "수비·주루 진행 중" : presenting ? (judgment == nil ? (trackingFoul ? InplayFoulTrace.trackingLabel : "릴리스 확정 · 공 비행 중") : showingFoulBall ? "파울 · 타구 확인" : "포구 완료 · 판정 확인") : clock.running ? "팔 준비 중 · 노란 구간에 릴리스" : "릴리스 · 숙련도 \(mastery.formatted(.number.precision(.fractionLength(1))))")
                        .accessibilityIdentifier("releaseGauge")
                    Button((replay != nil || homeRunReplay != nil) ? "수비·주루 진행 중…" : presenting ? (judgment == nil ? (trackingFoul ? InplayFoulTrace.trackingProgress : "공 비행·포구 중…") : "판정 확인 중…") : clock.running ? "지금 릴리스" : "투구 준비") {
                        if clock.running { resolve() } else { begin() }
                    }.buttonStyle(MatchPixelButtonStyle(primary: true))
                        .frame(width: compactPitcher ? 136 : nil)
                        .disabled(!fieldAssetsReady || presenting || committing)
                        .accessibilityIdentifier(clock.running ? "gameRelease" : "gamePitch")
                        .accessibilityFocused($weatherInputFocused)
                }
            } else {
                CareerMatchClockGauge(clock: clock, center: MatchDelivery.contactPhase,
                                 good: ManualMatchRules.timingWidth(contact: match.contact) * match.executionFactor,
                                 perfect: 0.025, label: trackingFoul ? InplayFoulTrace.trackingLabel : presenting ? "공·수비 진행 중" : clock.running ? (battingAction == .watch ? "공을 지켜보는 중" : "화면 탭 · 지금 " + battingAction.label) : typeSize.isAccessibilitySize ? "방향 버튼 조준 · 투구 요청" : battingGuideSeen ? "화면 탭 · 투구 요청" : "스와이프 조준 · 투구 후 탭하여 타격", batting: true)
                    .accessibilityIdentifier("battingTimingGauge")
                if typeSize.isAccessibilitySize {
                    Button(trackingFoul ? InplayFoulTrace.trackingProgress : clock.running ? (battingAction == .watch ? "공 지켜보기" : "지금 " + battingAction.label) : "투구 요청") {
                        tapBattingField()
                    }.buttonStyle(MatchPixelButtonStyle(primary: true)).disabled(battingTouchLocked)
                        .accessibilityIdentifier("accessibleBattingInput")
                        .accessibilityFocused($weatherInputFocused)
                }
            }
    }
    private func teamNames(_ match: CareerMatch, record: CareerMatchRecord) -> (home: String, away: String) {
        let ownID = presentationTeamID ?? player.schoolID
        let ownName = assessmentID == nil ? CareerTeamDirectory.name(ownID, schools: schools) : "내 평가팀"
        let opponent = CareerTeamDirectory.name(record.opponentID, schools: schools)
        let home = match.playerRecords.map {CareerTeamDirectory.name($0.home.teamID, schools: schools)} ?? (match.isHome ? ownName : opponent)
        let away = match.playerRecords.map {CareerTeamDirectory.name($0.away.teamID, schools: schools)} ?? (match.isHome ? opponent : ownName)
        return (home, away)
    }
    /// 상단 HUD와 같은 표시 스냅샷을 쓴다. 진행 중인 공의 결과를 먼저 읽지 않는다.
    private var stadiumBoardContent:StadiumBoardContent? {
        guard historyRecordKey == nil,let record,let match=arrivedSnapshot ?? visualSnapshot ?? displaySnapshot.match else {return nil}
        let names=teamNames(match,record:record),ownID=presentationTeamID ?? player.schoolID
        let homeID=match.playerRecords?.home.teamID ?? (match.isHome ? ownID:record.opponentID)
        let awayID=match.playerRecords?.away.teamID ?? (match.isHome ? record.opponentID:ownID)
        return StadiumBoardContent(homeID:homeID,awayID:awayID,homeName:names.home,awayName:names.away,
            homeScore:match.homeScore,awayScore:match.awayScore,half:match.half,balls:match.balls,strikes:match.strikes,outs:match.outs,completed:match.completed)
    }
    private func broadcast(_ match: CareerMatch, record: CareerMatchRecord, inplay: MatchBroadcastBoard.Inplay? = nil) -> some View {
        let (home, away) = teamNames(match, record: record)
        return MatchBroadcastBoard(match: match, homeName: home, awayName: away, date: record.gameDate, schools: schools,
                                   pulse: pulse, pulseAt: pulseAt, stadium: stadium, inplay: inplay,
                                   trackingFoul: trackingFoul,
                                   onRunners: inplay == nil ? {
                                       guard (!inputLocked || match.weather?.pending != nil), !presenting, !weatherSaving, !fieldCoversArena else { return }
                                       runnerDetails = MatchRunnerDetails.current(match, careerName: player.name, homeName: home, awayName: away)
                                   } : nil,
                                   runnersEnabled: (!inputLocked || match.weather?.pending != nil) && !presenting && !weatherSaving && !fieldCoversArena,
                                   onResumeRoster: match.continuation != nil && !match.completed && inplay == nil
                                       && historyRecordKey == nil && assessmentID == nil && !presenting && !committing && !clock.running
                                       ? { showingResumeRoster = true } : nil).equatable()
    }
    private var battingTouchLocked: Bool { displaySnapshot.match?.weatherInputAllowed == false || displaySnapshot.match?.benchWindow == true || displaySnapshot.match?.ownBenchExit != nil || !fieldAssetsReady || retrySave != nil || presenting || record?.completed != false || record?.appearance != true }
    private func tapBattingField() {
        guard !battingTouchLocked else { return }
        if clock.running {
            if battingAction != .watch { resolve() }
        } else { begin() }
    }
    private func battingSurface(_ field: CGSize) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                // 큰 글자 화면의 세로 스크롤과 조준 드래그가 경쟁하지 않게 한다.
                Color.clear.contentShape(Rectangle()).onTapGesture { tapBattingField() }
            } else {
                Color.clear.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard !battingTouchLocked else { battingSwipe = nil; return }
                if battingGestureRevision == nil { battingGestureRevision = record?.revision }
                if battingSwipe == nil { battingSwipe = MatchBattingSwipe(x: aimX, y: aimY) }
                guard var swipe = battingSwipe else { return }
                let aim = swipe.move(value.translation, field: field)
                battingSwipe = swipe; aimX = aim.x; aimY = aim.y
            }.onEnded { value in
                defer { battingSwipe = nil; battingGestureRevision = nil }
                guard !battingTouchLocked, battingGestureRevision == record?.revision, var swipe = battingSwipe else { return }
                let aim = swipe.move(value.translation, field: field)
                aimX = aim.x; aimY = aim.y
                if swipe.isTap { tapBattingField() }
            })
            }
        }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(trackingFoul ? InplayFoulTrace.trackingLabel : clock.running ? (battingAction == .watch ? "공 지켜보기" : "지금 " + battingAction.label) : "경기장 · 투구 요청")
            .accessibilityValue("타격 포인트 가로 \(Int(aimX * 100)), 세로 \(Int(aimY * 100))")
            .accessibilityHint(typeSize.isAccessibilitySize ? "화면을 위아래로 쓸어 조작부로 이동합니다. 방향 버튼으로 조준하고 경기장이나 타격 버튼을 탭합니다." : "쓸어서 조준하고 탭하여 타격. 공 대기 중 탭하면 투구를 요청합니다.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tapBattingField() }
            .accessibilityAction(named: "왼쪽 조준") { if !battingTouchLocked { aimX = max(0, aimX - 0.1) } }
            .accessibilityAction(named: "오른쪽 조준") { if !battingTouchLocked { aimX = min(1, aimX + 0.1) } }
            .accessibilityAction(named: "위 조준") { if !battingTouchLocked { aimY = max(0, aimY - 0.1) } }
            .accessibilityAction(named: "아래 조준") { if !battingTouchLocked { aimY = min(1, aimY + 0.1) } }
            .accessibilityIdentifier("battingTouchSurface")
    }
    private var accessibleBattingAim: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("타격 포인트 가로 \(Int(aimX * 100)), 세로 \(Int(aimY * 100))")
                .font(.headline).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("accessibleBattingAimValue")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                battingAimButton("왼쪽 조준", id: "left") { aimX = max(0, aimX - 0.1) }
                battingAimButton("오른쪽 조준", id: "right") { aimX = min(1, aimX + 0.1) }
                battingAimButton("위 조준", id: "up") { aimY = max(0, aimY - 0.1) }
                battingAimButton("아래 조준", id: "down") { aimY = min(1, aimY + 0.1) }
            }
        }
    }
    private func battingAimButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
        }.buttonStyle(MatchPixelButtonStyle()).disabled(battingTouchLocked)
            .accessibilityIdentifier("accessibleBattingAim-" + id)
    }
    private var batterChoices: some View {
        VStack(spacing: 6) {
            ForEach([MatchInput.watch, .swing, .bunt], id: \.rawValue) { input in
                Button { battingAction = input } label: {
                    HStack(spacing: 4) {
                        Rectangle().fill(battingAction == input ? GameTheme.gold : Color.clear).frame(width: 4, height: 18)
                        Text(input.label).font(typeSize.isAccessibilitySize ? .headline : .system(size: 14, weight: .heavy, design: .monospaced))
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 7).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .foregroundStyle(battingAction == input ? GameTheme.gold : GameTheme.paper)
                    .background(Color(hex: 0x102a3f).opacity(0.96))
                    .overlay(Rectangle().strokeBorder(battingAction == input ? GameTheme.gold : GameTheme.boardLine, lineWidth: 2))
                    .disabled(inputLocked).accessibilityAddTraits(battingAction == input ? .isSelected : [])
                    .accessibilityIdentifier("gameInput-" + input.rawValue)
            }
        }
    }
    @ViewBuilder private func pitcherChoices(_ match: CareerMatch, horizontalWidth: CGFloat? = nil) -> some View {
        if let horizontalWidth, !player.pitches.isEmpty {
            let spacing: CGFloat = 4
            let count = CGFloat(player.pitches.count)
            let availableWidth = (horizontalWidth - (count - 1) * spacing) / count
            let minimumWidth = MatchPitchChip.compactMinimumWidth
            if availableWidth >= minimumWidth {
                HStack(spacing: spacing) {
                    pitchChoiceButtons(match, width: min(104, availableWidth))
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: spacing) { pitchChoiceButtons(match, width: minimumWidth) }
                }.scrollIndicators(.hidden)
            }
        } else {
            VStack(spacing: 0) { pitchChoiceButtons(match) }
        }
    }

    private func pitchChoiceButtons(_ match: CareerMatch, width: CGFloat? = nil) -> some View {
        ForEach(player.pitches.sorted { $0.order < $1.order }) { pitch in
            let mastery = match.mastery[pitch.code] ?? 60
            Button { selectPitch(pitch.code) } label: {
                MatchPitchChip(name: pitch.name, mastery: mastery, selected: pitchCode == pitch.code, code: pitch.code,
                               hand: player.throwingHandRaw, compact: width != nil)
                    .frame(width: width).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(inputLocked || match.benchWindow || match.ownBenchExit != nil).accessibilityLabel(pitch.name + " · 숙련도 " + mastery.formatted(.number.precision(.fractionLength(1))))
            .accessibilityAddTraits(pitchCode == pitch.code ? .isSelected : [])
            .accessibilityIdentifier("gamePitchChoice-" + pitch.code)
        }
    }
    // Mirror the card away from the planted pitcher or the rear-camera batter.
    static func exchangeOnRight(role: PlayerRole, hand: String, order: Int) -> Bool {
        if role == .pitcher { return PitcherPresentationPose(role: role, frame: 0, hand: hand).foot.x < 0.5 }
        return OpponentBatterSide.at(order: order) == .right
    }

    @ViewBuilder private func fieldExchange(_ match: CareerMatch) -> some View {
        if let benchExchange, !showingBench, !presenting, !runningVoiceOver, !reduced,
           !fieldCoversArena, instant == nil, historyRecordKey == nil {
            let right = Self.exchangeOnRight(role: player.role, hand: player.throwingHandRaw, order: match.benchOrder)
            GeometryReader { proxy in
                let scale = min(1, proxy.size.width / 392, max(0, proxy.size.height - 6) / 140)
                ExchangePlayback(exchange: benchExchange, compact: true) { self.benchExchange = nil }
                    .id(benchExchange.id)
                    .frame(width: 136, height: 140).scaleEffect(scale, anchor: right ? .bottomTrailing : .bottomLeading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .bottomTrailing : .bottomLeading)
                    .padding(.bottom, 6)
            }
            .allowsHitTesting(false)
        }
    }

    private func liveGame(_ match: CareerMatch, record: CareerMatchRecord, available: CGSize) -> some View {
        let projection = MatchPitchProjection(role: player.role)
        let field = projection.size(width: available.width)
        return Group {
            if typeSize.isAccessibilitySize {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 10) {
                            Button("조작부로 이동") { proxy.scrollTo(match.canPrepareRunning ? "gameAccessibleRunningControls" : "gameAccessibleControls", anchor: .top) }
                                .buttonStyle(MatchPixelButtonStyle())
                                .accessibilityHint("현재 카운트와 투구·타격 조작으로 이동합니다.")
                                .accessibilityIdentifier("gameJumpToControls")
                            if match.canPrepareRunning {
                                controls(match).id("gameAccessibleRunningControls")
                            }
                            broadcast(arrivedSnapshot ?? match, record: record)
                            arena(match, field: projection.size(width: max(1, available.width - 16)))
                                .overlay { fieldExchange(match) }
                            if player.role == .pitcher, match.ownPitcherActive, !match.completed {
                                pitchCourse(match).frame(maxWidth: 280)
                            }
                            if record.appearance && match.ownPitcherChange == nil && !match.canPrepareRunning {
                                if player.role == .batter { batterChoices } else { pitcherChoices(match) }
                            }
                            if player.role == .batter, record.appearance, !match.canPrepareRunning { accessibleBattingAim }
                            VStack(spacing: 10) {
                                if !match.canPrepareRunning {
                                    accessibleControlSummary(arrivedSnapshot ?? match)
                                    controls(match)
                                }
                                lastPlayStrip(arrivedSnapshot ?? match)
                                substitutionJournalButton(arrivedSnapshot ?? match, record: record)
                            }.id("gameAccessibleControls")
                        }.padding(8)
                    }
                }
            } else if player.role == .pitcher {
                let compact = record.appearance && match.ownPitcherChange == nil && available.height < 640
                VStack(spacing: 0) {
                    liveScoreboard(match, record: record)
                        .zIndex(1)
                    GeometryReader { geometry in
                        let viewport = geometry.size
                        // Keep the mound in view, cropping only the sky and distant stands when space is short.
                        let minimumVisibleFraction: CGFloat = compact ? 0.86 : 0.74
                        let width = max(1, min(viewport.width, viewport.height * projection.aspectRatio / minimumVisibleFraction))
                        let projected = projection.size(width: width)
                        let centerY = min(viewport.height / 2, viewport.height - projected.height / 2)
                        arena(match, field: projected)
                            .frame(width: projected.width, height: projected.height)
                            .position(x: viewport.width / 2, y: centerY)
                    }.clipped()
                        .overlay { fieldExchange(match) }
                        .overlay(alignment: .top) { liveCourseAndCall(match, width: available.width, topPadding: compact ? 4 : 8) }
                    GameContentLayer { AnyView(liveInputPanel(match, record: record, width: available.width, compactPitcher: compact)) }
                }
            } else {
                ZStack {
                    arena(match, field: field)
                        .overlay(alignment: .bottomTrailing) {
                            if record.appearance && match.ownPitcherChange == nil && match.ownBenchExit == nil && !match.canPrepareRunning {
                                batterChoices.frame(width: 106).padding(.trailing, 10)
                                    .padding(.bottom, max(26, liveControlsHeight - (available.height - field.height) / 2 + 8))
                            }
                        }
                        .position(x: available.width / 2, y: available.height / 2)
                    VStack(spacing: 0) {
                        liveScoreboard(match, record: record)
                        liveCourseAndCall(match, width: available.width)
                        Spacer(minLength: 0).frame(maxWidth: .infinity)
                            .overlay { fieldExchange(match) }
                        GameContentLayer { AnyView(liveInputPanel(match, record: record, width: available.width)) }
                            .background { GeometryReader { g in Color.clear.preference(key: MatchControlsHeightKey.self, value: g.size.height) } }
                    }.allowsHitTesting(true)
                }.clipped().onPreferenceChange(MatchControlsHeightKey.self) { liveControlsHeight = $0 }
            }
        }.background(Color(hex: 0x123c3b)).accessibilityHidden(fieldCoversArena)
    }
    @ViewBuilder private func liveScoreboard(_ match: CareerMatch, record: CareerMatchRecord) -> some View {
        broadcast(arrivedSnapshot ?? match, record: record).padding(.horizontal, 8).padding(.top, 4)
        if assessmentID != nil { Text("평가전 · 공식 기록 제외").font(.caption).foregroundStyle(GameTheme.gold) }
    }
    private func liveInputPanel(_ match: CareerMatch, record: CareerMatchRecord, width: CGFloat, compactPitcher: Bool = false) -> some View {
        let foulCall = foulFollow != nil && judgment != nil && !fieldCoversArena
        return VStack(spacing: 5) {
            // Keep the locked controls in layout so the camera never resizes on landing.
            VStack(spacing: 5) {
                if player.role == .pitcher, record.appearance, match.ownPitcherChange == nil, retrySave == nil {
                    pitcherChoices(match, horizontalWidth: width - 24)
                }
                controls(match, compactPitcher: compactPitcher)
            }
            .opacity(foulCall ? 0 : 1)
            .overlay {
                if foulCall, let judgment, let flight = foulFollow {
                    foulReceipt(judgment, flight: flight)
                }
            }
            lastPlayStrip(arrivedSnapshot ?? match)
            substitutionJournalButton(arrivedSnapshot ?? match, record: record)
        }.padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(hex: 0x102a3f))
    }
    @ViewBuilder private func liveCourseAndCall(_ match: CareerMatch, width: CGFloat, topPadding: CGFloat = 8) -> some View {
        if !fieldCoversArena, foulFollow == nil {
            if player.role == .pitcher, match.ownPitcherActive, !match.completed {
                let side = match.opponentBatterSide
                let courseWidth = min(140, max(1, width - 16))
                ZStack(alignment: .top) {
                    if !showingFoulBall {
                        pitchCourse(match).frame(width: courseWidth)
                            .frame(maxWidth: .infinity, alignment: side.mapOnRight ? .trailing : .leading)
                    }
                    if let judgment {
                        liveJudgment(judgment)
                            .frame(maxWidth: max(1, width - courseWidth - 24))
                            .frame(maxWidth: .infinity, alignment: side.mapOnRight ? .leading : .trailing)
                    }
                }.padding(.horizontal, 8).padding(.top, topPadding)
                    .overlay(alignment: .bottom) { afterCall(width: width) }
            } else if let judgment {
                liveJudgment(judgment).frame(maxWidth: width * 0.85).padding(.top, topPadding)
                    .overlay(alignment: .bottom) { afterCall(width: width) }
            }
        }
    }
    private func foulReceipt(_ result: ManualMatchResult, flight: InplayFoulTrace.Flight) -> some View {
        Group {
            if !reduced, !runningVoiceOver, !flight.bunt, !flight.reduced, let before = visualSnapshot {
                let field = foulField(flight, match: before)
                let hitter = PlateChange.Hitter(identity: field.batter, name: "", side: field.left ? .left : .right)
                FoulReceiptRow(label: liveJudgment(result)) {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                        let age = ProcessInfo.processInfo.systemUptime - flight.startedAt
                        PlatePreview(hitter: hitter, kind: .reset, age: age - InplayFoulTrace.duration).card
                    }
                    .frame(width: 138, height: 54)
                }
            } else {
                liveJudgment(result)
            }
        }
        .padding(.bottom, 4)
        .allowsHitTesting(false)
    }

    // Follow the measured call height in either box, including wrapped strike counts.
    @ViewBuilder private func afterCall(width: CGFloat) -> some View {
        if judgment != nil, !reduced, !runningVoiceOver, visualSnapshot != nil {
            Group {
                if let inningTurn, let plateChange {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                        let age = ProcessInfo.processInfo.systemUptime - plateChange.start
                        InningTurnFrame(turn: inningTurn, age: age - PlateChange.handoff)
                    }
                } else if let walkPlayback, let nextAtPlate {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                        let age = ProcessInfo.processInfo.systemUptime - walkPlayback.start
                        PlatePreview(hitter: nextAtPlate, kind: .next, age: age - 1.50)
                    }
                }
            }
            .frame(width: width, height: 300)
            .alignmentGuide(.bottom) { _ in 0 }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private func liveJudgment(_ result: ManualMatchResult) -> some View {
        let event = activePitchEvent
        let title = event?.kind == .foul ? (event!.before.strikes == 2 ? "2스트라이크 유지" : "스트라이크 \(event!.before.strikes) → \(event!.after.strikes)")
            : event?.play != nil ? (event?.kind == .hitByPitch ? "사구 · 볼 데드" : "포구 실패 · 주자 출발")
            : event?.label ?? DeliveryPresentation.call(result.outcome)
        return PitchJudgmentToast(title: title,
                           detail: event?.kind == .foul ? "파울 · 같은 타자 · 타석 계속" : "\(MatchPresentation.pitchName(result)) · \(result.speed) km/h")
            .accessibilityIdentifier("pitchJudgmentToast")
    }
    private func lastPlayStrip(_ match: CareerMatch) -> some View {
        let result = match.lastManual
        let fieldPlay = match.fieldPlays?.last
        let homeRun = match.homeRuns?.last
        let names = record.map { teamNames(match, record: $0) }
        let notice = MatchBroadcastData.extraNotice(match, homeName: names?.home ?? "홈 팀", awayName: names?.away ?? "원정 팀")
        return MatchLastPlayStrip(title: notice == nil ? "직전 판정" : "경기 안내", summary: notice ?? result.map(lastPitchSummary) ?? "저장된 판정 없음") {
            if result != nil || fieldPlay != nil || homeRun != nil {
                Menu {
                    if let result {
                        Button("직전 투구 판정") { lastPitchReceipt = result }.accessibilityIdentifier("openLastPitchReceipt")
                    }
                    if let sequence = result?.pitchEventSequence, let event = match.pitchEvents?.events.first(where: { $0.sequence == sequence }) {
                        if let play = event.play {
                            Button(play.review?.ruling?.kind == .foul ? "파울 판정 다시 보기":"투구 중 진루") { activePitchEvent = event; openSavedFieldPlay(play, match: match) }
                        }
                        if event.observation != nil { Button("포구 순간 비교") { catchComparison = event } }
                    }
                    if let fieldPlay {
                        Button("최근 수비·주루") { openSavedFieldPlay(fieldPlay, match: match) }
                    }
                    if let homeRun {
                        Button("최근 홈런") { openSavedHomeRun(homeRun, match: match) }
                    }
                } label: {
                    Text("다시 보기").font(.caption.bold()).padding(.horizontal, 6)
                        .frame(minWidth: 74)
                        .managementButtonChrome(variant: .secondary, selected: false, pressed: false,
                                                enabled: !inputLocked, focused: false, minHeight: 44)
                }.disabled(inputLocked).accessibilityIdentifier("gameLastPlayReplay")
            }
        }
    }
    private func lastPitchSummary(_ result: ManualMatchResult) -> String {
        "\(DeliveryPresentation.call(result.outcome)) · \(MatchPresentation.pitchName(result)) · \(result.speed) km/h"
    }
    private func openSavedFieldPlay(_ play: MatchDetailedPlay, match: CareerMatch) {
        liveCutEventID = nil; instant = nil
        let event = match.pitchEvents?.events.first { $0.id == play.eventID }
        activePitchEvent = event
        visualSnapshot = play.review?.before?.displayMatch(match) ?? event.map { $0.before.displayMatch(match) } ?? match
        presenting = true; fieldResolved = false; arrivedSnapshot = nil; fieldHandoff = nil; replay = play
    }
    private func openSavedHomeRun(_ event: MatchHomeRun, match: CareerMatch) {
        liveCutEventID = nil; instant = nil
        visualSnapshot = event.review?.before?.displayMatch(match) ?? match; presenting = true; fieldResolved = false; fieldHandoff = nil; homeRunReplay = event
    }
    private func pitchEventName(_ id: String, match: CareerMatch) -> String {
        MatchPitchEventNames(match: match, careerName: player.name).name(id)
    }
    private func accessibleControlSummary(_ match: CareerMatch) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(match.inningLabel).font(.headline)
            Text("볼 \(match.balls) · 스트라이크 \(match.strikes) · 아웃 \(match.outs)")
                .font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(GameTheme.boardPanel)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("gameControlSummary")
    }
    private func liveReplayStage<Board: View>(_ event: InplayReplay, match: CareerMatch, identifier: String,
                                               @ViewBuilder board: @escaping (CGFloat) -> Board) -> some View {
        let half: Int
        let runs: Int
        let alreadySaved: Bool
        let summary: String?
        let emphasizesHit: Bool
        let reviewsField: Bool
        switch event {
        case .field(let play):
            let hit = FieldReplayPresentation.confirmedHitLabel(play)
            half = play.half
            runs = play.runs
            alreadySaved = match.fieldPlays?.contains { $0.eventID == play.eventID } == true || match.pitchEvents?.events.contains { $0.id == play.eventID } == true || match.running?.events.contains { $0.id == play.eventID } == true
            summary = activeRunningEvent?.label ?? activePitchEvent?.label ?? displaySnapshot.match?.officialLabel(for:play) ?? hit ?? play.summary
            emphasizesHit = hit != nil
            reviewsField = play.review != nil
        case .homeRun(let homeRun):
            half = homeRun.half
            runs = homeRun.runs
            alreadySaved = match.homeRuns?.contains { $0.eventID == homeRun.eventID } == true
            summary = nil
            emphasizesHit = false
            reviewsField = homeRun.review != nil
        }
        let usesPlayContext = summary == nil || emphasizesHit || activeRunningEvent != nil || reviewsField
        let battingHome = !half.isMultiple(of: 2)
        let isOwnOffense = battingHome == match.isHome
        let context = "\(half / 2 + 1)회 \(battingHome ? "말" : "초") · \(isOwnOffense ? "우리 팀 공격" : "상대 팀 공격")"
        let scoringHome: Bool? = fieldResolved && runs > 0 && arrivedSnapshot != nil ? battingHome : nil
        let details: MatchRunnerDetails? = {
            guard fieldResolved, arrivedSnapshot != nil, let record else { return nil }
            let names = teamNames(match, record: record)
            if case .field(let play) = event, play.pitchEvent == nil && play.runningEvent == nil && play.review?.ruling?.kind != .foul {
                return MatchRunnerDetails.resolved(play, match: arrivedSnapshot ?? match, careerName: player.name,
                                                   homeName: names.home, awayName: names.away)
            }
            return nil
        }()

        return GeometryReader { geometry in
            let canvasWidth = max(1, min(geometry.size.width - 16, 500))
            VStack(spacing: 0) {
                if typeSize.isAccessibilitySize {
                ScrollViewReader { proxy in
                    GeometryReader { scrollGeometry in
                    ScrollView {
                        VStack(spacing: 6) {
                            let header = typeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                            header {
                                Text("인플레이").font(.headline.monospaced())
                                if !typeSize.isAccessibilitySize { Spacer() }
                                Text(usesPlayContext ? context : player.name + " #" + String(player.jerseyNumber))
                                    .font(.subheadline)
                                    .foregroundStyle(usesPlayContext ? GameTheme.boardMuted : GameTheme.gold)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("inplayContext")
                            }.foregroundStyle(GameTheme.gold).frame(width: canvasWidth - 16, alignment: .leading)
                            if typeSize.isAccessibilitySize {
                                Button("경기장 보기") { proxy.scrollTo("fieldGraphic", anchor: .center) }
                                    .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("inplayJumpField")
                            }
                            if usesPlayContext, !alreadySaved || reviewsField || activeRunningEvent != nil || activePitchEvent != nil, let record {
                                broadcast(arrivedSnapshot ?? match, record: record, inplay: .init(half: half, scoringHome: scoringHome))
                                    .frame(width: canvasWidth)
                            }
                            board(min(canvasWidth,max(100,(scrollGeometry.size.height-110)*2/3)))
                            if let event = activePitchEvent, event.play?.review == nil || fieldResolved {
                                MatchPitchEventNotice(event: event, resolved: fieldResolved, name: { pitchEventName($0, match: match) },
                                    openComparison: { catchComparison = event })
                            }
                        }.padding(.horizontal, 4).padding(.vertical, 8)
                    }.accessibilityIdentifier("inplayFieldScroll")
                    }
                }
                } else {
                    VStack(spacing: 4) {
                        HStack {
                            Text("인플레이").font(.headline.monospaced())
                            Spacer()
                            Text(usesPlayContext ? context : player.name + " #" + String(player.jerseyNumber))
                                .font(.subheadline).foregroundStyle(usesPlayContext ? GameTheme.boardMuted : GameTheme.gold)
                                .accessibilityIdentifier("inplayContext")
                        }.foregroundStyle(GameTheme.gold).padding(.horizontal,16).padding(.top,8)
                        if usesPlayContext, !alreadySaved || reviewsField || activeRunningEvent != nil || activePitchEvent != nil, let record {
                            broadcast(arrivedSnapshot ?? match, record: record, inplay: .init(half:half,scoringHome:scoringHome))
                                .padding(.horizontal,8)
                        }
                        // 기존 와이드 구장의 높이만 늘려 상단 안내와 하단 조작 사이를 사용한다.
                        board(max(1,geometry.size.width - 16))
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                            .padding(.horizontal,4)
                        if let event=activePitchEvent,event.play?.review == nil || fieldResolved {
                            MatchPitchEventNotice(event:event,resolved:fieldResolved,name:{pitchEventName($0,match:match)},openComparison:{catchComparison=event})
                                .padding(.horizontal,8)
                        }
                    }.padding(.bottom,4)
                }
                if let summary, activeRunningEvent == nil || fieldResolved {
                    let showsHit = fieldResolved && emphasizesHit
                    MatchLastPlayStrip(title: showsHit ? "직전 플레이" : "인플레이 판정",
                                       summary: fieldResolved ? summary : "플레이 진행 중",
                                       summaryID: "inplayLastPlaySummary", emphasizesHit: showsHit,
                                       actionMaxWidth: reviewsField ? 260 : activePitchEvent != nil || activeRunningEvent != nil ? 190 : (details == nil ? 100 : 160),
                                       stacksActions: reviewsField) {
                        if fieldResolved {
                            let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                : AnyLayout(HStackLayout(spacing: 8))
                            actions {
                                if let details { resolvedRunnerButton(details) }
                                replayAgainButton
                                if activePitchEvent != nil || activeRunningEvent != nil || reviewsField {
                                    Button(displaySnapshot.match?.completed == true ? "결과 보기" : "다음 준비") { finishPitchEventPresentation() }
                                        .buttonStyle(MatchPixelButtonStyle(primary: true)).accessibilityIdentifier("pitchEventContinue")
                                }
                            }.frame(minWidth: (activeRunningEvent != nil || reviewsField) && !typeSize.isAccessibilitySize ? 190 : nil)
                                .accessibilityElement(children: .contain)
                        }
                    }.padding(.horizontal, 8).background(GameTheme.boardPanel).accessibilityElement(children: .contain)
                } else if fieldResolved {
                    replayAgainButton.frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 8)
                        .background(GameTheme.boardPanel)
                }
            }.background(GameTheme.navy.ignoresSafeArea())
                .accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
        }
        // Keep the pitch on screen while SpriteKit mounts and verifies the first field frames.
        // The mounted board must still receive updates; its clock starts only after startup.
        .opacity(fieldFrameReady ? 1 : 0.01)
        .allowsHitTesting(fieldFrameReady)
        .accessibilityHidden(!fieldFrameReady)
        .onDisappear { fieldFrameReady = false }
    }
    private var replayAgainButton: some View {
        Button("다시 보기") {
            fieldHandoff = nil
            arrivedSnapshot = nil
            fieldResolved = false
            fieldFrameReady = false
            liveCutEventID = nil
            liveReplayPass += 1
        }.buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("inplayReplayAgain")
    }
    private func resolvedRunnerButton(_ details: MatchRunnerDetails) -> some View {
        Button {
            guard fieldResolved, arrivedSnapshot != nil, !committing, retrySave == nil else { return }
            runnerDetails = details
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    ForEach(0..<3, id: \.self) { index in
                        Rectangle().fill(details.bases[index] ? GameTheme.gold : GameTheme.boardLine)
                            .frame(width: 7, height: 7).rotationEffect(.degrees(45))
                            .position(x: index == 0 ? 28 : index == 1 ? 18 : 8, y: index == 1 ? 6 : 16)
                    }
                }.frame(width: 36, height: 22).accessibilityHidden(true)
                Text(typeSize.isAccessibilitySize ? "주자 " + details.occupancy : details.occupancy)
                    .font(typeSize.isAccessibilitySize ? .body : .caption2.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(width: typeSize.isAccessibilitySize ? nil : 44, height: typeSize.isAccessibilitySize ? nil : 44)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(GameTheme.boardInk)
            .accessibilityLabel("주자 \(details.occupancy) · 주자 정보 보기")
            .accessibilityIdentifier("openResolvedRunnerDetails")
    }
    private func replayScoreboard(half: Int, before match: CareerMatch,
                                  score: (away: Int, home: Int), after: (away: Int, home: Int)?,
                                  timeline: InplayScoreboardTimeline?) -> PlayerInplayScoreboard? {
        guard let record else { return nil }
        let names = teamNames(match, record: record)
        let own = presentationTeamID ?? player.schoolID
        let awayID = match.playerRecords?.away.teamID ?? (match.isHome ? record.opponentID : own)
        let homeID = match.playerRecords?.home.teamID ?? (match.isHome ? own : record.opponentID)
        let marks = (0..<(max(match.displayedInnings, half / 2 + 1) * 2)).map { index -> String in
            guard index <= half, let scores = match.inningScores else { return "—" }
            let home = !index.isMultiple(of: 2), inning = index / 2
            let values = home ? scores.home : scores.away
            guard values.indices.contains(inning) else { return "—" }
            if index < half { return values[inning].map(String.init) ?? "—" }
            let prior = values.prefix(inning)
            guard prior.allSatisfy({ $0 != nil }) else { return "—" }
            let current = (home ? score.home : score.away) - prior.compactMap { $0 }.reduce(0, +)
            return current >= 0 ? String(current) : "—"
        }
        return PlayerInplayScoreboard(timeline: timeline, before: .init(
            away: .init(id: awayID, name: names.away, total: score.away),
            home: .init(id: homeID, name: names.home, total: score.home),
            half: half, marks: marks), completedScore: after, schools: schools)
    }

    private func scoreDisplay(for play: MatchDetailedPlay, match: CareerMatch) -> PlayerInplayScoreboard? {
        let running = activeRunningEvent.flatMap { $0.id == play.eventID ? $0 : nil }
        let pitch = activePitchEvent.flatMap { $0.id == play.eventID ? $0 : nil }
        let before = play.review?.before ?? running?.before ?? pitch?.before
        let after = play.review?.after ?? running?.after ?? pitch?.after
        let score = (away: before?.away ?? match.awayScore, home: before?.home ?? match.homeScore)
        let completed = after.map { (away: $0.away, home: $0.home) }
            ?? (fieldHandoff != nil ? (play.half.isMultiple(of: 2)
                ? (away: score.away + play.runs, home: score.home) : (away: score.away, home: score.home + play.runs)) : nil)
        let home = !play.half.isMultiple(of: 2)
        let runs = completed.map { home ? $0.home - score.home : $0.away - score.away }
        let timeline = (before != nil || fieldHandoff != nil) && play.review?.ruling?.kind != .foul && play.appeal == nil
            ? runs.map { InplayScoreboardTimeline(runners: play.runners, stopAt: play.duration,
                                                 officialRuns: $0, homeOutAt: play.outAt) } : nil
        return replayScoreboard(half: play.half, before: match, score: score, after: completed, timeline: timeline)
    }

    private func scoreDisplay(for event: MatchHomeRun, match: CareerMatch) -> PlayerInplayScoreboard? {
        let before = event.review?.before
        let recorded = event.scoreBefore
        let score = (away: before?.away ?? recorded?.away ?? match.awayScore,
                     home: before?.home ?? recorded?.home ?? match.homeScore)
        let trustedScore = before != nil || recorded != nil || fieldHandoff != nil
        let home = !event.half.isMultiple(of: 2)
        let completed = event.review?.after.map { (away: $0.away, home: $0.home) }
            ?? (trustedScore ? (away: score.away + (home ? 0 : event.runs),
                                home: score.home + (home ? event.runs : 0)) : nil)
        let timeline = completed.map { InplayScoreboardTimeline(runners: event.runners, stopAt: event.duration,
                                    officialRuns: home ? $0.home - score.home : $0.away - score.away) }
        return replayScoreboard(half: event.half, before: match, score: score, after: completed, timeline: timeline)
    }

    private func inplayStage(_ play: MatchDetailedPlay, match: CareerMatch) -> some View {
        let before = play.review?.before
        let close = abs((before?.home ?? match.homeScore) - (before?.away ?? match.awayScore)) <= 1
        return liveReplayStage(.field(play), match: match, identifier: "inplayFieldStage") { width in
            DetailedFieldReplayBoard(play: play, appearance: renderAppearance, jerseyNumber: player.jerseyNumber,
                ownPosition: player.role == .pitcher ? "P" : player.positionRaw, throwingHand: player.throwingHandRaw,
                ownTeamFielding: (play.half % 2 == 0) == match.isHome,
                cast: .replay(.field(play), in: displaySnapshot.match ?? match, own: renderAppearance, number: player.jerseyNumber), stadium: stadium,
                scoreText: "H \((arrivedSnapshot ?? match).homeScore) : \((arrivedSnapshot ?? match).awayScore) A",
                handoff: fieldHandoff, playbackMode: fieldPlaybackMode, preparesMotion: preparesFieldMotion,
                preparation: fieldPreparation, canvasWidth: width, layout:commonFieldLayout, fillsAvailableHeight:!typeSize.isAccessibilitySize, showsHitReceipt: false, officialRecordLabel: displaySnapshot.match?.officialLabel(for:play),
                replayScoreboard: scoreDisplay(for: play, match: match), cameraMode: .live,
                closeScore: close, playsSound: true,
                onPreparationCompleted: { report in
                    if report.eventID == replay?.eventID { fieldFrameReady = true }
                }, onProgress: { time in
                    if let event = activeRunningEvent, event.id == play.eventID, let saved = displaySnapshot.match {
                        arrivedSnapshot = event.displayMatch(at: time, saved: saved)
                    } else if let saved = displaySnapshot.match,play.review != nil {
                        arrivedSnapshot = play.reviewDisplayMatch(at:time,saved:saved)
                    }
                }, onResolved: {
                    #if DEBUG
                    if livePerformanceQA { MatchRenderMetrics.mark("career.inplay.resolved") }
                    #endif
                    fieldResolved = true
                    if let call = UmpireCall.resolvedField(outsAdded: play.outsAdded) {
                        GameSound.shared.announce(call)
                        if BallparkMotion.greatCatch(play) || (play.fly?.caught == true && close) {
                            GameSound.shared.play(.applause)
                        }
                    }
                    if let updated = displaySnapshot.match {
                        arrivedSnapshot = play.review?.after.map {$0.displayMatch(updated)} ?? activeRunningEvent.map { $0.after.displayMatch(updated) } ?? activePitchEvent.map { $0.after.displayMatch(updated) } ?? updated
                        pulse = MatchPresentation.countPulse(updated.lastManual?.outcome ?? "")
                        pulseAt = Date()
                    }
                }) {
                    if presentSlow(play.eventID, half: play.half, order: play.order, play: .field(play)) { return }
                    guard play.pitchEvent == nil && play.runningEvent == nil && play.review == nil else { return }
                    replay = nil; fieldHandoff = nil; presenting = false
                    visualSnapshot = nil; arrivedSnapshot = nil; fieldResolved = false
                }
                .overlay {
                    if fieldResolved, liveCutEventID == play.eventID, !reduced, !runningVoiceOver {
                        if let inningTurn { CareerInningTurn(turn: inningTurn) }
                        else if let nextAtPlate { CareerPlatePreview(hitter: nextAtPlate) }
                    }
                }
                .id(play.eventID + "/\(liveReplayPass)")
        }
    }
    private func broadcastSource(_ match: CareerMatch) -> BroadcastSource {
        .player(match, renderAppearance, player.jerseyNumber, highlightPosition(match),
                player.throwingHandRaw, stadium, fieldPlaybackMode)
    }

    private func presentSlow(_ eventID: String, half: Int, order: Int, play: MatchHighlights.Play) -> Bool {
        guard liveCutEventID == eventID else { return false }
        liveCutEventID = nil
        guard BroadcastClip.allowsSlow(enabled: automaticSlow, reduced: reduced || fieldPlaybackMode == .stills,
                                       speed: 1, live: fieldResolved && !runningVoiceOver) else { return false }
        let clip = BroadcastClip.player(row: .init(half: half, order: order, title: "", detail: "", tags: [], play: play))
        guard !clip.contacts.isEmpty else { return false }
        instant = clip
        return true
    }

    private func homeRunStage(_ event: MatchHomeRun, match: CareerMatch) -> some View {
        liveReplayStage(.homeRun(event), match: match, identifier: "homeRunStage") { width in
            HomeRunReplayBoard(event: event, appearance: renderAppearance, jerseyNumber: player.jerseyNumber,
                ownPosition: player.role == .pitcher ? "P" : player.positionRaw, throwingHand: player.throwingHandRaw,
                ownTeamFielding: (event.half % 2 == 0) == match.isHome,
                cast: .replay(.homeRun(event), in: displaySnapshot.match ?? match, own: renderAppearance, number: player.jerseyNumber), stadium: stadium,
                scoreText: "H \((arrivedSnapshot ?? match).homeScore) : \((arrivedSnapshot ?? match).awayScore) A",
                handoff: fieldHandoff, playbackMode: fieldPlaybackMode, preparesMotion: preparesFieldMotion,
                preparation: fieldPreparation, playsSound: true, canvasWidth: width, layout:commonFieldLayout, fillsAvailableHeight:!typeSize.isAccessibilitySize,
                replayScoreboard: scoreDisplay(for: event, match: match), cameraMode: .live,
                onFieldReady: {
                    if event.eventID == homeRunReplay?.eventID { fieldFrameReady = true }
                }, onProgress: {time in
                    if let saved=displaySnapshot.match {arrivedSnapshot=event.reviewDisplayMatch(at:time,saved:saved)}
                }, onResolved: {
                    #if DEBUG
                    if livePerformanceQA { MatchRenderMetrics.mark("career.inplay.resolved") }
                    #endif
                    fieldResolved = true
                    arrivedSnapshot = displaySnapshot.match.map {event.review?.after?.displayMatch($0) ?? $0}
                }) {
                    if presentSlow(event.eventID, half: event.half, order: event.order, play: .homeRun(event)) { return }
                    homeRunReplay = nil; fieldHandoff = nil; presenting = false
                    visualSnapshot = nil; arrivedSnapshot = nil; fieldResolved = false
                }
                .overlay {
                    if fieldResolved, liveCutEventID == event.eventID, let nextAtPlate, !reduced, !runningVoiceOver {
                        CareerPlatePreview(hitter: nextAtPlate)
                    }
                }
                .id(event.eventID + "/\(liveReplayPass)")
        }
    }
    private func liveOpponentID(_ match: CareerMatch) -> String? {
        if player.role == .batter { return match.ownAtBat ? match.opponentPitcher?.id : nil }
        return InplayIdentity.opponentAtPlate(in: match)
    }
    private func liveOpponentName(_ id: String, in match: CareerMatch) -> String {
        if player.role == .batter { return match.opponentPitcher?.displayName ?? "상대 투수" }
        return InplayIdentity.opponentName(id, in: match)
    }
    private func arena(_ match: CareerMatch, field: CGSize) -> some View {
        VStack(spacing: 0) {
            ZStack {
                MatchArenaSurface(scene: scene, covered: fieldCoversArena && preparesFieldMotion, role: player.role)
                    .equatable()
                if let plan = (visualSnapshot ?? match).weather, plan.precipitation, let kind = plan.kind, !fieldCoversArena {
                    MatchWeatherOverlay(kind: kind, stopped: plan.pending != nil && (plan.pending?.noticeSeen != true || weatherWait.remaining > 0), working: plan.pending?.noticeSeen == true && weatherWait.remaining > 0,
                        role: player.role, paused: reduced || runningVoiceOver || scenePhase != .active || weatherReadsOpen)
                }
                if let opponentID = liveOpponentID(match) {
                    OpponentStarCallout(id: opponentID, name: liveOpponentName(opponentID, in: match), honors: match.preparation?.season?.honors?.filter { $0.playerID == opponentID } ?? [])
                        .frame(maxWidth: min(200, field.width * 0.55), alignment: .trailing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, field.height * 0.20).padding(.trailing, 8)
                        .opacity(clock.running || fieldCoversArena ? 0 : 1)
                }

            }
                .frame(width: field.width, height: field.height)
                .background {GeometryReader {geometry in Color.clear.preference(key:MatchArenaFrameKey.self,value:geometry.frame(in:.global))}}
                .onPreferenceChange(MatchArenaFrameKey.self) {arenaFrame=$0}
                .accessibilityLabel(player.role == .batter ? "도트 타자 경기장" : "도트 투수 경기장")
                .accessibilityIdentifier("careerMatchField")
                .accessibilityValue(stadiumBoardContent?.description ?? "")
                .overlay(alignment: .topLeading) {
                    #if DEBUG
                    if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
                       ProcessInfo.processInfo.arguments.contains("-qa-first-base-marker") {
                        Color.clear.frame(width: 1, height: 1).accessibilityElement(children: .ignore)
                            .accessibilityIdentifier("playerMarkerState").accessibilityValue(qaReopenReadValue)
                            .allowsHitTesting(false)
                    }
                    if foulFollow == nil { CareerFoulField.verification(nil) }
                    #endif
                }
                .overlay {
                    if player.role == .batter, !match.completed, !fieldCoversArena, !match.canPrepareRunning {
                        battingSurface(field)
                    }
                    if (replay != nil || homeRunReplay != nil) { EmptyView() }
                    else if judgment == nil && player.role == .batter && !match.completed && !match.canPrepareRunning {
                        BattingAimZone(x: $aimX, y: $aimY, locked: retrySave != nil || presenting, showsGrid:false)
                            .frame(width: field.width * 0.16, height: field.height * 0.22)
                            .position(x: field.width * 0.5, y: field.height * 0.68)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    } else if judgment == nil && player.role == .pitcher && !match.completed {
                        let delivery = match.delivery(pitchCode: pitchCode)
                        let target = retrySave?.control.pitchTarget ?? attempt?.pitchTarget ?? pitchTarget ?? PitchTarget(x: delivery.x, y: delivery.y)
                        PitchingTargetMarker(target: target)
                            .frame(width: field.width, height: field.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .accessibilityIdentifier("pitchingTargetZone")
                    }
                }
                .overlay {
                    if !inputLocked, !fieldCoversArena, !match.completed, !weatherReadsOpen, match.bases.contains(true) {
                        let runners = InplayBaseRunner.career(match, own: renderAppearance, name: player.name, number: player.jerseyNumber)
                        if !runners.isEmpty {
                            InplayRunnerMarkers(runners: runners, overhead: false, hidden: $runnerMarkersHidden, selected: $selectedRunner, inspect: {})
                        }
                    }
                }
                .overlay {
                    if !reduced, judgment?.outcome == "삼진", replay == nil, homeRunReplay == nil,
                       activePitchEvent?.kind != .uncaughtThird, foulFollow == nil, let before = visualSnapshot {
                        if let plateChange, !runningVoiceOver {
                            TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                                PlateChangeFrame(change: plateChange.change, age: ProcessInfo.processInfo.systemUptime - plateChange.start,
                                                 catcher: scene.catcherArt)
                            }
                            .allowsHitTesting(false)
                        } else {
                            let left = OpponentBatterSide.at(order: before.benchOrder) == .left
                            CareerReactionPlayback(reaction: .strikeout(pitchBatter(before),
                                scoringPosition: before.bases.dropFirst().contains(true), left: left))
                        }
                    }
                }
                .overlay {
                    if !reduced, !runningVoiceOver, let walkPlayback, let before = visualSnapshot {
                        let diamond = walkField(walkPlayback.advance, match: before)
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                            let age = ProcessInfo.processInfo.systemUptime - walkPlayback.start
                            if age >= WalkAdvance.cut { diamond.frame(at: age) }
                        }
                        .allowsHitTesting(false)
                    } else if let flight = foulFollow, let before = visualSnapshot {
                        foulField(flight, match: before).allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity).background(Color(hex: 0x102a3f))
        }
    }
    private func pitchBatter(_ match: CareerMatch) -> InplayIdentity {
        let look = renderAppearance
        if player.role == .pitcher {
            return .opposingBatter(liveOpponentID(match), teamID: look.opponentUniformTeamID, away: match.isHome)
        } else if let teammateBatterID {
            return .teammate(teammateBatterID, wearing: look)
        } else {
            return InplayIdentity(id: player.id.uuidString, appearance: look, number: player.jerseyNumber)
        }
    }
    private func walkField(_ advance: WalkAdvance, match: CareerMatch) -> CareerWalkDiamond {
        let look = renderAppearance
        let away = match.half.isMultiple(of: 2)
        var cast = InplayCast.career(match, half: match.half, order: away ? match.awayOrder : match.homeOrder,
                                     runners: [], own: look, number: player.jerseyNumber, live: true)
        for runner in InplayBaseRunner.career(match, own: look, name: player.name, number: player.jerseyNumber) {
            cast.runners[runner.athlete.id] = runner.athlete
        }
        cast.runners[advance.legs[0].id] = pitchBatter(match)
        return CareerWalkDiamond(advance: advance, stadium: stadium, look: look, cast: cast,
            defending: !match.offense, left: player.role == .pitcher ? opponentSide == .left : cast.batterLeft == true)
    }

    private func foulField(_ flight: InplayFoulTrace.Flight, match: CareerMatch) -> CareerFoulField {
        let look = renderAppearance
        let cast = InplayCast.career(match, half: match.half, order: match.half.isMultiple(of: 2) ? match.awayOrder : match.homeOrder,
                                     runners: [], own: look, number: player.jerseyNumber, live: true)
        return CareerFoulField(flight: flight, layout: commonFieldLayout, stadium: stadium, look: look, cast: cast,
            defending: !match.offense, batter: pitchBatter(match),
            left: player.role == .pitcher ? opponentSide == .left : cast.batterLeft == true,
            runners: InplayBaseRunner.career(match, own: look, name: player.name, number: player.jerseyNumber))
    }

    private func pitchCourse(_ match: CareerMatch) -> some View {
        let delivery = match.delivery(pitchCode: pitchCode)
        return PitchCourseControl(recommended: PitchTarget(x: delivery.x, y: delivery.y),
                                  selection: Binding(get: { retrySave?.control.pitchTarget ?? pitchTarget }, set: { pitchTarget = $0 }),
                                  locked: inputLocked || match.completed || match.benchWindow || match.ownBenchExit != nil,
                                  result: presenting ? judgment : match.lastManual, arrived: judgment != nil)
            .id(pitchCode)
    }
    @ViewBuilder private func substitutionJournalButton(_ match: CareerMatch, record: CareerMatchRecord) -> some View {
        let hasChanges = !(match.bench?.changes.isEmpty ?? true) || !(match.runnerManagement?.changes.isEmpty ?? true)
            || match.pitching?.homeChange != nil || match.pitching?.awayChange != nil
        if hasChanges {
            let names = teamNames(match, record: record)
            let journal = MatchSubstitutionJournal(match: match, careerName: player.name, homeName: names.home, awayName: names.away)
            Button { substitutionJournal = journal } label: {
                HStack(spacing: 8) {
                    Text("교체 일지").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Text("총 \(journal.count)건").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                    Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(GameTheme.boardInk)
            .disabled(presenting || clock.running || committing || retrySave != nil || fieldCoversArena)
            .accessibilityHint("이닝별로 나간 선수와 들어온 선수, 교체 사유를 확인합니다.")
            .accessibilityIdentifier("openSubstitutionJournal")
        }
    }
    private func historicalResults(_ match: CareerMatch, record: CareerMatchRecord) -> some View {
        let summary = MatchResultSummary(match: match, fatigueBefore: record.fatigueBefore, fatigueAfter: record.fatigueAfter)
        let (home, away) = teamNames(match, record: record)
        let highlights = MatchHighlights(match: match, homeName: home, awayName: away)
        let report = MatchPlayerReportData(summary: summary)

        return ScrollView {
            VStack(alignment: .leading, spacing: ManagementTheme.Space.compact) {
                if let date = try? GameDate(record.gameDate) {
                    JournalDetailHeader(date: date, title: "경기 결과", status: summary.outcome,
                                        highlighted: match.teamScore > match.opponentScore, identifier: "careerJournalMatch")
                }
                playerReport(summary, home: home, away: away)
                    .accessibilityIdentifier("careerJournalMatchPersonal")
                JournalDisclosure(title: "이닝별 득점", identifier: "careerJournalMatchInnings") {
                    historicalInnings(match)
                }
                substitutionJournalButton(match, record: record)
                gameHistoryButton(match, record: record)
                ManagementPanel("경기 하이라이트") {
                    Text("홈런 \(highlights.homeRunCount)개 · 수비·주루 \(highlights.fieldCount)개")
                        .managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                    Button("하이라이트 보기") {
                    let names = MatchPitchEventNames(match: match, careerName: player.name)
                    activeHighlights = highlights.rows.map { BroadcastClip.player(row: $0, names: names, careerName: player.name) }
                }
                        .buttonStyle(MatchPixelButtonStyle(primary: true))
                        .accessibilityIdentifier("openMatchHighlights")
                }
                JournalDisclosure(title: "세부 경기 기록", identifier: "careerJournalMatchDetails") {
                    historicalMetrics(report.other)
                    if let decisions = match.playerRecords?.decisions, decisions.settled,
                       let winner = decisions.winner, let loser = decisions.loser {
                        Text("승리투수 " + (winner == player.id.uuidString ? player.name : match.benchName(winner,careerName:player.name))
                             + " · 패전투수 " + (loser == player.id.uuidString ? player.name : match.benchName(loser,careerName:player.name)))
                            .managementFont(.body).accessibilityIdentifier("gamePitcherDecision")
                    }
                    additionalResultPanels(match, record: record, summary: summary)
                }
            }
            .padding(ManagementTheme.Space.screen)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(GameTheme.board)
        .foregroundStyle(GameTheme.boardInk)
        .accessibilityIdentifier("careerJournalMatchScroll")
    }

    private func historicalMetrics(_ metrics: [MatchResultSummary.Metric]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ManagementTheme.Space.inline),
                                count: typeSize.isAccessibilitySize ? 1 : 2), spacing: ManagementTheme.Space.inline) {
            ForEach(metrics) { metric in
                HStack(alignment: .firstTextBaseline, spacing: ManagementTheme.Space.inline) {
                    Text(metric.label).managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                    Spacer(minLength: 0)
                    Text(metric.value).managementFont(.sectionTitle).monospacedDigit()
                }
                .padding(ManagementTheme.Space.inline)
                .background(GameTheme.board, in: ManagementStepFrame())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(metric.label), \(metric.value)")
                .accessibilityValue(metric.value)
                .accessibilityIdentifier("gameResult-" + metric.id)
            }
        }
    }

    @ViewBuilder private func historicalInnings(_ match: CareerMatch) -> some View {
        if match.inningScores != nil {
            VStack(spacing: ManagementTheme.Space.micro) {
                historicalInningRow("이닝", away: match.extraInnings == nil ? "원정" : CareerTeamDirectory.name(match.playerRecords?.away.teamID ?? "",schools:schools), home: match.extraInnings == nil ? "홈" : CareerTeamDirectory.name(match.playerRecords?.home.teamID ?? "",schools:schools), heading: true)
                    .accessibilityHidden(true)
                ForEach(1...match.displayedInnings, id: \.self) { inning in
                    let away = MatchBroadcastData.inningMark(match, home: false, inning: inning)
                    let home = MatchBroadcastData.inningMark(match, home: true, inning: inning)
                    historicalInningRow("\(inning)회", away: away, home: home)
                        .background(GameTheme.board.opacity(0.8), in: ManagementStepFrame())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(inning)회, 원정 \(away)점, 홈 " + (home == "X" ? "미실시" : home + "점"))
                        .accessibilityValue("\(away),\(home.lowercased())")
                        .accessibilityIdentifier("careerJournalMatchInning-\(inning)")
                }
                if MatchBroadcastData.inningMark(match, home: true, inning: 9) == "X" {
                    Text("X · 홈팀 9회 말 공격 미실시").managementFont(.helper).foregroundStyle(GameTheme.boardMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, ManagementTheme.Space.micro)
                }
            }
        } else {
            Text("이 경기는 이닝별 득점이 저장되지 않았습니다.")
                .managementFont(.body).foregroundStyle(GameTheme.boardMuted)
                .accessibilityIdentifier("careerJournalMatchInningsMissing")
        }
    }

    private func historicalInningRow(_ inning: String, away: String, home: String, heading: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ManagementTheme.Space.inline) {
            Text(inning).frame(maxWidth: .infinity, alignment: .leading)
            Text(away).frame(maxWidth: .infinity)
            Text(home).frame(maxWidth: .infinity)
        }
        .managementFont(.label).monospacedDigit()
        .foregroundStyle(heading ? GameTheme.boardMuted : GameTheme.boardInk)
        .padding(.horizontal, ManagementTheme.Space.inline)
        .padding(.vertical, ManagementTheme.Space.micro)
    }

    private func results(_ match: CareerMatch, record: CareerMatchRecord) -> some View {
        let summary = MatchResultSummary(match: match, fatigueBefore: record.fatigueBefore, fatigueAfter: record.fatigueAfter)
        let (home, away) = teamNames(match, record: record)
        let highlights = MatchHighlights(match: match, homeName: home, awayName: away)
        let report = MatchPlayerReportData(summary: summary)
        return VStack(alignment: .leading, spacing: 16) {
            playerReport(summary, home: home, away: away, saved: true)
            Text("재열기는 기록·XP·피로를 추가 반영하지 않습니다.")
                .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
            substitutionJournalButton(match, record: record)
            gameHistoryButton(match, record: record)
            GamePanel(title: "경기 하이라이트", onBoard: true) {
                Text("홈런 \(highlights.homeRunCount)개 · 수비·주루 \(highlights.fieldCount)개")
                    .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                Button("하이라이트 보기") {
                    let names = MatchPitchEventNames(match: match, careerName: player.name)
                    activeHighlights = highlights.rows.map { BroadcastClip.player(row: $0, names: names, careerName: player.name) }
                }
                    .buttonStyle(MatchPixelButtonStyle(primary: true)).accessibilityIdentifier("openMatchHighlights")
            }
            JournalDisclosure(title: "세부 경기 기록", identifier: "gameResultDetails") {
                historicalMetrics(report.other)
                if let decision = match.clubSelection {
                    Text(decision.appearance ? "주전 기용 · 경기 시작 때 고정" : decision.rotationDay ? "벤치 · 개인 성적/XP 없음" : "로테이션 휴식 · 개인 성적/XP 없음")
                        .font(.subheadline).accessibilityIdentifier("matchSelectionResult")
                }
                if let decisions = match.playerRecords?.decisions, decisions.settled,
                   let winner = decisions.winner, let loser = decisions.loser {
                    Text("승리투수 " + (winner == player.id.uuidString ? player.name : match.benchName(winner,careerName:player.name))
                         + " · 패전투수 " + (loser == player.id.uuidString ? player.name : match.benchName(loser,careerName:player.name)))
                        .font(.body).accessibilityIdentifier("gamePitcherDecision")
                }
                additionalResultPanels(match, record: record, summary: summary)
            }
            CareerProjectNextActions(player:player,calendar:calendar)
            Button("경기 화면 닫기") { dismiss() }.buttonStyle(MatchPixelButtonStyle(primary: completionNavigation == nil)).accessibilityIdentifier("gameReturnHome")
        }.accessibilityElement(children: .contain)
    }

    private func playerReport(_ summary: MatchResultSummary, home: String, away: String, saved: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if summary.match.mercyRule == nil, let notice = MatchBroadcastData.extraNotice(summary.match, homeName: home, awayName: away) {
                Text(notice).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                    .accessibilityIdentifier("gameEndRule")
            }
            if summary.match.mercyRule?.endedHalf != nil, summary.match.role == "batter", summary.match.appearance {
                MatchMercyPlateSummary(match: summary.match, name: player.name, teamName: summary.match.isHome ? home : away, schools: schools)
            }
            MatchPlayerReport(data: MatchPlayerReportData(summary: summary), name: player.name, number: player.jerseyNumber,
                              ownTeam: summary.match.isHome ? home : away, opponent: summary.match.isHome ? away : home, showsSaved: saved) {
                DetailGamePortrait(role: player.role, appearance: renderAppearance, number: player.jerseyNumber,
                                   hand: player.throwingHandRaw, label: player.name + "의 경기 도트")
            }
        }
    }
    @ViewBuilder private func additionalResultPanels(_ match: CareerMatch, record: CareerMatchRecord, summary: MatchResultSummary) -> some View {
        if let experience = match.positionExperience {
            GamePanel(title: "실전 포지션 성장 · " + experience.position.label, onBoard: true) {
                Text("수비 참여 \(experience.events.count)회 · 아웃 성공 \(experience.successes)회")
                    .font(.subheadline).accessibilityIdentifier("gamePositionParticipation")
                Text("XP +\(experience.gainedXP, specifier: "%.1f") · 숙련 \(experience.before.mastery, specifier: "%.1f") → \(experience.after.mastery, specifier: "%.1f")")
                    .font(.headline).foregroundStyle(GameTheme.growth).accessibilityIdentifier("gamePositionGrowth")
                Text("잔여 XP \(experience.after.xp, specifier: "%.1f") / 100 · 다음 새 경기 반영")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
        }
        GamePanel(title: "적용 특성 · 마지막 개인 경합", onBoard: true) {
            Text(summary.traitMessage).font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("gameResultTraitStatus")
            if record.appearance, let play = match.lastFieldPlay {
                let detailed=match.fieldPlays?.last { $0.ownParticipation || $0.ownBatter }
                let base=(detailed?.secondThrow?.ownThrower == true || detailed?.ownBatter == true && detailed?.secondThrow != nil) ? 1 : detailed?.targetBase ?? 1
                let perspective=detailed?.ownBatter == true && detailed?.targetRunner != 0 ? "내 타석" : "내 \(play.ownDefense ? "수비" : "주루")"
                Text(detailed?.misplay != nil && detailed?.ownBatter == true ? "내 타석 · 실책/추가 진루" : detailed?.misplay != nil ? "내 수비 참여 · \(play.safe ? "성공 보너스 없음" : "확정 아웃 성공")" : detailed?.fly?.caught == true && detailed?.relay?.ownThrower != true ? (play.ownDefense ? "내 수비 · 뜬공 포구 아웃" : "내 타석 · 뜬공 아웃") : "\(perspective) · \(base == 4 ? "홈" : "\(base)루") \(play.safe ? "세이프" : "아웃")")
                    .font(.headline).foregroundStyle(GameTheme.gold)
                Text(play.failedFielding != nil ? String(format:"실책 시점 %.2f초 / 회수 %.2f초",play.runnerTime,play.ballTime) : play.caughtFly == true ? String(format:"포구 준비 %.2f초 / 공 도착 %.2f초",play.ballTime,play.runnerTime) : String(format:"대상 주자 %.2f초 / 공 %.2f초",play.runnerTime,play.ballTime))
                    .font(.caption.monospaced()).accessibilityIdentifier("gameFieldResult")
                if let delay = play.positionDelay {
                    Text("위치 적응 준비 \(delay, specifier: "%.3f")초").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }
                ForEach(summary.appliedTraits) { trait in
                    HStack(alignment: .top, spacing: 8) {
                        TraitPixelIcon(trait: trait).frame(width: 28, height: 28).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(trait.label).font(.headline).foregroundStyle(GameTheme.gold)
                            Text(trait.effect).font(.caption)
                        }
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("gameResultTrait-" + trait.rawValue)
                }
            }
        }
        if let preparation = match.preparation, let outcome = MatchPlanOutcome.make(match: match) {
            DisclosureGroup("경기 전 계획 · 수행 근거") {
                MatchPlanOutcomePanel(preparation: preparation, outcome: outcome)
            }.tint(GameTheme.gold).accessibilityIdentifier("gamePlanDetails")
        }
        if let change = match.ownPitcherChange {
            DisclosureGroup("투수 교체 · 책임 주자 상세") {
                PitcherChangePanel(change: change, finalRuns: match.line.runsAllowed, appearance: renderAppearance)
            }.tint(GameTheme.gold).accessibilityIdentifier("pitcherChangeDetails")
        }
        MatchProjectFeedbackPanel(feedback:match.projectFeedback)
    }
    private func openGameInformation() {
        guard !inputLocked, !fieldCoversArena, let match = displaySnapshot.match else { return }
        if informationFixtureID != record?.fixtureID {
            informationFixtureID = record?.fixtureID
            informationTab = .lineup
            historySelection = MatchHistorySelection()
        }
        gameDetailsSnapshot = GameInformationSnapshot(match: match)
        recordRunningLifecycle("information-opened")
    }
    private func historyProjection(_ match: CareerMatch, record: CareerMatchRecord) -> MatchGameHistory {
        let names = teamNames(match, record: record)
        return MatchGameHistory(match: match, fixtureID: record.fixtureID, careerName: player.name,
                                homeName: names.home, awayName: names.away)
    }
    private func gameHistoryButton(_ match: CareerMatch, record: CareerMatchRecord) -> some View {
        Button { gameHistory = historyProjection(match, record: record) } label: {
            HStack(spacing: 8) {
                Text("경기 이력").font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(GameTheme.boardInk)
            .disabled(presenting || clock.running || committing || retrySave != nil || fieldCoversArena)
            .accessibilityHint("이닝별 양 팀의 타석과 교체, 당시 점수와 주자 변화를 확인합니다.")
            .accessibilityIdentifier("openGameHistory")
    }
    private func lineupComparison(_ match: CareerMatch) -> MatchLineupComparison {
        let homeID = match.playerRecords?.home.teamID ?? match.npcAttack?.home.teamID ?? match.npcFielders?.home.teamID
        let awayID = match.playerRecords?.away.teamID ?? match.npcAttack?.away.teamID ?? match.npcFielders?.away.teamID
        return MatchLineupComparison(match: match, fixtureID: record?.fixtureID, careerName: player.name,
            homeName: homeID.map { CareerTeamDirectory.name($0, schools: schools) } ?? "홈 팀",
            awayName: awayID.map { CareerTeamDirectory.name($0, schools: schools) } ?? "원정 팀", gameDate: record?.gameDate)
    }
    private func gameInformation(_ match: CareerMatch) -> some View {
        NavigationStack {
            VStack(spacing: 0) {
                MatchRecordTabs(selection: $informationTab).padding(16)
                if informationTab == .history, let record {
                    MatchGameHistoryView(history: historyProjection(match, record: record), selection: $historySelection, embedded: true, role: player.role, appearance: renderAppearance)
                } else {
                  ScrollView {
                    VStack(spacing: 16) {
                        if let plan = match.preparation {
                            NavigationLink("경기 계획 · " + plan.choice.label) {
                                MatchOpponentCenter(analysis: plan.analysis, fielders: match.npcFielders?.team(home: !match.isHome),
                                    ownRole: match.role, ownRatings: MatchOpponentCenter.ratings(player: player, stats: match.abilityStats, match: match),
                                    teamName: CareerTeamDirectory.name(plan.analysis.teamID, schools: schools), ownTeamName: CareerTeamDirectory.name((try? calendar.teamID(for: player, on: GameDate(record?.gameDate ?? player.gameDate))) ?? player.schoolID, schools: schools),
                                    date: record?.gameDate ?? player.gameDate, activePitcher: match.opponentPitcher, season: plan.season, locked: true,
                                    progress: MatchPlanOutcome.make(match: match, includingLive: true), choice: .constant(plan.choice))
                            }.frame(minHeight: 44).accessibilityIdentifier("openLiveGamePlan")
                        }
                        MatchLineupComparisonView(comparison: lineupComparison(match), schools: schools)
                        MatchNPCFieldersPanel(match: match, schools: schools)
                    }.padding(16)
                  }.accessibilityIdentifier("gameInformationScroll")
                }
            }.background(GameTheme.board).foregroundStyle(GameTheme.paper)
                .navigationTitle("경기 정보").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("닫기") { gameDetailsSnapshot = nil }.frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("closeGameDetails")
                            .accessibilityValue(qaReopenReadValue)
                    }
                }
        }.preferredColorScheme(.dark)
    }
    private var gameSurface: AnyView {
        AnyView(GeometryReader { geometry in
            if let record, let savedMatch = displaySnapshot.match {
                let match = visualSnapshot ?? savedMatch
                if historyRecordKey != nil {
                    historicalResults(savedMatch, record: record)
                } else if match.completed {
                    ScrollView {
                        VStack(spacing: 10) {
                            broadcast(arrivedSnapshot ?? match, record: record)
                            if let liveEnding, !fieldCoversArena, !reduced {
                                CareerReactionPlayback(reaction: liveEnding)
                                    .frame(height: min(185, geometry.size.width * 0.47))
                                    .clipped()
                                    .task {
                                        try? await Task.sleep(for: .milliseconds(1340))
                                        if !Task.isCancelled { self.liveEnding = nil }
                                    }
                            }
                            if !fieldCoversArena {
                                if assessmentID != nil { assessmentResults(match) } else { results(match, record: record) }
                            }
                        }.padding(8)
                    }.accessibilityHidden(fieldCoversArena)
                } else {
                    let available = geometry.size
                    GameContentLayer { AnyView(liveGame(match, record: record, available: available)) }
                }
            } else {
                VStack {
                    Text(error ?? "경기 불러오는 중")
                    Button("다시 확인") { load() }.buttonStyle(MatchPixelButtonStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        })
    }

    private func gameReplayLayers(_ content: AnyView) -> AnyView {
        AnyView(
            content
                .allowsHitTesting(activeHighlights == nil)
                .accessibilityHidden(activeHighlights != nil)
                .overlay {
                    if let replay, let saved = displaySnapshot.match {
                        GameContentLayer { AnyView(inplayStage(replay, match: visualSnapshot ?? saved)) }
                    }
                    if let homeRunReplay, let saved = displaySnapshot.match {
                        GameContentLayer { AnyView(homeRunStage(homeRunReplay, match: visualSnapshot ?? saved)) }
                    }
                    if let activeHighlights, let saved = displaySnapshot.match {
                        MatchHighlightsView(source: broadcastSource(saved), clips: activeHighlights, schools: schools) { self.activeHighlights = nil }
                    }
                }
        )
    }

    private func gameBroadcastLayer(_ content: AnyView) -> AnyView {
        AnyView(
            content
                .allowsHitTesting(instant == nil)
                .accessibilityHidden(instant != nil)
                .overlay {
                    if let instant, let saved = displaySnapshot.match {
                        BroadcastViewer(source: broadcastSource(saved), clip: instant, slow: true) {
                            self.instant = nil
                            if case .field(let play) = instant.row.play,
                               play.pitchEvent != nil || play.runningEvent != nil || play.review != nil { return }
                            replay = nil; homeRunReplay = nil; fieldHandoff = nil; presenting = false
                            visualSnapshot = nil; arrivedSnapshot = nil; fieldResolved = false
                        }
                    }
                }
        )
    }

    private func gameNavigation(_ content: AnyView) -> AnyView {
        AnyView(
            content
                .toolbar((replay != nil || homeRunReplay != nil || activeHighlights != nil) ? .hidden:.visible,for:.navigationBar)
                .background(Color(hex: 0x18334b)).foregroundStyle(Color(hex: 0xeee9cd))
                .navigationTitle(historyRecordKey == nil ? player.role.label+(assessmentID == nil ? " 경기":" 평가전") : "경기 기록").navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color(hex: 0x18334b), for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    if historyRecordKey == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            Menu {
                                Button("경기 조작 안내") { showControlGuide = true }
                                if assessmentID == nil {
                                    Button("벤치·불펜") {showingBench=true}.accessibilityIdentifier("openBench")
                                }
                                Button("경기 계획·출전 선수") { openGameInformation() }
                                    .accessibilityIdentifier("openGameDetails")
                                if let saved = displaySnapshot.match {
                                    if let last = saved.running?.events.last {
                                        Button("직전 주루 다시 보기") { openRunningEvent(last, match: saved) }
                                            .accessibilityIdentifier("replayLastRunningEvent")
                                    }
                                    if let sequence = saved.lastManual?.pitchEventSequence,
                                       let event = saved.pitchEvents?.events.first(where: { $0.sequence == sequence }), let play = event.play {
                                        Button("직전 투구 진루 다시 보기") { openSavedFieldPlay(play, match: saved) }
                                            .accessibilityIdentifier("replayLastPitchEvent")
                                    }
                                    if let last = saved.fieldPlays?.last {
                                        Button("직전 수비·주루 다시 보기") {
                                            openSavedFieldPlay(last, match: saved)
                                        }.accessibilityIdentifier("replayLastFieldPlay")
                                    }
                                    if let last = saved.homeRuns?.last {
                                        Button("최근 홈런 다시 보기") {
                                            openSavedHomeRun(last, match: saved)
                                        }.accessibilityIdentifier("replayLastHomeRun")
                                    }
                                }
                                if let stop = displaySnapshot.match?.weather?.stops.last {
                                    Button("중단 안내 다시 보기") { weatherNoticeEvent = stop; weatherNotice = true }
                                        .accessibilityIdentifier("weatherNoticeReplay")
                                }
                                BroadcastSettings()
                                Picker("인플레이 재생",selection:Binding(get:{fieldPlaybackMode.menuValue},set:{fieldPlaybackRaw=$0})) {
                                    ForEach(FieldPlaybackMode.allCases,id:\.rawValue) { mode in Text(mode.label).tag(mode.rawValue) }
                                }
                            } label: { Text("메뉴").font(.caption.bold()).frame(minWidth:44,minHeight:44) }
                                .disabled(inputLocked).accessibilityIdentifier("gamePlaybackMenu").accessibilityValue(fieldPlaybackMode.label)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            if let record, !record.completed {
                                Button(record.appearance ? "자동" : "팀 진행") { confirmAutomatic = true }
                                    .font(.caption.bold()).frame(minWidth: 44, minHeight: 44)
                                    .disabled(inputLocked).accessibilityIdentifier("gameAutomatic")
                            }
                        }
                    }
                }
        )
    }

    var body: some View {
        #if DEBUG
        let _ = MatchRenderMetrics.bodyEvaluated("career")
        #endif
        // Compose in order so the device never retains every layer’s stack frame at once.
        let replays = gameReplayLayers(gameSurface)
        let broadcast = gameBroadcastLayer(replays)
        let navigation = gameNavigation(broadcast)
        let weather = gameWeatherSurface(navigation)
        let input = gameInputSheets(weather)
        let records = gameRecordSheets(input)
        let running = gameRunningSurface(records)
        let entry = gameEntryLifecycle(running)
        let scene = gameSceneLifecycle(entry)
        return gameConfirmationSurface(scene)
            .onChange(of: displaySnapshot.match?.completed) { prior, current in
                guard prior == false, current == true, historyRecordKey == nil, !reduced,
                      let match = displaySnapshot.match else { liveEnding = nil; return }
                liveEnding = InplayReaction.ending(match, own: renderAppearance, number: player.jerseyNumber)
            }
            .onChange(of: displaySnapshot.match?.bench?.changes) { prior, changes in
                guard let prior, let changes, let match = displaySnapshot.match, !reduced, !runningVoiceOver,
                      historyRecordKey == nil, changes.count > prior.count else { benchExchange = nil; return }
                benchExchange = RecordedExchange.career(match, previous: prior, own: renderAppearance,
                                                        number: player.jerseyNumber, name: player.name)
            }
            .onChange(of: showingBench) { _, open in if open { benchExchange = nil } }
    }
    // Bound each presentation type: one deeply nested modifier chain can exhaust a device's main-thread stack.
    private func gameWeatherSurface(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .managementAlert("경기 공지", isPresented: $weatherNotice, identifier: "weatherNotice") {
            Button("확인") {
                // 접근성 실행에서도 공지만 닫고, 경기 재개는 별도 입력으로 남긴다.
                weatherNotice = false
                performWeather(resume: false)
            }.accessibilityIdentifier("weatherNoticeConfirm")
        } message: {
            if let match = displaySnapshot.match, let event = weatherNoticeEvent {
                Text(match.weather?.kind == .snow ? "강설로 경기 중단" : "우천으로 경기 중단").font(.headline)
                if event.resumed {
                    Text("지난 중단 안내 · \(event.nextPitch-1)구 이후 중단, 같은 타석에서 재개했습니다.")
                } else {
                    MatchWeatherSituation(match: match)
                    Text(event.disposition == .carry
                        ? "원 경기일에는 재개할 수 없어 같은 경기를 이월합니다. 재개 명단과 예정일을 확인해 주세요. 확인은 안내만 닫습니다."
                        : "다음 \(event.nextPitch)구 · 같은 타석에서 이어갑니다. 확인은 안내만 닫습니다.")
                }
            }
        }
        .task(id: weatherEntryKey) { prepareWeatherPresentation() }
        .task(id: weatherTimerKey) {
            guard let key = weatherTimerKey else { return }
            do {
                while weatherWait.remaining > 0 {
                    try await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, key == weatherTimerKey else { return }
                    weatherWait.advance(0.1, active: true)
                }
                announceWeatherReady()
            } catch { }
        }
        .onChange(of: reduced) { _, value in if value { weatherWait.skip() } }
        .onChange(of: runningVoiceOver) { _, value in if value { weatherWait.skip() } }

        )
    }
    private func gameInputSheets(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .sheet(isPresented: Binding(get: { lastPitchReceipt != nil }, set: { if !$0 { lastPitchReceipt = nil } })) {
            NavigationStack {
                ScrollView {
                    if let result = lastPitchReceipt {
                        GamePanel(title: "직전 투구 판정", onBoard: true) {
                            Text(lastPitchSummary(result)).font(.headline).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("lastPitchReceiptSummary")
                            PitchCourseDiagram(recommended: result.pitchAim?.recommended, target: result.pitchAim?.target,
                                               actual: PitchTarget(x: result.x, y: result.y)).frame(maxWidth: 180)
                            Text("실제 가로 \(Int((result.x * 100).rounded())), 세로 \(Int((result.y * 100).rounded()))")
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                        }.padding(16)
                    }
                }.background(GameTheme.board).foregroundStyle(GameTheme.paper).navigationTitle("직전 판정 다시 보기")
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("닫기") { lastPitchReceipt = nil }.frame(minWidth: 44, minHeight: 44) } }
            }
        }
        .sheet(isPresented: $showControlGuide) {
            NavigationStack {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        GamePanel(title:typeSize.isAccessibilitySize ? "타격 · 방향 버튼으로 조준":"타격 · 쓸어서 조준하고 탭",onBoard:true) {
                            Text(typeSize.isAccessibilitySize ? "위아래로 스크롤하여 조작부로 이동합니다. 방향 버튼으로 방망이 위치를 옮기고 투구를 요청한 뒤, 공이 도착할 때 타격 버튼이나 경기장을 탭하여 스윙·번트합니다.":"공 대기 중 탭하면 투구를 요청합니다. 화면을 쓸어 방망이 위치를 옮기고, 공이 도착할 때 탭하여 스윙·번트합니다.")
                            Text("입력하지 않으면 지켜보기로 판정합니다. 파랑은 빠름, 금색 중앙은 정타, 주황은 늦음입니다.")
                        }
                        GamePanel(title:"투구 · 구종과 코스를 먼저",onBoard:true) {
                            Text("구종 선택 버튼에서 구종을 고릅니다. 포수 추천을 기본으로 쓰고 목표를 변경할 수 있습니다. 준비 후 릴리스 구간에서 놓으면 투구합니다.")
                            Text("파란 마름모는 추천, 금색 십자는 목표, 야구공은 실제 도착입니다. 준비·비행 중 선택은 잠깁니다.")
                        }
                        Text("날씨 계획이 있는 경기는 비·눈과 중단 상태를 표시합니다. 과거 경기의 예시 날씨는 경기 판정에 반영되지 않습니다.").font(.subheadline)
                    }.padding(16)
                }.background(GameTheme.board).foregroundStyle(GameTheme.paper).navigationTitle("경기 조작 안내")
                    .toolbar {ToolbarItem(placement:.topBarTrailing) {Button("닫기") {showControlGuide=false;battingGuideSeen=true}.frame(minWidth:44,minHeight:44)}}
            }
        }
        .sheet(item: $catchComparison) { event in
            PitchCatchComparison(event: event, role: player.role, appearance: renderAppearance)
        }
        .sheet(isPresented: $showingBench, onDismiss: {
            if let record {do {_ = try displaySnapshot.refresh(record);cancelInput();scene.cancelDelivery()} catch {self.error=error.localizedDescription}}
        }) {
            if let record {MatchBenchSheet(player:player,calendar:calendar,record:record)}
        }
        .sheet(isPresented: $showingResumeRoster, onDismiss: {
            if let record { do { _ = try displaySnapshot.refresh(record) } catch { self.error = error.localizedDescription } }
        }) {
            if let record { MatchResumeRosterSheet(player: player, calendar: calendar, record: record, schools: schools) }
        }

        )
    }
    private func gameRecordSheets(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .sheet(item: $gameDetailsSnapshot) { snapshot in gameInformation(snapshot.match) }
        .sheet(item: $gameHistory) { history in
            NavigationStack { MatchGameHistoryView(history: history, role: player.role, appearance: renderAppearance).id(history.id) }
        }
        .sheet(item: $substitutionJournal) { journal in
            NavigationStack {
                MatchSubstitutionJournalView(journal: journal)
                    .navigationTitle("교체 일지").navigationBarTitleDisplayMode(.inline)
                    .toolbarBackground(GameTheme.boardPanel, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .toolbarColorScheme(.dark, for: .navigationBar)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("닫기") { substitutionJournal = nil }
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("closeSubstitutionJournal")
                        }
                    }
            }.preferredColorScheme(.dark).presentationDragIndicator(.visible)
        }
        .sheet(item: $runnerDetails) { details in
            NavigationStack {
                MatchRunnerDetailsView(details: details)
                    .navigationTitle("베이스 주자").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("닫기") { runnerDetails = nil }.frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("closeRunnerDetails")
                        }
                    }
            }.preferredColorScheme(.dark).presentationDragIndicator(.visible)
        }

        )
    }
    private func gameRunningSurface(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .task(id: runningTimerToken) {
            recordRunningLifecycle("gate-changed")
            guard let token = runningTimerToken else { return }
            runningCountdown = 5
            recordRunningLifecycle("countdown-start")
            do {
                for remaining in (1...5).reversed() {
                    runningCountdown = remaining
                    recordRunningLifecycle("tick")
                    try await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, token == runningTimerToken else { return }
                }
                recordRunningLifecycle("automatic-next")
                performRunning()
            } catch { recordRunningLifecycle("countdown-cancelled") }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            runningVoiceOver = UIAccessibility.isVoiceOverRunning
            recordRunningLifecycle("voiceover-changed")
        }
        .onChange(of: clock.running) { _, running in if running { runnerDetails = nil; selectedRunner = nil; gameDetailsSnapshot = nil; gameHistory = nil } }
        .onChange(of: committing) { _, saving in if saving { runnerDetails = nil; selectedRunner = nil; gameDetailsSnapshot = nil; gameHistory = nil } }
        .onChange(of: fieldResolved) { _, resolved in if !resolved { runnerDetails = nil; selectedRunner = nil } }

        )
    }
    private func gameEntryLifecycle(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .gameMusic(nil,priority:100)
        .onAppear {
            if historyRecordKey != nil {
                load()
                return
            }
            matchVisibility?(true)
            #if DEBUG
            if livePerformanceQA {MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true;MatchRenderMetrics.mark("career.enter")}
            if livePerformanceQA,ProcessInfo.processInfo.arguments.contains("-qa-full-career-root") {
                let identity:[String:String]=["pid":String(ProcessInfo.processInfo.processIdentifier),"role":player.role.rawValue,
                    "bundle":Bundle.main.bundleIdentifier ?? "","session":(try? LiveCareerQA.storeURL(arguments:ProcessInfo.processInfo.arguments,bundleID:Bundle.main.bundleIdentifier).lastPathComponent) ?? ""]
                if let data=try? JSONEncoder().encode(identity) {
                    try? data.write(to:FileManager.default.temporaryDirectory.appendingPathComponent("qa-v121-root-identity.json"),options:.atomic)
                }
            }
            #endif
            // 첫 투구 중 수비 원화 명세를 동기 해석하지 않도록 경기 입장 때 준비한다.
            _ = FieldRasterArt.manifest
            load(); configureScene();prepareFieldAssets()
        }
        .onChange(of: record.map(MatchDisplaySnapshot.Token.init)) { _, _ in
            guard let record else { return }
            do { try displaySnapshot.refresh(record) } catch { self.error = error.localizedDescription }
        }
        #if DEBUG
        .task {await runLiveCareerQA()}
        .onChange(of:legacyClockQA) {_,_ in }
        .onChange(of:fieldCoversArena) {_,covered in
            guard ProcessInfo.processInfo.arguments.contains("-match-render-performance") else {return}
            if livePerformanceQA {
                MatchRenderMetrics.mark(covered ? "career.inplay.enter":"career.inplay.exit")
                if !covered {MatchRenderMetrics.exportLive(role:player.role.rawValue+"-actual-inplay-\(Int(ProcessInfo.processInfo.systemUptime*1000))")}
                return
            }
            if covered {MatchRenderMetrics.reset();MatchRenderMetrics.enabled=true}
            else {MatchRenderMetrics.exportLive(role:player.role.rawValue+(preparesFieldMotion ? (ProcessInfo.processInfo.arguments.contains("-field-canvas-comparison") ? "-canvas":"-sprite"):"-baseline"));MatchRenderMetrics.enabled=false}
        }
        #endif

        )
    }
    private func gameSceneLifecycle(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .onChange(of: "\(opponentSide):\(displayedOpponentID ?? ""):\(teammateBatterID ?? "")") { _, _ in
            if historyRecordKey == nil { configureScene() }
        }
        .onChange(of: stadiumBoardContent) { _, value in scene.setStadiumBoard(value) }
        .onChange(of: displaySnapshot.match?.benchWindow) { _, _ in updatePitchRunners() }
        .onChange(of: displayedBatterTurn) { old, new in
            // 같은 타석의 파울 자세는 유지하고, 새 타자가 표시될 때만 준비 자세로 돌아간다.
            if old != nil, new != nil, !presenting {
                scene.cancelDelivery()
                updatePitchRunners()
            }
        }
        .onChange(of: presenting) { previous, current in
            if current { benchExchange = nil }
            if previous && !current { pitchTarget = nil; updatePitchRunners() }
            if current { runnerDetails = nil }
        }
        .onChange(of: displaySnapshot.match?.playerRecords?.runners) { _, _ in
            if !presenting { updatePitchRunners() }
        }
        .task(id: pulseAt) {
            guard pulse != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            if !Task.isCancelled { pulse = nil }
        }
        .onDisappear {
            guard historyRecordKey == nil else { return }
            #if DEBUG
            if livePerformanceQA {MatchRenderMetrics.mark("career.exit");MatchRenderMetrics.exportLive(role:player.role.rawValue+"-actual-career-\(Int(ProcessInfo.processInfo.systemUptime*1000))");MatchRenderMetrics.enabled=false}
            #endif
            cancelFieldAssets()
            cancelInput()
            matchVisibility?(false)
        }
        .onChange(of: scenePhase) { _, phase in
            recordRunningLifecycle("scene-changed")
            guard historyRecordKey == nil else { return }
            if phase != .active {
                #if DEBUG
                if livePerformanceQA {MatchRenderMetrics.mark("career.inactive");MatchRenderMetrics.exportLive(role:player.role.rawValue+"-actual-career-interrupted-\(Int(ProcessInfo.processInfo.systemUptime*1000))")}
                #endif
                cancelFieldAssets()
                // 저장된 비교·주루 읽기는 짧은 비활성화에도 유지한다. 실제 백그라운드와 미확정 입력은 취소한다.
                let readsComparison = catchComparison != nil && fieldResolved && activePitchEvent != nil && attempt == nil && !committing
                let readsRunning = phase == .inactive && (activeRunningEvent != nil || replay?.review != nil || homeRunReplay?.review != nil) && attempt == nil && !committing && retrySave == nil && !clock.running
                if readsComparison || readsRunning {
                    scene.cancelDelivery()
                } else {
                    cancelInput()
                }
            } else if !fieldAssetsReady,fieldAssetsTask == nil {prepareFieldAssets()}
        }

        )
    }
    private func gameConfirmationSurface(_ content: AnyView) -> AnyView {
        AnyView(
            content
        .managementConfirmationDialog(canAdvanceToNextAppearance ? "어디까지 자동으로 진행할까요?" : "남은 경기를 자동으로 진행할까요?",
                                      isPresented: $confirmAutomatic, titleVisibility: .visible) {
            if canAdvanceToNextAppearance {
                Button(nextAppearanceLabel) { advanceToNextAppearance() }
                    .accessibilityIdentifier("gameAutomaticNextAppearance")
            }
            Button("진행하고 결과 저장", role: .destructive) { advance(.automatic) }
        } message: {
            Text(automaticMessage)
            if canAdvanceToNextAppearance {
                Text("‘진행하고 결과 저장’을 선택하면 경기 종료까지 진행하고 출전 성적과 피로를 반영합니다.")
            }
        }
        .managementAlert(historyRecordKey == nil ? "경기를 저장하지 못했습니다" : "저장된 경기 기록을 확인할 수 없습니다",
                         isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }), kind: .failure) {
            if let pending = retrySave {
                Button("같은 입력 다시 저장") {
                    error = nil
                    commit(pending)
                }.accessibilityIdentifier("retryGameInputFromAlert")
            }
            Button("확인", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        )
    }

}

/// 게이지만 프레임마다 갱신한다. 경기 정보·소속/연간 일정은 입력 시계의 관찰 대상에서 분리한다.
struct CareerMatchClockGauge: View {
    let clock: MatchInputClock
    let center: Double
    let good: Double
    let perfect: Double
    let label: String
    var batting = false
    var body: some View {
        #if DEBUG
        let _ = MatchRenderMetrics.bodyEvaluated("gauge")
        let phase = clock.phase
        #else
        let phase = clock.phase
        #endif
        MatchTimingGauge(phase: phase, center: center, good: good, perfect: perfect, label: label, batting: batting)
    }
}

private struct MatchControlsHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 110 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// Relative movement uses one origin for the whole gesture; crossing the threshold remains a swipe.
struct MatchBattingSwipe {
    let x: Double
    let y: Double
    private(set) var maxDistance = 0.0
    var isTap: Bool { maxDistance < 10 }
    mutating func move(_ translation: CGSize, field: CGSize) -> CGPoint {
        maxDistance = max(maxDistance, hypot(translation.width, translation.height))
        guard !isTap else { return CGPoint(x: x, y: y) }
        return CGPoint(x: min(1, max(0, x + translation.width / max(1, field.width * 0.65))),
                       y: min(1, max(0, y + translation.height / max(1, field.height * 0.65))))
    }
}

private struct MatchNPCFieldersPanel:View {
    let match:CareerMatch
    let schools:[School]
    @State private var expanded=false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Button(expanded ? "출전 야수 능력치 · 접기":"출전 야수 능력치 · 펼치기") {expanded.toggle()}
                .font(.subheadline.bold()).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
                .buttonStyle(.plain).accessibilityIdentifier("gameNPCFielders")
            if expanded {
                if let roster=match.npcFielders {
                    Text("NPC v\(roster.version) · \(roster.year)시즌 · 게임용 가상 기량")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                    ForEach([true,false],id:\.self) {home in
                        let team=roster.team(home:home)
                        Text(CareerTeamDirectory.name(team.teamID,schools:schools)+" · 기본 전력 \(Int(team.strength))")
                            .font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                        ForEach(team.players,id:\.id) {npc in
                            let own=home == match.isHome && match.appearance && (match.role != "pitcher" || match.ownPitcherActive) && npc.position == match.fieldStats?.position
                            let speed=own ? match.fieldStats?.speed ?? npc.speed:npc.speed
                            let defense=own ? match.fieldStats?.defense ?? npc.defense:npc.defense
                            let arm=own ? match.fieldStats?.arm ?? npc.arm:npc.arm
                            Text("\(own ? "내 선수" : npc.displayName) · \(npc.position) · 스피드 \(speed,specifier:"%.1f") / 수비 \(defense,specifier:"%.1f") / 송구 \(arm,specifier:"%.1f")")
                                .font(.caption.monospaced()).accessibilityIdentifier("gameNPC-"+(home ? "home-":"away-")+npc.position)
                        }
                    }
                    Text("내 선수는 실제 능력치·특성이 우선합니다. NPC 값은 훈련·재실행으로 다시 뽑지 않습니다.")
                        .font(.caption).foregroundStyle(GameTheme.boardMuted)
                } else {
                    Text("기존 경기 · 일반 야수는 스피드/수비/송구 60 기준 유지")
                        .font(.caption).accessibilityIdentifier("gameNPCLegacy")
                }
            }
        }.padding(10).background(GameTheme.boardPanel)
            .overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:1))
    }
}

private struct MatchArenaFrameKey:PreferenceKey {
    static let defaultValue:CGRect = .zero
    static func reduce(value:inout CGRect,nextValue:()->CGRect) {value=nextValue()}
}

// View-owned decoded data; store commands still validate the authoritative ledger.
@MainActor struct MatchDisplaySnapshot {
    struct Token: Equatable {
        let key: String
        let playerID: UUID
        let fixtureID: String
        let gameDate: String
        let opponentID: String
        let appearance: Bool
        let payload: Data
        let revision: Int
        let completed: Bool
        let fatigueBefore: Int
        let fatigueAfter: Int
        let rulesVersion: String
        init(_ record: CareerMatchRecord) {
            key=record.key;playerID=record.playerID;fixtureID=record.fixtureID;gameDate=record.gameDate
            opponentID=record.opponentID;appearance=record.appearance;payload=record.payload;revision=record.revision
            completed=record.completed;fatigueBefore=record.fatigueBefore;fatigueAfter=record.fatigueAfter;rulesVersion=record.rulesVersion
        }
    }
    private var token: Token?
    private var result: Result<CareerMatch, Error>?
    var match: CareerMatch? { try? result?.get() }
    #if DEBUG
    private(set) var decodeCount=0
    #endif
    @discardableResult mutating func refresh(_ record:CareerMatchRecord,committed:CareerCommittedManualInput) throws -> CareerMatch {
        guard committed.matches(record) else {return try refresh(record)}
        token=Token(record);result = .success(committed.updated)
        return committed.updated
    }
    @discardableResult mutating func refresh(_ record: CareerMatchRecord) throws -> CareerMatch {
        let next=Token(record)
        if token != next {
            token=next
            #if DEBUG
            decodeCount+=1
            #endif
            result=Result { try record.snapshot() }
        }
        guard let result else { throw MatchError.invalidRecord }
        return try result.get()
    }
}

enum FieldPlaybackMode: String, CaseIterable {
    case system, continuous, stills
    static var allCases:[Self] {[.system,.stills]}
    var menuValue:String {self == .continuous ? Self.system.rawValue:rawValue}
    var label: String {
        switch self {case .system,.continuous: "기본 재생";case .stills: "단계별 재생"}
    }
    func reducesMovement(system: Bool) -> Bool {
        switch self {case .system,.continuous: false;case .stills: true}
    }
}

/// Match the render lifecycle to the SKView's actual window, including its first attachment.
private struct MatchArenaSurface:UIViewRepresentable, @MainActor Equatable {
    let scene:BallparkScene
    let covered:Bool
    let role: PlayerRole
    static func ==(lhs:Self,rhs:Self)->Bool {lhs.scene === rhs.scene && lhs.covered == rhs.covered && lhs.role == rhs.role}
    func makeUIView(context:Context)->MatchArenaSKView {
        let view=MatchArenaSKView(frame:.zero)
        view.ignoresSiblingOrder=true
        // 고정 투구 원화 다음 장의 제출을 Core Animation 갱신에 맞춘다.
        if role == .pitcher { view.isAsynchronous = false }
        view.presentScene(scene)
        view.setCovered(covered)
        return view
    }
    func updateUIView(_ view:MatchArenaSKView,context:Context) {
        if view.scene !== scene {view.presentScene(scene)}
        view.setCovered(covered)
    }
    static func dismantleUIView(_ view:MatchArenaSKView,coordinator:()) {
        view.isPaused=true
        view.presentScene(nil)
    }
}

final class MatchArenaSKView:SKView {
    private var covered=false
    override init(frame:CGRect) {
        super.init(frame:frame)
        NotificationCenter.default.addObserver(self,selector:#selector(activated(_:)),name:UIScene.didActivateNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(deactivated(_:)),name:UIScene.willDeactivateNotification,object:nil)
    }
    required init?(coder:NSCoder) {fatalError("Storyboard initialization is not used")}
    deinit {NotificationCenter.default.removeObserver(self)}
    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshPause()
    }
    func setCovered(_ value:Bool) {
        covered=value;refreshPause()
    }
    private func refreshPause() {
        #if DEBUG
        MatchDrawableProbe.shared.register(self)
        #endif
        let shouldPause=covered || window?.windowScene?.activationState != .foregroundActive
        if isPaused != shouldPause {isPaused=shouldPause}
    }
    @objc private func activated(_ notification:Notification) {
        guard let ownScene=window?.windowScene,notification.object as? UIScene === ownScene else {return}
        refreshPause()
    }
    @objc private func deactivated(_ notification:Notification) {
        guard let ownScene=window?.windowScene,notification.object as? UIScene === ownScene else {return}
        isPaused=true
    }
}

#if DEBUG
@MainActor private final class CareerEnduranceLog {
    struct Sample:Codable {
        let at:Double;let elapsed:Double;let bytes:UInt64?;let thermal:Int;let lowPower:Bool;let active:Bool
        let battery:Float;let batteryState:Int;let inplay:Bool;let clip:Int
    }
    struct Clip:Codable {let index:Int;let at:Double;let resolved:Bool}
    struct Report:Codable {
        let sessionStore:String;let role:String;let targetSeconds:Int;let elapsed:Double;let reason:String
        let unchanged:Bool?;let sampleFile:String;let samples:[Sample];let clips:[Clip]
    }
    let began=ProcessInfo.processInfo.systemUptime
    let role:String,session:String,target:Int,sampleURL:URL
    private let stream:FileHandle
    private var samples:[Sample]=[]
    var clips:[Clip]=[],reason="complete"
    var elapsed:Double {ProcessInfo.processInfo.systemUptime-began}
    init(role:String,session:String,seconds:Int) throws {
        self.role=role;self.session=session;target=seconds
        sampleURL=FileManager.default.temporaryDirectory.appendingPathComponent("qa-endurance-\(role)-\(Int(began*1000)).jsonl")
        FileManager.default.createFile(atPath:sampleURL.path,contents:nil)
        stream=try FileHandle(forWritingTo:sampleURL)
    }
    func sample(inplay:Bool,clip:Int,force:Bool=false) throws {
        let now=ProcessInfo.processInfo.systemUptime
        guard force || now-(samples.last?.at ?? 0)>=3 else {return}
        let active=UIApplication.shared.applicationState == .active && UIApplication.shared.connectedScenes.contains {$0.activationState == .foregroundActive}
        let sample=Sample(at:now,elapsed:elapsed,bytes:MatchRenderMetrics.footprint(),thermal:ProcessInfo.processInfo.thermalState.rawValue,
                          lowPower:ProcessInfo.processInfo.isLowPowerModeEnabled,active:active,battery:UIDevice.current.batteryLevel,
                          batteryState:UIDevice.current.batteryState.rawValue,inplay:inplay,clip:clip)
        samples.append(sample)
        var data=try JSONEncoder().encode(sample);data.append(10);try stream.write(contentsOf:data)
        let progress=Report(sessionStore:session,role:role,targetSeconds:target,elapsed:elapsed,reason:"running",unchanged:nil,
                            sampleFile:sampleURL.lastPathComponent,samples:[sample],clips:clips.suffix(1).map {$0})
        try write(progress,name:"progress")
    }
    private func write(_ report:Report,name:String) throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("qa-endurance-\(name)-\(role).json")
        try JSONEncoder().encode(report).write(to:url,options:.atomic)
    }
    func finish(inplay:Bool,clip:Int,unchanged:Bool) throws {
        try sample(inplay:inplay,clip:clip,force:true)
        try write(Report(sessionStore:session,role:role,targetSeconds:target,elapsed:elapsed,reason:reason,unchanged:unchanged,
                         sampleFile:sampleURL.lastPathComponent,samples:samples,clips:clips),name:"final")
    }
    func close() {try? stream.close()}
}
#endif


struct CareerGameEntryView:View, @MainActor Equatable {
    let player:CareerPlayer
    let calendar:CareerCalendarState
    let schools:[School]
    static func ==(lhs:Self,rhs:Self)->Bool {
        lhs.player === rhs.player && lhs.calendar === rhs.calendar && lhs.schools == rhs.schools
    }
    @Environment(\.modelContext) private var context
    @State private var season: MatchOpponentSeason?
    @State private var analysis:MatchOppositionAnalysis?
    @State private var fielders:MatchNPCTeam?
    @State private var ownRatings:[String:Double]=[:]
    @State private var ownTeamName="내 팀"
    @State private var choice:MatchPlanChoice?
    @State private var date=""
    @State private var revision=0
    @State private var enterGame=false
    @State private var failure:String?
    var body:some View {
        Group {
            if enterGame {CareerGameView(player:player,calendar:calendar,schools:schools)}
            else {
                VStack(spacing:0) {
                    if let analysis {
                        MatchOpponentCenter(analysis:analysis,fielders:fielders,ownRole:player.roleRaw,ownRatings:ownRatings,
                            teamName:CareerTeamDirectory.name(analysis.teamID,schools:schools),ownTeamName:ownTeamName,
                            date:date,season:season,choice:$choice,onStart:start)
                    } else if failure == nil {ProgressView("오늘 상대 자료 확인 중").frame(maxWidth:.infinity,maxHeight:.infinity)}
                    if let failure {
                        VStack(spacing:8) {
                            Text(failure).foregroundStyle(GameTheme.gold).accessibilityIdentifier("gamePlanError")
                            Button("자료 다시 확인") {load()}.buttonStyle(MatchPixelButtonStyle())
                        }.padding(12)
                    }
                }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
                    .navigationTitle("상대 분석 · 경기 준비").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.dark,for:.navigationBar)
            }
        }.task {load()}
    }
    private func load() {
        do {
            let fixture=try CareerMatchStore.today(player:player,state:calendar)
            if let _=try CareerMatchStore.record(player:player,fixture:fixture,in:context) {enterGame=true;return}
            if !(try ClubSelectionStore.matchSelection(player:player,calendar:calendar,fixture:fixture,in:context)?.appearance ?? fixture.isAppearance(for:player.role)) {enterGame=true;return}
            let value=try CareerMatchStore.opposition(player:player,state:calendar)
            if let attack=value.attack {
                fielders=MatchNPCFielders.make(year:fixture.date.year,competition:attack.competition,homeID:fixture.homeID,awayID:fixture.awayID).team(home:fixture.homeID == value.teamID)
            }
            let profile=try PlayerAbilityStore.profile(playerID:player.id,in:context)
            let stats=profile.map {MatchAbilityStats(mental:$0.mental,velocity:$0.velocity,control:$0.control,stuff:$0.stuff,stamina:$0.stamina,fatigue:player.fatigue)}
            ownRatings=MatchOpponentCenter.ratings(player:player,stats:stats)
            ownTeamName=CareerTeamDirectory.name(try calendar.teamID(for:player,on:fixture.date),schools:schools)
            season = try CareerMatchStore.opponentSeason(player: player, state: calendar, analysis: value, in: context)
            analysis=value;date=player.gameDate;revision=calendar.revision
            choice=value.recommended(role:player.roleRaw);failure=nil
        } catch {analysis=nil;season=nil;failure=error.localizedDescription}
    }
    private func start() {
        guard let choice else {return}
        do {_ = try CareerMatchStore.startPrepared(player:player,state:calendar,choice:choice,date:date,revision:revision,in:context);enterGame=true;failure=nil}
        catch {failure=error.localizedDescription}
    }
}

struct MatchPlanOutcomePanel:View {
    let preparation:MatchPreparation
    let outcome:MatchPlanOutcome
    var body:some View {
        GamePanel(title:"GAME PLAN · 수행 결과",onBoard:true,contentSpacing:12) {
            Text(preparation.choice.label+" · "+outcome.label).font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("gamePlanOutcome")
            CareerManagementNote(title:"이번 계획의 측정 행동 · "+preparation.choice.primaryMeasure,detail:preparation.choice.criteria,identifier:"gamePlanMeasureResult")
            ForEach(Array(outcome.checks.enumerated()),id:\.offset) {_,check in
                Text(check.detail+" · "+(check.met ? "충족":"미달")).font(.subheadline)
            }
            Text("다음28일 보고서에 실제 경기 근거로 기록합니다. 추가 XP나 계약 적합도 보너스는 없습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }
}


// A read-only projection of the pregame/saved opponent. Only the existing start action writes a plan.
struct MatchOpponentCenter:View {
    enum Tab:String,CaseIterable {case pitcher,lineup,batter,plan
        var label:String {switch self {case .pitcher:"상대 투수";case .lineup:"9명 타선";case .batter:"타자 상세";case .plan:"경기 준비"}}
    }
    let analysis:MatchOppositionAnalysis
    let fielders:MatchNPCTeam?
    let ownRole:String
    let ownRatings:[String:Double]
    let teamName:String
    let ownTeamName:String
    let date:String
    var activePitcher:MatchNPCPitcher? = nil
    var season: MatchOpponentSeason? = nil
    var locked=false
    var progress:MatchPlanOutcome? = nil
    @Binding var choice:MatchPlanChoice?
    var onStart:(()->Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var tab=Tab.pitcher
    @State private var selected=2
    @State private var showSeason=false
    @State private var showStatsInfo=false
    private var team:MatchNPCAttackTeam? {analysis.attack}
    private var pitcher:MatchNPCPitcher? {activePitcher ?? team?.starter}
    private var batter:MatchNPCBatter? {team.flatMap {$0.ordered.indices.contains(selected) ? $0.ordered[selected]:nil}}
    private var ink:Color {GameTheme.boardInk}
    private func n(_ value:Double) -> String {String(format:"%.1f",value)}
    private func pitchName(_ code:String) -> String {switch code {case "four-seam":"포심";case "slider":"슬라이더";case "changeup":"체인지업";case "fork":"포크";default:code}}
    @MainActor static func ratings(player:CareerPlayer,stats:MatchAbilityStats?,match:CareerMatch?=nil) -> [String:Double] {
        var result=["컨택":match?.contact ?? player.contact,"파워":match?.power ?? player.power,"선구안":match?.discipline ?? player.discipline]
        if let stats {result["멘탈"]=stats.mental;result["제구"]=stats.control;result["구위"]=stats.stuff}
        return result
    }
    var body:some View {
        VStack(spacing:0) {
            tabBar
            ScrollViewReader {proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        VStack(alignment:.leading,spacing:5) {
                            if !typeSize.isAccessibilitySize {
                                Text("BM · MATCH CENTER").font(.caption2.monospaced().bold()).foregroundStyle(GameTheme.gold)
                            }
                            Text(tab.label).font(.title2.bold()).accessibilityIdentifier("opponentCenterTitle")
                            Text(teamName+" · "+ManagementDisplay.date(date)+(locked ? " · 저장된 경기 자료":" · 경기 시작 시 고정")).font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("oppositionTeam")
                        }.frame(maxWidth:.infinity,alignment:.leading).id("opponentTop")
                        switch tab {
                        case .pitcher:pitcherPage
                        case .lineup:lineupPage
                        case .batter:batterPage
                        case .plan:planPage
                        }
                    }.padding(12)
                }.onChange(of:tab) {_,_ in proxy.scrollTo("opponentTop",anchor:.top)}
            }
        }.background(GameTheme.board).foregroundStyle(ink)
            .safeAreaInset(edge:.bottom,spacing:0) {
                if !locked {
                    Button(tab == .plan ? "계획 확정 · 경기 시작":"경기 준비 · 계획 선택") {
                        if tab == .plan {onStart?()} else {tab = .plan}
                    }.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(choice == nil)
                        .accessibilityIdentifier(tab == .plan ? "confirmGamePlan":"reviewOpponentPlan")
                        .padding(.horizontal,12).padding(.vertical,8).background(GameTheme.board)
                }
            }
            .managementAlert("미집계 통계",isPresented:$showStatsInfo, kind: .information, identifier: "opponentStatsInformation") {
                Button("확인",role:.cancel) {}
            } message: {
                Text("경기 전날까지 완료된 실제 경기·자동 경기 원장의 개인 성적입니다. 경기 시작 때 저장해 이어하기에서도 바꾸지 않습니다. 분모 0·과거 미수집·자책점 미채점은 미집계로 남기며 WAR·코스별 기록은 후속입니다.")
            }
    }
    private var tabBar:some View {
        let columns=Array(repeating:GridItem(.flexible(),spacing:4),count:typeSize.isAccessibilitySize ? 2:4)
        return LazyVGrid(columns:columns,spacing:4) {
            ForEach(Tab.allCases,id:\.self) {item in
                Button {tab=item} label: {Text(item.label).font(.caption.bold()).frame(maxWidth:.infinity,minHeight:44)}
                    .foregroundStyle(tab == item ? GameTheme.gold:GameTheme.boardMuted)
                    .background(tab == item ? GameTheme.boardPanel:GameTheme.board,ignoresSafeAreaEdges:[])
                    .overlay(alignment:.bottom) {Rectangle().fill(tab == item ? GameTheme.gold:GameTheme.boardLine.opacity(0.4)).frame(height:tab == item ? 3:1)}
                    .accessibilityIdentifier("opponentTab-"+item.rawValue).accessibilityValue(tab == item ? "선택됨":"선택 안 됨")
            }
        }.padding(.horizontal,8).padding(.bottom,8)
    }
    private func identity(title:String,eyebrow:String,detail:String,playerID:String?=nil) -> some View {
        HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            VStack(alignment:.leading,spacing:10) {
                Text(eyebrow).font(.caption2.monospaced().bold()).foregroundStyle(GameTheme.gold)
                Text(title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("opponentIdentity")
                ForEach(season?.honors?.filter { $0.playerID == playerID } ?? []) { LeagueHonorBadge(honor: $0) }
                Text(detail).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                Text(teamName).font(.caption).foregroundStyle(GameTheme.boardMuted)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if let playerID {
                ZStack {
                    InplayHead(identity: .career(playerID, teamID: analysis.teamID),
                               role: playerID == pitcher?.id ? .pitcher : .batter, size: typeSize.isAccessibilitySize ? 64 : 104)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(title + " 얼굴")
                .accessibilityIdentifier("opponentPortrait")
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Color(hex:0x203e52))
    }
    private var batterID: String? { batter.map { $0.position == "P" ? (pitcher?.id ?? $0.id) : $0.id } }
    private func seasonValues(_ id: String?, _ labels: [String]) -> [String] {
        labels.map { season?.player(id ?? "")?.value($0) ?? "미집계" }
    }
    private func statisticStrip(_ labels:[String], id: String?) -> some View {
        let columns=Array(repeating:GridItem(.flexible(),spacing:8),count:typeSize.isAccessibilitySize ? 2:min(4,labels.count))
        return VStack(alignment:.leading,spacing:0) {
            LazyVGrid(columns:columns,spacing:12) {
                ForEach(labels,id:\.self) {label in
                    VStack(alignment:.leading,spacing:6) {
                        Text(label).font(.caption2)
                        Text(seasonValues(id, [label])[0]).font(.subheadline.monospaced().bold()).lineLimit(1).minimumScaleFactor(0.8)
                    }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.ignore).accessibilityLabel(label).accessibilityValue(seasonValues(id, [label])[0]).accessibilityIdentifier("opponentStat-"+label)
                }
            }.padding(14).foregroundStyle(Color(hex:0x153345)).background(Color(hex:0xeae4cc))
            HStack {
                Text(season.map { "\($0.through)까지 · 경기 전 고정" } ?? "이전 경기 · 시즌 자료 미기록").font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("opponentSeasonCutoff")
                Spacer()
                Button("통계 안내") {showStatsInfo=true}.font(.caption.bold()).foregroundStyle(GameTheme.gold).frame(minWidth:56,minHeight:44).accessibilityIdentifier("opponentStatsInfo")
            }.padding(.horizontal,12)
            if let row = season?.player(id ?? "") {
                Text(labels.contains("ERA") ? "\(row.pitchingGames)경기 · \(row.pitching.innings)이닝 · 자책 채점 \(row.earnedRunGames) / 미채점 \(row.unscoredPitchingGames)" : "\(row.battingGames)경기 · \(row.batting.plateAppearances)타석 · \(row.batting.atBats)타수")
                    .font(.caption.monospacedDigit()).padding(.horizontal, 12).padding(.bottom, 10).accessibilityIdentifier("opponentSeasonSample")
            }
            if let missing = season?.uncollectedGames, missing > 0 { Text("시즌 미수집 경기 \(missing)개 · 수집된 경기만 집계").font(.caption).foregroundStyle(GameTheme.gold).padding(.horizontal,12) }
        }.accessibilityElement(children:.contain).accessibilityIdentifier("opponentUnrecordedStats")
    }
    @ViewBuilder private var pitcherPage:some View {
        if let pitcher {
            let shares=pitcher.selectionShares
            VStack(spacing:0) {
                let starter = pitcher.id == team?.starter.id
                let role = typeSize.isAccessibilitySize ? (starter ? "선발 투수" : "구원 투수")
                    : (starter ? "STARTER · 선발 투수" : "RELIEF · 구원 투수")
                identity(title:pitcher.displayName,eyebrow:role,detail:String(format:"포심 %.0f km/h · 제구 %.1f",pitcher.fastball,pitcher.control),playerID:pitcher.id)
                statisticStrip(["ERA","ER","WHIP","K/9"], id: pitcher.id)
            }.overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:1))
            GamePanel(title:"무엇을 던지는 투수인가",onBoard:true,contentSpacing:14) {
                Text(pitcher.id == team?.starter.id ? "선발 투수":"현재 구원 투수").font(.caption).foregroundStyle(GameTheme.gold).accessibilityIdentifier("opponentPitcherRole")
                Text(String(format:"포심 %.0f km/h · 제구 %.1f / 100",pitcher.fastball,pitcher.control)).font(.subheadline.bold()).accessibilityIdentifier("opponentPitcherRatings")
                if let histories=season?.pitchHistory {OpponentPitchHistoryPanel(history:histories.first(where:{$0.pitcherID == pitcher.id}) ?? OpponentPitchHistory(pitcherID:pitcher.id))}
                let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:14)):AnyLayout(HStackLayout(spacing:14))
                layout {
                    OpponentPitchDonut(shares:shares).frame(width:110,height:110)
                    VStack(spacing:10) {
                        ForEach(Array(pitcher.pitches.enumerated()),id:\.element) {index,code in
                            HStack(spacing:6) {
                                Rectangle().fill(OpponentPitchDonut.colors[index%4]).frame(width:6,height:6).accessibilityHidden(true)
                                Text(pitchName(code)).font(.caption)
                                Spacer(minLength:4)
                                Text("\(shares[index])%").font(.caption.monospaced().bold())
                                Text(String(format:"%.0f km/h",pitcher.speed(code))).font(.caption2.monospacedDigit()).foregroundStyle(GameTheme.boardMuted)
                            }.accessibilityElement(children:.combine).accessibilityIdentifier("opponentPitch-"+code)
                        }
                    }
                }.accessibilityElement(children:.contain).accessibilityIdentifier("opponentArsenal")
                Text("구종 선택 기준 비중 · 실제 사용률 아님").font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("opponentPitchShareMeaning")
                if let slow=pitcher.pitches.map({pitcher.speed($0)}).min() {
                    Text(String(format:"구종 간 최대 속도 차이 %.0f km/h",pitcher.fastball-slow)).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                }
                if let relief=team?.relief,pitcher.id != relief.id {
                    HStack(spacing: 10) {
                        InplayHead(identity: .career(relief.id, teamID: analysis.teamID), role: .pitcher, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("구원 투수 · " + relief.displayName).font(.subheadline.bold())
                            Text(String(format: "포심 %.0f km/h · 제구 %.1f", relief.fastball, relief.control))
                                .font(.caption).foregroundStyle(GameTheme.boardMuted)
                        }.fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("opponentReliefPreview")
                }
            }
            GamePanel(title:"투구 능력",onBoard:true,contentSpacing:14) {
                OpponentAbilityBar(label:"구속 능력",value:pitcher.velocity)
                OpponentAbilityBar(label:"제구",value:pitcher.control)
                if let profile=pitcher.profile {
                    VStack(spacing:12) {
                        OpponentAbilityBar(label:"구위",value:profile.stuff)
                        OpponentAbilityBar(label:"지구력",value:profile.stamina)
                        OpponentAbilityBar(label:"멘탈",value:profile.mental)
                    }.accessibilityIdentifier("opponentCompletePitcher")
                    Text("선수별 고정 프로필2 · 구위/숙련은 승부, 지구력은 투구 수 한도, 멘탈은 압박 상황에 반영합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                    ForEach(pitcher.pitches,id:\.self) {code in
                        OpponentAbilityBar(label:pitchName(code)+" 숙련",value:profile.mastery[code] ?? 0).accessibilityIdentifier("opponentPitchMastery-"+code)
                    }
                } else {Text("이전 경기 · 추가 능력/구종 숙련 미기록. 당시 기준을 유지합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)}
                Text("0~100 능력 · 구속은 실제 비행 시간, 제구는 코스와 승부에 반영됩니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
            unrecordedZone
        } else {legacyMissing}
    }
    @ViewBuilder private var lineupPage:some View {
        if let team {
            VStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:14) {
                    HStack(alignment:.firstTextBaseline) {
                        VStack(alignment:.leading,spacing:4) {
                            Text("BATTING ORDER").font(.caption.monospaced().bold()).foregroundStyle(GameTheme.gold)
                            Text("상대 9명 타순").font(.title3.bold())
                        }
                        Spacer(minLength:8)
                        Text("능력 점수 / 100").font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                    let overviewLayout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:14)):AnyLayout(HStackLayout(alignment:.top,spacing:16))
                    overviewLayout {
                        OpponentLineupMeter(label:"출루 성향",value:team.onBase,color:GameTheme.growth)
                        OpponentLineupMeter(label:"장타 성향",value:team.slugging,color:GameTheme.gold)
                    }.accessibilityElement(children:.combine).accessibilityIdentifier("opponentLineupRatings")
                    Text("능력에서 계산한 성향 점수 · 실제 출루율·장타율과 구분").font(.caption).foregroundStyle(GameTheme.boardMuted)
                }.padding(14).foregroundStyle(ink).background(GameTheme.boardPanel,in:ManagementStepFrame())
                    .overlay(ManagementStepFrame().strokeBorder(GameTheme.boardLine,lineWidth:2))
                HStack(spacing:8) {
                    Button("능력 보기") {showSeason=false}.buttonStyle(MatchPixelButtonStyle(selected:!showSeason)).accessibilityIdentifier("opponentLineupAbilities")
                    Button("시즌 성적") {showSeason=true}.buttonStyle(MatchPixelButtonStyle(selected:showSeason)).accessibilityIdentifier("opponentLineupSeason")
                }
                HStack(spacing:8) {
                    if typeSize.isAccessibilitySize {
                        Text(showSeason ? "확정 성적" : "타순별 기량").font(.subheadline.bold())
                    } else {
                        Text(showSeason ? "경기 전 확정 성적":"타순별 기량 · 파워와 성향").font(.subheadline.bold())
                        Spacer(minLength:4)
                        Text("선택하면 상세 ›").font(.caption).foregroundStyle(GameTheme.gold)
                    }
                }.foregroundStyle(ink)
                LazyVStack(spacing:10) {
                    ForEach(Array(team.ordered.enumerated()),id:\.element.id) {index,player in
                        let seasonID=player.position == "P" ? pitcher?.id ?? team.starter.id:player.id
                        let seasonRow=season?.player(seasonID)
                        let values=seasonValues(seasonID,["AVG","OPS"])
                        Button {selected=index;tab = .batter} label: {
                            OpponentLineupTile(athlete: .career(seasonID, teamID: analysis.teamID), order:index+1,name:player.position == "P" ? pitcher?.displayName ?? player.displayName : player.displayName,honors:season?.honors?.filter { $0.playerID == seasonID } ?? [],position:player.position,positionLabel:positionName(player.position),
                                               contact:player.contact,power:player.power,discipline:player.discipline,
                                               onBase:player.onBase,slugging:player.slugging,selected:index == selected,
                                               seasonMode:showSeason,average:values[0],ops:values[1],
                                               sample:seasonRow.map {"\($0.battingGames)경기 · \($0.batting.plateAppearances)타석"} ?? "표본 미집계")
                        }.buttonStyle(OpponentLineupTileStyle(selected:index == selected))
                            .accessibilityElement(children:.ignore).accessibilityAddTraits(.isButton)
                            .accessibilityLabel("\(index+1)번 \(player.position == "P" ? pitcher?.displayName ?? player.displayName : player.displayName) · \(player.position) · "+(showSeason ? "타율 \(values[0]) · OPS \(values[1]) · "+(seasonRow.map {"\($0.battingGames)경기 \($0.batting.plateAppearances)타석"} ?? "표본 미집계") : "컨택 \(n(player.contact)) · 파워 \(n(player.power)) · 선구안 \(n(player.discipline)) · 출루 성향 \(n(player.onBase)) · 장타 성향 \(n(player.slugging))"))
                            .accessibilityHint("타자 상세 열기")
                            .accessibilityValue((season?.honors?.filter { $0.playerID == seasonID } ?? []).map { $0.label + " " + $0.number }.joined(separator: ", "))
                            .accessibilityIdentifier("opponentBatter-\(index+1)")
                    }
                }
                Text(showSeason ? "경기 전날까지 완료된 원장만 표시합니다. 없는 성적은 미집계이며 WAR과 표본 범위는 타자 상세에서 확인합니다.":"타순과 능력은 경기 시작 시점 기준입니다.")
                    .font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
        } else {legacyMissing}
    }
    @ViewBuilder private var batterPage:some View {
        if let batter {
            VStack(spacing:0) {
                identity(title:"\(selected+1)번 " + (batter.position == "P" ? pitcher?.displayName ?? batter.displayName : batter.displayName),eyebrow:"타자 · "+batter.position,detail:positionName(batter.position),playerID:batterID)
                statisticStrip(["AVG","OBP","SLG","OPS","HR","WAR"], id: batterID)
            }.overlay(Rectangle().strokeBorder(GameTheme.boardLine,lineWidth:1))
            GamePanel(title:"선수의 강점",onBoard:true,contentSpacing:14) {
                if !typeSize.isAccessibilitySize {
                    OpponentRadar(values:batterAxes(batter)).frame(height:240).accessibilityIdentifier("opponentBatterRadar")
                }
                ForEach(Array(batterAxes(batter).enumerated()),id:\.offset) {_,axis in OpponentAbilityBar(label:axis.0,value:axis.1)}
                if let profile=batter.profile {
                    OpponentAbilityBar(label:"위치 숙련",value:profile.positionMastery).accessibilityIdentifier("opponentPositionMastery")
                    Text("선수별 고정 프로필2 · 멘탈과 현재 위치 숙련을 기록합니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("opponentCompleteBatter")
                }
                Text("경기 시작 시 고정하는 실제 NPC 능력입니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
            GamePanel(title:"타석 공략 참고",onBoard:true,contentSpacing:12) {
                Text(batter.power >= 70 ? "장타 경계 · 가운데 실투 주의":batter.discipline >= 65 ? "선구안 경계 · 볼넷 억제":"컨택 경계 · 코스 변화 활용").font(.headline).foregroundStyle(GameTheme.gold)
                Text("출루 성향 \(n(batter.onBase)) · 장타 성향 \(n(batter.slugging))").font(.subheadline.monospacedDigit())
            }
            unrecordedZone
        } else {legacyMissing}
    }
    private func batterAxes(_ batter:MatchNPCBatter) -> [(String,Double)] {
        var axes=[("컨택",batter.contact),("파워",batter.power),("선구안",batter.discipline)]
        if let field=fielders?.players.first(where:{$0.id == batter.id}) {axes += [("스피드",field.speed),("수비",field.defense),("송구",field.arm)]}
        if let profile=batter.profile {axes.append(("멘탈",profile.mental))}
        return axes
    }
    private func positionName(_ raw:String) -> String {FieldPosition(rawValue:raw)?.label ?? (raw == "P" ? "투수":raw)}
    private func miniatureBar(_ value:Double,_ color:Color) -> some View {
        GeometryReader {g in Rectangle().fill(color).frame(width:g.size.width*min(100,max(0,value))/100)}.frame(height:4).background(GameTheme.boardLine.opacity(0.2))
    }
    private var planPage:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:10) {
                Text(ownTeamName).frame(maxWidth:.infinity)
                Text("VS").font(.title3.monospaced().bold()).foregroundStyle(GameTheme.gold)
                Text(teamName).frame(maxWidth:.infinity)
            }.font(.headline).padding(16).background(GameTheme.boardPanel)
            if ownRole == "batter",let pitcher {
                identity(title:pitcher.displayName,eyebrow:pitcher.id == team?.starter.id ? "상대 선발 투수":"상대 구원 투수",detail:String(format:"포심 %.0f km/h · 제구 %.1f",pitcher.fastball,pitcher.control),playerID:pitcher.id)
            } else if let team,let threat=team.ordered.max(by:{$0.onBase+$0.slugging<$1.onBase+$1.slugging}),let index=team.ordered.firstIndex(of:threat) {
                identity(title:threat.displayName,eyebrow:"\(index+1)번 타자 · "+threat.position,detail:"출루 \(n(threat.onBase)) · 장타 \(n(threat.slugging))",playerID:threat.position == "P" ? team.starter.id : threat.id)
            }
            GamePanel(title:"능력 맞대결",onBoard:true,contentSpacing:14) {
                Text("내 선수 / 상대 · 같은 0~100 능력 비교, 승률 아님").font(.caption).foregroundStyle(GameTheme.boardMuted)
                if ownRole == "batter",let pitcher {
                    comparison("컨택 / 제구",ownRatings["컨택"],pitcher.control)
                    comparison("선구 / 제구",ownRatings["선구안"],pitcher.control)
                } else if let team {
                    comparison("제구 / 선구",ownRatings["제구"],team.batters.map(\.discipline).reduce(0,+)/9)
                    comparison("구위 / 컨택",ownRatings["구위"],team.batters.map(\.contact).reduce(0,+)/9)
                    comparison("멘탈 / 파워",ownRatings["멘탈"],team.batters.map(\.power).reduce(0,+)/9)
                } else {Text("이전 경기 · 상대 공격 능력 미기록").font(.caption)}
            }
            GamePanel(title:locked ? "고정된 경기 계획":"내 경기 계획",onBoard:true,contentSpacing:14) {
                Text("추천 · "+analysis.recommended(role:ownRole).label).font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                if let choice {CareerManagementNote(title:"이번에 먼저 볼 행동 · "+choice.primaryMeasure,detail:"최종 판단은 최소 표본과 전체 조건을 함께 확인합니다. AI 전술 변경이나 선택 보너스가 아닙니다.",identifier:"gamePlanPrimaryMeasure")}
                ForEach(MatchPlanChoice.choices(ownRole)) {plan in
                    Button {if !locked {choice=plan}} label: {
                        HStack(spacing:10) {
                            VStack(alignment:.leading,spacing:8) {
                                Text(plan.label).font(.headline)
                                Text(plan.criteria).font(.caption).multilineTextAlignment(.leading)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Rectangle().fill(choice == plan ? GameTheme.gold:GameTheme.boardLine.opacity(0.3)).frame(width:12,height:12)
                        }.padding(.vertical, 4)
                    }.buttonStyle(MatchPixelButtonStyle(selected:choice == plan)).disabled(locked)
                        .accessibilityIdentifier("planChoice-"+plan.rawValue).accessibilityValue(choice == plan ? "선택됨":"선택 안 됨")
                }
                if let choice {
                    Text(analysis.reason(for:choice)).font(.subheadline).accessibilityIdentifier("planReason")
                    Text(choice.executionHint).font(.caption).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("planExecutionHint")
                }
                if locked,let progress {
                    Text("진행 중 · 최종 평가는 경기 종료 후").font(.caption).foregroundStyle(GameTheme.gold)
                    ForEach(Array(progress.checks.enumerated()),id:\.offset) {_,check in Text(check.detail).font(.subheadline.monospacedDigit())}
                }
                Text(locked ? "경기 시작 때 고정한 계획입니다. 변경할 수 없습니다.":"시작 시 상대 자료와 함께 저장·잠금됩니다. 선택 자체의 능력·계약 가산은 없습니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
            }
        }
    }
    private func comparison(_ label:String,_ own:Double?,_ other:Double) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(own.map(n) ?? "미기록").foregroundStyle(GameTheme.growth)
                Spacer();Text(label).font(.caption).foregroundStyle(GameTheme.boardMuted);Spacer()
                Text(n(other)).foregroundStyle(GameTheme.gold)
            }.font(.subheadline.monospaced().bold())
            HStack(spacing:12) {miniatureBar(own ?? 0,GameTheme.growth);miniatureBar(other,GameTheme.gold)}.accessibilityHidden(true)
        }.accessibilityElement(children:.combine)
    }
    private var unrecordedZone:some View {
        GamePanel(title:"코스별·최근 성적",onBoard:true,contentSpacing:12) {
            ZStack {
                VStack(spacing:3) {ForEach(0..<3) {_ in HStack(spacing:3) {ForEach(0..<3) {_ in Rectangle().fill(GameTheme.boardLine.opacity(0.12))}}}}.frame(height:90).accessibilityHidden(true)
                Text("미집계").font(.headline).foregroundStyle(GameTheme.boardMuted)
            }.accessibilityIdentifier("opponentZoneUnrecorded")
            Text("실제 코스·개인 시즌 기록이 모인 뒤 표시합니다.").font(.caption).foregroundStyle(GameTheme.boardMuted)
        }
    }
    private var legacyMissing:some View {
        GamePanel(title:"기존 경기의 상대 자료",onBoard:true,contentSpacing:14) {
            Text("투구·타격 프로필 미기록").font(.headline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("legacyOpponentMissing")
            Text("이전 경기 자료와 판정을 유지하며, 없는 능력이나 성적을 생성하지 않습니다.").font(.caption)
            OpponentAbilityBar(label:"주력",value:analysis.speed)
            OpponentAbilityBar(label:"수비",value:analysis.defense)
            OpponentAbilityBar(label:"송구",value:analysis.arm)
        }
    }
}

private struct OpponentLineupTileStyle:ButtonStyle {
    let selected:Bool
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .foregroundStyle(GameTheme.boardInk)
            .background(selected ? Color(hex:0x203f3d):GameTheme.boardPanel,in:ManagementStepFrame())
            .overlay(ManagementStepFrame().strokeBorder(selected ? GameTheme.gold:GameTheme.boardLine.opacity(0.7),lineWidth:2))
            .offset(y:configuration.isPressed ? 2:0)
    }
}

private struct OpponentLineupTile:View {
    let athlete: InplayIdentity
    let order:Int
    let name:String
    let honors:[LeagueHonor]
    let position:String
    let positionLabel:String
    let contact:Double
    let power:Double
    let discipline:Double
    let onBase:Double
    let slugging:Double
    let selected:Bool
    let seasonMode:Bool
    let average:String
    let ops:String
    let sample:String
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:12)):AnyLayout(HStackLayout(alignment:.top,spacing:12))
        layout {
            identity
            VStack(alignment:.leading,spacing:6) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text(positionLabel).font(.caption).foregroundStyle(GameTheme.boardMuted)
                    }
                    Spacer(minLength:0)
                    if selected {Text("선택").font(.caption.bold()).foregroundStyle(GameTheme.gold)}
                    Text("›").font(.headline).foregroundStyle(GameTheme.boardMuted)
                }
                ForEach(honors) { LeagueHonorBadge(honor: $0) }
                if seasonMode {
                    let statsLayout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)):AnyLayout(HStackLayout(spacing:16))
                    statsLayout {
                        seasonMetric("AVG · 타율",average)
                        seasonMetric("OPS",ops)
                    }
                    Text(sample).font(.caption.monospacedDigit()).foregroundStyle(GameTheme.boardMuted)
                } else {
                    let numbersLayout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:4)):AnyLayout(HStackLayout(spacing:14))
                    numbersLayout {
                        rating("컨택",contact)
                        rating("선구안",discipline)
                    }
                    OpponentLineupMeter(label:"파워",value:power,color:GameTheme.gold)
                    let tendencyLayout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)):AnyLayout(HStackLayout(alignment:.top,spacing:12))
                    tendencyLayout {
                        OpponentLineupMeter(label:"출루 성향",value:onBase,color:GameTheme.growth,compact:true)
                        OpponentLineupMeter(label:"장타 성향",value:slugging,color:Color(hex:0x8bb8d0),compact:true)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private var identity:some View {
        let layout=typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing:10)):AnyLayout(VStackLayout(spacing:4))
        return layout {
            Text(String(order)).font(.title2.monospaced().bold()).foregroundStyle(GameTheme.navy)
                .frame(minWidth:44,minHeight:32).background(GameTheme.gold,in:ManagementStepFrame())
            InplayHead(identity: athlete, role: position == "P" ? .pitcher : .batter, size: 52)
            Text(position).font(.caption.monospaced().bold()).foregroundStyle(GameTheme.boardMuted)
        }
    }
    private func rating(_ label:String,_ value:Double) -> some View {
        HStack(spacing:4) {
            Text(label).foregroundStyle(GameTheme.boardMuted)
            Text(String(format:"%.1f",value)).monospacedDigit().bold()
        }.font(.caption).fixedSize(horizontal:false,vertical:true)
    }
    private func seasonMetric(_ label:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).foregroundStyle(GameTheme.boardMuted)
            Text(value).font(.title3.monospaced().bold()).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// Each lit segment is an ability-score interval, never a measured event probability.
private struct OpponentLineupMeter:View {
    let label:String
    let value:Double
    let color:Color
    var compact=false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:3)):AnyLayout(HStackLayout(alignment:.firstTextBaseline,spacing:4))
            layout {
                Text(label).font(.caption).foregroundStyle(GameTheme.boardMuted).fixedSize(horizontal:false,vertical:true)
                if !typeSize.isAccessibilitySize {Spacer(minLength:0)}
                Text(String(format:"%.1f",value)).font(compact ? .caption.monospaced().bold():.subheadline.monospaced().bold()).foregroundStyle(color).layoutPriority(1)
            }
            HStack(spacing:2) {
                ForEach(0..<10) {segment in
                    GeometryReader {geometry in
                        let fill=min(1,max(0,min(100,max(0,value))/10-Double(segment)))
                        ZStack(alignment:.leading) {
                            Rectangle().fill(GameTheme.boardLine.opacity(0.22))
                            Rectangle().fill(color).frame(width:geometry.size.width*fill)
                        }
                    }
                }
            }.frame(height:compact ? 6:9).accessibilityHidden(true)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.ignore).accessibilityLabel(label+String(format:" %.1f / 100",value))
    }
}

private struct OpponentAbilityBar:View {
    let label:String
    let value:Double
    var color=GameTheme.growth
    var body:some View {
        HStack(spacing:10) {
            Text(label).font(.caption).frame(minWidth:52,alignment:.leading)
            GeometryReader {g in
                ZStack(alignment:.leading) {
                    Rectangle().fill(GameTheme.boardLine.opacity(0.2))
                    Rectangle().fill(color).frame(width:g.size.width*min(100,max(0,value))/100)
                    Rectangle().fill(GameTheme.boardInk.opacity(0.5)).frame(width:1).offset(x:g.size.width*0.6)
                }
            }.frame(height:10).accessibilityHidden(true)
            Text(String(format:"%.1f",value)).font(.subheadline.monospaced().bold()).foregroundStyle(GameTheme.gold).frame(minWidth:40,alignment:.trailing)
        }.accessibilityElement(children:.ignore).accessibilityLabel(label+String(format:" %.1f / 100",value))
    }
}

private struct OpponentPitchDonut:View {
    let shares:[Int]
    static let colors=[GameTheme.gold,GameTheme.growth,Color(hex:0x8bb8d0),GameTheme.boardLine]
    var body:some View {
        ZStack {
            Canvas {context,size in
                let center=CGPoint(x:size.width/2,y:size.height/2),radius=min(size.width,size.height)*0.39
                var angle = -Double.pi/2
                for (index,value) in shares.enumerated() {
                    let end=angle+Double(value)/100*2*Double.pi
                    var path=Path();path.addArc(center:center,radius:radius,startAngle:.radians(angle+0.025),endAngle:.radians(end-0.025),clockwise:false)
                    context.stroke(path,with:.color(Self.colors[index%4]),lineWidth:14);angle=end
                }
            }
            VStack(spacing:3) {Text("50%").font(.title3.monospaced().bold()).foregroundStyle(GameTheme.gold);Text("포심 기준").font(.caption2).foregroundStyle(GameTheme.boardMuted)}
        }.accessibilityElement(children:.ignore).accessibilityLabel("구종 선택 기준 비중 "+shares.map {"\($0)%"}.joined(separator:", "))
    }
}

private struct OpponentRadar:View {
    let values:[(String,Double)]
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing:10) {ForEach(Array(values.enumerated()),id:\.offset) {_,v in OpponentAbilityBar(label:v.0,value:v.1)}}
        } else {
            GeometryReader {g in
                let center=CGPoint(x:g.size.width/2,y:g.size.height/2),radius=min(g.size.width,g.size.height)*0.32
                ZStack {
                    Canvas {context,_ in
                        func point(_ i:Int,_ value:Double) -> CGPoint {
                            let a=Double(i)*2*Double.pi/Double(values.count)-Double.pi/2,r=radius*min(100,max(0,value))/100
                            return CGPoint(x:center.x+cos(a)*r,y:center.y+sin(a)*r)
                        }
                        func polygon(_ scores:[Double]) -> Path {
                            Path {p in for (i,v) in scores.enumerated() {let at=point(i,v);if i == 0 {p.move(to:at)} else {p.addLine(to:at)}};p.closeSubpath()}
                        }
                        for level in [25.0,50,75,100] {context.stroke(polygon(Array(repeating:level,count:values.count)),with:.color(GameTheme.boardLine.opacity(0.45)),lineWidth:1)}
                        let path=polygon(values.map(\.1));context.fill(path,with:.color(GameTheme.growth.opacity(0.2)));context.stroke(path,with:.color(GameTheme.growth),lineWidth:2)
                        for (i,v) in values.enumerated() {let at=point(i,v.1);context.fill(Path(CGRect(x:at.x-2,y:at.y-2,width:4,height:4)),with:.color(GameTheme.gold))}
                    }
                    ForEach(Array(values.enumerated()),id:\.offset) {i,v in
                        let a=Double(i)*2*Double.pi/Double(values.count)-Double.pi/2
                        VStack(spacing:3) {Text(v.0).foregroundStyle(GameTheme.boardMuted);Text(String(format:"%.1f",v.1)).bold()}
                            .font(.caption).frame(width:64).position(x:center.x+cos(a)*radius*1.3,y:center.y+sin(a)*radius*1.3)
                    }
                }
            }.accessibilityElement(children:.ignore).accessibilityLabel(values.map {$0.0+String(format:" %.1f",$0.1)}.joined(separator:", "))
        }
    }
}


struct OpponentPitchHistoryPanel:View {
    let history:OpponentPitchHistory
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("실제 시즌 투구 기록").font(.headline).foregroundStyle(GameTheme.gold)
            Text("기록 \(history.recordedGames)/\(history.games)경기 · \(history.total)구 · 경기 전날까지 고정").font(.caption).accessibilityIdentifier("opponentActualPitchSample")
            ForEach(history.usage) {u in
                VStack(alignment:.leading,spacing:4) {
                    Text((PitchType(rawValue:u.code)?.label ?? u.code)+String(format:" · %d구 / %.1f%% · 평균 %.1f km/h",u.count,Double(u.count)*100/Double(max(1,history.total)),u.average)).font(.subheadline)
                    ProgressView(value:Double(u.count),total:Double(max(1,history.total))).tint(GameTheme.gold).accessibilityHidden(true)
                }.accessibilityElement(children:.combine)
            }
            Text("좌표 기록 \(history.located)/\(history.total)구 · 존 안 \(history.zoneInside)구").font(.caption)
            if history.located>0 {
            if typeSize.isAccessibilitySize {
                ForEach(0..<9) {i in Text("\(i/3+1)행 \(i%3+1)열 · \(history.zone[i])구").font(.body).fixedSize(horizontal:false,vertical:true)}
            } else {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:3),spacing:4) {
                ForEach(0..<9) {i in Text("\(history.zone[i])구").font(.caption.monospacedDigit().bold()).frame(maxWidth:.infinity,minHeight:36)
                    .background(history.zone[i]>0 ? GameTheme.growth.opacity(0.35):GameTheme.board)
                    .overlay(Rectangle().strokeBorder(GameTheme.boardLine)).accessibilityLabel("\(i/3+1)행 \(i%3+1)열 \(history.zone[i])구")}
            }
            }
            } else {Text("코스 좌표 미집계 · 좌표가 저장된 투구부터 분포 표시").font(.subheadline)}
            Text("존 밖 좌표 \(history.zone[9])구 · 자동 투구의 좌표 미생성 \(history.total-history.located)구는 코스 분포에서 제외").font(.caption).fixedSize(horizontal:false,vertical:true)
        }.padding(10).background(GameTheme.board).accessibilityElement(children:.contain).accessibilityIdentifier("opponentActualPitchHistory")
    }
}

/// Presentation only: announced once per opposing player's entry, never a gameplay pause or reward.
private struct OpponentStarCallout: View {
    let id: String
    let name: String
    let honors: [LeagueHonor]
    @State private var visible = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if visible, let honor = honors.first {
                HStack(spacing: 8) {
                    LeagueTrophyPixel().frame(width: 22, height: 24)
                    Text(name).font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
                }
                Text(honor.label + " · " + honor.number).font(.caption.bold())
                Text("경기 정보 → 경기 계획에서 다시 확인").font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(visible && !honors.isEmpty ? 10 : 0).foregroundStyle(GameTheme.gold).background(GameTheme.navy)
            .overlay { if visible && !honors.isEmpty { ManagementStepFrame().strokeBorder(GameTheme.gold, lineWidth: 2) } }
            .allowsHitTesting(false).accessibilityElement(children: .combine)
            .accessibilityHidden(!visible || honors.isEmpty).accessibilityIdentifier("opponentStarCallout")
            .task(id: id + String(voiceOver) + String(describing: typeSize)) {
                visible = !honors.isEmpty
                guard !voiceOver else { return }
                do { try await Task.sleep(for: .seconds(typeSize.isAccessibilitySize ? 10 : 6)); visible = false } catch {}
            }
    }
}

/// A cut to the live diamond, using only the lineup and bases from before this pitch.
@MainActor struct CareerWalkDiamond {
    let advance: WalkAdvance
    let stadium: StadiumIdentity
    let look: PlayerAppearance
    let cast: InplayCast
    let defending: Bool
    let left: Bool

    func frame(at age: Double) -> some View {
        Canvas { context, viewport in
            let field = CGSize(width: viewport.width, height: viewport.width * 1.5)
            let zoom = max(1.25, viewport.height / field.height)
            let focus = min(field.height * zoom - viewport.height, field.height * zoom * 0.65 - viewport.height * 0.5)
            context.translateBy(x: viewport.width * (1 - zoom) / 2, y: -max(0, focus))
            context.scaleBy(x: zoom, y: zoom)
            _ = InplayStadiumArt.draw(in: context, size: field, stadium: stadium)
            drawDefense(in: context, size: field, age: age)
            advance.draw(in: context, size: field, age: age, cast: cast,
                         look: look, defending: defending, left: left)
        }
        .clipped()
    }

    private func drawDefense(in context: GraphicsContext, size: CGSize, age: Double) {
        func actor(_ id: InplayIdentity?, at point: FieldPoint, kind: String, own: Bool) {
            let colors = InplayColors(id?.appearance)
            let motion = FieldSpriteMotion(facing: kind == "fielder" ? .south : .north, stage: .ready)
            FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
                scale: InplayFieldProjection.actorScale(point, size: size),
                motion: InplayFieldProjection.motion(motion, at: point, size: size), kind: kind,
                kit: own ? look.uniformColor : look.opponentUniformColor, skin: colors.skin, hair: colors.hair,
                number: id?.number ?? -1, left: false, selected: false, out: false,
                style: own ? look.uniformStyle : look.opponentUniformStyle, cut: colors.cut)
        }
        for (index, point) in advance.fielders(DetailedFieldRules.positions, age: age).enumerated() {
            actor(cast.defense[DetailedFieldRules.names[index]], at: point,
                  kind: index == 1 ? "catcher" : "fielder", own: defending)
        }
    }
}

private struct CareerFoulField: View {
    let flight: InplayFoulTrace.Flight
    let layout: InplayFieldLayout
    let stadium: StadiumIdentity
    let look: PlayerAppearance
    let cast: InplayCast
    let defending: Bool
    let batter: InplayIdentity
    let left: Bool
    let runners: [InplayBaseRunner]

    var body: some View {
        let field = layout.sceneSize
        let contact = HitRunArt.fieldContact(left: left, size: field)
        let origin = CGPoint(x: contact.x / field.width, y: contact.y / field.height)
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let elapsed = ProcessInfo.processInfo.systemUptime - flight.startedAt
            if elapsed >= 0.08,
               let sample = InplayFoulTrace.sample(at: min(elapsed, InplayFoulTrace.duration + 0.5),
                    from: origin, towardRight: flight.right, bunt: flight.bunt, reduced: flight.reduced, layout: layout) {
                Canvas { context, viewport in
                    context.concatenate(InplayFoulTrace.transform(sample, field: field, viewport: viewport))
                    let board = InplayStadiumArt.draw(in: context, size: field, stadium: stadium)
                    InplayStadiumArt.drawScore("IN PLAY", in: context, size: field, board: board, homeRun: false)
                    let heads = drawCast(in: context, size: field, sample: sample)
                    InplayFoulTrace.draw(sample, in: context, field: field, heads: heads)
                }
                .clipped()
                .overlay(alignment: .topLeading) {
                    #if DEBUG
                    Self.verification(sample)
                    #endif
                }
            }
        }
    }

    #if DEBUG
    @ViewBuilder static func verification(_ sample: InplayFoulTrace.Sample?) -> some View {
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-qa-ordinary-foul") {
            let value = sample.map { "\($0.ball.x)/\($0.ball.y)/\(!$0.trail.isEmpty)" } ?? ""
            Color.clear.frame(width: 1, height: 1).accessibilityElement(children: .ignore)
                .accessibilityIdentifier("playerFoulTrace").accessibilityValue(value)
                .allowsHitTesting(false)
        }
    }
    #endif

    private func drawCast(in context: GraphicsContext, size: CGSize, sample: InplayFoulTrace.Sample) -> [InplayFoulTrace.Head] {
        var heads: [InplayFoulTrace.Head] = []
        func actor(_ id: InplayIdentity?, at point: FieldPoint, kind: String, own: Bool) {
            heads.append(.init(point, in: size))
            let colors = InplayColors(id?.appearance)
            let motion = FieldSpriteMotion(facing: kind == "fielder" ? .south : .north, stage: .ready)
            FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
                scale: InplayFieldProjection.actorScale(point, size: size),
                motion: InplayFieldProjection.motion(motion, at: point, size: size), kind: kind,
                kit: own ? look.uniformColor : look.opponentUniformColor, skin: colors.skin, hair: colors.hair,
                number: id?.number ?? -1, left: false, selected: false, out: false,
                style: own ? look.uniformStyle : look.opponentUniformStyle, cut: colors.cut)
        }
        for (index, point) in DetailedFieldRules.positions.enumerated() {
            actor(cast.defense[DetailedFieldRules.names[index]], at: point,
                  kind: index == 1 ? "catcher" : "fielder", own: defending)
        }
        for runner in runners {
            actor(runner.athlete, at: DetailedFieldRules.bases[runner.base], kind: "runner", own: !defending)
        }
        let stance = ManagerBatterPresentation.stance(for: left ? .left : .right)
        let foot = InplayFieldProjection.point(stance, size: size)
        let scale = InplayFieldProjection.actorScale(stance, size: size)
        let number = batter.number ?? -1
        if flight.bunt {
            if let image = PlayerMotionArt.image(role: .batter, frame: 5, appearance: batter.appearance,
                                                 number: number, hand: left ? "left" : "right", mirroredBatter: left) {
                let edge = 44 * scale
                let top = foot.y - edge * ManagerBatterPresentation.footY(frame: 5) / 512
                context.draw(Image(uiImage: image).interpolation(.none),
                             in: CGRect(x: foot.x - edge / 2, y: top, width: edge, height: edge))
            }
        } else {
            let phase = flight.reduced ? 3 : 2 + min(1, sample.elapsed * 3)
            if let art = HitRunArt.resolve(.swing(left: left, phase: phase), appearance: batter.appearance,
                                           number: number, finish: InplayForm.battingFinish(batter.id)) {
                art.pixels.draw(in: context, rect: HitRunArt.rect(foot: foot, scale: scale))
            }
        }
        return heads
    }
}
