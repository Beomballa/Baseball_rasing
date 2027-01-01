import SpriteKit
import SwiftUI

/// 같은 시계에서 준비→로드→착지→접촉→마무리를 전진시킨다. 판정 시각은 호출자가 유지한다.
struct BatterSequencePose {
    enum Stage: String { case ready, load, plant, turn, contact, followThrough }
    let stage: Stage
    let frame: Int
    let plant: Double
    let travel: Double
    init(phase: Double, form: InplayForm = .basic, finish: InplayForm? = nil) {
        // The side camera retains its own sprites. Blend back to the shared plant before the turn.
        let clock = min(3, max(0, phase))
        let weight = clock < 1.75 ? sin(.pi * clock / 1.75) : 0
        let bias: Double = switch form {
        case .basic: 0
        case .compact: -0.16
        case .loaded: 0.16
        }
        let p = clock + bias * weight
        stage=p < 0.55 ? .ready:p < 1.05 ? .load:p < 1.75 ? .plant:p < 2 ? .turn:p < 2.25 ? .contact:.followThrough
        frame=p < 0.55 ? 0:p < 2 ? 1:p < 2.25 ? 2:3
        let step = min(1, max(0, (p - 1.05) / 0.70))
        plant = form == .compact ? 0.5 + 0.5 * step : step
        let shift = 0.012 * (1 + bias * 2 * weight)
        // Legacy four-pose fallback when the extended sheet is unavailable.
        let recovery = max(0, (p - 2.25) / 0.75)
        let reach: Double = switch finish {
        case .compact: -0.006
        case .loaded: 0.006
        case .basic: -0.002
        case nil: 0
        }
        travel = p < 1 ? -shift * p : p < 2 ? -shift * (2 - p) : 0.012 * (p - 2) + reach * recovery
    }
}

/// Side cells are local to the six plant and six finish drawings prepared for this player.
/// Keep the original contact cell and use the same rhythm in the overhead camera.
enum BatterTurn {
    static let sheet = "opponent-batter-turn"

    static func phase(_ clock: Double, form: InplayForm, finish: InplayForm?) -> Double {
        if clock > 0.75 && clock < 1.7 {
            let bias: Double = form == .compact ? 0.09 : form == .loaded ? -0.09 : 0
            return clock + bias * sin(.pi * (clock - 0.75) / 0.95)
        }
        if clock > 2.25 && clock < 3 {
            let bias: Double = finish == .compact ? 0.08 : finish == .loaded ? -0.08 : 0
            return clock + bias * sin(.pi * (clock - 2.25) / 0.75)
        }
        return clock
    }

    static func cell(_ clock: Double, form: InplayForm, finish: InplayForm?) -> Int? {
        let t = phase(clock, form: form, finish: finish)
        if (0.88..<2).contains(t) { return min(5, Int((t - 0.88) * 6 / 0.83)) }
        if t >= 2.25 { return 6 + min(5, Int((t - 2.25) * 8)) }
        return nil
    }

    static func row(_ finish: InplayForm?) -> Int {
        switch finish {
        case .compact: 2
        case .loaded: 3
        case .basic, nil: 1
        }
    }

    // Collar and belt anchors in the authored 300-unit coordinate system.
    static func garment(_ frame: Int) -> (shirt: CGRect, helmet: CGRect) {
        let step = frame % 6
        let headX = frame < 6 ? [139, 135, 127, 119, 109, 100][step] : [99, 103, 106, 109, 113, 116][step]
        let beltX = frame < 6 ? [127, 121, 115, 107, 96, 85][step] : 81
        return (CGRect(x: Double(beltX - 32) / 300, y: 0.42, width: 0.24, height: 0.20),
                CGRect(x: Double(headX - 45) / 300, y: 0.15, width: 0.32, height: 0.28))
    }
}

