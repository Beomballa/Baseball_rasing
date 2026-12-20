import SwiftUI

enum BroadcastSource {
    case player(CareerMatch, PlayerAppearance, Int, String?, String, StadiumIdentity, FieldPlaybackMode)
    case manager(ManagerMatchGame, String)

    var result: (score: BroadcastClip.Score, home: Bool) {
        switch self {
        case .player(let m, _, _, _, _, _, _):
            return (.init(away: m.awayScore, home: m.homeScore), m.isHome)
        case .manager(let g, let team):
            return (.init(away: g.awayScore, home: g.homeScore), g.home.teamID == team)
        }
    }

    var stadium: StadiumIdentity {
        switch self {
        case .player(_, _, _, _, _, let stadium, _): return stadium
        case .manager(let game, _): return StadiumIdentity(homeTeamID: game.home.teamID)
        }
    }

    func teamID(home: Bool) -> String? {
        switch self {
        case .manager(let game, _): return home ? game.home.teamID : game.away.teamID
        case .player(let match, _, _, _, _, _, _):
            return home ? match.playerRecords?.home.teamID : match.playerRecords?.away.teamID
        }
    }

    func identity(for clip: BroadcastClip) -> InplayIdentity? {
        switch self {
        case .manager(let game, _):
            guard let index = clip.eventIndex else { return nil }
            let event = game.events[index]
            let id: UUID
            if let field = event.presentation?.play, BallparkMotion.greatCatch(field), let fielder = event.fielderID {
                id = fielder
            } else { id = event.batterID }
            guard let player = game.away.player(id) ?? game.home.player(id) else { return nil }
            return .manager(player, away: player.teamID == game.away.teamID)
        case .player(_, let own, let number, _, _, _, _):
            let profile: FieldRunnerProfile?
            switch clip.row.play {
            case .homeRun(let hr): profile = hr.batter
            case .field(let play): profile = play.runners.first { $0.from == 0 }?.profile
            }
            guard let profile, let id = profile.id else { return nil }
            if profile.own { return InplayIdentity(id: id, appearance: own, number: number) }
            let away = clip.row.half.isMultiple(of: 2)
            guard let club = teamID(home: !away) else { return nil }
            return .career(id, teamID: club, away: away)
        }
    }

    var stills: Bool {
        if case .player(_, _, _, _, _, _, .stills) = self { return true }
        return false
    }
}

struct BroadcastSettings: View {
    @AppStorage("bm.instantReplay.v1") private var enabled = true
    var body: some View {
        Toggle("결정적 순간 자동 슬로", isOn: $enabled)
            .accessibilityIdentifier("instantReplayToggle")
    }
}

struct MatchHighlightsView: View {
    let source: BroadcastSource
    let clips: [BroadcastClip]
    var schools: [School] = []
    @State private var playingAll = false
    @State private var lastID: String?
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter = MatchHighlights.Filter.all
    @State private var selectedRow: MatchHighlights.Row?
    @AccessibilityFocusState(for: .voiceOver) private var focusedRow: String?

