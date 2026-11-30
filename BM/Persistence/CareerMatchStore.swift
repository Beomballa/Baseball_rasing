import Foundation
import SwiftData

enum CareerSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static var models: [any PersistentModel.Type] {
        [CareerSchemaV1.Player.self, CareerSchemaV1.PitchMastery.self, CareerSchemaV2.CalendarState.self, MatchRecord.self]
    }
    @Model final class MatchRecord {
        @Attribute(.unique) var key: String
        var playerID: UUID
        var fixtureID: String
        var gameDate: String
        var opponentID: String
        var appearance: Bool
        var payload: Data
        var revision: Int
        var completed: Bool
        var fatigueBefore: Int
        var fatigueAfter: Int
        var rulesVersion: String

        @MainActor init(player: CareerPlayer, fixture: SeasonFixture, match: CareerMatch) throws {
            key = Self.key(player.id, fixture.id); playerID = player.id
            fixtureID = fixture.id; gameDate = fixture.date.description; opponentID = fixture.opponent(of: try player.modelContext.map {context in
                guard let state=try context.fetch(FetchDescriptor<CareerCalendarState>()).first(where:{$0.playerID == player.id}) else {throw CalendarError.staleState}
                return try state.teamID(for:player,on:fixture.date)
            } ?? player.schoolID)
            appearance = match.appearance; payload = try JSONEncoder().encode(match)
            revision = 0; completed = false; fatigueBefore = player.fatigue; fatigueAfter = player.fatigue
            rulesVersion = "native-match-v1"
        }
        // Detached display projection; this record is never inserted into the official match context.
        @MainActor init(assessment:GoalSpecialAssessment,match:CareerMatch,playerID:UUID) throws {
            let number=assessment.games.count+(match.completed ? 0:1)
            key="assessment-display/"+assessment.id+"/"+String(number);self.playerID=playerID
            fixtureID=assessment.id+"/game/"+String(number);gameDate=assessment.date;opponentID=assessment.opponentID
            appearance=true;payload=try JSONEncoder().encode(match);revision=assessment.calendarRevision;completed=match.completed
            fatigueBefore=assessment.fatigue;fatigueAfter=assessment.fatigue;rulesVersion="native-match-v2"
        }
        #if DEBUG
        // Historical QA fixtures are validated against registration/fixtures by the service ledger.
        init(verificationPlayerID:UUID,teamID:String,fixture:SeasonFixture,match:CareerMatch,fatigue:Int) throws {
            guard fixture.includes(teamID),match.completed,match.appearance else {throw MatchError.invalidRecord}
            key=Self.key(verificationPlayerID,fixture.id);playerID=verificationPlayerID;fixtureID=fixture.id
            gameDate=fixture.date.description;opponentID=fixture.opponent(of:teamID);appearance=match.appearance
            payload=try JSONEncoder().encode(match);revision=0;completed=match.completed
            fatigueBefore=fatigue;fatigueAfter=fatigue;rulesVersion="native-match-v2"
        }
        #endif
        static func key(_ playerID: UUID, _ fixtureID: String) -> String { "\(playerID.uuidString):\(fixtureID)" }
        func snapshot() throws -> CareerMatch {
            try CareerMatchReadSnapshot(self).validated()
        }
    }
}

typealias CareerMatchRecord = CareerSchemaV3.MatchRecord

// 원장 원문과 메타데이터의 값 복사본만 다른 실행기로 전달하고 SwiftData 모델은 기존 컨텍스트에 둔다.
struct CareerMatchReadSnapshot: Sendable, Equatable {
    let key:String,fixtureID:String,gameDate:String,opponentID:String,rulesVersion:String
    let playerID:UUID
    let appearance:Bool,completed:Bool
    let payload:Data
    let revision:Int,fatigueBefore:Int,fatigueAfter:Int
    init(_ record:CareerMatchRecord) {
        key=record.key;fixtureID=record.fixtureID;gameDate=record.gameDate;opponentID=record.opponentID
        rulesVersion=record.rulesVersion;playerID=record.playerID;appearance=record.appearance
        completed=record.completed;payload=record.payload;revision=record.revision
        fatigueBefore=record.fatigueBefore;fatigueAfter=record.fatigueAfter
    }
    func validated() throws -> CareerMatch {
            guard ["native-match-v1", "native-match-v2", "native-continuation-v1"].contains(rulesVersion), let match = try? JSONDecoder().decode(CareerMatch.self, from: payload),
                  match.completed == completed, match.appearance == appearance else { throw MatchError.invalidRecord }
            if let stats = match.fieldStats, [2, 3].contains(stats.version) {
                guard let active = stats.activeTraits, TraitLoadout.valid(active) else { throw MatchError.invalidRecord }
                if stats.version == 3 {
                    guard let mastery = stats.positionMastery, mastery.isFinite, (0...100).contains(mastery), FieldPosition(rawValue: stats.position) != nil else { throw MatchError.invalidRecord }
                }
            }
            guard match.competition == nil || ["college","domestic-development","mlb-development","domestic-first-team","npb-first-team","mlb-first-team"].contains(match.competition!) else {throw MatchError.invalidRecord}
            if let performance = match.scoutingPerformance {
                guard let role = PlayerRole(rawValue:match.role) else {throw MatchError.invalidRecord}
                try performance.validate(line:match.line,role:role)
            }
            if let attack=match.npcAttack {
                guard let roster=match.npcFielders,match.controlVersion == 2,match.battedBallVersion == 1,
                      attack.competition == (match.competition ?? "highschool") else {throw MatchError.invalidRecord}
                try roster.validate();try attack.validate(roster:roster)
            }
            if let preparation=match.preparation {
                guard preparation.version == (match.npcAttack == nil ? 1:2),preparation.fixtureID == fixtureID,match.appearance,
                      MatchPlanChoice.choices(match.role).contains(preparation.choice),let roster=match.npcFielders else {throw MatchError.invalidRecord}
                try preparation.season?.validate(analysis: preparation.analysis, date: GameDate(gameDate))
                try roster.validate()
                guard preparation.analysis == MatchOppositionAnalysis.make(roster:roster,isHome:match.isHome,attack:match.npcAttack) else {throw MatchError.invalidRecord}
            }
            if match.lineupSeasons != nil {
                _ = try match.validatedLineupSeasons(on: GameDate(gameDate), fixtureID: fixtureID)
            }
            if let weather = match.weather {
                guard weather.fixtureID == fixtureID, weather.date == gameDate,
                      weather.homeID == match.playerRecords?.home.teamID,
                      MatchWeatherVenues.isOutdoor(weather.homeID), MatchExtraInnings.competitions.contains(match.competition ?? "") else { throw MatchError.invalidRecord }
            }
            try match.npcReadiness?.validate(match:match,date:gameDate)
            try match.clubSelection?.validate(fixtureID:fixtureID,playerID:playerID,date:gameDate,competition:match.competition,appearance:match.appearance,role:match.role)
            if let selection=match.clubSelection {
                guard match.npcFielders?.team(home:match.isHome).teamID == selection.review.teamID,
                      match.fieldStats?.position == selection.review.position else {throw MatchError.invalidRecord}
            }
            try match.projectFeedback?.validate(match:match,key:key,date:gameDate)
            try match.validatePitching()
            try match.validateRunnerManagement()
            try match.inningScores?.validate(match: match)
            try match.pitchLog?.validate(match:match)
            try match.playerRecords?.validate(match:match)
            try match.validatePitchEvents()
            try match.validateRunning()
            if let records=match.playerRecords {
                guard records.careerID == playerID,records.fixtureID == fixtureID,
                      records.year == (try GameDate(gameDate)).year,
                      key == CareerMatchRecord.key(playerID,fixtureID) else {throw MatchError.invalidRecord}
            }
            try match.validateDetailedField()
            if let roster=match.npcFielders {
                guard roster.year == (try GameDate(gameDate)).year,roster.team(home:!match.isHome).teamID == opponentID else {throw MatchError.invalidRecord}
            }
            try match.positionExperience?.validate(match: match)
            try match.abilityExperience?.validate(match: match)
            if let growth = match.abilityExperience {
                guard growth.year == (try GameDate(gameDate)).year else { throw MatchError.invalidRecord }
            }
            guard match.continuationVersion == nil || match.continuationVersion == 1,
                  (rulesVersion == "native-continuation-v1") == (match.continuation != nil),
                  match.completionSettlement == nil || match.continuationVersion == 1 else { throw MatchError.invalidRecord }
            if let continuation = match.continuation {
                guard match.continuationVersion == 1, continuation.homeID == match.npcFielders?.home.teamID,
                      continuation.awayID == match.npcFielders?.away.teamID else { throw MatchError.invalidRecord }
                try continuation.validate(match: match, original: gameDate)
            }
            try match.completionSettlement?.validate(match: match, original: gameDate)
            try match.eligibility?.validate(match: match, fixture: fixtureID, date: gameDate)
            return match
    }
}

