import SwiftUI

/// The saved team snapshot owns handedness; older matches keep their original right-side visual default.
@MainActor enum ManagerBatterPresentation {
    static func side(in game: ManagerMatchGame, event: ManagerMatchEvent?) -> ManagerBattingSide? {
        let half = event?.half ?? game.half
        let initial = half.isMultiple(of: 2) ? game.away : game.home
        let team = game.effectiveTeam(teamID: initial.teamID, atEventCount: event?.number ?? game.events.count) ?? initial
        let batter = event?.batterID ?? game.nextBatterID ?? team.lineup.battingOrder[game.nextOrder]
        return team.battingSides?[batter.uuidString]
    }

    static func stance(for side: ManagerBattingSide?) -> FieldPoint {
        FieldPoint(x: side == .left ? 1.8 : -1.8, y: -0.7)
    }

    static func umpireRect(behind catcher: CGPoint, side: ManagerBattingSide?, fieldWidth: CGFloat) -> CGRect {
        let edge = min(44, fieldWidth * 0.11)
        // The mitt moves with the field scale, but the umpire's signal arm is capped with the sprite.
        let clearance = fieldWidth * 0.045 + edge * 0.34
        let centerX = catcher.x + (side == .left ? -clearance : clearance)
        return CGRect(x: centerX - edge / 2, y: catcher.y - edge * 0.72, width: edge, height: edge)
    }

    static func frame(pitch: ManagerSpectatorPlayback.PitchFrame?, result: ManagerMatchPitch?, reduced: Bool, bunt: Bool = false) -> Int {
        if reduced && result != .foul { return 0 }
        if let pitch, bunt, result == .inPlay || result == .foul || result == .swingingStrike {
            if pitch.phase == .flight, pitch.localProgress >= 0.62 {
                return pitch.localProgress < 0.88 ? 4 : 5
            }
            if result != .inPlay, pitch.phase == .tracking || pitch.phase == .call { return 5 }
        }
        if let pitch, result == .foul, pitch.phase == .tracking || pitch.phase == .call { return 3 }
        guard !reduced, let pitch, result == .foul || result == .swingingStrike || result == .inPlay else { return 0 }
        if pitch.phase == .flight { return pitch.localProgress < 0.62 ? 0 : pitch.localProgress < 0.88 ? 1 : 2 }
        // In-play contact hands over to the saved runner actor instead of drawing a second batter.
        return pitch.phase == .call && result != .inPlay ? 3 : 0
    }

    static func swing(pitch: ManagerSpectatorPlayback.PitchFrame?, result: ManagerMatchPitch?,
                      left: Bool, reduced: Bool, form: InplayForm = .basic, finish: InplayForm? = nil) -> HitRunFrame {
        var phase = 0.0
        if !reduced, let pitch, result == .inPlay || result == .foul || result == .swingingStrike {
            switch pitch.phase {
            case .flight: phase = 2 * max(0, pitch.localProgress - 0.48) / 0.52
            case .tracking: phase = 2 + min(1, pitch.localProgress * 4)
            case .call: phase = result == .foul ? 3 : 2 + min(1, pitch.localProgress * 2)
            case .field, .finished: phase = 3
            case .ready: break
            }
        }
        return .swing(left: left, phase: BatterTurn.phase(phase, form: form, finish: finish))
    }

    static func take(event: ManagerMatchEvent?, pitch: ManagerSpectatorPlayback.PitchFrame?,
                     left: Bool, reduced: Bool, form: InplayForm) -> PlateTake? {
        guard !reduced, let event, event.presentation != nil,
              let pitch, event.pitches.indices.contains(pitch.index) else { return nil }
        let result = event.pitches[pitch.index]
        guard result == .ball || result == .calledStrike else { return nil }
        if pitch.phase == .flight { return PlateTake.tracking(pitch.localProgress, form: form) }
        guard let age = pitch.callAge(in: event) else { return nil }
        let walk = pitch.index == event.pitches.count - 1 && result == .ball && event.outcome == .walk
        return PlateTake.received(age, walk: walk, left: left)
    }

    static func catcher(age: Double) -> FieldSpriteMotion {
        if age < 0.18 { return .init(facing: .north, stage: .catchBall, progress: 1) }
        return .init(facing: .north, stage: .gather, progress: min(1, (age - 0.18) / 0.42))
    }

    static func footY(frame: Int) -> Double { [496.0, 494, 503, 469, 496, 496][frame] }
}