    var body: some View {
        let visible = clips.filter { filter == .all || $0.row.play.filter == filter }
        let rows = visible.map(\.row)
        VStack(spacing: 0) {
            MatchHighlightsHeader(title: "하이라이트", titleIdentifier: "matchHighlightsTitle", closeLabel: "결과로",
                                  closeIdentifier: "closeMatchHighlights", close: close)
            filterBar
            HStack {
                Text("\(rows.count)개").accessibilityIdentifier("matchHighlightsCount")
                Spacer()
                Text("경기 순서 · 원정 : 홈")
            }
            .font(.caption).foregroundStyle(GameTheme.boardMuted)
            .padding(.horizontal, ManagementTheme.Space.compact)
            .padding(.bottom, ManagementTheme.Space.inline)
            Divider().overlay(GameTheme.boardLine)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    summary(visible)
                    if rows.isEmpty {
                        Text(filter == .all ? "이 경기에는 저장된 다시보기 장면이 없습니다." : "이 유형으로 저장된 장면이 없습니다.")
                            .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(ManagementTheme.Space.screen)
                            .accessibilityIdentifier("matchHighlightsEmpty")
                    } else {
                        let innings = Dictionary(grouping: visible, by: { $0.row.half }).sorted { $0.key < $1.key }
                        ForEach(innings, id: \.key) { inning in
                            if let first = inning.value.first {
                                Text(first.row.inningLabel)
                                    .font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(ManagementTheme.Space.inline)
                                    .background(GameTheme.board)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(inning.value) { clip in
                                rowButton(clip)
                            }
                        }
                    }
                }
            }
            .id(filter)
            .accessibilityIdentifier("matchHighlightsList")
            .background(GameTheme.boardPanel)
            if let first = visible.first {
                Button(filter == .all ? "전체 이어보기" : "선택 유형 이어보기") {
                    playingAll = true
                    selectedRow = first.row
                }.buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityIdentifier("highlightPlayAll")
                    .padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(GameTheme.boardInk)
        .background(GameTheme.board.ignoresSafeArea())
        .allowsHitTesting(selectedRow == nil)
        .accessibilityHidden(selectedRow != nil)
        .overlay {
            // Keep the filtered ScrollView mounted so closing a replay preserves its exact offset.
            if let row = selectedRow, let index = visible.firstIndex(where: { $0.id == row.id }) {
                BroadcastViewer(source: source, clip: visible[index], slow: false,
                                sequence: playingAll ? "\(index + 1) / \(rows.count)" : nil,
                                advance: playingAll ? { advance(visible, from: index) } : nil) {
                    finish(row)
                }
                .id(row.id)
            }
        }
    }

    private func advance(_ visible: [BroadcastClip], from index: Int) {
        if index + 1 < visible.count {
            selectedRow = visible[index + 1].row
        } else {
            finish(visible[index].row)
        }
    }

    private func finish(_ row: MatchHighlights.Row) {
        playingAll = false
        lastID = row.id
        selectedRow = nil
        focusedRow = row.id
    }

    @ViewBuilder private func club(home: Bool) -> some View {
        let id = source.teamID(home: home)
        let name = id.map { CareerTeamDirectory.name($0, schools: schools) } ?? (home ? "홈" : "원정")
        VStack(spacing: 4) {
            if id != nil {
                MatchTeamCrest(teamID: id, name: name, schools: schools)
                    .frame(width: 42, height: 42).accessibilityHidden(true)
            }
            Text(name).font(.caption.bold()).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }

    private func finalBoard(_ score: BroadcastClip.Score, home: Bool) -> some View {
        let scoreline = Text("\(score.away)  :  \(score.home)")
            .font(.title.bold().monospacedDigit()).foregroundStyle(GameTheme.gold)
            .accessibilityLabel("원정 \(score.away) : \(score.home) 홈")
            .accessibilityIdentifier("highlightFinalScore")
        return VStack(spacing: 6) {
            Text("경기 종료").font(.caption.bold()).tracking(3).foregroundStyle(GameTheme.boardMuted)
            if typeSize.isAccessibilitySize {
                HStack { club(home: false); club(home: true) }
                scoreline
            } else {
                HStack { club(home: false); scoreline.fixedSize(); club(home: true) }
            }
            Text("내 팀 · " + score.result(isHome: home))
                .font(.headline).foregroundStyle(GameTheme.gold)
        }
        .padding(12)
        .background {
            if let park = MatchStadiumBackdropArt.art(stadium: source.stadium, role: .batter) {
                GeometryReader { size in
                    Image(uiImage: park.image).resizable().interpolation(.none).scaledToFill()
                        .frame(width: size.size.width, height: size.size.height, alignment: .top)
                        .clipped().opacity(0.28).accessibilityHidden(true)
                }
            }
        }
    }

    private func summary(_ visible: [BroadcastClip]) -> some View {
        let result = source.result
        let credits = visible.filter { $0.contribution != nil }.prefix(3)
        return VStack(alignment: .leading, spacing: 10) {
            finalBoard(result.score, home: result.home)
            if !credits.isEmpty {
                Text("오늘의 활약").font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                ForEach(credits) { clip in
                    Button {
                        selectedRow = clip.row
                    } label: {
                        HStack(spacing: 10) {
                            if let identity = source.identity(for: clip) {
                                ManagementPortrait(appearance: identity.appearance, number: identity.number ?? 0, detail: .face)
                                    .frame(width: 58, height: 58).accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(clip.row.inningLabel).font(.caption.bold()).foregroundStyle(GameTheme.boardMuted)
                                Text(clip.contribution ?? "").font(.subheadline.bold()).multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "play.fill").foregroundStyle(GameTheme.gold)
                        }.frame(minHeight: 44).padding(6).background(GameTheme.boardPanel)
                        .overlay(Rectangle().strokeBorder(GameTheme.boardLine)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("highlightContribution-" + clip.id)
                }
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(GameTheme.board)
    }

    private var filterBar: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: ManagementTheme.Space.micro))
            : AnyLayout(HStackLayout(spacing: ManagementTheme.Space.micro))
        return layout {
            ForEach(MatchHighlights.Filter.allCases) { category in
                Button(category.title) { filter = category }
                    .buttonStyle(MatchPixelButtonStyle(primary: filter == category))
                    .accessibilityAddTraits(filter == category ? .isSelected : [])
                    .accessibilityIdentifier("matchHighlightsFilter-" + category.rawValue)
            }
        }.padding(ManagementTheme.Space.inline)
    }

    private func rowButton(_ clip: BroadcastClip) -> some View {
        let row = clip.row
        return Button {
            selectedRow = row
        } label: {
            VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) {
                HStack(alignment: .firstTextBaseline, spacing: ManagementTheme.Space.inline) {
                    Text(row.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let score = clip.after {
                        Text("\(score.away) : \(score.home)").monospacedDigit().foregroundStyle(GameTheme.gold)
                    }
                    Image(systemName: "play.fill").font(.caption).foregroundStyle(GameTheme.gold)
                }
                if !row.detail.isEmpty {
                    Text(row.detail).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                MatchHighlightTags(tags: row.tags)
            }
            .padding(.horizontal, ManagementTheme.Space.compact)
            .padding(.vertical, ManagementTheme.Space.inline)
            .frame(maxWidth: .infinity, minHeight: ManagementTheme.Control.hit, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(([row.inningLabel, row.title, row.detail] + row.tags).filter { !$0.isEmpty }.joined(separator: " · "))
        .accessibilityHint("저장된 장면을 재생합니다.")
        .overlay(Rectangle().strokeBorder(lastID == row.id ? GameTheme.gold : .clear).allowsHitTesting(false))
        .accessibilityIdentifier("matchHighlight-" + row.id)
        .accessibilityFocused($focusedRow, equals: row.id)
        .overlay(alignment: .bottom) {
            Divider().overlay(GameTheme.boardLine).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct MatchHighlightsHeader: View {
    let title: String
    let titleIdentifier: String
    let closeLabel: String
    let closeIdentifier: String
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: ManagementTheme.Space.micro))
            : AnyLayout(HStackLayout(spacing: ManagementTheme.Space.inline))
        layout {
            Text(title).managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleIdentifier)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button(closeLabel, action: close)
                .buttonStyle(MatchPixelButtonStyle())
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                .accessibilityIdentifier(closeIdentifier)
        }
        .padding(ManagementTheme.Space.inline)
        .overlay(alignment: .bottom) { Divider().overlay(GameTheme.boardLine) }
    }
}

private struct MatchHighlightTags: View {
    let tags: [String]

    var body: some View {
        if !tags.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ManagementTheme.Space.micro) { badges }
                VStack(alignment: .leading, spacing: ManagementTheme.Space.micro) { badges }
            }
        }
    }

    private var badges: some View {
        ForEach(tags, id: \.self) { tag in
            Text(tag).font(.caption2.bold()).foregroundStyle(GameTheme.boardMuted)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, ManagementTheme.Space.micro)
                .padding(.vertical, 2)
                .overlay(Rectangle().strokeBorder(GameTheme.boardLine))
        }
    }
}

struct BroadcastViewer: View {
    let source: BroadcastSource
    let clip: BroadcastClip
    let slow: Bool
    var sequence: String? = nil
    var advance: (() -> Void)? = nil
    let close: () -> Void

