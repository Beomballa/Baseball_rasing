import SpriteKit
import SwiftUI

/// Visual anticipation uses only the bases and outs shown before this pitch.
/// Each adjustment is zero at set, release and during flight.
struct PitchSituation {
    let level: Double
    private let checkDirection: Double

    init(first: Bool, second: Bool, third: Bool, outs: Int) {
        if first && second && third { level = 1 }
        else if second || third { level = outs == 2 ? 0.9 : 0.65 }
        else { level = first && outs == 2 ? 0.5 : 0 }
        checkDirection = third ? -1 : (first ? 1 : 0)
    }

    static let empty = Self(first: false, second: false, third: false, outs: 0)

    func leadPhase(_ progress: Double) -> Double {
        progress + 0.68 * level * progress * (1 - progress)
    }

    func fieldPhase(_ progress: Double) -> Double {
        progress + 0.91 * level * progress * (1 - progress)
    }

    func glance(_ progress: Double, ordinary: Double) -> Double {
        guard level > 0, progress > 0, progress < 0.43 else { return ordinary }
        let p = sin(.pi * progress / 0.43)
        return ordinary * (1 - level) + checkDirection * level * 1.25 * p * p
    }
}

/// Normalized windup. The same sample works for both the live pitch and a scrubbed spectator frame.
struct BallparkMotion {
    let progress: Double

    init(_ progress: Double) { self.progress = min(1, max(0, progress)) }

    private func beat(_ start: Double, _ end: Double) -> Double {
        guard progress > start, progress < end else { return 0 }
        let s = sin(.pi * (progress - start) / (end - start))
        return s * s
    }

    // Read the occupied bases only. The gesture never anticipates the next pitch or its outcome.
    var sign: Double { beat(0, 0.49) }
    var answer: Double { beat(0.20, 0.63) }
    var set: Double { beat(0.43, 1) }
    var mitt: CGPoint { CGPoint(x: -0.037 * sign + 0.016 * set, y: -0.035 * sign + 0.028 * set) }

    func check(first: Bool, third: Bool) -> Double {
        let direction = first ? 1.0 : (third ? -1.0 : 0)
        return direction * beat(0, 0.32)
    }

    func pitcherResponse(at foot: CGPoint, first: Bool, third: Bool,
                         situation: PitchSituation = .empty) -> CGAffineTransform {
        let turn = 0.06 * situation.glance(progress, ordinary: check(first: first, third: third))
        guard turn != 0 || answer != 0 else { return .identity }
        return CGAffineTransform(translationX: foot.x, y: foot.y)
            .rotated(by: turn)
            .scaledBy(x: 1, y: 1 - 0.042 * answer)
            .translatedBy(x: -foot.x, y: -foot.y)
    }

    func lead(_ base: Int) -> Double {
        let stride = beat(0.02 * Double(base), 1)
        return base == 3 ? stride : -stride
    }

    func crouch(_ index: Int) -> Double { beat(0.25 + 0.06 * Double(index % 4), 1) }

    static func signal(_ elapsed: Double) -> Double {
        guard elapsed > 0, elapsed < 0.62 else { return 0 }
        return min(1, elapsed / 0.16, (0.62 - elapsed) / 0.18)
    }

    static func greatCatch(_ play: MatchDetailedPlay) -> Bool {
        guard let fly = play.fly, fly.caught, play.outsAdded > 0, play.misplay == nil,
              play.fielders.indices.contains(play.fielder), let start = play.fielders[play.fielder].first?.point
        else { return false }
        return (0...0.30).contains(play.pickupAt - fly.reachAt)
            && hypot(start.x - play.landing.x, start.y - play.landing.y) >= 3
    }

    struct Beat: Equatable {
        let at: Double
        let sound: GameSoundCue
        init(_ at: Double, _ sound: GameSoundCue) { self.at = at; self.sound = sound }

        func crossed(from previous: Double, to current: Double) -> Bool {
            previous >= 0 && previous < at && at <= current && current - previous <= 0.25
        }
    }

    /// Contact is already supplied by the pitch. Only an actual secured fly gets a glove sound.
    static func field(_ play: MatchDetailedPlay, close: Bool, stop: Double) -> [Beat] {
        guard play.pitchEvent == nil, play.runningEvent == nil, play.review?.ruling?.kind != .foul else { return [] }
        var beats = [Beat]()
        if play.pickupAt > 0.5 { beats.append(Beat(0.32, .cleat)) }
        if close, play.pickupAt > 1.1 {
            beats.append(Beat(max(0.5, play.pickupAt - 1.4), .stands))
        }
        if play.fly?.caught == true, play.misplay == nil, play.outsAdded > 0,
           play.pickupAt > 0, play.pickupAt <= stop {
            beats.append(Beat(play.pickupAt, .catchBall))
        }
        return beats.filter { $0.at <= stop }
    }
}