/// 앞발 착지용 하체 격자를 한 번 생성해 재사용한다. 머리·팔·배트는 변형하지 않는다.
@MainActor enum BatterPlantMotion {
    private static let frames: [SKWarpGeometryGrid] = (0...24).map { step in
        let columns = 16
        let rows = 16
        let progress = Float(step) / 24
        let ease = progress * progress * (3 - 2 * progress)
        var source: [SIMD2<Float>] = []
        var destination: [SIMD2<Float>] = []
        for row in 0...rows {
            for column in 0...columns {
                let x = Float(column) / Float(columns)
                let y = Float(row) / Float(rows)
                let fromTop = 1 - y
                let side = max(0, min(1, (x - 0.43) / 0.09)) * max(0, min(1, (0.76 - x) / 0.08))
                let leg = max(0, min(1, (fromTop - 0.60) / 0.18)) * max(0, min(1, (0.99 - fromTop) / 0.10))
                source.append(SIMD2(x, y))
                destination.append(SIMD2(x + 0.012 * side * leg * ease, y - 0.10 * side * leg * ease))
            }
        }
        return SKWarpGeometryGrid(
            columns: columns, rows: rows, sourcePositions: source, destinationPositions: destination)
    }
    /// 진행률을 0~1로 제한해 미리 만든 25단계 착지 격자 중 하나를 반환한다.
    static func geometry(progress: Double) -> SKWarpGeometryGrid {
        frames[Int((min(1, max(0, progress)) * 24).rounded())]
    }
}

/// Two camera sets share one display clock. No fourth-ball pose is exposed before the call.
struct PlateTake {
    static let sideSheet = "opponent-batter-take"
    static let frames = 128...175
    static let callDelay = 0.08
    static let drop = 0.54
    let rear: Int
    let side: Int
    var stride: Double = 0
    var batAge: Double?

    static func tracking(_ flight: Double, form: InplayForm) -> Self? {
        let t = min(1, max(0, (flight - 0.39) / 0.61))
        guard t > 0 else { return nil }
        let p = BatterTurn.phase(0.75 + 0.95 * t, form: form, finish: nil)
        let plant = min(1, max(0, (p - 0.75) / 0.95))
        return Self(rear: Int((11 * plant).rounded()), side: Int((5 * plant).rounded()))
    }

    static func received(_ elapsed: Double, walk: Bool, left: Bool) -> Self? {
        guard elapsed > callDelay else { return Self(rear: 11, side: 5) }
        if !walk {
            let t = (elapsed - callDelay) / 0.50
            guard t < 1 else { return nil }
            return Self(rear: 12 + Int(10 * t), side: 5 - Int(6 * t))
        }
        let age = elapsed - drop
        if age < 0 {
            let t = (elapsed - callDelay) / (drop - callDelay)
            return Self(rear: 22 + min(11, Int(12 * t)), side: 6 + min(5, Int(6 * t)))
        }
        let phase = (age - (left ? 0.49 : 0.42)) * 1.19
        // The first step opens the hips. Continue on the matching v02 relaxed stride.
        let frame = age < 0.70 ? 34 + min(13, Int(age * 20)) : 59 + Int((phase - floor(phase)) * 16)
        let travel = age < 0.66 ? age * age / 1.32 : age - 0.33
        return Self(rear: frame, side: 12 + Int(age * 14) % 12, stride: travel, batAge: age)
    }

    func pose(left: Bool) -> HitRunFrame {
        HitRunFrame(left: left, index: rear < 48 ? Self.frames.lowerBound + rear : rear)
    }

    // In local dot coordinates, y points up. The discarded bat stays at the box.
    func wood(left: Bool, sideView: Bool) -> CGPath? {
        guard let age = batAge else { return nil }
        let p = min(1, age / 0.32)
        let sign = left ? -1.0 : 1.0
        let path = CGMutablePath()
        let x = sideView ? -21.0 : -15.0
        let y = sideView ? 47.0 : 69.0
        path.move(to: CGPoint(x: sign * (x + 6 - 12 * p), y: (1 - p * p) * y + 2))
        path.addLine(to: CGPoint(x: sign * (x - 32 - 12 * p), y: (1 - p * p) * (y - (sideView ? 35 : 7)) + 3))
        return path
    }

