import SwiftUI

@MainActor enum InplayBallTrail {
    /// 구장 좌표계에서만 표본을 읽는다. 카메라 이동이나 이전 재생 프레임은 궤적에 포함하지 않는다.
    static func flight(_ replay: InplayReplay, at time: Double) -> Range<Double>? {
        guard time >= 0 else { return nil }
        switch replay {
        case .homeRun(let event):
            return time < event.flight ? 0..<event.flight : nil
        case .field(let play):
            guard play.pitchEvent?.kind != .hitByPitch, time < play.duration else { return nil }
            if let ruling = play.review?.ruling, ruling.kind == .foul, time >= ruling.at { return nil }
            var start = 0.0
            var end = play.pickupAt
            if let error = play.misplay, time >= error.at, time < error.scatteredAt {
                start = error.at
                end = error.scatteredAt
            } else if time >= play.pickupAt {
                guard let pass = FieldSpriteAnimation.throwsIn(play).first(where: {
                    $0.releaseAt <= time && time < $0.receivedAt
                }) else { return nil }
                start = pass.releaseAt
                end = pass.receivedAt
            }
            // 촘촘한 바운드 표본은 연속으로 잇고, 멈춘 구간은 건너뛰지 않는다.
            for (a, b) in zip(play.ball, play.ball.dropFirst()) where a.point == b.point {
                if b.at <= time { start = max(start, b.at) }
                else { end = min(end, a.at); break }
            }
            if let ruling = play.review?.ruling, ruling.kind == .foul { end = min(end, ruling.at) }
            return time < end ? start..<end : nil
        }
    }

    static func points(replay: InplayReplay, time: Double, size: CGSize, leftIndex: Int?, swingLeft: Bool? = nil) -> [CGPoint] {
        guard let span = flight(replay, at: time), time > span.lowerBound else { return [] }
        let now = replay.ballPoint(time: time, size: size, leftIndex: leftIndex, swingLeft: swingLeft)
        return history(replay, time: time, size: size, leftIndex: leftIndex, swingLeft: swingLeft, ball: now, start: span.lowerBound)
    }

    static func history(_ replay: InplayReplay, time: Double, size: CGSize, leftIndex: Int?, swingLeft: Bool?,
                        ball: CGPoint, start: Double) -> [CGPoint] {
        func past(_ age: Double) -> CGPoint {
            replay.ballPoint(time: max(start, time - age), size: size, leftIndex: leftIndex, swingLeft: swingLeft)
        }
        let elapsed = time - start
        var path = [ball]
        var length = min(size.width, size.height) * 0.065
        var last = ball
        for frame in 1...4 {
            let age = min(elapsed, Double(frame) / 30)
            let p = past(age)
            let dx = p.x - last.x, dy = p.y - last.y
            let step = hypot(dx, dy)
            if step > length {
                path.append(CGPoint(x: last.x + dx * length / step, y: last.y + dy * length / step))
                break
            }
            path.append(p)
            length -= step
            if age >= elapsed || length <= 0 { break }
            last = p
        }
        return path.reversed()
    }
}

/// SpriteKit 실황과 Canvas 다시보기·홈런·파울에서 같은 공 중심과 강조 범위를 사용한다.
@MainActor struct InplayBallLook {
    struct Stroke {
        let from, to: CGPoint
        let width, opacity: Double
    }
    let ground: CGPoint
    let diameter, rimRadius, ballOpacity, arc, shadow: Double
    let strokes: [Stroke]
    static let halo: CGPath = {
        let path = CGMutablePath()
        for angle in [0.41, Double.pi + 0.41] {
            path.move(to: CGPoint(x: 7 * cos(angle), y: 7 * sin(angle)))
            path.addArc(center: .zero, radius: 7, startAngle: angle, endAngle: angle + 2.32, clockwise: false)
        }
        return path
    }()