/// A secondary lead depends on the pitch clock and occupancy, never the next result.
/// Offsets use a top-left origin. The centre-field camera reverses both axes.
struct BaseLead {
    let base: Int
    let step: Double
    let bend: Double

    init(_ base: Int, windup: Double, flight: Double = 0, reserved: Bool = false) {
        self.base = base
        func ease(_ t: Double) -> Double {
            let p = min(1, max(0, t))
            return p * p * (3 - 2 * p)
        }
        let load = abs(BallparkMotion(windup).lead(base))
        let stride = ease((windup - 0.09 * Double(base)) / 0.69) * (1 - ease(flight))
        let ready = base == 1 && reserved
        step = ready ? 1 + 0.5 * stride : stride
        bend = 0.08 + 0.045 * load + 0.025 * step
    }

    var stance: FieldSpriteMotion {
        var pose = FieldSpriteAnimation.lead(at: base)
        pose.runnerCompression = bend
        return pose
    }

    var advance: CGPoint {
        switch base {
        case 1: CGPoint(x: -1, y: -0.30)
        case 2: CGPoint(x: -1, y: 0.32)
        default: CGPoint(x: 1, y: 0.54)
        }
    }

    func coverIndex(in positions: [FieldPoint]) -> Int {
        guard base == 2 else { return base == 1 ? 2 : 4 }
        let bag = DetailedFieldRules.bases[2]
        return positions[3].distance(to: bag) <= positions[5].distance(to: bag) ? 3 : 5
    }

    /// With a shifted corner or middle infielder, keep the lead on the same side
    /// of that player for the entire pitch, including a seek straight to release.
    func fieldOffset(in positions: [FieldPoint], size: CGSize) -> CGPoint {
        let bag = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
        let normal = base == 2 ? 0.045 : 0.066
        let stride = base == 2 ? 0.010 : 0.015
        var start = normal
        for index in 2...5 {
            let foot = InplayFieldProjection.point(positions[index], size: size)
            let lateral = (foot.x - bag.x) * advance.x / size.width
            let depth = (foot.y - bag.y) / size.width
            if abs(depth - start * advance.y) < 0.055,
               lateral > start - 0.048, lateral < start + stride + 0.048 {
                start = lateral > 0.09 ? min(start, lateral - stride - 0.048) : lateral + 0.048
            }
        }
        let distance = size.width * (start + stride * step)
        return CGPoint(x: advance.x * distance, y: advance.y * distance)
    }

    /// The first and third basemen shade the inside corner. Only one middle
    /// infielder checks second. Exact tactical placements keep their anchors.
    func coverOffset(in positions: [FieldPoint], size: CGSize) -> CGPoint {
        let index = coverIndex(in: positions)
        guard positions[index] == DetailedFieldRules.positions[index] else { return .zero }
        let foot = InplayFieldProjection.point(positions[index], size: size)
        let bag = InplayFieldProjection.point(DetailedFieldRules.bases[base], size: size)
        let weight = (base == 2 ? 0.18 : 0.43) * (1 - 0.55 * step)
        return CGPoint(x: (bag.x - foot.x) * weight, y: (bag.y - foot.y) * weight)
    }
}

/// Both cameras sample the same receipt, including a seek straight into the close-up.
struct StrikeoutMotion {
    let shock: Double
    let gather: Double
    let lift: Double
    let signal: Double
    let drive: Double

    static let end = 0.70

    init(age: Double) {
        func ease(_ start: Double, _ end: Double) -> Double {
            let t = min(1, max(0, (age - start) / (end - start)))
            return t * t * (3 - 2 * t)
        }
        // Absorb the pitch, show the catch briefly, then tuck the closed mitt.
        shock = PlateTake.recoil(age).shock
        gather = ease(0.21, 0.59)
        lift = ease(0.13, 0.32) * (1 - ease(0.36, 0.62))
        // Plant, drive the fist up and return to the same stance exactly once.
        let up = ease(PlateTake.callDelay, 0.24)
        signal = up * (1 - ease(0.52, Self.end))
        drive = 0.038 * ease(0.15, 0.29) * (1 - ease(0.38, 0.60))
            - 0.022 * ease(0.04, 0.11) * (1 - ease(0.11, 0.20))
    }

    func umpireRect(_ rect: CGRect) -> CGRect {
        // Anchor the soles instead of scaling the whole sprite around its centre.
        CGRect(x: rect.minX, y: rect.minY - rect.height * drive, width: rect.width, height: rect.height * (1 + drive))
    }