    static func recoil(_ age: Double) -> (shock: Double, settle: Double) {
        func eased(_ t: Double) -> Double {
            let p = min(1, max(0, t))
            return p * p * (3 - 2 * p)
        }
        return (eased(age / 0.10) * (1 - eased((age - 0.12) / 0.22)), eased((age - 0.21) / 0.36))
    }
}

/// Atlas indices are display samples only. A seek anywhere in a saved play must give the same pose.
struct HitRunFrame: Equatable {
    let left: Bool
    let index: Int
    var leavingBox: Double = 0
    var batAge: Double? = nil

    static func swing(left: Bool, phase: Double) -> Self {
        let t = min(3, max(0, phase))
        let index = t < 2 ? Int(t * 8) : 16 + Int((t - 2) * 10)
        return Self(left: left, index: index)
    }

    /// Only the exposed bat extends beyond columns 52/108 in the two contact frames.
    /// Keep the hands, uniform and planted feet fixed while reaching the pitch.
    @MainActor func contactGrid(from base: CGPoint, to target: CGPoint) -> SKWarpGeometryGrid? {
        guard index == 16 || index == 17 else { return nil }
        let hinge = left ? 52.0 : 108.0
        let tip = 80 + HitRunArt.barrel(left: left).x
        let direction = left ? -1.0 : 1.0
        let reach = max(6, abs(tip - hinge) + direction * (target.x - base.x) / HitRunArt.closeUnit)
        let rise = (base.y - target.y) / HitRunArt.closeUnit
        // Preserve the bat length on inside pitches. Fade back on the follow-through.
        let length = min(37, hypot(reach, rise))
        let weight = index == 16 ? 1.0 : 0.5
        var source: [SIMD2<Float>] = [], result: [SIMD2<Float>] = []
        for y in [0.0, 1.0] {
            for x in [0.0, hinge, 160.0] {
                let exposed = max(0, direction * (x - hinge))
                let normalized = SIMD2(Float(x / 160), Float(y))
                source.append(normalized)
                let dx = direction * exposed * (reach / length - 1) * weight
                let dy = exposed * rise / length * weight
                result.append(normalized + SIMD2(Float(dx / 160), Float(dy / 144)))
            }
        }
        return SKWarpGeometryGrid(columns: 2, rows: 1, sourcePositions: source, destinationPositions: result)
    }

    static let buntFrames = 112...127

    static func contactExit(_ runner: DetailedRunner, play: MatchDetailedPlay, left: Bool, time: Double,
                            motion: FieldSpriteMotion, reduced: Bool) -> Self? {
        guard runner.from == 0, !reduced, play.pitchEvent == nil, play.runningEvent == nil,
              play.review?.ruling?.kind != .foul else { return nil }
        let kind = play.battedBall?.kind
        let bunt = kind == .bunt || kind == .buntPop
        // Unusual stoppages own their own runner poses. Preserve the existing hit path.
        if play.hitBases == 0 || bunt {
            guard play.appeal == nil, play.special == nil else { return nil }
        }
        return field(runner, left: left, homeRun: false, time: time, motion: motion,
                     reduced: reduced, bunt: bunt, airborne: kind == .fly || kind == .buntPop || play.fly != nil)
    }

