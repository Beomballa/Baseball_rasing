import SpriteKit
import SwiftUI

/// 확정된 경기 정보를 장면으로 재생한다. 비행·접촉·포구가 끝난 시점을 호출자에게 알린다.
@MainActor final class BallparkScene: SKScene {
    private let ball = SKSpriteNode(texture: PixelBaseball.texture)
    private let receivedBall = SKSpriteNode(texture: PixelBaseball.texture)
    private let foulTrail = SKShapeNode()
    private let strikeZone = SKShapeNode()
    private let pitcher = SKSpriteNode()
    private let batter = SKSpriteNode()
    private let catcher = SKSpriteNode()
    private let mitt = SKSpriteNode()
    private var pitcherFrames: [SKTexture] = []
    private var swingLook: (appearance: PlayerAppearance, number: Int, left: Bool)?
    private var swingImpact: CGPoint?
    private var batterFrames: [SKTexture] = []
    private var sideTurn: [SKTexture] = []
    private var animateSideTurn = false
    private(set) var catcherArt: PlateCatcherArt?
    private var catcherFrames: [SKTexture] = []
    private var mittFrames: [SKTexture] = []
    private var hand = "right"
    private var role = PlayerRole.pitcher
    private var failedCatch = false
    private var bodyHit = false
    private var missAt: Double?
    private var ready = false
    private var batterSide = OpponentBatterSide.left
    private var lastPitcherFrame = -1
    private var preparationPhase = 0.0
    private var preparationTimeline: MatchInputTimeline?
    private var pitcherRecoveryAt: Double?
    private var fullBodyPitcher: FullBodyPitcherNode?
    private var battingForm: InplayForm = .basic
    private var battingFinish: InplayForm?
    private var pitchWindup: (started: Double, duration: Double, from: Double, launch: (Double) -> Void)?
    private var batRecovery: Double?
    private(set) var stadium = StadiumIdentity.legacy
    private var dress: StadiumSceneDress?
    private var liveScoreboard: StadiumLiveScoreboardNode?
    private(set) var stadiumBoardContent: StadiumBoardContent?
    enum PitchStage { case idle, preparing, flight, received }
    private(set) var pitchStage = PitchStage.idle
    private var contactAt = 0.0
    private struct PendingBatDecision {
        let animatesSwing: Bool
        let watching: Bool
        var reachedContact = false
        var turnPhase = 1.7
    }
    private var pendingBatDecision: PendingBatDecision?
    private var destination = CGPoint.zero
    private struct PitchFlight {
        let start: CGPoint, end: CGPoint
        let started: Double, duration: Double
        let code: String
        let reduced: Bool
        let receipt: Double
        let outcome: String?
        let foulBunt: Bool
        let fieldPlay: MatchDetailedPlay?
        let homeRun: MatchHomeRun?
        let arrival: (@MainActor () -> Void)?
        let completion: (@MainActor () -> Void)?
    }
    private struct BatterFlight {
        let timeline: MatchInputTimeline
        let start: CGPoint, end: CGPoint
        let code: String
        let reduced: Bool
        let receipt: Double
        let arrival: (@MainActor () -> Void)?
        let completion: (@MainActor () -> Void)?
    }
    private struct BatFinish {
        let at: Double
        let action: String, outcome: String
        let reduced: Bool
        let receipt: Double
        let play: MatchDetailedPlay?
        let homeRun: MatchHomeRun?
        let arrival: (@MainActor () -> Void)?
        let completion: @MainActor () -> Void
    }
    private struct ContactFlight {
        let play: MatchDetailedPlay?
        let homeRun: MatchHomeRun?
        let startedAt: Double
        let origin: CGPoint
        let reduced: Bool
        let arrival: (@MainActor () -> Void)?
        let completion: (@MainActor () -> Void)?
    }
    private var contactFlight: ContactFlight?
    private var foulFlight: InplayFoulTrace.Flight?
    private var foulLanding: (@MainActor () -> Void)?
    private(set) var fieldHandoff: FieldContactHandoff?
    private var pitchFlight: PitchFlight?
    private var batterFlight: BatterFlight?
    private var batFinish: BatFinish?
    private var pitchReceipt: (deadline: Double, completion: (@MainActor () -> Void)?)?

    /// The same delivery clock owns contact, the field cut and the call.
    func followFoul(onLanding: @escaping @MainActor () -> Void) -> InplayFoulTrace.Flight? {
        guard let foulFlight else { return nil }
        foulLanding = onLanding
        return foulFlight
    }

    /// 입력 시간표과 시간이 뒤로 흐르지 않는 동일한 경과 시간 기준를 사용해 프레임마다 연출을 진행한다.
    private let plateUmpire = SKSpriteNode()
    private let signHand = SKSpriteNode(color: UIColor(red: 0.94, green: 0.69, blue: 0.46, alpha: 1),
                                        size: CGSize(width: 3, height: 5))
    private var strike: (arrival: Double, third: Bool)?
    private var lastSet = 0.0
    private var pitchReduced = false
    private var livePitch = false
    private var cheeringSections: [SKSpriteNode] = []
    private var seatHeight: CGFloat = 0
    private var stadiumFixture = ""
    private var deckHitter: OnDeckHitter?
    private let lights = SKSpriteNode()
    private let deck = SKSpriteNode()
    private let bench = SKSpriteNode()
    private var crowdPhase = -1.0
    private var readyFielders: [(node: SKSpriteNode, frames: [SKTexture])] = []

    private func setFielders(windup: Double, flight: Double = 0) {
        guard livePitch, !readyFielders.isEmpty else { return }
        for fielder in readyFielders {
            let covers = leads.contains { $0.cover === fielder.node }
            let read = covers ? pitchSituation.fieldPhase(windup) : windup
            let frame = pitchReduced ? 0 : FielderReadiness.pitchFrame(windup: read, flight: flight)
            guard fielder.frames.indices.contains(frame) else { continue }
            let texture = fielder.frames[frame]
            if fielder.node.texture !== texture { fielder.node.texture = texture }
        }
    }
    private var infieldColors: [InplayColors] = []
    private struct LeadPair {
        let node: SKSpriteNode
        let base: Int
        let anchor: CGPoint
        let cover: SKSpriteNode?
        let reserved: Bool
    }
    private var leads: [LeadPair] = []
    var pitchSituation = PitchSituation.empty

    private func setLeads(windup: Double, flight: Double = 0) {
        guard livePitch else { return }
        let camera = role == .batter ? 1.0 : -1.0
        for pair in leads {
            let read = BaseLead(pair.base, windup: pitchReduced ? 0 : pitchSituation.leadPhase(windup), flight: flight, reserved: pair.reserved)
            let stride = size.width * (pair.base == 2 ? 0.012 : 0.017) * read.step * camera
            pair.node.position = CGPoint(x: pair.anchor.x + stride * read.advance.x,
                                         y: pair.anchor.y - stride * read.advance.y)
            pair.node.yScale = 1 - read.bend
            pair.node.zRotation = -0.046 * read.step * read.advance.x * camera
        }
    }

    func enableLivePitch(reduced: Bool) {
        livePitch = true
        pitchReduced = reduced
        if role == .pitcher {
            plateUmpire.size = CGSize(width: size.width * 0.333, height: size.width * 0.333)
            plateUmpire.position = point(0.5, 0.365)
            plateUmpire.zPosition = 1.8
            plateUmpire.name = "plateUmpire"
            BallparkArt.pose(plateUmpire, .plate, 0)
            if plateUmpire.parent == nil {
                plateUmpire.isHidden = true
                addChild(plateUmpire)
            }
            signHand.zPosition = 2.5
            signHand.isHidden = true
            if signHand.parent == nil { addChild(signHand) }
        }
    }

    private func setDefense(_ progress: Double) {
        guard livePitch else { return }
        let windup = BallparkMotion(pitchReduced ? 0 : progress)
        updateStands(windup.progress)
        // Pitcher motion and the ball share the planted foot. End the small nod before release.
        let glance = windup.check(first: leads.contains { $0.base == 1 }, third: leads.contains { $0.base == 3 })
        // SpriteKit is y-up. Convert the screen-space look before mirroring the pitcher's camera.
        let turn = pitchSituation.level > 0 ? -pitchSituation.glance(windup.progress, ordinary: glance) : glance
        pitcher.zRotation = (role == .pitcher ? -1 : 1) * 0.045 * turn
        pitcher.yScale = 1 - 0.042 * windup.answer
        setFielders(windup: progress)
        setLeads(windup: progress)
        if role == .pitcher {
            let center = hand == "left" ? 0.45 : 0.55
            mitt.position = point(center + windup.mitt.x, 0.475 - windup.mitt.y)
            catcher.yScale = 1 - 0.055 * windup.sign
            signHand.position = point(0.492 + 0.012 * windup.sign, 0.449 + 0.020 * windup.sign)
            signHand.zRotation = -0.36 * windup.sign
            signHand.isHidden = windup.sign < 0.18
        }
        if lastSet < 0.22 && progress >= 0.22 && progress < 0.65 { GameSound.shared.play(.fabric) }
        if lastSet < 0.78 && progress >= 0.78 && progress - lastSet < 0.65 { GameSound.shared.play(.cleat) }
        lastSet = progress
    }

