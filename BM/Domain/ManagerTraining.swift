import Foundation

enum ManagerCoachSpecialty: String, Codable, CaseIterable, Identifiable {
    case hitting, pitching, outfield, baserunning
    var id: String { rawValue }
    var label: String {
        switch self {
        case .hitting: "정밀 타격"
        case .pitching: "투구 설계"
        case .outfield: "외야 수비"
        case .baserunning: "주루 판단"
        }
    }
    var coachName: String {
        switch self {
        case .hitting: "한도준"
        case .pitching: "서이현"
        case .outfield: "레오 마틴"
        case .baserunning: "유태겸"
        }
    }
    var target: String {
        switch self {
        case .hitting, .baserunning: "전체 야수"
        case .pitching: "전체 투수"
        case .outfield: "외야수"
        }
    }
    func applies(to player: ManagerWorldPlayer) -> Bool {
        switch self {
        case .hitting, .baserunning: player.role == .batter
        case .pitching: player.role == .pitcher
        case .outfield: player.role == .batter && ["LF", "CF", "RF", "OF"].contains(player.position)
        }
    }
}

enum ManagerCoachGrade: String, Codable, CaseIterable {
    case D, C, B, A, S, SS, SSS

    var drawWeight: Int {
        switch self {
        case .D: 4_000
        case .C: 3_000
        case .B: 2_000
        case .A: 800
        case .S: 170
        case .SS: 25
        case .SSS: 5
        }
    }

    var effectStep: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

struct ManagerCoachEffect: Equatable {
    let growthPercent: Int
    let conditionCare: Int

    static func combined(_ cards: [ManagerCoachCard], levels: [String: Int] = [:],
                         for player: ManagerWorldPlayer) -> Self {
        let applicable = cards.filter { $0.specialty.applies(to: player) }
        let bestBySpecialty = Dictionary(grouping: applicable, by: \.specialty)
            .values.compactMap { $0.max { $0.grade.effectStep < $1.grade.effectStep } }
            .map { ManagerCoachUpgradeRules.effect(for: $0, level: levels[$0.id] ?? 1) }
        return Self(growthPercent: min(30, bestBySpecialty.reduce(0) { $0 + $1.growthPercent }),
                    conditionCare: min(12, bestBySpecialty.reduce(0) { $0 + $1.conditionCare }))
    }
}

struct ManagerCoachCard: Codable, Equatable, Identifiable {
    let specialty: ManagerCoachSpecialty
    let grade: ManagerCoachGrade
    var id: String { specialty.rawValue + "-" + grade.rawValue }

    var effect: ManagerCoachEffect {
        let base: (growth: Int, care: Int)
        switch specialty {
        case .hitting, .pitching: base = (5, 2)
        case .outfield: base = (4, 3)
        case .baserunning: base = (2, 4)
        }
        return .init(growthPercent: base.growth + 2 * grade.effectStep, conditionCare: base.care + grade.effectStep)
    }
}

enum ManagerCoachDrawSize: Int, Codable, CaseIterable {
    case single = 1, ten = 10
    var ticketCost: Int { rawValue }
}

enum ManagerCoachDrawRules {
    static let oddsOrder: [ManagerCoachGrade] = [.SSS, .SS, .S, .A, .B, .C, .D]
    static let oddsDenominator = 10_000

    static func grade(at roll: Int) -> ManagerCoachGrade? {
        guard (0..<oddsDenominator).contains(roll) else { return nil }
        var cutoff = 0
        for grade in oddsOrder {
            cutoff += grade.drawWeight
            if roll < cutoff { return grade }
        }
        return nil
    }

    // Every draw has its own index in a stream separate from the match RNG. A 10-pack
    // uses the same ten outcomes as ten single draws at the same point in the stream.
    static func cards(seed: UInt64, after drawn: Int, size: ManagerCoachDrawSize) -> [ManagerCoachCard] {
        (0..<size.rawValue).map { offset in
            var stream = Stream(state: (seed ^ 0x434f_4143_485f_5631) &+ ((UInt64(drawn) &+ UInt64(offset)) &* 0x7fd1_9ca3_55b1_3533))
            let roll = stream.uniform(oddsDenominator), face = stream.uniform(ManagerCoachSpecialty.allCases.count)
            return ManagerCoachCard(specialty: ManagerCoachSpecialty.allCases[face], grade: grade(at: roll)!)
        }
    }

    private struct Stream {
        var state: UInt64

        mutating func uniform(_ count: Int) -> Int {
            let bound = UInt64(count), threshold = (0 &- bound) % bound
            while true {
                state &+= 0x9e37_79b9_7f4a_7c15
                let first = (state ^ (state >> 30)) &* 0xbf58_476d_1ce4_e5b9
                let second = (first ^ (first >> 27)) &* 0x94d0_49bb_1331_11eb
                let bits = second ^ (second >> 31)
                if bits >= threshold { return Int(bits % bound) }
            }
        }
    }
}

struct ManagerCoachDrawResult: Codable, Equatable {
    let size: ManagerCoachDrawSize
    let cards: [ManagerCoachCard]
}

struct ManagerCoachRecruitmentEnrollCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
}

struct ManagerCoachDrawCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let size: ManagerCoachDrawSize
}

enum ManagerCoachAttendanceRules {
    static let dayCount = 30
    static let milestones = [3: 3, 7: 10, 10: 3, 14: 20, 17: 3, 21: 30, 24: 5, 30: 50]

    static func tickets(on day: Int) -> Int? {
        guard (1...dayCount).contains(day) else { return nil }
        return milestones[day] ?? 1
    }

    static func day(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 9 * 60 * 60)!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

struct ManagerCoachAttendanceCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let localDay: String
}

struct ManagerCoachAttendanceReward: Codable, Equatable {
    let day: String
    let tickets: Int
    var version: Int = 1
}

enum ManagerCoachRecruitmentOrigin: Codable, Equatable {
    case newTeamV1
    case existingTeamV1(ManagerCoachRecruitmentEnrollCommand)

    var adoptedRevision: Int {
        if case let .existingTeamV1(command) = self { return command.expectedRevision + 1 }
        return 0
    }

