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
    // The original 28 key poses still own contact, transfer and release.
    // Two in-between drawings per interval follow the same clock on seek and replay.
    static let subdivisions = 3
    var inBetween = 0
    var sampleIndex: Int { frame * Self.subdivisions + inBetween }

    private static func sample(_ technique: Technique, at position: Double,
                               mirrored: Bool, opposite: Bool = false) -> Self {
        let key = Int(max(0, min(27, position)))
        let tick = key * subdivisions + min(subdivisions - 1, Int((position - Double(key)) * Double(subdivisions)))
        return Self(technique: technique, frame: tick / subdivisions, mirrored: mirrored,
                    oppositeBackhand: opposite, inBetween: tick % subdivisions)
    }

    var planting: Bool { (technique == .ground || technique == .backhand) && (9...22).contains(frame) }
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
        let approach = min(Double(8).nextDown, max(0, (delta + 0.48) / 0.06))
        let transfer = play.releaseAt - play.pickupAt
        if play.fielder == 5, ball.kind == .ground, play.fly == nil,
           play.targetBase == 1, play.targetRunner != nil, transfer > 0, time <= play.releaseAt + 0.40 {
            let backhand = dx < -1.6 && abs(dx) > abs(dy) * 0.55
            let frame: Double
            if delta < 0 {
                frame = approach
            } else if time < play.releaseAt {
                // Keep frame 13 (mitt to hand) on the original clock as the foot loads.
                let handAt = play.pickupAt + transfer * 5 / 14
                if time < handAt {
                    let p = delta / (handAt - play.pickupAt)
                    frame = min(Double(13).nextDown, 8 + 5 * p * (0.55 + 0.45 * p))
                } else {
                    let p = (time - handAt) / (play.releaseAt - handAt)
                    frame = min(Double(22).nextDown, 13 + 9 * p * (0.65 + 0.35 * p))
                }
            } else {
                frame = 22 + min(5, (time - play.releaseAt) / 0.07)
            }
            return sample(backhand ? .backhand : .ground, at: frame, mirrored: false,
                          opposite: dx > 1.6 && dx > abs(dy) * 0.55)
        }
        guard (6...8).contains(play.fielder), ball.kind == .line || ball.kind == .fly,
              let fly = play.fly, fly.caught else { return nil }
        // A tag-up throw needs the normal standing transfer and wind-up.
        let handoff = min(0.16, transfer * 0.4)
        if transfer > 0 && delta >= handoff { return nil }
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
        let frame: Double
        if delta < 0 {
            frame = approach
        } else if transfer > 0 {
            // Lower the overhead mitt to chest height before the standing transfer.
            frame = 8 + min(Double(6).nextDown, 6 * delta / handoff)
        } else if delta < 0.32 {
            let p = delta / 0.32
            let impact = technique == .high ? p : p + 0.45 * p * (1 - p)
            frame = 8 + min(Double(8).nextDown, 8 * impact)
        } else {
            let p = min(1, (delta - 0.32) / 1.02)
            let recovery = technique == .high ? p : p - 0.30 * p * (1 - p)
            frame = 16 + min(11, 12 * recovery)
        }
        return sample(technique, at: frame, mirrored: dx < 0)
    }
}

/// The pitch contains no route information. A directional step is available only on a batted play.
struct FielderReadiness: Equatable, Sendable {
    enum Clip: String, Sendable {
        case set, hop, soft, stay, land, settle, left, right, forward
    }
    static let frames = 0...9
    let clip: Clip
    let frame: Int

    private static func stance(_ position: Int) -> (pitch: Clip, landing: Clip) {
        switch position {
        case 2, 4: (.set, .stay)     // 1B, 3B
        case 6, 8: (.soft, .settle) // LF, RF
        default: (.hop, .land)     // 2B, SS, CF
        }
    }

    static func pitchFrame(windup: Double, flight: Double) -> Int {
        let phase = 4 * min(1, max(0, windup)) + 5 * min(1, max(0, flight))
        return Int(phase.rounded())
    }

