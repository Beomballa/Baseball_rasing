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

    static func strikeout(_ player: InplayIdentity, scoringPosition: Bool, left: Bool) -> Self {
        Self(pose: scoringPosition ? .frustration : .strikeout, player: player, left: left)
    }

    private static func hit(_ player: InplayIdentity, scoringPosition: Bool, rbi: Int,
                            deficit: Int?, teammate: InplayIdentity?) -> Self {
        if let deficit, deficit > 0, rbi >= deficit, let teammate, teammate.id != player.id {
            return Self(pose: .salute, player: player, partner: teammate)
        }
        return Self(pose: scoringPosition && rbi > 0 ? .fist : .nod, player: player)
    }

    private static func homer(_ player: InplayIdentity, decisive: Bool, teammate: InplayIdentity?) -> Self {
        if decisive, let teammate, teammate.id != player.id {
            return Self(pose: .highFive, player: player, partner: teammate)
        }
        return Self(pose: .homer, player: player)
    }

    static func homeRun(_ event: MatchHomeRun, cast: InplayCast) -> Self? {
        guard let id = event.batter.id, let player = cast.runners[id] else { return nil }
        let teammate = event.before.compactMap { $0?.id.flatMap { cast.runners[$0] } }.first
        return homer(player, decisive: event.isGoAhead || event.isWalkOff, teammate: teammate)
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
        let before = play.review?.before
        let deficit = before.map { play.half.isMultiple(of: 2) ? $0.home - $0.away : $0.away - $0.home }
        let teammate = play.runners.first { !$0.out && $0.from > 0 && $0.destination == 4 }
        return hit(batter, scoringPosition: play.runners.contains { $0.from >= 2 },
                   rbi: play.rbi, deficit: deficit, teammate: teammate?.profile.id.flatMap { cast.runners[$0] })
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
        let teammate = event.scored.last { $0 != event.batterID }.flatMap { cast.runners[$0.uuidString] }
        if event.outcome == .homeRun {
            let goAhead = deficit > 0 && event.scored.count > deficit
            return homer(batter, decisive: goAhead || (final && !away), teammate: teammate)
        }
        guard event.basesAfter.contains(event.batterID) else { return nil }
        return hit(batter, scoringPosition: scoringPosition, rbi: event.rbi, deficit: deficit, teammate: teammate)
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
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: 144, height: 100, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: 576, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key, cost: data.count)
        return image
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
            if !reduced, progress > 0, progress < 1, ReactionArt.turf.count == 5,
               let hero = ReactionArt.cel(reaction.player, row: reaction.pose.rawValue, frame: cel, left: reaction.left) {
                let mate = reaction.partner.flatMap { actor in
                    reaction.pose.teammateRow.flatMap { ReactionArt.cel(actor, row: $0, frame: cel) }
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
                        BallparkArt.draw(.flags, progress, in: context,
                            rect: CGRect(x: size.width - w, y: 0, width: w, height: w * 36 / 224))
                        BallparkArt.draw(.bench, progress, in: context,
                            rect: CGRect(x: 0, y: 0, width: w, height: w * 64 / 224))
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
                    if let mate {
                        actor(mate, x + [87.0, 80, 0, 94, 96][n] * 1.78, y + [6.0, 0, 0, -32, -32][n],
                              -[0.9, 1, 1, 0.84, 0.84][n])
                    }
                    actor(hero, x, y, 1)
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
        .task(id: event.number) { reaction = .manager(game, event: event) }
    }
}