    @State private var ready = false
    @State private var finished = false
    @State private var time = 0.0
    @State private var caption = ""
    @State private var contactTime = 0.0
    @State private var hasClosed = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            MatchHighlightsHeader(title: slow ? "다시보기 · 0.5배" : "장면 다시보기",
                                  titleIdentifier: slow ? "instantReplay" : "matchHighlightReplay",
                                  closeLabel: slow ? "건너뛰기" : "목록으로",
                                  closeIdentifier: slow ? "skipInstantReplay" : "closeMatchHighlightReplay") { leave(close) }
            ScrollView {
                VStack(spacing: 10) {
                    HStack {
                        Text(clip.row.inningLabel)
                        if let score = clip.score(at: time, slow: slow) {
                            Text("원정 \(score.away) : \(score.home) 홈").monospacedDigit()
                                .accessibilityIdentifier("highlightPlaybackScore")
                            .accessibilityValue(qaClipIdentifier)
                        }
                        if slow, let outs = clip.outs { Text("\(outs) 아웃") }
                    }.font(.subheadline.bold()).foregroundStyle(GameTheme.gold)
                    if slow {
                        Text(caption.isEmpty ? "결정적 순간" : caption).font(.headline)
                            .accessibilityIdentifier("instantReplayContact")
                    } else {
                        Text(clip.row.title).font(.headline)
                        if !clip.row.detail.isEmpty { Text(clip.row.detail).font(.subheadline) }
                        MatchHighlightTags(tags: clip.row.tags)
                        Text(finished ? "재생 완료" : "재생 중")
                            .font(.caption.bold()).foregroundStyle(finished ? GameTheme.growth : GameTheme.boardMuted)
                            .accessibilityIdentifier(finished ? "matchHighlightReplayFinished" : "matchHighlightReplayPlaying")
                    }
                    board
                    if slow {
                        contactRail
                        BroadcastSettings().padding(.horizontal, 8)
                    } else {
                        ProgressView(value: time, total: max(0.001, clip.duration)).tint(GameTheme.gold)
                    }
                    if !slow, finished, case .field(let play) = clip.row.play {
                        FieldReplayDetails(play: play, officialRecordLabel: clip.row.officialRecordLabel)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(10).frame(maxWidth: 500).frame(maxWidth: .infinity)
            }
            if let sequence, let advance {
                Button(sequence + " · 다음 장면") { leave(advance) }
                    .buttonStyle(MatchPixelButtonStyle()).accessibilityIdentifier("highlightAdvance").padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(GameTheme.boardInk).background(GameTheme.board.ignoresSafeArea())
        .task(id: ready) {
            if ready { await run() }
            else if slow {
                try? await Task.sleep(for: .seconds(6))
                if !ready { leave(close) }
            }
        }
    }

    private var qaClipIdentifier: String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa" { return clip.id }
        #endif
        return ""
    }

    private var contactRail: some View {
        let start = max(0, contactTime - 0.55)
        let length = max(0.001, min(clip.duration, contactTime + 0.35) - start)
        return Canvas { context, size in
            for index in 0...48 {
                let x = size.width * Double(index) / 48
                let height: CGFloat = index.isMultiple(of: 4) ? 14 : 7
                let tick = CGRect(x: x, y: (size.height - height) / 2, width: 1, height: height)
                context.fill(Path(tick), with: .color(x <= (time - start) / length * size.width ? GameTheme.gold : GameTheme.boardLine))
            }
            let x = size.width * (contactTime - start) / length
            let y = size.height / 2
            let marker = Path { path in
                path.move(to: CGPoint(x: x, y: y - 8))
                path.addLine(to: CGPoint(x: x + 6, y: y))
                path.addLine(to: CGPoint(x: x, y: y + 8))
                path.addLine(to: CGPoint(x: x - 6, y: y))
                path.closeSubpath()
            }
            context.fill(marker, with: .color(GameTheme.gold))
        }.frame(height: 26).padding(.horizontal, 8).accessibilityHidden(true)
    }

    private func leave(_ action: () -> Void) {
        guard !hasClosed, !Task.isCancelled else { return }
        hasClosed = true
        action()
    }

    private func run() async {
        do {
            if slow {
                GameSound.shared.play(.fabric)
                for contact in clip.contacts {
                    contactTime = contact.time
                    caption = contact.label
                    try await play(from: max(0, contact.time - 0.55), to: min(clip.duration, contact.time + 0.35), rate: 0.5)
                    try await Task.sleep(for: .milliseconds(220))
                }
                leave(close)
            } else {
                try await play(from: 0, to: clip.duration, rate: 1)
                finished = true
                if let advance {
                    try await Task.sleep(for: .milliseconds(900))
                    leave(advance)
                }
            }
        } catch { return }
    }

    private func play(from start: Double, to end: Double, rate: Double) async throws {
        var cursor = start
        time = start
        var previous = ProcessInfo.processInfo.systemUptime
        while cursor < end {
            try await Task.sleep(for: .milliseconds(33))
            let now = ProcessInfo.processInfo.systemUptime
            defer { previous = now }
            guard phase == .active else { continue }
            cursor = min(end, cursor + min(0.1, now - previous) * rate)
            if !(source.stills || reduced) || cursor - time >= 0.65 || cursor == end { time = cursor }
        }
    }

    private func replayBoard(_ game: ManagerMatchGame, size: CGSize) -> AnyView? {
        guard let score = clip.score(at: time, slow: slow) else { return nil }
        func team(_ id: String, _ total: Int) -> InplayScoreboardDisplay.Team {
            .init(id: id, name: ClubIdentity.resolve(teamID: id)?.name ?? id, total: total)
        }
        // Only show the compact board. The completed game's inning totals would reveal later runs.
        let display = InplayScoreboardDisplay(away: team(game.away.teamID, score.away),
                                              home: team(game.home.teamID, score.home),
                                              half: clip.row.half, marks: [])
        return AnyView(InplayStadiumScoreboard(stadium: source.stadium, size: size, display: display,
                                              automatic: false, manual: .constant(false), identifiers: .manager)
            .allowsHitTesting(false).accessibilityHidden(true))
    }

    @ViewBuilder private var board: some View {
        switch source {
        case .manager(let game, let team):
            if let index = clip.eventIndex {
                GeometryReader { geometry in
                    ManagerInplaySceneView(game: game, event: game.events[index], elapsed: time,
                                           width: geometry.size.width, managedTeamID: team,
                                           stadiumOverlay: replayBoard(game, size: geometry.size),
                                           onFieldPrepared: { if $0 == index { ready = true } },
                                           cameraMode: .replay, showsPitchReceipt: false)
                }.aspectRatio(InplayStadiumArt.layout(for: StadiumIdentity(homeTeamID: game.home.teamID), requested: .portrait).aspectRatio, contentMode: .fit)
                    .onAppear { if case .homeRun = clip.row.play { ready = true } }
            }
        case .player(let match, let appearance, let number, let position, let hand, let stadium, let mode):
            let fielding = clip.row.half.isMultiple(of: 2) == match.isHome
            switch clip.row.play {
            case .homeRun(let hr):
                HomeRunReplayBoard(event: hr, appearance: appearance, jerseyNumber: number, ownPosition: position,
                    throwingHand: hand, ownTeamFielding: fielding,
                    cast: .replay(.homeRun(hr), in: match, own: appearance, number: number),
                    stadium: stadium, scoreText: "REPLAY", animated: false, previewTime: time,
                    playbackMode: mode, cameraMode: .replay, onFieldReady: { ready = true })
            case .field(let play):
                DetailedFieldReplayBoard(play: play, appearance: appearance, animated: false, jerseyNumber: number,
                    ownPosition: position, throwingHand: hand, ownTeamFielding: fielding,
                    cast: .replay(.field(play), in: match, own: appearance, number: number),
                    stadium: stadium, scoreText: "REPLAY", previewTime: time, playbackMode: mode,
                    showsHitReceipt: !slow, showsPhase: !slow, officialRecordLabel: clip.row.officialRecordLabel,
                    cameraMode: .replay, onPreparationCompleted: { _ in ready = true }, complete: {})
            }
        }
    }
}
