import SwiftUI
import UIKit

/// Read only the settled play and its own lineup. A missing face or a partial
/// historical record must never pull a substitute from the current inning.
struct InplayReaction: Equatable {
    enum Pose: Int, CaseIterable {
        case nod, fist, salute, homer, highFive, strikeout, frustration, reset, regroup, catchFist, gloves

        var backdrop: Int {
            switch self {
            case .nod, .fist, .salute: 0
            case .homer, .highFive: 1
            case .strikeout, .frustration: 2
            case .reset, .regroup: 3
            case .catchFist, .gloves: 4
            }
        }

        var teammateRow: Int? {
            switch self {
            case .salute: 11
            case .highFive: 12
            case .regroup: 13
            case .gloves: 14
            default: nil
            }
        }
    }

    let pose: Pose
    let player: InplayIdentity
    var partner: InplayIdentity? = nil
    var left = false
    enum Accent { case rally, walkOff, slam, battery }
    var accent: Accent?
    var supporting: [InplayIdentity] = []
    var closingScore: FinalBoard?
    var closingDefense: [String: InplayIdentity] = [:]

    static func strikeout(_ player: InplayIdentity, scoringPosition: Bool, left: Bool) -> Self {
        Self(pose: scoringPosition ? .frustration : .strikeout, player: player, left: left)
    }

    private static func hit(_ player: InplayIdentity, scoringPosition: Bool, rbi: Int,
                            deficit: Int?, runs: Int, scored: [InplayIdentity], lastHome: Bool) -> Self {
        if let deficit, deficit >= 0, rbi > 0, let mate = scored.last, player.id != mate.id {
            if lastHome && runs > deficit {
                return Self(pose: .highFive, player: player, partner: mate, accent: .walkOff,
                            supporting: Array(scored.dropLast().prefix(2)))
            }
            // Preserve the tie salute. Only crossing from behind gets the dugout response.
            if deficit > 0 && runs >= deficit {
                return Self(pose: .salute, player: player, partner: mate, accent: runs > deficit ? .rally : nil)
            }
        }
        return Self(pose: scoringPosition && rbi > 0 ? .fist : .nod, player: player)
    }

    private static func homer(_ player: InplayIdentity, decisive: Bool, loaded: Bool, scored: [InplayIdentity]) -> Self {
        if loaded, scored.count == 3, Set((scored + [player]).map(\.id)).count == 4 {
            return Self(pose: .highFive, player: player, partner: scored.last, accent: .slam,
                        supporting: Array(scored.dropLast()))
        }
        if decisive, let teammate = scored.last, teammate.id != player.id {
            return Self(pose: .highFive, player: player, partner: teammate)
        }
        return Self(pose: .homer, player: player)
    }

    static func homeRun(_ event: MatchHomeRun, cast: InplayCast) -> Self? {
        guard let id = event.batter.id, let player = cast.runners[id] else { return nil }
        let scored = event.before.reversed().compactMap { $0?.id.flatMap { cast.runners[$0] } }
        return homer(player, decisive: event.isGoAhead || event.isWalkOff, loaded: event.runs == 4, scored: scored)
    }

    static func field(_ play: MatchDetailedPlay, cast: InplayCast) -> Self? {
        guard play.pitchEvent == nil, play.runningEvent == nil, play.special == nil, play.appeal == nil,
              play.review?.ruling?.kind != .foul else { return nil }
        if play.misplay != nil || play.fly?.caught == true {
            return defense(play, cast: cast, final: play.review?.after?.completed == true)
        }
        guard play.hitBases > 0, let runner = play.runners.first(where: { $0.from == 0 }),
              !runner.out, (1...3).contains(runner.destination),
              let id = runner.profile.id, let batter = cast.runners[id] else { return nil }
        let away = play.half.isMultiple(of: 2)
        let row = cast.plate.flatMap { $0.half == play.half && $0.order == play.order && $0.batter == id ? $0 : nil }
        let before = play.review?.before
        let deficit = row.map { away ? $0.beforeHome - $0.beforeAway : $0.beforeAway - $0.beforeHome }
            ?? before.map { away ? $0.home - $0.away : $0.away - $0.home }
        let scorers = row?.scoring.map(\.id) ?? play.runners.filter { !$0.out && $0.from > 0 && $0.destination == 4 }
            .sorted { $0.arrival < $1.arrival }.prefix(play.runs).compactMap { $0.profile.id }
        let final = (row != nil && cast.lastPlate) || play.review?.after?.completed == true
        return hit(batter, scoringPosition: play.runners.contains { $0.from >= 2 }, rbi: play.rbi,
                   deficit: deficit, runs: scorers.count, scored: scorers.compactMap { cast.runners[$0] },
                   lastHome: final && !away && play.half >= 17)
    }

    private static func defense(_ play: MatchDetailedPlay, cast: InplayCast, final: Bool) -> Self? {
        func defender(_ index: Int) -> InplayIdentity? {
            guard DetailedFieldRules.names.indices.contains(index) else { return nil }
            return cast.defense[DetailedFieldRules.names[index]]
        }
        if let error = play.misplay, let player = defender(error.fielder) {
            if let other = defender(error.recoverer), player.id != other.id {
                return Self(pose: .regroup, player: player, partner: other)
            }
            return Self(pose: .reset, player: player)
        }
        guard BallparkMotion.greatCatch(play), let player = defender(play.fielder) else { return nil }
        if final {
            let nearest = play.fielders.indices.filter { $0 != play.fielder && $0 >= 2 && defender($0) != nil }
                .min { play.fielders[$0].lastDistance(to: play.landing) < play.fielders[$1].lastDistance(to: play.landing) }
            if let nearest, let teammate = defender(nearest), teammate.id != player.id {
                return Self(pose: .gloves, player: player, partner: teammate)
            }
        }
        return Self(pose: .catchFist, player: player)
    }

    @MainActor static func manager(_ game: ManagerMatchGame, event: ManagerMatchEvent) -> Self? {
        let away = event.half.isMultiple(of: 2)
        func lineup(_ team: ManagerMatchTeam) -> ManagerMatchTeam {
            game.effectiveTeam(teamID: team.teamID, atEventCount: event.number) ?? team
        }
        let cast = InplayCast.manager(game: game, event: event, batting: lineup(away ? game.away : game.home),
                                      defending: lineup(away ? game.home : game.away))
        let final = game.complete && event.number == game.events.count - 1
        let scoringPosition = event.basesBefore.dropFirst().contains { $0 != nil }
        guard let batter = cast.runners[event.batterID.uuidString] else { return nil }
        if event.outcome == .strikeout {
            return strikeout(batter, scoringPosition: scoringPosition, left: cast.batterLeft == true)
        }
        guard event.outcome.hitBases > 0 else {
            guard let play = event.presentation?.play else { return nil }
            return defense(play, cast: cast, final: final)
        }
        let deficit = game.events.prefix(event.number).reduce(0) {
            $0 + ($1.half.isMultiple(of: 2) == away ? -1 : 1) * $1.scored.count
        }
        let scored = event.scored.filter { $0 != event.batterID }.compactMap { cast.runners[$0.uuidString] }
        if event.outcome == .homeRun {
            let goAhead = deficit > 0 && event.scored.count > deficit
            let loaded = event.scored.count == 4 && event.scored.contains(event.batterID)
                && event.basesBefore.compactMap { $0 }.count == 3
            return homer(batter, decisive: goAhead || (final && !away), loaded: loaded, scored: scored)
        }
        // A walk-off clears every base at the winning touch, even for a credited hit.
        let walkOff = final && !away && event.half >= 17 && deficit >= 0 && event.scored.count > deficit
            && game.homeScore > game.awayScore
        guard event.basesAfter.contains(event.batterID) || walkOff else { return nil }
        return hit(batter, scoringPosition: scoringPosition, rbi: event.rbi, deficit: deficit,
                   runs: event.scored.count, scored: scored, lastHome: walkOff)
    }