    func earnedTickets(in world: ManagerWorld, through revision: Int) -> Int {
        let fixtures = world.play?.matches.compactMap { record -> UUID? in
            guard let completion = record.completedRevision, completion > adoptedRevision, completion <= revision,
                  record.game.fixture.includes(world.controlledClubID) else { return nil }
            return record.game.fixture.id
        } ?? []
        let prior = world.seasonRollover?.previousTicketRevisions.filter { $0 > adoptedRevision && $0 <= revision }.count ?? 0
        return (self == .newTeamV1 ? 10 : 0) + prior + Set(fixtures).count
    }
}

struct ManagerCoachPlacementCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let specialty: ManagerCoachSpecialty
    let coachID: String?
}

enum ManagerCoachPresetSlot: Int, Codable, CaseIterable, Identifiable {
    case one = 1, two, three
    var id: Int { rawValue }
    var label: String { "프리셋 " + String(rawValue) }
}

enum ManagerCoachPresetAction: Codable, Equatable {
    case save(slot: ManagerCoachPresetSlot, coachIDs: [String])
    case activate(ManagerCoachPresetSlot)
    case dismiss(coachID: String)
    case recruit(ManagerCoachDrawResult)
    case attendance(ManagerCoachAttendanceReward)
    case upgrade(ManagerCoachUpgradeResult)
}

struct ManagerCoachPresetCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let action: ManagerCoachPresetAction
}

struct ManagerCoachPresetState: Equatable {
    static let capacity = 3
    private(set) var available: [ManagerCoachCard]
    private(set) var quantities: [String: Int]
    private(set) var drawCount = 0
    private(set) var attendance: [ManagerCoachAttendanceReward] = []
    private(set) var presets: [ManagerCoachPresetSlot: [String]] = [:]
    private(set) var active: ManagerCoachPresetSlot?
    private(set) var legacyIDs: [String] = []
    private var appliedIDs: [String] = []
    private(set) var upgrades: [String: ManagerCoachUpgradeProgress] = [:]
    private(set) var upgradeSpent = 0
    private(set) var upgradeAttempts = 0

    func upgradeProgress(_ coachID: String) -> ManagerCoachUpgradeProgress {
        upgrades[coachID] ?? .init()
    }

    init(owned: [ManagerCoachCard], assignments: [ManagerCoachCard], newOpening: Bool) {
        available = owned
        quantities = owned.reduce(into: [:]) { $0[$1.id, default: 0] += 1 }
        if newOpening || assignments.count <= Self.capacity {
            appliedIDs = Array(assignments.prefix(Self.capacity)).map(\.id)
            presets[.one] = appliedIDs
            active = .one
        } else {
            legacyIDs = assignments.map(\.id)
        }
    }

    var activeIDs: [String] { active == nil ? legacyIDs : appliedIDs }
    var ownedCount: Int { quantities.values.reduce(0, +) }
    var attendanceTickets: Int { attendance.reduce(0) { $0 + $1.tickets } }

    func isApplied(_ slot: ManagerCoachPresetSlot) -> Bool {
        active == slot && Set(presets[slot] ?? []) == Set(appliedIDs)
    }

    func cards(for ids: [String]) -> [ManagerCoachCard] {
        ids.compactMap { id in available.first { $0.id == id } }
    }

    mutating func apply(_ action: ManagerCoachPresetAction) throws {
        switch action {
        case let .save(slot, ids):
            let selected = cards(for: ids)
            guard ids.count <= Self.capacity, selected.count == ids.count,
                  Set(selected.map(\.specialty)).count == ids.count else { throw ManagerWorldError.conflict }
            presets[slot] = ids
        case let .activate(slot):
            guard let ids = presets[slot] else { throw ManagerWorldError.conflict }
            guard !isApplied(slot) else { return }
            active = slot
            appliedIDs = ids
            legacyIDs = []
        case let .dismiss(id):
            guard let quantity = quantities[id], quantity > 0 else { throw ManagerWorldError.conflict }
            if quantity > 1 { quantities[id] = quantity - 1; return }
            quantities.removeValue(forKey: id)
            upgrades.removeValue(forKey: id)
            available.removeAll { $0.id == id }
            for slot in Array(presets.keys) { presets[slot]?.removeAll { $0 == id } }
            legacyIDs.removeAll { $0 == id }
            appliedIDs.removeAll { $0 == id }
        case let .recruit(result):
            guard result.cards.count == result.size.rawValue else { throw ManagerWorldError.conflict }
            for card in result.cards {
                if quantities[card.id] == nil { available.append(card) }
                quantities[card.id, default: 0] += 1
            }
            drawCount += result.size.rawValue
        case let .attendance(reward):
            guard reward.version == 1, (try? GameDate(reward.day)) != nil,
                  attendance.last.map({ reward.day > $0.day }) ?? true,
                  ManagerCoachAttendanceRules.tickets(on: attendance.count + 1) == reward.tickets else {
                throw ManagerWorldError.conflict
            }
            attendance.append(reward)
        case let .upgrade(result):
            let quote = try ManagerCoachUpgradeRules.quote(for: result.quote.coachID, state: self)
            guard result.version == 1, quote == result.quote,
                  result.levelAfter == quote.targetLevel || (result.levelAfter == quote.fromLevel && quote.chance < 100) else {
                throw ManagerWorldError.invalidFile
            }
            upgrades[quote.coachID] = .init(level: result.levelAfter, protected: !result.succeeded)
            upgradeSpent += quote.costWon
            upgradeAttempts += 1
        }
    }
}

struct ManagerCoachStaff: Codable, Equatable {
    var version = 1
    let clubID: String
    let owned: [ManagerCoachCard]
    let openingAssignments: [ManagerCoachCard]
    var changes: [ManagerCoachPlacementCommand] = []
    var presetOpening: Bool? = nil
    var presetCommands: [ManagerCoachPresetCommand]? = nil
    var recruitmentOrigin: ManagerCoachRecruitmentOrigin? = nil

