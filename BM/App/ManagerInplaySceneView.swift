import SwiftUI

/// A display-only adapter. Its clock belongs to the spectator screen; this view never advances a match.
@MainActor struct ManagerInplaySceneView: View {
    let game: ManagerMatchGame
    let event: ManagerMatchEvent?
    let elapsed: Double
    let width: CGFloat
    let managedTeamID: String
    var stadiumOverlay: AnyView? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var half: Int { event?.half ?? game.half }
    private var batting: ManagerMatchTeam { half.isMultiple(of: 2) ? game.away : game.home }
    private var defending: ManagerMatchTeam { half.isMultiple(of: 2) ? game.home : game.away }
    private var ownFielding: Bool { defending.teamID == managedTeamID }
    private var stadium: StadiumIdentity { StadiumIdentity(homeTeamID: game.home.teamID) }
    private var fieldLayout: InplayFieldLayout { InplayStadiumArt.layout(for: stadium, requested: .portrait) }
    private var appearance: PlayerAppearance {
        var value = PlayerAppearance().wearing(teamID: managedTeamID, away: managedTeamID == game.away.teamID)
        value.opponentUniformTeamID = managedTeamID == game.home.teamID ? game.away.teamID : game.home.teamID
        return value
    }
    private var number: Int {
        if ownFielding { return defending.player(event?.pitcherID ?? game.currentPitcherID(for: defending))?.number ?? 1 }
        return event.flatMap { batting.player($0.batterID)?.number } ?? 1
    }
    private var progress: Double {
        guard let scene = event?.presentation else { return 0 }
        return min(1, max(0, elapsed / max(0.001, scene.stopAt)))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let event, let scene = event.presentation, let play = scene.play {
                DetailedFieldReplayBoard(
                    play: play, appearance: appearance, animated: false, jerseyNumber: number,
                    ownPosition: ownFielding ? "P" : nil, ownTeamFielding: ownFielding,
                    stadium: stadium, scoreText: "IN PLAY", previewTime: min(max(0, elapsed), scene.stopAt),
                    canvasWidth: max(1, width), layout: fieldLayout, showsHitReceipt: false,
                    showsPhase: false, contentPadding: 0, canvasIdentifier: "managerSpectatorCanvas", canvasOverlay: stadiumOverlay,
                    officialRecordLabel: elapsed >= scene.stopAt ? event.outcome.label : "인플레이", complete: {}
                )
                .id("manager-field-\(game.fixture.id)-\(event.number)")
            } else if let event, event.presentation != nil, event.outcome == .homeRun {
                homeRunField(event)
            } else {
                preparedField
                    .overlay { stadiumOverlay }
                pitchReceipt.padding(8)
            }
        }
        .frame(width: max(1, width))
        .background(ManagerInfoPalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("managerSpectatorField")
    }