    static func preparing(_ position: Int, frame: Int) -> FieldSpriteMotion {
        var motion = FieldSpriteMotion(facing: .south, stage: .ready)
        if (2...8).contains(position) {
            motion.readiness = Self(clip: stance(position).pitch, frame: frame)
        }
        return motion
    }

    /// Turn through the existing profile and three-quarter run before showing a back number.
    func turn(toward facing: FieldFacing) -> FieldFacing? {
        guard frame >= 7, facing.back, clip == .left || clip == .right || clip == .forward else { return nil }
        let west = clip == .left || (clip == .forward && facing == .northWest)
        if frame == 7 { return west ? .west : .east }
        return west ? .northWest : .northEast
    }

    static func reaction(_ position: Int, time: Double, nodes: [FieldNode]) -> Self? {
        guard let first = nodes.first else { return nil }
        var start = first
        for next in nodes.dropFirst() {
            if next.point != first.point {
                return reaction(position, time: time, start: start.at, end: next.at,
                                from: first.point, to: next.point)
            }
            start = next
        }
        return landing(position, time: time)
    }

    private static func landing(_ position: Int, time: Double) -> Self? {
        guard time >= 0, time < 0.45 else { return nil }
        return Self(clip: stance(position).landing, frame: Int(time * 20))
    }

    static func reaction(_ position: Int, time: Double, start: Double, end: Double,
                         from: FieldPoint, to: FieldPoint) -> Self? {
        // Load the supporting foot just before the recorded first stride. Never carry the
        // push past a short route or introduce a step for a stationary defender.
        guard from != to, start < 0.55 else { return landing(position, time: time) }
        let load = max(0.10, start - 0.15)
        let finish = min(end, start + 0.22)
        guard time >= 0, time < finish else { return nil }
        if time < load { return landing(position, time: min(time, 0.15)) }
        let dx = to.x - from.x
        let direction: Clip = abs(dx) < abs(to.y - from.y) * 0.15 ? .forward : dx < 0 ? .left : .right
        return Self(clip: direction, frame: min(9, Int((time - load) * 10 / (finish - load))))
    }
}

/// A stride belongs to the saved route, so seeking and changing playback speed keep the same foot planted.
struct FielderPursuit: Equatable, Sendable {
    enum Stride: String, Sendable { case run, low, high }
    let stride: Stride
    let frame: Int
    let planted: Bool

    static func pose(_ nodes: [FieldNode], time: Double, pickup: Double, airborne: Bool,
                     stretching: Bool) -> Self? {
        guard time >= 0, time < pickup else { return nil }
        var distance = 0.0
        var arrival = 0.0
        for i in nodes.indices.dropFirst() {
            let a = nodes[i - 1], b = nodes[i]
            let length = a.point.distance(to: b.point)
            guard length > 0, b.at > a.at, b.at <= pickup else { continue }
            arrival = b.at
            if time > a.at { distance += length * min(1, (time - a.at) / (b.at - a.at)) }
        }
        guard distance > 0 else { return nil }
        // Slide and dive clips take the full running stride. An early arrival sets both feet.
        if time >= arrival {
            return stretching ? nil : Self(stride: airborne ? .high : .low, frame: 2, planted: true)
        }
        let check = !stretching && arrival - time <= 0.55
        let cycle = (distance / 2.7).truncatingRemainder(dividingBy: 1)
        return Self(stride: check ? (airborne ? .high : .low) : .run, frame: min(9, Int(cycle * 10)), planted: false)
    }
}

/// First response on the existing play clock. Positions and the ball exchange stay with the replay.
struct BatteryTransition: Equatable, Sendable {
    enum Action: String, CaseIterable, Sendable { case brace = "Brace", turn = "Turn", step = "Step" }

    let catcher: Bool
    let action: Action
    let west: Bool
    let frame: Int

    // A pitcher finishes facing home. Pass through the profile before the rear running art.
    func turn(toward facing: FieldFacing) -> FieldFacing? {
        guard !catcher, frame >= 12, facing.back else { return nil }
        let acrossLeft = facing == .northWest || (facing == .north && west)
        if frame < 14 { return acrossLeft ? .west : .east }
        return acrossLeft ? .northWest : .northEast
    }