    static func frame(_ replay: InplayReplay, at time: Double, size: CGSize, ball: CGPoint,
                      actors: [FieldReplaySprites.Actor], leftIndex: Int?, swingLeft: Bool?, reduced: Bool,
                      homeRunFenceTime: Double? = nil) -> Self {
        let ground: CGPoint
        let shadowEnd: Double
        var pocket = 0.0
        var outfieldOverlap = 0.0
        var markerOverlap = 0.0
        var faceOverlap = 0.0
        switch replay {
        case .field(let play):
            shadowEnd = .infinity
            // A fly can pass in front of an idle infielder, even when the
            // catch belongs to a teammate. Protect caps at their drawn positions.
            if play.battedBall?.kind.airborne == true || play.fly != nil {
                for (index, actor) in actors.prefix(9).enumerated() {
                    let foot = InplayFieldProjection.point(actor.point, size: size)
                    let unit = InplayFieldProjection.actorScale(actor.point, size: size)
                    let offset = actor.motion.waitingOffset
                    let height = (foot.y - ball.y) / unit + offset.y
                    let across = (foot.x - ball.x) / unit + offset.x
                    let body = index >= 6 || index == play.fielder
                    let distance = hypot(across, height - (body ? min(25, max(2, height)) : 19))
                    // Let the eyes show through only while the ball crosses the cap and face.
                    let face = min(1, max(0, (9 - hypot(across, height - 19)) / 5))
                    faceOverlap = max(faceOverlap, face * face * (3 - 2 * face))
                    let near = min(1, max(0, (32 - distance) / 21))
                    markerOverlap = max(markerOverlap, near * near * (3 - 2 * near))
                }
            } else if (6...8).contains(play.fielder), actors.indices.contains(play.fielder),
               time < play.releaseAt + 0.18 {
                let point = actors[play.fielder].point
                let foot = InplayFieldProjection.point(point, size: size)
                let unit = InplayFieldProjection.actorScale(point, size: size)
                let distance = hypot(foot.x - ball.x, foot.y - 14 * unit - ball.y) / unit
                let near = min(1, max(0, (34 - distance) / 20))
                let depth = min(1, max(0, (point.y - 45) / 25))
                let untilThrow = min(1, (play.releaseAt + 0.18 - time) / 0.18)
                outfieldOverlap = near * near * (3 - 2 * near) * depth * untilThrow
            }
            // A ground-ball gather can lift the ball across the thrower's face
            // before release. Keep one core on the path through the follow-through.
            if (2...5).contains(play.fielder), actors.indices.contains(play.fielder),
               play.battedBall?.kind.airborne != true, play.fly == nil, play.releaseAt > play.pickupAt,
               play.pitchEvent == nil, play.special == nil, play.appeal == nil, play.misplay == nil {
                let actor = actors[play.fielder]
                let foot = InplayFieldProjection.point(actor.point, size: size)
                let unit = InplayFieldProjection.actorScale(actor.point, size: size)
                let x = (foot.x - ball.x) / unit + actor.motion.waitingOffset.x
                let y = (foot.y - ball.y) / unit + actor.motion.waitingOffset.y
                let distance = hypot(x, y - min(20, max(4, y)))
                let near = min(1, max(0, (27 - distance) / 11))
                markerOverlap = near * near * (3 - 2 * near)
                let face = min(1, max(0, (10 - hypot(x, y - 16)) / 5))
                faceOverlap = face * face * (3 - 2 * face)
            }
            // A tag, pivot or relay can put the ball directly over a cap or
            // glove. Soften the ring while preserving the single live ball.
            let tag = !play.force && (1...3).contains(play.targetBase) && play.targetRunner != nil
            let transfer = play.secondThrow != nil || play.relay != nil
            if (tag || transfer), time >= play.releaseAt, play.releaseAt > play.pickupAt,
               play.special == nil, play.appeal == nil, play.pitchEvent == nil, play.misplay == nil,
               play.runningEvent?.walkOffAt == nil {
                for actor in actors {
                    let foot = InplayFieldProjection.point(actor.point, size: size)
                    let offset = InplayFieldProjection.runnerOffset(actor, size: size)
                    let unit = InplayFieldProjection.actorScale(actor.point, size: size)
                    let x = (foot.x + offset.x - ball.x) / unit
                    let y = (foot.y + offset.y - ball.y) / unit
                    let distance = hypot(x, y - min(24, max(3, y)))
                    let near = min(1, max(0, (21 - distance) / 11))
                    markerOverlap = max(markerOverlap, 0.91 * near * near * (3 - 2 * near))
                    let cap = min(1, max(0, (10 - hypot(x, y - 19)) / 5))
                    faceOverlap = max(faceOverlap, cap * cap * (3 - 2 * cap))
                    markerOverlap = max(markerOverlap, faceOverlap)
                }
            }
            // Let the ball settle inside the receiving mitt only on the final throw.
            // A cutoff or double-play pivot still has a live throw ahead.
            let received = play.secondThrow?.ballAt ?? play.ballAt
            if time >= received, play.targetRunner != nil, play.releaseAt > play.pickupAt,
               play.misplay == nil, play.special == nil, play.appeal == nil, play.pitchEvent == nil,
               play.runningEvent?.walkOffAt == nil {
                let age = min(1, (time - received) / 0.08)
                pocket = age * age * (3 - 2 * age)
            }
            ground = InplayFieldProjection.point(FieldNode.sample(play.ball, at: time), size: size)
        case .homeRun(let event):
            shadowEnd = homeRunFenceTime ?? event.fenceCrossedAt
            ground = InplayFieldProjection.point(event.ball(at: time), size: size)
        }
        let span = InplayBallTrail.flight(replay, at: time)
        var overlap = 0.0
        var path: [CGPoint] = []
        if !reduced, let span, time > span.lowerBound {
            path = InplayBallTrail.history(replay, time: time, size: size, leftIndex: leftIndex,
                                           swingLeft: swingLeft, ball: ball, start: span.lowerBound)
            for actor in actors {
                let foot = InplayFieldProjection.point(actor.point, size: size)
                let scale = InplayFieldProjection.actorScale(actor.point, size: size)
                let distance = hypot(foot.x - ball.x, foot.y - 17 * scale - ball.y)
                overlap = max(overlap, 1 - distance / (28 * scale + 9))
            }
        }
        // A straight throw to first can pass in front of a bystander even
        // after a bobble. Dim the wake separately as it follows the ball.
        var trailOverlap = 0.0
        if case .field(let play) = replay, play.targetBase == 1,
           play.battedBall?.kind == .ground, play.secondThrow == nil, play.relay == nil,
           play.runningEvent == nil, play.pitchEvent == nil, play.special == nil, play.appeal == nil,
           time >= play.releaseAt, time < play.ballAt {
            let thrower = play.misplay?.recoverer ?? play.fielder
            for (index, actor) in actors.prefix(9).enumerated() where index != thrower && index != play.receiver {
                let foot = InplayFieldProjection.point(actor.point, size: size)
                let unit = InplayFieldProjection.actorScale(actor.point, size: size)
                let shift = actor.motion.waitingOffset
                func cover(_ center: CGPoint) -> Double {
                    let x = (foot.x - center.x) / unit + shift.x
                    let y = (foot.y - center.y) / unit + shift.y
                    // The cap drops with the knees as a supporting fielder leans in.
                    let distance = hypot(x, y - min(19, max(12, y)))
                    let near = min(1, max(0, (17 - distance) / 9))
                    return near * near * (3 - 2 * near)
                }
                faceOverlap = max(faceOverlap, cover(ball))
                for point in path.dropLast() {
                    trailOverlap = max(trailOverlap, cover(point))
                }
            }
            markerOverlap = max(markerOverlap, faceOverlap)
        }
        return Self(size: size, ball: ball, ground: ground, path: path, overlap: overlap,
                    remaining: (span?.upperBound ?? time) - time, reduced: reduced, shadowTime: shadowEnd - time,
                    pocket: pocket, outfieldOverlap: outfieldOverlap, markerOverlap: markerOverlap,
                    faceOverlap: faceOverlap, trailOverlap: trailOverlap)
    }

