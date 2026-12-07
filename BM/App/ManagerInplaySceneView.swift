import SwiftUI

/// A display-only adapter. Its clock belongs to the spectator screen; this view never advances a match.
@MainActor struct ManagerInplaySceneView: View {
    let game: ManagerMatchGame
    let event: ManagerMatchEvent?
    let elapsed: Double
    let width: CGFloat
    let managedTeamID: String
    var stadiumOverlay: AnyView? = nil
    var pitch: ManagerSpectatorPlayback.PitchFrame? = nil
    var onPitchPreparationCompleted: (Int) -> Void = { _ in }
    @State private var preparedFieldArt: FieldRasterArt.Prepared?
    @State private var batterFrames: [UIImage] = []
    @State private var preparedKey = ""
    private static let batterCache: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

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

    private var preparingPitch: Bool {
        pitch.map { [.ready, .flight, .call].contains($0.phase) } ?? false
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let event, let scene = event.presentation, let play = scene.play {
                DetailedFieldReplayBoard(
                    play: play, appearance: appearance, animated: false, jerseyNumber: number,
                    ownPosition: ownFielding ? "P" : nil, ownTeamFielding: ownFielding,
                    stadium: stadium, scoreText: "IN PLAY", previewTime: min(max(0, elapsed), scene.stopAt),
                    canvasWidth: max(1, width), layout: fieldLayout, showsHitReceipt: false,
                    showsPhase: false, contentPadding: 0, canvasIdentifier: "managerSpectatorCanvas",
                    canvasOverlay: preparingPitch ? nil : stadiumOverlay,
                    officialRecordLabel: elapsed >= scene.stopAt ? event.outcome.label : "인플레이", complete: {}
                )
                .id("manager-field-\(game.fixture.id)-\(event.number)")
                // Mount once during the pitch prefix so field assets prepare before contact.
                .opacity(preparingPitch ? 0 : 1)
                .accessibilityHidden(preparingPitch)
                .allowsHitTesting(!preparingPitch)
            }
            if preparingPitch {
                preparedField.background(ManagerInfoPalette.panel).overlay { stadiumOverlay }
                pitchReceipt.padding(8)
            } else if event?.presentation?.play == nil {
                if let event, event.presentation != nil, event.outcome == .homeRun {
                    homeRunField(event)
                } else {
                    preparedField.overlay { stadiumOverlay }
                    pitchReceipt.padding(8)
                }
            }
        }
        .frame(width: max(1, width))
        .background(ManagerInfoPalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("managerSpectatorField")
        .task(id: preparationKey) { await preparePitchArt() }
    }