    // Preview opening-clubs.js and opening-budget.js use this authored domestic order.
    static func opening(for clubID: String, withPresets: Bool = false) -> Self? {
        let clubs = CareerTeamDirectory.expandedDomesticFirstIDs
        guard clubs.count == 10, let index = clubs.firstIndex(of: clubID) else { return nil }
        func prestige(_ i: Int) -> Int { (i * 37 + 73) % 91 + 9 }
        func form(_ i: Int) -> Int { prestige(i) + 3 * ((i * 71 + 41) % 101) }
        let ranks = clubs.indices.sorted { form($0) == form($1) ? $0 < $1 : form($0) > form($1) }
        guard let rank = ranks.firstIndex(of: index) else { return nil }
        let score = 0.55 * (1 - Double(rank) / 9) + 0.45 * Double(prestige(index)) / 100
        let tier = score >= 0.75 ? 3 : score >= 0.55 ? 2 : score >= 0.32 ? 1 : 0
        let grades: [[ManagerCoachGrade]] = [[.B, .C], [.B, .B, .C], [.A, .B, .B], [.A, .A, .B, .B]]
        let fields: [ManagerCoachSpecialty] = index.isMultiple(of: 2)
            ? [.hitting, .pitching, .outfield, .baserunning] : [.pitching, .hitting, .baserunning, .outfield]
        var active = zip(fields, grades[tier]).map { ManagerCoachCard(specialty: $0.0, grade: $0.1) }
        if rank == 0, prestige(index) >= 75 { active[0] = ManagerCoachCard(specialty: fields[0], grade: .S) }
        var reserve: [ManagerCoachCard] = []
        if tier >= 2 { reserve.append(ManagerCoachCard(specialty: fields[0], grade: .C)) }
        if tier == 3 { reserve.append(ManagerCoachCard(specialty: fields[1], grade: .C)) }
        return Self(clubID: clubID, owned: active + reserve, openingAssignments: active,
                    presetOpening: withPresets ? true : nil)
    }

    static func unregistered(for clubID: String) -> Self {
        Self(clubID: clubID, owned: [], openingAssignments: [])
    }

    func recruitmentTickets(in world: ManagerWorld) -> Int? {
        recruitmentOrigin.map {
            let state = presetState
            return $0.earnedTickets(in: world, through: world.revision) + state.attendanceTickets - state.drawCount
        }
    }

    var latestRecruitment: ManagerCoachDrawResult? {
        presetCommands?.reversed().lazy.compactMap { command -> ManagerCoachDrawResult? in
            if case let .recruit(result) = command.action { return result }
            return nil
        }.first
    }

    private func legacyAssignment(in specialty: ManagerCoachSpecialty, before revision: Int) -> ManagerCoachCard? {
        if let change = changes.last(where: { $0.specialty == specialty && $0.expectedRevision < revision }) {
            return owned.first { $0.id == change.coachID }
        }
        return openingAssignments.first { $0.specialty == specialty }
    }

    private func openingState(before revision: Int) -> ManagerCoachPresetState {
        // Keep the authored batting/pitching ordering; in old four-coach saves keep every assignment.
        let fields = openingAssignments.map(\.specialty)
        let ordered = fields + ManagerCoachSpecialty.allCases.filter { !fields.contains($0) }
        return .init(owned: owned, assignments: ordered.compactMap { legacyAssignment(in: $0, before: revision) },
                     newOpening: presetOpening == true)
    }

    func presetState(before revision: Int) -> ManagerCoachPresetState {
        var state = openingState(before: revision)
        for command in presetCommands ?? [] where command.expectedRevision < revision {
            try? state.apply(command.action) // The saved journal is validated at load/commit.
        }
        return state
    }

    var presetState: ManagerCoachPresetState { presetState(before: .max) }

    func activeCards(before revision: Int) -> [ManagerCoachCard] {
        let saved = presetState(before: revision)
        return saved.cards(for: saved.activeIDs)
    }

    func assigned(in specialty: ManagerCoachSpecialty) -> ManagerCoachCard? {
        let state = presetState
        return state.cards(for: state.activeIDs).first { $0.specialty == specialty }
    }
    func choices(in specialty: ManagerCoachSpecialty) -> [ManagerCoachCard] { presetState.available.filter { $0.specialty == specialty } }
    var assignmentCount: Int { presetState.activeIDs.count }