    func mittCenter(in body: CGRect) -> CGPoint {
        CGPoint(x: body.midX + body.width * (0.15 - 0.115 * gather),
                y: body.minY + body.height * (0.62 + 0.065 * shock - 0.13 * lift + 0.045 * gather))
    }

    var mittTilt: Double { 0.16 * shock - 0.19 * lift + 0.10 * gather * (1 - gather) }
}

@MainActor enum BallparkArt {
    enum Row: Int, CaseIterable {
        case plate, field, flags, bench
        var cell: CGRect {
            switch self {
            case .plate: CGRect(x: 0, y: 0, width: 112, height: 112)
            case .field: CGRect(x: 112, y: 0, width: 112, height: 112)
            case .flags: CGRect(x: 0, y: 112, width: 224, height: 36)
            case .bench: CGRect(x: 0, y: 148, width: 224, height: 64)
            }
        }
    }

    private static let strips: [[UIImage]] = {
        guard let url = Bundle.main.url(forResource: "ballpark-v1", withExtension: "png", subdirectory: "MatchArt"),
              let sheet = UIImage(contentsOfFile: url.path)?.cgImage else { return [] }
        return Row.allCases.map { row in
            (0..<8).compactMap { index in
                sheet.cropping(to: row.cell.offsetBy(dx: 224 * CGFloat(index), dy: 0)).map { UIImage(cgImage: $0) }
            }
        }
    }()
    private static let textures = strips.map { frames in
        frames.map { image in
            let texture = SKTexture(image: image)
            texture.filteringMode = .nearest
            return texture
        }
    }

    static func index(_ progress: Double) -> Int { min(7, max(0, Int((progress * 7).rounded()))) }

    static func image(_ row: Row, _ progress: Double) -> UIImage? {
        guard strips.indices.contains(row.rawValue), strips[row.rawValue].count == 8 else { return nil }
        return strips[row.rawValue][index(progress)]
    }

    static func pose(_ node: SKSpriteNode, _ row: Row, _ progress: Double) {
        guard textures.indices.contains(row.rawValue), textures[row.rawValue].count == 8 else { return }
        let texture = textures[row.rawValue][index(progress)]
        if node.texture !== texture { node.texture = texture }
    }

    static func draw(_ row: Row, _ progress: Double, in context: GraphicsContext, rect: CGRect) {
        guard let art = image(row, progress) else { return }
        context.draw(Image(uiImage: art).interpolation(.none), in: rect)
    }
}

