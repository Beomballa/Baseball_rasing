import SwiftUI
import QuartzCore
import UIKit

enum ManagerPinchHitterRecommendation {
    static func candidates(in game: ManagerMatchGame?, teamID: String, atCurrentPosition: Bool) -> [ManagerWorldPlayer] {
        guard atCurrentPosition, let game, game.canChangeBatter(teamID: teamID) else { return [] }
        return promotingBest(in: game.availablePinchHitters(teamID: teamID))
    }

    // 추천 한 명만 맨 앞으로 옮겨 나머지 후보는 기존 명단 순서로 비교할 수 있게 한다.
    static func promotingBest(in candidates: [ManagerWorldPlayer]) -> [ManagerWorldPlayer] {
        guard let best = candidates.min(by: {
            if $0.abilities.contact != $1.abilities.contact { return $0.abilities.contact > $1.abilities.contact }
            if $0.fatigue != $1.fatigue { return $0.fatigue < $1.fatigue }
            if $0.abilities.power != $1.abilities.power { return $0.abilities.power > $1.abilities.power }
            return $0.id.uuidString < $1.id.uuidString
        }), candidates.first?.id != best.id else { return candidates }
        return [best] + candidates.filter { $0.id != best.id }
    }
}

private enum ManagerFieldSubstitutionMode {
    case runner, defense
    var title: String { self == .runner ? "대주자" : "수비 교체" }
    var targets: [ManagerFieldSubstitutionTarget] {
        self == .runner ? (1...3).map { .runner(base: $0) } : FieldPosition.allCases.map { .defense($0) }
    }
}

/// Saved plate appearances drive the existing field renderer; viewing never runs a new judgement.
@MainActor struct ManagerGameView: View {
    let career: ManagerCareer
    let profileURL: URL
    let fixtureID: UUID
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    private let onNext: ((ManagerScheduleNextAction, ManagerWorld) -> String?)?
    @State private var world: ManagerWorld
    @State private var commandStore: ManagerWorldStore
    @State private var terminalStill = false
    @State private var pending: ManagerAdvanceMatchCommand?
    @State private var pendingHalf: ManagerAdvanceMatchCommand?
    @State private var benchExchange: RecordedExchange?
    @State private var pendingChange: ManagerChangePitcherCommand?
    @State private var pendingBatter: ManagerChangeBatterCommand?
    @State private var selectedBatterID: UUID?
    @State private var batterChangeTab = false
    @State private var batterChangeFailure: String?
    @State private var fieldSubstitutionMode: ManagerFieldSubstitutionMode?
    @State private var fieldSubstitutionTarget: ManagerFieldSubstitutionTarget?
    @State private var fieldSubstitutionNotice: ManagerBattingChange?
    @State private var pendingTactics: ManagerSetTacticsCommand?
    @State private var tacticsDraft = ManagerTacticsPlan.balanced
    @State private var attackDraft: ManagerAttackOrder = .player
    @State private var fielderDraft: ManagerFielderPositionOrder?
    @State private var selectedTacticsFielder: FieldPosition?
    @State private var teamTacticsExpanded = false
    @State private var manualFielding = false
    @State private var tacticsOpen = false
    @State private var tacticsFailure: String?
    @AccessibilityFocusState private var tacticsTitleFocused: Bool
    @State private var selectedPitcherID: UUID?
    @State private var pitchingOpen = false
    @AccessibilityFocusState private var pitchingTitleFocused: Bool
    @State private var changeFailure: String?
    @State private var failure: String?
    @State private var saving = false
    @State private var informationOpen = false
    @State private var gallery: [BroadcastClip]?
    @AppStorage("bm.instantReplay.v1") private var automaticSlow = true
    @State private var liveCutEvent: Int?
    @State private var instant: BroadcastClip?
    @State private var displayedEvent: Int?
    @State private var elapsed = 0.0
    @State private var runnerMarkersHidden = false
    @State private var selectedRunner: InplayBaseRunner?
    @State private var playing = false
    @State private var replaying = false
    @State private var speed = 1
    @State private var segmentHalf: Int?
    @State private var clockID = UUID()
    @State private var initialized = false
    @State private var sceneFooterHeight: CGFloat = 44
    @State private var scoreboardOverride: Bool?
    @State private var emittedCueIDs = Set<String>()
    @State private var preparedPitchEvent: Int?
    @State private var preparedFieldEvent: Int?
    @State private var terminalVoiceUntil = 0.0
    @State private var cachedProjection: ManagerSpectatorPlayback.PreparedProjection?
    @State private var projectionRevision = -1
    @State private var projectionWorldID: UUID?
    #if DEBUG
    @State private var playbackTapCount = 0
    @State private var cueLog: [[String: String]] = []
    @State private var informationMusicTrack = ""
    @State private var audioOutputProfile = ""
    @StateObject private var playbackProbe = ManagerPlaybackProbe()
    @State private var storageReadValidations = 0
    @State private var lastPAStageProfile = ""
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var countDotSize: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var informationInningWidth: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var recordRowHeight: CGFloat = 58
    @ScaledMetric(relativeTo: .body) private var recordCellWidth: CGFloat = 72
    @Environment(\.dynamicTypeSize) private var typeSize

    private let panel = ManagerInfoPalette.panel
    private let ink = ManagerInfoPalette.ink
    private let gold = ManagerInfoPalette.gold
    private var game: ManagerMatchGame? { world.play?.match(fixtureID: fixtureID)?.game }