    /// The old compact ledger has pitch results, but no pitch type or measured course.
    /// Show those facts over the existing field without inventing a delivery trajectory.
    private var pitchReceipt: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let pitch, [.ready, .flight, .call].contains(pitch.phase) {
                Text(pitch.caption).fontWeight(.bold).foregroundStyle(ManagerInfoPalette.gold)
            } else if let event {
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
                drawPreparedActor(context, point: DetailedFieldRules.positions[index], motion: preparationMotion(index),
                          size: size, teamOwn: ownFielding, own: ownFielding && index == 0,
                          number: id.flatMap { defending.player($0)?.number } ?? index + 1, kind: index == 1 ? "catcher" : "fielder")
            }
            let bases = event.map { progress >= 1 && $0.presentation != nil ? $0.basesAfter : $0.basesBefore } ?? game.bases
            for (index, id) in bases.enumerated() where id != nil {
                drawPreparedActor(context, point: DetailedFieldRules.bases[index + 1], motion: .init(facing: .north, stage: .ready),
                          size: size, teamOwn: !ownFielding, own: false,
                          number: id.flatMap { batting.player($0)?.number } ?? index + 10, kind: "runner")
            }
            drawPreparedBatter(context, size: size)
            if let pitch, pitch.phase == .flight { drawPitchBall(context, size: size, progress: pitch.localProgress) }
        }
        .frame(height: max(1, width) / fieldLayout.aspectRatio)
        .accessibilityLabel(pitch?.phase == .flight ? "저장된 투구 순서 · 표준 투구 연출" : "기존 구장 · 타격 준비와 수비·주자 위치")
        .accessibilityIdentifier("managerSpectatorCanvas")
    }

    private var batterNumber: Int {
        let id = event?.batterID ?? batting.lineup.battingOrder[game.nextOrder]
        return batting.player(id)?.number ?? 1
    }

    private var batterAppearance: PlayerAppearance {
        PlayerAppearance().wearing(teamID: batting.teamID, away: batting.teamID == game.away.teamID)
    }

    private var batterKey: String {
        PlayerMotionArt.cacheKey(role: .batter, appearance: batterAppearance, number: batterNumber, hand: "right")
    }

    private var preparationKey: String {
        "\(game.fixture.id):\(event?.number ?? -1):\(managedTeamID):\(batterKey)"
    }

    private func preparationMotion(_ index: Int) -> FieldSpriteMotion {
        if index == 0, let pitch {
            if pitch.phase == .ready { return .init(facing: .south, stage: .windup, progress: pitch.localProgress) }
            if pitch.phase == .flight { return .init(facing: .south, stage: .followThrough, progress: pitch.localProgress) }
        }
        if index == 1 {
            let p = pitch?.phase == .flight ? max(0, ((pitch?.localProgress ?? 0) - 0.8) / 0.2)
                : pitch?.phase == .call ? 1 : 0
            return .init(facing: .north, stage: .catchBall, progress: p)
        }
        return .init(facing: .south, stage: .ready)
    }

    private func drawPreparedBatter(_ context: GraphicsContext, size: CGSize) {
        guard preparedKey == preparationKey, !batterFrames.isEmpty else { return }
        let swings = event.flatMap { event in pitch.map { frame in
            event.pitches.indices.contains(frame.index) && event.pitches[frame.index] != .ball && event.pitches[frame.index] != .calledStrike
        } } ?? false
        let p = pitch?.localProgress ?? 0
        let frame = !reduceMotion && pitch?.phase == .flight && swings ? (p < 0.62 ? 0 : p < 0.88 ? 1 : 2) : 0
        guard batterFrames.indices.contains(frame) else { return }
        // No handedness is stored for manager players; this is the existing default visual stance.
        let stance = FieldPoint(x: -1.8, y: -0.7)
        let foot = InplayFieldProjection.point(stance, size: size)
        let edge = 44 * InplayFieldProjection.actorScale(stance, size: size)
        let feet = [496.0, 494, 503]
        let rect = CGRect(x: foot.x - edge * 0.5, y: foot.y - edge * feet[frame] / 512,
                          width: edge, height: edge)
        context.draw(Image(uiImage: batterFrames[frame]).interpolation(.none), in: rect)
    }

    /// Only the display path is interpolated; recorded pitch type/course are not available here.
    private func drawPitchBall(_ context: GraphicsContext, size: CGSize, progress: Double) {
        let p = min(1, max(0, progress))
        let mound = DetailedFieldRules.positions[0], catcher = DetailedFieldRules.positions[1]
        let release = InplayFieldProjection.point(mound, size: size)
        let target = InplayFieldProjection.point(catcher, size: size)
        let origin = CGPoint(x: release.x, y: release.y - 16 * InplayFieldProjection.actorScale(mound, size: size))
        let finish = CGPoint(x: target.x, y: target.y - 8 * InplayFieldProjection.actorScale(catcher, size: size))
        let point = CGPoint(x: origin.x + (finish.x - origin.x) * p,
                            y: origin.y + (finish.y - origin.y) * p)
        PixelBaseball.draw(in: context, at: point, diameter: max(5, size.width * 0.015))
    }

    private func fieldRequest(_ sample: FieldRasterArt.Sample, motion: FieldSpriteMotion,
                              teamOwn: Bool, own: Bool, number: Int, kind: String) -> FieldRasterArt.Request {
        FieldRasterArt.Request(sample: sample, kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
            skin: own ? PlayerAppearance.skinColors[appearance.skin] : 0xefbe91,
            hair: own ? PlayerAppearance.hairColors[appearance.hair] : 0x263b48,
            number: number, back: motion.facing.back && kind != "catcher",
            style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle)
    }

    private func drawPreparedActor(_ context: GraphicsContext, point: FieldPoint, motion: FieldSpriteMotion, size: CGSize,
                                   teamOwn: Bool, own: Bool, number: Int, kind: String) {
        guard preparedKey == preparationKey, let preparedFieldArt else { return }
        let shownMotion = InplayFieldProjection.motion(motion, at: point, size: size)
        let samples = FieldRasterArt.samples(shownMotion, kind: kind, left: false)
        guard samples.allSatisfy({ preparedFieldArt.images[fieldRequest($0, motion: shownMotion,
            teamOwn: teamOwn, own: own, number: number, kind: kind).key] != nil }) else { return }
        _ = FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
            scale: InplayFieldProjection.actorScale(point, size: size), motion: shownMotion, kind: kind,
            kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
            skin: own ? PlayerAppearance.skinColors[appearance.skin] : 0xefbe91,
            hair: own ? PlayerAppearance.hairColors[appearance.hair] : 0x263b48, number: number,
            left: false, selected: own, out: false,
            style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle, prepared: preparedFieldArt)
    }

    private func preparePitchArt() async {
        let key = preparationKey
        let size = CGSize(width: max(1, width), height: max(1, width) / fieldLayout.aspectRatio)
        var requests: [String: FieldRasterArt.Request] = [:]
        func collect(point: FieldPoint, motion: FieldSpriteMotion, teamOwn: Bool, own: Bool, number: Int, kind: String) {
            let shown = InplayFieldProjection.motion(motion, at: point, size: size)
            for sample in FieldRasterArt.samples(shown, kind: kind, left: false) {
                let request = fieldRequest(sample, motion: shown, teamOwn: teamOwn, own: own, number: number, kind: kind)
                requests[request.key] = request
            }
        }
        for index in DetailedFieldRules.positions.indices {
            let position = DetailedFieldRules.names[index]
            let id = position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position]
            let number = id.flatMap { defending.player($0)?.number } ?? index + 1
            let kind = index == 1 ? "catcher" : "fielder"
            let motions: [FieldSpriteMotion] = index == 0
                ? [FieldSpriteMotion(facing: .south, stage: .ready)] + [0.0, 0.25, 0.5, 0.75, 1].flatMap { progress -> [FieldSpriteMotion] in
                    [FieldSpriteMotion(facing: .south, stage: .windup, progress: progress),
                     FieldSpriteMotion(facing: .south, stage: .followThrough, progress: progress)]
                }
                : index == 1 ? [0.0, 0.5, 1].map { FieldSpriteMotion(facing: .north, stage: .catchBall, progress: $0) }
                : [.init(facing: .south, stage: .ready)]
            for motion in motions {
                collect(point: DetailedFieldRules.positions[index], motion: motion, teamOwn: ownFielding,
                        own: ownFielding && index == 0, number: number, kind: kind)
            }
        }
        for bases in [event?.basesBefore ?? game.bases, event?.basesAfter ?? game.bases] {
            for (index, id) in bases.enumerated() where id != nil {
                collect(point: DetailedFieldRules.bases[index + 1], motion: .init(facing: .north, stage: .ready),
                        teamOwn: !ownFielding, own: false, number: id.flatMap { batting.player($0)?.number } ?? index + 10, kind: "runner")
            }
        }
        let art = await FieldRasterArt.prepare(requests)
        guard !Task.isCancelled else { return }
        let images: [UIImage]
        if let cached = Self.batterCache.object(forKey: batterKey as NSString) as? [UIImage] { images = cached }
        else {
            var prepared: [UIImage] = []
            for frame in 0..<3 {
                await Task.yield()
                guard !Task.isCancelled else { return }
                guard let image = PlayerMotionArt.image(role: .batter, frame: frame, appearance: batterAppearance,
                                                       number: batterNumber, hand: "right") else { break }
                prepared.append(image)
            }
            images = prepared
            if images.count == 3 { Self.batterCache.setObject(images as NSArray, forKey: batterKey as NSString, cost: 3 * 512 * 512 * 4) }
        }
        guard !Task.isCancelled else { return }
        preparedFieldArt = art; batterFrames = images; preparedKey = key
        if let event { onPitchPreparationCompleted(event.number) }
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
            .overlay {
                if let stage = ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: elapsed), stage != .flight {
                    homeRunEvent(event, stage: stage)
                }
            }
            .overlay { stadiumOverlay }
    }

    private func homeRunEvent(_ event: ManagerMatchEvent, stage: HomeRunPresentation.Stage) -> some View {
        GeometryReader { geometry in
            let frame = HomeRunPresentation.resultFrame(size: geometry.size)
            let scored = ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: elapsed)
            VStack(spacing: 4) {
                Text("HOME RUN").font(.system(size: max(18, min(30, width * 0.075)), weight: .black, design: .monospaced))
                    .foregroundStyle(GameTheme.gold)
                HStack(spacing: 6) {
                    if let club = ClubIdentity.resolve(teamID: batting.teamID) {
                        Image(club.asset).resizable().interpolation(.none).scaledToFit()
                            .frame(width: 20, height: 20).accessibilityHidden(true)
                    }
                    Text(batting.player(event.batterID).map { "#\($0.number) \($0.name)" } ?? "타자")
                        .font(.caption.bold()).foregroundStyle(GameTheme.paper)
                }
                Text(scored > 0 ? "홈인 \(scored)점 · " + stage.title : stage.title)
                    .font(.caption2.bold()).foregroundStyle(GameTheme.paper)
            }.padding(8).frame(width: min(max(1, width - 24), max(240, frame.width)))
                .background(GameTheme.navy, in: ManagementStepFrame())
                .overlay { ManagementStepFrame().strokeBorder(GameTheme.gold, lineWidth: 2) }
                .position(x: frame.midX, y: frame.midY)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("managerHomeRunEvent")
                .accessibilityValue(homeRunMetadata(event, stage: stage, scored: scored))
        }.allowsHitTesting(false)
    }

    private func homeRunMetadata(_ event: ManagerMatchEvent, stage: HomeRunPresentation.Stage, scored: Int) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", ProcessInfo.processInfo.arguments.contains("-app-entry-verification") {
            let values = ["fixtureID": game.fixture.id.uuidString, "event": String(event.number),
                          "batterID": event.batterID.uuidString, "teamID": batting.teamID,
                          "stage": String(stage.rawValue), "visibleRuns": String(scored), "elapsed": String(elapsed)]
            if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) {
                return String(data: data, encoding: .utf8) ?? ""
            }
        }
        #endif
        return ""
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