    static func pose(_ index: Int, time: Double, target: FieldPoint, brace: Bool, step: Bool) -> Self {
        // Feet and glove begin in the same pose before the eyes pick up the side of the ball.
        let neutral = time < 0.08
        let action: Action = neutral ? .brace : step ? .step : brace ? .brace : .turn
        return Self(catcher: index == 1, action: action, west: action != .brace && target.x < 0,
                    frame: min(15, Int(time * 25)))
    }

    static func reaction(_ play: MatchDetailedPlay, index: Int, time: Double, motion: FieldSpriteMotion,
                         covering: Bool) -> Self? {
        guard let ball = play.battedBall, play.misplay == nil, play.special == nil,
              play.appeal == nil, play.runningEvent == nil, play.pitchEvent == nil,
              play.review?.ruling == nil || play.review?.ruling?.kind == .fairBase,
              motion.stage == .ready || motion.stage == .run, motion.defense == nil,
              motion.platePose == nil, motion.bagPose == nil, motion.baseReceive == .none,
              motion.errorPose == .none, motion.throwTransfer == nil,
              !motion.awaitingTransfer, !motion.relayTransfer,
              !covering || motion.stage == .ready,
              index != play.fielder || time < play.pickupAt else { return nil }

        let direct = index == play.fielder && (ball.kind == .bunt || ball.kind == .buntPop ||
            ball.distance <= DetailedFieldRules.positions[0].y)
        let step = direct && play.fielders[index].contains { $0.point != play.fielders[index].first?.point }
        let upMiddle = (ball.kind == .ground || ball.kind == .line) && abs(ball.direction) <= 8
        let home = play.targetBase == 4 && play.receiver == 1
        return pose(index, time: time, target: play.landing, brace: upMiddle || home, step: step)
    }
}

/// Only a drawing selection. World paths and ownership come from the recorded play.
enum DefenderDrawing: String {
    case stride
    case scoop, secure, lift, finish

    static func groundBall(_ play: MatchDetailedPlay, index: Int, at time: Double,
                           motion: FieldSpriteMotion) -> (Self, Double)? {
        guard index >= 2, index == play.fielder, play.battedBall?.kind == .ground,
              play.misplay == nil, play.special == nil, play.runningEvent == nil,
              play.pitchEvent == nil, play.appeal == nil, motion.defense == nil,
              motion.exchange == nil, motion.willThrow, play.releaseAt > play.pickupAt else { return nil }
        switch motion.stage {
        case .catchBall:
            let delta = time - play.pickupAt
            if delta < 0 { return (.scoop, 1 + delta / 0.12) }
            return (.secure, delta / min(0.10, (play.releaseAt - play.pickupAt) * 0.25))
        case .gather where motion.throwTransfer == .ground: return (.lift, motion.progress)
        case .followThrough: return (.finish, motion.progress)
        default: return nil
        }
    }
}

@MainActor enum FieldingArt {
    nonisolated static let file = "defense-five-v1.png"
    nonisolated static let readyFile = "defense-ready-v1.png"
    nonisolated static let pursuitFile = "defense-pursuit-v1.png"
    nonisolated static let batteryFile = "defense-battery-v1.png"
    nonisolated static func usesPalette(_ name: String) -> Bool {
        name.hasPrefix("defense-") || name.hasPrefix("catcher-") ||
            name == "fielder-core-v3.png" || name == "fielder-plant-v1.png" ||
            name == "fielder-misplay-v1.png" || name == "fielder-arrival-v1.png" ||
            name == "fielder-transfer-v1.png" || name == "fielder-air-v1.png"
    }

    private static let clips = load("defense-five-v1")
    private static let battery = load("defense-battery-v1")
    private static let pursuit = load("defense-pursuit-v1")
    private static let preparation = load("defense-ready-v1")

