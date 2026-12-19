import Foundation

/// A pose on the original play clock. The replay still owns all world coordinates and rulings.
struct FieldingMotion: Equatable, Sendable {
    enum Technique: String, CaseIterable, Sendable {
        case ground, backhand, high, slide, dive
    }

    let technique: Technique
    let frame: Int
    let mirrored: Bool
    var oppositeBackhand = false

    var throwing: Bool { (technique == .ground || technique == .backhand) && frame >= 13 && frame <= 22 }

    static func pose(_ play: MatchDetailedPlay, time: Double) -> Self? {
        let delta = time - play.pickupAt
        guard delta >= -0.48, let ball = play.battedBall,
              play.misplay == nil, play.special == nil, play.appeal == nil,
              play.runningEvent == nil, play.pitchEvent == nil,
              play.review?.ruling == nil || play.review?.ruling?.kind == .fairBase,
              play.fielders.indices.contains(play.fielder),
              let start = play.fielders[play.fielder].first?.point else { return nil }
        let dx = play.landing.x - start.x
        let dy = play.landing.y - start.y
        // In every clip frame 8 is glove contact. Never advance past it before pickup.
        let approach = min(7, max(0, Int((delta + 0.48) / 0.06)))
        let transfer = play.releaseAt - play.pickupAt
        if play.fielder == 5, ball.kind == .ground, play.fly == nil,
           play.targetBase == 1, play.targetRunner != nil, transfer > 0, time <= play.releaseAt + 0.40 {
            let backhand = dx < -1.6 && abs(dx) > abs(dy) * 0.55
            let frame: Int
            if delta < 0 {
                frame = approach
            } else if time < play.releaseAt {
                frame = 8 + min(13, Int(14 * delta / transfer))
            } else {
                frame = 22 + min(5, Int((time - play.releaseAt) / 0.07))
            }
            return Self(technique: backhand ? .backhand : .ground, frame: frame, mirrored: false,
                        oppositeBackhand: dx > 1.6 && dx > abs(dy) * 0.55)
        }
        guard (6...8).contains(play.fielder), ball.kind == .line || ball.kind == .fly,
              let fly = play.fly, fly.caught else { return nil }
        // A tag-up throw needs the normal standing transfer and wind-up.
        if transfer > 0 && delta >= min(0.16, transfer * 0.4) { return nil }
        let margin = play.pickupAt - fly.reachAt
        let stretched = transfer == 0 && (0...0.30).contains(margin) && hypot(dx, dy) >= 3
        let technique: Technique
        if stretched && play.fielder == 7 && dy < 0 && -dy >= abs(dx) {
            technique = .slide
        } else if stretched && abs(dx) > abs(dy) {
            technique = .dive
        } else {
            technique = .high
        }
        // Hold the secure pose on short plays. Get up only as far as the existing clock allows.
        let frame: Int
        if delta < 0 {
            frame = approach
        } else if delta < 0.32 {
            frame = 8 + min(7, Int(delta / 0.04))
        } else {
            frame = 16 + min(11, Int((delta - 0.32) / 0.085))
        }
        return Self(technique: technique, frame: frame, mirrored: dx < 0)
    }
}

@MainActor enum FieldingArt {
    nonisolated static let file = "defense-five-v1.png"
    private static let clips: [String: [FieldRasterArt.Frame]] = {
        guard let url = Bundle.main.url(forResource: "defense-five-v1", withExtension: "json", subdirectory: "MatchArt"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [FieldRasterArt.Frame]].self, from: data)) ?? [:]
    }()

    static func sample(_ pose: FieldingMotion, left: Bool) -> FieldRasterArt.Sample? {
        let leftShortstop = left && (pose.technique == .ground || pose.technique == .backhand)
        let technique = leftShortstop ? (pose.oppositeBackhand ? FieldingMotion.Technique.backhand : .ground) : pose.technique
        guard let frames = clips[technique.rawValue], frames.indices.contains(pose.frame) else { return nil }
        return .init(frame: frames[pose.frame], weight: 1, unit: 24.0 / 90, mirrored: leftShortstop || pose.mirrored)
    }

    /// The transparent atlas names materials by green channel, with shading in blue.
    /// Direct colors (glove, seams, outline and cleats) bypass uniform substitutions.
    nonisolated static func tint(_ pixels: inout [UInt8], request: FieldRasterArt.Request) {
        let style = request.style
        let palette = [0, style?.body ?? request.kit, style?.pants ?? 0xf4f0df, style?.cap ?? request.kit,
                       style?.sleeves ?? request.kit, style?.trim ?? 0xf6be53, request.skin, request.hair]
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] == 0 && pixels[i + 3] == 255 {
            let index = Int(pixels[i + 1]) / 32
            guard index > 0 else { continue }
            let color = palette[index], shade = Int(pixels[i + 2])
            for channel in 0..<3 {
                let base = (color >> ((2 - channel) * 8)) & 255
                pixels[i + channel] = UInt8(clamping: base * shade / 180)
            }
        }
    }
}