/// A display-only adapter. Its clock belongs to the spectator screen; this view never advances a match.
@MainActor struct ManagerInplaySceneView: View {
    let game: ManagerMatchGame
    let event: ManagerMatchEvent?
    let elapsed: Double
    let width: CGFloat
    let managedTeamID: String
    var stadiumOverlay: AnyView? = nil
    var boardExpanded = false
    var pitch: ManagerSpectatorPlayback.PitchFrame? = nil
    var onPitchPreparationCompleted: (Int) -> Void = { _ in }
    var onFieldPrepared: (Int) -> Void = { _ in }
    var stillFrameTime: Double? = nil
    var cameraMode: InplayFairCamera = .fixed
    var reactionProgress: Double? = nil
    var closeScore = false
    var callElapsed: Double = -1
    var showsPitchReceipt = true
    var previewFieldingPositions: [FieldPoint]? = nil
    @State private var preparedPitcher: FullBodyPitcherArt.FieldDelivery?
    @State private var preparedFieldArt: FieldRasterArt.Prepared?
    @State private var batterFrames: [UIImage] = []
    @State private var readySwing: HitRunArt?
    @State private var preparedNext: OnDeckHitter?
    @State private var preparedKey = ""
    #if DEBUG
    @State private var fieldPreparation: FieldReplayPreparationReport?
    @State private var fieldPreparationTime: Double?
    #endif
    private static let batterCache: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption2) private var boardRow: CGFloat = 22

    private var half: Int { event?.half ?? game.half }
    private var batting: ManagerMatchTeam {
        let initial = half.isMultiple(of: 2) ? game.away : game.home
        return game.effectiveTeam(teamID: initial.teamID, atEventCount: event?.number ?? game.events.count) ?? initial
    }
    private var defending: ManagerMatchTeam {
        let initial = half.isMultiple(of: 2) ? game.home : game.away
        return game.effectiveTeam(teamID: initial.teamID, atEventCount: event?.number ?? game.events.count) ?? initial
    }
    private var cast: InplayCast {
        .manager(game: game, event: event, batting: batting, defending: defending)
    }
    private var defensiveAlignment: ManagerDefensiveAlignment {
        if let event { return event.tactics?.defense ?? .standard }
        return game.currentTactics(for: defending.teamID).alignment
    }
    private var shownFielderOrder: ManagerFielderPositionOrder? {
        if let event { return event.tactics?.fielderOrder }
        return game.queuedFielderOrder
    }
    private var fielderPositions: [FieldPoint] {
        if let previewFieldingPositions { return previewFieldingPositions }
        if let event { return event.tactics?.fieldingPositions ?? defensiveAlignment.positions }
        return game.activeTactics?.fieldingPositions ?? defensiveAlignment.positions
    }
    // Only the pitch canvas renders a lead. Final replay frames keep their own anchors.
    var leadFielders: [FieldPoint]? {
        if preparingPitch || event == nil { return fielderPositions }
        guard event?.presentation?.play == nil, event?.outcome != .homeRun else { return nil }
        return fielderPositions
    }
    private var ownFielding: Bool { (half.isMultiple(of: 2) ? game.home.teamID : game.away.teamID) == managedTeamID }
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

    @ViewBuilder private var fieldVerification: some View {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") {
            let expected = (event?.presentation?.play).map { InplayReplay.field($0).eventID } ?? ""
            let ready = fieldPreparation?.eventID == expected && fieldPreparationTime == stillFrameTime && !expected.isEmpty
            Color.clear.frame(width: 1, height: 1).accessibilityElement()
                .accessibilityIdentifier("managerFieldReadiness")
                .accessibilityValue(qaFieldReadiness(expected: expected, ready: ready))
        }
        #endif
    }
    @ViewBuilder private var foulVerification: some View {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") {
            let sample = foulSample(in: fieldSize)
            let value = sample.map { "\(pitch?.index ?? -1)/\($0.ball.x)/\($0.ball.y)/\($0.trail.count)" } ?? ""
            Color.clear.frame(width: 1, height: 1).accessibilityElement(children: .ignore)
                .accessibilityIdentifier("managerFoulTrace").accessibilityValue(value)
                .allowsHitTesting(false).padding(.top, 3)
        }
        #endif
    }
    #if DEBUG
    private func qaFieldReadiness(expected: String, ready: Bool) -> String {
        let report = ready ? fieldPreparation : nil
        let values: [String: Any] = ["eventID": expected, "eventNumber": event?.number ?? -1,
            "ready": ready, "sceneElapsed": elapsed, "stopAt": event?.presentation?.stopAt ?? 0,
            "planSeconds": report?.planSeconds ?? -1, "rasterSeconds": report?.rasterSeconds ?? -1,
            "sceneSeconds": report?.sceneSeconds ?? -1, "totalSeconds": report?.totalSeconds ?? -1,
            "imageCount": report?.imageCount ?? 0, "preparationMode": stillFrameTime == nil ? "timeline" : "finalFrame"]
        return (try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    #endif

    private var showsBatter: Bool { preparingPitch || (event == nil && !game.complete) }

    private var lastReceipt: Bool {
        !reduceMotion && stillFrameTime == nil && callElapsed > 0 && callElapsed < 0.58 &&
        game.complete && event?.number == game.events.count - 1
    }

    @ViewBuilder private var reaction: some View {
        if lastReceipt, let event {
            ManagerReactionPlayback(game: game, event: event, progress: callElapsed / 0.58, lastReceipt: true)
        } else if !reduceMotion, stillFrameTime == nil, let event, pitch?.phase == .call,
           elapsed >= PlateChange.cut, let change = PlateChange.manager(game, event: event) {
            PlateChangeFrame(change: change, age: elapsed,
                             catcher: PlateCatcherArt.resolve(appearance, ownFielding: ownFielding))
        } else if let event, let reactionProgress {
            ManagerReactionPlayback(game: game, event: event, progress: reactionProgress)
        }
    }

    private var preparingPitch: Bool {
        pitch.map { [.ready, .flight, .tracking, .call].contains($0.phase) } ?? false
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let event, let scene = event.presentation, let play = scene.play {
                DetailedFieldReplayBoard(
                    play: play, appearance: appearance, animated: false, jerseyNumber: number,
                    ownPosition: ownFielding ? "P" : nil, ownTeamFielding: ownFielding, cast: cast,
                    stadium: stadium, scoreText: "IN PLAY", previewTime: min(max(0, elapsed), scene.stopAt),
                    canvasWidth: max(1, width), layout: fieldLayout, showsHitReceipt: false,
                    showsPhase: false, contentPadding: 0, canvasIdentifier: "managerSpectatorCanvas",
                    canvasOverlay: { preparingPitch ? nil : stadiumOverlay },
                    officialRecordLabel: elapsed >= scene.stopAt ? event.outcome.label : "인플레이",
                    cameraMode: stillFrameTime == nil ? cameraMode : .fixed,
                    closeScore: closeScore && stillFrameTime == nil,
                    stillFrameTime: stillFrameTime, cameraStop: scene.stopAt,
                    onPreparationCompleted: { report in
                        if stillFrameTime == nil, report.eventID == play.eventID { onFieldPrepared(event.number) }
                        #if DEBUG
                        fieldPreparation = report
                        fieldPreparationTime = stillFrameTime
                        #endif
                    }, complete: {}
                )
                .id("manager-field-\(game.fixture.id)-\(event.number)-\(stillFrameTime == nil ? "timeline" : "final")")
                // Mount once during the pitch prefix so field assets prepare before contact.
                .overlay { reaction }
                .overlay {
                    if !reduceMotion, stillFrameTime == nil, event.outsAdded > 0, callElapsed >= 0, callElapsed < 0.6 {
                        BallparkOutSignal(elapsed: callElapsed)
                    }
                }
                .opacity(preparingPitch ? 0 : 1)
                .accessibilityHidden(preparingPitch)
                .allowsHitTesting(!preparingPitch)
            }
            if preparingPitch {
                let follow = foulSample(in: fieldSize)
                let camera = follow.map { InplayFoulTrace.transform($0, field: fieldSize, viewport: fieldSize) } ?? .identity
                preparedField.background(ManagerInfoPalette.panel)
                    .overlay { reaction }
                    .overlay {
                        stadiumOverlay?.transformEffect(camera)
                            .allowsHitTesting(follow == nil)
                            .accessibilityHidden(follow != nil)
                    }
                    .clipped()
                if showsPitchReceipt { pitchReceipt.padding(8) }
            } else if event?.presentation?.play == nil {
                if let event, event.presentation != nil, event.outcome == .homeRun {
                    homeRunField(event).overlay { reaction }
                } else {
                    preparedField.overlay { if lastReceipt { reaction } }.overlay { stadiumOverlay }
                    if showsPitchReceipt { pitchReceipt.padding(8) }
                }
            }
        }
        .frame(width: max(1, width))
        .background(ManagerInfoPalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("managerSpectatorField")
        .overlay {
            if !reduceMotion, stillFrameTime == nil, pitch?.phase == .finished,
               callElapsed >= 0, callElapsed < 0.60, let event,
               let turn = InningTurn.spectator(game, event: event) {
                InningTurnFrame(turn: turn, age: callElapsed)
            } else if !reduceMotion, stillFrameTime == nil, let event, let pitch,
               pitch.phase == .finished, let preview = PlatePreview.spectator(game, event: event, pitch: pitch, receipt: callElapsed) {
                preview
            }
        }
        .overlay(alignment: .topLeading) { batterVerification }
        .overlay(alignment: .topLeading) { fieldVerification }
        .overlay(alignment: .topLeading) { foulVerification }
        .overlay(alignment: .bottomLeading) {
            preparedBatterBounds.frame(width: max(1, width), height: max(1, width) / fieldLayout.aspectRatio)
                .allowsHitTesting(false)
        }
        .task(id: preparationKey) { await preparePitchArt() }
    }

    /// The old compact ledger has pitch results, but no pitch type or measured course.
    /// Show those facts over the existing field without inventing a delivery trajectory.
    private var pitchReceipt: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let pitch, [.ready, .flight, .tracking, .call].contains(pitch.phase) {
                Text(pitch.caption + (typeSize.isAccessibilitySize ? "" : (battingSide.map { " · " + $0.label } ?? "")))
                    .accessibilityLabel(pitch.caption + (battingSide.map { " · " + $0.label } ?? ""))
                    .fontWeight(.bold).foregroundStyle(ManagerInfoPalette.gold)
            } else if let event {
                if event.presentation == nil {
                    Text("장면 미수집 · 저장 기록을 확인하고 있습니다")
                        .foregroundStyle(ManagerInfoPalette.muted)
                } else {
                    Text(progress >= 1 ? event.outcome.label : "타석 진행")
                        .fontWeight(.bold).foregroundStyle(ManagerInfoPalette.gold)
                }
            } else {
                let changed = ManagerSpectatorPlayback.showsChangedLineup(game, atLatestBoundary: true)
                Text(game.complete ? "경기 종료" : changed ? "교체 완료 · 다음 타석 준비" : "공수교대 · 관전을 시작하면 다음 타석을 진행합니다")
                    .foregroundStyle(ManagerInfoPalette.ink)
            }
        }
        .font(.subheadline.monospacedDigit())
        .fixedSize(horizontal: false, vertical: true)
        .padding(6).background(ManagerInfoPalette.canvas.opacity(0.95))
        .accessibilityIdentifier("managerSpectatorPitchReceipt")
    }

    private var park: BallparkAtmosphere {
        BallparkAtmosphere(fixture: game.fixture.id.uuidString, half: half, close: closeScore)
    }

    private func lightField(_ context: GraphicsContext, size: CGSize) {
        let light = park
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: light.color).opacity(light.opacity)))
    }

    private func drawStands(_ context: GraphicsContext, size: CGSize, batting: ManagerMatchTeam) {
        guard !reduceMotion, !dimFlashingLights, stillFrameTime == nil, let pitch,
              pitch.phase == .ready || pitch.phase == .flight else { return }
        let progress = pitch.phase == .ready ? pitch.localProgress * 0.4 : 0.4 + pitch.localProgress * 0.6
        let wave = park.cheer(BallparkAtmosphere.sample(progress))
        for (x, team) in [(0.0, game.away.teamID), (0.74, game.home.teamID)] {
            StandArt.frame(.flags, wave, team: team)?.draw(context, in: CGRect(x: size.width * x,
                y: size.height * 0.128, width: size.width * 0.26, height: size.width * 0.042))
        }
        let away = half.isMultiple(of: 2)
        StandArt.frame(.bench, wave, team: batting.teamID)?.draw(context, in: CGRect(
            x: away ? size.width * 0.8 : 0, y: size.height * 0.77, width: size.width * 0.2, height: size.width * 0.057))
        let practice = pitch.phase == .ready ? pitch.localProgress : 1
        if let art = preparedNext?.swing(practice) {
            let side = size.width * 0.125
            // Anchor the feet in foul territory, clear of both dugout roofs.
            let foot = CGPoint(x: size.width * (away ? 0.283 : 0.717), y: size.height * 0.736)
            let tile = CGRect(x: foot.x - side / 2, y: foot.y - side * 133 / 160,
                              width: side, height: side * 144 / 160)
            StandArt.circle.draw(context, in: StandArt.circleRect(in: tile))
            context.draw(Image(uiImage: art.image).interpolation(.none), in: tile)
        }
    }

    private var preparedField: some View {
        Canvas { context, size in
            let batting = self.batting, defending = self.defending, cast = self.cast
            let isPrepared = preparedKey == preparationKey
            let follow = foulSample(in: size)
            if let follow {
                context.concatenate(InplayFoulTrace.transform(follow, field: size, viewport: size))
            }
            let board = InplayStadiumArt.draw(in: context, size: size, stadium: stadium)
            lightField(context, size: size)
            InplayStadiumArt.drawScore("PLAY BALL", in: context, size: size, board: board, homeRun: false)
            let windup = BallparkMotion(!reduceMotion && pitch?.phase == .ready ? pitch?.localProgress ?? 0 : 0)
            if isPrepared { drawStands(context, size: size, batting: batting) }
            let award = WalkAdvance.spectator(event, pitch: pitch, reduced: reduceMotion)
            let positions = award?.fielders(fielderPositions, age: elapsed) ?? fielderPositions
            let bases = event.map { progress >= 1 && $0.presentation != nil ? $0.basesAfter : $0.basesBefore } ?? game.bases
            let flight = !reduceMotion && pitch?.phase == .flight ? pitch?.localProgress : nil
            let before = event?.basesBefore ?? game.bases
            let situation = PitchSituation(first: before[0] != nil, second: before[1] != nil,
                                            third: before[2] != nil, outs: event?.outsBefore ?? game.outs)
            let leads = bases.enumerated().compactMap { index, id -> BaseLead? in
                guard id != nil, award == nil else { return nil }
                return BaseLead(index + 1, windup: flight == nil ? situation.leadPhase(windup.progress) : 1, flight: flight ?? 0)
            }
            var releasePoint: CGPoint?
            var heads: [InplayFoulTrace.Head] = []
            for index in positions.indices {
                let position = DetailedFieldRules.names[index]
                let id = position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position]
                let foot = InplayFieldProjection.point(positions[index], size: size)
                var layer = context
                var cover = false
                var shift = CGPoint.zero
                if previewFieldingPositions == nil, (2...5).contains(index),
                   let lead = leads.first(where: { $0.coverIndex(in: positions) == index }) {
                    cover = true
                    shift = lead.coverOffset(in: positions, size: size)
                    layer.translateBy(x: shift.x, y: shift.y)
                }
                if index == 0 {
                    if follow == nil, windup.progress > 0 {
                        layer.concatenate(windup.pitcherResponse(at: foot, first: before[0] != nil,
                                                                 third: before[2] != nil, situation: situation))
                    }
                    if let pitch, preparingPitch, isPrepared, let preparedPitcher {
                        releasePoint = drawPitcher(layer, point: positions[index], size: size, pitch: pitch, art: preparedPitcher)
                        continue
                    }
                }
                if index == 1, let pitch, follow == nil {
                    let strike = batterResult == .calledStrike || batterResult == .swingingStrike
                    let age = pitch.phase == .call && strike ? (pitch.index == (event?.pitches.count ?? 0) - 1
                        ? elapsed : 0.7 * pitch.localProgress) : -1
                    let umpire = ManagerBatterPresentation.umpireRect(behind: foot, side: battingSide, fieldWidth: size.width)
                    let motion = strikeoutMotion
                    let signal = motion?.signal ?? BallparkMotion.signal(age - PlateTake.callDelay)
                    BallparkArt.draw(.plate, reduceMotion ? 0 : signal, in: context, rect: motion?.umpireRect(umpire) ?? umpire)
                    layer.translateBy(x: size.width * windup.mitt.x * 0.27, y: -size.width * windup.mitt.y * 0.25)
                    if let age = receiveAge {
                        let recoil = PlateTake.recoil(age)
                        layer.translateBy(x: 0, y: 2.6 * recoil.shock * InplayFieldProjection.actorScale(positions[index], size: size))
                    }
                }
                guard isPrepared else { continue }
                if follow != nil { heads.append(.init(positions[index], in: size, offset: shift)) }
                drawPreparedActor(layer, point: positions[index], motion: preparationMotion(index, cover: cover ? situation : .empty),
                          size: size, teamOwn: ownFielding, own: ownFielding && index == 0,
                          number: id.flatMap { defending.player($0)?.number } ?? index + 1, kind: index == 1 ? "catcher" : "fielder",
                          colors: InplayColors(cast.defense[position]?.appearance))
                if index == 1, follow == nil, windup.sign > 0.18 {
                    let edge = size.width * 0.011
                    layer.fill(Path(CGRect(x: foot.x - edge, y: foot.y - edge * (2 + windup.sign),
                                           width: edge, height: edge * 1.5)), with: .color(Color(hex: 0xe4a769)))
                }
            }
            if let award, isPrepared {
                award.draw(in: context, size: size, age: elapsed, cast: cast, look: appearance,
                           defending: ownFielding, left: battingSide == .left)
            } else {
                for lead in leads where isPrepared {
                    let index = lead.base - 1
                    let id = bases[index]
                    let offset = lead.fieldOffset(in: positions, size: size)
                    if follow != nil { heads.append(.init(DetailedFieldRules.bases[lead.base], in: size, offset: offset)) }
                    var runner = context
                    runner.translateBy(x: offset.x, y: offset.y)
                    drawPreparedActor(runner, point: DetailedFieldRules.bases[lead.base], motion: lead.stance,
                              size: size, teamOwn: !ownFielding, own: false,
                              number: id.flatMap { batting.player($0)?.number } ?? index + 10, kind: "runner",
                              colors: InplayColors(id.flatMap { cast.runners[$0.uuidString]?.appearance }))
                }
                if isPrepared && !(event?.outcome == .walk && progress >= 1) {
                    if !reduceMotion, pitch?.phase == .finished, let event,
                       let change = PlateChange.manager(game, event: event) {
                        // Don't put the retired hitter back in the box during the receipt.
                        if let next = change.next {
                            let stance = ManagerBatterPresentation.stance(for: next.left ? .left : .right)
                            let rect = HitRunArt.rect(foot: InplayFieldProjection.point(stance, size: size),
                                                      scale: InplayFieldProjection.actorScale(stance, size: size))
                            if let art = HitRunArt.readySwing(left: next.left, appearance: next.identity.appearance,
                                                             number: next.identity.number ?? -1, form: .batting(next.identity.id)) {
                                art.pixels.draw(in: context, rect: rect)
                            }
                        }
                    } else {
                        drawPreparedBatter(context, size: size)
                    }
                }
            }
            if let pitch, pitch.phase == .flight { drawPitchBall(context, size: size, progress: pitch.localProgress, releasePoint: releasePoint) }
            if isPrepared, let pass = ballReturn {
                let target = InplayFieldProjection.point(positions[0], size: size)
                let glove = CGPoint(x: target.x + size.width * 0.008,
                                    y: target.y - 12 * InplayFieldProjection.actorScale(positions[0], size: size))
                let hand = pitchContact(in: size)
                let origin = CGPoint(x: hand.x + size.width * 0.014, y: hand.y - size.width * 0.016)
                if let point = pass.ball(from: origin, to: glove, rise: -size.width * 0.112) {
                    PixelBaseball.draw(in: context, at: point, diameter: max(5, size.width * 0.015))
                }
            }
            if let follow { InplayFoulTrace.draw(follow, in: context, field: size, heads: heads) }
        }
        .frame(height: max(1, width) / fieldLayout.aspectRatio)
        .clipped()
        .accessibilityLabel(foulSample(in: fieldSize) != nil ? (pitch?.caption ?? "타구 추적")
            : pitch?.phase == .flight ? "저장된 투구 순서 · 표준 투구 연출" : "기존 구장 · 타격 준비와 수비·주자 위치")
        .accessibilityIdentifier("managerSpectatorCanvas")
    }

    private var batterID: UUID {
        event?.batterID ?? game.nextBatterID ?? batting.lineup.battingOrder[game.nextOrder]
    }

    private var batterNumber: Int { batting.player(batterID)?.number ?? 1 }

    private var batterAppearance: PlayerAppearance {
        let away = batting.teamID == game.away.teamID
        guard let player = batting.player(batterID) else { return PlayerAppearance().wearing(teamID: batting.teamID, away: away) }
        var look = InplayIdentity.manager(player, away: away).appearance
        look.creationVersion = 1
        return look
    }

    private var battingSide: ManagerBattingSide? { ManagerBatterPresentation.side(in: game, event: event) }
    private var batterHand: String { battingSide?.rawValue ?? "right" }
    private var isBunt: Bool { event?.tactics?.attack == .bunt }
    private var fieldSize: CGSize { CGSize(width: max(1, width), height: max(1, width) / fieldLayout.aspectRatio) }
    private var batterResult: ManagerMatchPitch? {
        guard let event, let pitch, event.pitches.indices.contains(pitch.index) else { return nil }
        return event.pitches[pitch.index]
    }
    private var batterFrame: Int {
        ManagerBatterPresentation.frame(pitch: pitch, result: batterResult, reduced: reduceMotion, bunt: isBunt)
    }

    private var batterKey: String {
        PlayerMotionArt.cacheKey(role: .batter, appearance: batterAppearance, number: batterNumber,
                                 hand: batterHand, mirroredBatter: battingSide == .left)
            + (isBunt ? ":bunt" : "")
    }

    private var preparationKey: String {
        let defending = self.defending
        let fielders = DetailedFieldRules.names.map { position in
            (position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position])?.uuidString ?? ""
        }.joined(separator: ",")
        let individual = shownFielderOrder.map { ":\($0.playerID):\($0.position.rawValue):\($0.alignment.rawValue)" } ?? ""
        let bases = (event?.basesBefore ?? game.bases) + (event?.basesAfter ?? [])
        let runners = bases.map { $0?.uuidString ?? "" }.joined(separator: ",")
        return "\(game.fixture.id):\(event?.number ?? -1):\(managedTeamID):\(batterID):\(batterKey):\(fielders):\(runners):\(defensiveAlignment.rawValue)" + individual
    }

    private var watching: Bool { batterResult == .ball || batterResult == .calledStrike }
    private var usesBuntArt: Bool { isBunt && (reduceMotion || !watching) }

    private var ballReturn: PlateReturn? {
        PlateReturn.replay(event, pitch: pitch, reduced: reduceMotion)
    }

    private var strikeoutMotion: StrikeoutMotion? {
        guard !reduceMotion, stillFrameTime == nil, let event, let pitch, pitch.phase == .call,
              pitch.index == event.pitches.count - 1, PlateChange.regular(event) else { return nil }
        return StrikeoutMotion(age: elapsed)
    }

    private var receiveAge: Double? {
        guard !reduceMotion, let event else { return nil }
        if strikeoutMotion != nil { return elapsed }
        guard watching else { return nil }
        return pitch?.callAge(in: event)
    }

    private func preparationMotion(_ index: Int, cover: PitchSituation) -> FieldSpriteMotion {
        if index == 0, let pitch {
            if pitch.phase == .ready { return .init(facing: .south, stage: .windup, progress: pitch.localProgress) }
            if pitch.phase == .flight { return .init(facing: .south, stage: .followThrough, progress: pitch.localProgress) }
        }
        if index == 1 {
            if let motion = ballReturn?.catcher { return motion }
            if let age = receiveAge { return ManagerBatterPresentation.catcher(age: age) }
            if !reduceMotion, watching, pitch?.phase == .flight {
                return .init(facing: .north, stage: .catchBall, progress: 0.49 * (pitch?.localProgress ?? 0))
            }
            let p = pitch?.phase == .flight ? max(0, ((pitch?.localProgress ?? 0) - 0.8) / 0.2)
                : pitch?.phase == .call && batterResult != .foul ? 1 : 0
            return .init(facing: .north, stage: .catchBall, progress: p)
        }
        if index > 1, !reduceMotion, let pitch, pitch.phase == .ready || pitch.phase == .flight {
            let frame = FielderReadiness.pitchFrame(windup: pitch.phase == .ready ? cover.fieldPhase(pitch.localProgress) : 1,
                                                    flight: pitch.phase == .flight ? pitch.localProgress : 0)
            return FielderReadiness.preparing(index, frame: frame)
        }
        return .init(facing: .south, stage: .ready)
    }

    private func drawPreparedBatter(_ context: GraphicsContext, size: CGSize) {
        if !usesBuntArt, let readySwing {
            let form = InplayForm.batting(batterID.uuidString)
            let finish = InplayForm.battingFinish(batterID.uuidString)
            let take = currentTake
            let pose = take?.pose(left: battingSide == .left) ?? ManagerBatterPresentation.swing(pitch: pitch, result: batterResult,
                left: battingSide == .left, reduced: reduceMotion, form: form, finish: finish)
            let art = pose.index == 0 ? readySwing : HitRunArt.resolve(pose, appearance: batterAppearance,
                number: batterNumber, form: form, finish: finish) ?? readySwing
            if let wood = take?.wood(left: battingSide == .left, sideView: false) {
                var layer = context
                let rect = batterRect(in: size, stationary: true)
                layer.translateBy(x: rect.midX, y: rect.minY + rect.height * 133 / 144)
                layer.scaleBy(x: rect.width / 160, y: -rect.width / 160)
                layer.stroke(Path(wood), with: .color(.black), lineWidth: 7)
                layer.stroke(Path(wood), with: .color(.orange), lineWidth: 4)
            }
            art.pixels.draw(in: context, rect: batterRect(in: size))
            return
        }
        let frame = batterFrame
        guard batterFrames.indices.contains(frame) else { return }
        context.draw(Image(uiImage: batterFrames[frame]).interpolation(.none), in: batterRect(in: size))
    }

    private var currentTake: PlateTake? {
        ManagerBatterPresentation.take(event: event, pitch: pitch, left: battingSide == .left,
            reduced: reduceMotion, form: .batting(batterID.uuidString))
    }

    private func batterRect(in size: CGSize, stationary: Bool = false) -> CGRect {
        let stance = ManagerBatterPresentation.stance(for: battingSide)
        let foot = InplayFieldProjection.point(stance, size: size)
        if !usesBuntArt {
            let rect = HitRunArt.rect(foot: foot, scale: InplayFieldProjection.actorScale(stance, size: size))
            guard !stationary, readySwing != nil, let take = currentTake else { return rect }
            let step = take.stride * 71.5 * rect.width / 160
            return rect.offsetBy(dx: step, dy: -step * 0.52)
        }
        let edge = 44 * InplayFieldProjection.actorScale(stance, size: size)
        return CGRect(x: foot.x - edge * 0.5,
                      y: foot.y - edge * ManagerBatterPresentation.footY(frame: batterFrame) / 512,
                      width: edge, height: edge)
    }

    @ViewBuilder private var preparedBatterBounds: some View {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification"),
           showsBatter, preparedKey == preparationKey, (!usesBuntArt && readySwing != nil) || batterFrames.indices.contains(batterFrame) {
            // Match the prepared Canvas size and the enclosing ZStack's bottom-leading alignment, outside its AX leaf.
            GeometryReader { area in
                let rect = batterRect(in: area.size)
                Color.clear.frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityElement(children: .ignore).accessibilityLabel("타격자 표시 영역")
                    .accessibilityIdentifier("managerBatterSpriteBounds").accessibilityValue(batterMetadata)
                    .allowsHitTesting(false)
            }.allowsHitTesting(false)
        }
        #endif
    }

    /// Only the display path is interpolated; recorded pitch type/course are not available here.
    // Manager snapshots have no throwing-hand field. Retain the existing right-handed view.
    private func drawPitcher(_ context: GraphicsContext, point: FieldPoint, size: CGSize,
                             pitch: ManagerSpectatorPlayback.PitchFrame, art: FullBodyPitcherArt.FieldDelivery) -> CGPoint {
        let mound = InplayFieldProjection.point(point, size: size)
        let scale = InplayFieldProjection.actorScale(point, size: size)
        let rect = art.bounds(at: mound, scale: scale)
        let phase: Double
        switch pitch.phase {
        case .ready: phase = reduceMotion ? 0 : pitch.localProgress
        case .flight: phase = reduceMotion ? 1 : 1 + pitch.localProgress
        default: phase = (ballReturn?.age ?? 0) >= 0.44 ? 0 : 2
        }
        var layer = context
        layer.fill(Path(ellipseIn: CGRect(x: mound.x - 7 * scale, y: mound.y - scale, width: 14 * scale, height: 3 * scale)),
                   with: .color(.black.opacity(0.25)))
        if ownFielding {
            layer.stroke(Path(ellipseIn: CGRect(x: mound.x - 8 * scale, y: mound.y - 2 * scale, width: 16 * scale, height: 4 * scale)),
                         with: .color(GameTheme.gold), lineWidth: 1)
        }
        if let pass = ballReturn { layer.translateBy(x: 0, y: pass.give * 1.5 * scale) }
        layer.draw(Image(uiImage: art.image(at: phase)).interpolation(.none), in: rect)
        return art.origin(in: rect)
    }

    private func drawPitchBall(_ context: GraphicsContext, size: CGSize, progress: Double, releasePoint: CGPoint?) {
        let p = min(1, max(0, progress))
        let mound = DetailedFieldRules.positions[0]
        let release = InplayFieldProjection.point(mound, size: size)
        let origin = releasePoint ?? CGPoint(x: release.x, y: release.y - 16 * InplayFieldProjection.actorScale(mound, size: size))
        let finish = pitchContact(in: size)
        let point = CGPoint(x: origin.x + (finish.x - origin.x) * p,
                            y: origin.y + (finish.y - origin.y) * p)
        PixelBaseball.draw(in: context, at: point, diameter: max(5, size.width * 0.015))
    }

    private func pitchContact(in size: CGSize) -> CGPoint {
        if !isBunt, !reduceMotion, batterResult == .inPlay || batterResult == .foul {
            return HitRunArt.fieldContact(left: battingSide == .left, size: size)
        }
        let catcher = DetailedFieldRules.positions[1]
        let target = InplayFieldProjection.point(catcher, size: size)
        return CGPoint(x: target.x, y: target.y - 8 * InplayFieldProjection.actorScale(catcher, size: size))
    }

    private func foulSample(in size: CGSize) -> InplayFoulTrace.Sample? {
        guard let elapsed = pitch?.foulElapsed else { return nil }
        let point = pitchContact(in: size)
        let index = pitch?.index ?? 0
        let right = (battingSide == .left) != (index % 2 == 1)
        return InplayFoulTrace.sample(at: elapsed, from: CGPoint(x: point.x / size.width, y: point.y / size.height),
                                      towardRight: right, bunt: isBunt, reduced: InplayFoulTrace.reducedMotion(system: reduceMotion),
                                      variant: index, layout: fieldLayout)
    }

    private func fieldRequest(_ sample: FieldRasterArt.Sample, motion: FieldSpriteMotion,
                              teamOwn: Bool, own: Bool, number: Int, kind: String, colors: InplayColors) -> FieldRasterArt.Request {
        FieldRasterArt.Request(sample: sample, kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
            skin: colors.skin,
            hair: colors.hair,
            number: number, back: motion.facing.back && kind != "catcher",
            style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle, cut: colors.cut)
    }

    private func drawPreparedActor(_ context: GraphicsContext, point: FieldPoint, motion: FieldSpriteMotion, size: CGSize,
                                   teamOwn: Bool, own: Bool, number: Int, kind: String, colors: InplayColors) {
        guard let preparedFieldArt else { return }
        let shownMotion = InplayFieldProjection.motion(motion, at: point, size: size)
        let samples = FieldRasterArt.samples(shownMotion, kind: kind, left: false)
        guard samples.allSatisfy({ preparedFieldArt.images[fieldRequest($0, motion: shownMotion,
            teamOwn: teamOwn, own: own, number: number, kind: kind, colors: colors).key] != nil }) else { return }
        _ = FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
            scale: InplayFieldProjection.actorScale(point, size: size), motion: shownMotion, kind: kind,
            kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
            skin: colors.skin,
            hair: colors.hair, number: number,
            left: false, selected: own, out: false,
            style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle, prepared: preparedFieldArt, cut: colors.cut)
    }

    private func preparePitchArt() async {
        let key = preparationKey
        let includesBunt = isBunt
        let batting = self.batting, defending = self.defending, cast = self.cast
        let size = CGSize(width: max(1, width), height: max(1, width) / fieldLayout.aspectRatio)
        let pitcherArt: FullBodyPitcherArt.FieldDelivery?
        if let event, event.presentation != nil, !event.pitches.isEmpty, let pitcher = cast.defense["P"] {
            pitcherArt = await FullBodyPitcherArt.prepareField(appearance: pitcher.appearance,
                form: .pitching(pitcher.id), finish: InplayForm.pitchingFinish(pitcher.id))
        } else {
            pitcherArt = nil
        }
        guard !Task.isCancelled else { return }
        var requests: [String: FieldRasterArt.Request] = [:]
        func collect(point: FieldPoint, motion: FieldSpriteMotion, teamOwn: Bool, own: Bool, number: Int, kind: String, colors: InplayColors) {
            let shown = InplayFieldProjection.motion(motion, at: point, size: size)
            for sample in FieldRasterArt.samples(shown, kind: kind, left: false) {
                let request = fieldRequest(sample, motion: shown, teamOwn: teamOwn, own: own, number: number, kind: kind, colors: colors)
                requests[request.key] = request
            }
        }
        let positions = fielderPositions
        for index in positions.indices {
            let position = DetailedFieldRules.names[index]
            let id = position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position]
            let number = id.flatMap { defending.player($0)?.number } ?? index + 1
            let kind = index == 1 ? "catcher" : "fielder"
            let motions: [FieldSpriteMotion] = index == 0 && pitcherArt == nil
                ? [FieldSpriteMotion(facing: .south, stage: .ready)] + [0.0, 0.25, 0.5, 0.75, 1].flatMap { progress -> [FieldSpriteMotion] in
                    [FieldSpriteMotion(facing: .south, stage: .windup, progress: progress),
                     FieldSpriteMotion(facing: .south, stage: .followThrough, progress: progress)]
                }
                : index == 1 ? [0.0, 0.5, 1].map { FieldSpriteMotion(facing: .north, stage: .catchBall, progress: $0) }
                : [.init(facing: .south, stage: .ready)]
            let preparation = index < 2 ? [] : FielderReadiness.frames.map { FielderReadiness.preparing(index, frame: $0) }
            let receive = index == 1 ? [0.18, 0.39, 0.61].map { ManagerBatterPresentation.catcher(age: $0) } : []
            let returns = index == 1 ? PlateReturn.catcherFrames : []
            for motion in motions + preparation + receive + returns {
                collect(point: positions[index], motion: motion, teamOwn: ownFielding,
                        own: ownFielding && index == 0, number: number, kind: kind,
                        colors: InplayColors(cast.defense[position]?.appearance))
            }
        }
        for bases in [event?.basesBefore ?? game.bases, event?.basesAfter ?? game.bases] {
            for (index, id) in bases.enumerated() where id != nil {
                collect(point: DetailedFieldRules.bases[index + 1], motion: FieldSpriteAnimation.lead(at: index + 1),
                        teamOwn: !ownFielding, own: false, number: id.flatMap { batting.player($0)?.number } ?? index + 10, kind: "runner",
                          colors: InplayColors(id.flatMap { cast.runners[$0.uuidString]?.appearance }))
            }
        }
        let art = await FieldRasterArt.prepare(requests)
        guard !Task.isCancelled else { return }
        // A bunt instruction can still end on a watched pitch. Prepare both poses once per PA.
        let needsStance = !includesBunt || event?.pitches.contains { $0 == .ball || $0 == .calledStrike } == true
        let stance = !needsStance ? nil : HitRunArt.readySwing(left: battingSide == .left,
            appearance: batterAppearance, number: batterNumber, form: .batting(batterID.uuidString))
        let images: [UIImage]
        if !includesBunt, stance != nil { images = [] }
        else if let cached = Self.batterCache.object(forKey: batterKey as NSString) as? [UIImage] { images = cached }
        else {
            var prepared: [UIImage] = []
            for frame in 0..<(includesBunt ? 6 : 4) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                guard let image = PlayerMotionArt.image(role: .batter, frame: frame, appearance: batterAppearance,
                                                       number: batterNumber, hand: batterHand,
                                                       mirroredBatter: battingSide == .left) else { break }
                prepared.append(image)
            }
            images = prepared
            if images.count == 4 { Self.batterCache.setObject(images as NSArray, forKey: batterKey as NSString, cost: 4 * 512 * 512 * 4) }
        }
        guard !Task.isCancelled else { return }
        readySwing = stance
        preparedNext = OnDeckHitter.manager(team: batting, batter: batterID, away: half.isMultiple(of: 2))
        preparedPitcher = pitcherArt
        preparedFieldArt = art; batterFrames = images; preparedKey = key
        if let event { onPitchPreparationCompleted(event.number) }
    }

    @ViewBuilder private var batterVerification: some View {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") {
            Color.clear.frame(width: 1, height: 1).accessibilityElement(children: .ignore)
                .accessibilityLabel("타석 표시 검증")
                .accessibilityIdentifier("managerBatterPresentation")
                .accessibilityValue(batterMetadata)
                .allowsHitTesting(false)
        }
        #endif
    }

    private var batterMetadata: String {
        let stance = ManagerBatterPresentation.stance(for: battingSide)
        let values = ["fixtureID": game.fixture.id.uuidString, "eventNumber": String(event?.number ?? -1),
                      "half": String(half), "batterID": (event?.batterID ?? game.nextBatterID)?.uuidString ?? "",
                      "jerseyNumber": String(batterNumber),
                      "side": battingSide?.rawValue ?? "unrecorded", "visualHand": batterHand,
                      "stanceX": String(stance.x), "stanceY": String(stance.y), "frame": String(batterFrame),
                      "preparedKey": preparedKey, "preparationKey": preparationKey,
                      "mirrored": String(battingSide == .left), "pitchPhase": pitch?.phase.rawValue ?? "none",
                      "battingVisible": String(showsBatter)]
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Home-run coordinates were never part of the manager judgment. Reuse the existing
    /// fixed visual presentation without showing its computed distance as a measured statistic.
    private func homeRunField(_ event: ManagerMatchEvent) -> some View {
        let visual = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event, managedTeamID: managedTeamID)
        let time = progress * visual.duration
        let sprites = FieldReplaySprites(appearance: appearance, jerseyNumber: number,
                                        ownPosition: ownFielding ? "P" : nil, throwingHand: "right", ownTeamFielding: ownFielding, cast: cast)
        let size = fieldSize
        let ball = InplayReplay.homeRun(visual).ballPoint(time: time, size: size, leftIndex: nil,
            swingLeft: sprites.swingContact(reduced: reduceMotion))
        let fixed = reduceMotion || dimFlashingLights || ProcessInfo.processInfo.isLowPowerModeEnabled
        let transform = fixed ? .identity : cameraMode.homeRun(time: time, flight: visual.flight, size: size, ball: ball)
        let camera = InplayBoardCamera()
        let slot = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
        let crossing = !fixed && time <= visual.flight && slot?.insetBy(dx: -7, dy: -7).contains(ball) == true
        camera.update(transform, size: size, crossing: crossing)
        return Canvas { context, size in
                context.concatenate(transform)
                let board = InplayStadiumArt.draw(in: context, size: size, stadium: stadium)
                lightField(context, size: size)
                let actors = sprites.actors(visual, time: time, reduced: reduceMotion)
                for actor in actors.sorted(by: { $0.point.y > $1.point.y }) {
                    if sprites.drawHitRun(actor, in: context, size: size) { continue }
                    drawActor(context, point: actor.point, motion: actor.motion, size: size, teamOwn: actor.teamOwn,
                              own: actor.own, number: actor.number, kind: actor.kind, colors: actor.colors)
                }
                if stadiumOverlay == nil {
                    InplayStadiumArt.drawScore(time < visual.flight ? "IN PLAY" : "HOME RUN", in: context, size: size, board: board, homeRun: true)
                }
                if time <= visual.flight {
                    InplayBallLook.frame(.homeRun(visual), at: time, size: size, ball: ball, actors: actors,
                                         leftIndex: nil, swingLeft: sprites.swingContact(reduced: reduceMotion),
                                         reduced: fixed).draw(in: context, at: ball)
                }
            }
            .frame(height: max(1, width) / fieldLayout.aspectRatio)
            .accessibilityLabel(time < visual.flight ? "인플레이 · 타구 비행" : "홈런 · 저장된 득점 주자 베이스 일주")
            .accessibilityIdentifier("managerSpectatorCanvas")
            .overlay { stadiumOverlay.environment(camera) }
            .overlay {
                if let stage = ManagerSpectatorPlayback.homeRunStage(in: game, event: event, elapsed: elapsed), stage != .flight {
                    homeRunEvent(event, stage: stage, transform: transform)
                }
            }
    }

    private func homeRunEvent(_ event: ManagerMatchEvent, stage: HomeRunPresentation.Stage,
                              transform: CGAffineTransform) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let slot = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
                ?? CGRect(x: size.width * 0.3, y: 12, width: size.width * 0.4, height: 40)
            let board = InplayScoreboardLayout(size: size, slot: slot, row: min(boardRow, 36), largeText: typeSize.isAccessibilitySize)
            let frame = board.managerHomeRunBanner(in: size, slot: slot, compactCamera: boardExpanded ? nil : transform)
            let scored = ManagerSpectatorPlayback.visibleRuns(in: game, event: event, elapsed: elapsed)
            HStack(spacing: 6) {
                Text("HOME RUN").font(.system(size: min(19, frame.width * 0.078), weight: .black, design: .monospaced))
                    .foregroundStyle(GameTheme.gold)
                if let club = ClubIdentity.resolve(teamID: batting.teamID) {
                    Image(club.asset).resizable().interpolation(.none).scaledToFit()
                        .frame(width: 18, height: 18).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(batting.player(event.batterID).map { "#\($0.number) \($0.name)" } ?? "타자")
                        .font(.caption.bold())
                    Text(scored > 0 ? "홈인 \(scored)점 · " + stage.title : stage.title)
                        .font(.caption2.bold())
                }
                .foregroundStyle(GameTheme.paper)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, 6).frame(width: frame.width, height: frame.height)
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
                           teamOwn: Bool, own: Bool, number: Int, kind: String, colors: InplayColors) {
        _ = FieldRasterArt.draw(in: context, at: InplayFieldProjection.point(point, size: size),
                                scale: InplayFieldProjection.actorScale(point, size: size),
                                motion: InplayFieldProjection.motion(motion, at: point, size: size), kind: kind,
                                kit: teamOwn ? appearance.uniformColor : appearance.opponentUniformColor,
                                skin: colors.skin,
                                hair: colors.hair,
                                number: number, left: false, selected: own, out: false,
                                style: teamOwn ? appearance.uniformStyle : appearance.opponentUniformStyle, cut: colors.cut)
    }
}