    override func update(_ currentTime: TimeInterval) {
        #if DEBUG
            let measuredAt = MatchRenderMetrics.begin()
            defer { MatchRenderMetrics.end("spriteUpdate", started: measuredAt) }
        #endif
        advanceDelivery(at: ProcessInfo.processInfo.systemUptime)
    }

    /// 한 프레임의 준비→비행→접촉→완료를 순서대로 갱신한다.
    /// 앞 단계가 만든 상태를 같은 프레임의 뒤 단계에서 사용하므로 호출 순서를 유지한다.
    func advanceDelivery(at now: Double) {
        if let timeline = preparationTimeline { preparePitch(phase: timeline.phase(at: now), reduced: pitchReduced) }
        advanceWindup(at: now)
        advanceBatRecovery(at: now)
        advanceBatterFlight(at: now)
        advancePendingBatDecision(at: now)
        advancePitcherFlight(at: now)
        advanceStrike(at: now)
        advanceBatFinish(at: now)
        advanceTake(at: now)
        if let missAt { recoverPitch(age: now - missAt) }
        advanceReturn(at: now)
        advanceContactFlight(at: now)
        advanceFoulFlight(at: now)
        completeReceipt(at: now)
        if let started = pitcherRecoveryAt {
            applyContinuousPitcher(progress: PitcherMotionPlayback.progress(elapsed:now-started))
            if now - started >= PitcherMotionPlayback.duration { pitcherRecoveryAt = nil }
        }
    }

    /// 투구 준비 동작을 진행하고 릴리스 시점에 비행을 시작한다.
    private func advanceWindup(at now: Double) {
        if let windup = pitchWindup {
            let phase = min(1, max(0, (now - windup.started) / windup.duration))
            preparationPhase = (windup.from + (1 - windup.from) * phase) * 3
            setDefense(preparationPhase / 3)
            pitcherMotion(preparationPhase)
            showHeldBall()
            if phase >= 1 {
                pitchWindup = nil
                windup.launch(now)
            }
        }
    }

    /// 접촉 후 타자의 마무리 자세를 진행한다.
    private func advanceBatRecovery(at now: Double) {
        if let started = batRecovery {
            let phase = min(1, max(0, (now - started) / 0.32))
            batterMotion(2 + phase)
            if phase >= 1 { batRecovery = nil }
        }
    }

    /// 타자 시점의 비행을 입력 시간표과 같은 시계로 진행한다.
    private func advanceBatterFlight(at now: Double) {
        if let flight = batterFlight {
            let timeline = flight.timeline
            if now < timeline.releaseAt {
                pitchStage = .preparing
                ball.isHidden = true
                let windupPhase = (now - timeline.startedAt) / max(0.001, timeline.windup)
                setDefense(windupPhase)
                pitcherMotion(min(3.99, max(0, windupPhase) * 4))
            } else {
                if lastSet < 1 { setDefense(1) }
                pitcherRecoveryAt = pitcherRecoveryAt ?? timeline.releaseAt
                let t = min(1, max(0, (now - timeline.releaseAt) / (timeline.duration * MatchDelivery.contactPhase)))
                setFielders(windup: 1, flight: t)
                setLeads(windup: 1, flight: t)
                let depth = t / (2.4 - 1.4 * t)
                pitchStage = .flight
                ball.isHidden = false
                ball.position = MatchBallPath.point(
                    from: flight.start, to: flight.end, size: size, role: .batter, hand: hand, code: flight.code,
                    progress: t)
                ball.setScale(0.35 + depth * 0.9)
                if !flight.reduced, swingLook != nil, !failedCatch, !bodyHit,
                   batFinish?.action == "watch" || (batFinish == nil && (pendingBatDecision?.watching ?? true)) {
                    drawTake(PlateTake.tracking(t, form: battingForm))
                } else if batFinish == nil && batRecovery == nil {
                    batterMotion(min(1.7, max(0, (t - 0.48) / 0.52) * 1.7))
                }
                if bodyHit && !flight.reduced && t > 0.78 { braceForPitch((t - 0.78) / 0.22) }
                if now >= timeline.contactAt {
                    batterFlight = nil
                    pitchStage = .received
                    ball.position = flight.end
                    ball.isHidden = true
                    // 타격 확정은 뒤 단계가 접촉/포구를 구분한다. 같은 프레임에 미트 공을 먼저 표시하지 않는다.
                    if batFinish == nil && pendingBatDecision == nil { markArrival() }
                    if flight.completion != nil { pitchReceipt = (now + flight.receipt, flight.completion) }
                    flight.arrival?()
                }
            }
        }
    }

    /// 입력 동작만 이어 간다. 공의 결과와 소리는 저장이 끝난 뒤 확정 연출에서 처리한다.
    private func advancePendingBatDecision(at now: Double) {
        guard var decision = pendingBatDecision, contactAt > 0, now >= contactAt else { return }
        if !decision.reachedContact {
            decision.reachedContact = true
            pendingBatDecision = decision
            #if DEBUG
            MatchRenderMetrics.mark("career.batter.awaitingAtContact")
            #endif
        }
        guard decision.animatesSwing else { return }
        let phase = 1.7 + 0.29 * min(1, (now - contactAt) / 0.10)
        guard phase > decision.turnPhase else { return }
        decision.turnPhase = phase
        pendingBatDecision = decision
        batterMotion(phase)
    }

    /// 투수 시점의 비행을 진행하고 도착 후 포구 또는 인플레이로 넘긴다.
    private func advancePitcherFlight(at now: Double) {
        if let flight = pitchFlight {
            let t = min(1, max(0, (now - flight.started) / flight.duration))
            setFielders(windup: 1, flight: t)
            setLeads(windup: 1, flight: t)
            if fullBodyPitcher?.usesRefinedDelivery == true { applyContinuousPitcher(progress: 1 + t) }
            let kind = flight.fieldPlay?.battedBall?.kind
            let bunt = flight.foulBunt || kind == .bunt || kind == .buntPop
            let swing = flight.fieldPlay != nil || flight.homeRun != nil
                || ["헛스윙", "파울", "안타", "홈런", "범타"].contains(flight.outcome ?? "")
            animateSideTurn = swing && !bunt && !flight.reduced
            let third = livePitch && normalReceipt && flight.outcome == "삼진"
            if !flight.reduced, !swing, !bunt, !failedCatch, !bodyHit, Self.isTake(flight.outcome) || third {
                if !third { drawTake(PlateTake.tracking(t, form: battingForm)) }
                else { batterMotion(min(1.7, max(0, (t - 0.55) / 0.45) * 1.7)) }
                let p = min(1, t / 0.96)
                let reach = p * p * (3 - 2 * p)
                reachMitt(to: CGPoint(x: mittOrigin.x + (flight.end.x - mittOrigin.x) * reach,
                                      y: mittOrigin.y + (flight.end.y - mittOrigin.y) * reach), shock: 0)
            } else if batRecovery == nil {
                if bunt && t >= 0.62 { batterPose(4) }
                else { batterMotion(min(1.7, max(0, (t - 0.55) / 0.45) * 1.7)) }
            }
            ball.position = MatchBallPath.point(
                from: flight.start, to: flight.end, size: size, role: .pitcher, hand: hand, code: flight.code,
                progress: t)
            ball.setScale(1.1 - (2.4 * t / (1 + 1.4 * t)) * 0.4)
            if !flight.reduced && (failedCatch || bodyHit), t > 0.73 {
                braceForPitch(min(1, (t - 0.73) / 0.27))
            }
            if t >= 1 {
                pitchFlight = nil
                ball.position = flight.end
                if swing {
                    batterPose(bunt ? 5 : 2)
                    if !bunt { batRecovery = now }
                }
                if let play = flight.fieldPlay {
                    pitchStage = .received
                    startContact(
                        play, origin: CGPoint(x: flight.end.x / size.width, y: 1 - flight.end.y / size.height),
                        reduced: flight.reduced, arrival: flight.arrival, completion: flight.completion, startedAt: now)
                } else if let homeRun = flight.homeRun {
                    pitchStage = .received
                    startContact(
                        nil, homeRun: homeRun,
                        origin: CGPoint(x: flight.end.x / size.width, y: 1 - flight.end.y / size.height),
                        reduced: flight.reduced, arrival: flight.arrival, completion: flight.completion, startedAt: now)
                } else {
                    finishPitch(outcome: flight.outcome, foulBunt: flight.foulBunt, reduced: flight.reduced, now: now)
                    startReturn(flight.outcome, reduced: flight.reduced, now: now)
                    pitchReceipt = (now + flight.receipt, flight.completion)
                    flight.arrival?()
                }
            }
        }
    }