struct CareerManualValidationJob: Sendable {
    fileprivate let source: CareerMatchReadSnapshot
    fileprivate let task: Task<CareerMatch, Error>

    func cancel() { task.cancel() }
}

struct CareerPreparedManualInput: Sendable {
    fileprivate let source:CareerMatchReadSnapshot
    fileprivate let calendarRevision:Int,playerDate:String,playerFatigue:Int
    fileprivate let previous:CareerMatch,updated:CareerMatch,payload:Data
    #if DEBUG
    var preparedOnMainThread=Thread.isMainThread
    #endif
}

struct CareerCommittedManualInput {
    let previous:CareerMatch,updated:CareerMatch
    fileprivate let saved:CareerMatchReadSnapshot
    func matches(_ record:CareerMatchRecord) -> Bool { saved == CareerMatchReadSnapshot(record) }
}

@MainActor enum CareerMatchStore {
    static func record(player: CareerPlayer, fixture: SeasonFixture, in context: ModelContext) throws -> CareerMatchRecord? {
        let key = CareerMatchRecord.key(player.id, fixture.id)
        return try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate: #Predicate { $0.key == key })).first
    }
    static func isCompleted(player: CareerPlayer, fixture: SeasonFixture, in context: ModelContext) throws -> Bool {
        guard let saved = try record(player: player, fixture: fixture, in: context) else { return false }
        return try saved.snapshot().completed
    }
    static func today(player: CareerPlayer, state: CareerCalendarState) throws -> SeasonFixture {
        if let resumed = try resumedRecord(player: player, state: state) { return try originalFixture(resumed) }
        let date = try GameDate(player.gameDate)
        guard state.playerID == player.id,
              let fixture = try state.fixtures(for: player, year: date.year).first(where: { $0.date == date }) else { throw MatchError.noFixture }
        return fixture
    }
    static func start(player: CareerPlayer, state: CareerCalendarState, planChoice:MatchPlanChoice? = nil, in context: ModelContext,
                      save: CalendarProgression.Save = { try $0.save() }) throws -> CareerMatchRecord {
        try ContractRegistrationStore.withEvidenceReadScope {
            try startInScope(player:player,state:state,planChoice:planChoice,in:context,save:save)
        }
    }