    @MainActor func validate(in world: ManagerWorld) throws {
        guard version == 1, clubID == world.controlledClubID,
              Set(owned.map(\.id)).count == owned.count, owned.count <= 6,
              Set(openingAssignments.map(\.specialty)).count == openingAssignments.count,
              openingAssignments.allSatisfy(owned.contains), presetOpening != false else {
            throw ManagerWorldError.invalidFile
        }
        let commands = presetCommands ?? []
        let enrollment: ManagerCoachRecruitmentEnrollCommand?
        if case let .existingTeamV1(command) = recruitmentOrigin {
            guard command.expectedRevision >= 0, command.expectedRevision < world.revision,
                  command.expectedGameDate >= world.startDate, command.expectedGameDate <= world.gameDate,
                  (try? GameDate(command.expectedGameDate)) != nil else { throw ManagerWorldError.invalidFile }
            enrollment = command
        } else { enrollment = nil }
        if recruitmentOrigin == .newTeamV1 {
            guard presetOpening == true, let expected = Self.opening(for: clubID, withPresets: true),
                  owned == expected.owned, openingAssignments == expected.openingAssignments else { throw ManagerWorldError.invalidFile }
        }
        guard !owned.isEmpty || (enrollment != nil && openingAssignments.isEmpty && changes.isEmpty && presetOpening == nil) else {
            throw ManagerWorldError.invalidFile
        }
        let ids = changes.map(\.id) + commands.map(\.id) + (enrollment.map { [$0.id] } ?? [])
        guard Set(ids).count == ids.count else { throw ManagerWorldError.invalidFile }
        guard !ids.isEmpty else { return }
        let prep = world.preparation
        let existingIDs = Set((prep?.commandIDs ?? []) + (world.play?.receipts.map(\.id) ?? []) + (world.training?.receipts.map(\.id) ?? []))
        let existingRevisions = Set((prep?.commandRevisions ?? []).compactMap { (0..<Int.max).contains($0) ? $0 + 1 : nil }
            + (world.play?.receipts.map(\.resultRevision) ?? []) + (world.training?.receipts.map(\.resultRevision) ?? []))
        if let enrollment {
            guard !existingIDs.contains(enrollment.id), !existingRevisions.contains(enrollment.expectedRevision + 1),
                  !changes.contains(where: { $0.expectedRevision == enrollment.expectedRevision }),
                  !commands.contains(where: { $0.expectedRevision == enrollment.expectedRevision }) else { throw ManagerWorldError.invalidFile }
        }
        var previousRevision = -1
        var previousDate = world.startDate
        var placements = Dictionary(uniqueKeysWithValues: openingAssignments.map { ($0.specialty, $0.id) })
        for change in changes {
            guard change.expectedRevision > previousRevision, change.expectedRevision < world.revision,
                  !existingRevisions.contains(change.expectedRevision + 1), !existingIDs.contains(change.id),
                  change.expectedGameDate >= previousDate, change.expectedGameDate <= world.gameDate,
                  (try? GameDate(change.expectedGameDate)) != nil,
                  change.coachID.map({ id in owned.contains { $0.specialty == change.specialty && $0.id == id } }) ?? true,
                  change.coachID != placements[change.specialty] else { throw ManagerWorldError.invalidFile }
            placements[change.specialty] = change.coachID
            previousRevision = change.expectedRevision
            previousDate = change.expectedGameDate
        }
        var state = openingState(before: .max)
        for command in commands {
            guard command.expectedRevision > previousRevision, command.expectedRevision < world.revision,
                  !existingRevisions.contains(command.expectedRevision + 1), !existingIDs.contains(command.id),
                  command.expectedGameDate >= previousDate, command.expectedGameDate <= world.gameDate,
                  (try? GameDate(command.expectedGameDate)) != nil else { throw ManagerWorldError.invalidFile }
            if case let .recruit(result) = command.action {
                guard let origin = recruitmentOrigin, command.expectedRevision >= origin.adoptedRevision,
                      origin.earnedTickets(in: world, through: command.expectedRevision) + state.attendanceTickets - state.drawCount >= result.size.ticketCost,
                      result.cards == ManagerCoachDrawRules.cards(seed: world.seed, after: state.drawCount, size: result.size) else {
                    throw ManagerWorldError.invalidFile
                }
            }
            if case .attendance = command.action {
                guard let origin = recruitmentOrigin, command.expectedRevision >= origin.adoptedRevision else {
                    throw ManagerWorldError.invalidFile
                }
            }
            if case let .upgrade(result) = command.action,
               command.expectedRevision >= (world.seasonRollover?.resultRevision ?? 0) {
                do {
                    let quote = try ManagerCoachUpgradeRules.quote(for: result.quote.coachID, state: state)
                    let seasonSpent = state.upgradeSpent - (world.seasonRollover?.openingCoachSpending ?? 0)
                    let budget = try ManagerCoachUpgradeRules.budget(in: world, revision: command.expectedRevision, spent: seasonSpent)
                    guard world.play?.receipts.last(where: { $0.resultRevision <= command.expectedRevision })?.resultingGameDate
                            == command.expectedGameDate,
                          !(world.play?.matches.contains { match in
                              match.startCommand != nil && match.startedRevision <= command.expectedRevision
                                  && (match.completedRevision ?? Int.max) > command.expectedRevision
                          } ?? false),
                          budget.available >= quote.costWon,
                          result == ManagerCoachUpgradeRules.result(for: quote, seed: world.seed, attempt: state.upgradeAttempts) else {
                        throw ManagerWorldError.invalidFile
                    }
                } catch { throw ManagerWorldError.invalidFile }
            }
            let before = state
            do { try state.apply(command.action) } catch { throw ManagerWorldError.invalidFile }
            guard before != state else { throw ManagerWorldError.invalidFile }
            previousRevision = command.expectedRevision
            previousDate = command.expectedGameDate
        }
    }

    static func permitsTransition(from old: ManagerWorld, to new: ManagerWorld) -> Bool {
        if old.coachStaff == new.coachStaff { return true }
        guard let updated = new.coachStaff, old.play?.activeMatch == nil else { return false }
        let prior = old.coachStaff ?? Self.unregistered(for: old.controlledClubID)
        var expectedStaff = prior
        if prior.recruitmentOrigin == nil, case let .existingTeamV1(command) = updated.recruitmentOrigin,
           command.expectedRevision == old.revision, command.expectedGameDate == old.gameDate {
            expectedStaff.recruitmentOrigin = .existingTeamV1(command)
        } else if old.coachStaff != nil,
           (updated.presetCommands?.count ?? 0) == (prior.presetCommands?.count ?? 0) + 1,
           let command = updated.presetCommands?.last, command.expectedRevision == old.revision,
           command.expectedGameDate == old.gameDate {
            expectedStaff.presetCommands = (prior.presetCommands ?? []) + [command]
        } else if old.coachStaff != nil, prior.presetCommands == nil, let command = updated.changes.last,
                  command.expectedRevision == old.revision, command.expectedGameDate == old.gameDate {
            expectedStaff.changes.append(command)
        } else { return false }
        var expectedWorld = old
        expectedWorld.revision = new.revision
        expectedWorld.coachStaff = expectedStaff
        return new == expectedWorld
    }
}

enum ManagerTrainingAbility: String, Codable, CaseIterable, Equatable, Identifiable {
    case contact, power, discipline, speed, defense, arm, velocity, control, stuff, stamina
    var id: String { rawValue }
    var label: String {
        switch self {
        case .contact: "컨택"; case .power: "파워"; case .discipline: "선구안"
        case .speed: "주력"; case .defense: "수비"; case .arm: "송구"
        case .velocity: "구속 능력"; case .control: "제구"; case .stuff: "구위"; case .stamina: "지구력"
        }
    }
    static func allowed(for role: PlayerRole) -> [Self] {
        role == .batter ? [.contact, .power, .discipline, .speed, .defense, .arm] : [.velocity, .control, .stuff, .stamina]
    }
    func value(in abilities: ManagerWorldAbilities) -> Double {
        switch self {
        case .contact: abilities.contact; case .power: abilities.power; case .discipline: abilities.discipline
        case .speed: abilities.speed; case .defense: abilities.defense; case .arm: abilities.arm
        case .velocity: abilities.velocity; case .control: abilities.control; case .stuff: abilities.stuff; case .stamina: abilities.stamina
        }
    }
    func setting(_ value: Double, in abilities: inout ManagerWorldAbilities) {
        switch self {
        case .contact: abilities.contact = value; case .power: abilities.power = value; case .discipline: abilities.discipline = value
        case .speed: abilities.speed = value; case .defense: abilities.defense = value; case .arm: abilities.arm = value
        case .velocity: abilities.velocity = value; case .control: abilities.control = value; case .stuff: abilities.stuff = value
        case .stamina: abilities.stamina = value
        }
    }
}

