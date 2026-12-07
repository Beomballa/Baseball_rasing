import SwiftUI

/// Saved plate appearances drive the existing field renderer; viewing never runs a new judgement.
@MainActor struct ManagerGameView: View {
    let career: ManagerCareer
    let profileURL: URL
    let fixtureID: UUID
    let write: ManagerWorldStore.Write
    let onChange: (ManagerWorld) -> Void
    let onClose: () -> Void
    @State private var world: ManagerWorld
    @State private var pending: ManagerAdvanceMatchCommand?
    @State private var pendingChange: ManagerChangePitcherCommand?
    @State private var selectedPitcherID: UUID?
    @State private var pitchingOpen = false
    @State private var changeFailure: String?
    @State private var failure: String?
    @State private var saving = false
    @State private var informationOpen = false
    @State private var displayedEvent: Int?
    @State private var elapsed = 0.0
    @State private var playing = false
    @State private var replaying = false
    @State private var speed = 1
    @State private var segmentHalf: Int?
    @State private var clockID = UUID()
    @State private var initialized = false
    @State private var sceneFooterHeight: CGFloat = 44
    @State private var scoreboardOverride: Bool?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var scoreCellWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .caption2) private var scoreRowHeight: CGFloat = 22
    @ScaledMetric(relativeTo: .caption2) private var scoreNameWidth: CGFloat = 94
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
         onChange: @escaping (ManagerWorld) -> Void, onClose: @escaping () -> Void) {
        self.career = career; self.profileURL = profileURL; self.fixtureID = fixtureID
        self.write = write; self.onChange = onChange; self.onClose = onClose
        _world = State(initialValue: initialWorld)
    }

    private var selectedEvent: ManagerMatchEvent? {
        guard let game, let displayedEvent, game.events.indices.contains(displayedEvent) else { return nil }
        return game.events[displayedEvent]
    }
    private var sceneDuration: Double { ManagerSpectatorPlayback.duration(of: selectedEvent) }
    private var scoreboardAlert: ManagerSpectatorPlayback.ScoreboardAlertWindow? {
        guard let game, let selectedEvent else { return nil }
        return ManagerSpectatorPlayback.scoreboardAlert(in: game, event: selectedEvent)
    }
    private var scoreboardAutomatic: Bool { scoreboardAlert?.contains(elapsed: elapsed) ?? false }
    private var scoreboardExpanded: Bool { scoreboardOverride ?? scoreboardAutomatic }
    private var playbackEnd: Double { max(sceneDuration + 0.6, scoreboardAlert?.end ?? 0) }

    private var sceneFinished: Bool { selectedEvent == nil || elapsed >= sceneDuration }
    private var shownGame: ManagerMatchGame? {
        game.map { ManagerSpectatorPlayback.displayedGame($0, eventNumber: displayedEvent, finished: sceneFinished, elapsed: elapsed) }
    }
    private var atCurrentPosition: Bool {
        guard let game else { return false }
        return !replaying && sceneFinished && (displayedEvent == nil || displayedEvent == game.events.last?.number)
    }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header(width: viewport.size.width)
                if let game, let shownGame {
                    countBar(shownGame)
                    GeometryReader { area in
                        let layout = InplayStadiumArt.layout(for: StadiumIdentity(homeTeamID: game.home.teamID), requested: .portrait)
                        let fieldWidth = typeSize.isAccessibilitySize ? viewport.size.width
                            : min(viewport.size.width, max(160, area.size.height - sceneFooterHeight) * layout.aspectRatio)
                        ScrollView {
                            VStack(spacing: 0) {
                                if let failure { errorPanel(failure).padding(8) }
                                spectatorScene(game, shown: shownGame, width: fieldWidth)
                            }.frame(width: viewport.size.width)
                        }.frame(width: viewport.size.width).accessibilityIdentifier("managerGameScroll")
                    }
                    spectatorControls(game)
                } else {
                    ScrollView { errorPanel(failure ?? "이 경기의 저장된 진행을 확인할 수 없습니다.").padding(12) }
                }
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
        .background(ManagerInfoPalette.canvas.ignoresSafeArea())
        .sheet(isPresented: $pitchingOpen, onDismiss: {
            if pendingChange == nil { selectedPitcherID = nil }
        }) { pitchingEditor }
        .fullScreenCover(isPresented: $informationOpen) { informationView }
        .onAppear(perform: initializePlayback)
        .onPreferenceChange(ManagerSpectatorFooterHeight.self) { sceneFooterHeight = $0 }
        .onDisappear(perform: pause)
        .onChange(of: displayedEvent) { _, _ in scoreboardOverride = nil }
        .onChange(of: scenePhase) { _, phase in if phase != .active { pause() } }
        .task(id: clockID) { await runClock() }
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
        guard let selectedEvent, !sceneFinished else { return (0, 0) }
        return ManagerSpectatorPlayback.countBeforeFinalPitch(selectedEvent.pitches)
    }

    private var countContext: String {
        if shownGame?.complete == true { return "경기 종료" }
        return selectedEvent != nil && !sceneFinished ? "최종구 전" : "다음 타석"
    }

    private func countBar(_ shown: ManagerMatchGame) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(shown.complete ? "경기 종료" : halfLabel(shown.half)).foregroundStyle(gold)
                        Spacer(minLength: 0)
                        Text(countContext).font(.caption2).foregroundStyle(ManagerInfoPalette.muted)
                            .accessibilityIdentifier("managerSpectatorCountContext")
                    }
                    countLights(shown).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shown.complete ? "경기 종료" : halfLabel(shown.half)).foregroundStyle(gold)
                        Text(countContext).font(.caption2).foregroundStyle(ManagerInfoPalette.muted)
                            .accessibilityIdentifier("managerSpectatorCountContext")
                    }
                    Spacer(minLength: 0)
                    countLights(shown)
                }
            }
        }.font(.system(.subheadline, design: .monospaced).bold())
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerSpectatorCompactScore")
    }

    private func countLights(_ shown: ManagerMatchGame) -> some View {
        HStack(spacing: 12) {
            countLight("B", value: displayedPitchCount?.balls, lamps: 3, color: Color(hex: 0x8acda4), id: "managerSpectatorBalls")
            countLight("S", value: displayedPitchCount?.strikes, lamps: 2, color: gold, id: "managerSpectatorStrikes")
            countLight("O", value: shown.outs, lamps: max(2, shown.outs), color: Color(hex: 0xf0a099), id: "managerGameOuts")
        }
    }

    private func countLight(_ title: String, value: Int?, lamps: Int, color: Color, id: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(.caption2, design: .monospaced).bold())
            if let value {
                ForEach(0..<lamps, id: \.self) { index in
                    Circle().fill(index < value ? color : ManagerInfoPalette.panel)
                        .overlay(Circle().strokeBorder(index < value ? color : ManagerInfoPalette.rule, lineWidth: 1))
                        .frame(width: countDotSize, height: countDotSize)
                }
            } else { Text("—").font(.caption2) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityValue(value.map(String.init) ?? "—").accessibilityIdentifier(id)
    }

    private var stadiumRowHeight: CGFloat { min(scoreRowHeight, 36) }
    private var stadiumCellWidth: CGFloat { min(scoreCellWidth, 36) }

    /// Only the board overlay changes size; the stadium and saved player motion stay fixed.
    private func stadiumScoreboard(_ shown: ManagerMatchGame, fieldWidth: CGFloat) -> some View {
        let stadium = StadiumIdentity(homeTeamID: shown.home.teamID)
        let layout = InplayStadiumArt.layout(for: stadium, requested: .portrait)
        let size = CGSize(width: fieldWidth, height: fieldWidth / layout.aspectRatio)
        let original = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
            ?? CGRect(x: fieldWidth * 0.3, y: 12, width: fieldWidth * 0.4, height: 40)
        let width = min(320, max(1, fieldWidth - 16) * (typeSize.isAccessibilitySize ? 1 : 0.82))
        let nameWidth = min(110, min(scoreNameWidth, width * 0.38))
        let height = stadiumRowHeight * 3 + 8
        let centerX = min(fieldWidth - width / 2 - 4, max(width / 2 + 4, original.midX))
        let centerY = max(height / 2 + 6, original.midY)
        return ZStack(alignment: .topLeading) {
            // Keep the stadium artwork's sample text covered throughout the board transition.
            Rectangle().fill(ManagerInfoPalette.canvas)
                .frame(width: original.width, height: original.height)
                .position(x: original.midX, y: original.midY)
            if scoreboardExpanded {
                expandedScoreboard(shown, width: width, nameWidth: nameWidth, height: height)
                    .position(x: centerX, y: centerY)
                scoreboardToggle(expanded: true)
                    .position(x: min(fieldWidth - 22, centerX + width / 2 - 22),
                              y: max(22, centerY - height / 2 - 22))
            } else {
                compactScoreboard(shown, size: original.size)
                    .position(x: original.midX, y: original.midY)
                Button { scoreboardOverride = true } label: {
                    Color.clear.frame(width: max(44, original.width), height: max(44, original.height))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("전광판 확대")
                    .accessibilityValue("원정 " + clubName(shown.away.teamID) + " \(shown.awayScore), 홈 " + clubName(shown.home.teamID) + " \(shown.homeScore)")
                    .accessibilityIdentifier("managerSpectatorScoreboardToggle")
                    .position(x: original.midX, y: original.midY)
            }
        }.frame(width: size.width, height: size.height)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: scoreboardExpanded)
    }

    private func scoreboardToggle(expanded: Bool) -> some View {
        Button { scoreboardOverride = !scoreboardExpanded } label: {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .bold)).foregroundStyle(gold)
                .frame(width: 44, height: 44).background(ManagerInfoPalette.canvas)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(expanded ? "전광판 축소" : "전광판 확대")
            .accessibilityIdentifier("managerSpectatorScoreboardToggle")
    }

    private func compactScoreboard(_ shown: ManagerMatchGame, size: CGSize) -> some View {
        VStack(spacing: 0) {
            compactScoreRow(teamID: shown.away.teamID, score: shown.awayScore, rowHeight: max(1, (size.height - 4) / 2))
            compactScoreRow(teamID: shown.home.teamID, score: shown.homeScore, rowHeight: max(1, (size.height - 4) / 2))
        }.font(.system(size: 10, weight: .semibold, design: .monospaced)).monospacedDigit()
            .padding(.horizontal, 4).padding(.vertical, 2)
            .frame(width: size.width, height: size.height)
            .foregroundStyle(ink).background(ManagerInfoPalette.canvas)
            .overlay(Rectangle().strokeBorder(gold, lineWidth: 1))
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("managerSpectatorStadiumScoreboard")
    }

    private func compactScoreRow(teamID: String, score: Int, rowHeight: CGFloat) -> some View {
        HStack(spacing: 3) {
            if let club = ClubIdentity.resolve(teamID: teamID) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                    .frame(width: min(12, rowHeight), height: min(12, rowHeight)).accessibilityHidden(true)
            }
            Text(clubName(teamID)).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 1)
            Text(String(score)).contentTransition(.numericText()).foregroundStyle(gold)
        }.font(.system(size: min(10, rowHeight * 0.8), weight: .semibold, design: .monospaced))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// All three rows share one horizontal scroll; club identities and R never move.
    private func expandedScoreboard(_ shown: ManagerMatchGame, width: CGFloat, nameWidth: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Text("구단 ↔").foregroundStyle(ManagerInfoPalette.muted).frame(height: stadiumRowHeight)
                scoreboardClub(shown.away.teamID, role: "원정", id: "away")
                scoreboardClub(shown.home.teamID, role: "홈", id: "home")
            }.frame(width: nameWidth, alignment: .leading)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(0..<shown.rules.maximumInnings, id: \.self) { inning in
                            VStack(spacing: 0) {
                                Text(String(inning + 1)).foregroundStyle(gold).frame(height: stadiumRowHeight)
                                Text(run(shown, half: inning * 2)).frame(height: stadiumRowHeight)
                                Text(run(shown, half: inning * 2 + 1)).frame(height: stadiumRowHeight)
                            }.frame(width: stadiumCellWidth).id(inning)
                                .background(inning == min(shown.rules.maximumInnings - 1, shown.half / 2)
                                            ? ManagerInfoPalette.rule.opacity(0.35) : .clear)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(inning + 1)회, 원정 \(run(shown, half: inning * 2)), 홈 \(run(shown, half: inning * 2 + 1))")
                                .accessibilityIdentifier("managerGameInning-\(inning + 1)")
                        }
                    }
                }.scrollIndicators(.visible).clipped().accessibilityIdentifier("managerGameInningsScroll")
                    .onAppear { reader.scrollTo(min(shown.rules.maximumInnings - 1, shown.half / 2), anchor: .center) }
                    .onChange(of: shown.half) { _, half in
                        reader.scrollTo(min(shown.rules.maximumInnings - 1, half / 2), anchor: .center)
                    }
            }
            VStack(spacing: 0) {
                Text("R").frame(height: stadiumRowHeight)
                Text(String(shown.awayScore)).contentTransition(.numericText()).fontWeight(.bold).frame(height: stadiumRowHeight)
                Text(String(shown.homeScore)).contentTransition(.numericText()).fontWeight(.bold).frame(height: stadiumRowHeight)
            }.foregroundStyle(gold).frame(width: stadiumCellWidth)
                .background(ManagerInfoPalette.canvas)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("원정 \(shown.awayScore), 홈 \(shown.homeScore)")
                .accessibilityIdentifier("managerGameScore")
        }.font(.system(.caption2, design: .monospaced)).monospacedDigit()
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(4).frame(width: width, height: height)
            .background(ManagerInfoPalette.canvas)
            .overlay(Rectangle().strokeBorder(gold, lineWidth: 1))
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerSpectatorStadiumScoreboard")

    }


    private func scoreboardClub(_ id: String, role: String, id suffix: String) -> some View {
        HStack(spacing: 3) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                    .frame(width: min(20, stadiumRowHeight - 2), height: min(20, stadiumRowHeight - 2)).accessibilityHidden(true)
            }
            Text(clubName(id)).fixedSize(horizontal: false, vertical: true)
        }.frame(height: stadiumRowHeight).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore).accessibilityLabel(role + " " + clubName(id))
            .accessibilityIdentifier("managerStadiumClub-" + suffix)
    }

    private func spectatorScene(_ official: ManagerMatchGame, shown: ManagerMatchGame, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ManagerInplaySceneView(game: official, event: selectedEvent, elapsed: min(elapsed, sceneDuration),
                                   width: width, managedTeamID: career.teamID,
                                   stadiumOverlay: AnyView(stadiumScoreboard(shown, fieldWidth: width)))
                .overlay(alignment: .bottomTrailing) {
                    if selectedEvent != nil {
                        compactNavigation("스킵", action: skipScene).disabled(sceneFinished)
                            .accessibilityIdentifier("managerSpectatorSkip").padding(6)
                    }
                }
            sceneFooter(official, shown: shown)
        }.frame(maxWidth: .infinity).background(panel)
    }

    private func sceneFooter(_ official: ManagerMatchGame, shown: ManagerMatchGame) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let event = selectedEvent {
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
                if let event = selectedEvent, sceneFinished {
                    Text(event.outcome.label + (event.scored.isEmpty ? "" : " · \(event.scored.count)득점"))
                        .foregroundStyle(gold).accessibilityIdentifier("managerSpectatorOutcome")
                } else {
                    Text(replaying ? "이전 플레이" : playing ? "관전 중" : official.canChangePitcher(teamID: career.teamID) && sceneFinished
                         ? "우리 수비 시작 전 · 불펜 확인" : "일시정지")
                }
                Spacer(minLength: 0)
                Text(replaying ? "이전 플레이 조회" : "현재 플레이")
                    .accessibilityIdentifier("managerSpectatorState").accessibilityValue(qaValue(spectatorMetadata(official, shown: shown)))
            }.foregroundStyle(ManagerInfoPalette.muted)
            if selectedEvent?.presentation == nil, selectedEvent != nil {
                Text("이 타석의 장면은 미수집입니다. 경기 정보에서 실제 기록을 확인할 수 있습니다.")
                    .foregroundStyle(ManagerInfoPalette.muted)
            }
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geometry in
                Color.clear.preference(key: ManagerSpectatorFooterHeight.self, value: geometry.size.height)
            })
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
        dockButton(pendingChange == nil ? "투수·불펜" : "교체 재시도") {
            pause(); selectedPitcherID = pendingChange?.incomingPitcherID; pitchingOpen = true
        }.disabled(saving || pending != nil || !atCurrentPosition).accessibilityIdentifier("managerPitchingOpen")
    }

    private var informationButton: some View {
        dockButton("경기 정보") { pause(); informationOpen = true }
            .disabled(saving).accessibilityIdentifier("managerGameInformationOpen")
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
        VStack(spacing: 6) {
            if typeSize.isAccessibilitySize {
                HStack(spacing: 6) { pitchingButton(game); informationButton }
                speedControls
            } else {
                HStack(spacing: 6) { pitchingButton(game); informationButton; speedControls.frame(width: 136) }
            }
            HStack(spacing: 6) {
                dockButton("이전 플레이", action: previousPlay)
                    .disabled(saving || game.events.isEmpty || (replaying && displayedEvent == 0))
                    .accessibilityIdentifier("managerSpectatorPrevious")
                dockButton(saving ? "저장 중" : pending != nil ? "다시 시도" : playing ? "일시정지" : "재생", primary: true, action: togglePlayback)
                    .disabled(saving || pendingChange != nil || (game.complete && selectedEvent == nil))
                    .accessibilityLabel(playLabel(game)).accessibilityIdentifier("managerSpectatorPlayPause")
                dockButton("현재 복귀", action: returnToCurrent)
                    .disabled(saving || (atCurrentPosition && !playing)).accessibilityIdentifier("managerSpectatorCurrent")
            }
        }.padding(.horizontal, 8).padding(.vertical, 6).background(ManagerInfoPalette.canvas)
            .accessibilityElement(children: .contain).accessibilityIdentifier("managerSpectatorDock")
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
                            Text("B·S는 타석의 마지막 공 직전 카운트이며, O는 현재 표시 시점의 아웃입니다.")
                                .font(.caption).foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal: false, vertical: true)
                            Button("최신 저장 불러오기", action: reload)
                                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                                .accessibilityIdentifier("managerGameReload")
                            innings(shownGame)
                            pitchingSummary(shownGame)
                            runners(shownGame)
                            recentEvents(shownGame)
                            teamStats(shownGame.away, in: shownGame)
                            teamStats(shownGame.home, in: shownGame)
                        }
                    }.padding(12).frame(width: viewport.size.width, alignment: .leading)
                }.accessibilityIdentifier("managerGameInformationScroll")
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ink).tint(gold).preferredColorScheme(.dark)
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
        game.home.teamID == career.teamID ? game.home : game.away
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
                            Text(clubName(team.teamID) + (team.teamID == career.teamID ? " · 우리 구단" : " · 상대 구단"))
                                .managementFont(.label).fixedSize(horizontal: false, vertical: true)
                        }
                        Text((pitcher.id == team.starterID ? "선발 · " : "구원 · ") + playerName(pitcher.id, game: game))
                            .managementFont(.sectionTitle).foregroundStyle(gold)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(pitchingDetail(pitcher, in: game)).managementFont(.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                        .accessibilityIdentifier(team.teamID == career.teamID ? "managerPitchingCurrent" : "managerPitchingOpponent")
                        .accessibilityValue(qaValue(pitcher.id.uuidString))
                }
            }
            Text(pitchingAvailability(game)).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerPitchingAvailability")
            let changes = game.pitching?.changes ?? []
            if !changes.isEmpty {
                ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                    Text(halfLabel(change.half) + " 수비 전 · " + (change.source == .ai ? "상대 AI" : "감독 지시")
                        + "\n" + playerName(change.outgoingID, game: game) + " → " + playerName(change.incomingID, game: game))
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerPitchingChange-\(index)")
                }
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
        if game.canChangePitcher(teamID: career.teamID) { return "우리 수비 시작 전입니다. 미사용 불펜을 선택하고 확인하면 교체합니다." }
        if game.defendingTeam.teamID != career.teamID { return "우리 수비 반이닝 시작 전에 교체할 수 있습니다. 지금은 불펜을 조회할 수 있습니다." }
        if game.availableRelievers(teamID: career.teamID).isEmpty { return "미사용 불펜이 없습니다. 내려간 투수는 다시 등판할 수 없습니다." }
        if game.pitching?.changes.contains(where: { $0.half == game.half }) == true {
            return "이번 반이닝의 교체를 확정했습니다. 같은 반이닝에 다시 교체할 수 없습니다."
        }
        return "등판 투수는 최소 한 타석을 마쳐야 합니다. 다음 수비 반이닝 시작 전에 교체할 수 있습니다."
    }

    private var pitchingEditor: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 12) {
                    Text("불펜·투수 교체").managementFont(.screenTitle).foregroundStyle(ManagerInfoPalette.gold)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("managerPitchingState")
                        .accessibilityValue(qaValue(game.map(pitchingMetadata) ?? ""))
                    Spacer(minLength: 0)
                }.padding(16).frame(width: viewport.size.width, alignment: .leading).background(ManagerInfoPalette.panel)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let game {
                            let team = controlledTeam(game)
                            Text(clubName(team.teamID)).managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                            if let current = team.player(game.currentPitcherID(for: team)) {
                                Text("현재 등판 · " + playerName(current.id, game: game) + "\n" + pitchingDetail(current, in: game))
                                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                            }
                            Text(pitchingAvailability(game)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                            Text("확정 선발진 5명은 불펜에서 제외합니다. 내려간 투수는 재출전할 수 없으며, 투수 교체로 타순·DH·다음 선발 순번은 바뀌지 않습니다.")
                                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                            if let changeFailure {
                                Text(changeFailure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                                    .accessibilityIdentifier("managerPitchingError")
                                    .accessibilityValue(qaValue(pendingChange?.id.uuidString ?? ""))
                            }
                            ForEach(team.players.filter { $0.role == .pitcher && !team.lineup.rotation.contains($0.id) }) { player in
                                bullpenOption(player, team: team, game: game)
                            }
                        }
                    }.padding(16).frame(width: viewport.size.width, alignment: .leading)
                }.frame(width: viewport.size.width).accessibilityIdentifier("managerPitchingScroll")
                VStack(spacing: 8) {
                    Button(pendingChange == nil ? "선택한 투수로 교체 확정" : "같은 교체 저장 다시 시도", action: confirmPitcher)
                        .buttonStyle(ManagementButtonStyle()).disabled(!canConfirmPitcher)
                        .accessibilityIdentifier("managerPitchingConfirm")
                    Button(pendingChange == nil ? "교체하지 않고 돌아가기" : "경기 화면으로 돌아가기", action: cancelPitching)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(saving)
                        .accessibilityIdentifier("managerPitchingCancel")
                }.padding(12).frame(width: viewport.size.width).background(ManagerInfoPalette.panel)
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ManagerInfoPalette.ink)
            .tint(ManagerInfoPalette.gold).preferredColorScheme(.dark).interactiveDismissDisabled(saving)
    }

    private func bullpenOption(_ player: ManagerWorldPlayer, team: ManagerMatchTeam, game: ManagerMatchGame) -> some View {
        let available = game.availableRelievers(teamID: team.teamID).contains { $0.id == player.id }
        let current = game.currentPitcherID(for: team) == player.id
        let selected = selectedPitcherID == player.id
        return Button {
            selectedPitcherID = player.id
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ManagerInfoPlayerIdentity(player: player, gameDate: world.gameDate)
                Text(current ? "현재 등판 중" : available ? (selected ? "교체 후보로 선택됨" : "미사용 불펜") : "등판 완료 · 재출전 불가")
                    .managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                Text(pitchingDetail(player, in: game)).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                Text("구위 " + ManagerInfoDisplay.number(player.abilities.stuff) + " · 제구 " + ManagerInfoDisplay.number(player.abilities.control))
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(12)
                .background(ManagerInfoPalette.panel)
                .overlay(Rectangle().stroke(selected ? ManagerInfoPalette.gold : ManagerInfoPalette.rule, lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available || saving || pendingChange != nil)
            .accessibilityIdentifier("managerPitchingOption-" + player.id.uuidString)
            .accessibilityValue(qaValue(player.id.uuidString))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var canConfirmPitcher: Bool {
        guard !saving, atCurrentPosition, let game, let selectedPitcherID, game.canChangePitcher(teamID: career.teamID) else { return false }
        return game.availableRelievers(teamID: career.teamID).contains { $0.id == selectedPitcherID }
    }

    private func cancelPitching() {
        pitchingOpen = false
        if pendingChange == nil { selectedPitcherID = nil; changeFailure = nil }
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
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).changePitcher(command, for: career)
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
        team.lineup.battingOrder.map { id in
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
                    Text(recordPlayerTitle(row.title)).managementFont(.label).fixedSize(horizontal: false, vertical: true)
                        .frame(height: recordRowHeight).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
                        .accessibilityLabel(row.title + ", " + row.spoken)
                        .accessibilityIdentifier(row.identifier)
                }
            }.padding(.leading, 8).padding(.trailing, 8).frame(width: typeSize.isAccessibilitySize ? 150 : 126)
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
            .accessibilityIdentifier("managerGameError").accessibilityValue(qaValue(pending?.id.uuidString ?? ""))
    }

    private func initializePlayback() {
        guard !initialized else { return }
        initialized = true
        if let event = game?.events.last, event.presentation != nil {
            displayedEvent = event.number; elapsed = 0
        }
    }

    private func pause() {
        playing = false
        clockID = UUID()
    }

    private func playLabel(_ game: ManagerMatchGame) -> String {
        if saving { return "타석 저장 중" }
        if pending != nil { return "같은 타석 저장 다시 시도" }
        if playing { return "일시정지" }
        if replaying { return "이전 플레이 재생" }
        if !sceneFinished { return "장면 재생" }
        if game.complete { return "마지막 플레이 다시 보기" }
        return "반이닝 관전 · 재생"
    }

    private func togglePlayback() {
        guard !saving, !pitchingOpen, !informationOpen, pendingChange == nil, let game else { return }
        if playing { pause(); return }
        if game.complete && sceneFinished {
            guard let last = game.events.last else { return }
            displayedEvent = last.number; elapsed = 0; replaying = true
        }
        segmentHalf = replaying ? nil : sceneFinished ? game.half : selectedEvent?.half
        playing = true
        clockID = UUID()
    }

    private func previousPlay() {
        guard !saving, let game, !game.events.isEmpty else { return }
        pause()
        if replaying || !sceneFinished { displayedEvent = max(0, (displayedEvent ?? game.events.count) - 1) }
        else { displayedEvent = game.events.last?.number }
        replaying = true; elapsed = 0; segmentHalf = nil; scoreboardOverride = nil
    }

    private func returnToCurrent() {
        guard !saving, let game else { return }
        pause(); replaying = false; segmentHalf = nil; scoreboardOverride = nil
        displayedEvent = game.events.last?.number
        elapsed = max(ManagerSpectatorPlayback.duration(of: game.events.last), scoreboardAlert?.end ?? 0)
    }

    private func skipScene() {
        guard selectedEvent != nil, !sceneFinished else { return }
        scoreboardOverride = nil
        elapsed = max(sceneDuration + 0.8, scoreboardAlert?.end ?? 0)
    }

    private func runClock() async {
        guard playing else { return }
        if selectedEvent != nil, elapsed == 0 {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
        var previousTick = Date()
        while !Task.isCancelled, playing, !pitchingOpen, !informationOpen, scenePhase == .active {
            guard let game else { pause(); return }
            if selectedEvent == nil || elapsed >= playbackEnd {
                if replaying || game.complete || game.half != segmentHalf {
                    pause(); return
                }
                await Task.yield()
                guard !Task.isCancelled, playing, scenePhase == .active else { return }
                advancePlateAppearance()
                if !playing { return }
                // The existing field renderer prepares assets asynchronously. This local pre-roll
                // leaves the first native frame visible without advancing any official state.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                previousTick = Date()
            }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard !Task.isCancelled, playing, scenePhase == .active else { return }
            let now = Date()
            elapsed += min(0.2, now.timeIntervalSince(previousTick)) * ManagerSpectatorPlayback.playbackRate(for: selectedEvent, selectedSpeed: speed)
            previousTick = now
        }
    }

    private func advancePlateAppearance() {
        guard !saving, !replaying, pendingChange == nil, let game, !game.complete else { pause(); return }
        let command = pending ?? ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixtureID, expectedEventCount: game.events.count)
        pending = command; saving = true
        defer { saving = false }
        do {
            let saved = try ManagerWorldStore(profileURL: profileURL, write: write).advancePlateAppearance(command, for: career)
            world = saved; pending = nil; failure = nil; changeFailure = nil
            displayedEvent = saved.play?.match(fixtureID: fixtureID)?.game.events.last?.number
            elapsed = 0; replaying = false; onChange(saved)
        } catch {
            pause(); failure = "타석 진행 저장 실패\n같은 타석 요청을 유지했습니다. 다시 시도하거나 최신 저장을 불러와 주세요.\n" + error.localizedDescription
        }
    }

    private func reload() {
        pause()
        do {
            guard let saved = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else { throw ManagerWorldError.missingWorld }
            world = saved; pending = nil; pendingChange = nil; selectedPitcherID = nil; scoreboardOverride = nil
            pitchingOpen = false; failure = nil; changeFailure = nil; replaying = false; segmentHalf = nil
            if let event = saved.play?.match(fixtureID: fixtureID)?.game.events.last, event.presentation != nil {
                displayedEvent = event.number; elapsed = 0
            } else { displayedEvent = nil; elapsed = 0 }
            onChange(saved)
        } catch { failure = "경기 조회 실패\n" + error.localizedDescription }
    }

    private func spectatorMetadata(_ game: ManagerMatchGame, shown: ManagerMatchGame) -> String {
        let values: [String: String] = [
            "displayedEvent": displayedEvent.map(String.init) ?? "-1", "elapsed": String(elapsed),
            "finished": String(sceneFinished), "playing": String(playing), "replaying": String(replaying), "speed": String(speed),
            "displayedHalf": String(shown.half), "displayedHomeScore": String(shown.homeScore), "displayedAwayScore": String(shown.awayScore),
            "displayedOuts": String(shown.outs), "displayedBases": shown.bases.map { $0?.uuidString ?? "" }.joined(separator: ","),
            "officialEvents": String(game.events.count), "revision": String(world.revision), "rngState": String(game.rngState),
            "complete": String(game.complete), "pendingCommandID": pending?.id.uuidString ?? "",
            "displayedComplete": String(shown.complete),
            "scoreboardExpanded": String(scoreboardExpanded), "scoreboardAutomatic": String(scoreboardAutomatic),
            "scoreboardManual": String(scoreboardOverride == true),
            "scoreboardAlertStart": scoreboardAlert.map { String($0.start) } ?? "",
            "scoreboardAlertEnd": scoreboardAlert.map { String($0.end) } ?? "",
            "scoreboardAlertLastArrival": scoreboardAlert.map { String($0.lastHomeAt) } ?? "",
            "sceneKind": selectedEvent.map { $0.presentation?.play != nil ? "field" : $0.presentation == nil ? "record" : $0.outcome == .homeRun ? "homeRun" : "pitch" } ?? "idle",
            "effectiveSpeed": String(ManagerSpectatorPlayback.playbackRate(for: selectedEvent, selectedSpeed: speed)),
            "sceneAvailable": String(selectedEvent?.presentation != nil),
            "savedSceneCount": String(game.events.filter { $0.presentation != nil }.count)
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func metadata(_ game: ManagerMatchGame) -> String {
        let controlled = game.home.teamID == career.teamID ? game.home : game.away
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
            "canChangePitcher": String(game.canChangePitcher(teamID: career.teamID)),
            "controlledRotation": controlled.lineup.rotation.map(\.uuidString).joined(separator: ",")]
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
            "worldID": world.id.uuidString, "fixtureID": fixtureID.uuidString, "teamID": career.teamID,
            "revision": String(world.revision), "gameDate": world.gameDate,
            "currentPitcherID": current.uuidString, "starterID": own.starterID.uuidString,
            "canChange": String(game.canChangePitcher(teamID: career.teamID)),
            "available": game.availableRelievers(teamID: career.teamID).map { $0.id.uuidString }.joined(separator: ","),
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
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
}

private struct ManagerSpectatorFooterHeight: PreferenceKey {
    static let defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