    private static func startInScope(player: CareerPlayer, state: CareerCalendarState, planChoice: MatchPlanChoice?,
                                     in context: ModelContext, save: CalendarProgression.Save) throws -> CareerMatchRecord {
        let fixture = try today(player: player, state: state)
        if let saved = try record(player: player, fixture: fixture, in: context) {
            let match = try saved.snapshot()
            guard match.clubSelection?.fixtureNumber.map({ $0 == fixture.number }) ?? true else { throw MatchError.invalidRecord }
            return saved
        }
        try CareerTrainingStore.requireNoPending(player: player, in: context)
        guard state.hasAction(on: player.gameDate) else { throw MatchError.preparation }
        let seed = (player.id.uuidString + fixture.id).utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        let plan=try state.competition(for:player,year:fixture.date.year)
        let selection = try ClubSelectionStore.matchSelection(player:player,calendar:state,fixture:fixture,in:context)
        var match = CareerMatch(random: seed, isHome: fixture.homeID == plan.teamID, role: player.roleRaw,
                                appearance: selection?.appearance ?? fixture.isAppearance(for: player.role), contact: player.contact, power: player.power,
                                discipline: player.discipline, mastery: Dictionary(uniqueKeysWithValues: player.pitches.map { ($0.code, $0.mastery) }))
        match.clubSelection=selection
        match.competition=plan.membership?.level
        // Old schema fixtures and saved matches retain their original rules.
        if context.container.schema.entities.contains(where: { $0.name == "PlayerAbilities" }),
           let profile = try PlayerAbilityStore.profile(playerID: player.id, in: context) {
            match.abilityStats = MatchAbilityStats(mental: try profile.value(for: .mental),
                velocity: player.role == .pitcher ? try profile.value(for: .velocity) : nil,
                control: player.role == .pitcher ? try profile.value(for: .control) : nil,
                stuff: player.role == .pitcher ? try profile.value(for: .stuff) : nil,
                stamina: player.role == .pitcher ? try profile.value(for: .stamina) : nil, fatigue: player.fatigue)
        }
        // Non-appearance team games are only simulated after explicit confirmation, not on screen entry.
        match.continuationVersion = 1
        match.controlVersion = 2
        match.trainingEffectsVersion = 1
        match.fieldStats = MatchFieldStats(speed: player.speed, defense: player.defense, arm: player.arm,
                                          position: player.role == .pitcher ? "P" : player.positionRaw)
        if context.container.schema.entities.contains(where: { $0.name == "PlayerTraits" }),
           let traits = try PlayerTraitStore.profile(playerID: player.id, in: context) {
            match.fieldStats?.version = 2
            match.fieldStats?.activeTraits = try traits.snapshot().active
        }
        if player.role == .batter, context.container.schema.entities.contains(where: { $0.name == "PlayerPositions" }) {
            guard let position = FieldPosition(rawValue: player.positionRaw),
                  let profile = try PlayerPositionStore.profile(playerID: player.id, in: context) else { throw TrainingError.invalidRecord }
            match.fieldStats?.version = 3
            let active = match.fieldStats?.activeTraits ?? []
            match.fieldStats?.activeTraits = active
            let skill = try profile.snapshot().skill(position)
            match.fieldStats?.positionMastery = skill.mastery
            if match.appearance {
                match.positionExperience = MatchPositionExperience(position: position, before: skill,
                    profileRevision: profile.revision, age: try state.age(of: player), fatigue: player.fatigue)
            }
        }
        match.pitching=MatchPitching(startingFatigue:player.fatigue)
        match.detailedFieldVersion=5;match.fieldPlays=[];match.runnerProfiles=[nil,nil,nil]
        match.battedBallVersion=1
        match.npcFielders=MatchNPCFielders.make(year:fixture.date.year,competition:match.competition ?? "highschool",homeID:fixture.homeID,awayID:fixture.awayID)
        if let roster=match.npcFielders {match.npcAttack=MatchNPCAttack.makeComplete(roster:roster)}
        if let planChoice {
            guard match.appearance,MatchPlanChoice.choices(match.role).contains(planChoice),let roster=match.npcFielders else {throw MatchError.invalidInput}
            match.preparation=MatchPreparation(version:2,fixtureID:fixture.id,choice:planChoice,analysis:MatchOppositionAnalysis.make(roster:roster,isHome:match.isHome,attack:match.npcAttack))
        }
        if match.appearance, match.abilityStats != nil {
            let values = try Dictionary(uniqueKeysWithValues: MatchAbilityExperience.kinds(role: player.roleRaw).map {
                ($0.rawValue, try CareerTrainingStore.value(player: player, code: nil, kind: $0, in: context))
            })
            let year = try GameDate(player.gameDate).year
            match.abilityExperience = MatchAbilityExperience(year: year, age: try state.age(of: player),
                fatigue: player.fatigue, before: values, annualBefore: try annualAbilityXP(playerID: player.id, year: year, in: context))
            try match.abilityExperience?.validate(match: match)
        }
        match.scoutingPerformance = .tracked
        match.inningScores = MatchInningScores()
        match.prepareRunnerManagement()
        match.enableBench()
        if match.npcAttack != nil {
            match.playerRecords = MatchPlayerRecords.make(match: match, careerID: player.id, fixtureID: fixture.id,
                                                          trackEarnedRuns: true, trackDecisions: true, trackFielding: true, trackPlateTrace: true)
        }
        if match.playerRecords != nil {
            match.pitchLog=MatchPitchLog()
            match.npcReadiness=try NPCSelectionStore.readiness(playerID:player.id,attack:match.npcAttack!,bench:match.bench,date:fixture.date,in:context)
            match.lineupSeasons = try lineupSeasons(player: player, state: state, match: match, in: context)
            if let analysis = match.preparation?.analysis, let attack = analysis.attack,
               var opponent = match.lineupSeasons?.first(where: { $0.teamID == analysis.teamID }) {
                opponent.pitchHistory = try opponentPitchHistory(playerID: player.id, year: fixture.date.year,
                    competition: attack.competition, teamID: analysis.teamID,
                    through: fixture.date.adding(days: -1), in: context)
                match.preparation?.season = opponent
            }
        }
        match.enablePitchEvents()
        match.enableRunning()
        match.enableFieldReview()
        match.enableSpecialPlays()
        match.enableAppeals()
        match.enableOfficialReviews()
        match.enableExtraInnings()
        match.enableMercyRule(competition: plan.membership?.level ?? "highschool")
        match.enableWeather(fixture: fixture)
        match.eligibility = MatchEligibilityJournal.make(match: match, fixtureID: fixture.id, date: fixture.date.description)
        if match.appearance { match.settle() }
        try match.observeNPCWorkload(on:fixture.date.description)
        if var ledger = match.eligibility {
            ledger.observe(match, on: fixture.date.description); match.eligibility = ledger
        }
        try match.inningScores?.validate(match: match)
        try match.pitchLog?.validate(match:match)
        try match.playerRecords?.validate(match:match)
        try match.validateDetailedField()
        let saved = try CareerMatchRecord(player: player, fixture: fixture, match: match)
        saved.rulesVersion = "native-match-v2"
        context.insert(saved); state.revision += 1
        do {
            if selection != nil { _ = try ClubSelectionStore.capture(player:player,calendar:state,in:context) }
            try save(context)
        } catch { context.rollback(); throw error }
        return saved
    }
    static func advance(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                        revision: Int, input: MatchInput, pitchCode: String? = nil, control: ManualMatchInput? = nil, in context: ModelContext,
                        save: CalendarProgression.Save = { try $0.save() }) throws {
        _ = try applyAdvance(player: player, state: state, record: record, revision: revision, in: context, save: save) {
            try $0.advance(input, pitchCode: pitchCode, control: control)
        }
    }

    /// 교체 요청과 기회 예약도 투구와 같은 원자 저장 경로를 거친다.
    static func requestBench(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                             revision: Int, request: MatchBenchRequest, in context: ModelContext,
                             save: CalendarProgression.Save = { try $0.save() }) throws -> MatchBenchResponse {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context,
              record.playerID == player.id, state.playerID == player.id else { throw MatchError.stale }
        if let stored=try record.snapshot().savedBenchResponse(for:request) {return stored}
        return try applyAdvance(player:player,state:state,record:record,revision:revision,in:context,save:save) {
            try $0.requestBench(request)
        }.result
    }
    static func benchOpportunity(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                                  revision: Int, reserve: Bool, in context: ModelContext,
                                  save: CalendarProgression.Save = { try $0.save() }) throws {
        guard player.modelContext === context,state.modelContext === context,record.modelContext === context,
              state.playerID == player.id else {throw MatchError.stale}
        _ = try applyAdvance(player:player,state:state,record:record,revision:revision,in:context,save:save) { match in
            guard match.bench != nil else {throw MatchError.invalidInput}
            if reserve { try match.reserveBenchOpportunity() }
            else if match.benchWindow { try match.releaseBenchWindow() }
            else { match.bench?.waitRequested = false }
        }
    }

    /// 주루 의도와 다음 공도 기존 경기의 revision·원자 저장/rollback을 공유한다.
    static func running(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                        revision: Int, reserve: Bool? = nil, pickoff: Bool = false, in context: ModelContext,
                        save: CalendarProgression.Save = { try $0.save() }) throws -> CareerCommittedManualInput {
        try applyAdvance(player: player, state: state, record: record, revision: revision, in: context, save: save) { match in
            if let reserve { try match.reserveRunning(reserve) }
            else if pickoff {
                guard match.resolveRunningPickoff() else { throw MatchError.invalidInput }
                match.settle(); match.finalizeAbilityExperience()
            } else { try match.advanceRunning() }
        }.committed
    }

    static func advanceToNextAppearance(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                                        revision: Int, in context: ModelContext,
                                        save: CalendarProgression.Save = { try $0.save() }) throws -> CareerMatch.AutomaticSegmentStop {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context else {
            throw MatchError.stale
        }
        return try applyAdvance(player: player, state: state, record: record, revision: revision, in: context, save: save) { match in
            let stop = try match.advanceToNextAppearance()
            try match.pitchLog?.validate(match: match)
            return stop
        }.result
    }