    static func field(_ runner: DetailedRunner, left: Bool, homeRun: Bool, time: Double,
                      motion: FieldSpriteMotion, reduced: Bool, bunt: Bool = false, airborne: Bool = false) -> Self? {
        guard !reduced, runner.from == 0, motion.runnerPose != .slide else { return nil }
        let home = DetailedFieldRules.bases[0]
        let first = runner.nodes.firstIndex { $0.point == DetailedFieldRules.bases[1] }
        // A force truncates the route before the bag. A caught fly has destination zero
        // and a partial route. Its own retirement, not a later tag-up, ends the stride.
        let partial = first == nil && runner.out && !homeRun
        guard let end = first ?? (partial ? runner.nodes.indices.last : nil), end > 0,
              runner.nodes[end].point != home, runner.destination >= 1 || airborne else { return nil }
        let touch = partial ? runner.retiredAt ?? runner.arrival : runner.nodes[end].at
        let start = runner.nodes.prefix(end).last(where: { $0.point == home })?.at ?? 0
        guard touch > start else { return nil }
        let watching = partial && airborne
        let delay = bunt ? 0.34 : homeRun ? (left ? 0.86 : 0.94) : (left ? 0.49 : 0.55)
        let drop = min(touch * 0.42, max(delay, start))
        let finish = min(0.32, drop * 0.74)
        if bunt && time < drop {
            let index = Int((max(0, time) / drop * 15).rounded())
            return Self(left: left, index: buntFrames.lowerBound + index)
        }
        if time < finish {
            return swing(left: left, phase: 2 + max(0, time) / finish)
        }
        if time < drop {
            let progress = (time - finish) / (drop - finish)
            let lower = homeRun || watching ? pow(progress, 2.5) : progress
            return Self(left: left, index: 26 + Int((lower * 6).rounded()))
        }
        let age = time - drop
        let launch = min(homeRun ? 0.46 : 0.36, (touch - drop) * 0.5)
        if age < launch {
            let p = age / launch
            return Self(left: left, index: 33 + min(9, Int(10 * p)), leavingBox: p * p * (3 - 2 * p), batAge: age)
        }
        // From second onward the existing eight-direction runner owns slides and home plate.
        if runner.destination > 1, let second = runner.arrival(at: 2), time >= second - 0.12 { return nil }
        if time >= touch && (partial || motion.runnerPose == .settled) {
            return Self(left: left, index: 108, leavingBox: 1)
        }
        // Land on a planted sample at first. Never restart the gait at a corner.
        let strideRate = homeRun || watching ? 1.53 : 2.06
        let runTime = touch - drop - launch
        let cycles = max(1, (runTime * strideRate).rounded())
        let stride = runTime / cycles
        let delta = time - touch
        let straight = (homeRun || watching) && age > launch + stride ? 59 : 43
        func step(_ phase: Double) -> Int {
            min(15, Int((phase - floor(phase)) * 16))
        }
        let frame: Int
        if runner.destination > 1 {
            // This strip spans 0.8 of a stride before the plant and half a stride after it.
            // Fit the straight sections to those two poses even when a slow lap hits the time caps.
            let approach = min(0.42, 0.8 * stride)
            let turn = min(0.24, 0.5 * stride)
            if delta < -approach {
                let phase = 0.09 + (age - launch) * (cycles - 0.8) / (runTime - approach)
                frame = straight + step(phase)
            } else if delta < 0 {
                frame = 75 + min(9, Int((1 + delta / approach) * 10))
            } else if delta < turn {
                // Frame 85 is the inside foot on the recorded first-base touch.
                frame = 85 + min(5, Int(delta / turn * 6))
            } else {
                let phase = 0.09 + 0.5 + (delta - turn) / stride
                frame = 91 + step(phase)
            }
        } else {
            // Preserve the cubic overrun and inside-foot plant for a run through first.
            let p = motion.arrivalProgress
            let elapsed = motion.runnerPose == .decelerate ? delta * (1 - p + p * p / 3) : delta
            let inside = motion.usesFirstBaseLane && !runner.out ? 0.25 : 0.0
            let phase = elapsed * (cycles - inside) / runTime + 0.09 - inside
            frame = straight + step(phase)
        }
        return Self(left: left, index: frame, leavingBox: 1, batAge: age < 1.4 ? age : nil)
    }

    // Keep both camera paths aligned to the same pivot. Only the rendered foot moves out of the box.
    func foot(at point: FieldPoint, size: CGSize) -> CGPoint {
        let box = InplayFieldProjection.point(.init(x: left ? 1.8 : -1.8, y: -0.7), size: size)
        let runner = InplayFieldProjection.point(point, size: size)
        // A left-handed hitter starts on the first-base side of the saved home origin.
        // Join the route tangentially instead of stepping back toward the plate.
        var targetX = runner.x
        if left, point.y < DetailedFieldRules.bases[1].y {
            let home = InplayFieldProjection.point(DetailedFieldRules.bases[0], size: size)
            let lead = box.x - home.x
            let advance = max(0, runner.x - home.x)
            if advance < 2 * lead { targetX = box.x + advance * advance / (4 * lead) }
        }
        return CGPoint(x: box.x + (targetX - box.x) * leavingBox, y: box.y + (runner.y - box.y) * leavingBox)
    }