    init(size: CGSize, ball: CGPoint, ground: CGPoint, path: [CGPoint], overlap: Double = 0,
         remaining: Double, reduced: Bool, shadowTime: Double = .infinity, pocket: Double = 0,
         outfieldOverlap: Double = 0, markerOverlap: Double = 0, faceOverlap: Double = 0,
         trailOverlap: Double = 0) {
        self.ground = ground
        func unit(_ value: Double) -> Double { min(1, max(0, value)) }
        let scale = max(0.8, min(size.width, size.height) / 400)
        let lift = unit((ground.y - ball.y) / (0.18 * size.height))
        let depth = ball.y / size.height
        let fence = size.height > size.width ? 0.42 : 0.35
        let contrast = max(unit((lift - 0.42) / 0.58), unit((fence - depth) / 0.085), overlap)
        let fade = reduced ? 0 : unit(remaining / 0.16)
        let emphasis = fade * (1 - markerOverlap)
        arc = contrast * emphasis * (1 - outfieldOverlap)
        let marker = (7.6 + 1.3 * unit((0.64 - depth) / 0.28) + lift)
            * scale * (1 - 0.38 * pocket) * (1 - 0.64 * outfieldOverlap)
        // Preserve a small, bright core when the ring fades against a cap.
        let dot = (1.45 + 0.50 * faceOverlap) * scale
        diameter = marker + (dot - marker) * markerOverlap
        ballOpacity = 1 - 0.06 * faceOverlap
        rimRadius = diameter / 2 + 0.65 - 0.40 * markerOverlap + 0.24 * faceOverlap
        shadow = (0.56 - 0.30 * lift) * unit(min(shadowTime, remaining) / 0.12)
        let tail = emphasis * (1 - trailOverlap)
        guard tail > 0, let past = path.first else { strokes = []; return }
        let speed = unit((hypot(ball.x - past.x, ball.y - past.y) / scale - 5) / 7)
        guard speed > 0 else { strokes = []; return }
        strokes = zip(path.reversed(), path.reversed().dropFirst()).enumerated().map { index, pair in
            let taper = 1 - Double(index) / 4
            return Stroke(from: pair.0, to: pair.1, width: 4.4 * scale * taper, opacity: 0.91 * tail * speed * taper)
        }
    }