    /// 중단되었던 CPU 구간만 명시적으로 이어간다. 내 타석/등판 입력을 대신 소비하지 않는다.
    static func continueWeatherCPU(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                                   revision: Int, in context: ModelContext,
                                   save: CalendarProgression.Save = { try $0.save() }) throws {
        _ = try applyAdvance(player: player, state: state, record: record, revision: revision, in: context, save: save) {
            try $0.continueWeatherCPU()
        }
    }

    /// 투구 준비 중에는 현재 원장을 읽기만 한다. 입력 확정 시 같은 원문인지 다시 확인한다.
    static func prevalidateManual(record: CareerMatchRecord) -> CareerManualValidationJob? {
        guard !record.completed else { return nil }
        let source = CareerMatchReadSnapshot(record)
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let previous = try source.validated()
            try Task.checkCancellation()
            return previous
        }
        #if DEBUG
        if MatchRenderMetrics.enabled {
            Task { @MainActor in
                if (try? await task.value) != nil, !task.isCancelled {
                    MatchRenderMetrics.mark("career.prepare.prevalidationReady")
                }
            }
        }
        #endif
        return CareerManualValidationJob(source: source, task: task)
    }

    static func prepareManual(player:CareerPlayer,state:CareerCalendarState,record:CareerMatchRecord,revision:Int,
                              input:MatchInput,pitchCode:String?,control:ManualMatchInput,
                              prevalidation: CareerManualValidationJob? = nil) async throws -> CareerPreparedManualInput {
        if Task.isCancelled { prevalidation?.cancel(); throw CancellationError() }
        guard input != .automatic,record.revision == revision,!record.completed else {
            prevalidation?.cancel()
            throw MatchError.stale
        }
        let source=CareerMatchReadSnapshot(record),calendarRevision=state.revision,date=player.gameDate,fatigue=player.fatigue
        let reusable = prevalidation.flatMap { $0.source == source ? $0 : nil }
        if reusable == nil { prevalidation?.cancel() }
        #if DEBUG
        MatchRenderMetrics.mark("career.prepare.begin")
        #endif
        let job=Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            let validated: CareerMatch?
            if let reusable, !reusable.task.isCancelled {
                do { validated = try await reusable.task.value }
                catch is CancellationError {
                    try Task.checkCancellation()
                    validated = nil
                }
            } else {
                validated = nil
            }
            let previous = try validated ?? source.validated()
            try Task.checkCancellation()
            var updated=previous
            try updated.advance(input,pitchCode:pitchCode,control:control)
            try updated.observeNPCWorkload(on:date)
            try validateAdvanced(updated)
            let payload=try JSONEncoder().encode(updated)
            try Task.checkCancellation()
            let prepared = CareerPreparedManualInput(source:source,calendarRevision:calendarRevision,playerDate:date,
                playerFatigue:fatigue,previous:previous,updated:updated,payload:payload)
            return (prepared, validated != nil)
        }
        let (prepared, usedPrevalidation) = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: {
            job.cancel()
            reusable?.cancel()
        })
        try Task.checkCancellation()
        #if DEBUG
        if usedPrevalidation { MatchRenderMetrics.mark("career.prepare.prevalidationUsed") }
        MatchRenderMetrics.mark("career.prepare.ready")
        #else
        _ = usedPrevalidation
        #endif
        return prepared
    }

    static func commitManual(_ prepared:CareerPreparedManualInput,player:CareerPlayer,state:CareerCalendarState,
                             record:CareerMatchRecord,in context:ModelContext,
                             save:CalendarProgression.Save = {try $0.save()}) throws -> CareerCommittedManualInput {
        try Task.checkCancellation()
        return try applyAdvance(player: player, state: state, record: record, revision: prepared.source.revision,
                                prepared: prepared, in: context, save: save) { _ in }.committed
    }

    nonisolated private static func validateAdvanced(_ match:CareerMatch) throws {
        try match.validatePitching()
        try match.validatePitchEvents()
            try match.validateRunning()
        try match.validateRunnerManagement()
        try match.inningScores?.validate(match:match)
        try match.playerRecords?.validate(match:match)
        try match.validateDetailedField()
        try match.positionExperience?.validate(match:match)
        try match.abilityExperience?.validate(match:match)
    }

    private static func applyAdvance<Result>(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                                             revision: Int, prepared: CareerPreparedManualInput? = nil, in context: ModelContext,
                                             save: CalendarProgression.Save, simulate: (inout CareerMatch) throws -> Result)
        throws -> (committed: CareerCommittedManualInput, result: Result) {
        try ContractRegistrationStore.withEvidenceReadScope {
            try applyAdvanceInScope(player:player,state:state,record:record,revision:revision,prepared:prepared,
                                    in:context,save:save,simulate:simulate)
        }
    }

    private static func applyAdvanceInScope<Result>(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                                             revision: Int, prepared: CareerPreparedManualInput?, in context: ModelContext,
                                             save: CalendarProgression.Save, simulate: (inout CareerMatch) throws -> Result)
        throws -> (committed: CareerCommittedManualInput, result: Result) {
        #if DEBUG
        MatchRenderMetrics.mark("career.store.begin")
        #endif
        if prepared != nil {
            guard player.modelContext === context,state.modelContext === context,record.modelContext === context else {throw MatchError.stale}
        }
        try CareerLifecycleStore.requireActive(player)
        let fixture = try today(player: player, state: state)
        guard record.playerID == player.id, record.key == CareerMatchRecord.key(player.id, fixture.id),
              record.revision == revision else { throw MatchError.stale }
        guard !record.completed else { throw MatchError.finished }
        if let prepared {
            guard prepared.source == CareerMatchReadSnapshot(record),prepared.calendarRevision == state.revision,
                  prepared.playerDate == player.gameDate,prepared.playerFatigue == player.fatigue else {throw MatchError.stale}
        }
        let previous=try prepared?.previous ?? record.snapshot()
        guard state.hasAction(on: player.gameDate) || (previous.continuation != nil && !previous.requiresResumePreparation) else {
            throw previous.continuation == nil ? MatchError.stale : MatchError.preparation
        }
        guard previous.clubSelection?.fixtureNumber.map({ $0 == fixture.number }) ?? true else { throw MatchError.invalidRecord }
        guard previous.continuationInputAllowed, previous.continuation.map({ $0.activeDate == player.gameDate }) ?? true else { throw MatchError.stale }
        var match=prepared?.updated ?? previous
        #if DEBUG
        MatchRenderMetrics.mark("career.store.snapshotReady")
        #endif
        let result = try simulate(&match)
        try match.observeNPCWorkload(on:player.gameDate)
        let carryingWeather = match.weather?.needsCarry == true
        let weatherCost = carryingWeather ? try match.holdWeather(fixture:fixture,date:player.gameDate,fatigue:record.fatigueBefore) : 0
        #if DEBUG
        MatchRenderMetrics.mark("career.store.simulated")
        #endif
        if match.completed { try prepareCompletionSettlement(&match, player: player, record: record, in: context) }
        // Validate all reward recipients before mutating any persistent object.
        var positionReward: (PlayerPositions, PositionLoadout)?
        if match.completed, let experience = match.positionExperience {
            guard let profile = try PlayerPositionStore.profile(playerID: player.id, in: context),
                  match.completionSettlement != nil || profile.revision == experience.profileRevision else { throw MatchError.stale }
            var loadout = try profile.snapshot()
            if let receipt = match.completionSettlement {
                guard try loadout.skill(experience.position) == receipt.positionBefore else { throw MatchError.stale }
                loadout.skills[experience.position.rawValue] = receipt.positionAfter
            } else {
                guard try loadout.skill(experience.position) == experience.before else { throw MatchError.stale }
                loadout.skills[experience.position.rawValue] = experience.after
            }
            try loadout.validate()
            if match.completionSettlement != nil || experience.after != experience.before { positionReward = (profile, loadout) }
        }
        if prepared == nil || carryingWeather {try validateAdvanced(match)}
        var abilityReward: (PlayerAbilities, MatchAbilityGrowth)?
        if match.completed, let experience = match.abilityExperience, let result = experience.result {
            guard (match.completionSettlement != nil || player.fatigue == experience.fatigue),
                  try annualAbilityXP(playerID: player.id, year: experience.year, in: context) == experience.annualBefore,
                  let profile = try PlayerAbilityStore.profile(playerID: player.id, in: context) else { throw MatchError.stale }
            let applied = match.completionSettlement?.growth ?? result
            for award in applied.awards {
                guard try CareerTrainingStore.value(player: player, code: nil, kind: award.kind, in: context) == award.before else { throw MatchError.stale }
            }
            abilityReward = (profile, applied)
        }
        if match.completed {match.projectFeedback = try completionFeedback(match,player:player,state:state,record:record,fixture:fixture,in:context)}
        #if DEBUG
        MatchRenderMetrics.mark("career.store.validated")
        #endif
        let payload:Data
        if let prepared,!match.completed,!carryingWeather {payload=prepared.payload} else {payload=try JSONEncoder().encode(match)}
        let positionPayload = try positionReward.map { try JSONEncoder().encode($0.1) }
        #if DEBUG
        MatchRenderMetrics.mark("career.store.encoded")
        #endif
        record.payload = payload
        if match.controlVersion == 2 { record.rulesVersion = match.continuation == nil ? "native-match-v2" : "native-continuation-v1" }
        record.revision += 1
        if carryingWeather {
            player.fatigue = min(100,player.fatigue + weatherCost); record.fatigueAfter = player.fatigue
            _ = try recheckResumeEligibility(player:player,state:state,record:record,revision:record.revision,in:context,save:{_ in})
            match = try record.snapshot()
        }
        if match.completed {
            record.completed = true
            player.fatigue = min(100, max(0, player.fatigue + match.appliedFatigueCost - (previous.continuation?.postedCost ?? 0)))
            record.fatigueAfter = player.fatigue
            if let (profile, _) = positionReward, let positionPayload {
                profile.payload = positionPayload
                profile.revision += 1
            }
            if let (profile, growth) = abilityReward {
                for award in growth.awards {
                    switch award.kind {
                    case .contact: player.contact = award.after
                    case .power: player.power = award.after
                    case .discipline: player.discipline = award.after
                    default: try profile.grow(award.kind, to: award.after)
                    }
                }
            }
        }
        if match.completed, match.continuation != nil {
            let closing = try GameDate(String(format: "%04d-04-01", try GameDate(record.gameDate).year)).adding(days: 174)
            CareerSeasonAwardStore.freezeIfDue(player: player, state: state, closingDate: closing,
                allowDeferredCompletion: true, in: context)
        }
        state.revision += 1
        // Result, ability growth, position XP, fatigue and completion share one explicit save.
        #if DEBUG
        MatchRenderMetrics.mark("career.store.saveBegin")
        #endif
        let saved=CareerMatchReadSnapshot(record)
        #if DEBUG
        MatchRenderMetrics.mark("career.store.swiftDataSaveBegin")
        #endif
        do { try save(context) } catch { context.rollback(); throw error }
        #if DEBUG
        MatchRenderMetrics.mark("career.store.saved")
        #endif
        return (CareerCommittedManualInput(previous:previous,updated:match,saved:saved), result)
    }

    private static func completionFeedback(_ match:CareerMatch,player:CareerPlayer,state:CareerCalendarState,record:CareerMatchRecord,fixture:SeasonFixture,in context:ModelContext) throws -> MatchProjectFeedback {
        let empty=MatchProjectFeedback(version:1,activityKey:record.key,date:record.gameDate,project:nil,clubName:nil,before:nil,after:nil)
        guard context.container.schema.entities.contains(where:{$0.name == "ContractRegistration"}) else {return empty}
        let owner=try ContractRegistrationStore.journal(player:player,calendar:state,in:context)
        guard let project=owner.activeProject(on:record.gameDate) else {return empty}
        guard let report=owner.overseasReports?.first(where:{$0.id == project.target.reportID}),let club=CareerTargetClub.catalog(report).first(where:{$0.id == project.target.clubID}) else {throw MatchError.invalidRecord}
        let id=player.id
        let rows=try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == id})).filter {$0.key != record.key}
        let trainings=try context.fetch(FetchDescriptor<CareerTrainingRecord>(predicate:#Predicate {$0.playerID == id}))
        let before=try CareerProjectStore.progress(project,on:record.gameDate,matches:rows,trainings:trainings)
        let virtual=try CareerMatchRecord(player:player,fixture:fixture,match:match);virtual.completed=true;virtual.rulesVersion=record.rulesVersion
        let after=try CareerProjectStore.progress(project,on:record.gameDate,matches:rows+[virtual],trainings:trainings)
        let receipt=MatchProjectFeedback(version:1,activityKey:record.key,date:record.gameDate,project:project,clubName:club.name,before:before,after:after)
        try receipt.validate(match:match,key:record.key,date:record.gameDate)
        return receipt
    }

    static func annualAbilityXP(playerID: UUID, year: Int, in context: ModelContext) throws -> Double {
        let records = try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate: #Predicate { $0.playerID == playerID }))
        return try annualAbilityXP(playerID: playerID, year: year, records: records)
    }
    static func annualAbilityXP(playerID: UUID, year: Int, records: [CareerMatchRecord]) throws -> Double {
        let selected = try records.filter {
            guard $0.playerID == playerID, $0.completed else { return false }
            return try GameDate($0.gameDate).year == year
        }
        guard Set(selected.map(\.key)).count == selected.count else { throw MatchError.invalidRecord }
        var total = 0.0
        let snapshots = try selected.map { ($0, try $0.snapshot()) }
        let ordered = snapshots.sorted { a, b in
            switch (a.1.completionSettlement, b.1.completionSettlement) {
            case let (left?, right?): return left.order < right.order
            case (nil, nil): return (a.0.gameDate, a.0.key) < (b.0.gameDate, b.0.key)
            case (nil, _?): return true
            default: return false
            }
        }
        let orders = snapshots.compactMap { $0.1.completionSettlement?.order }
        guard Set(orders).count == orders.count else { throw MatchError.invalidRecord }
        for (record, _) in ordered {
            let match = try record.snapshot()
            if let experience = match.abilityExperience, let result = experience.result {
                guard record.appearance, record.key == CareerMatchRecord.key(playerID, record.fixtureID),
                      experience.annualBefore == total else { throw MatchError.invalidRecord }
                total = TrainingRules.round(total + result.rawXP)
            }
        }
        guard total <= MatchAbilityExperience.annualCap else { throw MatchError.invalidRecord }
        return total
    }
}