    // Only a settled game can pick its winning battery. A walk-off keeps the hitting shot.
    @MainActor static func ending(_ game: ManagerMatchGame, event: ManagerMatchEvent) -> Self? {
        guard game.complete, game.homeScore != game.awayScore, event == game.events.last,
              event.presentation != nil else { return nil }
        let home = game.homeScore > game.awayScore
        guard !(home && event.half >= 17 && !event.half.isMultiple(of: 2) && !event.scored.isEmpty) else { return nil }
        func battery(_ home: Bool) -> [String: InplayIdentity] {
            guard let last = game.events.last(where: { $0.half.isMultiple(of: 2) == home }) else { return [:] }
            let team = home ? game.home : game.away
            guard let lineup = game.effectiveTeam(teamID: team.teamID, atEventCount: last.number) else { return [:] }
            return InplayCast.manager(game: game, event: last, batting: home ? game.away : game.home,
                                      defending: lineup).defense
        }
        let score = FinalBoard(awayID: game.away.teamID, homeID: game.home.teamID, away: game.awayScore, home: game.homeScore)
        return ending(winner: battery(home), other: battery(!home), score: score)
    }

    @MainActor static func ending(_ match: CareerMatch, own: PlayerAppearance, number: Int) -> Self? {
        guard match.completed, match.homeScore != match.awayScore, let trace = match.playerRecords?.plateTrace,
              let last = trace.last, last.home == match.homeScore, last.away == match.awayScore else { return nil }
        let home = match.homeScore > match.awayScore
        guard !(home && last.half >= 17 && last.battingHome && !last.scoring.isEmpty) else { return nil }
        func battery(_ home: Bool) -> [String: InplayIdentity] {
            guard let row = trace.last(where: { $0.battingHome != home }) else { return [:] }
            return InplayCast.career(match, half: row.half, order: row.order, runners: [], own: own, number: number).defense
        }
        guard let ledger = match.playerRecords else { return nil }
        let score = FinalBoard(awayID: ledger.away.teamID, homeID: ledger.home.teamID, away: match.awayScore, home: match.homeScore)
        return ending(winner: battery(home), other: battery(!home), score: score)
    }

    private static func ending(winner: [String: InplayIdentity], other: [String: InplayIdentity], score: FinalBoard) -> Self? {
        guard let pitcher = winner["P"], let catcher = winner["C"], pitcher.id != catcher.id else { return nil }
        return Self(pose: .highFive, player: pitcher, partner: catcher, accent: .battery,
                    supporting: [other["P"]].compactMap { $0 }, closingScore: score, closingDefense: winner)
    }

    // Use the existing call or the 0.6 s receipt. No extra playback clock or next-pitch delay.
    static func managerProgress(_ event: ManagerMatchEvent, elapsed: Double) -> Double? {
        guard let scene = event.presentation else { return nil }
        let strikeout = event.outcome == .strikeout
        guard strikeout || event.outcome.hitBases > 0 || scene.play?.fly?.caught == true else { return nil }
        let progress = strikeout ? (elapsed - 0.45) / 1.5 : (elapsed - scene.stopAt) / 0.58
        return progress > 0 && progress < 1 ? progress : nil
    }
}

private extension Array where Element == FieldNode {
    func lastDistance(to target: FieldPoint) -> Double {
        guard let point = last?.point else { return .infinity }
        return hypot(point.x - target.x, point.y - target.y)
    }
}

/// v02 cels share the running sprite's kit, skin, hair and number palette.
@MainActor enum ReactionArt {
    private static let sheet: [UInt8]? = {
        guard let image = source("reaction-poses-v1"), image.width == 2304, image.height == 2200,
              image.bitsPerPixel == 8, image.bytesPerRow == image.width,
              let data = image.dataProvider?.data, CFDataGetLength(data) == image.width * image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height))
    }()

    static let turf: [UIImage] = {
        guard let image = source("reaction-turf-v1") else { return [] }
        return (0..<5).compactMap { index in
            image.cropping(to: CGRect(x: 0, y: index * 250, width: 450, height: 250)).map { UIImage(cgImage: $0) }
        }
    }()

    private static func source(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MatchArt") else { return nil }
        return UIImage(contentsOfFile: url.path)?.cgImage
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()

    static func cel(_ player: InplayIdentity, row: Int, frame: Int, left: Bool = false) -> UIImage? {
        guard let sheet, (0..<15).contains(row), (0..<16).contains(frame) else { return nil }
        let look = player.appearance
        let colors = InplayColors(look)
        let number = player.number ?? -1
        let yIndex = row < 7 && (colors.cut ?? 0) >= 4 ? row + 15 : row
        let key = "\(yIndex)/\(frame)/\(left)/\(colors.key)/\(number)/\(look.uniformColor)/\(look.uniformStyle?.id ?? "")" as NSString
        if let image = cache.object(forKey: key) { return image }
        var palette = HitRunArt.makePalette(colors: colors, number: number, kit: look.uniformColor, style: look.uniformStyle)
        if left {
            // Mirror the plate, never the digits on the jersey.
            let original = palette
            for i in 0..<30 {
                let other = i < 15 ? 15 : 0
                palette[160 + i] = original[160 + other + (i % 15 / 3) * 3 + (2 - i % 3)]
            }
        }
        let start = yIndex * 100 * 2304 + frame * 144
        var pixels = [UInt32](repeating: 0, count: 14400)
        for y in 0..<100 {
            for x in 0..<144 { pixels[y * 144 + x] = palette[Int(sheet[start + y * 2304 + x])] }
        }
        return raster(pixels, width: 144, height: 100, key: key)
    }

    private static func raster(_ pixels: [UInt32], width: Int, height: Int, key: NSString) -> UIImage? {
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: data.count)
        return image
    }
}

/// Rows in the indexed v3 sheet. Feet are at (56,118) in each 112×128 cell.
/// Mirroring is applied to the body only. The scoreboard owns the jersey digits.
enum TransitionPose: Int, CaseIterable {
    case toss, receive, tap, catcherTap, salute, jog, catcherJog, runnerJog, fist, catcherSalute

    func row(for colors: InplayColors) -> Int {
        rawValue + ((colors.cut ?? 0) >= 4 ? Self.allCases.count : 0)
    }
}

private extension ReactionArt {
    static let transitions: [UInt8]? = {
        guard let image = source("transition-poses-v3"), image.width == 112 * 16,
              image.height == 128 * 2 * TransitionPose.allCases.count,
              image.bitsPerPixel == 8, image.bytesPerRow == image.width,
              let data = image.dataProvider?.data, CFDataGetLength(data) == image.width * image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height))
    }()

    static func transition(_ player: InplayIdentity, pose: TransitionPose, phase: Double) -> UIImage? {
        guard let transitions else { return nil }
        let look = player.appearance, colors = InplayColors(look)
        let row = pose.row(for: colors), tick = Int((min(1, max(0, phase)) * 15).rounded())
        let key = "transition/\(row)/\(tick)/\(colors.key)/\(look.uniformColor)/\(look.uniformStyle?.id ?? "")" as NSString
        if let image = cache.object(forKey: key) { return image }
        var palette = HitRunArt.makePalette(colors: colors, number: -1, kit: look.uniformColor, style: look.uniformStyle)
        for i in 0..<16 {
            let v = UInt32(6 + i * 5)
            palette[144 + i] = v | ((v + 2) << 8) | ((v + 15) << 16) | 0xff000000
        }
        let start = row * 128 * 1792 + tick * 112
        var pixels = [UInt32](repeating: 0, count: 112 * 128)
        for y in 0..<128 {
            for x in 0..<112 { pixels[y * 112 + x] = palette[Int(transitions[start + y * 1792 + x])] }
        }
        return raster(pixels, width: 112, height: 128, key: key)
    }
}

/// All positions belong to the cutaway. They never feed the pitch or the field simulation.
@MainActor private enum TransitionStage {
    static let ink = Color(hex: 0x091c2b)
    static let gold = Color(hex: 0xffcf72)
    static let mint = Color(hex: 0x85ead6)
    static let chalk = Color(hex: 0xfff4d9)

    nonisolated static func ease(_ time: Double, _ from: Double, _ to: Double) -> Double {
        let u = min(1, max(0, (time - from) / (to - from)))
        return u * u * (3 - 2 * u)
    }