    /// The old compact ledger has pitch results, but no pitch type or measured course.
    /// Show those facts over the existing field without inventing a delivery trajectory.
    private var pitchReceipt: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let event {
                if event.presentation == nil {
                    Text("장면 미수집 · 저장 기록을 확인하고 있습니다")
                        .foregroundStyle(ManagerInfoPalette.muted)
                } else {
                    Text(progress >= 1 ? event.outcome.label : "타석 진행")
                        .fontWeight(.bold).foregroundStyle(ManagerInfoPalette.gold)
                }
            } else {
                Text(game.complete ? "경기 종료" : "공수교대 · 관전을 시작하면 다음 타석을 진행합니다")
                    .foregroundStyle(ManagerInfoPalette.ink)
            }
        }
        .font(.subheadline.monospacedDigit())
        .fixedSize(horizontal: false, vertical: true)
        .padding(6).background(ManagerInfoPalette.canvas.opacity(0.95))
        .accessibilityIdentifier("managerSpectatorPitchReceipt")
    }

    private var preparedField: some View {
        Canvas { context, size in
            let board = InplayStadiumArt.draw(in: context, size: size, stadium: stadium)
            InplayStadiumArt.drawScore("PLAY BALL", in: context, size: size, board: board, homeRun: false)
            for index in DetailedFieldRules.positions.indices {
                let position = DetailedFieldRules.names[index]
                let id = position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position]
                drawActor(context, point: DetailedFieldRules.positions[index], motion: .init(facing: .south, stage: .ready),
                          size: size, teamOwn: ownFielding, own: ownFielding && index == 0,
                          number: id.flatMap { defending.player($0)?.number } ?? index + 1, kind: index == 1 ? "catcher" : "fielder")
            }
            let bases = event.map { progress >= 1 && $0.presentation != nil ? $0.basesAfter : $0.basesBefore } ?? game.bases
            for (index, id) in bases.enumerated() where id != nil {
                drawActor(context, point: DetailedFieldRules.bases[index + 1], motion: .init(facing: .north, stage: .ready),
                          size: size, teamOwn: !ownFielding, own: false,
                          number: id.flatMap { batting.player($0)?.number } ?? index + 10, kind: "runner")
            }
            let batterNumber = event.flatMap { batting.player($0.batterID)?.number } ?? 1
            drawActor(context, point: DetailedFieldRules.bases[0], motion: .init(facing: .north, stage: .ready),
                      size: size, teamOwn: !ownFielding, own: !ownFielding, number: batterNumber, kind: "runner")
        }
        .frame(height: max(1, width) / fieldLayout.aspectRatio)
        .accessibilityLabel("기존 구장 · 수비와 주자 준비 위치")
        .accessibilityIdentifier("managerSpectatorCanvas")
    }

    /// Home-run coordinates were never part of the manager judgment. Reuse the existing
    /// fixed visual presentation without showing its computed distance as a measured statistic.
    private func homeRunField(_ event: ManagerMatchEvent) -> some View {
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event, managedTeamID: managedTeamID)
        let time = progress * visual.duration
        let sprites = FieldReplaySprites(appearance: appearance, jerseyNumber: number,
                                        ownPosition: ownFielding ? "P" : nil, throwingHand: "right", ownTeamFielding: ownFielding)
        return Canvas { context, size in
                let board = InplayStadiumArt.draw(in: context, size: size, stadium: stadium)
                let actors = sprites.actors(visual, time: time, reduced: reduceMotion)
                for actor in actors.sorted(by: { $0.point.y > $1.point.y }) {
                    drawActor(context, point: actor.point, motion: actor.motion, size: size, teamOwn: actor.teamOwn,
                              own: actor.own, number: actor.number, kind: actor.kind)
                }
                InplayStadiumArt.drawScore(time < visual.flight ? "IN PLAY" : "HOME RUN", in: context, size: size, board: board, homeRun: true)
                if time <= visual.flight {
                    PixelBaseball.draw(in: context, at: HomeRunPresentation.ballPoint(visual, time: time, size: size),
                                       diameter: max(6, size.width * 0.016))
                }
            }
            .frame(height: max(1, width) / fieldLayout.aspectRatio)
            .accessibilityLabel(time < visual.flight ? "인플레이 · 타구 비행" : "홈런 · 저장된 득점 주자 베이스 일주")
            .accessibilityIdentifier("managerSpectatorCanvas")
            .overlay { stadiumOverlay }
    }

    private func drawActor(_ context: GraphicsContext, point: FieldPoint, motion: FieldSpriteMotion, size: CGSize,
                           teamOwn: Bool, own: Bool, number: Int, kind: String) {
        _ = FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
                                scale: InplayFieldProjection.actorScale(point, size: size),
                                motion: InplayFieldProjection.motion(motion, at: point, size: size), kind: kind,
                                kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
                                skin: own ? PlayerAppearance.skinColors[appearance.skin] : 0xefbe91,
                                hair: own ? PlayerAppearance.hairColors[appearance.hair] : 0x263b48,
                                number: number, left: false, selected: own, out: false,
                                style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle)
    }
}