// Separate assessment journal: never mixed with official league or player match rewards.
enum CareerSchemaV13:VersionedSchema {
    static let versionIdentifier=Schema.Version(13,0,0)
    static var models:[any PersistentModel.Type] {CareerSchemaV12.models+[CertificationRecord.self]}
    @Model final class CertificationRecord {
        @Attribute(.unique) var key:String
        var playerID:UUID
        var payload:Data
        var revision:Int
        var completed:Bool
        init(_ value:CareerCertification) throws {key=value.key;playerID=value.playerID;payload=try JSONEncoder().encode(value);revision=0;completed=false}
        func snapshot() throws -> CareerCertification {
            let value=try JSONDecoder().decode(CareerCertification.self,from:payload)
            guard key == value.key,playerID == value.playerID,completed == value.completed,revision == value.games.count else {throw MatchError.invalidRecord}
            try value.validate();return value
        }
    }
}
typealias CareerCertificationRecord=CareerSchemaV13.CertificationRecord
@MainActor enum CertificationStore {
    static func records(playerID:UUID,in context:ModelContext) throws -> [CareerCertificationRecord] {
        guard context.container.schema.entities.contains(where:{$0.name == "CertificationRecord"}) else {return []}
        let rows=try context.fetch(FetchDescriptor<CareerCertificationRecord>(predicate:#Predicate {$0.playerID == playerID}))
        guard Set(rows.map(\.key)).count == rows.count else {throw MatchError.invalidRecord}
        for row in rows {_ = try row.snapshot()};return rows
    }
    static func hasPending(player:CareerPlayer,in context:ModelContext) throws -> Bool {
        try records(playerID:player.id,in:context).contains {!$0.completed}
    }
    static func resumable(player:CareerPlayer,calendar:CareerCalendarState,in context:ModelContext) throws -> CareerCertificationRecord? {
        let owner=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
        guard let release=owner.activeRetryRelease(on: player.gameDate) else {return nil}
        let window=try target(on:GameDate(player.gameDate))
        let candidates=try records(playerID:player.id,in:context).filter {try $0.snapshot().releaseOfferID == release.membershipOfferID}
        return try candidates.first(where:{!$0.completed}) ?? candidates.first(where:{try $0.snapshot().window == window})
    }
    static func target(on date:GameDate) throws -> ContractEvaluationWindow {
        guard let window=(date.year...min(date.year+1,9998)).flatMap({year in [4,7].map {ContractEvaluationWindow(year:year,month:$0)}}).first(where:{$0.start>date}) else {throw ContractEvaluationError.invalid}
        return window
    }
    static func start(player:CareerPlayer,calendar:CareerCalendarState,in context:ModelContext,save:CalendarProgression.Save = {try $0.save()}) throws -> CareerCertificationRecord {
        guard context.container.schema.entities.contains(where:{$0.name == "CertificationRecord"}),!context.hasChanges,calendar.playerID == player.id else {throw ContractRegistrationError.busy}
        let journal=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context),date=try GameDate(player.gameDate)
        guard try journal.current(on:date) == nil,let release=journal.activeRetryRelease(on: player.gameDate) else {throw ContractRegistrationError.registered}
        let window=try target(on:date),key=player.id.uuidString+":"+release.membershipOfferID+":"+window.id
        if let row=try records(playerID:player.id,in:context).first(where:{$0.key == key}) {return row}
        try CareerTrainingStore.requireNoPending(player:player,in:context)
        guard !calendar.hasAction(on:player.gameDate) else {throw CalendarError.actionUsed}
        let id=player.id
        for row in try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == id})) {guard try row.snapshot().completed else {throw ContractRegistrationError.busy}}
        var values=PlayerInitialValues(contact:player.contact,power:player.power,discipline:player.discipline,speed:player.speed,defense:player.defense,arm:player.arm)
        guard let profile=try PlayerAbilityStore.profile(playerID:player.id,in:context) else {throw ScoutingReportError.abilities}
        values.mental=try profile.value(for:.mental)
        if player.role == .pitcher {
            values.velocity=try profile.value(for:.velocity);values.control=try profile.value(for:.control)
            values.stuff=try profile.value(for:.stuff);values.stamina=try profile.value(for:.stamina)
            values.pitches=Dictionary(uniqueKeysWithValues:player.pitches.map {($0.code,$0.mastery)})
        }
        let value=CareerCertification(playerID:player.id,releaseOfferID:release.membershipOfferID,window:window,date:player.gameDate,role:player.role,position:player.role == .pitcher ? "P":player.positionRaw,
            values:values,seed:DomesticSelection.hash(key),calendarRevision:calendar.revision+1)
        try value.validate()
        do {let row=try CareerCertificationRecord(value);context.insert(row);calendar.revision += 1;try save(context);return row}
        catch {context.rollback();throw error}
    }
    static func advance(player:CareerPlayer,calendar:CareerCalendarState,row:CareerCertificationRecord,revision:Int,in context:ModelContext,save:CalendarProgression.Save = {try $0.save()}) throws {
        guard !context.hasChanges,row.playerID == player.id,row.revision == revision else {throw MatchError.stale}
        var value=try row.snapshot()
        guard !value.completed else {throw MatchError.finished}
        let journal=try ContractRegistrationStore.journal(player:player,calendar:calendar,in:context)
        guard value.date == player.gameDate,value.calendarRevision == calendar.revision,
              journal.activeRetryRelease(on: player.gameDate)?.membershipOfferID == value.releaseOfferID,try journal.current(on:GameDate(player.gameDate)) == nil,
              !calendar.hasAction(on:player.gameDate) else {throw MatchError.stale}
        try value.advance();value.calendarRevision += 1;try value.validate()
        do {
            row.payload=try JSONEncoder().encode(value);row.revision += 1;row.completed=value.completed
            if value.completed {calendar.actionDate=player.gameDate;player.fatigue=min(100,player.fatigue+8)}
            calendar.revision += 1;try save(context)
        } catch {context.rollback();throw error}
    }
    static func assessment(player:CareerPlayer,releaseID:String,window:ContractEvaluationWindow,in context:ModelContext) throws -> CertifiedAssessment? {
        try records(playerID:player.id,in:context).first(where:{$0.key == player.id.uuidString+":"+releaseID+":"+window.id && $0.completed})?.snapshot().assessment
    }
}