    init(career: ManagerCareer, profileURL: URL, initialWorld: ManagerWorld, fixtureID: UUID,
         write: @escaping ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) },
         commandStore: ManagerWorldStore? = nil, onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void,
         onNext: ((ManagerScheduleNextAction, ManagerWorld) -> String?)? = nil) {
        self.career = career; self.profileURL = profileURL; self.fixtureID = fixtureID
        self.write = write; self.onChange = onChange; self.onClose = onClose; self.onNext = onNext
        _world = State(initialValue: initialWorld)
        _commandStore = State(initialValue: commandStore ?? ManagerWorldStore(profileURL: profileURL, write: write))
        _terminalStill = State(initialValue: initialWorld.play?.match(fixtureID: fixtureID)?.game.complete == true)
    }

    private var selectedEvent: ManagerMatchEvent? {
        guard let game, let displayedEvent, game.events.indices.contains(displayedEvent) else { return nil }
        return game.events[displayedEvent]
    }
    private var sceneDuration: Double { ManagerSpectatorPlayback.duration(of: selectedEvent) }
    private var pitchOffset: Double { ManagerSpectatorPlayback.pitchSequenceOffset(of: selectedEvent) }
    private var sceneElapsed: Double { max(0, elapsed - pitchOffset) }
    private var sequenceDuration: Double { ManagerSpectatorPlayback.totalDuration(of: selectedEvent) }
    private var pitchFrame: ManagerSpectatorPlayback.PitchFrame? {
        selectedEvent.flatMap { ManagerSpectatorPlayback.pitchFrame(of: $0, elapsed: elapsed) }
    }
    private var scoreboardAlert: ManagerSpectatorPlayback.ScoreboardAlertWindow? {
        guard let game, let selectedEvent else { return nil }
        if projectionRevision == world.revision, projectionWorldID == world.id, cachedProjection?.eventNumber == displayedEvent {
            return cachedProjection?.scoreboardAlert
        }
        return ManagerSpectatorPlayback.scoreboardAlert(in: game, event: selectedEvent)
    }
    private var scoreboardAutomatic: Bool { elapsed >= pitchOffset && (scoreboardAlert?.contains(elapsed: sceneElapsed) ?? false) }
    private var scoreboardExpanded: Bool { scoreboardOverride ?? scoreboardAutomatic }
    private var playbackEnd: Double { max(sequenceDuration + 0.6, pitchOffset + (scoreboardAlert?.end ?? 0)) }

    private var sceneFinished: Bool { selectedEvent == nil || elapsed >= sequenceDuration }
    private var shownGame: ManagerMatchGame? {
        guard let game else { return nil }
        if let live = ManagerSpectatorPlayback.currentFieldProjection(game, atLatestBoundary: atCurrentPosition) { return live }
        if projectionRevision == world.revision, projectionWorldID == world.id, let cachedProjection, cachedProjection.eventNumber == displayedEvent {
            return cachedProjection.displayed(finished: sceneFinished, elapsed: sceneElapsed)
        }
        return ManagerSpectatorPlayback.displayedGame(game, eventNumber: displayedEvent, finished: sceneFinished, elapsed: sceneElapsed)
    }
    private var atCurrentPosition: Bool {
        guard let game else { return false }
        return !replaying && sceneFinished && (displayedEvent == nil || displayedEvent == game.events.last?.number)
    }

    var body: some View {
        GeometryReader { viewport in
            let stadiumCovered = pitchingOpen || tacticsOpen || instant != nil
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                if let game, let shownGame {
                    countBar(shownGame)
                    if let notice = fieldSubstitutionNotice, atCurrentPosition, notice.eventCount == game.events.count {
                        fieldSubstitutionBanner(notice, in: game)
                    }
                    GeometryReader { area in
                        let layout = InplayStadiumArt.layout(for: StadiumIdentity(homeTeamID: game.home.teamID), requested: .portrait)
                        let fieldWidth = typeSize.isAccessibilitySize ? viewport.size.width
                            : min(viewport.size.width, max(160, area.size.height - sceneFooterHeight) * layout.aspectRatio)
                        ScrollView {
                            VStack(spacing: 0) {
                                if let failure { errorPanel(failure).padding(8) }
                                spectatorScene(game, shown: shownGame, width: fieldWidth)
                                if game.complete, atCurrentPosition, !saving, failure == nil, let onNext,
                                   game.fixture.date == world.gameDate,
                                   let action = ManagerScheduleNextAction.resolve(world), case .date = action {
                                    ManagerScheduleNextButton(action: action, world: world,
                                        identifier: "managerGameNextAction", onContinue: onNext).padding(12)
                                }
                            }.frame(width: viewport.size.width)
                        }.frame(width: viewport.size.width).accessibilityIdentifier("managerGameScroll")
                    }
                    spectatorControls(game)
                } else {
                    ScrollView { errorPanel(failure ?? "이 경기의 저장된 진행을 확인할 수 없습니다.").padding(12) }
                }
            }.frame(width: viewport.size.width, height: viewport.size.height)
                .disabled(stadiumCovered)
                .allowsHitTesting(!stadiumCovered)
                .accessibilityHidden(stadiumCovered)
                .overlay {
                    if instant == nil {
                        if pitchingOpen { pitchingAlert(in: viewport.size) }
                        if tacticsOpen, let game { tacticsAlert(game, in: viewport.size) }
                    }
                }
        }
        .foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
        .background(ManagerInfoPalette.canvas.ignoresSafeArea())
        .gameMusic(nil, priority: 100)
        .onChange(of: pitchingOpen) { _, open in
            if open { benchExchange = nil }
            if !open {
                pitchingTitleFocused = false
                if pendingChange == nil { selectedPitcherID = nil }
            }
        }
        .onChange(of: tacticsOpen) { _, open in if !open { tacticsTitleFocused = false } }
        .overlay {
            if let instant, let game {
                BroadcastViewer(source: .manager(game, world.controlledClubID), clip: instant, slow: true) {
                    self.instant = nil
                }
            }
        }
        .fullScreenCover(isPresented: $informationOpen) { informationView }
        .onAppear { initializePlayback(); GameSound.shared.prepare() }
        .onPreferenceChange(ManagerSpectatorFooterHeight.self) { sceneFooterHeight = $0 }
        .onDisappear(perform: pause)
        .onChange(of: playing) { _, active in if active { benchExchange = nil } }
        .onChange(of: scoreboardExpanded) { _, expanded in if expanded { benchExchange = nil } }
        .onChange(of: replaying) { _, active in if active { benchExchange = nil } }
        .onChange(of: displayedEvent) { _, _ in scoreboardOverride = nil; resetCues(); prepareProjection() }
        .onChange(of: world.revision) { _, _ in prepareProjection() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { pause() } }
        .task(id: clockID) { [clockID] in await runClock(id: clockID) }
        .task {
            #if DEBUG
            guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
                  ProcessInfo.processInfo.arguments.contains("-app-entry-verification"),
                  ProcessInfo.processInfo.arguments.contains("-manager-audio-output-profile") else { return }
            await GameSound.shared.resetOutputProfile()
            while !Task.isCancelled {
                audioOutputProfile = await GameSound.shared.outputProfileSnapshot()
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            #endif
        }
    }

    private func header(width: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("경기 관전").managementFont(.sectionTitle).foregroundStyle(gold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerGameIdentity").accessibilityValue(qaValue(game.map(metadata) ?? ""))
            Spacer(minLength: 0)
            returnButton.fixedSize(horizontal: true, vertical: false)
        }.padding(.horizontal, 12).padding(.vertical, 6).frame(width: width, alignment: .leading).background(panel)
    }

    private var returnButton: some View {
        compactNavigation("감독실") { pause(); onClose() }
            .disabled(saving).accessibilityIdentifier("managerGameReturn")
    }

    private func compactNavigation(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).managementFont(.label).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12).padding(.vertical, 8).frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(ink).background(panel)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var displayedPitchCount: (balls: Int, strikes: Int)? {
        if shownGame?.complete == true { return nil }
        guard !sceneFinished, let frame = pitchFrame else { return (0, 0) }
        return (frame.balls, frame.strikes)
    }

    private var countContext: String {
        if shownGame?.complete == true { return "경기 종료" }
        guard !sceneFinished, let frame = pitchFrame else { return "다음 타석" }
        if frame.phase == .ready || frame.phase == .flight { return frame.caption }
        return "\(frame.number)구 · " + frame.caption
    }

    @ViewBuilder private func occupiedBases(_ shown: ManagerMatchGame) -> some View {
        if !shown.complete {
            let bases = shown.bases.map { $0 != nil }
            let occupied = bases.indices.filter { bases[$0] }.map { "\($0 + 1)루" }
            MatchBaseDiamondGraphic(bases: bases)
                .accessibilityElement(children: .ignore).accessibilityLabel("주자 위치")
                .accessibilityValue(occupied.isEmpty ? "주자 없음" : occupied.joined(separator: ", "))
                .accessibilityIdentifier("managerSpectatorBases")
        }
    }

    private func countBar(_ shown: ManagerMatchGame) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(shown.complete ? "경기 종료" : halfLabel(shown.half)).foregroundStyle(gold)
                        occupiedBases(shown)
                        Spacer(minLength: 0)
                        Text(countContext).font(.caption2).foregroundStyle(ManagerInfoPalette.muted)
                            .accessibilityIdentifier("managerSpectatorCountContext")
                    }
                    ViewThatFits(in: .horizontal) {
                        countLights(shown, dotSize: countDotSize)
                        countLights(shown, dotSize: min(countDotSize, 20))
                    }.frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shown.complete ? "경기 종료" : halfLabel(shown.half)).foregroundStyle(gold)
                        Text(countContext).font(.caption2).foregroundStyle(ManagerInfoPalette.muted)
                            .accessibilityIdentifier("managerSpectatorCountContext")
                    }
                    occupiedBases(shown)
                    Spacer(minLength: 0)
                    countLights(shown, dotSize: countDotSize)
                }
            }
        }.font(.system(.subheadline, design: .monospaced).bold())
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerSpectatorCompactScore")
    }

    private func countLights(_ shown: ManagerMatchGame, dotSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            countLight("B", value: displayedPitchCount?.balls, lamps: 3, dotSize: dotSize, color: Color(hex: 0x8acda4), id: "managerSpectatorBalls")
            countLight("S", value: displayedPitchCount?.strikes, lamps: 2, dotSize: dotSize, color: gold, id: "managerSpectatorStrikes")
            countLight("O", value: shown.complete ? nil : shown.outs, lamps: max(2, shown.outs), dotSize: dotSize, color: Color(hex: 0xf0a099), id: "managerGameOuts")
        }
    }

    private func countLight(_ title: String, value: Int?, lamps: Int, dotSize: CGFloat, color: Color, id: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(.caption2, design: .monospaced).bold())
                .fixedSize(horizontal: true, vertical: false)
            if let value {
                ForEach(0..<lamps, id: \.self) { index in
                    Circle().fill(index < value ? color : ManagerInfoPalette.panel)
                        .overlay(Circle().strokeBorder(index < value ? color : ManagerInfoPalette.rule, lineWidth: 1))
                        .frame(width: dotSize, height: dotSize)
                }
            } else { Text("—").font(.caption2) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityValue(value.map(String.init) ?? "—").accessibilityIdentifier(id)
    }

    private func stadiumScoreboard(_ shown: ManagerMatchGame, fieldWidth: CGFloat) -> some View {
        let stadium = StadiumIdentity(homeTeamID: shown.home.teamID)
        let layout = InplayStadiumArt.layout(for: stadium, requested: .portrait)
        let counts = (0..<shown.rules.maximumInnings * 2).map { run(shown, half: $0) }
        return InplayStadiumScoreboard(
            stadium: stadium, size: CGSize(width: fieldWidth, height: fieldWidth / layout.aspectRatio),
            display: .init(
                away: .init(id: shown.away.teamID, name: clubName(shown.away.teamID), total: shown.awayScore),
                home: .init(id: shown.home.teamID, name: clubName(shown.home.teamID), total: shown.homeScore),
                half: shown.half, marks: counts),
            automatic: scoreboardAutomatic, manual: $scoreboardOverride, identifiers: .manager)
    }

    private var showsChangedLineup: Bool {
        guard let game else { return false }
        return ManagerSpectatorPlayback.showsChangedLineup(game, atLatestBoundary: atCurrentPosition)
    }

    private func showsStationaryRunners(_ shown: ManagerMatchGame) -> Bool {
        guard !shown.complete, !scoreboardExpanded, !saving, shown.bases.contains(where: { $0 != nil }) else { return false }
        if selectedEvent == nil || showsChangedLineup { return true }
        if !reduceMotion, let event = selectedEvent, PlateChange.regular(event),
           pitchFrame?.phase == .call, sceneElapsed >= PlateChange.cut { return false }
        if WalkAdvance.spectator(selectedEvent, pitch: pitchFrame, reduced: reduceMotion) != nil { return false }
        if let frame = pitchFrame, [.ready, .flight, .tracking, .call].contains(frame.phase) { return frame.foulElapsed == nil }
        return !playing && sceneFinished && selectedEvent?.half == shown.half
    }

    private var reactionProgress: Double? {
        guard !reduceMotion, !showsChangedLineup, !terminalStill || replaying, let event = selectedEvent else { return nil }
        return InplayReaction.managerProgress(event, elapsed: elapsed - pitchOffset)
    }

    @ViewBuilder private func fieldExchange(_ game: ManagerMatchGame, width: CGFloat) -> some View {
        if !reduceMotion, !scoreboardExpanded, !pitchingOpen {
            let relief = game.pitching?.changes.last(where: { $0.eventCount == selectedEvent?.number })
            let automatic = !showsChangedLineup && (!terminalStill || replaying)
                && relief?.source == .ai
            if benchExchange != nil || automatic {
                let stadium = StadiumIdentity(homeTeamID: game.home.teamID)
                let size = CGSize(width: width, height: width / InplayStadiumArt.layout(for: stadium, requested: .portrait).aspectRatio)
                let boardBottom = InplayStadiumArt.scoreboard(stadium, in: size)?.frame.maxY ?? 52
                Group {
                    if let benchExchange, atCurrentPosition, !playing, !replaying {
                        ExchangePlayback(exchange: benchExchange) { self.benchExchange = nil }.id(benchExchange.id)
                    } else if automatic, let event = selectedEvent, let pitch = pitchFrame, pitch.phase == .ready, pitch.index == 0,
                              let visit = RecordedExchange.manager(game, at: event.number, half: event.half, pitcher: true) {
                        ExchangeFrame(exchange: visit, progress: pitch.localProgress)
                    }
                }
                .padding(.top, boardBottom)
                .allowsHitTesting(false)
            }
        }
    }

    private func spectatorScene(_ official: ManagerMatchGame, shown: ManagerMatchGame, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            let displayedEvent = showsChangedLineup ? nil : selectedEvent
            let field = ManagerInplaySceneView(game: official, event: displayedEvent, elapsed: min(sceneElapsed, sceneDuration),
                                   width: width, managedTeamID: world.controlledClubID,
                                   stadiumOverlay: AnyView(stadiumScoreboard(shown, fieldWidth: width)),
                                   boardExpanded: scoreboardExpanded, pitch: showsChangedLineup ? nil : pitchFrame,
                                   onPitchPreparationCompleted: { preparedPitchEvent = $0 },
                                   onFieldPrepared: { preparedFieldEvent = $0 },
                                   stillFrameTime: terminalStill && !replaying ? min(sceneElapsed, sceneDuration) : nil,
                                   cameraMode: replaying ? .replay : .live,
                                   reactionProgress: reactionProgress,
                                   closeScore: abs(shown.homeScore - shown.awayScore) <= 1,
                                   callElapsed: sceneElapsed - sceneDuration)
            field
                .overlay(alignment: .top) { fieldExchange(official, width: width) }
                .overlay {
                    if showsStationaryRunners(shown) {
                        InplayRunnerMarkers(runners: InplayBaseRunner.manager(shown), overhead: true,
                                            hidden: $runnerMarkersHidden, selected: $selectedRunner, inspect: pause,
                                            leadFielders: field.leadFielders)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if displayedEvent != nil {
                        compactNavigation("스킵", action: skipScene).disabled(sceneFinished)
                            .accessibilityIdentifier("managerSpectatorSkip").padding(6)
                    }
                }
            sceneFooter(official, shown: shown)
        }.frame(maxWidth: .infinity).background(panel)
    }

    private func sceneFooter(_ official: ManagerMatchGame, shown: ManagerMatchGame) -> some View {
        Group {
            let labels = sceneLabels(official, shown: shown)
            if !reduceMotion, !showsChangedLineup, !terminalStill || replaying,
               let event = selectedEvent, let pitch = pitchFrame, pitch.phase == .call,
               let preview = PlatePreview.spectator(official, event: event, pitch: pitch, receipt: sceneElapsed - sceneDuration) {
                FoulReceiptRow(label: labels) {
                    preview.card.frame(width: 116, height: 40)
                }
            } else {
                labels
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ManagerSpectatorFooterHeight.self, value: geometry.size.height)
        })
    }

    private func sceneLabels(_ official: ManagerMatchGame, shown: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsChangedLineup, let next = official.nextBatterID {
                let pitcher = official.currentPitcherID(for: official.defendingTeam)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Text("다음 타자 · " + playerName(next, game: official))
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 6) }
                    Text("투수 · " + playerName(pitcher, game: official))
                }
            } else if let event = selectedEvent {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("타자 · " + playerName(event.batterID, game: official))
                        Text("투수 · " + playerName(event.pitcherID, game: official))
                    }
                } else {
                    HStack {
                        Text("타자 · " + playerName(event.batterID, game: official))
                        Spacer(minLength: 6)
                        Text("투수 · " + playerName(event.pitcherID, game: official))
                    }
                }
            }
            HStack(alignment: .top, spacing: 6) {
                if let event = selectedEvent, sceneFinished, !showsChangedLineup {
                    Text(event.outcome.label + (event.scored.isEmpty ? "" : " · \(event.scored.count)득점"))
                        .foregroundStyle(gold).accessibilityIdentifier("managerSpectatorOutcome")
                } else if playing, elapsed >= pitchOffset, let play = selectedEvent?.presentation?.play,
                          let call = BroadcastClip.commentary(play, at: sceneElapsed) {
                    Text(call).foregroundStyle(gold)
                } else {
                    Text(replaying ? "이전 플레이" : playing ? "관전 중" : official.canChangePitcher(teamID: world.controlledClubID) && sceneFinished
                         ? "우리 수비 시작 전 · 불펜 확인" : "일시정지")
                }
                Spacer(minLength: 0)
                Text(replaying ? "다시보기 · 이전 플레이" : shown.complete ? "경기 종료" : "현재 플레이")
                    .accessibilityIdentifier("managerSpectatorState").accessibilityValue(qaValue(spectatorMetadata(official, shown: shown)))
            }.foregroundStyle(ManagerInfoPalette.muted)
            if selectedEvent?.presentation == nil, selectedEvent != nil {
                Text("이 타석의 장면은 미수집입니다. 경기 정보에서 실제 기록을 확인할 수 있습니다.")
                    .foregroundStyle(ManagerInfoPalette.muted)
            }
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
    }

    private func dockButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.bold()).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 3)
                .frame(maxWidth: .infinity).frame(minHeight: typeSize.isAccessibilitySize ? 88 : 44)
                .foregroundStyle(primary ? panel : ink).background(primary ? gold : panel)
                .overlay(Rectangle().strokeBorder(primary ? gold : ManagerInfoPalette.rule, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func pitchingButton(_ game: ManagerMatchGame) -> some View {
        dockButton(pendingChange == nil && pendingBatter == nil ? (typeSize.isAccessibilitySize ? "교체" : "선수 교체") : "교체 재시도") {
            guard !tacticsOpen, pendingTactics == nil else { return }
            pause()
            selectedPitcherID = pendingChange?.incomingPitcherID; selectedBatterID = pendingBatter?.incomingBatterID
            fieldSubstitutionTarget = pendingBatter?.target
            if let target = fieldSubstitutionTarget {
                switch target { case .runner: fieldSubstitutionMode = .runner; case .defense: fieldSubstitutionMode = .defense }
            } else { fieldSubstitutionMode = nil }
            batterChangeTab = pendingBatter != nil && fieldSubstitutionMode == nil
            pitchingOpen = true
        }.disabled(saving || pending != nil || pendingHalf != nil || pendingTactics != nil)
            .accessibilityLabel(pendingChange == nil && pendingBatter == nil ? "선수 교체 · 투수, 대타, 대주자, 수비" : "교체 재시도").accessibilityIdentifier("managerPitchingOpen")
    }

    private var informationButton: some View {
        dockButton(typeSize.isAccessibilitySize ? (game?.complete == true && sceneFinished && !replaying ? "결과" : "정보")
                   : (game?.complete == true && sceneFinished && !replaying ? "경기 결과" : "경기 정보")) {
            pause(); informationOpen = true
        }
            .disabled(saving).accessibilityLabel(game?.complete == true && sceneFinished && !replaying ? "경기 결과" : "경기 정보")
            .accessibilityIdentifier("managerGameInformationOpen")
    }

    private var speedControls: some View {
        HStack(spacing: 2) {
            ForEach([1, 2, 4], id: \.self) { value in
                Button { speed = value } label: {
                    Text("\(value)×").font(.caption.bold()).frame(minWidth: 44)
                        .frame(maxWidth: .infinity).frame(height: typeSize.isAccessibilitySize ? 60 : 44)
                        .foregroundStyle(speed == value ? panel : ink).background(speed == value ? gold : panel)
                        .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                }.buttonStyle(.plain).accessibilityIdentifier("managerSpectatorSpeed-\(value)")
                    .accessibilityAddTraits(speed == value ? .isSelected : [])
            }
        }
    }

    private func spectatorControls(_ game: ManagerMatchGame) -> some View {
        let visibleHalf = sceneFinished ? game.half : selectedEvent?.half ?? game.half
        let latestOnly = replaying
        return VStack(spacing: 6) {
            if typeSize.isAccessibilitySize {
                HStack(spacing: 6) { pitchingButton(game); tacticsButton(game); informationButton }
                speedControls
            } else {
                HStack(spacing: 6) { pitchingButton(game); tacticsButton(game); informationButton; speedControls.frame(width: 136) }
            }
            HStack(spacing: 6) {
                dockButton("이전 플레이", action: previousPlay)
                    .disabled(saving || pending != nil || pendingHalf != nil || pendingTactics != nil || pendingBatter != nil || game.events.isEmpty || (replaying && displayedEvent == 0))
                    .accessibilityIdentifier("managerSpectatorPrevious")
                dockButton(saving ? "저장 중" : pending != nil ? "다시 시도" : playing ? "일시정지"
                           : game.complete && sceneFinished && !replaying ? "경기 종료" : "재생", primary: true, action: togglePlayback)
                    .disabled(saving || pendingHalf != nil || pendingChange != nil || pendingTactics != nil || pendingBatter != nil || (game.complete && (selectedEvent == nil || (sceneFinished && !replaying))))
                    .accessibilityLabel(playLabel(game)).accessibilityIdentifier("managerSpectatorPlayPause")
                dockButton(replaying ? "최신으로" : pendingHalf != nil ? "재시도" : typeSize.isAccessibilitySize ? "공격 넘김" : "이번 공격 넘기기") {
                    advanceToNextHalf(expectedHalf: visibleHalf, latestOnly: latestOnly)
                }
                    .disabled(saving || pending != nil || pendingChange != nil || pendingTactics != nil || pendingBatter != nil || (game.complete && atCurrentPosition))
                    .accessibilityLabel(replaying ? "최신으로" : pendingHalf != nil ? "이번 공격 넘기기 저장 재시도" : "이번 공격 넘기기")
                    .accessibilityIdentifier("managerSpectatorNextHalf")
            }
        }.fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 6).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerSpectatorDock")
    }

    private func tacticsButton(_ game: ManagerMatchGame) -> some View {
        dockButton(pendingTactics == nil ? "전술" : typeSize.isAccessibilitySize ? "재시도" : "전술 재시도",
                   primary: game.currentTactics(for: world.controlledClubID) != .balanced
                        || game.queuedAttack != nil || game.queuedFielderOrder != nil) {
            guard !pitchingOpen, !saving, pendingChange == nil, pendingBatter == nil, pending == nil, pendingHalf == nil,
                  !replaying, let live = self.game, !live.complete, live.rules.tacticsVersion == 1 else { return }
            pause()
            tacticsDraft = game.currentTactics(for: world.controlledClubID)
            if let pendingTactics {
                tacticsDraft.batting = pendingTactics.batting; tacticsDraft.pitching = pendingTactics.pitching
                if let defense = pendingTactics.defense { tacticsDraft.defense = defense }
            }
            attackDraft = pendingTactics?.attack ?? game.queuedAttack ?? .player
            let order = pendingTactics?.fielderOrder ?? game.queuedFielderOrder
            fielderDraft = order?.clearsOrder == true ? nil : order
            let positions = quickFielderPositions(game.defendingTeam)
            selectedTacticsFielder = order?.position ?? (positions.contains(.shortstop) ? .shortstop : positions.first)
            teamTacticsExpanded = false
            manualFielding = order?.location != nil
            tacticsOpen = true
        }.disabled(saving || pending != nil || pendingHalf != nil || pendingChange != nil || pendingBatter != nil || replaying
                   || game.complete || game.rules.tacticsVersion != 1)
            .accessibilityLabel(pendingTactics == nil ? "전술 설정" : "전술 저장 재시도")
            .accessibilityValue([game.currentTactics(for: world.controlledClubID).batting.label,
                                 game.currentTactics(for: world.controlledClubID).pitching.label,
                                 savedPersonalOrder(game)].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(game.rules.tacticsVersion == 1 ? "다음 타석에 적용할 성향을 정합니다." : "다음 새 경기부터 사용할 수 있습니다.")
            .accessibilityIdentifier("managerTacticsOpen")
    }

    private func tacticsAlert(_ game: ManagerMatchGame, in size: CGSize) -> some View {
        let personal = game.tactics?.openingPlan != nil
        let fielding = personal && game.defendingTeam.teamID == world.controlledClubID
        let batting = personal && game.battingTeam.teamID == world.controlledClubID
        let drawerHeight = max(1, floor(size.height * (typeSize.isAccessibilitySize ? 0.72 : 0.51)))
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        let heading = typeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(spacing: 0) {
            quickSignScore(game)
            quickSignField(game, showsPlacement: fielding)
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Capsule().fill(gold.opacity(0.75)).frame(width: 34, height: 3).accessibilityHidden(true)
                    heading {
                        Text("퀵 사인").managementFont(typeSize.isAccessibilitySize ? .label : .sectionTitle)
                            .accessibilityAddTraits(.isHeader).accessibilityFocused($tacticsTitleFocused)
                            .accessibilityIdentifier("managerTacticsState").accessibilityValue(qaValue(tacticsMetadata()))
                        if typeSize < .xxxLarge { Spacer(minLength: 0) }
                        Text(personal ? "다음 한 타석" : "이번 경기").managementFont(.helper).foregroundStyle(gold)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .overlay { ManagementStepFrame().strokeBorder(gold.opacity(0.7)).allowsHitTesting(false) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
                Divider().overlay(ManagerInfoPalette.rule)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let tacticsFailure {
                            Text(tacticsFailure).managementFont(.helper)
                                .foregroundStyle(Color(hex: 0xf0a099)).accessibilityIdentifier("managerTacticsFailure")
                        }
                        if batting { quickBatting(game) }
                        if fielding { quickFielding(game) }
                        teamTactics(game)
                        gameDetails("현재 장면·전술 효과", identifier: "managerTacticsEffectsToggle") {
                            if let actual = selectedEvent?.tactics {
                                let pieces = [actual.batting.label, actual.pitching.label]
                                    + [actual.attack?.label, actual.defense?.label].compactMap { $0 }
                                    + [actual.fielderOrder.map { $0.position.label + " " + $0.label }].compactMap { $0 }
                                Text("저장된 장면 · " + pieces.joined(separator: " / "))
                            }
                            Text("지시를 저장해도 이미 기록된 투구와 장면은 바뀌지 않습니다.")
                            Text("정교형·장타형은 컨택과 파워를 최대 10점 교환합니다. 승부·유인은 존 진입률을 ±2.5%p 조절합니다.")
                        }.managementFont(.helper)
                    }.fixedSize(horizontal: false, vertical: true)
                        .padding(10).frame(maxWidth: 540, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }.accessibilityIdentifier("managerTacticsScroll")
                Divider().overlay(ManagerInfoPalette.rule)
                actions {
                    Button(pendingTactics == nil ? "취소" : "경기로 복귀") { if !saving { tacticsOpen = false } }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .disabled(saving).accessibilityIdentifier("managerTacticsCancel")
                    Button(pendingTactics == nil ? "지시 저장" : "저장 재시도", action: confirmTactics)
                        .buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(!canConfirmTactics).accessibilityIdentifier("managerTacticsConfirm")
                }.padding(8).frame(maxWidth: 540).frame(maxWidth: .infinity)
            }.frame(height: drawerHeight)
                .background(panel, in: ManagementStepFrame())
                .overlay { ManagementStepFrame().strokeBorder(gold).allowsHitTesting(false) }
                .accessibilityElement(children: .contain).accessibilityIdentifier("managerQuickSignDrawer")
        }.frame(width: size.width, height: size.height)
            .background(ManagerInfoPalette.canvas)
            .foregroundStyle(ink).tint(gold)
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("managerTacticsAlert")
            .accessibilityAction(.escape) { if !saving { tacticsOpen = false } }
            .task { await Task.yield(); tacticsTitleFocused = true }
    }

    private func quickSignScore(_ game: ManagerMatchGame) -> some View {
        let half = "\(game.half / 2 + 1)회" + (game.half.isMultiple(of: 2) ? "초" : "말")
        let names = typeSize.isAccessibilitySize
            ? "\(game.awayScore) : \(game.homeScore)"
            : "\(clubName(game.away.teamID)) \(game.awayScore) : \(game.homeScore) \(clubName(game.home.teamID))"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(half).foregroundStyle(gold)
                Text("\(game.outs)아웃").foregroundStyle(ink)
                Spacer(minLength: 0)
                Text(names).foregroundStyle(ink)
            }.fixedSize(horizontal: false, vertical: true)
            Text("\(half) · \(game.outs)아웃 · \(game.awayScore) : \(game.homeScore)").foregroundStyle(ink)
        }.managementFont(.helper).padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading).background(panel)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(half), \(game.outs)아웃, \(clubName(game.away.teamID)) \(game.awayScore)점, \(clubName(game.home.teamID)) \(game.homeScore)점")
            .accessibilityIdentifier("managerQuickSignScore")
    }

    private func quickSignField(_ game: ManagerMatchGame, showsPlacement: Bool) -> some View {
        GeometryReader { area in
            let layout = InplayStadiumArt.layout(for: StadiumIdentity(homeTeamID: game.home.teamID), requested: .portrait)
            let width = max(1, min(area.size.width, area.size.height * layout.aspectRatio / 0.70))
            let height = width / layout.aspectRatio
            let position = showsPlacement ? selectedTacticsFielder : nil
            let projection = CGRect(x: (area.size.width - width) / 2, y: area.size.height - height,
                                    width: width, height: height)
            Color.clear
                .background(alignment: .bottom) {
                    ManagerInplaySceneView(game: game, event: nil, elapsed: 0, width: width, managedTeamID: world.controlledClubID,
                        showsPitchReceipt: false, previewFieldingPositions: showsPlacement ? previewFieldingPositions : nil)
                        .frame(width: width, height: height)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
                .overlay {
                    if let position, let base = tacticsDraft.fieldingPoint(position),
                       let current = quickPlacementPoint(position),
                       let territory = ManagerFielderTerritory.forPosition(position) {
                        ManagerQuickSignPlacement(position: position, base: base, current: current, territory: territory,
                            projection: projection, editable: manualFielding && canEditQuickSign,
                            move: { updateQuickPlacement($0, position: position, in: game) })
                            .id(position)
                    }
                }
                .clipped()
        }.background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("다음 타석의 경기장 미리보기")
            .accessibilityIdentifier("managerQuickSignField")
    }

    private var canEditQuickSign: Bool { pendingTactics == nil && !saving }

    private var previewFieldingPositions: [FieldPoint] {
        ManagerTacticsPlan.resolveFielding(alignment: tacticsDraft.alignment, placements: tacticsDraft.fieldingPlacements, individual: nil)
    }

    private func quickPlacementPoint(_ position: FieldPosition) -> FieldPoint? {
        guard let index = DetailedFieldRules.names.firstIndex(of: position.rawValue) else { return nil }
        return ManagerTacticsPlan.resolveFielding(alignment: tacticsDraft.alignment, placements: tacticsDraft.fieldingPlacements,
                                                individual: fielderDraft)[index]
    }

    private func updateQuickPlacement(_ target: FieldPoint, position: FieldPosition, in game: ManagerMatchGame) {
        guard canEditQuickSign, selectedTacticsFielder == position,
              let playerID = game.defendingTeam.lineup.defense[position.rawValue],
              let base = tacticsDraft.fieldingPoint(position),
              let point = ManagerFielderTerritory.forPosition(position)?.clamped(target, from: base) else { return }
        if point != base {
            fielderDraft = ManagerFielderPositionOrder(playerID: playerID, position: position, alignment: .standard, location: point)
        } else if fielderDraft?.position == position {
            fielderDraft = nil
        }
    }

    private func savedPersonalOrder(_ game: ManagerMatchGame) -> String? {
        if let attack = game.queuedAttack { return "저장된 지시 · " + attack.label }
        if let order = game.queuedFielderOrder { return "저장된 지시 · " + order.position.label + " " + order.label }
        return nil
    }

    private func quickBatting(_ game: ManagerMatchGame) -> some View {
        let batter = game.nextBatterID.flatMap(game.battingTeam.player)
        let runners = game.bases.enumerated().compactMap { index, runner in runner == nil ? nil : "\(index + 1)루" }
        let context = runners.isEmpty ? "주자 없음" : runners.joined(separator: "·") + " 주자"
        let quickOrders: [ManagerAttackOrder] = [.aggressive, .sacrificeFly, .bunt]
        let layout = typeSize >= .xxxLarge ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return VStack(alignment: .leading, spacing: 6) {
            quickSubject(batter, detail: "\(game.nextOrder + 1)번 타순 · " + context, id: "managerIndividualBatter")
            if let saved = savedPersonalOrder(game) { quickSavedOrder(saved) }
            layout {
                ForEach(quickOrders, id: \.rawValue) { order in
                    let title = order == .sacrificeFly ? "희생플라이" : order == .bunt ? "번트" : order.label
                    let reason = game.mayQueue(order) ? nil : attackUnavailableReason(order, game: game)
                    quickOption(title, selected: attackDraft == order, detail: reason, enabled: game.mayQueue(order)) {
                        attackDraft = order
                    }.accessibilityIdentifier("managerLiveAttack-" + order.rawValue)
                }
            }
            if attackDraft != .player {
                Text(attackDraft.guidance).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .accessibilityIdentifier("managerLiveAttackSelection")
            }
            gameDetails("전체 작전 보기", identifier: "managerQuickSignAllAttack") {
                if tacticsDraft.recommendation != .player {
                    Text("경기 준비 추천 · " + tacticsDraft.recommendation.label).managementFont(.helper)
                }
                quickOption(ManagerAttackOrder.player.label, selected: attackDraft == .player,
                            detail: ManagerAttackOrder.player.guidance) { attackDraft = .player }
                    .accessibilityIdentifier("managerLiveAttack-player")
                Text("대타가 들어오면 개인 지시는 풀립니다.").managementFont(.helper)
            }
        }
    }

    private func attackUnavailableReason(_ order: ManagerAttackOrder, game: ManagerMatchGame) -> String? {
        guard order == .bunt || order == .sacrificeFly else { return nil }
        if game.outs >= 2 { return "2아웃 전만 가능" }
        return order == .sacrificeFly ? "3루 주자 필요" : "주자 필요"
    }

    private func quickFielderPositions(_ team: ManagerMatchTeam) -> [FieldPosition] {
        FieldPosition.allCases.filter {
            team.lineup.defense[$0.rawValue] != nil && ManagerFielderTerritory.forPosition($0) != nil
        }
    }

    private func quickFielding(_ game: ManagerMatchGame) -> some View {
        let team = game.defendingTeam
        let positions = quickFielderPositions(team)
        let selected = selectedTacticsFielder.flatMap { positions.contains($0) ? $0 : nil }
        let player = selected.flatMap { team.lineup.defense[$0.rawValue] }.flatMap(team.player)
        let layout = typeSize >= .xxxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 7) {
            layout {
                quickSubject(player, detail: selected.map { "\($0.label) · \($0.rawValue)" } ?? "수비수 선택",
                             id: "managerLiveFielderSubject")
                if typeSize < .xxxLarge { Spacer(minLength: 0) }
                if !positions.isEmpty {
                    Menu {
                        ForEach(positions) { position in
                            let label = fielderName(position, in: team)
                            Button(label) { selectedTacticsFielder = position }
                                .accessibilityIdentifier("managerIndividualFielder-" + position.rawValue)
                        }
                    } label: {
                        Label("대상 변경", systemImage: "chevron.right").labelStyle(.titleAndIcon)
                            .managementFont(.helper).foregroundStyle(ink).frame(minHeight: 44)
                    }.disabled(!canEditQuickSign)
                        .accessibilityLabel("지시 대상 변경")
                        .accessibilityValue(selected.map { fielderName($0, in: team) } ?? "선택 안 됨")
                        .accessibilityIdentifier("managerIndividualFielderPicker")
                }
            }
            if let saved = savedPersonalOrder(game) { quickSavedOrder(saved) }
            if let selected, let player, let point = quickPlacementPoint(selected) {
                let choices = ManagerFielderPositionOrder.choices(for: selected)
                let paired = choices.contains(.left) && choices.contains(.right)
                let other = paired ? choices.filter { $0 != .left && $0 != .right } : choices
                if paired {
                    Text("빠른 배치").managementFont(.helper).foregroundStyle(gold).accessibilityAddTraits(.isHeader)
                    let pair = typeSize >= .xxxLarge ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
                    pair {
                        fieldOption(.left, position: selected, playerID: player.id, icon: "arrow.left")
                        fieldOption(.right, position: selected, playerID: player.id, icon: "arrow.right")
                    }
                }
                Button { manualFielding.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "scope").foregroundStyle(gold).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("직접 위치 조정").managementFont(.label)
                            Text(manualFielding ? "구장 마커를 끌어 위치를 정하세요" : "허용 구역 안에서 이동")
                                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        }.fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: manualFielding ? "checkmark" : "chevron.right")
                            .foregroundStyle(gold).accessibilityHidden(true)
                    }.padding(8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).background(ManagerInfoPalette.canvas)
                    .overlay { ManagementStepFrame().strokeBorder(manualFielding ? gold : ManagerInfoPalette.rule).allowsHitTesting(false) }
                    .disabled(!canEditQuickSign)
                    .accessibilityAddTraits(manualFielding ? .isSelected : [])
                    .accessibilityIdentifier("managerQuickSignManual")

                if manualFielding {
                    ManagerFieldPositionNudges(position: selected, point: point, enabled: canEditQuickSign) {
                        updateQuickPlacement($0, position: selected, in: game)
                    }
                }
                if !other.isEmpty {
                    gameDetails("다른 배치 보기", identifier: "managerQuickSignOtherPositions") {
                        ForEach(other, id: \.rawValue) { value in fieldOption(value, position: selected, playerID: player.id) }
                    }
                }
            }
            if let order = fielderDraft {
                Text("선택 · \(order.position.label) \(team.player(order.playerID)?.name ?? "") / \(order.label)")
                    .managementFont(.helper).foregroundStyle(gold).accessibilityIdentifier("managerIndividualFielderOrder")
                Button("개인 지시 해제") { fielderDraft = nil }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .disabled(!canEditQuickSign).accessibilityIdentifier("managerIndividualFielderClear")
            }
        }
    }

    private func fieldOption(_ value: ManagerDefensiveAlignment, position: FieldPosition, playerID: UUID, icon: String? = nil) -> some View {
        let selected = fielderDraft?.position == position && fielderDraft?.location == nil && fielderDraft?.alignment == value
        return quickOption(value.label, selected: selected, icon: icon) {
            manualFielding = false
            fielderDraft = ManagerFielderPositionOrder(playerID: playerID, position: position, alignment: value)
        }.accessibilityIdentifier("managerIndividualAlignment-" + value.rawValue)
    }

    private func quickSubject(_ player: ManagerWorldPlayer?, detail: String, id: String) -> some View {
        HStack(spacing: 8) {
            if let player { ManagerRosterPortrait(player: player, size: typeSize.isAccessibilitySize ? 36 : 42) }
            VStack(alignment: .leading, spacing: 2) {
                Text(player.map { "#\($0.number) \($0.name)" } ?? "지시 대상").managementFont(.label)
                Text(detail).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine).accessibilityIdentifier(id)
    }

    private func quickSavedOrder(_ saved: String) -> some View {
        Text(saved).managementFont(.helper).foregroundStyle(gold)
            .accessibilityIdentifier("managerPersonalOrderSaved")
    }

    private func quickOption(_ title: String, selected: Bool, icon: String? = nil, detail: String? = nil,
                             enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    if let icon { Image(systemName: icon).accessibilityHidden(true) }
                    Text(title)
                }.managementFont(.helper)
                if let detail {
                    Text(detail).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }
            }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 3).padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? gold : ink)
                .background(selected ? gold.opacity(0.14) : ManagerInfoPalette.canvas)
                .overlay { ManagementStepFrame().strokeBorder(selected ? gold : ManagerInfoPalette.rule).allowsHitTesting(false) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled || !canEditQuickSign)
            .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func fielderName(_ position: FieldPosition, in defense: ManagerMatchTeam) -> String {
        let player = defense.lineup.defense[position.rawValue].flatMap(defense.player)
        return position.label + (player.map { " · " + $0.name } ?? "")
    }

    private func teamTactics(_ game: ManagerMatchGame) -> some View {
        let plan = game.currentTactics(for: world.controlledClubID)
        return VStack(alignment: .leading, spacing: 8) {
            Button { teamTacticsExpanded.toggle() } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("팀 전술 · 이번 경기").managementFont(.label).foregroundStyle(gold)
                        Text("타격 \(plan.batting.label) · 투구 \(plan.pitching.label) · \(plan.alignment.label)")
                            .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: teamTacticsExpanded ? "chevron.up" : "chevron.down").accessibilityHidden(true)
                }.padding(8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).background(panel)
                .accessibilityValue(teamTacticsExpanded ? "펼쳐짐" : "접힘")
                .accessibilityIdentifier("managerLiveTeamTacticsToggle")
            if teamTacticsExpanded {
                Text("바꾸기 전까지 유지됩니다.").managementFont(.helper)
                Text("타격 성향").managementFont(.label).foregroundStyle(gold)
                ForEach(ManagerBattingTactic.allCases, id: \.rawValue) { value in
                    tacticOption(value.label, selected: tacticsDraft.batting == value) { tacticsDraft.batting = value }
                        .accessibilityIdentifier("managerTacticsBatting-" + value.rawValue)
                }
                Text("투구 성향").managementFont(.label).foregroundStyle(gold)
                ForEach(ManagerPitchingTactic.allCases, id: \.rawValue) { value in
                    tacticOption(value.label, selected: tacticsDraft.pitching == value) { tacticsDraft.pitching = value }
                        .accessibilityIdentifier("managerTacticsPitching-" + value.rawValue)
                }
                if game.tactics?.openingPlan != nil {
                    Text("팀 수비 배치").managementFont(.label).foregroundStyle(gold)
                    ManagerTacticsChoices(values: ManagerDefensiveAlignment.allCases, selection: tacticsDraft.alignment,
                        label: { $0 == .deep ? "외야 후퇴 · 장타 대비" : $0.label },
                        enabled: { _ in pendingTactics == nil && !saving },
                        identifier: { "managerLiveDefense-" + $0.rawValue }) { tacticsDraft.defense = $0 }
                    ManagerAlignmentDiagram(alignment: tacticsDraft.alignment, placements: tacticsDraft.fieldingPlacements)
                }
            }
        }
    }

    private func tacticOption(_ title: String, selected: Bool, detail: String? = nil,
                              enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(gold).accessibilityHidden(true) }
            }.padding(8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).background(panel)
                .overlay(Rectangle().strokeBorder(selected ? gold : ManagerInfoPalette.rule, lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled || saving || pendingTactics != nil || pendingBatter != nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var canConfirmTactics: Bool {
        guard !saving, pendingBatter == nil, !replaying, let game, !game.complete, game.rules.tacticsVersion == 1,
              game.tactics?.managedTeamID == world.controlledClubID else { return false }
        return pendingTactics != nil || game.changesTactics(tacticsCommand(for: game, id: fixtureID).instruction, for: world.controlledClubID)
    }

    private func confirmTactics() {
        guard canConfirmTactics, let game else { return }
        let command = pendingTactics ?? tacticsCommand(for: game)
        pendingTactics = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.setTactics(command, for: career)
            world = saved; pendingTactics = nil; tacticsFailure = nil; tacticsOpen = false; onChange(saved)
        } catch {
            tacticsFailure = "전술 저장에 실패했습니다. 선택과 같은 요청을 유지했습니다. 다시 시도하거나 정보 화면에서 최신 저장을 불러와 주세요.\n" + error.localizedDescription
        }
    }

    private func tacticsCommand(for game: ManagerMatchGame, id: UUID = UUID()) -> ManagerSetTacticsCommand {
        let current = game.currentTactics(for: world.controlledClubID)
        let defense = current.alignment == tacticsDraft.alignment ? nil : tacticsDraft.alignment
        let currentAttack = game.queuedAttack ?? .player
        let attack = attackDraft == currentAttack ? nil : attackDraft
        let previousOrder = game.queuedFielderOrder
        var draftOrder = fielderDraft
        if let draft = draftOrder, let point = draft.location, let base = tacticsDraft.fieldingPoint(draft.position),
           let normalized = ManagerFielderTerritory.forPosition(draft.position)?.clamped(point, from: base) {
            draftOrder?.location = normalized
        }
        let order: ManagerFielderPositionOrder? = draftOrder == previousOrder ? nil : draftOrder ?? previousOrder.map {
            ManagerFielderPositionOrder(playerID: $0.playerID, position: $0.position, alignment: .standard)
        }
        let batterID = attack.flatMap { $0 == .player ? nil : game.nextBatterID }
        let count = game.tactics?.openingPlan == nil ? nil : (game.battingChanges?.changes.count ?? 0)
        return ManagerSetTacticsCommand(id: id, expectedRevision: world.revision, expectedGameDate: world.gameDate,
            fixtureID: fixtureID, expectedEventCount: game.events.count, batting: tacticsDraft.batting,
            pitching: tacticsDraft.pitching, defense: defense, attack: attack, batterID: batterID,
            fielderOrder: order, battingChangesCount: count)
    }

    private func tacticsMetadata() -> String {
        let plan = game?.currentTactics(for: world.controlledClubID) ?? .balanced
        let values = ["batting": plan.batting.rawValue, "pitching": plan.pitching.rawValue,
                      "draftBatting": tacticsDraft.batting.rawValue, "draftPitching": tacticsDraft.pitching.rawValue,
                      "pendingCommandID": pendingTactics?.id.uuidString ?? "", "revision": String(world.revision),
                      "changeCount": String(game?.tactics?.changes.count ?? 0), "events": String(game?.events.count ?? 0)]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private var informationView: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Text(shownGame?.complete == true ? "경기 종료 · 결과" : "경기 정보").managementFont(.screenTitle)
                        .foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    compactNavigation("닫기") { informationOpen = false }
                        .fixedSize(horizontal: true, vertical: false).accessibilityIdentifier("managerGameInformationClose")
                        .accessibilityValue(informationMusicQAValue)
                }.padding(12).frame(width: viewport.size.width, alignment: .leading).background(panel)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let shownGame {
                            if shownGame.complete {
                                Text("저장된 경기 결과입니다. 조회해도 날짜·선발 순번·기록은 바뀌지 않습니다.")
                                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                            } else if !atCurrentPosition {
                                Text("현재 표시한 플레이까지의 기록입니다. 최신 위치로 돌아가면 이후 기록을 볼 수 있습니다.")
                                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            }
                            gameScoreSummary(shownGame)
                            Button("최신 저장 불러오기", action: reload)
                                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                                .accessibilityIdentifier("managerGameReload")
                            if shownGame.complete, atCurrentPosition, !replaying, let game {
                                Button("하이라이트 보기") {
                                    gallery = BroadcastClip.gallery(game, own: world.controlledClubID)
                                }.buttonStyle(ManagementButtonStyle(variant: .secondary))
                                    .accessibilityIdentifier("managerOpenHighlights")
                            }
                            innings(shownGame)
                            BroadcastSettings()
                            pitchingSummary(shownGame)
                            if let changes = shownGame.battingChanges?.changes.filter({ $0.target != nil }), !changes.isEmpty {
                                gameDetails("대주자·수비 교체 내역 \(changes.count)건", identifier: "managerFieldSubstitutionHistory") {
                                    ForEach(changes, id: \.commandID) { change in
                                        Text(fieldSubstitutionMessage(change, in: shownGame))
                                            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("managerFieldSubstitutionHistory-" + change.commandID.uuidString)
                                    }
                                }.managementFont(.label).padding(12).background(panel)
                            }
                            gameDetails("주자·플레이 내역", identifier: "managerGamePlayDetailsToggle") {
                                runners(shownGame)
                                recentEvents(shownGame)
                            }.managementFont(.label).padding(12).background(panel)

                            gameDetails("출전 선수·타자/투수 기록", identifier: "managerGamePlayerRecordsToggle") {
                                teamStats(shownGame.away, in: shownGame)
                                teamStats(shownGame.home, in: shownGame)
                            }.managementFont(.label).padding(12).background(panel)

                            gameDetails("기록 표시 안내", identifier: "managerGameRecordRulesToggle") {
                                Text("저장된 공 순서대로 B·S와 판정 콜을 표시하며 O·점수는 현재 표시 시점을 따릅니다. 투구 시간과 경로는 표시용이며 구종·코스의 실측값이 아닙니다.")
                                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            }.managementFont(.label).padding(12).background(panel)

                        }
                    }.padding(12).frame(width: viewport.size.width, alignment: .leading)
                }.accessibilityIdentifier("managerGameInformationScroll")
                .fullScreenCover(isPresented: Binding(get: { gallery != nil }, set: { if !$0 { gallery = nil } })) {
                    if let gallery, let game {
                        MatchHighlightsView(source: .manager(game, world.controlledClubID), clips: gallery) {
                            self.gallery = nil
                        }
                    }
                }
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
            .gameMusic(nil, priority: 100)
            .task {
                #if DEBUG
                await Task.yield()
                informationMusicTrack = GameMusic.shared.verificationTrack
                #endif
            }
    }

    private var informationMusicQAValue: String {
        #if DEBUG
        return qaValue(informationMusicTrack)
        #else
        return ""
        #endif
    }

    private func gameDetails<Content: View>(_ title: String, identifier: String,
                                             @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup { content() } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle()).accessibilityIdentifier(identifier)
        }
    }

    private func gameScoreSummary(_ shown: ManagerMatchGame) -> some View {
        VStack(spacing: 10) {
            Text(shown.complete ? "최종 결과" : "관전 시점 점수").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            HStack(alignment: .top, spacing: 12) {
                scoreTeam(shown.away.teamID, runs: shown.awayScore, role: "원정")
                Text(":").managementFont(.screenTitle).foregroundStyle(gold).padding(.top, 24)
                scoreTeam(shown.home.teamID, runs: shown.homeScore, role: "홈")
            }
        }.padding(12).frame(maxWidth: .infinity).background(panel)
            .accessibilityElement(children: .combine).accessibilityIdentifier("managerGameResultSummary")
    }

    private func scoreTeam(_ id: String, runs: Int, role: String) -> some View {
        VStack(spacing: 6) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                    .frame(width: 36, height: 36).accessibilityHidden(true)
            }
            Text(clubName(id)).managementFont(.label).multilineTextAlignment(.center)
            Text(String(runs)).managementFont(.screenTitle).monospacedDigit().foregroundStyle(gold)
            Text(role).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
        }.frame(maxWidth: .infinity)
    }

    private func innings(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("이닝별 득점")
            Text("초: 원정 · 말: 홈 · —: 미실시").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            HStack(spacing: 12) {
                Text("이닝").frame(width: informationInningWidth, alignment: .leading)
                Text("원정").frame(maxWidth: .infinity, alignment: .trailing)
                Text("홈").frame(maxWidth: .infinity, alignment: .trailing)
            }.managementFont(.label).foregroundStyle(gold)
            ForEach(0..<game.rules.maximumInnings, id: \.self) { inning in
                HStack(spacing: 12) {
                    Text("\(inning + 1)회").frame(width: informationInningWidth, alignment: .leading)
                    Text(run(game, half: inning * 2)).frame(maxWidth: .infinity, alignment: .trailing)
                    Text(run(game, half: inning * 2 + 1)).frame(maxWidth: .infinity, alignment: .trailing)
                }.managementFont(.body).monospacedDigit().padding(.vertical, 6)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("managerGameInfoInning-\(inning + 1)")
                Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1).accessibilityHidden(true)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func controlledTeam(_ game: ManagerMatchGame) -> ManagerMatchTeam {
        game.home.teamID == world.controlledClubID ? game.home : game.away
    }

    private func burden(_ player: ManagerWorldPlayer, in game: ManagerMatchGame) -> Double {
        ManagerPitchingRules.workload(for: player, in: game)
    }

    private func pitchingSummary(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("투수·불펜").accessibilityIdentifier("managerPitchingHeading")
                .accessibilityValue(qaValue(pitchingMetadata(game)))
            ForEach([game.away, game.home], id: \.teamID) { team in
                if let pitcher = team.player(game.currentPitcherID(for: team)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if let club = ClubIdentity.resolve(teamID: team.teamID) {
                                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                                    .frame(width: 28, height: 28).accessibilityHidden(true)
                            }
                            Text(clubName(team.teamID) + (team.teamID == world.controlledClubID ? " · 우리 구단" : " · 상대 구단"))
                                .managementFont(.label).fixedSize(horizontal: false, vertical: true)
                        }
                        Text((pitcher.id == team.starterID ? "선발 · " : "구원 · ") + playerName(pitcher.id, game: game))
                            .managementFont(.sectionTitle).foregroundStyle(gold)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(pitchingDetail(pitcher, in: game)).managementFont(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                        .accessibilityIdentifier(team.teamID == world.controlledClubID ? "managerPitchingCurrent" : "managerPitchingOpponent")
                        .accessibilityValue(qaValue(pitcher.id.uuidString))
                }
            }
            Text(pitchingAvailability(game)).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerPitchingAvailability")
            let changes = game.pitching?.changes ?? []
            if !changes.isEmpty {
                gameDetails("교체 내역 \(changes.count)건", identifier: "managerPitchingChangesToggle") {
                    ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                        Text(halfLabel(change.half) + " · " + (change.source == .ai ? "상대 AI" : "감독")
                            + "\n" + playerName(change.outgoingID, game: game) + " → " + playerName(change.incomingID, game: game))
                            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("managerPitchingChange-\(index)")
                    }
                }.managementFont(.label)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func pitchingDetail(_ player: ManagerWorldPlayer, in game: ManagerMatchGame) -> String {
        let counts = game.pitchingStats(for: player.id)
        return "\(counts.innings)이닝 · \(counts.pitches)구 · 현재 부담 " + String(format: "%.1f", burden(player, in: game))
            + "\n경기 시작 피로 \(player.fatigue) · 기본 지구력 " + ManagerInfoDisplay.number(player.abilities.stamina)
    }

    private func pitchingAvailability(_ game: ManagerMatchGame) -> String {
        if game.pitching == nil { return "이 경기는 이전 경기 규칙을 유지합니다. 투수 교체는 새로 시작하는 경기부터 지원합니다." }
        if game.complete { return "저장된 투수 기용 기록입니다. 경기 종료 뒤에는 교체할 수 없습니다." }
        if game.canChangePitcher(teamID: world.controlledClubID) { return "우리 수비 시작 전입니다. 미사용 불펜을 선택하고 확인하면 교체합니다." }
        if game.defendingTeam.teamID != world.controlledClubID { return "우리 수비 반이닝 시작 전에 교체할 수 있습니다. 지금은 불펜을 조회할 수 있습니다." }
        if game.availableRelievers(teamID: world.controlledClubID).isEmpty { return "미사용 불펜이 없습니다. 내려간 투수는 다시 등판할 수 없습니다." }
        if game.pitching?.changes.contains(where: { $0.half == game.half }) == true {
            return "이번 반이닝의 교체를 확정했습니다. 같은 반이닝에 다시 교체할 수 없습니다."
        }
        return "등판 투수는 최소 한 타석을 마쳐야 합니다. 다음 수비 반이닝 시작 전에 교체할 수 있습니다."
    }

    /// A modal card over the paused stadium; selection itself never commits a match command.
    private func pitchingAlert(in size: CGSize) -> some View {
        let width = max(1, min(520, size.width - 24))
        let height = max(260, min(typeSize.isAccessibilitySize ? 800 : 620,
                                  size.height * (typeSize.isAccessibilitySize ? 0.94 : 0.82)))
        let headerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return ZStack {
            Color.black.opacity(0.58).ignoresSafeArea().accessibilityHidden(true)
            VStack(spacing: 0) {
                headerLayout {
                    Text(fieldSubstitutionMode?.title ?? (batterChangeTab ? "다음 타자 교체" : "불펜·투수 교체"))
                        .managementFont(typeSize.isAccessibilitySize ? .label : .sectionTitle).foregroundStyle(gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("managerPitchingState")
                        .accessibilityValue(qaValue(game.map(pitchingMetadata) ?? ""))
                        .accessibilityFocused($pitchingTitleFocused)
                    Text("관전 정지").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }.padding(12).frame(width: width, alignment: .leading).background(panel)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 6) {
                    substitutionTab("투수", selected: fieldSubstitutionMode == nil && !batterChangeTab) {
                        fieldSubstitutionMode = nil; fieldSubstitutionTarget = nil; selectedBatterID = nil; batterChangeTab = false
                    }.accessibilityIdentifier("managerSubstitutionPitcherTab")
                    substitutionTab("대타", selected: fieldSubstitutionMode == nil && batterChangeTab) {
                        fieldSubstitutionMode = nil; fieldSubstitutionTarget = nil; selectedBatterID = nil; batterChangeTab = true
                    }.accessibilityIdentifier("managerSubstitutionBatterTab")
                    substitutionTab("대주자", selected: fieldSubstitutionMode == .runner) { selectFieldMode(.runner) }
                        .accessibilityIdentifier("managerSubstitutionRunnerTab")
                    substitutionTab("수비 교체", selected: fieldSubstitutionMode == .defense) { selectFieldMode(.defense) }
                        .accessibilityIdentifier("managerSubstitutionDefenseTab")
                }.padding(.horizontal, 12).padding(.vertical, 6).background(panel)
                if let fieldSubstitutionMode {
                    fieldSubstitutionBody(fieldSubstitutionMode, width: width)
                    fieldSubstitutionFooter(fieldSubstitutionMode, width: width)
                } else if batterChangeTab {
                    pinchHitterBody(width: width)
                    pinchHitterFooter(width: width)
                } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let game {
                            let team = controlledTeam(game)
                            if let current = team.player(game.currentPitcherID(for: team)) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("현재 등판").managementFont(.helper).foregroundStyle(gold)
                                    ManagerInfoPlayerIdentity(player: current, gameDate: world.gameDate)
                                    pitcherMetrics(current, in: game)
                                }.padding(12).background(panel)
                            }
                            Text(pitchingAvailability(game)).managementFont(.helper)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("managerPitchingAvailability")
                            if let changeFailure {
                                Text(changeFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(gold).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
                                    .accessibilityIdentifier("managerPitchingError")
                                    .accessibilityValue(qaValue(pendingChange?.id.uuidString ?? ""))
                            }
                            Text("불펜 · 미사용 \(game.availableRelievers(teamID: team.teamID).count)명")
                                .managementFont(.label).foregroundStyle(gold)
                            ForEach(team.players.filter { $0.role == .pitcher && !team.lineup.rotation.contains($0.id) }) { player in
                                bullpenOption(player, team: team, game: game)
                            }
                            gameDetails("교체 규칙·등판 내역", identifier: "managerPitchingDetailsToggle") {
                                Text("확정 선발진 5명은 제외하며, 내려간 투수는 재출전할 수 없습니다. 투수 교체로 타순·DH·선발 순번은 바뀌지 않습니다.")
                                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                                pitchingSummary(game)
                            }.managementFont(.label)
                        }
                    }.padding(12).frame(width: width, alignment: .leading)
                }.frame(width: width).accessibilityIdentifier("managerPitchingScroll")
                VStack(spacing: 8) {
                    if let game, let incoming = selectedPitcherID {
                        Text(playerName(game.currentPitcherID(for: controlledTeam(game)), game: game)
                             + " → " + playerName(incoming, game: game))
                            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("managerPitchingSelection")
                    }
                    Button(pendingChange == nil ? "교체 확정" : "저장 재시도", action: confirmPitcher)
                        .buttonStyle(ManagementButtonStyle(compact: typeSize.isAccessibilitySize))
                        .fixedSize(horizontal: false, vertical: true).disabled(!canConfirmPitcher)
                        .accessibilityIdentifier("managerPitchingConfirm")
                    Button(pendingChange == nil ? "교체 취소" : "인플레이로 돌아가기", action: cancelPitching)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: typeSize.isAccessibilitySize))
                        .fixedSize(horizontal: false, vertical: true).disabled(saving)
                        .accessibilityIdentifier("managerPitchingCancel")
                }.padding(12).frame(width: width).fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1).background(panel)
                }
            }.frame(width: width, height: height)
                .background(ManagerInfoPalette.canvas, in: ManagementStepFrame())
                .clipShape(ManagementStepFrame())
                .overlay { ManagementStepFrame().strokeBorder(gold, lineWidth: 2).allowsHitTesting(false) }
                .foregroundStyle(ink).tint(gold)
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("managerPitchingAlert")
                .accessibilityAction(.escape) { if !saving { cancelPitching() } }
                .task { await Task.yield(); pitchingTitleFocused = true }
        }.frame(width: size.width, height: size.height)
    }

    private func substitutionTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(selected ? panel : ink)
                .background(selected ? gold : panel)
                .overlay(Rectangle().strokeBorder(gold, lineWidth: 1))
        }.buttonStyle(.plain).disabled(saving || pendingChange != nil || pendingBatter != nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pinchHitterBody(width: CGFloat) -> some View {
        let candidates = ManagerPinchHitterRecommendation.candidates(
            in: game, teamID: world.controlledClubID, atCurrentPosition: atCurrentPosition)
        let recommendation = candidates.first?.id
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("대타 계획").managementFont(.label).foregroundStyle(gold)
                    .accessibilityIdentifier("managerBatterChangeState").accessibilityValue(qaValue(batterChangeMetadata(recommended: recommendation)))
                Text("다음 타석 직전에만 교체합니다. 현재 저장한 타석은 바뀌지 않습니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                if let batterChangeFailure {
                    Text(batterChangeFailure).managementFont(.helper).foregroundStyle(gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerBatterChangeFailure")
                }
                if let game {
                    if !atCurrentPosition {
                        Text("현재 플레이를 마친 뒤 실제 다음 타자와 후보를 확인할 수 있습니다.")
                            .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                        Button("현재 플레이 마치고 교체") {
                            guard !saving, pendingBatter == nil else { return }
                            showLatest(game)
                        }.buttonStyle(ManagementButtonStyle(variant: .secondary))
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerBatterChangeFinishScene")
                    } else if game.complete {
                        Text("경기가 끝났습니다. 저장한 출전 기록을 확인해 주세요.").managementFont(.body)
                    } else if game.rules.battingChangeVersion != 1 {
                        Text("이전 규칙의 경기를 유지합니다. 대타는 다음 새 경기부터 지원합니다.").managementFont(.body)
                    } else if game.battingTeam.teamID != world.controlledClubID {
                        Text("우리 공격의 다음 타석 시작 전에 대타를 선택할 수 있습니다.").managementFont(.body)
                    } else if let id = game.nextBatterID, let current = game.battingTeam.player(id) {
                        Text("다음 타자 · \(game.nextOrder + 1)번 · \(game.pinchHitPosition(teamID: world.controlledClubID) ?? "")")
                            .managementFont(.label).foregroundStyle(gold)
                        ManagerInfoPlayerIdentity(player: current, gameDate: world.gameDate)
                            .accessibilityIdentifier("managerBatterChangeOutgoing")
                        batterComparison(current)
                        Text("교체 후보 \(candidates.count)명").managementFont(.label).foregroundStyle(gold)
                        if candidates.isEmpty {
                            Text("투입할 수 있는 미사용 야수가 없습니다.").managementFont(.helper)
                        }
                        ForEach(candidates) { player in
                            let recommended = player.id == recommendation
                            let selected = selectedBatterID == player.id
                            Button { selectedBatterID = player.id } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        Text("#\(player.number)").managementFont(.label).foregroundStyle(gold)
                                        Text(player.name).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(gold).accessibilityHidden(true) }
                                    }
                                    if recommended {
                                        Text("추천 · 컨택 우선").managementFont(.helper).foregroundStyle(gold)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    batterComparison(player)
                                }.padding(12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .foregroundStyle(ink).background(panel)
                                    .overlay(Rectangle().strokeBorder(selected ? gold : recommended ? gold.opacity(0.55) : ManagerInfoPalette.rule,
                                                                      lineWidth: selected ? 2 : 1))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(saving || pendingBatter != nil)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityIdentifier("managerBatterChangeOption-" + player.id.uuidString)
                        }
                    }
                    gameDetails("대타 규칙·교체 내역", identifier: "managerBatterChangeDetailsToggle") {
                        Text("같은 타순과 수비 위치를 승계합니다. DH에는 야수를 투입할 수 있습니다. 내려간 선수는 다시 출전할 수 없습니다.")
                            .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        ForEach(Array((game.battingChanges?.changes ?? []).enumerated()), id: \.offset) { _, change in
                            Text("\(change.orderIndex + 1)번 · " + playerName(change.outgoingID, game: game) + " → " + playerName(change.incomingID, game: game))
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }.padding(12).frame(width: width, alignment: .leading)
        }.frame(width: width).accessibilityIdentifier("managerBatterChangeScroll")
    }

    private func selectFieldMode(_ mode: ManagerFieldSubstitutionMode) {
        fieldSubstitutionMode = mode; batterChangeTab = false; fieldSubstitutionTarget = nil
        selectedBatterID = nil; batterChangeFailure = nil
    }

    private func fieldSubstitutionWindowText(_ mode: ManagerFieldSubstitutionMode, game: ManagerMatchGame) -> String {
        if game.complete { return "경기가 끝났습니다. 저장된 교체 내역을 확인해 주세요." }
        if !game.supportsFieldSubstitutions { return "이 경기는 이전 규칙을 유지합니다. 새 경기부터 이 교체를 사용할 수 있습니다." }
        if !game.isFieldSubstitutionWindow(mode.targets[0], teamID: world.controlledClubID) {
            return mode == .runner ? "우리 공격의 다음 타석 시작 전에 대주자를 넣을 수 있습니다."
                : "우리 수비 반이닝의 첫 타석 시작 전에 수비를 교체할 수 있습니다."
        }
        if mode == .runner && game.bases.allSatisfy({ $0 == nil }) { return "현재 루에 주자가 없습니다." }
        return mode == .runner ? "주자가 있는 루를 누르세요. 출루 기록과 책임 투수는 그대로입니다."
            : "수비 위치를 누르세요. 새 선수가 해당 자리와 타순을 이어받습니다."
    }

    private func chooseFieldTarget(_ target: ManagerFieldSubstitutionTarget) {
        guard !saving, pendingBatter == nil else { return }
        fieldSubstitutionTarget = target; selectedBatterID = nil
    }

    private func fieldSubstitutionBody(_ mode: ManagerFieldSubstitutionMode, width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let game {
                    Text(mode.title + " · " + halfLabel(game.half)).managementFont(.label).foregroundStyle(gold)
                        .accessibilityIdentifier("managerFieldSubstitutionState")
                        .accessibilityValue(ManagerInfoDisplay.qaValue([
                            "stadium": game.home.teamID, "half": String(game.half), "bases": game.bases.map { $0?.uuidString ?? "" }.joined(separator: ","),
                            "selected": selectedBatterID?.uuidString ?? "", "target": fieldSubstitutionTarget?.id ?? "",
                            "pendingCommandID": pendingBatter?.id.uuidString ?? "", "revision": String(world.revision),
                            "window": String(game.isFieldSubstitutionWindow(mode.targets[0], teamID: world.controlledClubID))
                        ]))
                    if let batterChangeFailure {
                        Text(batterChangeFailure).managementFont(.helper).foregroundStyle(Color(hex: 0xffcbab))
                            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerFieldSubstitutionFailure")
                    }
                    if !atCurrentPosition {
                        Text("최신 플레이가 끝난 뒤에만 선수 교체를 저장할 수 있습니다.")
                            .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                        Button("현재 플레이 마치고 교체") { showLatest(game) }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary))
                            .accessibilityIdentifier("managerFieldSubstitutionFinishScene").disabled(saving || pendingBatter != nil)
                    } else {
                        Text(fieldSubstitutionWindowText(mode, game: game)).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        if !game.complete && game.supportsFieldSubstitutions {
                            fieldSubstitutionMap(mode, game: game, width: width - 24)
                            if typeSize.isAccessibilitySize {
                                gameDetails("위치 목록으로 고르기", identifier: "managerFieldSubstitutionTargetList") {
                                    ForEach(mode.targets) { target in
                                        if let slot = game.fieldSubstitutionSlot(target, teamID: world.controlledClubID),
                                           !game.availableFieldSubstitutes(target, teamID: world.controlledClubID).isEmpty {
                                            Button(target.label + " · " + slot.player.name) { chooseFieldTarget(target) }
                                                .buttonStyle(ManagementButtonStyle(variant: .secondary))
                                                .disabled(saving || pendingBatter != nil)
                                                .accessibilityIdentifier("managerFieldTargetList-" + target.id)
                                        }
                                    }
                                }
                            }
                        }
                        if let target = fieldSubstitutionTarget,
                           let slot = game.fieldSubstitutionSlot(target, teamID: world.controlledClubID) {
                            HStack(spacing: 10) {
                                ManagerRosterPortrait(player: slot.player, size: 45).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(target.label) · \(slot.player.name)").managementFont(.label)
                                    Text("\(slot.orderIndex + 1)번 타순 · " + fieldPositionLabel(slot.position) + " 승계")
                                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                                }.fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }.padding(9).background(panel).accessibilityElement(children: .combine)
                                .accessibilityIdentifier("managerFieldSubstitutionOutgoing")
                            let candidates = game.availableFieldSubstitutes(target, teamID: world.controlledClubID)
                            Text("교체 후보 \(candidates.count)명").managementFont(.label).foregroundStyle(gold)
                            if candidates.isEmpty {
                                Text(slot.position == "DH" ? "투입할 수 있는 미사용 야수가 없습니다."
                                     : "같은 주포지션의 미사용 야수가 없습니다.").managementFont(.helper)
                            }
                            ForEach(candidates) { player in
                                fieldSubstitutionCandidate(player, target: target, recommended: candidates.first?.id == player.id)
                            }
                        } else if game.isFieldSubstitutionWindow(mode.targets[0], teamID: world.controlledClubID) {
                            Text("교체할 위치를 먼저 고르세요.").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                        }
                    }
                }
            }.padding(12).frame(width: width, alignment: .leading)
        }.frame(width: width).accessibilityIdentifier("managerFieldSubstitutionScroll")
    }

    private func fieldSubstitutionMap(_ mode: ManagerFieldSubstitutionMode, game: ManagerMatchGame, width: CGFloat) -> some View {
        let stadium = StadiumIdentity(homeTeamID: game.home.teamID)
        let layout = InplayStadiumArt.layout(for: stadium, requested: .portrait)
        let full = CGSize(width: max(1, width), height: max(1, width) / layout.aspectRatio)
        // Crop the same art without stretching it. All pins are projected in the uncropped coordinates first.
        let cropTop = full.height * 0.17, cropHeight = full.height * 0.75
        return ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var art = context
                art.clip(to: Path(CGRect(origin: .zero, size: size)))
                art.translateBy(x: 0, y: -cropTop)
                let board = InplayStadiumArt.draw(in: art, size: full, stadium: stadium)
                InplayStadiumArt.drawScore("\(game.awayScore) : \(game.homeScore)", in: art, size: full, board: board, homeRun: false)
            }.frame(width: full.width, height: cropHeight).accessibilityHidden(true)
            ForEach(mode.targets) { target in
                let location: FieldPoint = switch target {
                case .runner(let base): DetailedFieldRules.bases[base]
                case .defense(let position): fieldSubstitutionPosition(position, game: game)
                }
                let point = InplayFieldProjection.point(location, size: full)
                let slot = game.fieldSubstitutionSlot(target, teamID: world.controlledClubID)
                let selected = fieldSubstitutionTarget == target
                let canSelect = slot != nil && !game.availableFieldSubstitutes(target, teamID: world.controlledClubID).isEmpty
                let runner: ManagerWorldPlayer? = switch target {
                case .runner(let base): game.bases[base - 1].flatMap { game.battingTeam.player($0) }
                case .defense: nil
                }
                let marker: String = switch target {
                case .runner: target.label
                case .defense(let position): position.rawValue
                }
                let spoken: String = if let runner {
                    target.label + ", " + runner.name + ", 등번호 \(runner.number)" + (canSelect ? "" : slot == nil ? ", 교체 불가" : ", 후보 없음")
                } else if let slot {
                    target.label + ", " + slot.player.name + (canSelect ? "" : ", 후보 없음")
                } else {
                    target.label + (mode == .runner ? ", 주자 없음" : ", 교체 불가")
                }
                if mode == .defense || runner != nil {
                    let markerBackground = runner != nil
                        ? (selected ? panel : ManagerInfoPalette.canvas)
                        : (selected ? gold : Color(hex: 0x142d35).opacity(canSelect ? 0.96 : 0.78))
                    let markerInk = selected ? (runner != nil ? gold : Color(hex: 0x202721)) : ink
                    Button { chooseFieldTarget(target) } label: {
                        VStack(spacing: 1) {
                            if let runner {
                                ManagementPortrait(appearance: ManagerRosterPortrait.appearance(runner),
                                                   role: runner.role, number: runner.number)
                                    .frame(width: 25, height: 25)
                                Text("#\(runner.number)").font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    .lineLimit(1)
                            } else {
                                Text(marker).font(.system(size: 11, weight: .heavy, design: .monospaced))
                                if let slot { Text("#\(slot.player.number)").font(.system(size: 9, weight: .bold, design: .monospaced)) }
                            }
                        }.frame(width: 44, height: 44)
                            .foregroundStyle(markerInk)
                            .background(markerBackground, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? gold : ManagerInfoPalette.muted.opacity(canSelect ? 0.9 : 0.55),
                                                                                     lineWidth: selected ? 2 : 1))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!canSelect || saving || pendingBatter != nil)
                        .accessibilityLabel(spoken)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("managerFieldTarget-" + target.id)
                        .position(x: min(full.width - 23, max(23, point.x)),
                                  y: min(cropHeight - 23, max(23, point.y - cropTop)))
                        .zIndex(selected ? 2 : 1)
                }
            }
        }.frame(width: full.width, height: cropHeight).clipped()
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1).allowsHitTesting(false))
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerFieldSubstitutionStadium")
    }

    private func fieldSubstitutionPosition(_ position: FieldPosition, game: ManagerMatchGame) -> FieldPoint {
        guard let index = DetailedFieldRules.names.firstIndex(of: position.rawValue) else { return DetailedFieldRules.bases[0] }
        return (game.activeTactics?.fieldingPositions ?? DetailedFieldRules.positions)[index]
    }

    private func fieldSubstitutionCandidate(_ player: ManagerWorldPlayer, target: ManagerFieldSubstitutionTarget,
                                             recommended: Bool) -> some View {
        let selected = selectedBatterID == player.id
        let metric: String = switch target {
        case .runner: "주루 \(ManagerInfoDisplay.number(player.abilities.speed))"
        case .defense: "수비 \(ManagerInfoDisplay.number(player.abilities.defense)) · 송구 \(ManagerInfoDisplay.number(player.abilities.arm))"
        }
        return Button { selectedBatterID = player.id } label: {
            HStack(alignment: .center, spacing: 9) {
                ManagerRosterPortrait(player: player, size: 45).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("#\(player.number) \(player.name)" + (recommended ? " · 추천" : ""))
                        .managementFont(.label).foregroundStyle(recommended ? gold : ink)
                    Text(metric + " · 경기 시작 피로 \(player.fatigue)").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(gold).accessibilityHidden(true) }
            }.padding(9).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).background(panel)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? gold : recommended ? gold.opacity(0.56) : ManagerInfoPalette.rule,
                                                                          lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(saving || pendingBatter != nil)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("managerFieldSubstitutionOption-" + player.id.uuidString)
    }

    private var canConfirmFieldSubstitution: Bool {
        guard !saving, pendingChange == nil, pendingTactics == nil, atCurrentPosition, let game,
              let target = fieldSubstitutionTarget, let selectedBatterID else { return false }
        return game.availableFieldSubstitutes(target, teamID: world.controlledClubID).contains { $0.id == selectedBatterID }
    }

    private func fieldSubstitutionFooter(_ mode: ManagerFieldSubstitutionMode, width: CGFloat) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 6) {
            if let target = fieldSubstitutionTarget, let game, let selectedBatterID {
                Text("\(target.label) · " + playerName(selectedBatterID, game: game) + " 투입 예정")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            layout {
                fieldSubstitutionAction(pendingBatter == nil ? "교체 취소" : "인플레이로 돌아가기", primary: false, action: cancelPitching)
                    .disabled(saving).accessibilityIdentifier("managerFieldSubstitutionCancel")
                fieldSubstitutionAction(pendingBatter == nil ? mode.title + " 확정" : "저장 재시도", primary: true, action: confirmFieldSubstitution)
                    .disabled(!canConfirmFieldSubstitution).accessibilityIdentifier("managerFieldSubstitutionConfirm")
            }
        }.padding(12).frame(width: width).fixedSize(horizontal: false, vertical: true).layoutPriority(1).background(panel)
    }

    private func fieldSubstitutionAction(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        let active = primary ? canConfirmFieldSubstitution : !saving
        return Button(action: action) {
            Label(title, systemImage: primary ? "checkmark" : "xmark").managementFont(.label)
                .fixedSize(horizontal: false, vertical: true).padding(8)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(primary && active ? Color(hex: 0x202721) : active ? ink : ManagerInfoPalette.muted)
                .background(primary && active ? gold : Color(hex: 0x243947), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(primary && active ? gold : Color(hex: 0x7591a0), lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func confirmFieldSubstitution() {
        guard canConfirmFieldSubstitution, let game, let target = fieldSubstitutionTarget,
              let slot = game.fieldSubstitutionSlot(target, teamID: world.controlledClubID), let selectedBatterID else { return }
        let command = pendingBatter ?? ManagerChangeBatterCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count,
            expectedOrderIndex: slot.orderIndex, outgoingBatterID: slot.player.id, incomingBatterID: selectedBatterID, target: target)
        pendingBatter = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.changeBatter(command, for: career)
            if let updated = saved.play?.match(fixtureID: fixtureID)?.game, !reduceMotion, !scoreboardExpanded {
                benchExchange = RecordedExchange.manager(updated, at: updated.events.count, half: updated.half,
                                                         pitcher: false, command: command.id)
            }
            world = saved; pendingBatter = nil; self.selectedBatterID = nil; batterChangeFailure = nil
            pitchingOpen = false; onChange(saved)
            if let match = saved.play?.match(fixtureID: fixtureID)?.game,
               let notice = match.battingChanges?.changes.last, notice.commandID == command.id {
                fieldSubstitutionNotice = notice
                UIAccessibility.post(notification: .announcement, argument: fieldSubstitutionMessage(notice, in: match))
            }
        } catch {
            batterChangeFailure = "교체를 저장하지 못했습니다. 선택을 유지했습니다. 같은 교체를 다시 시도해 주세요.\n" + error.localizedDescription
        }
    }

    private func fieldPositionLabel(_ position: String) -> String {
        position == "DH" ? "지명타자" : FieldPosition(rawValue: position)?.label ?? position
    }

    private func fieldSubstitutionMessage(_ change: ManagerBattingChange, in game: ManagerMatchGame) -> String {
        guard let target = change.target else { return "" }
        return "\(halfLabel(change.half ?? game.half)) · \(target.title) · \(target.label)\n"
            + playerName(change.outgoingID, game: game) + " 대신 " + playerName(change.incomingID, game: game)
            + " · \(change.orderIndex + 1)번 \(fieldPositionLabel(change.position)) 승계"
    }

    private func fieldSubstitutionBanner(_ change: ManagerBattingChange, in game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("장내 안내 · 교체 완료").managementFont(.label).foregroundStyle(gold)
            Text(fieldSubstitutionMessage(change, in: game)).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 7).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
            .overlay(alignment: .leading) { Rectangle().fill(gold).frame(width: 3).accessibilityHidden(true) }
            .accessibilityElement(children: .combine).accessibilityIdentifier("managerFieldSubstitutionNotice")
    }

    private func batterComparison(_ player: ManagerWorldPlayer) -> some View {
        HStack(alignment: .top, spacing: 8) {
            pitchingNumber("컨택", value: ManagerInfoDisplay.number(player.abilities.contact))
            pitchingNumber("파워", value: ManagerInfoDisplay.number(player.abilities.power))
            pitchingNumber("피로", value: String(player.fatigue))
        }
    }

    private func pinchHitterFooter(width: CGFloat) -> some View {
        VStack(spacing: 8) {
            if let game, let selectedBatterID {
                Text(playerName(selectedBatterID, game: game) + " 투입")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            Button(pendingBatter == nil ? "대타 확정" : "저장 재시도", action: confirmBatterChange)
                .buttonStyle(ManagementButtonStyle(compact: typeSize.isAccessibilitySize))
                .fixedSize(horizontal: false, vertical: true).disabled(!canConfirmBatterChange)
                .accessibilityIdentifier("managerBatterChangeConfirm")
            Button(pendingBatter == nil ? "교체 취소" : "인플레이로 돌아가기", action: cancelPitching)
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: typeSize.isAccessibilitySize))
                .fixedSize(horizontal: false, vertical: true).disabled(saving)
                .accessibilityIdentifier("managerBatterChangeCancel")
        }.padding(12).frame(width: width).fixedSize(horizontal: false, vertical: true).layoutPriority(1).background(panel)
    }

    private var canConfirmBatterChange: Bool {
        guard !saving, pendingChange == nil, pendingTactics == nil, atCurrentPosition, let game,
              game.canChangeBatter(teamID: world.controlledClubID), let selectedBatterID else { return false }
        return game.availablePinchHitters(teamID: world.controlledClubID).contains { $0.id == selectedBatterID }
    }

    private func confirmBatterChange() {
        guard canConfirmBatterChange, let game, let outgoing = game.nextBatterID, let selectedBatterID else { return }
        let command = pendingBatter ?? ManagerChangeBatterCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count,
            expectedOrderIndex: game.nextOrder, outgoingBatterID: outgoing, incomingBatterID: selectedBatterID)
        pendingBatter = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.changeBatter(command, for: career)
            if let updated = saved.play?.match(fixtureID: fixtureID)?.game, !reduceMotion, !scoreboardExpanded {
                benchExchange = RecordedExchange.manager(updated, at: updated.events.count, half: updated.half,
                                                         pitcher: false, command: command.id)
            }
            world = saved; pendingBatter = nil; self.selectedBatterID = nil; batterChangeFailure = nil
            pitchingOpen = false; onChange(saved)
        } catch {
            batterChangeFailure = "대타 저장에 실패했습니다. 선택과 같은 요청을 유지했습니다. 다시 시도하거나 경기 정보에서 최신 저장을 불러와 주세요.\n" + error.localizedDescription
        }
    }

    private func batterChangeMetadata(recommended: UUID?) -> String {
        let values = ["revision": String(world.revision), "events": String(game?.events.count ?? 0),
                      "pendingCommandID": pendingBatter?.id.uuidString ?? "", "selected": selectedBatterID?.uuidString ?? "",
                      "nextBatterID": atCurrentPosition ? game?.nextBatterID?.uuidString ?? "" : "",
                      "recommended": recommended?.uuidString ?? "",
                      "changeCount": String(game?.battingChanges?.changes.count ?? 0)]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func pitcherMetrics(_ player: ManagerWorldPlayer, in game: ManagerMatchGame) -> some View {
        let counts = game.pitchingStats(for: player.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                pitchingNumber("투구", value: "\(counts.pitches)구")
                pitchingNumber("이닝", value: counts.innings)
                pitchingNumber("부담", value: String(format: "%.1f", burden(player, in: game)))
            }
            ProgressView(value: min(100, max(0, burden(player, in: game))), total: 100)
                .tint(burden(player, in: game) >= 40 ? Color(hex: 0xf0a099) : gold)
                .accessibilityLabel("현재 투구 부담").accessibilityValue(String(format: "%.1f", burden(player, in: game)))
        }
    }

    private func pitchingNumber(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            Text(value).managementFont(.label).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullpenOption(_ player: ManagerWorldPlayer, team: ManagerMatchTeam, game: ManagerMatchGame) -> some View {
        let available = game.availableRelievers(teamID: team.teamID).contains { $0.id == player.id }
        let current = game.currentPitcherID(for: team) == player.id
        let selected = selectedPitcherID == player.id
        return Button {
            selectedPitcherID = player.id
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text("#" + String(player.number)).managementFont(.helper).monospacedDigit()
                        .foregroundStyle(gold).padding(6).background(ManagerInfoPalette.canvas)
                    Text(player.name).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(gold).accessibilityHidden(true) }
                }
                Text(current ? "등판 중" : available ? (selected ? "교체 선택" : "미사용") : "등판 완료 · 재출전 불가")
                    .managementFont(.helper).foregroundStyle(gold)
                HStack(spacing: 10) {
                    pitchingNumber("피로", value: "\(player.fatigue)")
                    pitchingNumber("구위", value: ManagerInfoDisplay.number(player.abilities.stuff))
                    pitchingNumber("제구", value: ManagerInfoDisplay.number(player.abilities.control))
                }
                ProgressView(value: Double(player.fatigue), total: 100).tint(gold)
                    .accessibilityLabel("경기 시작 피로").accessibilityValue(String(player.fatigue))
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12)
                .background(panel)
                .overlay(Rectangle().stroke(selected ? gold : ManagerInfoPalette.rule, lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available || saving || pendingChange != nil)
            .accessibilityIdentifier("managerPitchingOption-" + player.id.uuidString)
            .accessibilityValue(qaValue(player.id.uuidString))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var canConfirmPitcher: Bool {
        guard !saving, pendingBatter == nil, atCurrentPosition, let game, let selectedPitcherID, game.canChangePitcher(teamID: world.controlledClubID) else { return false }
        return game.availableRelievers(teamID: world.controlledClubID).contains { $0.id == selectedPitcherID }
    }

    private func cancelPitching() {
        pitchingOpen = false
        if pendingChange == nil { selectedPitcherID = nil; changeFailure = nil }
        if pendingBatter == nil { selectedBatterID = nil; fieldSubstitutionTarget = nil; batterChangeFailure = nil }
    }

    private func confirmPitcher() {
        guard canConfirmPitcher, let game, let selectedPitcherID else { return }
        let team = controlledTeam(game)
        let command = pendingChange ?? ManagerChangePitcherCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count,
            outgoingPitcherID: game.currentPitcherID(for: team), incomingPitcherID: selectedPitcherID)
        pendingChange = command; saving = true
        defer { saving = false }
        do {
            let saved = try commandStore.changePitcher(command, for: career)
            if let updated = saved.play?.match(fixtureID: fixtureID)?.game, !reduceMotion, !scoreboardExpanded {
                benchExchange = RecordedExchange.manager(updated, at: updated.events.count, half: updated.half, pitcher: true)
            }
            world = saved; pendingChange = nil; self.selectedPitcherID = nil; changeFailure = nil
            pitchingOpen = false; onChange(saved)
        } catch { changeFailure = "투수 교체 저장 실패\n선택과 교체 요청을 유지했습니다. 같은 교체를 다시 시도하거나 경기 화면으로 돌아가 최신 저장을 불러와 주세요.\n" + error.localizedDescription }
    }

    private func runners(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(game.complete ? "종료 시 아웃과 주자" : "아웃과 주자")
            Text("아웃 \(game.outs)").managementFont(.body).accessibilityIdentifier("managerGameOuts")
            ForEach(0..<3, id: \.self) { base in
                Text("\(base + 1)루 · " + (game.bases[base].map { playerName($0, game: game) } ?? "주자 없음"))
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerGameBase-\(base + 1)")
                    .accessibilityValue(qaValue(game.bases[base]?.uuidString ?? ""))
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func recentEvents(_ game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("최근 타석")
            if game.events.isEmpty { Text("아직 완료한 타석이 없습니다.").managementFont(.body) }
            ForEach(Array(game.events.suffix(6).reversed()), id: \.number) { event in
                VStack(alignment: .leading, spacing: 6) {
                    Text(halfLabel(event.half) + " · " + playerName(event.batterID, game: game)).managementFont(.sectionTitle)
                    Text(event.outcome.label + " · \(event.pitchCount)구 · 투수 " + playerName(event.pitcherID, game: game)).managementFont(.body)
                    Text(event.scored.isEmpty ? "득점 없음" : "득점 · " + event.scored.map { playerName($0, game: game) }.joined(separator: ", "))
                        .managementFont(.label)
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("managerGameEvent-\(event.number)")
                    .accessibilityValue(qaValue(event.batterID.uuidString + "/" + event.pitcherID.uuidString))
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private struct RecordRow: Identifiable {
        let id: UUID
        let title: String
        let values: [String]
        let identifier: String
        let spoken: String
    }

    private func teamStats(_ team: ManagerMatchTeam, in game: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if let club = ClubIdentity.resolve(teamID: team.teamID) {
                    Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 36, height: 36).accessibilityHidden(true)
                }
                heading(clubName(team.teamID) + " 경기 기록")
            }
            heading("타자")
            recordTable(headers: ["타석", "타수", "안타", "홈런", "타점", "득점", "볼넷", "삼진", "타율"],
                        rows: batterRows(team, game: game))
            heading("등판 투수")
            recordTable(headers: ["이닝", "투구 수", "상대 타자", "피안타", "볼넷", "탈삼진", "실점"],
                        rows: pitcherRows(team, game: game))
            Text("자책점·ERA는 미집계입니다. 가로로 밀면 나머지 기록을 볼 수 있습니다.")
                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(panel)
    }

    private func batterRows(_ team: ManagerMatchTeam, game: ManagerMatchGame) -> [RecordRow] {
        let replacements = (game.battingChanges?.changes ?? []).filter { $0.teamID == team.teamID }.map(\.incomingID)
        let ids = team.lineup.battingOrder + replacements.filter { !team.lineup.battingOrder.contains($0) }
        return ids.map { id in
            let counts = game.battingStats(for: id)
            let values = [String(counts.plateAppearances), String(counts.atBats), String(counts.hits), String(counts.homeRuns),
                          String(counts.rbi), String(counts.runs), String(counts.walks), String(counts.strikeouts),
                          counts.atBats > 0 ? String(format: "%.3f", Double(counts.hits) / Double(counts.atBats)) : "미집계"]
            let spoken = "타석 \(counts.plateAppearances), 타수 \(counts.atBats), 안타 \(counts.hits), 홈런 \(counts.homeRuns), 타점 \(counts.rbi), 득점 \(counts.runs), 볼넷 \(counts.walks), 삼진 \(counts.strikeouts), 타율 " + values[8]
            return RecordRow(id: id, title: playerName(id, game: game), values: values,
                             identifier: "managerGameBatter-" + id.uuidString, spoken: spoken)
        }
    }

    private func pitcherRows(_ team: ManagerMatchTeam, game: ManagerMatchGame) -> [RecordRow] {
        let ids = Set(game.events.map(\.pitcherID)).union([team.starterID, game.currentPitcherID(for: team)])
        return team.players.filter { $0.role == .pitcher && ids.contains($0.id) }.map { pitcher in
            let counts = game.pitchingStats(for: pitcher.id)
            let values = [counts.innings, String(counts.pitches), String(counts.battersFaced), String(counts.hits),
                          String(counts.walks), String(counts.strikeouts), String(counts.runsAllowed)]
            let spoken = "\(counts.innings)이닝, \(counts.pitches)구, 상대 타자 \(counts.battersFaced), 피안타 \(counts.hits), 볼넷 \(counts.walks), 탈삼진 \(counts.strikeouts), 실점 \(counts.runsAllowed), 자책점과 ERA 미집계"
            return RecordRow(id: pitcher.id, title: playerName(pitcher.id, game: game), values: values,
                             identifier: "managerGamePitcher-" + pitcher.id.uuidString, spoken: spoken)
        }
    }

    private func recordTable(headers: [String], rows: [RecordRow]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                Text("선수").managementFont(.label).foregroundStyle(gold)
                    .frame(height: recordRowHeight).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(rows) { row in
                    HStack(spacing: 4) {
                        if !typeSize.isAccessibilitySize, let game,
                           let player = game.home.player(row.id) ?? game.away.player(row.id) {
                            InplayHead(identity: .manager(player, away: player.teamID == game.away.teamID), role: player.role, size: 28)
                        }
                        Text(recordPlayerTitle(row.title)).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .ignore)
                        .frame(height: recordRowHeight).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
                        .accessibilityLabel(row.title + ", " + row.spoken)
                        .accessibilityIdentifier(row.identifier)
                }
            }.padding(.leading, 8).padding(.trailing, 8).frame(width: 150)
                .background(ManagerInfoPalette.canvas)
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(headers.indices, id: \.self) { index in
                            Text(headers[index]).managementFont(.label).foregroundStyle(gold)
                                .fixedSize(horizontal: false, vertical: true).frame(width: recordCellWidth, height: recordRowHeight)
                        }
                    }
                    ForEach(rows) { row in
                        HStack(spacing: 0) {
                            ForEach(row.values.indices, id: \.self) { index in
                                Text(row.values[index]).managementFont(.body).monospacedDigit()
                                    .fixedSize(horizontal: false, vertical: true).frame(width: recordCellWidth, height: recordRowHeight)
                            }
                        }.overlay(alignment: .bottom) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
                    }
                }.accessibilityHidden(true)
            }.scrollIndicators(.visible)
        }.overlay(Rectangle().stroke(ManagerInfoPalette.rule, lineWidth: 1))
    }

    private func errorPanel(_ message: String) -> some View {
        Text(message).managementFont(.body).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panel)
            .accessibilityIdentifier("managerGameError").accessibilityValue(qaValue(pending?.id.uuidString ?? pendingHalf?.id.uuidString ?? ""))
    }

    private func prepareProjection() {
        guard projectionRevision != world.revision || projectionWorldID != world.id || cachedProjection?.eventNumber != displayedEvent else { return }
        guard let game else { cachedProjection = nil; projectionRevision = -1; return }
        cachedProjection = ManagerSpectatorPlayback.PreparedProjection(game: game, eventNumber: displayedEvent)
        projectionRevision = world.revision
        projectionWorldID = world.id
    }

    private func initializePlayback() {
        guard !initialized else { return }
        initialized = true
        defer { prepareProjection() }
        if let event = game?.events.last, event.presentation != nil {
            displayedEvent = event.number
            elapsed = game.map { ManagerSpectatorPlayback.initialElapsed(in: $0) } ?? 0
        }
    }

    private func pause() {
        instant = nil
        liveCutEvent = nil
        #if DEBUG
        playbackProbe.stop()
        #endif
        playing = false
        clockID = UUID()
        GameSound.shared.stop()
    }

    private func playLabel(_ game: ManagerMatchGame) -> String {
        if saving { return "타석 저장 중" }
        if pending != nil { return "같은 타석 저장 다시 시도" }
        if playing { return "일시정지" }
        if replaying { return "이전 플레이 재생" }
        if !sceneFinished { return "장면 재생" }
        if game.complete { return "경기 종료" }
        return "반이닝 관전 · 재생"
    }

    private func togglePlayback() {
        guard !saving, !pitchingOpen, !informationOpen, pendingHalf == nil, pendingChange == nil, pendingTactics == nil, pendingBatter == nil, !tacticsOpen, let game else { return }
        #if DEBUG
        playbackTapCount += 1
        #endif
        if playing { pause(); return }
        guard !game.complete || !sceneFinished || replaying else { return }
        if replaying && sceneFinished { elapsed = 0; resetCues() }
        segmentHalf = replaying ? nil : sceneFinished ? game.half : selectedEvent?.half
        #if DEBUG
        playbackProbe.start()
        #endif
        playing = true
        clockID = UUID()
    }

    private func previousPlay() {
        guard !saving, !tacticsOpen, pendingTactics == nil, pendingBatter == nil, pending == nil, pendingHalf == nil, let game, !game.events.isEmpty else { return }
        pause()
        terminalStill = false
        if replaying || !sceneFinished { displayedEvent = max(0, (displayedEvent ?? game.events.count) - 1) }
        else { displayedEvent = game.events.last?.number }
        fieldSubstitutionNotice = nil
        replaying = true; elapsed = 0; segmentHalf = nil; scoreboardOverride = nil
        resetCues()
    }

    private func returnToCurrent() {
        guard !saving, let game else { return }
        showLatest(game)
    }

    private func showLatest(_ game: ManagerMatchGame) {
        liveCutEvent = nil
        terminalStill = game.complete
        pause(); replaying = false; segmentHalf = nil; scoreboardOverride = nil
        displayedEvent = game.events.last?.number
        let last = game.events.last
        let alertEnd = last.flatMap { ManagerSpectatorPlayback.scoreboardAlert(in: game, event: $0)?.end } ?? 0
        elapsed = max(ManagerSpectatorPlayback.totalDuration(of: last), ManagerSpectatorPlayback.pitchSequenceOffset(of: last) + alertEnd)
        resetCues()
    }

    private func skipScene() {
        guard !tacticsOpen, pendingTactics == nil, pendingBatter == nil, selectedEvent != nil, !sceneFinished else { return }
        GameSound.shared.stop()
        terminalVoiceUntil = 0
        scoreboardOverride = nil
        elapsed = max(sequenceDuration + 0.8, pitchOffset + (scoreboardAlert?.end ?? 0))
    }

    private func advanceToNextHalf(expectedHalf: Int, latestOnly: Bool) {
        guard !saving, !pitchingOpen, !informationOpen, pending == nil, pendingChange == nil, pendingTactics == nil, pendingBatter == nil, !tacticsOpen, let game else { return }
        pause()
        if latestOnly || replaying { returnToCurrent(); return }
        // An action already queued by the old button cannot advance the next attack as well.
        if game.complete || expectedHalf != game.half { returnToCurrent(); return }
        let command = pendingHalf ?? ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count)
        pendingHalf = command; saving = true
        #if DEBUG
        let profileStarted = playbackProbe.beginCommand()
        defer { playbackProbe.endCommand("half", started: profileStarted) }
        #endif
        defer { saving = false }
        do {
            let saved = try commandStore.advanceMatch(command, for: career)
            world = saved; pendingHalf = nil; failure = nil; changeFailure = nil
            if let completedHalf = saved.play?.match(fixtureID: fixtureID)?.game { showLatest(completedHalf) }
            onChange(saved)
        } catch {
            failure = "공격 넘기기 저장 실패\n같은 요청을 유지했습니다. 넘기기 재시도 또는 최신 저장 불러오기를 선택해 주세요.\n" + error.localizedDescription
        }
    }

    private func resetCues() {
        emittedCueIDs.removeAll()
        terminalVoiceUntil = 0
        GameSound.shared.stop()
        #if DEBUG
        cueLog.removeAll()
        #endif
    }

    private func emitCues(previous: Double, current: Double) {
        guard let game, let event = selectedEvent else { return }
        let matches = projectionRevision == world.revision && projectionWorldID == world.id && cachedProjection?.eventNumber == displayedEvent
        let preparedCues = matches ? cachedProjection?.cues ?? [] : ManagerSpectatorPlayback.cues(in: game, event: event)
        let cues = ManagerSpectatorPlayback.cuesCrossed(preparedCues,
            previous: previous, current: current, excluding: emittedCueIDs)
        // Play faint details at normal speed only. A caught fly still has one audible glove at higher rates.
        let beats = matches ? cachedProjection?.parkBeats ?? [] :
            ManagerSpectatorPlayback.parkBeats(event, close: shownGame.map { abs($0.homeScore - $0.awayScore) <= 1 } ?? false)
        let normal = ManagerSpectatorPlayback.playbackRate(for: event, selectedSpeed: speed) == 1
        let crossed = beats.enumerated().filter { $0.element.crossed(from: previous, to: current) }
        for (index, beat) in crossed where beat.sound != .applause {
            let id = "\(event.number):park:\(index)"
            if (normal || beat.sound == .catchBall), emittedCueIDs.insert(id).inserted {
                GameSound.shared.play(beat.sound)
            }
        }
        for cue in cues {
            emittedCueIDs.insert(cue.id)
            let kind: String
            switch cue.kind {
            case .catchBall: kind = "catch"; GameSound.shared.play(.catchBall)
            case .contact: kind = "contact"; GameSound.shared.play(.contact)
            case .crowd: kind = "crowd"; GameSound.shared.play(.crowd)
            case .call(let call):
                kind = call.rawValue; GameSound.shared.announce(call)
                if call == .out || call == .strikeout || call == .walk {
                    // The existing longest call is 0.92s, queued 0.14s after its request.
                    // This wall-clock hold also applies at 4x before automatic PA teardown.
                    terminalVoiceUntil = ProcessInfo.processInfo.systemUptime + 1.1
                }
            }
            #if DEBUG
            if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
               ProcessInfo.processInfo.arguments.contains("-app-entry-verification") {
                cueLog.append(["id": cue.id, "event": String(event.number), "kind": kind,
                    "at": String(cue.at), "elapsed": String(current)])
                if cueLog.count > 96 { cueLog.removeFirst(cueLog.count - 96) }
            }
            #endif
        }
        if normal, crossed.contains(where: { $0.element.sound == .applause }),
           emittedCueIDs.insert("\(event.number):park:applause").inserted {
            GameSound.shared.play(.applause)
        }
    }

    private func runClock(id: UUID) async {
        guard id == clockID, playing else { return }
        if selectedEvent != nil, elapsed == 0 {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
        var previousTick = ProcessInfo.processInfo.systemUptime
        while !Task.isCancelled, id == clockID, playing, !pitchingOpen, !tacticsOpen, !informationOpen, scenePhase == .active {
            guard let game else { pause(); return }
            if let event = selectedEvent, elapsed < pitchOffset, preparedPitchEvent != event.number {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                previousTick = ProcessInfo.processInfo.systemUptime
                continue
            }
            if selectedEvent == nil || elapsed >= playbackEnd {
                if ProcessInfo.processInfo.systemUptime < terminalVoiceUntil {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    continue
                }
                if let pending = liveCutEvent {
                    liveCutEvent = nil
                    if let event = selectedEvent, pending == event.number,
                       BroadcastClip.allowsSlow(enabled: automaticSlow, reduced: reduceMotion, speed: speed,
                                                live: !replaying && event.number == game.events.count - 1) {
                        let final = BroadcastClip.Score(away: game.awayScore, home: game.homeScore)
                        let before = final.adding(-event.scored.count, half: event.half)
                        if let clip = BroadcastClip.manager(event, in: game, own: world.controlledClubID, before: before),
                           !clip.contacts.isEmpty {
                            instant = clip
                            while instant != nil, playing, id == clockID {
                                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                            }
                            previousTick = ProcessInfo.processInfo.systemUptime
                            continue
                        }
                    }
                }
                if replaying || game.complete || game.half != segmentHalf {
                    pause(); return
                }
                await Task.yield()
                guard !Task.isCancelled, id == clockID, playing, scenePhase == .active else { return }
                guard selectedEvent == nil || elapsed >= playbackEnd else { continue }
                advancePlateAppearance()
                if !playing { return }
                // The existing field renderer prepares assets asynchronously. This local pre-roll
                // leaves the first native frame visible without advancing any official state.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                previousTick = ProcessInfo.processInfo.systemUptime
            }
            // Follow the saved timetable at a finer display cadence; judging/saving stays per PA.
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            guard !Task.isCancelled, id == clockID, playing, scenePhase == .active else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let previousElapsed = elapsed
            let rate = elapsed < pitchOffset ? Double(speed) : ManagerSpectatorPlayback.playbackRate(for: selectedEvent, selectedSpeed: speed)
            let step = ManagerSpectatorPlayback.displayStep(from: previousTick, to: now, rate: rate)
            let needsField = selectedEvent?.presentation?.play != nil && preparedFieldEvent != selectedEvent?.number
            elapsed = ManagerSpectatorPlayback.advanceToContact(elapsed: elapsed, step: step,
                pitchOffset: pitchOffset, waitingForField: needsField)
            emitCues(previous: previousElapsed, current: elapsed)
            previousTick = now
        }
    }

    private func advancePlateAppearance() {
        guard !saving, !replaying, pendingHalf == nil, pendingChange == nil, pendingTactics == nil, pendingBatter == nil, !tacticsOpen, let game, !game.complete else { pause(); return }
        let command = pending ?? ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count)
        pending = command; saving = true
        #if DEBUG
        let profileStarted = playbackProbe.beginCommand()
        let tracePhases = ProcessInfo.processInfo.arguments.contains("-manager-hitch-phase-profile")
        if tracePhases { ManagerSpectatorPhaseTrace.begin() }
        defer {
            playbackProbe.endCommand("plateAppearance", started: profileStarted)
            if tracePhases {
                let spans = ManagerSpectatorPhaseTrace.end()
                if let data = try? JSONEncoder().encode(spans) { lastPAStageProfile = String(decoding: data, as: UTF8.self) }
            }
        }
        #endif
        defer { saving = false }
        do {
            let store = commandStore
            #if DEBUG
            let previousValidations = store.fullReadValidationCount
            defer { storageReadValidations += store.fullReadValidationCount - previousValidations }
            #endif
            let saved = try store.advancePlateAppearance(command, for: career)
            world = saved; pending = nil; failure = nil; changeFailure = nil; terminalStill = false
            displayedEvent = saved.play?.match(fixtureID: fixtureID)?.game.events.last?.number
            liveCutEvent = displayedEvent
            elapsed = 0; replaying = false; resetCues(); onChange(saved)
        } catch {
            pause(); failure = "타석 진행 저장 실패\n같은 타석 요청을 유지했습니다. 다시 시도하거나 최신 저장을 불러와 주세요.\n" + error.localizedDescription
        }
    }

    private func reload() {
        pause()
        defer { prepareProjection() }
        do {
            guard let saved = try commandStore.load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; pending = nil; pendingHalf = nil; pendingChange = nil; pendingTactics = nil; tacticsFailure = nil; pendingBatter = nil; selectedBatterID = nil; batterChangeFailure = nil; selectedPitcherID = nil; scoreboardOverride = nil
            pitchingOpen = false; fieldSubstitutionNotice = nil; fieldSubstitutionTarget = nil; fieldSubstitutionMode = nil
            failure = nil; changeFailure = nil; replaying = false; segmentHalf = nil
            if let savedGame = saved.play?.match(fixtureID: fixtureID)?.game,
               let event = savedGame.events.last, event.presentation != nil {
                displayedEvent = event.number
                terminalStill = savedGame.complete
                elapsed = ManagerSpectatorPlayback.initialElapsed(in: savedGame)
            } else { displayedEvent = nil; elapsed = 0 }
            resetCues()
            onChange(saved)
        } catch { failure = "경기 조회 실패\n" + error.localizedDescription }
    }

    private func spectatorMetadata(_ game: ManagerMatchGame, shown: ManagerMatchGame) -> String {
        var values: [String: String] = [
            "displayedEvent": displayedEvent.map(String.init) ?? "-1", "elapsed": String(elapsed),
            "finished": String(sceneFinished), "playing": String(playing), "replaying": String(replaying), "speed": String(speed),
            "displayedHalf": String(shown.half), "displayedHomeScore": String(shown.homeScore), "displayedAwayScore": String(shown.awayScore),
            "displayedOuts": String(shown.outs), "displayedBases": shown.bases.map { $0?.uuidString ?? "" }.joined(separator: ","),
            "officialEvents": String(game.events.count), "revision": String(world.revision), "rngState": String(game.rngState),
            "complete": String(game.complete), "pendingCommandID": pending?.id.uuidString ?? "",
            "displayedComplete": String(shown.complete),
            "scoreboardExpanded": String(scoreboardExpanded), "scoreboardAutomatic": String(scoreboardAutomatic),
            "scoreboardManual": String(scoreboardOverride == true),
            "scoreboardAlertStart": scoreboardAlert.map { String(pitchOffset + $0.start) } ?? "",
            "scoreboardAlertEnd": scoreboardAlert.map { String(pitchOffset + $0.end) } ?? "",
            "scoreboardAlertLastArrival": scoreboardAlert.map { String(pitchOffset + $0.lastHomeAt) } ?? "",
            "sceneKind": selectedEvent.map { $0.presentation?.play != nil ? "field" : $0.presentation == nil ? "record" : $0.outcome == .homeRun ? "homeRun" : "pitch" } ?? "idle",
            "effectiveSpeed": String(elapsed < pitchOffset ? Double(speed) : ManagerSpectatorPlayback.playbackRate(for: selectedEvent, selectedSpeed: speed)),
            "sceneAvailable": String(selectedEvent?.presentation != nil),
            "savedSceneCount": String(game.events.filter { $0.presentation != nil }.count)
        ]
        #if DEBUG
        values["playbackTapCount"] = String(playbackTapCount)
        values["systemReduceMotion"] = String(reduceMotion)
        values["foulReduced"] = String(InplayFoulTrace.reducedMotion(system: reduceMotion))
        values["storageReadValidations"] = String(storageReadValidations)
        if !lastPAStageProfile.isEmpty { values["lastPAStageProfile"] = lastPAStageProfile }
        #endif
        values["pendingHalfCommandID"] = pendingHalf?.id.uuidString ?? ""
        values["pitchSequenceOffset"] = String(pitchOffset)
        values["pitchPreparedEvent"] = preparedPitchEvent.map(String.init) ?? ""
        values["sceneElapsed"] = String(sceneElapsed)
        values["totalDuration"] = String(sequenceDuration)
        values["pitchNumber"] = pitchFrame.map { String($0.number) } ?? ""
        values["pitchIndex"] = pitchFrame.map { String($0.index) } ?? ""
        values["pitchPhase"] = pitchFrame?.phase.rawValue ?? ""
        values["pitchBalls"] = pitchFrame.map { String($0.balls) } ?? ""
        values["pitchStrikes"] = pitchFrame.map { String($0.strikes) } ?? ""
        values["pitchCaption"] = pitchFrame?.caption ?? ""
        values["pitchCount"] = selectedEvent.map { String($0.pitches.count) } ?? "0"
        values["orderedPitches"] = selectedEvent?.pitches.map(\.rawValue).joined(separator: ",") ?? ""
        values["musicScope"] = "match-silence"
        #if DEBUG
        values["musicTrack"] = GameMusic.shared.verificationTrack
        values["playbackProfile"] = playbackProbe.snapshot
        values["audioOutputProfile"] = audioOutputProfile
        if let data = try? JSONSerialization.data(withJSONObject: cueLog, options: [.sortedKeys]) {
            values["cueLog"] = String(data: data, encoding: .utf8) ?? "[]"
        }
        #endif
        values["actualBattingTactic"] = selectedEvent?.tactics?.batting.rawValue ?? ""
        values["actualPitchingTactic"] = selectedEvent?.tactics?.pitching.rawValue ?? ""
        values["actualDefensiveAlignment"] = selectedEvent?.tactics?.defense?.rawValue ?? ""
        values["actualAttackOrder"] = selectedEvent?.tactics?.attack?.rawValue ?? ""
        values["homeRunPhase"] = ""
        values["homeRunEventVisible"] = "false"
        values["homeRunFlightAt"] = ""
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification"),
           let event = selectedEvent,
           let stage = ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: sceneElapsed),
           let scene = event.presentation {
            let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event)
            switch stage {
            case .flight: values["homeRunPhase"] = "flight"
            case .fence: values["homeRunPhase"] = "fence"
            case .rounding: values["homeRunPhase"] = "rounding"
            case .confirmed: values["homeRunPhase"] = "confirmed"
            }
            values["homeRunEventVisible"] = String(stage != .flight)
            values["homeRunFlightAt"] = String(pitchOffset + visual.flight / visual.duration * scene.stopAt)
        }
        #endif
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func metadata(_ game: ManagerMatchGame) -> String {
        let controlled = game.home.teamID == world.controlledClubID ? game.home : game.away
        var values: [String: String] = ["worldID": world.id.uuidString, "fixtureID": game.fixture.id.uuidString, "gameDate": world.gameDate,
            "revision": String(world.revision), "half": String(game.half), "outs": String(game.outs),
            "homeScore": String(game.homeScore), "awayScore": String(game.awayScore), "events": String(game.events.count),
            "rngState": String(game.rngState), "complete": String(game.complete),
            "completedRevision": world.play?.match(fixtureID: fixtureID)?.completedRevision.map(String.init) ?? "",
            "resultCount": String(world.play?.completedFixtureIDs().count ?? 0), "matchCount": String(world.play?.matches.count ?? 0),
            "receiptCount": String(world.play?.receipts.count ?? 0), "lastCommandID": world.play?.receipts.last?.id.uuidString ?? "",
            "controlledStarterID": controlled.starterID.uuidString,
            "controlledPitcherID": game.currentPitcherID(for: controlled).uuidString,
            "controlledPitcherPitches": String(game.pitchingStats(for: game.currentPitcherID(for: controlled)).pitches),
            "homePitcherID": game.currentPitcherID(for: game.home).uuidString,
            "awayPitcherID": game.currentPitcherID(for: game.away).uuidString,
            "pitchingPolicy": game.rules.pitchingVersion.map(String.init) ?? "",
            "pitchingChangeCount": String(game.pitching?.changes.count ?? 0),
            "manualChangeCount": String(game.pitching?.changes.filter { $0.source == .manual }.count ?? 0),
            "aiChangeCount": String(game.pitching?.changes.filter { $0.source == .ai }.count ?? 0),
            "canChangePitcher": String(game.canChangePitcher(teamID: world.controlledClubID)),
            "controlledRotation": controlled.lineup.rotation.map(\.uuidString).joined(separator: ",")]
        values["controlledTeamID"] = world.controlledClubID
        values["battingChangePolicy"] = game.rules.battingChangeVersion.map(String.init) ?? ""
        values["battingChangeCount"] = String(game.battingChanges?.changes.count ?? 0)
        values["lastBattingChangeCommandID"] = game.battingChanges?.changes.last?.commandID.uuidString ?? ""
        values["lastBattingChangeIncoming"] = game.battingChanges?.changes.last?.incomingID.uuidString ?? ""
        values["lastBattingChangeOutgoing"] = game.battingChanges?.changes.last?.outgoingID.uuidString ?? ""
        values["lastEventBatterID"] = game.events.last?.batterID.uuidString ?? ""
        if game.supportsFieldSubstitutions {
            let change = game.battingChanges?.changes.last
            values["fieldChangeTarget"] = change?.target?.id ?? ""
            values["fieldChangeSlot"] = change.flatMap { $0.target == nil ? nil : String($0.orderIndex + 1) } ?? ""
            values["fieldChangeOriginPitcher"] = change?.responsiblePitcherID?.uuidString ?? ""
            values["fieldChangeLastBasesBefore"] = game.events.last?.basesBefore.map { $0?.uuidString ?? "" }.joined(separator: ",") ?? ""
            values["fieldChangeActualDefender"] = change.flatMap { record in
                guard case .defense(let position)? = record.target, let event = game.events.last,
                      record.eventCount <= event.number else { return nil }
                return game.effectiveTeam(teamID: record.teamID, atEventCount: event.number)?.lineup.defense[position.rawValue]?.uuidString
            } ?? ""
        }
        values["tacticsPolicy"] = game.rules.tacticsVersion.map(String.init) ?? ""
        values["tacticsChangeCount"] = String(game.tactics?.changes.count ?? 0)
        values["lastTacticsCommandID"] = game.tactics?.changes.last?.commandID.uuidString ?? ""
        values["nextBattingTactic"] = game.currentTactics(for: world.controlledClubID).batting.rawValue
        values["nextPitchingTactic"] = game.currentTactics(for: world.controlledClubID).pitching.rawValue
        values["lastActualBattingTactic"] = game.events.last?.tactics?.batting.rawValue ?? ""
        values["lastActualPitchingTactic"] = game.events.last?.tactics?.pitching.rawValue ?? ""
        values["nextDefensiveAlignment"] = game.currentTactics(for: world.controlledClubID).alignment.rawValue
        values["recommendedAttack"] = game.currentTactics(for: world.controlledClubID).recommendation.rawValue
        values["queuedAttack"] = game.queuedAttack?.rawValue ?? ""
        values["lastActualDefense"] = game.events.last?.tactics?.defense?.rawValue ?? ""
        values["lastActualAttack"] = game.events.last?.tactics?.attack?.rawValue ?? ""
        values["lastTacticsBattingTeamID"] = game.events.last?.tactics?.battingTeamID ?? ""
        values["lastTacticsPitchingTeamID"] = game.events.last?.tactics?.pitchingTeamID ?? ""
        values["worldVersion"] = String(world.version)
        values["battingSideCount"] = String(world.battingSides?.values.count ?? 0)
        values["battingSideAdoptedRevision"] = world.battingSides.map { String($0.adoptedRevision) } ?? ""
        values["homeSideCount"] = String(game.home.battingSides?.count ?? 0)
        values["awaySideCount"] = String(game.away.battingSides?.count ?? 0)
        if let change = game.pitching?.changes.last(where: { $0.source == .ai }) {
            values["lastAIIncomingPitcherID"] = change.incomingID.uuidString
            values["lastAIOutgoingPitcherID"] = change.outgoingID.uuidString
            values["lastAIReason"] = change.reason.rawValue
            values["lastAIHalf"] = String(change.half)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func pitchingMetadata(_ game: ManagerMatchGame) -> String {
        let own = controlledTeam(game)
        let current = game.currentPitcherID(for: own)
        var values: [String: String] = [
            "worldID": world.id.uuidString, "fixtureID": fixtureID.uuidString, "teamID": world.controlledClubID,
            "revision": String(world.revision), "gameDate": world.gameDate,
            "currentPitcherID": current.uuidString, "starterID": own.starterID.uuidString,
            "canChange": String(game.canChangePitcher(teamID: world.controlledClubID)),
            "available": game.availableRelievers(teamID: world.controlledClubID).map { $0.id.uuidString }.joined(separator: ","),
            "bullpen": own.players.filter { $0.role == .pitcher && !own.lineup.rotation.contains($0.id) }.map { $0.id.uuidString }.joined(separator: ","),
            "rotation": own.lineup.rotation.map { $0.uuidString }.joined(separator: ","),
            "changes": String(game.pitching?.changes.count ?? 0), "events": String(game.events.count),
            "rngState": String(game.rngState), "half": String(game.half),
            "homeScore": String(game.homeScore), "awayScore": String(game.awayScore),
            "receiptCount": String(world.play?.receipts.count ?? 0),
            "lastCommandID": world.play?.receipts.last?.id.uuidString ?? ""
        ]
        if let player = own.player(current) {
            values["pitches"] = String(game.pitchingStats(for: current).pitches)
            values["fatigue"] = String(player.fatigue)
            values["stamina"] = String(player.abilities.stamina)
            values["burden"] = String(burden(player, in: game))
        }
        if let pendingChange { values["pendingCommandID"] = pendingChange.id.uuidString }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    private func run(_ game: ManagerMatchGame, half: Int) -> String { game.inningRuns[half].map(String.init) ?? "—" }
    private func heading(_ title: String) -> some View { Text(title).managementFont(.sectionTitle).foregroundStyle(gold).accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true) }
    private func halfLabel(_ half: Int) -> String { "\(half / 2 + 1)회 " + (half.isMultiple(of: 2) ? "초" : "말") }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func recordPlayerTitle(_ name: String) -> String {
        guard typeSize.isAccessibilitySize, let space = name.firstIndex(of: " ") else { return name }
        return String(name[..<space]) + "\n" + String(name[name.index(after: space)...])
    }
    private func playerName(_ id: UUID, game: ManagerMatchGame) -> String {
        (game.home.player(id) ?? game.away.player(id)).map { "#\($0.number) \($0.name)" } ?? "선수 자료 미확인"
    }
    private func qaValue(_ value: @autoclosure () -> String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value() }
        #endif
        return ""
    }
}