    func draw(in context: GraphicsContext, at ball: CGPoint) {
        if shadow > 0 {
            let r = diameter * 0.56
            let rect = CGRect(x: ground.x - r, y: ground.y - r * 0.4, width: r * 2, height: r * 0.8)
            context.fill(Path(ellipseIn: rect), with: .color(.black.opacity(shadow)))
        }
        for stroke in strokes {
            var line = Path()
            line.move(to: stroke.from)
            line.addLine(to: stroke.to)
            context.stroke(line, with: .color(GameTheme.gold.opacity(stroke.opacity)),
                           style: StrokeStyle(lineWidth: stroke.width, lineCap: .round))
        }
        var local = context
        local.translateBy(x: ball.x, y: ball.y)
        let r = rimRadius
        local.fill(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2*r, height: 2*r)), with: .color(GameTheme.navy.opacity(ballOpacity)))
        if arc > 0 {
            local.scaleBy(x: (r + 2.2) / 7, y: (r + 2.2) / 7)
            local.stroke(Path(Self.halo), with: .color(GameTheme.navy.opacity(arc)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            local.stroke(Path(Self.halo), with: .color(GameTheme.gold.opacity(arc)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        var dot = context
        dot.opacity *= ballOpacity
        PixelBaseball.draw(in: dot, at: ball, diameter: diameter)
    }
}

extension MatchDetailedPlay {
    var reviewDisplayTimes:[Double] {
        let times = [0,decisionAt,duration] + (review?.ruling.map {[$0.at]+($0.bounceAt.map {[$0]} ?? [])} ?? [])
            + runners.flatMap {$0.nodes.map(\.at)} + runners.compactMap(\.retiredAt)
            + (appeal?.stages.map(\.at) ?? []) + (special.map { [$0.at]+($0.awardedAt.map {[$0]} ?? [])+($0.resumeAt.map {[$0]} ?? [])+$0.tags.map(\.at) } ?? [])
            + [controlAt] + (secondThrow.map {[$0.controlAt]} ?? [])
        return Array(Set(times.map {max(0,min(duration,$0))})).sorted()
    }

    /// 해당 타구의 전후만 읽는다. 후속 CPU 타석의 상태나 재판정을 섞지 않는다.
    func reviewDisplayMatch(at time:Double,saved:CareerMatch) -> CareerMatch? {
        guard let review,let before=review.before,let after=review.after else {return nil}
        if appeal != nil { return appealDisplayMatch(at:time,saved:saved) }
        if time >= duration {return after.displayMatch(saved)}
        var match=before.displayMatch(saved)
        let foul=review.ruling?.kind == .foul
        let deadAt=review.ruling?.at ?? .infinity
        if foul {
            if time >= deadAt {match.balls=after.balls;match.strikes=after.strikes}
            return match
        }
        var outs=before.outs
        let retired=runners.filter {$0.out && ($0.retiredAt ?? outAt) <= time}
        outs += retired.count
        let scored=runners.filter {!$0.out && $0.destination == 4 && $0.arrival <= time}.sorted {$0.arrival < $1.arrival}.prefix(runs).count
        if before.half.isMultiple(of:2) {match.awayScore += scored} else {match.homeScore += scored}
        match.outs=min(2,outs)
        var bases:[FieldRunnerProfile?]=[nil,nil,nil]
        for runner in runners where !retired.contains(where:{$0.from == runner.from}) {
            var base=runner.from
            if runner.destination > runner.from {
                for next in (runner.from+1)...runner.destination where (runner.arrival(at:next) ?? .infinity) <= time {base=next}
            }
            if (1...3).contains(base) {bases[base-1]=runner.profile}
        }
        if outs >= 3 {
            match.half=after.half;match.outs=after.outs;bases=after.runners
            match.homeOrder=after.homeOrder;match.awayOrder=after.awayOrder;match.completed=after.completed
        }
        match.runnerProfiles=bases;match.bases=bases.map {$0 != nil}
        return match
    }
}

struct MatchFieldReviewNotice: View {
    let play:MatchDetailedPlay
    let time:Double
    var body:some View {
        if let ruling=play.review?.ruling,time >= ruling.at,ruling.kind == .overthrow {
            VStack(alignment:.leading,spacing:8) {
                Text("볼 데드 · 투구 당시 위치에서 두 베이스").font(.headline).foregroundStyle(GameTheme.gold)
                ForEach(play.runners.sorted {$0.from < $1.from},id:\.from) {runner in
                    let source=runner.from == 0 ? "타자주자":"\(runner.from)루 주자"
                    let destination=runner.destination == 4 ? "홈":"\(runner.destination)루"
                    HStack(alignment:.top) {
                        Text(source).frame(maxWidth:.infinity,alignment:.leading)
                        Text(destination + (time >= runner.arrival ? " 도착":" 보장 · 이동 중"))
                            .foregroundStyle(time >= runner.arrival ? GameTheme.boardInk:GameTheme.gold)
                    }.font(.subheadline).fixedSize(horizontal:false,vertical:true)
                }
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(GameTheme.boardPanel)
                .foregroundStyle(GameTheme.boardInk).accessibilityElement(children:.contain)
                .accessibilityIdentifier("fieldAwardRoutes")
        }
    }
}

extension FieldReplayPresentation {
    static func reviewedPhase(_ play:MatchDetailedPlay,time:Double) -> String? {
        if let text = play.rulePhase(at:time) { return text }
        guard let review=play.review else {return nil}
        if let ruling=review.ruling,time >= ruling.at {
            if ruling.kind == .foul {return "파울 · 볼 데드 · 원래 루로 귀루"}
            if ruling.kind == .groundRuleDouble {return "인정 2루타 · 볼 데드 · 보장 진루 중"}
            if ruling.kind == .overthrow {return "덕아웃 악송구 · 볼 데드 · 보장 진루 중"}
        }
        let names=["투수","포수","1루수","2루수","3루수","유격수","좌익수","중견수","우익수"]
        if time < play.pickupAt {return nil}
        if review.heldAtSecond == true,time >= play.ballAt {return "2루수 포구 · 공 보유"}
        if let next=play.secondThrow,time >= play.ballAt {
            return time < next.releaseAt ? "2루수 포구 · 1루 재송구 준비"
                : time < next.ballAt ? "2루수 → 1루수 송구":"1루수 포구 · 베이스 터치 확인"
        }
        if let relay=play.relay,time >= play.releaseAt {
            return time < relay.receiveAt ? names[play.fielder]+" → "+names[relay.fielder]+" 중계"
                : time < relay.releaseAt ? names[relay.fielder]+" 포구 · 송구 준비"
                : time < play.ballAt ? names[relay.fielder]+" → "+names[play.receiver]+" 송구"
                : names[play.receiver]+" 포구 · 태그 확인"
        }
        if time < play.releaseAt {return names[play.fielder]+" 포구 · 송구 준비"}
        return time < play.ballAt ? names[play.fielder]+" → "+names[play.receiver]+" 송구"
            : names[play.receiver]+" 포구 · 주자와 베이스 확인"
    }
}

extension MatchHomeRun {
    var reviewDisplayTimes:[Double] {
        Array(Set([0,fenceCrossedAt,flight,duration]+runners.flatMap {$0.nodes.map(\.at)})).sorted()
    }
    func reviewDisplayMatch(at time:Double,saved:CareerMatch) -> CareerMatch? {
        guard let before=review?.before,let after=review?.after else {return nil}
        if time >= duration {return after.displayMatch(saved)}
        var match=before.displayMatch(saved),bases:[FieldRunnerProfile?]=[nil,nil,nil]
        let scored=runners.filter {$0.arrival <= time}.count
        if half.isMultiple(of:2) {match.awayScore += scored} else {match.homeScore += scored}
        for runner in runners where runner.arrival > time {
            var base=runner.from
            for next in (runner.from+1)...4 where (runner.arrival(at:next) ?? .infinity) <= time {base=next}
            if (1...3).contains(base) {bases[base-1]=runner.profile}
        }
        match.runnerProfiles=bases;match.bases=bases.map {$0 != nil};return match
    }
}

struct MatchFieldRulingOverlay:View {
    let play:MatchDetailedPlay
    let time:Double
    private var marks:[(String,FieldPoint,Bool)] {
        guard let ruling=play.review?.ruling else {return []}
        var marks:[(String,FieldPoint,Bool)]=[]
        if let at=ruling.bounceAt,let point=ruling.bouncePoint,time >= at {marks.append(("바운드",point,true))}
        if time >= ruling.at {
            let label:String
            switch ruling.kind {case .fairBase:label="페어";case .foul:label="파울";case .groundRuleDouble:label="장외";case .overthrow:label="볼 데드"}
            marks.append((label,ruling.point,false))
        }
        return marks
    }
    var body:some View {
        GeometryReader {geometry in
            ForEach(marks.indices,id:\.self) {index in
                let mark=marks[index],point=InplayFieldProjection.point(mark.1,size:geometry.size)
                let label=CGPoint(x:min(geometry.size.width-44,max(44,point.x+(mark.2 ? -48:48))),
                                  y:min(geometry.size.height-18,max(18,point.y+(mark.2 ? 30:-26))))
                Path {path in path.move(to:point);path.addLine(to:label)}
                    .stroke(GameTheme.gold.opacity(0.7),lineWidth:1)
                Circle().strokeBorder(GameTheme.gold,style:StrokeStyle(lineWidth:2,dash:mark.2 ? [3,3]:[]))
                    .frame(width:18,height:18).position(point)
                Text(mark.0).font(.caption.bold()).foregroundStyle(GameTheme.paper)
                    .padding(.horizontal,4).padding(.vertical,2).background(GameTheme.navy)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .fixedSize().position(label)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MatchHomeRunRulingOverlay:View {
    let event: MatchHomeRun
    let time: Double
    let camera: CGAffineTransform
    let fieldSize: CGSize

    // Keep the exact crossing point. Cut only the arcs that would paint over a cap.
    static func fenceRing(at point: CGPoint, avoiding caps: [CGRect]) -> Path {
        var radius: CGFloat = 9
        for cap in caps {
            let distance = hypot(point.x - cap.midX, point.y - cap.midY)
            radius = max(radius, cap.width / 2 + 3 - distance)
        }
        let bounds = CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius)
        var ring = Path(ellipseIn: bounds.insetBy(dx: 1, dy: 1)).strokedPath(.init(lineWidth: 2))
        for cap in caps where bounds.intersects(cap) {
            ring = ring.subtracting(Path(ellipseIn: cap))
        }
        return ring
    }

    var body: some View {
        if event.review != nil,time >= event.fenceCrossedAt {
            GeometryReader {geometry in
                let fieldPoint = InplayFieldProjection.point(event.ball(at: event.fenceCrossedAt), size: fieldSize).applying(camera)
                let point = CGPoint(x: fieldPoint.x * geometry.size.width / fieldSize.width,
                                    y: fieldPoint.y * geometry.size.height / fieldSize.height)
                let scale = geometry.size.width / fieldSize.width
                let caps = (6...8).map { index in
                    let head = InplayFoulTrace.Head(event.defender(index, at: time), in: fieldSize)
                    let center = head.center.applying(camera)
                    let screen = CGPoint(x: center.x * scale, y: center.y * geometry.size.height / fieldSize.height)
                    let radius = 11 * head.scale * scale * camera.a + 1
                    return CGRect(origin: screen, size: .zero).insetBy(dx: -radius, dy: -radius)
                }
                Self.fenceRing(at: point, avoiding: caps).fill(GameTheme.gold)
                Text("직접 장외").font(.caption.bold()).foregroundStyle(GameTheme.paper)
                    .padding(.horizontal,4).padding(.vertical,2).background(GameTheme.navy).fixedSize()
                    .position(x:min(geometry.size.width-36,max(36,point.x)),y:max(12,point.y-24))
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

// Shared display timing. The callers supply the official run count/IDs and the already saved motion.
struct InplayScoreboardTimeline: Equatable {
    struct Window: Equatable {
        let start: Double
        let lastHomeAt: Double
        var end: Double { lastHomeAt + 1.5 }
        func contains(elapsed: Double) -> Bool { elapsed.isFinite && elapsed >= start && elapsed < end }
    }

    let stopAt: Double
    let officialRuns: Int
    let window: Window?
    let scoringTimes: [Double]

    init(runners: [DetailedRunner], stopAt: Double, scale: Double = 1, officialRuns: Int,
         creditedIDs: Set<String>? = nil, homeOutAt: Double? = nil) {
        self.stopAt = stopAt
        self.officialRuns = max(0, officialRuns)
        guard stopAt.isFinite, stopAt > 0, scale.isFinite, scale > 0 else {
            window = nil; scoringTimes = []; return
        }
        let approaches = runners.compactMap { runner -> (start: Double, arrival: Double)? in
            guard runner.destination == 4,
                  let leg = Array(zip(runner.nodes, runner.nodes.dropFirst())).last(where: {
                      $0.0.point == DetailedFieldRules.bases[3] && $0.1.point != $0.0.point
                  }) else { return nil }
            let start = leg.0.at * scale
            let arrival = (runner.out ? (runner.retiredAt ?? homeOutAt ?? runner.arrival) : runner.arrival) * scale
            guard start.isFinite, arrival.isFinite, start >= 0, arrival > start, arrival <= stopAt + 0.000001 else { return nil }
            return (start, min(stopAt, arrival))
        }
        if let start = approaches.map(\.start).min(), let finish = approaches.map(\.arrival).max() {
            window = Window(start: start, lastHomeAt: finish)
        } else {
            window = nil
        }
        scoringTimes = Array(runners.filter { runner in
            runner.destination == 4 && !runner.out && (creditedIDs.map { $0.contains(runner.profile.id ?? "") } ?? true)
        }.map { $0.arrival * scale }.filter { $0.isFinite && $0 > 0 && $0 <= stopAt }.sorted().prefix(max(0, officialRuns)))
    }

    func visibleRuns(at elapsed: Double) -> Int {
        guard elapsed.isFinite, elapsed >= 0, stopAt.isFinite, stopAt > 0 else { return 0 }
        if elapsed >= stopAt { return officialRuns }
        return scoringTimes.prefix { $0 <= elapsed }.count
    }

    var moments: [Double] {
        scoringTimes + [stopAt] + (window.map { [$0.start, $0.lastHomeAt, $0.end] } ?? [])
    }
}

struct InplayScoreboardDisplay: Equatable {
    struct Team: Equatable {
        let id: String
        let name: String
        let total: Int
    }
    let away: Team
    let home: Team
    let half: Int
    /// Alternating away/home marks. Missing historical detail is represented by the caller, never inferred as zero.
    let marks: [String]
    var innings: Int { marks.count / 2 }
}

/// 구장 화면 전체를 매 프레임 다시 구성하지 않고 작은 전광판만 카메라를 관찰한다.
@MainActor @Observable final class InplayBoardCamera {
    private var projection = CGAffineTransform.identity
    private(set) var crossesBall = false

    func update(_ camera: CGAffineTransform, size: CGSize, crossing: Bool) {
        var next = camera
        next.tx /= max(1, size.width)
        next.ty /= max(1, size.height)
        if projection != next { projection = next }
        if crossesBall != crossing { crossesBall = crossing }
    }

    func transform(in size: CGSize) -> CGAffineTransform {
        var result = projection
        result.tx *= size.width
        result.ty *= size.height
        return result
    }
}

/// 구장 확대와 무관한 전광판 좌표계. 세로·가로 모두 원화 슬롯을 기준으로 펼친다.
struct InplayScoreboardLayout {
    let table: CGRect
    let collapse: CGRect

    static func homeRunBanner(in size: CGSize, above slot: CGRect) -> CGRect {
        let scene = size.height > size.width ? InplayFieldLayout.portrait : .wide
        let scale = size.width / scene.sceneSize.width
        let height = min(28 * scale, slot.minY * 0.8)
        return CGRect(x: size.width * 0.24, y: min(8 * scale, (slot.minY - height) / 2),
                      width: size.width * 0.52, height: height)
    }

    // Keep the result on the stadium fascia and clear of both scoreboard controls.
    func managerHomeRunBanner(in size: CGSize, slot: CGRect, compactCamera: CGAffineTransform?) -> CGRect {
        let height: CGFloat = 40
        if let compactCamera {
            let toggle = slot.insetBy(dx: 0, dy: min(0, slot.height / 2 - 22)).applying(compactCamera)
            let width = min(272, max(1, size.width - 12))
            let y = toggle.minY >= height + 4 ? (toggle.minY - height) / 2 : max(2, toggle.maxY + 4)
            return CGRect(x: (size.width - width) / 2, y: y, width: width, height: height)
        }
        let end = collapse.minX - 6
        let width = min(272, max(1, end - 4), max(table.width - 50, 206))
        return CGRect(x: end - width, y: (table.minY - height) / 2, width: width, height: height)
    }

    init(size: CGSize, slot: CGRect, row: CGFloat, largeText: Bool) {
        let width = min(320, max(1, size.width - 16) * (largeText ? 1 : 0.82))
        let height = row * 3 + 8
        let x = min(size.width - width - 4, max(4, slot.midX - width / 2))
        let banner = Self.homeRunBanner(in: size, above: slot)
        let top = max(44, banner.maxY + 4, slot.midY - height / 2)
        table = CGRect(x: x, y: top, width: width, height: height)
        // 작은 화면에서는 버튼이 회차나 홈런 문구를 덮지 않도록 옆으로 비킨다.
        var button = CGRect(x: table.maxX - 44, y: top - 44, width: 44, height: 44)
        if button.intersects(banner.insetBy(dx: -4, dy: -4)) {
            button.origin.x = min(size.width - 44, banner.maxX + 4)
        }
        collapse = button
    }
}

struct InplayStadiumScoreboard: View {
    enum Identifiers {
        case manager, player
        var board: String { self == .manager ? "managerSpectatorStadiumScoreboard" : "playerInplayStadiumScoreboard" }
        var toggle: String { self == .manager ? "managerSpectatorScoreboardToggle" : "playerInplayScoreboardToggle" }
        var scroll: String { self == .manager ? "managerGameInningsScroll" : "playerInplayInningsScroll" }
        var totals: String { self == .manager ? "managerGameScore" : "playerInplayScoreboardTotals" }
        var inning: String { self == .manager ? "managerGameInning-" : "playerInplayBoardInning-" }
        var club: String { self == .manager ? "managerStadiumClub-" : "playerInplayStadiumClub-" }
    }
    let stadium: StadiumIdentity
    let size: CGSize
    let display: InplayScoreboardDisplay
    let automatic: Bool
    @Binding var manual: Bool?
    let identifiers: Identifiers
    var fallbackFrame: CGRect? = nil
    var schools: [School] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption2) private var rowHeight: CGFloat = 22
    @ScaledMetric(relativeTo: .caption2) private var cellWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .caption2) private var teamWidth: CGFloat = 94

    @Environment(InplayBoardCamera.self) private var camera: InplayBoardCamera?
    private var expanded: Bool { manual ?? automatic }
    private var row: CGFloat { min(rowHeight, 36) }
    private var cell: CGFloat { min(cellWidth, 36) }
    private var totalLabel: String { "원정 \(display.away.total), 홈 \(display.home.total)" }
    private var current: Int { max(0, min(display.innings - 1, display.half / 2)) }

    var body: some View {
        let original = InplayStadiumArt.scoreboard(stadium, in: size)?.frame
            ?? fallbackFrame ?? CGRect(x: size.width * 0.3, y: 12, width: size.width * 0.4, height: 40)
        let layout = InplayScoreboardLayout(size: size, slot: original, row: row, largeText: typeSize.isAccessibilitySize)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(ManagerInfoPalette.canvas).frame(width: original.width, height: original.height)
                .position(x: original.midX, y: original.midY).allowsHitTesting(false).accessibilityHidden(true)
            if expanded {
                // 불투명한 표 한 장만 확대한다. 이전 표가 남거나 배경이 비치지 않게 한다.
                inningBoard(width: layout.table.width, height: layout.table.height)
                    .position(x: layout.table.midX, y: layout.table.midY)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .scale(scale: 0.94, anchor: UnitPoint(
                            x: layout.table.midX / max(1, size.width), y: layout.table.midY / max(1, size.height))),
                        removal: .identity))
                Button { manual = false } label: {
                    Image(systemName: "chevron.up").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ManagerInfoPalette.gold)
                        .frame(width: 44, height: 44).background(ManagerInfoPalette.canvas)
                        .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("전광판 축소").accessibilityIdentifier(identifiers.toggle)
                    .position(x: layout.collapse.midX, y: layout.collapse.midY)
                    .transition(.identity)
            } else {
                VStack(spacing: 0) {
                    compactRow(display.away, height: max(1, (original.height - 4) / 2))
                    compactRow(display.home, height: max(1, (original.height - 4) / 2))
                }.padding(.horizontal, 4).padding(.vertical, 2)
                    .frame(width: original.width, height: original.height)
                    .foregroundStyle(ManagerInfoPalette.ink).background(ManagerInfoPalette.canvas)
                    .overlay(Rectangle().strokeBorder(ManagerInfoPalette.gold, lineWidth: 1))
                    .accessibilityElement(children: .ignore).accessibilityLabel(totalLabel)
                    .accessibilityIdentifier(identifiers.board)
                    .allowsHitTesting(false)
                    .position(x: original.midX, y: original.midY)
                    .transition(.identity)
                Button { manual = true } label: {
                    Color.clear.frame(width: max(44, original.width), height: max(44, original.height))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("전광판 확대")
                    .accessibilityValue("원정 \(display.away.name) \(display.away.total), 홈 \(display.home.name) \(display.home.total)")
                    .accessibilityIdentifier(identifiers.toggle)
                    .position(x: original.midX, y: original.midY)
                    .transition(.identity)
            }
        }.frame(width: size.width, height: size.height)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expanded)
            .transformEffect(expanded ? .identity : camera?.transform(in: size) ?? .identity)
            .opacity(camera?.crossesBall == true ? 0.22 : 1)
            .clipped()
    }

    private func compactRow(_ team: InplayScoreboardDisplay.Team, height: CGFloat) -> some View {
        HStack(spacing: 3) {
            crest(team, size: min(12, height))
            Text(team.name).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 1)
            Text(team.total.formatted()).contentTransition(.numericText()).foregroundStyle(ManagerInfoPalette.gold)
        }.font(.system(size: min(10, height * 0.8), weight: .semibold, design: .monospaced)).monospacedDigit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inningBoard(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Text("구단 ↔").foregroundStyle(ManagerInfoPalette.muted).frame(height: row)
                clubRow(display.away, home: false)
                clubRow(display.home, home: true)
            }.frame(width: min(110, min(teamWidth, width * 0.38)), alignment: .leading)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(0..<display.innings, id: \.self) { inning in
                            VStack(spacing: 0) {
                                Text(String(inning + 1)).foregroundStyle(ManagerInfoPalette.gold).frame(height: row)
                                Text(display.marks[inning * 2]).frame(height: row)
                                Text(display.marks[inning * 2 + 1]).frame(height: row)
                            }.frame(width: cell).id(inning)
                                .background(inning == current ? ManagerInfoPalette.rule.opacity(0.35) : .clear)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(inning + 1)회, 원정 \(display.marks[inning * 2]), 홈 \(display.marks[inning * 2 + 1])")
                                .accessibilityIdentifier(identifiers.inning + String(inning + 1))
                        }
                    }
                }.scrollIndicators(.visible).clipped().accessibilityIdentifier(identifiers.scroll)
                    .onAppear { reader.scrollTo(current, anchor: .center) }
                    .onChange(of: current) { _, value in reader.scrollTo(value, anchor: .center) }
            }
            VStack(spacing: 0) {
                Text("R").frame(height: row)
                Text(display.away.total.formatted()).contentTransition(.numericText()).fontWeight(.bold).frame(height: row)
                Text(display.home.total.formatted()).contentTransition(.numericText()).fontWeight(.bold).frame(height: row)
            }.foregroundStyle(ManagerInfoPalette.gold).frame(width: cell)
                .background(ManagerInfoPalette.canvas).accessibilityElement(children: .ignore)
                .accessibilityLabel(totalLabel).accessibilityIdentifier(identifiers.totals)
        }.font(.system(.caption2, design: .monospaced)).monospacedDigit().foregroundStyle(ManagerInfoPalette.ink)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(4).frame(width: width, height: height).background(ManagerInfoPalette.canvas)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.gold, lineWidth: 1))
            .accessibilityElement(children: .contain).accessibilityIdentifier(identifiers.board)
    }

    private func clubRow(_ team: InplayScoreboardDisplay.Team, home: Bool) -> some View {
        HStack(spacing: 3) {
            crest(team, size: min(20, row - 2))
            Text(team.name).fixedSize(horizontal: false, vertical: true)
        }.frame(height: row).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((home ? "홈 " : "원정 ") + team.name)
            .accessibilityIdentifier(identifiers.club + (home ? "home" : "away"))
    }

    @ViewBuilder private func crest(_ team: InplayScoreboardDisplay.Team, size: CGFloat) -> some View {
        if identifiers == .player {
            MatchTeamCrest(teamID: team.id, name: team.name, schools: schools)
                .frame(width: size, height: size).accessibilityHidden(true)
        } else if let club = ClubIdentity.resolve(teamID: team.id) {
            Image(club.asset).resizable().interpolation(.none).scaledToFit()
                .frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// Scoreboard projection for an individual career play, separate from the pitch HUD and persisted innings.
struct PlayerInplayScoreboard {
    let timeline: InplayScoreboardTimeline?
    let before: InplayScoreboardDisplay
    let completedScore: (away: Int, home: Int)?
    var schools: [School] = []

    func projection(at elapsed: Double, resolved: Bool) -> InplayScoreboardDisplay {
        let runs: Int
        if let timeline {
            runs = timeline.visibleRuns(at: elapsed)
        } else if resolved, let completedScore {
            runs = max(0, before.half.isMultiple(of: 2) ? completedScore.away - before.away.total : completedScore.home - before.home.total)
        } else {
            runs = 0
        }
        var marks = before.marks
        let home = !before.half.isMultiple(of: 2)
        if marks.indices.contains(before.half), let start = Int(marks[before.half]) {
            marks[before.half] = String(start + runs)
        }
        return InplayScoreboardDisplay(
            away: .init(id: before.away.id, name: before.away.name, total: before.away.total + (home ? 0 : runs)),
            home: .init(id: before.home.id, name: before.home.name, total: before.home.total + (home ? runs : 0)),
            half: before.half, marks: marks)
    }

    @MainActor func board(stadium: StadiumIdentity, size: CGSize, elapsed: Double, resolved: Bool, homeRun: Bool, manual: Binding<Bool?>) -> some View {
        let automatic = timeline?.window?.contains(elapsed: elapsed) ?? false
        let shown = projection(at: elapsed, resolved: resolved)
        return InplayStadiumScoreboard(stadium: stadium, size: size, display: shown,
                                     automatic: automatic, manual: manual, identifiers: .player,
                                     fallbackFrame: InplayStadiumArt.legacyScoreFrame(in: size, homeRun: homeRun),
                                     schools: schools)
            .overlay(alignment: .topLeading) {
                #if DEBUG
                if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
                   ProcessInfo.processInfo.arguments.contains("-qa-inplay-scoreboard-timing") {
                    Color.clear.frame(width: 1, height: 1)
                        .accessibilityElement(children: .ignore).accessibilityIdentifier("playerInplayScoreboardClock")
                        .accessibilityValue([
                            String(elapsed), timeline?.window.map { String($0.start) } ?? "",
                            timeline?.window.map { String($0.lastHomeAt) } ?? "",
                            timeline?.window.map { String($0.end) } ?? "",
                            String(automatic), String(manual.wrappedValue ?? automatic),
                            String(shown.away.total), String(shown.home.total),
                            shown.marks.indices.contains(shown.half) ? shown.marks[shown.half] : "—"
                        ].joined(separator: "/")).allowsHitTesting(false)
                }
                #endif
            }
    }
}

/// Refresh only the stadium overlay at recorded transitions, including the collapse after
/// SpriteKit has finished its last frame. The clock is the same monotonic time as the scene.
struct PlayerInplayScoreboardOverlay: View {
    let scoreboard: PlayerInplayScoreboard
    let stadium: StadiumIdentity
    let size: CGSize
    let origin: Double?
    let fixedTime: Double?
    let resolved: Bool
    let homeRun: Bool
    @Binding var manual: Bool?
    @State private var elapsed: Double = 0

    private struct Clock: Equatable {
        let origin: Double?
        let moments: [Double]
    }

    var body: some View {
        let clock = Clock(origin: fixedTime == nil ? origin : nil,
                          moments: Array(Set(scoreboard.timeline?.moments ?? [])).sorted())
        scoreboard.board(stadium: stadium, size: size, elapsed: fixedTime ?? elapsed,
                         resolved: resolved, homeRun: homeRun, manual: $manual)
            .task(id: clock) {
                guard let origin = clock.origin else {
                    elapsed = 0
                    return
                }
                elapsed = max(0, ProcessInfo.processInfo.systemUptime - origin)
                for moment in clock.moments where moment > elapsed {
                    let delay = max(0, origin + moment - ProcessInfo.processInfo.systemUptime)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard !Task.isCancelled else { return }
                    elapsed = max(moment, ProcessInfo.processInfo.systemUptime - origin)
                }
            }
    }
}