enum ManagerTrainingTeamFocus: String, Codable, CaseIterable, Equatable, Identifiable {
    case balanced, skills, fielding, conditioning, rest
    var id: String { rawValue }
    var label: String {
        switch self {
        case .balanced: "균형"; case .skills: "기술"; case .fielding: "수비"; case .conditioning: "체력"; case .rest: "휴식"
        }
    }
}

struct ManagerTrainingOverride: Codable, Equatable, Identifiable {
    let playerID: UUID
    var ability: ManagerTrainingAbility?
    var id: UUID { playerID }
}

struct ManagerTrainingPlan: Codable, Equatable {
    var focus: ManagerTrainingTeamFocus = .rest
    var overrides: [ManagerTrainingOverride] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.focus == rhs.focus && lhs.overrides.sorted { $0.playerID.uuidString < $1.playerID.uuidString }
            == rhs.overrides.sorted { $0.playerID.uuidString < $1.playerID.uuidString }
    }

    func validate(roster: [ManagerWorldPlayer]) throws {
        guard Set(roster.map(\.id)).count == roster.count,
              Set(overrides.map(\.playerID)).count == overrides.count,
              overrides.count <= roster.count else { throw ManagerTrainingError.invalidPlan }
        let players = Dictionary(uniqueKeysWithValues: roster.map { ($0.id, $0) })
        for override in overrides {
            guard let player = players[override.playerID],
                  override.ability.map({ ManagerTrainingAbility.allowed(for: player.role).contains($0) }) != false else {
                throw ManagerTrainingError.invalidPlan
            }
        }
    }
}

struct ManagerSaveTrainingPlanCommand: Codable, Equatable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
    let plan: ManagerTrainingPlan
    var clubAI: ManagerClubAISettings? = nil
}

struct ManagerTrainingPlanReceipt: Codable, Equatable, Identifiable {
    let command: ManagerSaveTrainingPlanCommand
    let resultRevision: Int
    var id: UUID { command.id }
}

struct ManagerTrainingAbilityChange: Codable, Equatable {
    let ability: ManagerTrainingAbility
    let before: Double
    let after: Double
}

struct ManagerTrainingPlayerResult: Codable, Equatable, Identifiable {
    let playerID: UUID
    let beforeFatigue: Int
    let gameCost: Int
    let trainingCost: Int
    let recovery: Int
    let afterFatigue: Int
    let changes: [ManagerTrainingAbilityChange]
    var aiReason: ManagerClubAITrainingReason? = nil
    var coachGrowthPercent: Int? = nil
    var coachRecovery: Int? = nil
    var id: UUID { playerID }
}

struct ManagerTrainingDay: Codable, Equatable {
    let date: String
    let resultRevision: Int
    let planCommandID: UUID
    let players: [ManagerTrainingPlayerResult]
    var clubAIVersion: Int? = nil
}

struct ManagerTrainingState: Codable, Equatable {
    var version = 1
    let adoptedAt: String
    let adoptedRevision: Int
    let initialPlayers: [ManagerWorldPlayer]
    var plan: ManagerTrainingPlan
    var receipts: [ManagerTrainingPlanReceipt]
    var days: [ManagerTrainingDay] = []
    var clubAI: ManagerClubAIAdoption? = nil
    var coachEffectsAdoptedRevision: Int? = nil

    func preservesPrefix(of previous: Self) -> Bool {
        let sameVersion = version == previous.version
        let adoptingAI = previous.version == 1 && version == 2 && previous.clubAI == nil && clubAI != nil
        return (sameVersion || adoptingAI)
            && adoptedAt == previous.adoptedAt && adoptedRevision == previous.adoptedRevision
            && initialPlayers == previous.initialPlayers
            && Array(receipts.prefix(previous.receipts.count)) == previous.receipts
            && Array(days.prefix(previous.days.count)) == previous.days
            && (previous.clubAI == nil || clubAI == previous.clubAI)
            && (previous.coachEffectsAdoptedRevision == nil || coachEffectsAdoptedRevision == previous.coachEffectsAdoptedRevision)
    }