@MainActor extension CareerMatchStore {
    static func startPrepared(player:CareerPlayer,state:CareerCalendarState,choice:MatchPlanChoice,date:String,revision:Int,in context:ModelContext,save:CalendarProgression.Save = {try $0.save()}) throws -> CareerMatchRecord {
        let fixture=try today(player:player,state:state)
        if let saved=try record(player:player,fixture:fixture,in:context) {
            guard try saved.snapshot().preparation?.choice == choice else {throw MatchError.stale}
            return saved
        }
        guard !context.hasChanges,player.gameDate == date,state.revision == revision else {throw MatchError.stale}
        return try start(player:player,state:state,planChoice:choice,in:context,save:save)
    }
    static func opposition(player:CareerPlayer,state:CareerCalendarState) throws -> MatchOppositionAnalysis {
        let fixture=try today(player:player,state:state),competition=try state.competition(for:player,year:fixture.date.year)
        let roster=MatchNPCFielders.make(year:fixture.date.year,competition:competition.membership?.level ?? "highschool",homeID:fixture.homeID,awayID:fixture.awayID)
        return MatchOppositionAnalysis.make(roster:roster,isHome:fixture.homeID == competition.teamID,attack:MatchNPCAttack.makeComplete(roster:roster))
    }
}

struct SeasonFieldingSample: Equatable {
    var outs = 0
    var games = 0
    var putouts = 0
    var assists = 0
    var errors = 0
    var scoredGames = 0