    private static func load(_ resource: String) -> [String: [FieldRasterArt.Frame]] {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "json", subdirectory: "MatchArt"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [FieldRasterArt.Frame]].self, from: data)) ?? [:]
    }

    private static let drawings = load("defense-motion-v3")
    static func drawing(_ choice: DefenderDrawing, phase: Double, direction: Int, kind: String, left: Bool) -> FieldRasterArt.Sample? {
        let group = choice == .stride ? kind : choice.rawValue
        guard let frames = drawings[group + "-" + FieldRasterArt.directions[direction]], !frames.isEmpty else { return nil }
        let index: Int
        if choice == .stride {
            let cycle = phase / (2 * Double.pi)
            index = min(frames.count - 1, Int((cycle - floor(cycle)) * Double(frames.count)))
        } else {
            index = Int((min(1, max(0, phase)) * Double(frames.count - 1)).rounded())
        }
        let f = frames[index]
        return .init(frame: f, weight: 1, unit: 24 / (f.referenceHeight ?? 124), mirrored: left, rearFacing: direction == 0)
    }

    private static let breakFrames = load("runner-duels-v1")
    private static let slideFrames = load("runner-slide-v1")
    private static let strideFrames = load("runner-stride-v1")
    static let defenderAngles = (0..<12).map { (Double($0) + 0.5) * .pi / 6 }
    static let strideAngles = (0..<12).map { Double($0) * .pi / 6 }

    static func runner(_ motion: FieldSpriteMotion) -> FieldRasterArt.Sample? {
        let heading = motion.facing.rawValue
        let mirrored = heading > FieldFacing.south.rawValue
        let key = FieldRasterArt.directions[mirrored ? 8 - heading : heading]
        if let step = motion.breakFrame ?? motion.slideFrame,
           let frames = motion.breakFrame != nil ? breakFrames[key] : slideFrames[key],
           frames.indices.contains(step) {
            let frame = frames[step]
            return .init(frame: frame, weight: 1, unit: 24 / (frame.referenceHeight ?? 200),
                         mirrored: mirrored, rearFacing: motion.facing == .north)
        }
        guard motion.stage == .run, motion.runnerStride != nil,
              let cycle = strideFrames[key], cycle.count == strideAngles.count else { return nil }
        // A mirrored side view swaps legs. Keep the planted foot through a turn.
        let phase = Int((max(0, motion.gait) / (2 * .pi) * Double(cycle.count)).rounded())
        let index = (phase + (mirrored ? cycle.count / 2 : 0)) % cycle.count
        let frame = cycle[index]
        return .init(frame: frame, weight: 1, unit: 24 / (frame.referenceHeight ?? 200),
                     mirrored: mirrored, rearFacing: motion.facing == .north)
    }

    static func sample(_ pose: BatteryTransition, left: Bool) -> FieldRasterArt.Sample? {
        let role = pose.catcher ? "catcher" : "pitcher"
        let side = pose.action == .brace ? "" : (pose.west != left ? "Left" : "Right")
        guard let frames = battery[role + pose.action.rawValue + side],
              frames.indices.contains(pose.frame) else { return nil }
        return .init(frame: frames[pose.frame], weight: 1, unit: 24.0 / 90, mirrored: left)
    }

    static func sample(_ pose: FielderPursuit, facing: FieldFacing, left: Bool) -> FieldRasterArt.Sample? {
        // Once the ball and feet coincide the heading vector vanishes. Keep the planted
        // stance facing the play until the authored catch takes over.
        guard pose.planted || !facing.back else { return nil }
        let side = pose.planted || facing == .south ? "Front" : ((facing.horizontal < 0) != left ? "Left" : "Right")
        guard let frames = pursuit[pose.stride.rawValue + side], frames.indices.contains(pose.frame) else { return nil }
        return .init(frame: frames[pose.frame], weight: 1, unit: 24.0 / 90, mirrored: left)
    }

    static func sample(_ pose: FielderReadiness, left: Bool) -> FieldRasterArt.Sample? {
        var clip = pose.clip
        // Flip the glove hand without reversing the direction of travel.
        if left && (clip == .right || clip == .left) { clip = clip == .left ? .right : .left }
        guard let frames = preparation[clip.rawValue], frames.indices.contains(pose.frame) else { return nil }
        return .init(frame: frames[pose.frame], weight: 1, unit: 24.0 / 90, mirrored: left)
    }

    static func sample(_ pose: FieldingMotion, left: Bool, planted: Bool = false) -> FieldRasterArt.Sample? {
        let leftShortstop = left && (pose.technique == .ground || pose.technique == .backhand)
        let technique = leftShortstop ? (pose.oppositeBackhand ? FieldingMotion.Technique.backhand : .ground) : pose.technique
        let plantIndex = pose.sampleIndex - 9 * FieldingMotion.subdivisions
        if planted, pose.planting, let steps = clips[technique.rawValue + "Plant"], steps.indices.contains(plantIndex) {
            return .init(frame: steps[plantIndex], weight: 1, unit: 24.0 / 90, mirrored: leftShortstop || pose.mirrored)
        }
        guard let frames = clips[technique.rawValue], frames.indices.contains(pose.sampleIndex) else { return nil }
        return .init(frame: frames[pose.sampleIndex], weight: 1, unit: 24.0 / 90, mirrored: leftShortstop || pose.mirrored)
    }

    /// The transparent atlas names materials by green channel, with shading in blue.
    /// Direct colors (glove, seams, outline and cleats) bypass uniform substitutions.
    nonisolated static func tint(_ pixels: inout [UInt8], request: FieldRasterArt.Request) {
        let style = request.style
        // Match the helmet, straps and guards on the existing catcher run and receive frames.
        let catcher = request.frame.file.hasPrefix("catcher-") ||
            (request.frame.file == batteryFile && request.frame.action.hasPrefix("catcher"))
        let gear = catcher ? style?.gear ?? style?.sleeves : nil
        let palette = [0, style?.body ?? request.kit, style?.pants ?? 0xf4f0df, gear ?? style?.cap ?? request.kit,
                       gear ?? style?.sleeves ?? request.kit, style?.trim ?? 0xf6be53, request.skin, request.hair]
        let frame = request.frame
        let width = Int(frame.rect[2]), height = Int(frame.rect[3])
        let unit = (frame.referenceHeight ?? 90) / 190
        let chest = frame.numberCenter ?? frame.pivot
        let insignia = pixels.count == width * height * 4 && !catcher && (request.back || style?.pro != nil)
        var fabric = insignia ? [Bool](repeating: false, count: width * height) : []
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] == 0 && pixels[i + 3] == 255 {
            let index = Int(pixels[i + 1]) / 32
            guard index > 0 else { continue }
            var color = palette[index]
            let shade = Int(pixels[i + 2])
            let x = Double(i / 4 % width), y = Double(i / 4 / width)
            if index == 1 {
                if insignia { fabric[i / 4] = true }
                if let style, !catcher {
                    let u = min(1, max(0, 0.5 + (x - chest[0]) / (48 * unit)))
                    let v = min(1, max(0, 0.5 + (y - chest[1]) / (44 * unit)))
                    color = style.shirt(x: u, y: v, back: request.garmentBack, mirrored: request.garmentMirrored)
                }
            } else if index == 7, request.back, let cut = request.cut {
                let u = 0.5 + (x - chest[0]) / (64 * unit)
                let v = (y - chest[1]) / (22 * unit) + 2
                if v > PlayerMotionArt.napeDepth(style: cut, x: u) { color = request.skin }
            }
            for channel in 0..<3 {
                let base = (color >> ((2 - channel) * 8)) & 255
                pixels[i + channel] = UInt8(clamping: base * shade / 180)
            }
        }
        guard insignia else { return }
        let center = CGPoint(x: chest[0], y: chest[1])
        if request.back, request.number >= 0 {
            let ink = style?.ink ?? 0xf4f0db
            PlayerMotionArt.drawNumber(request.number, at: center, angle: 0, mirrored: request.mirrored,
                unit: max(1, Int(3 * unit)), ink: ink, outline: GameUniformStyle.outline(for: ink),
                eligible: fabric, bytes: &pixels, width: width, height: height)
        } else if !request.garmentBack {
            let point = CGPoint(x: center.x + (request.garmentMirrored ? 9 : -9) * unit, y: center.y)
            style?.drawMark(at: point, unit: 1, mirrored: request.garmentMirrored,
                            eligible: fabric, bytes: &pixels, width: width, height: height)
        }
    }
}