    static func actor(_ context: GraphicsContext, _ player: InplayIdentity, _ pose: TransitionPose,
                      _ phase: Double, x: Double, y: Double, height: Double, left: Bool = false) {
        guard let image = ReactionArt.transition(player, pose: pose, phase: phase) else { return }
        var layer = context
        layer.translateBy(x: x, y: y)
        let unit = height / 112
        layer.scaleBy(x: left ? -unit : unit, y: unit)
        layer.fill(Path(ellipseIn: CGRect(x: -30, y: -3, width: 60, height: 8)), with: .color(.black.opacity(0.28)))
        layer.draw(Image(uiImage: image).interpolation(.none), in: CGRect(x: -56, y: -118, width: 112, height: 128))
    }

    // All wide stadiums share this 650 × 433⅓ field projection. The inset crops only the stands.
    static func field(_ context: GraphicsContext, size: CGSize, home: String, width: Double, focus: CGPoint) {
        guard let image = InplayStadiumArt.backgroundImage(for: StadiumIdentity(homeTeamID: home)) else { return }
        let unit = size.width / width
        let rect = CGRect(x: size.width / 2 - focus.x * unit, y: size.height / 2 - focus.y * unit,
                          width: 650 * unit, height: 650 * unit * 2 / 3)
        context.draw(Image(uiImage: image).interpolation(.none), in: rect)
    }
}

struct FinalBoard: Equatable {
    let awayID: String
    let homeID: String
    let away: Int
    let home: Int

    var winnerID: String? { away == home ? nil : away > home ? awayID : homeID }

    static func name(_ id: String, home: Bool) -> String {
        let name = ClubIdentity.resolve(teamID: id)?.name ?? CareerTeamDirectory.name(id)
        return name.isEmpty || name == id ? (home ? "홈팀" : "원정팀") : name
    }

    var result: String {
        guard let winnerID else { return "무승부" }
        return Self.name(winnerID, home: home > away) + " 승리"
    }
}

/// The last out badge, pitch caption and skip control use the lower strip of a live field.
/// The career result already has a dedicated short panel.
struct ClosingFormation {
    let size: CGSize
    let progress: Double

    static func panel(in field: CGSize) -> CGRect {
        let height = min(field.height, field.width * 0.47, 186)
        return CGRect(x: 0, y: (field.height - height) / 2, width: field.width, height: height)
    }

    var zoom: Double { TransitionStage.ease(progress, 0.36, 0.76) }
    var batteryHeight: Double { min(size.height * (0.86 - zoom * 0.31), size.width * 0.32) }
    var baseline: Double { size.height * 0.93 }

    // Reveal the back row as the camera opens. Leave headroom even during the first step.
    func teammate(_ lane: Int) -> (foot: CGPoint, height: Double, stride: Double) {
        let j = Double(lane)
        let run = TransitionStage.ease(progress, 0.34 + abs(j) * 0.025, 0.78 + abs(j) * 0.022)
        let x = size.width * (0.5 + j * (0.14 + 0.006 * (1 - run)))
        let arc = size.height * (0.30 + j * j * 0.038)
        let clearance = baseline - batteryHeight - 0.046 * size.height
        let y = (abs(lane) <= 1 ? min(arc, clearance) : arc) * (0.85 + 0.15 * run)
        return (CGPoint(x: x, y: y), min(y * 0.88, size.height * (0.26 + 0.041 * abs(j))), run)
    }
}

private struct ClosingShot: View {
    let score: FinalBoard
    let defense: [String: InplayIdentity]
    let progress: Double

    private func greeting(_ context: GraphicsContext, _ size: CGSize) {
        let cast = ClosingFormation(size: size, progress: progress)
        let arrive = TransitionStage.ease(progress, 0, 0.30)
        let salute = TransitionStage.ease(progress, 0.59, 1)
        TransitionStage.field(context, size: size, home: score.homeID, width: 111 + cast.zoom * 93,
                              focus: CGPoint(x: 325, y: 229))
        let positions = ["LF", "SS", "3B", "CF", "1B", "2B", "RF"]
        for (i, slot) in positions.enumerated() {
            guard let player = defense[slot] else { continue }
            let mate = cast.teammate(i - 3)
            let jogging = mate.stride < 0.95
            let phase = jogging ? (mate.stride * 1.6).truncatingRemainder(dividingBy: 1) : 0.56 * salute
            var layer = context
            layer.opacity = TransitionStage.ease(cast.zoom, 0.52, 0.86)
            guard layer.opacity > 0 else { continue }
            TransitionStage.actor(layer, player, jogging ? .jog : .salute, phase, x: mate.foot.x, y: mate.foot.y,
                                  height: mate.height, left: i > 3)
        }
        let tap = TransitionStage.ease(progress, 0.10, 0.69)
        for side in [-1.0, 1.0] {
            let catcher = side > 0
            guard let player = defense[catcher ? "C" : "P"] else { continue }
            let gap = (0.36 + (1 - arrive) * (catcher ? 0.64 : 0.14) + cast.zoom * 0.20) * cast.batteryHeight
            let pose: TransitionPose = progress < 0.66 ? (catcher ? .catcherTap : .tap) : (catcher ? .catcherSalute : .salute)
            TransitionStage.actor(context, player, pose, progress < 0.66 ? tap : salute * 0.56,
                                  x: size.width / 2 + gap * side, y: cast.baseline, height: cast.batteryHeight, left: catcher)
        }
    }

    private func club(_ home: Bool) -> some View {
        let id = home ? score.homeID : score.awayID
        return HStack(spacing: 4) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 22, height: 22)
            }
            Text(FinalBoard.name(id, home: home))
        }
        .font(ManagementPixelFont.font(14))
        .foregroundStyle(score.winnerID == id ? TransitionStage.gold : TransitionStage.chalk)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                club(false)
                Text("\(score.away) : \(score.home)").font(ManagementPixelFont.font(21))
                    .foregroundStyle(TransitionStage.chalk)
                club(true)
            }
            .padding(.horizontal, 6).frame(height: 30)
            Canvas { context, size in greeting(context, size) }.clipped()
            Text(score.result).font(ManagementPixelFont.font(16)).foregroundStyle(TransitionStage.gold)
                .frame(maxWidth: .infinity).frame(height: 23)
        }
        .lineLimit(1).minimumScaleFactor(0.62)
        .background(TransitionStage.ink)
        .overlay(Rectangle().strokeBorder(TransitionStage.gold.opacity(0.85)))
        .opacity(min(1, min(progress, 1 - progress) * 14))
    }
}