    mutating func recordGame(outs: Int, counts: MatchFieldingRecord?) {
        self.outs += outs
        games += 1
        guard let counts else { return }
        putouts += counts.putouts
        assists += counts.assists
        errors += counts.errors
        scoredGames += 1
    }
}

struct SeasonPlayerRecord:Equatable {
    let teamID:String
    let id:String
    var battingGames=0,pitchingGames=0,earnedRunGames=0,unscoredPitchingGames=0
    var wins=0,losses=0,decisionGames=0,unscoredDecisionGames=0
    var batting=MatchBattingCounts()
    var pitching=MatchPitchingCounts(earnedRuns:0)
    var fielding: [String: SeasonFieldingSample] = [:]
}
struct SeasonPlayerLedger:Equatable {
    let careerID:UUID
    let year:Int
    let competition:String
    let fixtureIDs:[String]
    let uncollectedGames:Int
    let players:[SeasonPlayerRecord]
    var teamGames: [String: Int] = [:]
    var unscoredDecisionGames = 0
    var unverifiedFieldingGames = 0
    var unscoredDefensiveGames = 0
}
extension CareerMatchStore {
    // Completed match payloads are the ledger. No independent total is incremented on read or result reopening.
    static func seasonPlayerRecords(playerID:UUID,year:Int,competition:String,through:GameDate?=nil,
                                    verifiedAgainst schedule: CareerCompetitionPlan? = nil,in context:ModelContext) throws -> SeasonPlayerLedger {
        let rows=try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == playerID && $0.completed}))
        return try seasonPlayerRecords(playerID:playerID,year:year,competition:competition,through:through,records:rows,
                                       automatic:AutomaticLeagueStore.records(playerID:playerID,year:year,in:context), verifiedAgainst:schedule)
    }
    static func seasonPlayerRecords(playerID:UUID,year:Int,competition:String,through:GameDate?=nil,records:[CareerMatchRecord],
                                    automatic:[CareerLeagueGameRecord]=[], verifiedAgainst schedule: CareerCompetitionPlan? = nil) throws -> SeasonPlayerLedger {
        guard (1...9999).contains(year),["highschool","college","domestic-development","mlb-development","domestic-first-team","npb-first-team","mlb-first-team"].contains(competition) else {throw MatchError.invalidRecord}
        var scheduledFixtures: [String: SeasonFixture] = [:]
        if let schedule {
            for fixture in schedule.fixtures {
                guard scheduledFixtures.updateValue(fixture, forKey: fixture.id) == nil else { throw MatchError.invalidRecord }
            }
        }
        func validateFixture(_ id: String, date: GameDate, match: CareerMatch, official: Bool, opponentID: String? = nil) throws {
            guard let schedule else { return }
            guard let fixture = scheduledFixtures[id], fixture.date == date, fixture.includes(schedule.teamID) == official,
                  match.npcFielders.map({ $0.home.teamID == fixture.homeID && $0.away.teamID == fixture.awayID }) ?? true else {
                throw MatchError.invalidRecord
            }
            if official {
                let assigned = fixture.forTeam(schedule.teamID)
                guard opponentID == fixture.opponent(of: schedule.teamID), match.isHome == (fixture.homeID == schedule.teamID),
                      match.clubSelection?.fixtureNumber.map({ $0 == assigned.number }) ?? true else { throw MatchError.invalidRecord }
            }
        }
        var seen=[String:Data](),fixtures=[String](),missing=0,totals=[String:SeasonPlayerRecord]()
        var teamGames: [String: Int] = [:], unscoredDecisions=0, unverifiedFieldingGames=0
        var unscoredDefensiveGames = 0
        let fieldingPositions = Set(DetailedFieldRules.names)
        func add(_ ledger:MatchPlayerRecords, match: CareerMatch) {
            fixtures.append(ledger.fixtureID)
            if ledger.decisions?.settled != true {unscoredDecisions += 1}
            teamGames[ledger.home.teamID, default: 0] += 1
            teamGames[ledger.away.teamID, default: 0] += 1
            let ownTeam = match.isHome ? ledger.home : ledger.away
            let hasOwnBatter = match.appearance && match.role == PlayerRole.batter.rawValue
            let ownPositionKnown = !hasOwnBatter || match.fieldStats.map { stats in
                stats.position != "P" && fieldingPositions.contains(stats.position)
                    && ownTeam.batting.contains { $0.id == playerID.uuidString && $0.position == stats.position }
            } == true
            let exactFielding = ownPositionKnown && [ledger.home, ledger.away].allSatisfy {
                Set($0.batting.prefix(9).map(\.position)) == fieldingPositions
            }
            if !exactFielding { unverifiedFieldingGames += 1 }
            if !exactFielding || ledger.home.fielding == nil || ledger.away.fielding == nil { unscoredDefensiveGames += 1 }
            for team in [ledger.home,ledger.away] {
                // These eight positions stay on the field until the end of the game.
                // A pitcher change allocates the same recorded outs to the actual pitchers below.
                let defense = team.pitchingTotal
                let counts = Dictionary(uniqueKeysWithValues: (team.fielding ?? []).map { ($0.id, $0) })
                for line in team.batting {
                    let key=team.teamID+"/"+line.id
                    var sum=totals[key] ?? SeasonPlayerRecord(teamID:team.teamID,id:line.id)
                    if line.counts.plateAppearances > 0 {sum.battingGames += 1}
                    if exactFielding && line.position != "P" && defense.pitches > 0 {
                        sum.fielding[line.position, default: SeasonFieldingSample()].recordGame(outs: defense.outs, counts: counts[line.id])
                    }
                    sum.batting.add(line.counts);totals[key]=sum
                }
                for line in team.pitching {
                    let key=team.teamID+"/"+line.id
                    var sum=totals[key] ?? SeasonPlayerRecord(teamID:team.teamID,id:line.id)
                    if line.counts.pitches > 0 {
                        sum.pitchingGames += 1
                        if exactFielding {
                            sum.fielding["P", default: SeasonFieldingSample()].recordGame(outs: line.counts.outs, counts: counts[line.id])
                        }
                        if let decisions=ledger.decisions,decisions.settled {
                            sum.decisionGames += 1
                            if decisions.winner == line.id {sum.wins += 1}
                            if decisions.loser == line.id {sum.losses += 1}
                        } else {sum.unscoredDecisionGames += 1}
                        if line.counts.earnedRuns == nil {sum.unscoredPitchingGames += 1} else {sum.earnedRunGames += 1}
                    }
                    sum.pitching.add(line.counts);totals[key]=sum
                }
            }
        }
        for row in records where row.playerID == playerID && row.completed {
            let date=try GameDate(row.gameDate)
            guard date.year == year,through.map({date <= $0}) ?? true else {continue}
            let match=try row.snapshot()
            guard (match.competition ?? "highschool") == competition else {continue}
            guard row.key == CareerMatchRecord.key(playerID,row.fixtureID) else {throw MatchError.invalidRecord}
            try validateFixture(row.fixtureID, date: date, match: match, official: true, opponentID: row.opponentID)
            if let previous=seen[row.key] {guard previous == row.payload else {throw MatchError.invalidRecord};continue}
            seen[row.key]=row.payload
            guard let ledger=match.playerRecords else {missing += 1;continue}
            add(ledger, match: match)
        }
        for row in automatic where row.playerID == playerID {
            let date=try GameDate(row.gameDate)
            guard date.year == year,through.map({date <= $0}) ?? true else {continue}
            let match=try row.snapshot()
            guard row.competition == competition else {continue}
            try validateFixture(row.fixtureID, date: date, match: match, official: false)
            let key=CareerMatchRecord.key(playerID,row.fixtureID)
            if let previous=seen[key] {guard previous == row.payload else {throw MatchError.invalidRecord};continue}
            seen[key]=row.payload
            guard let ledger=match.playerRecords else {missing += 1;continue}
            add(ledger, match: match)
        }
        return SeasonPlayerLedger(careerID:playerID,year:year,competition:competition,fixtureIDs:fixtures.sorted(),uncollectedGames:missing,
            players:totals.values.sorted {$0.teamID == $1.teamID ? $0.id < $1.id:$0.teamID < $1.teamID}, teamGames: teamGames,
            unscoredDecisionGames: unscoredDecisions, unverifiedFieldingGames: unverifiedFieldingGames,
            unscoredDefensiveGames: unscoredDefensiveGames)
    }
}

