import SpriteKit
import SwiftUI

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

    func pitcherResponse(at foot: CGPoint, first: Bool, third: Bool) -> CGAffineTransform {
        let turn = 0.06 * check(first: first, third: third)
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