    /// 확정된 타격 입력을 접촉 시점까지 기다린 뒤 연출한다.
    private func advanceBatFinish(at now: Double) {
        if let finish = batFinish, finish.action == "swing", now < finish.at {
            batterMotion(min(1.99, max(1, 2 - (finish.at - now) / 0.18)))
        }
        if let finish = batFinish, now >= finish.at {
            batFinish = nil
            batterFlight = nil
            let hit = finish.play != nil || finish.homeRun != nil || ["파울", "안타", "홈런", "범타"].contains(finish.outcome)
            if hit, finish.action == "swing", swingLook != nil, contactAt > 0, !failedCatch, !bodyHit {
                swingImpact = CGPoint(x: destination.x / size.width, y: 1 - destination.y / size.height)
            }
            let origin = swingImpact ?? MatchPresentation.batContact(action: finish.action)
            if finish.action != "watch" { batterPose(finish.action == "bunt" ? 5 : 2) }
            if finish.action == "swing" { batRecovery = now }
            if finish.action == "watch" {
                if !finish.reduced, !hit, !failedCatch, !bodyHit, Self.isTake(finish.outcome) || finish.outcome == "삼진" {
                    takeReaction = (now, finish.outcome == "볼넷")
                } else { batterPose(0) }
            }
            if finish.play != nil || finish.homeRun != nil {
                startContact(
                    finish.play, homeRun: finish.homeRun, origin: origin,
                    reduced: finish.reduced, arrival: finish.arrival, completion: finish.completion, startedAt: now)
            } else {
                pitchStage = .received
                markArrival()
                if failedCatch || bodyHit {
                    showMissedCatch(reduced: finish.reduced, now: now)
                } else if finish.outcome == "파울" {
                    startFoul(origin: origin,
                              bunt: finish.action == "bunt", reduced: finish.reduced, now: now)
                } else if ["안타", "홈런", "범타"].contains(finish.outcome) {
                    GameSound.shared.contact()
                    receivedBall.isHidden = true
                } else {
                    GameSound.shared.play(.catchBall)
                }
                if ["안타", "홈런", "범타"].contains(finish.outcome) {
                    ball.removeAllActions()
                    receivedBall.isHidden = true
                    ball.position = point(origin.x, origin.y)
                    ball.isHidden = false
                    ball.run(
                        .sequence([
                            .move(
                                to: point(finish.action == "bunt" ? 0.54 : 0.7, finish.outcome == "홈런" ? 0.06 : 0.40),
                                duration: finish.reduced ? 0.1 : 0.26), .hide(),
                        ]))
                } else if finish.outcome != "파울" && !failedCatch && !bodyHit {
                    ball.isHidden = true
                }
                startReturn(finish.outcome, reduced: finish.reduced, now: now)
                pitchReceipt = (
                    now + finish.receipt,
                    { [weak self] in
                        guard let self else { return }
                        self.ball.isHidden = true
                        if finish.action == "swing" { self.batterPose(3) }
                        finish.completion()
                    }
                )
                finish.arrival?()
            }
        }
    }

    private func startFoul(origin: CGPoint, bunt: Bool, reduced: Bool, now: Double) {
        ball.removeAllActions()
        receivedBall.isHidden = true
        // With no saved direction, use a consistent camera-relative presentation.
        foulFlight = .init(startedAt: now, origin: origin, right: origin.x >= 0.5, bunt: bunt,
                           reduced: InplayFoulTrace.reducedMotion(system: reduced))
        GameSound.shared.contact()
    }