/// Invert the display projection only inside the selected position's legal territory.
enum ManagerQuickSignProjection {
    static func closestPoint(to screen: CGPoint, size: CGSize, territory: ManagerFielderTerritory,
                             base: FieldPoint) -> FieldPoint? {
        guard size.width > 0, size.height > 0,
              let start = territory.clamped(base, from: base) else { return nil }
        let depths = territory.lateralOnly ? Int(start.y)...Int(start.y)
            : Int(territory.depth.lowerBound)...Int(territory.depth.upperBound)
        var best: FieldPoint?
        var bestError = CGFloat.infinity
        for value in depths {
            let y = Double(value)
            let center = InplayFieldProjection.point(FieldPoint(x: 0, y: y), size: size)
            let step = InplayFieldProjection.point(FieldPoint(x: 1, y: y), size: size).x - center.x
            guard step > 0, let candidate = territory.clamped(
                FieldPoint(x: (screen.x - center.x) / step, y: y), from: base) else { continue }
            let point = InplayFieldProjection.point(candidate, size: size)
            let dx = point.x - screen.x, dy = point.y - screen.y
            let error = dx * dx + dy * dy
            if error < bestError { bestError = error; best = candidate }
        }
        return best
    }
}

private struct ManagerQuickSignPlacement: View {
    let position: FieldPosition
    let base: FieldPoint
    let current: FieldPoint
    let territory: ManagerFielderTerritory
    let projection: CGRect
    let editable: Bool
    let move: (FieldPoint) -> Void
    @State private var dragStart: CGPoint?