    /// Read validation replays saved inputs, never runs match RNG or edits a legacy world.
    @MainActor func validate(in world: ManagerWorld) throws {
        func require(_ condition: Bool) throws { if !condition { throw ManagerTrainingError.invalidState } }
        let adoption = try GameDate(adoptedAt), current = try GameDate(world.gameDate)
        try require(((version == 1 && [2, 4].contains(world.version) && clubAI == nil)
                     || (version == 2 && [3, 4].contains(world.version) && clubAI != nil))
                    && adoptedRevision > 0 && adoptedRevision <= world.revision)
        try require(adoption >= GameDate(world.startDate) && adoption <= current)
        let registeredAtAdoption = world.players.filter { player in
            !ManagerJapanMarket.isJapanese(player.teamID) || world.importIsRegistered(player.id, through: adoptedRevision)
        }
        try require(initialPlayers.map(\.id) == registeredAtAdoption.map(\.id))
        try require(Set(initialPlayers.map(\.id)).count == initialPlayers.count)
        try require(zip(initialPlayers, registeredAtAdoption).allSatisfy { pair in
            pair.0.hasSameIdentity(as: pair.1) && pair.0.teamID == pair.1.teamID
        })
        try require(initialPlayers.allSatisfy {
            (0...100).contains($0.fatigue) && $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) }
        })
        try require(!receipts.isEmpty && Set(receipts.map(\.id)).count == receipts.count)
        let otherIDs = (world.preparation?.commandIDs ?? []) + (world.play?.receipts.map(\.id) ?? [])
        try require(Set(receipts.map(\.id)).isDisjoint(with: Set(otherIDs)))
        let preparationRevisions = world.preparation?.commandRevisions ?? []
        let otherRevisions = preparationRevisions.compactMap { $0 >= 0 && $0 < Int.max ? $0 + 1 : nil }
            + (world.play?.receipts.map(\.resultRevision) ?? [])
        try require(Set(receipts.map(\.resultRevision)).isDisjoint(with: Set(otherRevisions)))
        var previousRevision = 0, previousDate = adoption
        for (index, receipt) in receipts.enumerated() {
            let command = receipt.command, date = try GameDate(receipt.command.expectedGameDate)
            try command.plan.validate(roster: world.roster(world.controlledClubID, through: command.expectedRevision))
            try require(command.expectedRevision >= previousRevision && command.expectedRevision < Int.max)
            try require(receipt.resultRevision == command.expectedRevision + 1 && receipt.resultRevision <= world.revision)
            try require(date >= previousDate && date >= adoption && date <= current)
            if index == 0 {
                try require(receipt.resultRevision == adoptedRevision && date == adoption)
            }
            previousRevision = receipt.resultRevision; previousDate = date
        }
        try require(plan == receipts.last?.command.plan)
        let aiReceipts = receipts.filter { $0.command.clubAI != nil }
        if let ai = clubAI {
            try ai.settings.validate()
            guard let first = aiReceipts.first else { throw ManagerTrainingError.invalidState }
            try require(ai.version == 1 && first.id == ai.commandID && first.resultRevision == ai.adoptedRevision
                        && first.command.expectedGameDate == ai.adoptedAt)
            try require(ai.adoptedRevision >= adoptedRevision && ai.adoptedRevision <= world.revision)
            try require(ai.adoptedAt >= adoptedAt && ai.adoptedAt <= world.gameDate)
            try require(aiReceipts.allSatisfy { $0.command.clubAI == ai.settings })
        } else { try require(aiReceipts.isEmpty) }
        let count = adoption.days(to: current)
        try require((0...366).contains(count) && days.count == count)
        if let coachRevision = coachEffectsAdoptedRevision {
            try require(coachRevision > adoptedRevision && coachRevision <= world.revision
                        && days.contains { $0.resultRevision == coachRevision })
            try require(!ManagerTrainingRules.coachCards(in: world, before: coachRevision - 1).isEmpty)
        }
        var players = initialPlayers, adoptionPlayers = initialPlayers, priorDayRevision = adoptedRevision
        for (index, day) in days.enumerated() {
            let expectedDate = adoption.adding(days: index).description
            try require(day.date == expectedDate && day.resultRevision > adoptedRevision)
            try require(day.resultRevision >= priorDayRevision && day.resultRevision <= world.revision)
            guard let planReceipt = receipts.last(where: { $0.resultRevision < day.resultRevision }),
                  let dateReceipt = world.play?.receipts.first(where: { $0.resultRevision == day.resultRevision }),
                  case .date = dateReceipt.command else { throw ManagerTrainingError.invalidState }
            try require(planReceipt.id == day.planCommandID && planReceipt.command.expectedGameDate <= day.date)
            try require(dateReceipt.closedDates.contains(day.date))
            let aiVersion = clubAI.flatMap { day.resultRevision > $0.adoptedRevision ? 1 : nil }
            try require(day.clubAIVersion == aiVersion)
            let coaches = coachEffectsAdoptedRevision.map { $0 <= day.resultRevision } == true
                ? ManagerTrainingRules.coachInputs(in: world, before: day.resultRevision - 1) : (cards: [], levels: [:])
            let computed = try ManagerTrainingRules.day(date: day.date, players: players, world: world,
                                                       plan: planReceipt.command.plan, clubAIVersion: aiVersion,
                                                       coachCards: coaches.cards, coachLevels: coaches.levels)
            try require(computed.results == day.players)
            players = computed.players; priorDayRevision = day.resultRevision
            if let ai = clubAI, day.resultRevision <= ai.adoptedRevision { adoptionPlayers = players }
        }
        for receipt in receipts {
            let expectedDate: String
            if let day = days.last(where: { $0.resultRevision <= receipt.command.expectedRevision }) {
                expectedDate = try GameDate(day.date).adding(days: 1).description
            } else { expectedDate = adoptedAt }
            try require(receipt.command.expectedGameDate == expectedDate)
        }
        if let ai = clubAI {
            let expected = Dictionary(uniqueKeysWithValues: world.rules.teamIDs.filter { $0 != world.controlledClubID }.map { team in
                (team, ManagerLineupRules.suggest(roster: world.marketPlayers(adoptionPlayers, through: ai.adoptedRevision, registeredOnly: true).filter { $0.teamID == team }).rotation)
            })
            try require(ai.rotations == expected)
        }
        players = try ManagerTrainingRules.addSettledImports(to: players, in: world, through: world.revision)
        try require(players == world.players)
    }
}

enum ManagerTrainingError: LocalizedError {
    case invalidPlan, invalidState, conflict, activeMatch
    var errorDescription: String? {
        switch self {
        case .invalidPlan: "훈련 계획의 선수와 중점을 확인해 주세요. 기존 계획은 보존했습니다."
        case .invalidState: "훈련·휴식 적용 기록을 확인할 수 없습니다. 기존 자료는 변경하지 않았습니다."
        case .conflict: "훈련 자료가 변경됐습니다. 최신 자료를 불러온 뒤 다시 확인해 주세요."
        case .activeMatch: "진행 중인 경기를 마친 뒤 훈련 계획을 변경하거나 날짜를 진행해 주세요."
        }
    }
}

@MainActor enum ManagerTrainingRules {
    static let dailyGrowth = 0.03
    static let normalTrainingCost = 4
    static let sleepRecovery = 4
    static let restRecovery = 18

    static func fatigueFactor(_ fatigue: Double) -> Double {
        max(0.7, 1 - max(0, fatigue - 40) * 0.005)
    }