    func bat(size: CGSize) -> (point: CGPoint, angle: Double, alpha: Double, scale: Double)? {
        guard let age = batAge else { return nil }
        let origin = footOfBox(size)
        let u = InplayFieldProjection.actorScale(.init(x: 0, y: 0), size: size) * 0.18
        let t = min(1, age / 0.41), sign = left ? -1.0 : 1.0
        let x = sign * 7 + (left ? -74 : 13) * t
        let y = -93 + (left ? 102 : 79) * pow(t, 1.46) - 4 * sin(.pi * min(1, max(0, (age - 0.41) / 0.15)))
        let angle = sign * (-2.19 - (left ? 0.87 : 0.79) * t) + (left ? .pi : 0)
        let length = 1 - (left ? 0.32 : 0.375) * t * t * (3 - 2 * t)
        return (CGPoint(x: origin.x + x * u, y: origin.y + y * u), angle, min(1, (1.4 - age) * 3), length)
    }

    private func footOfBox(_ size: CGSize) -> CGPoint {
        InplayFieldProjection.point(.init(x: left ? 1.8 : -1.8, y: -0.7), size: size)
    }
}

/// The v09 sheet stores a material index per pixel. Hair shape is independent of the batting side.
/// Slots 160...189 are the two 3×5 number masks, painted underneath the swinging arms.
@MainActor final class HitRunArt {
    static let pivot = CGPoint(x: 0.5, y: 11.0 / 144)
    static let closeUnit = 0.0052
    static func barrel(left: Bool) -> CGPoint {
        CGPoint(x: left ? -53.9123 : 54.8, y: left ? 41.49 : 47.5)
    }

    static func fieldContact(left: Bool, size: CGSize) -> CGPoint {
        let stance = ManagerBatterPresentation.stance(for: left ? .left : .right)
        let foot = InplayFieldProjection.point(stance, size: size)
        let scale = InplayFieldProjection.actorScale(stance, size: size)
        let unit = rect(foot: foot, scale: scale).width / 160
        let tip = barrel(left: left)
        return CGPoint(x: foot.x + tip.x * unit, y: foot.y - tip.y * unit)
    }

    static func rect(foot: CGPoint, scale: Double) -> CGRect {
        let unit = 0.36 * scale
        return CGRect(x: foot.x - 80 * unit, y: foot.y - 133 * unit, width: 160 * unit, height: 144 * unit)
    }
    private static let cache = NSCache<NSString, HitRunArt>()
    private static let sheet = loadSheet("batter-inplay-v09", rows: 28)
    private static let change = loadSheet("batter-change-v1", rows: 24)
    private static let take = loadSheet("batter-take-v1", rows: 12)
    private static let bunt = loadSheet("batter-bunt-exit", rows: 4)
    private static let compact = loadSheet("batter-form-b", rows: 4)
    private static let loaded = loadSheet("batter-form-c", rows: 4)

    private static let measured = loadSheet("batter-finish-a", rows: 4)
    private static let quick = loadSheet("batter-finish-b", rows: 4)
    private static let extended = loadSheet("batter-finish-c", rows: 4)