extension MatchDetailedPlay {
    func carryingAfterRundownCatch(at time: Double) -> Bool {
        runningEvent?.kind == .rundown && runningEvent?.walkOffAt == nil && special == nil && time >= ballAt
    }
}

/// Footwork inside an existing exchange. The ball and the actors share the same pose.
enum FieldExchange: Equatable {
    case returnThrow, catcherThrow, earlyPlant
    case bag(FieldBagPose, returning: Bool)
    case chase(Int)

    var bagFacing: FieldFacing? {
        guard case .bag(_, let returning) = self else { return nil }
        return returning ? .west : .east
    }

    func action(_ motion: FieldSpriteMotion) -> String {
        let p = motion.progress
        switch self {
        case .returnThrow:
            if motion.stage == .gather { return FieldThrowTransfer.cutoff.gather(p) }
            return FieldThrowTransfer.cutoff.windup(p, facing: motion.facing)
        case .catcherThrow:
            if motion.stage == .gather { return p < 0.42 ? "baseSecure" : "gather" }
            return p < 0.16 ? "gather" : p < 0.85 ? "windup" : "release"
        case .earlyPlant:
            return motion.stage == .gather ? "transferExtract"
                : FieldThrowTransfer.cutoff.windup(p, facing: motion.facing)
        case .bag(let pose, _): return pose.rawValue
        case .chase(let step): return step.isMultiple(of: 2) ? "runA" : "runB"
        }
    }