    var body: some View {
        let origin = displayedPoint(base)
        let marker = displayedPoint(current)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let gold = ManagerInfoPalette.gold
                if editable {
                    var zone = Path()
                    zone.addLines(territory.outline(from: current).map(displayedPoint))
                    zone.closeSubpath()
                    context.fill(zone, with: .color(gold.opacity(0.2)))
                    context.stroke(zone, with: .color(gold), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                if origin != marker {
                    let source = Path(ellipseIn: CGRect(x: origin.x - 10, y: origin.y - 7, width: 20, height: 14))
                    context.stroke(source, with: .color(ManagerInfoPalette.ink), style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                    var route = Path()
                    route.move(to: origin)
                    route.addLine(to: marker)
                    context.stroke(route, with: .color(gold), style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                }
                if editable || origin != marker {
                    let destination = Path(ellipseIn: CGRect(x: marker.x - 12, y: marker.y - 8, width: 24, height: 16))
                    context.fill(destination, with: .color(gold.opacity(0.55)))
                    context.stroke(destination, with: .color(gold), lineWidth: 2)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            if editable {
                Color.clear.frame(width: 44, height: 44).contentShape(Circle())
                    .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("managerQuickSignFieldEditor"))
                        .onChanged { drag in
                            let start = dragStart ?? marker
                            if dragStart == nil { dragStart = start }
                            let target = CGPoint(x: start.x - projection.minX + drag.translation.width,
                                                 y: start.y - projection.minY + drag.translation.height)
                            if let point = ManagerQuickSignProjection.closestPoint(to: target, size: projection.size, territory: territory, base: base) {
                                move(point)
                            }
                        }.onEnded { _ in dragStart = nil })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(position.label + " 위치 마커")
                    .accessibilityValue("좌우 \(Int(current.x)), 깊이 \(Int(current.y))")
                    .accessibilityIdentifier("managerFieldDragMarker")
                    .position(marker)
            }
        }.coordinateSpace(name: "managerQuickSignFieldEditor")
    }

    private func displayedPoint(_ point: FieldPoint) -> CGPoint {
        let location = InplayFieldProjection.point(point, size: projection.size)
        return CGPoint(x: location.x + projection.minX, y: location.y + projection.minY)
    }
}

private struct ManagerSpectatorFooterHeight: PreferenceKey {
    static let defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

#if DEBUG
/// Main-thread display-link delivery, not rendered GPU FPS. Never writes a game save.
@MainActor private final class ManagerPlaybackProbe: NSObject, ObservableObject {
    private let enabled = Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa"
        && ProcessInfo.processInfo.arguments.contains("-app-entry-verification")
        && ProcessInfo.processInfo.arguments.contains("-manager-playback-profile")
    private var link: CADisplayLink?
    private var previous: Double?
    private var gaps: [Double] = []
    private var overlaps: [Double] = []
    private var footprint: UInt64 = 0
    private var lastCommandEnd = -Double.infinity
    private var commands: [[String: Any]] = []

    func start() {
        guard enabled, link == nil else { return }
        previous = nil
        let link = CADisplayLink(target: self, selector: #selector(delivered))
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    func stop() { link?.invalidate(); link = nil; previous = nil }
    @objc private func delivered(_ link: CADisplayLink) {
        let now = ProcessInfo.processInfo.systemUptime
        if let previous, gaps.count < 4096 {
            let gap = (now - previous) * 1000
            gaps.append(gap)
            if previous <= lastCommandEnd { overlaps.append(gap) }
        }
        previous = now
    }
    func beginCommand() -> Double? { enabled ? ProcessInfo.processInfo.systemUptime : nil }
    func endCommand(_ kind: String, started: Double?) {
        guard let started, commands.count < 16 else { return }
        lastCommandEnd = ProcessInfo.processInfo.systemUptime
        footprint = MatchRenderMetrics.footprint() ?? 0
        commands.append(["kind": kind, "seconds": lastCommandEnd - started])
    }
    var snapshot: String {
        guard enabled else { return "" }
        let sorted = gaps.sorted()
        func percentile(_ fraction: Double) -> Double {
            sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * fraction))]
        }
        let values: [String: Any] = ["enabled": true, "callbackCount": gaps.count,
            "medianGapMs": percentile(0.5), "p95GapMs": percentile(0.95),
            "maxGapMs": sorted.last ?? 0, "over50ms": gaps.filter { $0 > 50 }.count,
            "commandOverlapsMs": overlaps, "footprint": footprint,
            "commands": commands, "measurement": "main-thread display-link delivery; not GPU FPS"]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
#endif