    private static func loadSheet(_ name: String, rows: Int) -> [UInt8]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "MatchArt"),
              let image = UIImage(contentsOfFile: url.path)?.cgImage,
              image.width == 2560, image.height == rows * 144, image.bitsPerPixel == 8,
              image.bytesPerRow == image.width, let data = image.dataProvider?.data,
              CFDataGetLength(data) == image.width * image.height,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height))
    }

    let pixels: InplaySpritePixels
    var image: UIImage { pixels.image }
    var texture: SKTexture { pixels.texture }
    private init(_ image: UIImage) { pixels = InplaySpritePixels(image) }

    // Check the shared contact sheet too. A personal prefix alone cannot finish a swing.
    static func readySwing(left: Bool, appearance: PlayerAppearance, number: Int, form: InplayForm) -> HitRunArt? {
        guard sheet != nil else { return nil }
        return resolve(.swing(left: left, phase: 0), appearance: appearance, number: number, form: form)
    }

    static func resolve(_ frame: HitRunFrame, appearance: PlayerAppearance, number: Int,
                        form: InplayForm = .basic, finish: InplayForm? = nil) -> HitRunArt? {
        resolve(frame, colors: InplayColors(appearance), number: number, kit: appearance.uniformColor,
                style: appearance.uniformStyle, form: form, finish: finish)
    }

    static func resolve(_ frame: HitRunFrame, colors: InplayColors, number: Int, kit: Int,
                        style: GameUniformStyle?, form: InplayForm = .basic, finish: InplayForm? = nil) -> HitRunArt? {
        let isBunt = HitRunFrame.buntFrames.contains(frame.index)
        let isTake = PlateTake.frames.contains(frame.index)
        let isChange = PlateChange.frames.contains(frame.index)
        guard (0...108).contains(frame.index) || isBunt || isTake || isChange else { return nil }
        // One row per hair/side pair. Both contact cells and the first step stay on v09.
        let prefix: [UInt8]? = switch frame.index < 12 ? form : .basic {
        case .basic: nil
        case .compact: compact
        case .loaded: loaded
        }
        let suffix: [UInt8]? = switch (18...31).contains(frame.index) ? finish : nil {
        case .basic: measured
        case .compact: quick
        case .loaded: extended
        case nil: nil
        }
        let partial = isChange ? change : isTake ? take : isBunt ? bunt : prefix ?? suffix
        if (isBunt || isTake || isChange) && partial == nil { return nil }
        guard let sheet = partial ?? sheet else { return nil }
        let group = ((colors.cut ?? 0) >= 4 ? 2 : 0) + (frame.left ? 1 : 0)
        let variant = prefix != nil ? form : (suffix != nil ? finish : nil)
        let key = "\(variant?.rawValue ?? "-"):\(group):\(frame.index):\(colors.key):\(number):\(kit):\(style?.id ?? "")" as NSString
        if let value = cache.object(forKey: key) { return value }
        let palette = makePalette(colors: colors, number: number, kit: kit, style: style)
        let row: Int
        if isChange {
            row = group * 6 + (frame.index - PlateChange.frames.lowerBound) / 16
        } else if isTake {
            row = group * 3 + (frame.index - PlateTake.frames.lowerBound) / 16
        } else {
            row = partial == nil ? group * 7 + frame.index / 16 : group
        }
        let start = row * 144 * 2560 + frame.index % 16 * 160
        // The sheet has one byte per pixel and the palette covers all 256 indices.
        var data = Data(count: 160 * 144 * MemoryLayout<UInt32>.stride)
        data.withUnsafeMutableBytes { bytes in
            let pixels = bytes.bindMemory(to: UInt32.self)
            sheet.withUnsafeBufferPointer { source in
                palette.withUnsafeBufferPointer { table in
                    for y in 0..<144 {
                        let row = start + y * 2560
                        let output = y * 160
                        for x in 0..<160 {
                            pixels[output + x] = table[Int(source[row + x])]
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(width: 160, height: 144, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let result = HitRunArt(UIImage(cgImage: cg))
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.setObject(result, forKey: key, cost: data.count * 4)
        return result
    }

    static func makePalette(colors: InplayColors, number: Int, kit: Int, style: GameUniformStyle?) -> [UInt32] {
        func color(_ hex: Int, _ light: Double = 1) -> UInt32 {
            func channel(_ shift: Int) -> UInt32 { UInt32(min(255, Double((hex >> shift) & 255) * light)) }
            return channel(16) | channel(8) << 8 | channel(0) << 16 | 0xff000000
        }
        var table = [UInt32](repeating: 0, count: 256)
        let jersey = style?.body ?? kit
        for i in 0..<16 {
            let t = Double(i) / 15
            if i < 15 { table[i + 1] = color(i < 4 ? 0x0b1621 : 0xfffaec, i < 4 ? 0.6 + 3 * t : t) }
            table[16 + i] = color(jersey, 0.37 + t * 1.18)
            table[32 + i] = color(style?.cap ?? kit, 0.4 + t * 1.25)
            table[48 + i] = color(colors.hair, 0.35 + t * 1.35)
            table[64 + i] = color(0xffb653, t * 1.35)
            table[80 + i] = color(style?.pants ?? 0xfff4df, t * 1.05)
            table[96 + i] = color(colors.skin, t)
            table[112 + i] = color(0xd08145, t * 1.16)
        }
        let digits = [0o75557,0o26227,0o71747,0o71717,0o55711,0o74717,0o74757,0o71111,0o75757,0o75717]
        for i in 0..<30 {
            let digit = i < 15 ? number / 10 : number % 10
            let visible = (0...99).contains(number) && (i >= 15 || number >= 10)
            let ink = visible && digits[digit] & (1 << (14 - i % 15)) != 0
            table[160 + i] = color(ink ? style?.ink ?? 0xfff6dc : jersey)
        }
        return table
    }
}

/// Uses the time left in the existing receipt. This never starts or resolves a pitch.
struct PlateReturn {
    let age: Double
    let compact: Bool
    private var lift: Double { compact ? 0.19 : 0.55 }
    private var release: Double { compact ? 0.31 : 0.83 }
    private var caught: Double { compact ? 0.59 : 1.48 }

    static func eligible(outcome: String?, reduced: Bool, live: Bool, regular: Bool) -> Bool {
        live && !reduced && regular && (outcome == "볼" || outcome == "루킹 스트라이크" || outcome == "헛스윙")
    }

    static func replay(_ event: ManagerMatchEvent?, pitch: ManagerSpectatorPlayback.PitchFrame?,
                       reduced: Bool) -> Self? {
        guard !reduced, let event, event.presentation != nil, let pitch,
              event.pitches.indices.contains(pitch.index), pitch.index < event.pitches.count - 1,
              let age = pitch.callAge(in: event) else { return nil }
        switch event.pitches[pitch.index] {
        case .ball, .calledStrike, .swingingStrike: return Self(age: age, compact: true)
        case .foul, .inPlay: return nil
        }
    }

    private func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
    var gather: Double { smooth((age - lift) / (release - lift)) }
    var relax: Double { smooth((age - release) / (compact ? 0.23 : 0.36)) }
    var give: Double {
        let span = compact ? 0.05 : 0.14
        return smooth((age - caught + span * 0.35) / span) * (1 - smooth((age - caught) / (2 * span)))
    }
    var flight: Double? {
        guard age >= release, age < caught else { return nil }
        return (age - release) / (caught - release)
    }

    func ball(from start: CGPoint, to target: CGPoint, rise: CGFloat) -> CGPoint? {
        guard let t = flight else { return nil }
        return CGPoint(x: start.x + (target.x - start.x) * t,
                       y: start.y + (target.y - start.y) * t + 4 * t * (1 - t) * rise)
    }

    static let catcherFrames: [FieldSpriteMotion] = [
        .init(facing: .north, stage: .gather, progress: 1, willThrow: true),
        .init(facing: .north, stage: .windup, progress: 0.7),
        .init(facing: .north, stage: .release, progress: 1),
        .init(facing: .north, stage: .followThrough, progress: 0.64),
        .init(facing: .north, stage: .catchBall)
    ]
    var catcher: FieldSpriteMotion? {
        guard age >= 0.14 else { return nil }
        return Self.catcherFrames[age < 0.21 ? 0 : age < 0.29 ? 1 : age < 0.36 ? 2 : age < 0.51 ? 3 : 4]
    }
}