    static func pose(_ play: MatchDetailedPlay, index: Int, time: Double, motion: FieldSpriteMotion) -> Self? {
        guard play.special == nil, play.misplay == nil, play.appeal == nil, play.pitchEvent == nil,
              play.secondThrow == nil, motion.defense == nil else { return nil }
        let transfer = motion.willThrow && (motion.stage == .gather || motion.stage == .windup)
        if let event = play.runningEvent {
            guard event.walkOffAt == nil else { return nil }
            if transfer { return index == 1 ? .catcherThrow : .returnThrow }
            guard index == play.receiver else { return nil }
            let age = time - play.ballAt, remaining = play.controlAt - time
            let returning = play.targetBase == 1
            if remaining <= -0.28 { return .bag(.bagSet, returning: returning) }
            guard motion.baseReceive == .tag else { return nil }
            let pose: FieldBagPose
            if age < 0 { pose = .bagReach }
            else if remaining <= 0 {
                pose = remaining > -0.12 ? .bagTag : remaining > -0.18 ? .bagSweep : .bagStand
            } else if age < 0.06 { pose = .bagSecure }
            else if event.kind == .rundown, remaining > 0.16 {
                // Pursue only the saved distance. Some returns end on the bag without a chase.
                let bag = DetailedFieldRules.bases[1]
                let distance = FieldNode.sample(play.fielders[index], at: time).distance(to: bag)
                if distance > 0 { return .chase(Int(distance / FieldRunnerStride.distancePerStep)) }
                pose = .bagSecure
            } else { pose = .bagSweep }
            return .bag(pose, returning: returning)
        }
        // Both modes can throw behind a runner on a hit. Leave pivots, forces and home plays alone.
        guard play.battedBall != nil, !play.force, (2...3).contains(play.targetBase),
              let from = play.targetRunner, from > 0 else { return nil }
        if transfer, motion.throwTransfer == .ground || motion.throwTransfer == .air,
           motion.stage == .windup || motion.progress >= 0.56 { return .earlyPlant }
        guard index == play.receiver, motion.bagPose != nil else { return nil }
        let remaining = play.controlAt - time
        if motion.bagPose == .bagSweep, remaining > 0.10 {
            return .bag(.bagTurn, returning: false)
        }
        if motion.bagPose == .bagStand, remaining > -0.26 {
            return .bag(.bagSecure, returning: false)
        }
        return nil
    }
}