    static func targets(for player: ManagerWorldPlayer, plan: ManagerTrainingPlan) -> [ManagerTrainingAbility] {
        if let override = plan.overrides.first(where: { $0.playerID == player.id }) {
            return override.ability.map { [$0] } ?? []
        }
        switch plan.focus {
        case .balanced: return ManagerTrainingAbility.allowed(for: player.role)
        case .skills: return player.role == .batter ? [.contact, .power, .discipline] : [.velocity, .control, .stuff]
        case .fielding: return [.speed, .defense, .arm]
        case .conditioning: return player.role == .batter ? [.speed] : [.stamina]
        case .rest: return []
        }
    }

    static func plannedWorld(_ command: ManagerSaveTrainingPlanCommand, in world: ManagerWorld) throws -> ManagerWorld {
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision == world.revision, command.expectedGameDate == world.gameDate else {
            throw ManagerTrainingError.conflict
        }
        try command.plan.validate(roster: world.roster(world.controlledClubID))
        try command.clubAI?.validate()
        if let existing = world.training?.clubAI, let requested = command.clubAI, existing.settings != requested {
            throw ManagerTrainingError.conflict
        }
        var next = world
        let revision = world.revision + 1
        let receipt = ManagerTrainingPlanReceipt(command: command, resultRevision: revision)
        if var training = world.training {
            guard !training.receipts.contains(where: { $0.id == command.id }) else { throw ManagerTrainingError.conflict }
            training.plan = command.plan; training.receipts.append(receipt); next.training = training
        } else {
            next.training = ManagerTrainingState(adoptedAt: world.gameDate, adoptedRevision: revision,
                initialPlayers: world.players, plan: command.plan, receipts: [receipt])
        }
        if let settings = command.clubAI, next.training?.clubAI == nil {
            let rotations = Dictionary(uniqueKeysWithValues: world.rules.teamIDs.filter { $0 != world.controlledClubID }.map { team in
                (team, ManagerLineupRules.suggest(roster: world.roster(team)).rotation)
            })
            next.training?.clubAI = ManagerClubAIAdoption(settings: settings, adoptedAt: world.gameDate,
                adoptedRevision: revision, commandID: command.id, rotations: rotations)
            next.training?.version = 2
        }
        next.version = world.version == 4 ? 4 : next.training?.clubAI == nil ? 2 : 3
        next.revision = revision
        return next
    }

    /// The caller commits this with the date receipt and target date in the same world aggregate.
    static func applyClosedDates(_ dates: [String], to world: inout ManagerWorld, resultRevision: Int) throws {
        guard var training = world.training else { return }
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard resultRevision == world.revision, resultRevision > training.adoptedRevision,
              let planReceipt = training.receipts.last, planReceipt.resultRevision < resultRevision else {
            throw ManagerTrainingError.invalidState
        }
        let first = try training.days.last.map { try GameDate($0.date).adding(days: 1) } ?? GameDate(training.adoptedAt)
        let target = try GameDate(world.gameDate), count = first.days(to: target)
        guard count > 0, count <= 366,
              dates == (0..<count).map({ first.adding(days: $0).description }) else {
            throw ManagerTrainingError.invalidState
        }
        let coaches = coachInputs(in: world, before: resultRevision - 1)
        if training.coachEffectsAdoptedRevision == nil, !coaches.cards.isEmpty {
            training.coachEffectsAdoptedRevision = resultRevision
        }
        var players = world.players
        for date in dates {
            let aiVersion = training.clubAI.flatMap { resultRevision > $0.adoptedRevision ? 1 : nil }
            let computed = try day(date: date, players: players, world: world, plan: training.plan,
                                   clubAIVersion: aiVersion, coachCards: coaches.cards, coachLevels: coaches.levels)
            training.days.append(ManagerTrainingDay(date: date, resultRevision: resultRevision,
                planCommandID: planReceipt.id, players: computed.results, clubAIVersion: aiVersion))
            players = computed.players
        }
        world.players = players; world.training = training
    }

    static func preview(in world: ManagerWorld) throws -> [ManagerTrainingPlayerResult] {
        guard let training = world.training else { return [] }
        guard world.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        let coaches = coachInputs(in: world, before: world.revision)
        return try day(date: world.gameDate, players: world.players, world: world, plan: training.plan,
                       clubAIVersion: training.clubAI == nil ? nil : 1,
                       coachCards: coaches.cards, coachLevels: coaches.levels).results
    }

    static func coachCards(in world: ManagerWorld, before revision: Int) -> [ManagerCoachCard] {
        world.coachStaff?.activeCards(before: revision) ?? []
    }

    fileprivate static func coachInputs(in world: ManagerWorld, before revision: Int) -> (cards: [ManagerCoachCard], levels: [String: Int]) {
        guard let staff = world.coachStaff else { return ([], [:]) }
        let state = staff.presetState(before: revision)
        return (state.cards(for: state.activeIDs), state.upgrades.mapValues(\.level))
    }

    private struct Workload {
        var plateAppearances = 0
        var pitches = 0
        var stamina: Double?
        var fielded = false
        var participated: Bool { plateAppearances > 0 || pitches > 0 || fielded }
        var amount: Double {
            Double(plateAppearances) + Double(pitches) * (0.3 + 0.002 * (100 - (stamina ?? 100)))
        }
    }

    /// Inputs are immutable completed match snapshots, never the latest player's improved stamina.
    private static func workloads(date: String, world: ManagerWorld) throws -> [UUID: Workload] {
        var workload: [UUID: Workload] = [:]
        for match in world.play?.matches ?? [] where match.completedRevision != nil && match.game.fixture.date == date {
            let game = match.game
            guard game.complete else { throw ManagerTrainingError.invalidState }
            for team in [game.home, game.away] {
                if let ids = game.appearedBatterIDs(teamID: team.teamID) {
                    for id in ids { workload[id, default: Workload()].fielded = true }
                }
            }
            let snapshots = game.home.players + game.away.players
            guard Set(snapshots.map(\.id)).count == snapshots.count else { throw ManagerTrainingError.invalidState }
            let players = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
            for event in game.events {
                guard let batter = players[event.batterID], batter.role == .batter,
                      let pitcher = players[event.pitcherID], pitcher.role == .pitcher,
                      (0...100).contains(pitcher.abilities.stamina), event.pitchCount > 0 else {
                    throw ManagerTrainingError.invalidState
                }
                workload[batter.id, default: Workload()].plateAppearances += 1
                if let stamina = workload[pitcher.id]?.stamina, stamina != pitcher.abilities.stamina {
                    throw ManagerTrainingError.invalidState
                }
                workload[pitcher.id, default: Workload()].stamina = pitcher.abilities.stamina
                workload[pitcher.id, default: Workload()].pitches += event.pitchCount
            }
        }
        return workload
    }