/// The umpire enters the lower edge of the existing receipt only after the official out.
struct BallparkOutSignal: View {
    let elapsed: Double
    var body: some View {
        Canvas { context, size in
            let edge = min(65, size.width * 0.16)
            guard elapsed >= 0, elapsed < 0.62 else { return }
            context.opacity = min(1, elapsed * 20, (0.62 - elapsed) * 10)
            BallparkArt.draw(.field, BallparkMotion.signal(elapsed), in: context,
                             rect: CGRect(x: size.width - edge - 5, y: size.height * 0.78 - edge / 2,
                                          width: edge, height: edge))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CareerOutSignal: View {
    @State private var start = Date()
    var body: some View {
        TimelineView(.explicit((0...16).map { start.addingTimeInterval(Double($0) / 24) })) { tick in
            BallparkOutSignal(elapsed: tick.date.timeIntervalSince(start))
        }.allowsHitTesting(false)
    }
}

/// Presentation only. Neither schedule stores a first-pitch time.
struct BallparkAtmosphere: Equatable {
    let night: Bool
    let late: Bool
    let close: Bool

    init(fixture: String, half: Int, close: Bool) {
        night = !fixture.isEmpty && MatchNPCFielders.hash(fixture) & 1 == 1
        late = half >= 12
        self.close = close
    }

    // Resolve the pose from the same key used to skip unchanged frames.
    // Otherwise a low refresh rate can pick another swing image for the same beat.
    static func sample(_ phase: Double) -> Double {
        (min(1, max(0, phase)) * 26).rounded() / 26
    }

    func cheer(_ phase: Double) -> Double {
        let t = min(1, max(0, phase))
        if !close { return t * 0.28 }
        if late { return t <= 0.5 ? 2 * t : 2 * (1 - t) }
        return t
    }

    var color: Int { night ? 0x082049 : 0xffca70 }
    var opacity: Double { night ? 0.21 : 0.052 }
}

struct OnDeckHitter: Equatable {
    let identity: InplayIdentity
    let left: Bool

    @MainActor static func career(_ match: CareerMatch, own: PlayerAppearance, number: Int) -> Self? {
        guard !match.completed, !match.benchWindow, match.ownBenchExit == nil, let log = match.playerRecords else { return nil }
        let home = !match.half.isMultiple(of: 2)
        let team = log.homeTeam(batting: match.half)
        guard team.lineup.count == 9, !team.pitching.isEmpty else { return nil }
        let order = match.benchOrder + 1
        let id = team.batterID(order: order, relief: match.currentPitcherIndex(home: home) > 0)
        guard !id.isEmpty else { return nil }
        let player: InplayIdentity
        if id == log.careerID.uuidString {
            player = InplayIdentity(id: id, appearance: own, number: number)
        } else if match.offense {
            player = .teammate(id, wearing: own)
        } else {
            player = .career(id, teamID: team.teamID, away: !home)
        }
        return Self(identity: player, left: OpponentBatterSide.at(order: order) == .left)
    }

    @MainActor static func manager(team: ManagerMatchTeam, batter: UUID, away: Bool) -> Self? {
        let lineup = team.lineup.battingOrder
        guard lineup.count == 9, let slot = lineup.firstIndex(of: batter) else { return nil }
        let id = lineup[(slot + 1) % lineup.count]
        guard id != batter, let player = team.player(id) else { return nil }
        return Self(identity: .manager(player, away: away), left: team.battingSide(for: id) == .left)
    }

    func practiceFrame(_ phase: Double) -> HitRunFrame {
        let t = min(1, max(0, (BallparkAtmosphere.sample(phase) - 0.08) / 0.79))
        return .swing(left: left, phase: 3 * t * t * (3 - 2 * t))
    }

    @MainActor func swing(_ phase: Double) -> HitRunArt? {
        HitRunArt.resolve(practiceFrame(phase), appearance: identity.appearance, number: identity.number ?? -1,
                                 form: .batting(identity.id), finish: .battingFinish(identity.id))
    }
}

/// Reuse the existing pixel sheet. Only violet cloth pixels take the club palette.
@MainActor final class StandArt {
    private static let cache = NSCache<NSString, StandArt>()
    let image: UIImage
    lazy var texture: SKTexture = {
        let result = SKTexture(image: image)
        result.filteringMode = .nearest
        return result
    }()

    private init(_ image: UIImage) { self.image = image }

    static let circle: StandArt = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 10), format: format)
        return StandArt(bitmap.image { canvas in
            for (y, inset) in [11, 6, 3, 1, 0, 0, 1, 3, 6, 11].enumerated() {
                let line = CGRect(x: inset, y: y, width: 40 - 2 * inset, height: 1)
                UIColor(white: 1, alpha: 0.76).setFill()
                canvas.fill(line)
                if y > 0, y < 9 {
                    let inner = [0, 12, 7, 4, 2, 2, 4, 7, 12, 0][y]
                    canvas.cgContext.clear(CGRect(x: inner, y: y, width: 40 - 2 * inner, height: 1))
                }
            }
        })
    }()

    static func circleRect(in frame: CGRect) -> CGRect {
        // HitRunArt places the feet at row 133 of the 144-pixel tile.
        let width = frame.width * 0.72
        return CGRect(x: frame.midX - width / 2, y: frame.minY + frame.height * 133 / 144 - width / 8,
                      width: width, height: width / 4)
    }

    static func frame(_ row: BallparkArt.Row, _ progress: Double, team: String) -> StandArt? {
        let key = "\(team)/\(row.rawValue)/\(BallparkArt.index(progress))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = BallparkArt.image(row, progress) else { return nil }
        let color = GameUniformPalette.color(teamID: team) ?? StadiumIdentity(homeTeamID: team).theme.trim
        let art = StandArt(recolor(source, color: color))
        cache.countLimit = 64
        cache.setObject(art, forKey: key)
        return art
    }

    private static func recolor(_ source: UIImage, color: Int) -> UIImage {
        guard let cg = source.cgImage,
              let c = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = c.data?.assumingMemoryBound(to: UInt8.self) else { return source }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let red = (color >> 16) & 255, green = (color >> 8) & 255, blue = color & 255
        for i in stride(from: 0, to: cg.width * cg.height * 4, by: 4) {
            let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
            guard bytes[i + 3] == 255, b > g + 23, r > g + 7, b > r, b > 55 else { continue }
            let light = max(0, b - 125)
            bytes[i] = UInt8(clamping: red * min(125, b) / 125 + light)
            bytes[i + 1] = UInt8(clamping: green * min(125, b) / 125 + light)
            bytes[i + 2] = UInt8(clamping: blue * min(125, b) / 125 + light)
        }
        return c.makeImage().map { UIImage(cgImage: $0) } ?? source
    }

    func draw(_ context: GraphicsContext, in rect: CGRect) {
        context.draw(Image(uiImage: image).interpolation(.none), in: rect)
    }
}