extension CareerMatchStore {
    static func opponentSeason(player: CareerPlayer, state: CareerCalendarState, analysis: MatchOppositionAnalysis, in context: ModelContext) throws -> MatchOpponentSeason {
        let fixture = try today(player: player, state: state)
        guard let attack = analysis.attack else { throw MatchError.invalidRecord }
        let cutoff = fixture.date.adding(days: -1)
        let ledger = try seasonPlayerRecords(playerID: player.id, year: fixture.date.year, competition: attack.competition, through: cutoff, in: context)
        let plan = try state.competition(for: player, year: fixture.date.year)
        let required = Set(plan.fixtures.filter { $0.date <= cutoff }.map(\.id))
        let honors = LeagueHonorRules.leaders(ledger, requiredFixtureIDs: required, teamCount: plan.teamIDs.count)
        var snapshot = seasonSnapshot(ledger: ledger, date: fixture.date, competition: attack.competition,
            teamID: analysis.teamID, honors: honors,
            pending: LeagueHonorRules.pendingReason(ledger, requiredFixtureIDs: required, teamCount: plan.teamIDs.count))
        snapshot.pitchHistory=try opponentPitchHistory(playerID:player.id,year:fixture.date.year,competition:attack.competition,teamID:analysis.teamID,through:cutoff,in:context)
        try snapshot.validate(analysis: analysis, date: fixture.date)
        return snapshot
    }

    /// 경기 시작 때 한 번 조회한 원장을 양 팀에 나눠 같은 저장에 포함한다.
    static func lineupSeasons(player: CareerPlayer, state: CareerCalendarState, match: CareerMatch, in context: ModelContext) throws -> [MatchOpponentSeason] {
        let fixture = try today(player: player, state: state)
        guard let roster = match.npcFielders, let attack = match.npcAttack else { throw MatchError.invalidRecord }
        let cutoff = fixture.date.adding(days: -1)
        let ledger = try seasonPlayerRecords(playerID: player.id, year: fixture.date.year,
            competition: attack.competition, through: cutoff, in: context)
        let plan = try state.competition(for: player, year: fixture.date.year)
        let required = Set(plan.fixtures.filter { $0.date <= cutoff }.map(\.id))
        let honors = LeagueHonorRules.leaders(ledger, requiredFixtureIDs: required, teamCount: plan.teamIDs.count)
        let pending = LeagueHonorRules.pendingReason(ledger, requiredFixtureIDs: required, teamCount: plan.teamIDs.count)
        return [roster.home.teamID, roster.away.teamID].map {
            seasonSnapshot(ledger: ledger, date: fixture.date, competition: attack.competition, teamID: $0, honors: honors, pending: pending)
        }
    }

    private static func seasonSnapshot(ledger: SeasonPlayerLedger, date: GameDate, competition: String,
                                       teamID: String, honors: [LeagueHonor], pending: String?) -> MatchOpponentSeason {
        let rows = ledger.players.filter { $0.teamID == teamID }.map {
            MatchOpponentSeasonPlayer(id: $0.id, battingGames: $0.battingGames, pitchingGames: $0.pitchingGames,
                earnedRunGames: $0.earnedRunGames, unscoredPitchingGames: $0.unscoredPitchingGames,
                batting: $0.batting, pitching: $0.pitching,
                wins: $0.unscoredDecisionGames == 0 && $0.decisionGames > 0 ? $0.wins : nil)
        }
        var snapshot = MatchOpponentSeason(version: 1, year: date.year, competition: competition, teamID: teamID,
            through: date.adding(days: -1).description, uncollectedGames: ledger.uncollectedGames, players: rows)
        snapshot.honors = honors.filter { $0.teamID == teamID }
        snapshot.honorsPending = pending
        return snapshot
    }
}


extension CareerMatchStore {
    static func opponentPitchHistory(playerID:UUID,year:Int,competition:String,teamID:String,through:GameDate,in context:ModelContext) throws -> [OpponentPitchHistory] {
        let official=try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate {$0.playerID == playerID && $0.completed}))
        let automatic=try AutomaticLeagueStore.records(playerID:playerID,year:year,in:context)
        var seen=Set<String>(),result:[String:OpponentPitchHistory]=[:]
        func add(key:String,date:String,match:CareerMatch) throws {
            let day=try GameDate(date)
            guard day.year == year,day<=through,(match.competition ?? "highschool") == competition else {return}
            guard seen.insert(key).inserted,let ledger=match.playerRecords else {return}
            guard let team=[ledger.home,ledger.away].first(where:{$0.teamID == teamID}) else {return}
            try match.pitchLog?.validate(match:match)
            for pitcher in team.pitching where pitcher.counts.pitches>0 {
                var value=result[pitcher.id] ?? OpponentPitchHistory(pitcherID:pitcher.id)
                value.games+=1
                if let log=match.pitchLog {value.recordedGames+=1;for pitch in log.pitches where pitch.pitcherID == pitcher.id {value.add(pitch)}}
                result[pitcher.id]=value
            }
        }
        for row in official {try add(key:row.fixtureID,date:row.gameDate,match:row.snapshot())}
        for row in automatic {try add(key:row.fixtureID,date:row.gameDate,match:row.snapshot())}
        return result.values.sorted {$0.pitcherID<$1.pitcherID}
    }
}