    static func addSettledImports(to players: [ManagerWorldPlayer], in world: ManagerWorld,
                                  through revision: Int) throws -> [ManagerWorldPlayer] {
        guard world.japanMarket != nil else { return players }
        let known = Set(players.map(\.id))
        let incoming = try world.japaneseImports.filter {
            !known.contains($0.id) && world.importIsRegistered($0.id, through: revision)
        }.map { saved in
            guard let original = ManagerJapanMarket.seedPlayer(seed: world.seed, team: saved.teamID,
                number: saved.number), original.hasSameIdentity(as: saved) else { throw ManagerTrainingError.invalidState }
            return original
        }
        return players + incoming
    }

    static func day(date: String, players: [ManagerWorldPlayer], world: ManagerWorld,
                     plan: ManagerTrainingPlan, clubAIVersion: Int? = nil,
                     coachCards: [ManagerCoachCard] = [], coachLevels: [String: Int] = [:]) throws -> (players: [ManagerWorldPlayer], results: [ManagerTrainingPlayerResult]) {
        _ = try GameDate(date)
        guard Set(players.map(\.id)).count == players.count else { throw ManagerTrainingError.invalidState }
        let dayRevision = world.market == nil ? world.revision
            : world.play?.receipts.first { $0.closedDates.contains(date) }.map { $0.resultRevision - 1 } ?? world.revision
        let baseRoster = try addSettledImports(to: players, in: world, through: dayRevision)
        let players = world.marketPlayers(baseRoster, through: dayRevision)
        let roster = players.filter { $0.teamID == world.controlledClubID }
        let ownedIDs = Set(roster.map(\.id))
        let plan = !world.hasRegistrationChanges(through: dayRevision) ? plan : ManagerTrainingPlan(focus: plan.focus,
            overrides: plan.overrides.filter { ownedIDs.contains($0.playerID) })
        try plan.validate(roster: roster)
        let workload = try workloads(date: date, world: world)
        guard clubAIVersion == nil || (clubAIVersion == 1 && world.training?.clubAI != nil) else {
            throw ManagerTrainingError.invalidState
        }
        if clubAIVersion != nil { try world.training?.clubAI?.settings.validate() }
        guard Set(workload.keys).isSubset(of: Set(players.map(\.id))) else { throw ManagerTrainingError.invalidState }
        var updated: [ManagerWorldPlayer] = [], results: [ManagerTrainingPlayerResult] = []
        for original in players {
            guard (0...100).contains(original.fatigue), original.abilities.values.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else {
                throw ManagerTrainingError.invalidState
            }
            let activity = workload[original.id] ?? Workload()
            guard activity.amount.isFinite && activity.amount >= 0 && activity.amount < Double(Int.max) else {
                throw ManagerTrainingError.invalidState
            }
            let gameCost = Int(activity.amount.rounded(.toNearestOrAwayFromZero))
            let afterGame = min(100, original.fatigue + min(100, gameCost))
            let aiReason: ManagerClubAITrainingReason?
            let effectivePlan: ManagerTrainingPlan
            if original.teamID == world.controlledClubID {
                effectivePlan = plan; aiReason = nil
            } else if clubAIVersion == 1, let settings = world.training?.clubAI?.settings {
                let reason = ManagerClubAIRules.trainingReason(afterGameFatigue: afterGame, settings: settings)
                aiReason = reason
                effectivePlan = ManagerTrainingPlan(focus: reason == .recovery ? .rest : .balanced)
            } else { effectivePlan = ManagerTrainingPlan(); aiReason = nil }
            let boost: ManagerCoachEffect? = original.teamID == world.controlledClubID && !coachCards.isEmpty
                ? ManagerCoachEffect.combined(coachCards, levels: coachLevels, for: original) : nil
            let targetAbilities = targets(for: original, plan: effectivePlan)
            let trainingCost = targetAbilities.isEmpty ? 0 : normalTrainingCost
            var player = original, changes: [ManagerTrainingAbilityChange] = []
            if !targetAbilities.isEmpty {
                let baseShare = dailyGrowth * fatigueFactor(Double(afterGame)) / Double(targetAbilities.count)
                let share = baseShare * (1 + Double(boost?.growthPercent ?? 0) / 100)
                for ability in targetAbilities {
                    let before = ability.value(in: original.abilities), after = min(100, before + share)
                    ability.setting(after, in: &player.abilities)
                    if before != after { changes.append(ManagerTrainingAbilityChange(ability: ability, before: before, after: after)) }
                }
            }
            let afterTraining = min(100, afterGame + trainingCost)
            let baseRecovery = min(afterTraining, sleepRecovery + (targetAbilities.isEmpty && !activity.participated ? restRecovery : 0))
            let extraRecovery = min(afterTraining - baseRecovery, (boost?.conditionCare ?? 0) / 4)
            let recovery = baseRecovery + extraRecovery
            player.fatigue = afterTraining - recovery
            updated.append(player)
            results.append(ManagerTrainingPlayerResult(playerID: original.id, beforeFatigue: original.fatigue,
                gameCost: gameCost, trainingCost: trainingCost, recovery: recovery,
                afterFatigue: player.fatigue, changes: changes, aiReason: aiReason,
                coachGrowthPercent: !changes.isEmpty && (boost?.growthPercent ?? 0) > 0 ? boost?.growthPercent : nil,
                coachRecovery: extraRecovery > 0 ? extraRecovery : nil))
        }
        return (world.canonicalMarketPlayers(updated), results)
    }
}