    private func advanceFoulFlight(at now: Double) {
        guard let flight = foulFlight else { return }
        let elapsed = now - flight.startedAt
        if elapsed >= InplayFoulTrace.duration, let landing = foulLanding {
            foulLanding = nil
            if let receipt = pitchReceipt {
                pitchReceipt = (max(receipt.deadline, now + InplayFoulTrace.hold), receipt.completion)
            }
            landing()
        }
        guard let sample = InplayFoulTrace.sample(at: elapsed, from: flight.origin,
                      towardRight: flight.right, bunt: flight.bunt, reduced: flight.reduced) else {
            foulFlight = nil
            foulTrail.isHidden = true
            ball.isHidden = true
            return
        }
        ball.position = point(sample.ball.x, sample.ball.y)
        ball.setScale(0.8)
        ball.isHidden = false
        let path = CGMutablePath()
        for dot in sample.trail {
            let center = point(dot.x, dot.y)
            path.addEllipse(in: CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3))
        }
        foulTrail.path = path
        foulTrail.isHidden = sample.trail.isEmpty
    }

    /// 타구가 수비 화면으로 이어질 좌표와 경과 시간을 넘긴다.
    private func advanceContactFlight(at now: Double) {
        if let contact = contactFlight {
            let elapsed = max(0, now - contact.startedAt)
            let p =
                contact.homeRun.map {
                    HomeRunPresentation.sourcePoint($0, time: elapsed, origin: contact.origin, size: size)
                }
                ?? contact.play.map {
                    FieldContactPresentation.sourcePoint($0, time: elapsed, origin: contact.origin, size: size)
                } ?? contact.origin
            ball.position = point(p.x, p.y)
            ball.setScale(contact.reduced ? 0.8 : max(0.5, 1 - elapsed * 0.6))
            if elapsed >= (contact.play.map { FieldContactPresentation.duration($0) } ?? 0.28) {
                contactFlight = nil
                fieldHandoff = FieldContactHandoff(startedAt: contact.startedAt, cutAt: now, sourcePoint: p)
                contact.arrival?()
                contact.completion?()
            }
        }
    }

    /// 포구 대기가 끝나면 등록된 완료 알림 함수을 한 번 호출한다.
    private func completeReceipt(at now: Double) {
        if let receipt = pitchReceipt, now >= receipt.deadline {
            clearReturn()
            pitchReceipt = nil
            // 판정 확인 뒤 투수는 세트 자세로 복귀한다. 같은 타석의 타격 마무리는 따로 유지한다.
            preparationPhase = 0
            if pitcherRecoveryAt == nil && fullBodyPitcher?.usesRefinedDelivery != true {pitcherPose(0)}
            receipt.completion?()
        }

    }

    override init(size: CGSize) {
        super.init(size: size)
        GameSound.shared.prepare()
        scaleMode = .aspectFit
        backgroundColor = UIColor(red: 0.09, green: 0.20, blue: 0.29, alpha: 1)
    }
    required init?(coder: NSCoder) { fatalError("Storyboard initialization is not used") }

    /// 기존 연출을 취소하고 현재 선수·투타 시점의 배경과 도트 자산을 구성한다.
    func configure(
        hand: String, kit: Int, role: PlayerRole = .pitcher, appearance: PlayerAppearance? = nil, jerseyNumber: Int = 1,
        batterSide: OpponentBatterSide = .left, opponent: InplayColors? = nil, cast: InplayCast = InplayCast(),
        teammateBatter: InplayIdentity? = nil, delivery: FullBodyPitcherNode.Usage = .game,
        pitchingForm: InplayForm = .basic, battingForm: InplayForm = .basic,
        pitchingFinish: InplayForm? = nil, battingFinish: InplayForm? = nil
    ) {
        cancelDelivery()
        self.battingForm = battingForm
        self.battingFinish = battingFinish
        livePitch = false
        cheeringSections.removeAll()
        readyFielders.removeAll()
        infieldColors = ["1B", "2B", "3B"].map { InplayColors(cast.defense[$0]?.appearance) }
        leads.removeAll()
        pitchSituation = .empty
        self.hand = hand
        self.role = role
        self.batterSide = batterSide
        stadiumFixture = cast.fixtureKey
        deckHitter = cast.onDeck
        lastPitcherFrame = -1
        fullBodyPitcher?.removeFromParent()
        fullBodyPitcher = nil
        size = MatchPitchProjection(role: role).size(width: 320)
        removeAllChildren()
        liveScoreboard=nil;stadiumBoardContent=nil
        guard let image = MatchArt.image(role == .batter ? "batter-field-v52" : "pitcher-field-v52") else {
            ready = false
            return
        }
        let texture = SKTexture(image: image)
        texture.filteringMode = .nearest
        let field = SKSpriteNode(texture: texture, size: size)
        field.position = CGPoint(x: size.width / 2, y: size.height / 2)
        field.name = "fixedStadiumBackground"
        // 좌투는 배경 시점도 반전해 마운드와 축발 위치가 어긋나지 않게 한다.
        field.xScale = role == .pitcher && hand == "left" ? -1 : 1
        addChild(field)
        let style = appearance ?? PlayerAppearance(kit: kit)
        swingLook = nil
        if role == .batter, let left = cast.batterLeft {
            swingLook = (teammateBatter?.appearance ?? style, teammateBatter == nil ? jerseyNumber : -1, left)
        }
        if role == .batter {
            addBackgroundFielders(appearance: style, cast: cast)
        }
        _ = BatterPlantMotion.geometry(progress: 0)
        let nativePitcher = FullBodyPitcherNode(role: role, appearance: style, number: jerseyNumber, hand: hand,
            opponent: role == .batter ? opponent : nil, usage: delivery, form: pitchingForm, finish: pitchingFinish)
        pitcherFrames = nativePitcher != nil ? [] :
            role == .pitcher
            ? PlayerMotionArt.textures(role: role, appearance: style, number: jerseyNumber, hand: hand)
            : OpponentMotionArt.textures(
                "opponent-pitcher-v52", columns: 4, rows: 2, ownKit: style.uniformColor,
                teamColor: style.opponentUniformColor, style: style.opponentUniformStyle, colors: opponent)
        let hasSwing = swingLook.map {
            HitRunArt.readySwing(left: $0.left, appearance: $0.appearance, number: $0.number, form: battingForm) != nil
        } ?? false
        batterFrames =
            role == .batter
            ? PlayerMotionArt.textures(role: role, appearance: teammateBatter?.appearance ?? style,
                                       number: teammateBatter == nil ? jerseyNumber : teammateBatter?.number, hand: hand, buntOnly: hasSwing)
            : OpponentMotionArt.textures(
                "opponent-batter-v116", columns: 3, rows: 2, ownKit: style.uniformColor,
                teamColor: style.opponentUniformColor, style: style.opponentUniformStyle, mirrored: batterSide == .right, colors: opponent)
        sideTurn = role == .pitcher ? OpponentMotionArt.textures(
            BatterTurn.sheet, columns: 6, rows: 4, ownKit: style.uniformColor,
            teamColor: style.opponentUniformColor, style: style.opponentUniformStyle,
            mirrored: batterSide == .right, colors: opponent, finish: battingFinish) : []
        sideTakes = role == .pitcher ? OpponentMotionArt.textures(
            PlateTake.sideSheet, columns: 6, rows: 4, ownKit: style.uniformColor,
            teamColor: style.opponentUniformColor, style: style.opponentUniformStyle,
            mirrored: batterSide == .right, colors: opponent) : []
        catcherArt = PlateCatcherArt.resolve(style, ownFielding: role == .pitcher)
        catcherFrames = catcherArt?.textures ?? []
        mittFrames = Array(catcherFrames.suffix(2))
        guard (nativePitcher != nil || pitcherFrames.count == (role == .pitcher ? 6 : 8)), batterFrames.count == (hasSwing ? 2 : 6), catcherFrames.count == 4
        else {
            ready = false
            return
        }
        pitcher.name = "animatedPitcher"
        pitcher.zPosition = 4
        pitcher.xScale = hand == "left" ? -1 : 1
        addChild(pitcher)
        if let rig = nativePitcher {
            pitcher.addChild(rig)
            fullBodyPitcher = rig
            pitcher.texture = nil
            pitcher.color = .clear
            pitcher.colorBlendFactor = 1
        } else {
            pitcher.color = .white
            pitcher.colorBlendFactor = 0
        }
        pitcherPose(0)
        batter.name = "animatedBatter"
        batter.zPosition = 3
        batter.isHidden = false
        addChild(batter)
        batterPose(0)
        if role == .pitcher {
            catcher.name = "plateCatcher"
            mitt.name = "plateMitt"
            catcher.texture = catcherFrames[0]
            catcher.size = CGSize(width: size.width * 0.22, height: size.height * 0.22)
            catcher.position = point(0.50, 0.41)
            catcher.zPosition = 2
            addChild(catcher)
            mitt.texture = mittFrames[0]
            mitt.size = CGSize(width: size.width * 0.09, height: size.height * 0.09)
            mitt.position = point(hand == "left" ? 0.45 : 0.55, 0.475)
            mitt.zPosition = 6
            addChild(mitt)
        }
        ball.name = "baseball"
        ball.zPosition = 8
        ball.size = CGSize(width: 10, height: 10)
        ball.isHidden = true
        addChild(ball)
        foulTrail.name = "foulBallTrail"
        foulTrail.strokeColor = .clear
        foulTrail.fillColor = UIColor(GameTheme.paper).withAlphaComponent(0.72)
        foulTrail.zPosition = ball.zPosition - 1
        foulTrail.isHidden = true
        addChild(foulTrail)
        strikeZone.name = "pitchStrikeZone"
        strikeZone.zPosition = 5
        strikeZone.strokeColor = UIColor(white: 1, alpha: 0.8)
        strikeZone.lineWidth = 0.65
        strikeZone.fillColor = .clear
        let a = arrivalPoint(x: 0.2, y: 0.2)
        let b = arrivalPoint(x: 0.8, y: 0.8)
        let path = CGMutablePath()
        // V266은 타자 외곽선만 바꾼다. 내부 격자와 투수 조준선은 기존 색을 유지한다.
        let border = SKShapeNode(rect: CGRect(x: a.x, y: b.y, width: b.x - a.x, height: a.y - b.y))
        border.name = "pitchStrikeZoneBorder"; border.zPosition = 5
        border.strokeColor = role == .batter ? UIColor(red: 82/255, green: 96/255, blue: 93/255, alpha: 1) : strikeZone.strokeColor
        border.lineWidth = strikeZone.lineWidth; border.fillColor = .clear
        addChild(border)
        for value in [0.4, 0.6] {
            let v = arrivalPoint(x: value, y: value)
            path.move(to: CGPoint(x: v.x, y: a.y))
            path.addLine(to: CGPoint(x: v.x, y: b.y))
            path.move(to: CGPoint(x: a.x, y: v.y))
            path.addLine(to: CGPoint(x: b.x, y: v.y))
        }
        strikeZone.path = path
        addChild(strikeZone)
        receivedBall.name = "receivedBaseball"
        receivedBall.zPosition = 9
        receivedBall.size = CGSize(width: 10, height: 10)
        receivedBall.isHidden = true
        addChild(receivedBall)
        ready = true
        setStadium(stadium)
    }
    /// 선수 동작은 유지하고 연습장 배경으로 바꾸며 경기용 장식을 제거한다.
    func usePracticeSetting() {
        livePitch = false
        cheeringSections.forEach { $0.removeFromParent() }
        cheeringSections.removeAll()
        plateUmpire.removeFromParent()
        signHand.removeFromParent()
        liveScoreboard?.removeFromParent();liveScoreboard=nil;stadiumBoardContent=nil
        guard let field = childNode(withName: "fixedStadiumBackground") as? SKSpriteNode else { return }
        field.childNode(withName: "clubStadiumBackdrop")?.removeFromParent()
        let image = role == .batter ? MatchArt.image("batting-practice-v75") : TrainingEnvironmentArt.image(.bullpen)
        if let image {
            let texture = SKTexture(image: image)
            texture.filteringMode = .nearest
            field.texture = texture
        }
        dress?.removeFromParent()
        dress = nil
        for i in 0..<3 { childNode(withName: "backgroundFielder-\(i)")?.removeFromParent() }
        if role == .pitcher { batter.isHidden = true }
    }
    /// Changes the venue layers without changing the fixed camera or moving actors.
    func setStadium(_ value: StadiumIdentity) {
        stadium = value
        dress?.removeFromParent()
        liveScoreboard?.removeFromParent();liveScoreboard=nil
        cheeringSections.forEach { $0.removeFromParent() }
        cheeringSections.removeAll()
        guard ready else { return }
        let field = childNode(withName: "fixedStadiumBackground") as? SKSpriteNode
        field?.childNode(withName: "clubStadiumBackdrop")?.removeFromParent()
        let separate = livePitch && role == .pitcher && plateUmpire.texture != nil
        let venue = MatchStadiumBackdropArt.art(stadium: value, role: role, separateUmpire: separate)
        plateUmpire.isHidden = !separate || venue == nil
        if let field, let venue {
            let backdrop = SKSpriteNode(texture: venue.texture, size: size)
            backdrop.name = "clubStadiumBackdrop"; backdrop.zPosition = 0.1
            field.addChild(backdrop)
        }
        let next = StadiumSceneDress(stadium: value, size: size, camera: role == .pitcher ? .pitcher : .batter,
                                    hasVenueBackdrop: venue != nil)
        next.zPosition = 1
        addChild(next)
        dress = next
        lights.removeFromParent()
        deck.removeFromParent()
        bench.removeFromParent()
        crowdPhase = -1
        if livePitch, !stadiumFixture.isEmpty {
            let light = BallparkAtmosphere(fixture: stadiumFixture, half: 0, close: false)
            lights.name = "parkLight"
            lights.color = UIColor(Color(hex: light.color))
            lights.colorBlendFactor = 1
            lights.alpha = light.opacity
            lights.position = point(0.5, 0.5)
            lights.size = size
            lights.zPosition = 0.5
            addChild(lights)
            let edge = size.width * (role == .pitcher ? 0.16 : 0.14)
            // Keep the practice circle clear of the pitch map and above the batting menu.
            let deckOnLeft = role == .pitcher ? batterSide.mapOnRight : swingLook?.left == true
            deck.name = "onDeck"
            deck.size = CGSize(width: edge, height: edge * 0.9)
            deck.position = point(deckOnLeft ? 0.092 : 0.908, role == .pitcher ? 0.386 : 0.40)
            deck.zPosition = 1.3
            deck.removeAllChildren()
            let circle = SKSpriteNode(texture: StandArt.circle.texture)
            circle.name = "onDeckCircle"
            let tile = CGRect(origin: .zero, size: deck.size)
            let mark = StandArt.circleRect(in: tile)
            circle.size = mark.size
            circle.position = CGPoint(x: 0, y: tile.midY - mark.midY)
            circle.zPosition = -0.05
            deck.addChild(circle)
            deck.isHidden = true
            addChild(deck)
            bench.name = "dugout"
            bench.size = CGSize(width: size.width * 0.22, height: size.width * 0.22 * 64 / 224)
            let benchOnLeft = role == .pitcher ? deckOnLeft : !deckOnLeft
            bench.position = point(benchOnLeft ? 0.117 : 0.883, role == .pitcher ? 0.266 : 0.184)
            bench.zPosition = 1.2
            bench.isHidden = true
            addChild(bench)
        }
        if let face=MatchStadiumBackdropArt.boardFace(stadium:value,role:role) {
            let mirrored = role == .pitcher && hand == "left"
            if livePitch {
                let rect = face.sceneRect(CGRect(origin: .zero, size: face.pixels.size), in: size, mirrored: mirrored)
                let width = min(rect.minX, size.width - rect.maxX) - 8
                if width > 20 {
                    for x in [width / 2, size.width - width / 2] {
                        let fans = SKSpriteNode()
                        fans.position = CGPoint(x: x, y: rect.midY)
                        fans.size = CGSize(width: width, height: width * 36 / 224)
                        seatHeight = rect.midY
                        fans.zPosition = 1.1
                        fans.isHidden = true
                        addChild(fans)
                        cheeringSections.append(fans)
                    }
                }
            }
            let board=StadiumLiveScoreboardNode(face:face,size:size,mirrored:mirrored)
            addChild(board);liveScoreboard=board;board.setContent(stadiumBoardContent)
        }
    }
    /// 투구 연출과 별도로 같은 장면의 확정 전·후 표시 값만 전달한다.
    func setStadiumBoard(_ value:StadiumBoardContent?) {
        stadiumBoardContent=value;liveScoreboard?.setContent(value)
        crowdPhase = -1
        updateStands(0)
    }

    func setOnDeck(_ hitter: OnDeckHitter?) {
        guard hitter != deckHitter else { return }
        deckHitter = hitter
        crowdPhase = -1
        updateStands(0)
    }

    private func updateStands(_ progress: Double) {
        guard let board = stadiumBoardContent, !board.completed, livePitch, !pitchReduced else {
            cheeringSections.forEach { $0.isHidden = true }
            deck.isHidden = true
            bench.isHidden = true
            crowdPhase = -1
            return
        }
        let sample = BallparkAtmosphere.sample(progress)
        guard sample != crowdPhase else { return }
        crowdPhase = sample
        let close = abs(board.homeScore - board.awayScore) <= 1
        let park = BallparkAtmosphere(fixture: stadiumFixture, half: board.half, close: close)
        let pulse = park.cheer(sample)
        for (i, fans) in cheeringSections.enumerated() {
            let team = i == 0 ? board.awayID : board.homeID
            fans.texture = StandArt.frame(.flags, pulse, team: team)?.texture
            fans.isHidden = fans.texture == nil
            fans.alpha = close ? 1 : 0.72
            fans.position.y = seatHeight
                + size.height * (close && park.late ? 0.012 : 0.005) * sin(sample * .pi)
        }
        guard !stadiumFixture.isEmpty else { return }
        let hitting = board.half.isMultiple(of: 2) ? board.awayID : board.homeID
        bench.texture = StandArt.frame(.bench, pulse, team: hitting)?.texture
        bench.isHidden = bench.texture == nil
        deck.texture = deckHitter?.swing(sample)?.texture
        deck.isHidden = deck.texture == nil
    }

    func setAutomaticRunner(_ profile: FieldRunnerProfile?, battingOwn: Bool, appearance: PlayerAppearance, number: Int) {
        setLead(profile, base: 2, battingOwn: battingOwn, appearance: appearance, number: number)
    }

    func setLead(_ profile: FieldRunnerProfile?, base: Int, battingOwn: Bool, appearance: PlayerAppearance,
                 number: Int, reserved: Bool = false) {
        guard (1...3).contains(base) else { return }
        for lead in leads where lead.base == base {
            lead.node.removeFromParent()
            if let cover = lead.cover {
                cover.removeFromParent()
                readyFielders.removeAll { $0.node === cover }
            }
        }
        leads.removeAll { $0.base == base }
        // The centre-field pitch camera faces the plate. Second base is behind the camera.
        if livePitch && base == 2 && role == .pitcher { return }
        let look = profile.flatMap { runner in
            runner.own ? appearance : runner.id.map { InplayIdentity.career($0, teamID: "").appearance }
        }
        let colors = InplayColors(look)
        let lead = FieldSpriteAnimation.lead(at: base)
        guard ready, let profile, let sample = FieldRasterArt.samples(lead, kind: "runner", left: false).first,
              let image = FieldRasterArt.image(sample,
                kit: battingOwn ? appearance.uniformColor : appearance.opponentUniformColor,
                skin: colors.skin, hair: colors.hair,
                number: profile.own ? number : 0, back: false,
                style: battingOwn ? appearance.uniformStyle : appearance.opponentUniformStyle) else { return }
        let height = size.width * (base == 2 ? 0.045 : 0.07)
        let detail = InplayPixelScale(coverage: height * InplayPixelScale.fieldPixels(size: size, view: view) / image.size.height)
        let node = SKSpriteNode(texture: InplaySpritePixels.source(image).sampled(detail).texture), frame = sample.frame
        node.name = base == 2 ? "automaticRunner-2" : "leadRunner-\(base)"
        node.anchorPoint = CGPoint(x: frame.pivot[0] / frame.rect[2], y: 1 - frame.pivot[1] / frame.rect[3])
        node.size = CGSize(width: height * frame.rect[2] / frame.rect[3], height: height)
        node.position = role == .batter ? point(0.571, 0.233) : point(0.5, 0.26)
        node.yScale = 1 - lead.runnerCompression
        var cover: SKSpriteNode?
        if livePitch {
            // Leave a sight line to the pitcher's arm between second and its runner.
            let foot: CGPoint
            if base == 2 {
                node.position = point(0.414, 0.31)
                foot = point(0.61, 0.30)
            } else if role == .batter {
                node.position = point(base == 1 ? 0.80 : 0.20, base == 1 ? 0.34 : 0.361)
                foot = point(base == 1 ? 0.865 : 0.135, 0.349)
            } else {
                node.position = point(base == 1 ? 0.109 : 0.891, 0.64)
                foot = point(base == 1 ? 0.044 : 0.956, 0.626)
                node.xScale = -1
            }
            cover = readyFielder(index: base + 1, foot: foot, height: height,
                                 colors: infieldColors[base - 1], appearance: appearance, own: !battingOwn)
            cover?.name = "baseCover-\(base)"
        }
        leads.append(LeadPair(node: node, base: base, anchor: node.position, cover: cover, reserved: reserved))
        node.zPosition = 2.2; addChild(node)
        setLeads(windup: 0)
    }


    private func addBackgroundFielders(appearance: PlayerAppearance, cast: InplayCast) {
        for (index, placement) in [(0.105, 0.295, 0.075), (0.637, 0.245, 0.045), (0.925, 0.295, 0.075)].enumerated() {
            let colors = InplayColors(cast.defense[["LF", "CF", "RF"][index]]?.appearance)
            let node = readyFielder(index: index + 6, foot: point(placement.0, placement.1),
                                    height: size.width * placement.2, colors: colors, appearance: appearance, own: false)
            node?.name = "backgroundFielder-\(index)"
        }
    }

    private func readyFielder(index: Int, foot: CGPoint, height: CGFloat, colors: InplayColors,
                              appearance: PlayerAppearance, own: Bool) -> SKSpriteNode? {
        let samples = FielderReadiness.frames.compactMap { frame in
            FieldRasterArt.samples(FielderReadiness.preparing(index, frame: frame), kind: "fielder", left: false).first
        }
        let textures = samples.compactMap { sample -> SKTexture? in
            guard let image = FieldRasterArt.image(sample, kit: own ? appearance.uniformColor : appearance.opponentUniformColor,
                skin: colors.skin, hair: colors.hair, number: 0, back: false,
                style: own ? appearance.uniformStyle : appearance.opponentUniformStyle) else { return nil }
            let detail = InplayPixelScale(coverage: height * InplayPixelScale.fieldPixels(size: size, view: view) / image.size.height)
            return InplaySpritePixels.source(image).sampled(detail).texture
        }
        guard let frame = samples.first?.frame, let texture = textures.first,
              textures.count == FielderReadiness.frames.count else { return nil }
        let node = SKSpriteNode(texture: texture)
        node.anchorPoint = CGPoint(x: frame.pivot[0] / frame.rect[2], y: 1 - frame.pivot[1] / frame.rect[3])
        node.size = CGSize(width: height * frame.rect[2] / frame.rect[3], height: height)
        node.position = foot
        node.zPosition = 2
        readyFielders.append((node, textures))
        addChild(node)
        return node
    }
    /// 조준 좌표를 현재 투타 시점의 화면 도착 좌표로 변환한다.
    func arrivalPoint(x: Double, y: Double) -> CGPoint {
        MatchPitchProjection(role: role).scenePoint(x: x, y: y, size: size)
    }
    private func markArrival() {
        receivedBall.texture = PixelBaseball.texture
        receivedBall.position = destination
        receivedBall.isHidden = failedCatch || bodyHit
    }
    /// 위쪽이 0인 정규화 좌표를 아래쪽이 0인 SpriteKit 좌표로 변환한다.
    private func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * size.width, y: (1 - y) * size.height) }
    private func pitcherPose(_ frame: Int) {
        guard fullBodyPitcher != nil || pitcherFrames.indices.contains(frame) else { return }
        if frame != lastPitcherFrame {
            if fullBodyPitcher == nil { pitcher.texture = pitcherFrames[frame] }
            lastPitcherFrame = frame
        }
        let pose = PitcherPresentationPose(role: role, frame: 0, hand: hand)
        let source = PitcherPresentationPose(role: role, frame: 0, hand: "right")
        let width = fullBodyPitcher?.authoredCanvas.map { $0 / 320 }
            ?? (fullBodyPitcher == nil ? pose.width : (role == .pitcher ? 0.44 : 0.19))
        pitcher.size = CGSize(width: size.width * width, height: size.width * width)
        // 좌우 배율(xScale)이 이미 반전하므로 기준점까지 다시 뒤집으면 축발이 마운드를 벗어난다.
        pitcher.anchorPoint = fullBodyPitcher?.registrationAnchor ?? CGPoint(x: source.pivot.x, y: 1 - source.pivot.y)
        pitcher.position = point(pose.foot.x, pose.foot.y)
        applyContinuousPitcher(progress: frame == 0 ? 0 : Double(frame) / (role == .pitcher ? 3 : 4))
    }
    // 전신 원화를 공유 시간축으로 선택하고 공은 해당 원화의 실제 손 위치를 따른다.
    private func pitcherMotion(_ phase: Double) {
        let last = role == .pitcher ? 5.0 : 7.0
        let p = min(last, max(0, phase))
        let frame = Int(p)
        if fullBodyPitcher != nil {
            // 전신의 접지·크기는 구성 때 고정했다. 정수 자세를 거치지 않고 현재 시각을 한 번 적용한다.
            lastPitcherFrame = frame
            applyContinuousPitcher(progress: p / (role == .pitcher ? 3 : 4))
        } else {
            pitcherPose(frame)
        }
    }
    private func applyContinuousPitcher(progress: Double) {
        fullBodyPitcher?.apply(progress:progress,canvas:pitcher.size.width,anchor:pitcher.anchorPoint)
    }
    private func showHeldBall() {
        // 양손을 모은 동안 공은 글러브 안에 숨기고 손을 분리한 뒤 표시한다.
        let separated = role == .pitcher && preparationPhase / 3 >= 0.40 && fullBodyPitcher?.hasVisibleHand != false
        ball.isHidden = !separated || fullBodyPitcher?.hasEmbeddedBall == true
        if separated {
            ball.position = displayedHandPoint()
            ball.setScale(1)
        }
    }
    /// 반전·크기·자세 이동을 모두 반영한 실제 손 위치에서 공을 출발시킨다.
    private func displayedHandPoint() -> CGPoint {
        if let fullBodyPitcher { return fullBodyPitcher.convert(fullBodyPitcher.handPoint, to:self) }
        let pose = PitcherPresentationPose(role: role, frame: max(0, lastPitcherFrame), hand: "right")
        let local = CGPoint(
            x: (pose.hand.x - pitcher.anchorPoint.x) * pitcher.size.width,
            y: (1 - pose.hand.y - pitcher.anchorPoint.y) * pitcher.size.height)
        return pitcher.convert(local, to: self)
    }
    private static func isTake(_ outcome: String?) -> Bool {
        outcome == "볼" || outcome == "루킹 스트라이크" || outcome == "볼넷"
    }

    private var normalReceipt = false
    private var returnAt: Double?
    private let returnBall = SKSpriteNode(texture: PixelBaseball.texture)
    private let throwingArm = SKShapeNode()

    private func startReturn(_ outcome: String?, reduced: Bool, now: Double) {
        guard PlateReturn.eligible(outcome: outcome, reduced: reduced, live: livePitch,
                                   regular: normalReceipt && !failedCatch && !bodyHit) else { return }
        returnAt = now
        returnBall.name = "catcherReturnBall"
        returnBall.zPosition = 7
        returnBall.isHidden = true
        addChild(returnBall)
    }

    private func clearReturn() {
        guard returnAt != nil else { return }
        returnAt = nil
        returnBall.removeFromParent()
        throwingArm.removeFromParent()
        if role == .pitcher {
            catcher.position = point(0.5, 0.41)
            catcher.texture = catcherFrames[0]
            mitt.texture = mittFrames[0]
            mitt.position = point(hand == "left" ? 0.45 : 0.55, 0.475)
            elbow.removeFromParent()
            sleeve.removeFromParent()
        }
        pitcher.position = pointForPitcher()
    }

    private func pointForPitcher() -> CGPoint {
        let pose = PitcherPresentationPose(role: role, frame: 0, hand: hand)
        return point(pose.foot.x, pose.foot.y)
    }

    private func advanceReturn(at now: Double) {
        guard let start = returnAt else { return }
        let pass = PlateReturn(age: now - start, compact: false)
        guard pass.age >= PlateTake.callDelay else { return }
        receivedBall.texture = PixelBaseball.location
        let rear = role == .batter
        // The close pitcher camera is mirrored for a left-hander. Keep the glove on the open side.
        let side = hand == "left" ? -1.0 : 1.0
        let target = rear ? point(0.5 + side * 0.018, 0.30) : point(0.5 + side * 0.08, 0.655)
        let release = rear ? point(0.54, 1.03) : point(0.459, 0.372)
        if !rear {
            let (shock, settle) = PlateTake.recoil(pass.age)
            let load = pass.gather - pass.relax
            let center = point(0.505 + 0.031 * pass.gather, 0.439 + 0.022 * pass.gather)
            catcher.position = point(0.5 - load * 0.008, 0.41 - load * 0.01)
            reachMitt(to: CGPoint(x: destination.x + (center.x - destination.x) * settle,
                                  y: destination.y + (center.y - destination.y) * settle - size.height * shock * 0.014),
                      shock: shock)
            if pass.gather > 0 && pass.relax < 1 {
                let arm = CGMutablePath()
                arm.move(to: point(0.48, 0.416))
                arm.addLine(to: point(0.467 - load * 0.018, 0.449 - load * 0.033))
                arm.addLine(to: point(0.505 - 0.046 * pass.gather + 0.032 * pass.relax,
                                      0.439 - 0.067 * pass.gather + 0.08 * pass.relax))
                throwingArm.strokeColor = sleeve.strokeColor
                throwingArm.lineWidth = size.width * 0.015
                throwingArm.lineCap = .round
                throwingArm.lineJoin = .round
                throwingArm.zPosition = 2.3
                throwingArm.path = arm
                if throwingArm.parent == nil { addChild(throwingArm) }
            } else { throwingArm.removeFromParent() }
        }
        if let position = pass.ball(from: release, to: target, rise: size.height * (rear ? 0.084 : 0.155)),
           let p = pass.flight {
            let edge = size.width * (rear ? 0.030 - p * 0.016 : 0.015 + p * 0.011)
            returnBall.size = CGSize(width: edge, height: edge)
            // The catcher and pitcher line up in this camera. Arc past the open shoulder, clear of the cap.
            let offset = rear ? 0 : side * size.width * 0.043 * 4 * p * (1 - p)
            returnBall.position = CGPoint(x: position.x - offset, y: position.y)
            returnBall.isHidden = false
        } else { returnBall.isHidden = true }
        let foot = pointForPitcher()
        pitcher.position = CGPoint(x: foot.x, y: foot.y - size.height * 0.005 * pass.give)
        if pass.age >= 1.83 { clearReturn() }
    }

    private var takeReaction: (arrival: Double, walk: Bool)?
    private var sideTakes: [SKTexture] = []
    private let looseBat = SKShapeNode()
    private let elbow = SKShapeNode()
    private let sleeve = SKShapeNode()
    private var mittOrigin = CGPoint.zero

    private func drawTake(_ take: PlateTake?) {
        guard let take else { batterPose(0); return }
        let left: Bool
        let unit: CGFloat
        if let look = swingLook {
            left = look.left
            unit = size.width * HitRunArt.closeUnit
            guard displaySwing(0, take: take) else { batterPose(0); return }
        } else if role == .pitcher, sideTakes.indices.contains(take.side) {
            left = batterSide == .left
            unit = size.width * 0.30 / 120
            batterPose(0)
            batter.texture = sideTakes[take.side]
            if take.batAge != nil { batter.xScale = -1 }
        } else {
            batterPose(0)
            return
        }
        if let path = take.wood(left: left, sideView: role == .pitcher) {
            if looseBat.parent == nil {
                looseBat.name = "walkBat"
                looseBat.strokeColor = SKColor(red: 1, green: 0.73, blue: 0.35, alpha: 1)
                looseBat.lineWidth = 5
                looseBat.lineCap = .round
                looseBat.zPosition = 2.8
                addChild(looseBat)
            }
            looseBat.position = batter.position
            looseBat.setScale(unit)
            looseBat.path = path
        }
        let distance = unit * 71.5 * take.stride
        batter.position.x += role == .pitcher ? -distance : distance
        batter.position.y += distance * (role == .pitcher ? -0.3 : 0.14)
    }

    private func resetStrikeoutPose() {
        plateUmpire.position = point(0.5, 0.365)
        plateUmpire.yScale = 1
        catcher.position = point(0.5, 0.41)
        mitt.zRotation = 0
    }

    private func advanceStrike(at now: Double) {
        guard let strike else { return }
        let age = now - strike.arrival
        if strike.third {
            let motion = StrikeoutMotion(age: age)
            BallparkArt.pose(plateUmpire, .plate, motion.signal)
            plateUmpire.yScale = 1 + motion.drive
            plateUmpire.position.y = point(0.50, 0.365).y + size.width * 0.1665 * motion.drive
            catcher.position = point(0.50, 0.41 + 0.008 * motion.shock)
            catcher.texture = catcherFrames[motion.gather < 0.72 ? 1 : 0]
            let center = point(0.512, 0.438)
            let target = CGPoint(x: destination.x + (center.x - destination.x) * motion.gather,
                                 y: destination.y + (center.y - destination.y) * motion.gather
                                     + size.height * (0.018 * motion.lift - 0.014 * motion.shock))
            reachMitt(to: target, shock: motion.shock)
            mitt.zRotation = -motion.mittTilt
            if age >= PlateTake.callDelay { receivedBall.texture = PixelBaseball.location }
        } else {
            BallparkArt.pose(plateUmpire, .plate, BallparkMotion.signal(age - PlateTake.callDelay))
        }
        if age >= StrikeoutMotion.end {
            if strike.third { resetStrikeoutPose() }
            self.strike = nil
        }
    }

    private func advanceTake(at now: Double) {
        guard let reaction = takeReaction else { return }
        let age = now - reaction.arrival
        let take = PlateTake.received(age, walk: reaction.walk, left: swingLook?.left ?? (batterSide == .left))
        drawTake(take)
        if role == .pitcher, returnAt == nil {
            let (shock, settle) = PlateTake.recoil(age)
            if age >= PlateTake.callDelay, receivedBall.texture !== PixelBaseball.location {
                receivedBall.texture = PixelBaseball.location
            }
            let center = point(0.505, 0.439)
            let target = CGPoint(x: destination.x + (center.x - destination.x) * settle,
                                 y: destination.y - size.height * 0.014 * shock + (center.y - destination.y) * settle)
            reachMitt(to: target, shock: shock)
        }
        if take == nil || age >= 2 { takeReaction = nil }
    }

    private func reachMitt(to target: CGPoint, shock: Double) {
        mitt.position = target
        let shoulder = point(0.532, 0.414)
        let joint = CGPoint(x: (shoulder.x + target.x) * 0.5 + size.width * 0.016,
                            y: (shoulder.y + target.y) * 0.5 - size.height * (0.021 + shock * 0.009))
        let arm = CGMutablePath()
        arm.move(to: shoulder)
        arm.addLine(to: joint)
        arm.addLine(to: target)
        for node in [elbow, sleeve] {
            if node.parent == nil {
                node.lineCap = .round
                node.lineJoin = .round
                node.zPosition = node === elbow ? 2.1 : 2.2
                node.strokeColor = node === elbow ? .black : (catcherArt?.sleeve ?? .darkGray)
                node.lineWidth = size.width * (node === elbow ? 0.023 : 0.016)
                addChild(node)
            }
            node.path = arm
        }
    }

    private func displaySwing(_ phase: Double, take: PlateTake? = nil) -> Bool {
        guard let look = swingLook else { return false }
        let frame = take?.pose(left: look.left) ?? HitRunFrame.swing(left: look.left, phase: phase)
        guard let art = HitRunArt.resolve(frame, appearance: look.appearance, number: look.number,
                                          form: battingForm, finish: battingFinish) else { return false }
        // The barrel, not the centre of the sheet, meets the existing contact point.
        let impact = MatchPresentation.batContact(action: "swing")
        let unit = size.width * HitRunArt.closeUnit
        let barrel = HitRunArt.barrel(left: look.left)
        batter.texture = art.texture
        batter.warpGeometry = swingImpact.flatMap { frame.contactGrid(from: impact, to: $0) }
        batter.anchorPoint = HitRunArt.pivot
        batter.xScale = 1
        batter.size = CGSize(width: 160 * unit, height: 144 * unit)
        batter.position = point(impact.x - barrel.x * unit / size.width, impact.y + barrel.y * unit / size.height)
        return true
    }

    private func batterMotion(_ phase: Double) {
        if displaySwing(phase) { return }
        let pose = BatterSequencePose(phase: phase, form: battingForm, finish: battingFinish)
        batterPose(pose.frame)
        if animateSideTurn, role == .pitcher,
           let cell = BatterTurn.cell(phase, form: battingForm, finish: battingFinish),
           sideTurn.indices.contains(cell) {
            batter.texture = sideTurn[cell]
            return
        }
        if pose.frame == 1 { batter.warpGeometry = BatterPlantMotion.geometry(progress: pose.plant) }
        // 뒷다리 준비→앞발 착지 순서로 이동하며 접촉 순간의 배트 기준점은 유지한다.
        let direction: Double = role == .pitcher && batterSide == .right ? -1 : 1
        batter.position.x += pose.travel * size.width * direction
    }
    private func batterPose(_ frame: Int) {
        if frame < 4 && displaySwing(Double(frame)) { return }
        let index = frame - (6 - batterFrames.count)
        guard batterFrames.indices.contains(index) else { return }
        batter.texture = batterFrames[index]
        batter.warpGeometry = nil
        if role == .pitcher {
            batter.size = CGSize(width: size.width * 0.30, height: size.width * 0.30)
            batter.anchorPoint = CGPoint(x: 0.5, y: 0.04)
            batter.xScale = batterSide == .left ? 1 : -1
            batter.position = point(batterSide == .left ? 0.32 : 0.70, 0.565)
            return
        }
        batter.xScale = 1
        batter.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        let feet = [496.0, 494, 503, 469, 471, 471]
        batter.size = CGSize(width: size.width * 0.62, height: size.height * 0.61)
        batter.position = point(0.305, 0.34 + 0.61 * (1 - feet[frame] / 512) + 0.305)
    }
    /// 화면 이탈·재설정 때 진행 상태와 예약된 알림 함수을 함께 버려 취소된 연출이 완료되지 않게 한다.
    func cancelDelivery() {
        GameSound.shared.stop()
        if strike?.third == true { resetStrikeoutPose() }
        strike = nil
        takeReaction = nil
        normalReceipt = false
        clearReturn()
        looseBat.removeFromParent()
        elbow.removeFromParent()
        sleeve.removeFromParent()
        if livePitch {
            setDefense(0)
            if role == .pitcher { BallparkArt.pose(plateUmpire, .plate, 0) }
        }
        if failedCatch || bodyHit {
            batter.zRotation = 0
            catcher.position = point(0.5, 0.41)
            catcher.zRotation = 0
            mitt.zRotation = 0
        }
        missAt = nil
        failedCatch = false; bodyHit = false
        contactFlight = nil
        foulFlight = nil
        foulLanding = nil
        foulTrail.isHidden = true
        fieldHandoff = nil
        pitchFlight = nil
        batterFlight = nil
        batFinish = nil
        pendingBatDecision = nil
        pitchReceipt = nil
        contactAt = 0
        swingImpact = nil
        preparationPhase = 0
        pitchWindup = nil
        preparationTimeline = nil
        pitcherRecoveryAt = nil
        batRecovery = nil
        animateSideTurn = false
        removeAllActions()
        ball.removeAllActions()
        pitcher.removeAllActions()
        batter.removeAllActions()
        mitt.removeAllActions()
        lastPitcherFrame = -1
        pitchStage = .idle
        ball.isHidden = true
        receivedBall.isHidden = true
        ball.setScale(1)
        pitcherPose(0)
        batterPose(0)
        if catcherFrames.count >= 2 {
            catcher.texture = catcherFrames[0]
            mitt.texture = mittFrames[0]
            mitt.position = point(hand == "left" ? 0.45 : 0.55, 0.475)
        }
    }
    /// 릴리스 입력의 준비 자세만 갱신하며 새 판정이나 저장을 실행하지 않는다.
    func preparePitch(phase: Double, reduced: Bool) {
        guard ready, role == .pitcher, pitchStage != .flight else { return }
        if pitchStage == .received { cancelDelivery() }
        pitchReduced = reduced
        pitchStage = .preparing
        // 게이지가 되돌아가더라도 투수의 준비 동작은 역재생하지 않는다.
        preparationPhase = max(preparationPhase, min(2.99, max(0, phase) / ManualMatchRules.releaseCenter * 2.99))
        setDefense(preparationPhase / 3)
        pitcherMotion(preparationPhase)
        showHeldBall()
    }
    func preparePitch(timeline: MatchInputTimeline) {
        guard ready, role == .pitcher else { return }
        cancelDelivery()
        preparationTimeline = timeline
        preparePitch(phase: 0, reduced: pitchReduced)
    }
    /// 준비된 장면에 투구를 등록한다. 타자 입력 시간표과 도착 시점을 공유한다.
    @discardableResult func demonstrate(
        reduceMotion: Bool, flightDuration: Double? = nil, x: Double = 0.5, y: Double = 0.5,
        pitchCode: String = "four-seam", outcome: String? = nil, preparedRelease: Bool = false,
        matchJudgment: Bool = false, fieldPlay: MatchDetailedPlay? = nil, homeRun: MatchHomeRun? = nil,
        pitchEvent: MatchPitchEvent? = nil,
        onArrival: (@MainActor () -> Void)? = nil, completion: (@MainActor () -> Void)? = nil,
        inputTimeline: MatchInputTimeline? = nil
    ) -> Bool {
        guard ready else { return false }
        let preparedProgress = preparationPhase / 3
        let manualPreparation = preparationTimeline != nil
        cancelDelivery()
        pitchReduced = reduceMotion
        lastSet = manualPreparation ? preparedProgress : 0
        normalReceipt = matchJudgment && pitchEvent == nil
        failedCatch = pitchEvent?.observation != nil
        bodyHit = pitchEvent?.kind == .hitByPitch
        destination = arrivalPoint(x: x, y: y)
        let releaseFrame = role == .batter ? 4 : 3
        pitcherMotion(Double(releaseFrame))
        let release = displayedHandPoint()
        pitcherPose(0)
        if role == .batter {
            let timeline =
                inputTimeline
                ?? MatchInputTimeline(
                    windup: MatchDelivery.windup, duration: (flightDuration ?? 1.1) / MatchDelivery.contactPhase)
            contactAt = timeline.contactAt
            pitchStage = .preparing
            ball.position = release
            ball.isHidden = true
            batterFlight = BatterFlight(
                timeline: timeline, start: release, end: destination, code: pitchCode, reduced: reduceMotion,
                receipt: DeliveryPresentation.receipt(reduced: reduceMotion, match: matchJudgment), arrival: onArrival,
                completion: completion)
            return true
        }
        let duration = DeliveryPresentation.flight(flightDuration ?? 1.1, reduced: reduceMotion, role: role)
        let remainingWindup = preparedRelease ? (manualPreparation ? max(0.04, 0.24 * (1-preparedProgress)) : 0) : MatchDelivery.windup
        contactAt = ProcessInfo.processInfo.systemUptime + remainingWindup + duration
        ball.position = displayedHandPoint()
        ball.isHidden = true
        let launch: (Double) -> Void = { [weak self] now in
            guard let self else { return }
            self.setDefense(1)
            self.pitchStage = .flight
            self.pitcherMotion(3)
            if self.fullBodyPitcher?.usesRefinedDelivery != true { self.pitcherRecoveryAt = now }
            self.ball.position = release
            self.ball.isHidden = false
            if self.role == .pitcher && !["안타", "홈런", "범타"].contains(outcome ?? "") {
                if reduceMotion {
                    self.mitt.position = self.destination
                } else if Self.isTake(outcome) || (self.livePitch && self.normalReceipt && outcome == "삼진"),
                          !self.failedCatch, !self.bodyHit {
                    self.mittOrigin = self.mitt.position
                } else {
                    self.mitt.run(.move(to: self.destination, duration: duration * 0.8))
                }
            }
            // 비행과 포구를 같은 경과 시간으로 처리해 첫 프레임이 투구 시간을 줄이지 않게 한다.
            self.pitchFlight = PitchFlight(
                start: release, end: self.destination, started: now,
                duration: duration, code: pitchCode, reduced: reduceMotion,
                receipt: DeliveryPresentation.receipt(reduced: reduceMotion, match: matchJudgment), outcome: outcome,
                foulBunt: pitchEvent?.kind == .foulBunt,
                fieldPlay: fieldPlay, homeRun: homeRun, arrival: onArrival, completion: completion)
        }
        if remainingWindup == 0 {
            launch(ProcessInfo.processInfo.systemUptime)
        } else {
            pitchStage = .preparing
            let initial = preparedRelease ? preparedProgress : 0
            preparationPhase = initial * 3
            pitcherMotion(preparationPhase)
            showHeldBall()
            pitchWindup = (ProcessInfo.processInfo.systemUptime, remainingWindup, initial, launch)
        }
        return true
    }
    /// 공 도착 후 확정 결과에 맞춰 포구 또는 타격 효과를 표시한다.
    private func finishPitch(outcome: String?, foulBunt: Bool, reduced: Bool, now: Double) {
        pitchStage = .received
        markArrival()
        if failedCatch || bodyHit {
            showMissedCatch(reduced: reduced, now: now)
            return
        }
        if outcome == "파울" {
            startFoul(origin: CGPoint(x: destination.x / size.width, y: 1 - destination.y / size.height),
                      bunt: foulBunt, reduced: reduced, now: now)
            return
        }
        if !["헛스윙", "파울", "안타", "홈런", "범타"].contains(outcome ?? "") { batterPose(0) }
        let contact = ["안타", "홈런", "범타"].contains(outcome ?? "")
        if contact { GameSound.shared.contact() } else { GameSound.shared.play(.catchBall) }
        if contact {
            ball.run(.sequence([.move(to: point(0.3, 0.15), duration: 0.22), .hide()]))
        } else {
            ball.isHidden = true
            mitt.position = destination
            if livePitch, !reduced, let outcome, let call = UmpireCall(outcome: outcome),
               call == .strike || call == .strikeout {
                strike = (now, normalReceipt && call == .strikeout)
            }
            catcher.texture = catcherFrames[1]
            mitt.texture = mittFrames[1]
            if !reduced, Self.isTake(outcome) {
                takeReaction = (now, outcome == "볼넷")
            } else if !reduced, strike?.third != true {
                mitt.run(.sequence([.moveBy(x: 0, y: -2, duration: 0.06), .moveBy(x: 0, y: 2, duration: 0.1)]))
            }
        }
    }
    /// 포구 실패의 시각 표현만 수행한다. 기록과 진루 판정은 이미 저장된 사건을 따른다.
    private func showMissedCatch(reduced: Bool, now: Double) {
        receivedBall.isHidden = true
        ball.removeAllActions()
        ball.position = destination
        ball.isHidden = reduced
        if !reduced { missAt = now }
    }

    // Rebuild from the planted pose on each sample, including after a long frame.
    private func braceForPitch(_ phase: Double) {
        let t = min(1, max(0, phase))
        let load = t * t * (3 - 2 * t)
        if bodyHit {
            let left = swingLook?.left ?? (batterSide == .left)
            let away = (role == .pitcher ? !left : left) ? 1.0 : -1.0
            batterPose(0)
            batter.position.x += away * size.width * (role == .pitcher ? 0.023 : 0.039) * load
            batter.position.y += size.height * 0.009 * load
            batter.zRotation = -away * 0.14 * load
        } else if role == .pitcher {
            let side = destination.x < size.width / 2 ? -1.0 : 1.0
            catcher.position = point(0.5 + side * 0.032 * load, 0.41 + 0.019 * load)
            catcher.zRotation = -side * 0.10 * load
            let start = hand == "left" ? 0.45 : 0.55
            mitt.position = point(start + (0.5 + 0.058 * side - start) * load, 0.475 + 0.048 * load)
            mitt.zRotation = -side * 0.48 * load
        }
    }

    private func recoverPitch(age: Double) {
        let settle = min(1, max(0, (age - 0.09) / 0.34))
        braceForPitch(1 - settle * (bodyHit ? 0.52 : 0.70))
        let t = min(1, max(0, age / 0.31))
        let side = destination.x < size.width / 2 ? -1.0 : 1.0
        let drift = (bodyHit ? -0.038 : 0.082) * side
        let bounce = t < 0.55 ? 0 : 0.022 * sin(.pi * (t - 0.55) / 0.45)
        ball.position = CGPoint(x: destination.x + size.width * drift * t,
                                y: destination.y - size.height * (0.075 * min(1, t / 0.55) - bounce))
        ball.isHidden = t >= 1
        if settle >= 1 { missAt = nil }
    }
    /// 배트 접촉 지점에서 타구 비행을 시작하고 수비 화면으로 넘길 상태를 보관한다.
    private func startContact(
        _ play: MatchDetailedPlay?, homeRun: MatchHomeRun? = nil, origin: CGPoint, reduced: Bool,
        arrival: (@MainActor () -> Void)?, completion: (@MainActor () -> Void)?, startedAt: Double? = nil
    ) {
        ball.removeAllActions()
        receivedBall.isHidden = true
        ball.isHidden = false
        ball.position = point(origin.x, origin.y)
        GameSound.shared.contact()
        contactFlight = ContactFlight(
            play: play, homeRun: homeRun, startedAt: startedAt ?? ProcessInfo.processInfo.systemUptime, origin: origin,
            reduced: reduced, arrival: arrival, completion: completion)
    }
    func awaitBatDecision(action: String, reduced: Bool) {
        pendingBatDecision = PendingBatDecision(animatesSwing: action == "swing" && !reduced, watching: action == "watch")
        receivedBall.isHidden = true
    }

    func finishBat(
        action: String, outcome: String, reduced: Bool, matchJudgment: Bool = false,
        fieldPlay: MatchDetailedPlay? = nil, homeRun: MatchHomeRun? = nil, pitchEvent: MatchPitchEvent? = nil, onArrival: (@MainActor () -> Void)? = nil,
        completion: @escaping @MainActor () -> Void
    ) {
        normalReceipt = matchJudgment && pitchEvent == nil
        failedCatch = pitchEvent?.observation != nil
        bodyHit = pitchEvent?.kind == .hitByPitch
        let now = ProcessInfo.processInfo.systemUptime
        let continuedSwing = pendingBatDecision.map { $0.animatesSwing && $0.reachedContact } ?? false
        pendingBatDecision = nil
        if action != "watch" && !(action == "swing" && continuedSwing) { batterPose(action == "bunt" ? 4 : 1) }
        batFinish = BatFinish(
            at: max(contactAt, now), action: action, outcome: outcome,
            reduced: reduced,
            receipt: DeliveryPresentation.receipt(reduced: reduced, match: matchJudgment), play: fieldPlay,
            homeRun: homeRun, arrival: onArrival, completion: completion)
    }
}