struct InplayReactionFrame: View {
    let reaction: InplayReaction
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { area in
            let n = reaction.pose.backdrop
            // Cover the full bat as well as the batter. Field receipts stay above the cut.
            let height = area.size.height * (n == 2 ? 0.78 : 0.495)
            let cel = min(15, max(0, Int(progress * 16)))
            let row = reaction.pose == .homer ? InplayReaction.Pose.fist.rawValue : reaction.pose.rawValue
            if !reduced, progress > 0, progress < 1, let score = reaction.closingScore {
                let panel = ClosingFormation.panel(in: area.size)
                ClosingShot(score: score, defense: reaction.closingDefense, progress: progress)
                    .frame(width: panel.width, height: panel.height)
                    .position(x: panel.midX, y: panel.midY)
            } else if !reduced, progress > 0, progress < 1, ReactionArt.turf.count == 5,
               let hero = ReactionArt.cel(reaction.player, row: row, frame: cel, left: reaction.left) {
                let mate = reaction.partner.flatMap { actor in
                    reaction.pose.teammateRow.flatMap { ReactionArt.cel(actor, row: $0, frame: cel) }
                }
                let others = reaction.supporting.enumerated().compactMap { index, person in
                    ReactionArt.cel(person, row: 11, frame: max(0, cel - 2 * index))
                }
                Canvas { context, size in
                    // Keep both ends of the bat and the teammate inside the narrow crop.
                    let unit = min(size.height / 250, size.width / 382)
                    let backdrop = Image(uiImage: ReactionArt.turf[n]).interpolation(.none)
                    let inset = (size.width - 450 * unit) / 2
                    let pan = n == 2 ? min(30 * unit, max(0, -inset)) : 0
                    let rect = CGRect(x: inset + pan, y: 0, width: 450 * unit, height: size.height)
                    let field = rect.union(CGRect(origin: .zero, size: size))
                    context.draw(backdrop, in: field)
                    if reaction.left {
                        // The batter and plate switch sides, the fence markings do not.
                        var wall = context
                        wall.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.16)))
                        wall.translateBy(x: size.width, y: 0)
                        wall.scaleBy(x: -1, y: 1)
                        wall.draw(backdrop, in: field)
                    }
                    if n == 4 || reaction.pose == .highFive || reaction.pose == .salute {
                        let w = min(size.width * 0.32, 136 * unit)
                        let team = reaction.player.appearance.uniformTeamID ?? ""
                        StandArt.frame(.flags, progress, team: team)?.draw(context,
                            in: CGRect(x: size.width - w, y: 0, width: w, height: w * 36 / 224))
                        StandArt.frame(.bench, progress, team: team)?.draw(context,
                            in: CGRect(x: 0, y: 0, width: w, height: w * 64 / 224))
                    }
                    let x = [204.0, 190, 200, 193, 193][n]
                    let y = [210.5, 205.5, 214.5, 211.5, 206.5][n]
                    func actor(_ image: UIImage, _ px: Double, _ py: Double, _ factor: Double) {
                        var layer = context
                        layer.translateBy(x: field.minX + field.width * x / 450 + (px - x) * unit, y: size.height * py / 250)
                        layer.scaleBy(x: factor * unit * 2.225, y: abs(factor) * unit * 2.225)
                        layer.fill(Path(ellipseIn: CGRect(x: -21, y: -3, width: 42, height: 6)), with: .color(.black.opacity(0.28)))
                        layer.draw(Image(uiImage: image).interpolation(.none), in: CGRect(x: -76, y: -92, width: 144, height: 100))
                    }
                    let step = sin(Double.pi * progress)
                    let greet = reaction.accent == .slam || reaction.accent == .walkOff
                    let arrive = min(1, progress / 0.37)
                    for (i, image) in others.enumerated() {
                        let side = i == 0 ? -1.0 : 1.0
                        let drift = (1 - arrive) * 21
                        actor(image, 225 + side * (158 + drift), 157 - step * 13, -side * 0.54)
                    }
                    if greet, let mate {
                        let stride = (1 - arrive) * 20
                        let lift = sin(Double.pi * min(1, max(0, (progress - 0.24) / 0.53)))
                        actor(mate, 283 + stride, 210 - 9 * lift, -0.83)
                        actor(hero, 165 - stride, 210 - 9 * lift, 0.83)
                    } else {
                        if let mate {
                            let rally = reaction.accent == .rally
                            actor(mate, x + [87.0, 80, 0, 94, 96][n] * 1.78,
                                  y + [6.0, 0, 0, -32, -32][n] - (rally ? 17 * step : 0),
                                  -[0.9, 1, 1, 0.84, 0.84][n])
                        }
                        actor(hero, x + (reaction.accent == .rally ? 14 * step : 0),
                              y - (reaction.pose == .homer ? 8 * step : 0), 1)
                    }
                }
                .frame(width: area.size.width, height: height)
                .clipped()
                .overlay(Rectangle().strokeBorder(Color(hex: 0x102a3f), lineWidth: 1))
                .scaleEffect(x: reaction.left ? -1 : 1, y: 1)
                .opacity(n == 2 ? 1 : min(1, min(progress, 1 - progress) * 10))
                .position(x: area.size.width / 2, y: area.size.height - height / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CareerReactionPlayback: View {
    let reaction: InplayReaction
    @State private var start = Date()

    var body: some View {
        TimelineView(.explicit((0...32).map { start.addingTimeInterval(Double($0) / 24) })) { tick in
            InplayReactionFrame(reaction: reaction, progress: tick.date.timeIntervalSince(start) / 1.3)
        }
        .allowsHitTesting(false)
    }
}

struct ManagerReactionPlayback: View {
    let game: ManagerMatchGame
    let event: ManagerMatchEvent
    let progress: Double
    var lastReceipt = false
    @State private var reaction: InplayReaction?

    var body: some View {
        Group {
            if let reaction {
                InplayReactionFrame(reaction: reaction, progress: progress)
            } else {
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .task(id: event.number) {
            let battery = lastReceipt ? InplayReaction.ending(game, event: event) : nil
            reaction = battery ?? (lastReceipt && event.outcome == .strikeout ? nil : .manager(game, event: event))
        }
    }
}

/// The receipt already owns its 2.1 s (career) or 2.0 s (spectator). Only sample it.
struct PlateChange {
    struct Hitter {
        let identity: InplayIdentity
        let name: String
        let side: ManagerBattingSide?
        // Legacy games use the right box but have no recorded side to announce.
        var left: Bool { side == .left }
    }

    enum Finish { case looking, swinging, neutral }

    let outgoing: InplayIdentity
    let left: Bool
    let finish: Finish
    let next: Hitter?
    let scoringPosition: Bool
    var opponentColor: Int?

    static let cut = 0.30
    static let handoff = 1.08
    static let frames = 176...271

    /// A single manual input can also settle several subsequent CPU appearances.
    static func successor(in trace: [MatchPlateTrace], start: Int, half: Int, order: Int,
                          atBoundary: () -> String?) -> String? {
        guard trace.indices.contains(start) else { return nil }
        let play = trace[start]
        guard play.half == half, play.order == order, !play.batter.isEmpty,
              play.afterHalf == half, play.afterOuts >= play.outsBefore, play.afterOuts < 3,
              play.result != "볼넷" || play.afterOuts == play.outsBefore,
              play.result != "삼진" || play.afterOuts == play.outsBefore + 1 else { return nil }
        if !trace.indices.contains(start + 1) { return atBoundary() }
        let row = trace[start + 1]
        guard row.half == half, row.order == order + 1, row.outsBefore == play.afterOuts else { return nil }
        return row.batter
    }

    @MainActor static func career(before: CareerMatch, after: CareerMatch, current: InplayIdentity,
                                  own: PlayerAppearance, number: Int, name: String) -> Self? {
        guard let result = after.lastManual, result.outcome == "삼진", result.pitchEventSequence == nil,
              let start = before.playerRecords?.plateTrace?.count, let records = after.playerRecords,
              let trace = records.plateTrace, trace.indices.contains(start) else { return nil }
        let action: Finish
        switch result.action {
        case "watch": action = .looking
        case "swing": action = .swinging
        case "pitch": action = .neutral
        default: return nil
        }
        let half = before.half, order = before.benchOrder
        let play = trace[start]
        guard play.half == half, play.order == order, play.result == "삼진", !play.batter.isEmpty else { return nil }
        let team = records.homeTeam(batting: half)
        // Auto-settle can already have moved to a different hitter or half.
        let outgoing = before.offense ? current : InplayIdentity.career(play.batter, teamID: team.teamID, away: before.isHome)
        let next = careerSuccessor(before: before, after: after, own: own, number: number, name: name)
        return Self(outgoing: outgoing, left: OpponentBatterSide.at(order: order) == .left,
                    finish: action, next: next, scoringPosition: before.bases.dropFirst().contains(true),
                    opponentColor: before.offense ? nil : own.opponentUniformColor)
    }

    @MainActor static func careerSuccessor(before: CareerMatch, after: CareerMatch, own: PlayerAppearance,
                                           number: Int, name: String) -> Hitter? {
        guard let start = before.playerRecords?.plateTrace?.count, let records = after.playerRecords,
              let trace = records.plateTrace, trace.indices.contains(start) else { return nil }
        let half = before.half, order = before.benchOrder
        let play = trace[start]
        let team = records.homeTeam(batting: half)
        let nextID = successor(in: trace, start: start, half: half, order: order) {
            guard !after.completed, after.half == half, after.benchOrder == order + 1,
                  team.lineup.count == 9, !team.pitching.isEmpty else { return nil }
            return team.batterID(order: order + 1, relief: after.currentPitcherIndex(home: !half.isMultiple(of: 2)) > 0)
        }
        return nextID.flatMap { id -> Hitter? in
            guard !id.isEmpty, id != play.batter else { return nil }
            let athlete: InplayIdentity
            if id == records.careerID.uuidString {
                athlete = .init(id: id, appearance: own, number: number)
            } else if before.offense {
                athlete = .teammate(id, wearing: own)
            } else {
                athlete = .career(id, teamID: team.teamID, away: half.isMultiple(of: 2))
            }
            let displayName = before.offense ? after.benchName(id, careerName: name) : InplayIdentity.opponentName(id, in: before)
            return Hitter(identity: athlete, name: displayName,
                          side: OpponentBatterSide.at(order: order + 1) == .left ? .left : .right)
        }
    }

    static func regular(_ event: ManagerMatchEvent) -> Bool {
        event.outcome == .strikeout && event.presentation != nil && event.presentation?.play == nil
            && (event.pitches.last == .calledStrike || event.pitches.last == .swingingStrike)
    }

    @MainActor static func manager(_ game: ManagerMatchGame, event: ManagerMatchEvent) -> Self? {
        guard regular(event), game.events.indices.contains(event.number) else { return nil }
        let away = event.half.isMultiple(of: 2)
        let team = away ? game.away : game.home
        guard let batter = team.player(event.batterID) else { return nil }
        let finish: Finish
        if event.pitches.last == .calledStrike {
            finish = .looking
        } else {
            finish = event.tactics?.attack == .bunt ? .neutral : .swinging
        }
        return Self(outgoing: .manager(batter, away: away), left: team.battingSides?[event.batterID.uuidString] == .left,
                    finish: finish,
                    next: managerSuccessor(game, event: event), scoringPosition: event.basesBefore.dropFirst().contains { $0 != nil })
    }

    @MainActor static func managerSuccessor(_ game: ManagerMatchGame, event: ManagerMatchEvent) -> Hitter? {
        guard game.events.indices.contains(event.number), game.events[event.number].batterID == event.batterID else { return nil }
        let away = event.half.isMultiple(of: 2)
        let team = away ? game.away : game.home
        let following = event.number + 1
        guard event.outsBefore + event.outsAdded < 3 else { return nil }
        let id: UUID
        if game.events.indices.contains(following) {
            let recorded = game.events[following]
            guard recorded.half == event.half else { return nil }
            id = recorded.batterID
        } else {
            guard !game.complete, game.half == event.half, let current = game.nextBatterID else { return nil }
            id = current
        }
        guard id != event.batterID, let player = team.player(id) else { return nil }
        return Hitter(identity: .manager(player, away: away), name: player.name,
                      side: team.battingSides?[id.uuidString])
    }

    struct Pose {
        let identity: InplayIdentity
        let frame: HitRunFrame
        let travel: Double
        let opacity: Double
    }

    func pose(at age: Double) -> Pose? {
        guard age >= Self.cut else { return nil }
        let arriving = age >= Self.handoff
        let phase: Double
        let actor: InplayIdentity
        let side: Bool
        let strip: Int
        if arriving {
            guard let next else { return nil }
            actor = next.identity
            side = next.left
            let form = InplayForm.batting(actor.id)
            strip = form == .loaded ? 3 : 2
            phase = min(1, (age - Self.handoff) / (form == .compact ? 0.78 : 0.88))
        } else {
            actor = outgoing
            side = left
            strip = finish == .swinging ? 1 : 0
            let delay = scoringPosition ? 0.065 : 0
            let t = max(0, (age - Self.cut - delay) / (Self.handoff - Self.cut - delay))
            phase = finish == .neutral ? 0.22 + t * 0.78 : t
        }
        let frame = HitRunFrame(left: side, index: Self.frames.lowerBound + strip * 24 + Int((phase * 23).rounded()))
        let stride = arriving ? max(0, 1 - phase * 2.63 / 1.49) : max(0, (phase * 2.32 - 0.82) / 1.5)
        return Pose(identity: actor, frame: frame, travel: stride, opacity: min(1, max(0, (1 - stride) * 4)))
    }
}

/// One close-up for both cameras. A decision and a replay sample identical poses.
struct PlateChangeFrame: View {
    let change: PlateChange
    let age: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    let catcher: PlateCatcherArt?

    var body: some View {
        GeometryReader { area in
            if !reduced, age >= PlateChange.cut, ReactionArt.turf.count == 5 {
                let height = min(area.size.height * 0.78, area.size.width * 0.76)
                let pose = change.pose(at: age)
                let sprite = pose.flatMap { pose in
                    let look = pose.identity.appearance
                    return HitRunArt.resolve(pose.frame, colors: InplayColors(look), number: pose.identity.number ?? -1,
                                             kit: change.opponentColor ?? look.uniformColor, style: look.uniformStyle)?.image
                }
                Canvas { context, size in
                    let w = size.width, h = size.height
                    // Centre the plate in this crop so a change of side never flips the field.
                    let field = CGRect(x: -w * 66 / 382, y: 0, width: w * 450 / 382, height: h)
                    context.draw(Image(uiImage: ReactionArt.turf[2]).interpolation(.none), in: field)
                    if let pose, let sprite {
                        let scale = min(w / 224, h / 126)
                        let sign: CGFloat = pose.frame.left ? -1 : 1
                        let x = w * 0.5 - sign * (w * 0.228 + 63 * scale * pose.travel)
                        let y = h * 0.866
                        var actor = context
                        actor.opacity = pose.opacity
                        actor.fill(Path(ellipseIn: CGRect(x: x - scale * 22, y: y - scale * 3,
                                                        width: scale * 44, height: scale * 7)), with: .color(.black.opacity(0.31)))
                        actor.draw(Image(uiImage: sprite).interpolation(.none),
                                   in: CGRect(x: x - (80 - sign * 10) * scale, y: y - 133 * scale,
                                              width: 160 * scale, height: 144 * scale))
                    }
                    if change.next == nil || age < 0.77, let catcher {
                        var call = context
                        call.opacity = change.next == nil ? 1 : min(1, (0.77 - age) / 0.10)
                        let edge = min(w * 0.35, h * 0.53)
                        let center = w * (change.left ? 0.24 : 0.76)
                        let motion = StrikeoutMotion(age: age)
                        let umpire = CGRect(x: center - edge / 2, y: h * 0.20, width: edge, height: edge)
                        BallparkArt.draw(.plate, motion.signal, in: call, rect: motion.umpireRect(umpire))
                        let body = CGRect(x: center - edge * 0.34, y: h * 0.20 + edge * 0.64,
                                          width: edge * 0.68, height: edge * 0.68)
                        let pose = motion.gather < 0.72 ? catcher.received : catcher.body
                        call.draw(Image(uiImage: pose).interpolation(.none), in: body)
                        let glove = motion.mittCenter(in: body)
                        let radius = edge * 0.13
                        call.translateBy(x: glove.x, y: glove.y)
                        call.rotate(by: .radians(motion.mittTilt))
                        call.draw(Image(uiImage: catcher.closedMitt).interpolation(.none),
                                  in: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius))
                    }
                }
                .frame(width: area.size.width, height: height)
                .clipped()
                .overlay(alignment: .top) {
                    if let next = change.next, age >= 0.91 {
                        let jersey = next.identity.number.map { "#\($0) " } ?? ""
                        HStack(spacing: 9) {
                            Text("다음 타자").foregroundStyle(Color(hex: 0xffcf69))
                            Text(jersey + next.name).fontWeight(.bold)
                            if let side = next.side {
                                Text(side == .left ? "좌타" : "우타").foregroundStyle(Color(hex: 0x91e4d3))
                            }
                        }
                        .font(.subheadline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.66)
                        .padding(.horizontal, 6)
                        .frame(width: area.size.width, height: height * 0.166)
                        .background(Color(hex: 0x102a3f))
                    }
                }
                .position(x: area.size.width / 2, y: area.size.height - height / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The optional animation must never displace the count, names or the field.
struct FoulReceiptRow<Label: View, Preview: View>: View {
    let label: Label
    @ViewBuilder var preview: () -> Preview

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label
                preview().frame(height: 0)
            }
            label
        }
    }
}

/// A scorebug inset on the existing receipt. It never advances the lineup or the pitch clock.
struct PlatePreview: View {
    enum Kind { case next, reset }
    let hitter: PlateChange.Hitter
    let kind: Kind
    let age: Double

    init(hitter: PlateChange.Hitter, kind: Kind, age: Double) {
        self.hitter = hitter
        self.kind = kind
        self.age = age
    }

    static func spectator(_ game: ManagerMatchGame, event: ManagerMatchEvent,
                          pitch: ManagerSpectatorPlayback.PitchFrame, receipt: Double) -> Self? {
        guard event.presentation != nil, event.pitches.indices.contains(pitch.index) else { return nil }
        if pitch.phase == .call, event.pitches[pitch.index] == .foul,
           pitch.index + 1 < event.pitches.count, event.tactics?.attack != .bunt, let elapsed = pitch.foulElapsed,
           elapsed >= InplayFoulTrace.duration, elapsed < InplayFoulTrace.duration + InplayFoulTrace.hold {
            let away = event.half.isMultiple(of: 2)
            let team = away ? game.away : game.home
            guard let batter = team.player(event.batterID) else { return nil }
            let hitter = PlateChange.Hitter(identity: .manager(batter, away: away), name: batter.name,
                                             side: team.battingSides?[event.batterID.uuidString])
            return Self(hitter: hitter, kind: .reset, age: elapsed - InplayFoulTrace.duration)
        }
        guard pitch.phase == .finished, receipt >= 0, receipt < 0.60, event.outcome != .strikeout,
              let next = PlateChange.managerSuccessor(game, event: event) else { return nil }
        return Self(hitter: next, kind: .next, age: receipt)
    }

    private var progress: Double { min(1, max(0, age / (kind == .next ? 0.52 : 0.62))) }

    var pose: HitRunFrame {
        if kind == .reset {
            // Re-grip with both feet already in the box. Do not replay the contact.
            return PlateTake(rear: 12 + Int((10 * progress).rounded()), side: 0).pose(left: hitter.left)
        }
        let row = InplayForm.batting(hitter.identity.id) == .loaded ? 3 : 2
        return HitRunFrame(left: hitter.left, index: PlateChange.frames.lowerBound + row * 24 + Int((23 * progress).rounded()))
    }

    private var title: String {
        if kind == .reset { return "파울" }
        return "다음 타자"
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width * 0.61, 242)
            let height = min(proxy.size.height * 0.24, width * 0.41)
            card.frame(width: width, height: height)
                .position(x: proxy.size.width - width / 2 - 6, y: height / 2 + 6)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // Both foul footers mount the card directly, without mounting the overlay.
    var card: some View { Card(preview: self) }

    private struct Card: View {
        let preview: PlatePreview
        @Environment(\.accessibilityReduceMotion) private var reduced

        var body: some View {
            preview.content(reduced: reduced)
        }
    }

    private func content(reduced: Bool) -> some View {
        GeometryReader { proxy in
            let time = kind == .next ? 0.60 : InplayFoulTrace.hold
            if !reduced, age >= 0, age < time, ReactionArt.turf.count == 5 {
                let look = hitter.identity.appearance
                let width = proxy.size.width
                let height = proxy.size.height
                if let art = HitRunArt.resolve(pose, colors: InplayColors(look), number: hitter.identity.number ?? -1,
                                               kit: look.uniformColor, style: look.uniformStyle)?.image {
                    HStack(spacing: 0) {
                        Canvas { context, size in
                            let w = size.width, h = size.height
                            context.draw(Image(uiImage: ReactionArt.turf[2]).interpolation(.none),
                                         in: CGRect(x: -0.37 * w, y: 0, width: 1.85 * w, height: h))
                            let step = kind == .next ? max(0, 1 - progress * 1.85) : 0
                            let x = w * 0.5 + (hitter.left ? 1 : -1) * h * (0.06 + 0.29 * step)
                            let actor = context
                            actor.fill(Path(ellipseIn: CGRect(x: x - h * 0.17, y: h * 0.87, width: h * 0.34, height: h * 0.06)),
                                       with: .color(.black.opacity(0.35)))
                            actor.draw(Image(uiImage: art).interpolation(.none),
                                       in: CGRect(x: x - h * (hitter.left ? 0.64 : 0.50), y: -h * 0.05,
                                                  width: h * 1.14, height: h * 1.03))
                        }
                        .frame(width: height * 1.13, height: height).clipped()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.caption.bold()).foregroundStyle(Color(hex: 0xffcf69))
                            Text(kind == .reset ? "타격 준비" : hitter.name).font(.subheadline.bold()).foregroundStyle(.white)
                        }
                        .lineLimit(1).minimumScaleFactor(0.65).padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: width, height: height)
                    .background(Color(hex: 0x102a3f))
                    .overlay(Rectangle().strokeBorder(Color(hex: 0xe1bf74), lineWidth: 1))
                    .opacity(min(1, age * 18, (time - age) * 18))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CareerPlatePreview: View {
    let hitter: PlateChange.Hitter
    @State private var start = Date()
    var body: some View {
        TimelineView(.explicit((0...19).map { start.addingTimeInterval(Double($0) / 30) })) { tick in
            PlatePreview(hitter: hitter, kind: .next, age: tick.date.timeIntervalSince(start))
        }
        .allowsHitTesting(false)
    }
}

/// Scores and fielders belong to the instant of the third out, even when a
/// restored career has already auto-played several more plate appearances.
struct InningTurn {
    let half: Int
    let runs: Int
    let away: Int
    let home: Int
    let nextTeam: String
    let homeID: String
    let defense: [String: InplayIdentity]
    var nextCaption: String {
        let next = half + 1
        return "\(next / 2 + 1)회 \(next.isMultiple(of: 2) ? "초" : "말") · \(nextTeam) 공격"
    }
    let defender: InplayIdentity?
    let partner: InplayIdentity?

    static func interval(_ trace: [MatchPlateTrace], start: Int, liveHalf: Int, complete: Bool) -> (MatchPlateTrace, Int)? {
        guard trace.indices.contains(start) else { return nil }
        let row = trace[start]
        guard row.afterHalf == row.half + 1, row.afterOuts == 0 else { return nil }
        if trace.indices.contains(start + 1) {
            guard trace[start + 1].half == row.afterHalf else { return nil }
        } else if complete || liveHalf != row.afterHalf { return nil }
        guard let first = trace[...start].first(where: { $0.half == row.half }) else { return nil }
        return (row, row.half.isMultiple(of: 2) ? row.away - first.beforeAway : row.home - first.beforeHome)
    }

    @MainActor static func career(before: CareerMatch, after: CareerMatch, play: MatchDetailedPlay?,
                                  own: PlayerAppearance, number: Int) -> Self? {
        guard let start = before.playerRecords?.plateTrace?.count, let records = after.playerRecords,
              let trace = records.plateTrace,
              let (row, runs) = interval(trace, start: start, liveHalf: after.half, complete: after.completed),
              row.half == before.half, row.order == before.benchOrder,
              play == nil ? row.result == "삼진" : (play?.half == row.half && play?.order == row.order) else { return nil }
        let cast = InplayCast.career(after, half: row.half, order: row.order, runners: [], own: own, number: number)
        let key = play.flatMap { DetailedFieldRules.names.indices.contains($0.fielder) ? DetailedFieldRules.names[$0.fielder] : nil } ?? "P"
        let club = records.homeTeam(batting: row.afterHalf).teamID
        return Self(half: row.half, runs: runs, away: row.away, home: row.home,
                    nextTeam: teamName(club, half: row.half), homeID: records.home.teamID,
                    defense: cast.defense, defender: cast.defense[key],
                    partner: cast.defense[key == "P" ? "C" : "P"])
    }

    @MainActor static func spectator(_ game: ManagerMatchGame, event: ManagerMatchEvent) -> Self? {
        let n = event.number
        guard event.presentation != nil, event.outsBefore + event.outsAdded == 3,
              game.events.indices.contains(n), game.events[n] == event else { return nil }
        if game.events.indices.contains(n + 1) {
            guard game.events[n + 1].half == event.half + 1 else { return nil }
        } else if game.complete || game.half != event.half + 1 { return nil }
        let awayFields = !event.half.isMultiple(of: 2)
        let team = awayFields ? game.away : game.home
        var home = 0, away = 0, runs = 0
        for item in game.events[...n] {
            if item.half.isMultiple(of: 2) { away += item.scored.count } else { home += item.scored.count }
            if item.half == event.half { runs += item.scored.count }
        }
        let defense = game.effectiveTeam(teamID: team.teamID, atEventCount: n) ?? team
        var lineup = [String: InplayIdentity]()
        for position in DetailedFieldRules.names {
            let id = position == "P" ? event.pitcherID : defense.lineup.defense[position]
            if let id, let player = defense.player(id) { lineup[position] = .manager(player, away: awayFields) }
        }
        let id = event.fielderID ?? event.pitcherID
        let other = id == event.pitcherID ? defense.lineup.defense["C"] : event.pitcherID
        return Self(half: event.half, runs: runs, away: away, home: home,
                    nextTeam: teamName(team.teamID, half: event.half), homeID: game.home.teamID, defense: lineup,
                    defender: defense.player(id).map { .manager($0, away: awayFields) },
                    partner: other.flatMap { defense.player($0) }.map { .manager($0, away: awayFields) })
    }

    @MainActor private static func teamName(_ id: String, half: Int) -> String {
        FinalBoard.name(id, home: half.isMultiple(of: 2))
    }
}

struct InningTurnFrame: View {
    let turn: InningTurn
    let age: Double
    @Environment(\.accessibilityReduceMotion) private var reduced

    @ScaledMetric(relativeTo: .caption2) private var scoreboardRow: CGFloat = 22

    static func panelTop(in field: CGSize, homeID: String, row: CGFloat) -> CGFloat {
        // A portrait field includes the live scoreboard. A short result panel is already separate.
        guard field.height > field.width else { return 6 }
        let stadium = StadiumIdentity(homeTeamID: homeID)
        let slot = InplayStadiumArt.scoreboard(stadium, in: field)?.frame
            ?? CGRect(x: field.width * 0.3, y: 12, width: field.width * 0.4, height: 40)
        let expanded = InplayScoreboardLayout(size: field, slot: slot, row: min(row, 36), largeText: false)
        return max(slot.maxY, expanded.table.maxY) + 6
    }

    private func diamond(_ context: GraphicsContext, _ size: CGSize) {
        let width = size.width
        let unit = width / 650
        let mirror = turn.half.isMultiple(of: 2) ? 1.0 : -1.0
        TransitionStage.field(context, size: size, home: turn.homeID, width: 650, focus: CGPoint(x: 325, y: 233))
        // Stagger the first two steps toward the dugout. Each row has its own return lane.
        let spots: [(String, Double, Double)] = [
            ("CF",325,141), ("LF",133,164), ("RF",506,162), ("SS",228,197), ("2B",422,197),
            ("3B",161,240), ("1B",485,240)
        ]
        for (i, spot) in spots.enumerated() {
            guard let athlete = turn.defense[spot.0] else { continue }
            let delay = i < 3 ? 0.09 + 0.025 * Double(i) : Double(i % 3) * 0.032
            let step = TransitionStage.ease(age, delay, 0.63)
            let height = (51 + (spot.2 - 140) * 0.091) * unit
            let x = (spot.1 + mirror * step * 65) * unit
            let y = size.height / 2 + (spot.2 - 233 + step * 44) * unit
            let phase = (step * 1.5 + Double(i % 3) / 3).truncatingRemainder(dividingBy: 1)
            TransitionStage.actor(context, athlete, step == 0 ? .tap : .jog, step == 0 ? 0 : phase,
                                  x: x, y: y, height: height, left: mirror < 0)
        }

        // The battery meets at the mound, then joins the other seven players.
        let tap = TransitionStage.ease(age, 0, 0.29)
        let step = TransitionStage.ease(age, 0.23, 0.62)
        for side in [-1.0, 1.0] {
            let catcher = side > 0
            guard let athlete = turn.defense[catcher ? "C" : "P"] else { continue }
            let x = (325 + side * (26 + step * 8) + mirror * step * 121) * unit
            let y = size.height / 2 + (35 + step * (catcher ? 84 : 66)) * unit
            let greeting: TransitionPose = catcher ? .catcherTap : .tap
            let jog: TransitionPose = catcher ? .catcherJog : .jog
            let walking = age > 0.26
            TransitionStage.actor(context, athlete, walking ? jog : greeting,
                                  walking ? (step * 1.55).truncatingRemainder(dividingBy: 1) : tap,
                                  x: x, y: y, height: unit * 72, left: walking ? mirror < 0 : catcher)
        }
    }

    private var board: some View {
        VStack(spacing: 4) {
            HStack {
                Text("\(turn.half / 2 + 1)회 \(turn.half.isMultiple(of: 2) ? "초" : "말") 종료")
                Spacer(minLength: 4)
                Text("\(turn.runs)득점")
            }
            .font(ManagementPixelFont.font(13)).foregroundStyle(TransitionStage.gold)
            HStack(spacing: 4) {
                Text("원정")
                Text("\(turn.away)").font(ManagementPixelFont.font(23))
                Text(" : ").foregroundStyle(TransitionStage.gold)
                Text("\(turn.home)").font(ManagementPixelFont.font(23))
                Text("홈")
            }
            .font(ManagementPixelFont.font(12)).foregroundStyle(TransitionStage.chalk)
            Rectangle().fill(TransitionStage.mint.opacity(0.35)).frame(height: 1)
            Text(turn.nextCaption).foregroundStyle(TransitionStage.mint)
                .font(ManagementPixelFont.font(14))
        }
        .lineLimit(1).minimumScaleFactor(0.58).padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var body: some View {
        GeometryReader { area in
            if !reduced, age >= 0, age < 0.60 {
                let width = max(1, min(area.size.width - 12, 390))
                let top = Self.panelTop(in: area.size, homeID: turn.homeID, row: scoreboardRow)
                let height = min(109, area.size.height * 0.56, width * 0.26)
                HStack(spacing: 0) {
                    Canvas { context, size in diamond(context, size) }
                        .frame(width: width * 0.52).clipped()
                    board
                }
                .frame(width: width, height: height)
                .background(TransitionStage.ink)
                .overlay(Rectangle().strokeBorder(TransitionStage.gold.opacity(0.85)))
                .opacity(min(1, age * 24, (0.60 - age) * 18))
                .position(x: area.size.width / 2, y: top + height / 2)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct CareerInningTurn: View {
    let turn: InningTurn
    @State private var start = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            InningTurnFrame(turn: turn, age: tick.date.timeIntervalSince(start))
        }
    }
}

/// The slot is identified by the committed change, never by the currently highlighted candidate.
struct RecordedExchange: Identifiable {
    let id: String
    let role: MatchBenchRole
    let location: String
    let outgoing: InplayIdentity
    let incoming: InplayIdentity
    let former: String
    let replacement: String
    let homeID: String
    let base: Int?
    let fieldSlot: FieldPosition?

    @MainActor static func manager(_ game: ManagerMatchGame, at count: Int, half: Int,
                                   pitcher: Bool, command: UUID? = nil) -> Self? {
        guard (0...game.events.count).contains(count) else { return nil }
        if count == game.events.count {
            guard !game.complete, half == game.half else { return nil }
        } else if game.events[count].half != half { return nil }
        let club: String, from: UUID, to: UUID, key: String, position: String
        let role: MatchBenchRole
        var runnerBase: Int?
        var fieldSlot: FieldPosition?
        if pitcher {
            guard let row = game.pitching?.changes.last(where: { $0.eventCount == count && $0.half == half }) else { return nil }
            if count < game.events.count, game.events[count].pitcherID != row.incomingID { return nil }
            club = row.teamID; from = row.outgoingID; to = row.incomingID
            key = "P/\(count)/\(to)"; role = .relief; position = "마운드"
        } else {
            guard let row = game.battingChanges?.changes.last(where: {
                $0.eventCount == count && (command == nil || $0.commandID == command)
            }), row.half == nil || row.half == half else { return nil }
            club = row.teamID; from = row.outgoingID; to = row.incomingID
            key = row.commandID.uuidString
            switch row.target {
            case .runner(let base):
                guard (1...3).contains(base) else { return nil }
                runnerBase = base
                position = "\(base)루"; role = .pinchRun
            case .defense(let slot):
                fieldSlot = slot
                position = slot.label; role = .defense
            case nil: position = "\(row.orderIndex + 1)번 타순"; role = .pinchHit
            }
        }
        let fields = role == .relief || role == .defense
        let away = half.isMultiple(of: 2) != fields
        guard from != to, club == (away ? game.away.teamID : game.home.teamID),
              let team = game.team(club), let old = team.player(from), let new = team.player(to) else { return nil }
        return Self(id: key, role: role, location: position,
                    outgoing: .manager(old, away: away), incoming: .manager(new, away: away),
                    former: old.name, replacement: new.name,
                    homeID: game.home.teamID, base: runnerBase, fieldSlot: fieldSlot)
    }

    @MainActor static func career(_ game: CareerMatch, previous: [MatchBenchChange],
                                  own: PlayerAppearance, number: Int, name: String) -> Self? {
        guard !game.completed, let ledger = game.playerRecords, let rows = game.bench?.changes,
              rows.count > previous.count, rows.starts(with: previous), let row = rows.last,
              row.half == game.half, row.order == game.benchOrder, row.incoming != row.outgoing else { return nil }
        let team = row.home ? ledger.home : ledger.away
        let position: String
        switch row.role {
        case .relief:
            guard team.pitching.contains(where: { $0.id == row.outgoing }),
                  team.pitching.contains(where: { $0.id == row.incoming }) else { return nil }
            position = "마운드"
        case .pinchRun:
            guard let base = row.base, (1...3).contains(base) else { return nil }
            position = "\(base)루"
        case .pinchHit: position = "\(row.slot)번 타순"
        case .defense: position = FieldPosition(rawValue: row.position)?.label ?? row.position
        }
        func identity(_ id: String) -> InplayIdentity {
            if id == ledger.careerID.uuidString { return InplayIdentity(id: id, appearance: own, number: number) }
            return .career(id, teamID: team.teamID, away: !row.home)
        }
        return Self(id: row.id, role: row.role, location: position,
                    outgoing: identity(row.outgoing), incoming: identity(row.incoming),
                    former: game.benchName(row.outgoing, careerName: name),
                    replacement: game.benchName(row.incoming, careerName: name),
                    homeID: ledger.home.teamID, base: row.base,
                    fieldSlot: row.role == .defense ? FieldPosition(rawValue: row.position) : nil)
    }
}

/// The mound pass leaves the outgoing hand at frame 7 and meets the new glove at frame 8.
/// Both anchors and the ball use the same local coordinates as the sprite sheet.
struct ExchangeMotion {
    let progress: Double
    let role: MatchBenchRole
    let catcher: Bool
    var pitcher: Bool { role == .relief }
    var running: Bool { role == .pinchRun || role == .pinchHit }
    var join: Double { ramp(0, 0.29) }
    var exit: Double { ramp(0.70, 1) }
    var gesture: Double { ramp(0.23, 0.78) }
    var oldX: Double { (running ? 0.314 : 0.29) - exit * 0.54 }
    var newX: Double { 0.50 + (running ? 0.186 : 0.21) * (1 - exit) + 0.34 * (1 - join) }
    var handing: Bool { progress >= 0.41 && progress <= 0.61 }
    var height: Double { pitcher ? 0.42 : running ? 0.515 : 0.52 }
    var walk: TransitionPose { running ? .runnerJog : catcher ? .catcherJog : .jog }
    var signal: TransitionPose { running ? .fist : catcher ? .catcherTap : .tap }

    private func ramp(_ a: Double, _ b: Double) -> Double {
        let t = min(1, max(0, (progress - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    var ball: CGPoint? {
        guard pitcher, handing else { return nil }
        let t = (progress - 0.41) / 0.20
        let start = oldX + height * 29 / 190
        let end = newX - height * 46 / 190
        return CGPoint(x: start + (end - start) * t, y: -height * (97 + 2 * t) / 190 - 0.18 * t * (1 - t))
    }

    @MainActor func draw(_ exchange: RecordedExchange, _ context: GraphicsContext, _ size: CGSize) {
        let w = size.width, y = size.height * 0.84
        let h = min(size.height * 0.87, w * height)
        let location: FieldPoint
        switch role {
        case .relief: location = DetailedFieldRules.positions[0]
        case .pinchHit: location = DetailedFieldRules.bases[0]
        case .pinchRun:
            guard let base = exchange.base, (1...3).contains(base) else { return }
            location = DetailedFieldRules.bases[base]
        case .defense:
            let slot = exchange.fieldSlot.flatMap { DetailedFieldRules.names.firstIndex(of: $0.rawValue) }
            location = slot.map { DetailedFieldRules.positions[$0] } ?? DetailedFieldRules.positions[0]
        }
        var focus = InplayFieldProjection.point(location, size: CGSize(width: 650, height: 650.0 * 2 / 3))
        focus.y -= (role == .relief ? 0.17 : 0.23) * size.height * 105 / w
        TransitionStage.field(context, size: size, home: exchange.homeID, width: 105, focus: focus)
        let leaving = progress > 0.73
        let entering = progress < 0.24 || (progress > 0.74 && progress < 0.94)
        let pass = ramp(0.24, 0.41) * 0.47 + ramp(0.41, 0.70) * 0.53
        let receive = ramp(0.36, 0.61) * 0.53 + ramp(0.61, 0.76) * 0.47
        TransitionStage.actor(context, exchange.outgoing, leaving ? walk : pitcher ? .toss : signal,
                              leaving ? exit : pitcher ? pass : gesture, x: oldX * w, y: y, height: h, left: leaving)
        TransitionStage.actor(context, exchange.incoming, entering ? walk : pitcher ? .receive : signal,
                              entering ? (progress < 0.24 ? join : exit) : pitcher ? receive : gesture,
                              x: newX * w, y: y, height: h, left: true)
        if let ball {
            let radius = max(2, w * 0.018)
            let rect = CGRect(x: ball.x * w - radius, y: y + ball.y * w - radius, width: 2 * radius, height: 2 * radius)
            context.fill(Path(ellipseIn: rect), with: .color(.white))
            context.stroke(Path(ellipseIn: rect), with: .color(Color(hex: 0x8d402a)), lineWidth: 0.75)
        }
    }
}

struct ExchangeFrame: View {
    let exchange: RecordedExchange
    let progress: Double
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var caption: String {
        exchange.role == .relief ? "투수 교체" : "\(exchange.location) · \(exchange.role.label)"
    }

    private func row(_ label: String, _ player: InplayIdentity, name: String, color: Color) -> some View {
        HStack(spacing: compact ? 3 : 6) {
            Text(label).font(ManagementPixelFont.font(compact ? 10 : 12))
                .foregroundStyle(color).frame(width: compact ? 21 : 27)
            if let number = player.number {
                Text("\(number)").font(ManagementPixelFont.font(compact ? 14 : 19))
                    .foregroundStyle(color).frame(minWidth: compact ? 16 : 24)
            }
            Text(name).font(ManagementPixelFont.font(compact ? 13 : 16))
                .foregroundStyle(TransitionStage.chalk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        if !reduced, progress >= 0, progress < 1 {
            let motion = ExchangeMotion(progress: progress, role: exchange.role, catcher: exchange.fieldSlot == .catcher)
            let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                Canvas { context, size in motion.draw(exchange, context, size) }
                    .frame(width: compact ? 124 : 153, height: compact ? 68 : 98).clipped()
                VStack(alignment: .leading, spacing: compact ? 2 : 5) {
                    Text(caption).font(ManagementPixelFont.font(compact ? 12 : 15))
                        .foregroundStyle(TransitionStage.gold)
                    Rectangle().fill(TransitionStage.gold.opacity(0.45)).frame(height: 1)
                    row("OUT", exchange.outgoing, name: exchange.former, color: Color(hex: 0xc3ced8))
                    row("IN", exchange.incoming, name: exchange.replacement, color: TransitionStage.mint)
                }
                .lineLimit(1).minimumScaleFactor(0.58).padding(.horizontal, compact ? 6 : 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(maxWidth: compact ? 124 : 344).frame(height: compact ? 134 : 98)
            .background(TransitionStage.ink)
            .overlay(Rectangle().strokeBorder(TransitionStage.gold.opacity(0.85)))
            .opacity(min(1, progress * 14, (1 - progress) * 12))
            .padding(.horizontal, 6).padding(.top, 6)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct ExchangePlayback: View {
    let exchange: RecordedExchange
    var compact = false
    let finished: () -> Void
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
            ExchangeFrame(exchange: exchange, progress: tick.date.timeIntervalSince(start) / 1.45, compact: compact)
        }
        .task {
            do { try await Task.sleep(for: .milliseconds(1450)) } catch { return }
            if !Task.isCancelled { finished() }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
