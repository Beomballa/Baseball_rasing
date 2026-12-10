import Foundation

@MainActor extension ManagerWorldStore {
    func startMatch(_ command: ManagerStartMatchCommand, for career: ManagerCareer) throws -> ManagerWorld {
        let current = try playWorld(for: career)
        let payload = ManagerPlayCommand.start(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        var play = current.play ?? ManagerSeasonPlay(adoptedAt: current.gameDate)
        guard play.activeMatch == nil, play.match(fixtureID: command.fixtureID) == nil,
              let fixture = current.nextFixture, fixture.id == command.fixtureID, fixture.date == current.gameDate else {
            throw ManagerPlayError.invalidTransition
        }
        guard let confirmation = current.playableConfirmation(for: fixture.id), confirmation.id == command.confirmationID else { throw ManagerPlayError.missingConfirmation }
        // Adopt only with a successful explicit start; reading or finishing a legacy game never migrates its snapshots.
        var starting = current
        if starting.battingSides == nil {
            starting.battingSides = ManagerBattingSides.make(seed: current.seed, players: current.domesticStartingPlayers,
                adoptedRevision: current.revision + 1, startCommandID: command.id)
            starting.version = 4
        }
        var decisions: [ManagerClubAILineupDecision] = []
        let home = try playTeam(fixture.homeID, in: starting, play: play, confirmation: confirmation, decisions: &decisions)
        let away = try playTeam(fixture.awayID, in: starting, play: play, confirmation: confirmation, decisions: &decisions)
        let setup = current.preparation?.effectiveTactics(fixture.id)
        let game = try ManagerMatchEngine.make(fixture: fixture, home: home, away: away,
            rules: ManagerMatchRules(version: 6, maximumInnings: 9,
                                     battingFatigueVersion: current.training == nil ? nil : 1,
                                     pitchingVersion: 1, tacticsVersion: 1, battingChangeVersion: 1),
            seed: ManagerSeasonPlay.seed(world: current, fixture: fixture), managedTeamID: current.controlledClubID,
            openingTactics: setup?.plan ?? .balanced, openingSetupID: setup?.id)
        let resultRevision = current.revision + 1
        play.matches.append(ManagerPlayedMatch(game: game, startCommand: command, confirmation: confirmation,
            startedRevision: resultRevision, completedRevision: nil,
            rotationBefore: [home.teamID: home.starterID, away.teamID: away.starterID], rotationAfter: [:],
            clubAIDecisions: current.training?.clubAI == nil ? nil : decisions.sorted { $0.teamID < $1.teamID }))
        play.receipts.append(ManagerPlayReceipt(command: payload, resultRevision: resultRevision,
            resultingGameDate: current.gameDate, resultEventCount: nil, closedDates: [], closedFixtureIDs: []))
        var next = starting; next.play = play; next.revision = resultRevision
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func advanceMatch(_ command: ManagerAdvanceMatchCommand, for career: ManagerCareer) throws -> ManagerWorld {
        try advanceMatch(command, for: career, onePlateAppearance: false)
    }

    /// A watched PA is committed before its scene is displayed. The existing half-inning command stays unchanged.
    func advancePlateAppearance(_ command: ManagerAdvanceMatchCommand, for career: ManagerCareer) throws -> ManagerWorld {
        try advanceMatch(command, for: career, onePlateAppearance: true)
    }

    private func advanceMatch(_ command: ManagerAdvanceMatchCommand, for career: ManagerCareer,
                              onePlateAppearance: Bool) throws -> ManagerWorld {
        let commandStarted = ManagerSpectatorPhaseTrace.mark()
        defer { ManagerSpectatorPhaseTrace.finish("command", since: commandStarted) }
        let current = try playWorld(for: career)
        let payload = onePlateAppearance ? ManagerPlayCommand.plateAppearance(command) : .advance(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        guard var play = current.play,
              let index = play.matches.firstIndex(where: { $0.game.fixture.id == command.fixtureID }),
              !play.matches[index].game.complete, play.matches[index].game.fixture.includes(current.controlledClubID),
              play.matches[index].game.fixture.date == current.gameDate,
              command.expectedEventCount == play.matches[index].game.events.count else { throw ManagerPlayError.invalidTransition }
        var game = play.matches[index].game
        try ManagerSpectatorPhaseTrace.measure("managedGameEngine") {
            if onePlateAppearance { try ManagerMatchEngine.advancePlateAppearance(&game, capturePresentation: true) }
            else { try ManagerMatchEngine.advanceHalfInning(&game) }
        }
        let resultRevision = current.revision + 1
        play.matches[index].game = game
        if game.complete {
            let completionStarted = ManagerSpectatorPhaseTrace.mark()
            defer { ManagerSpectatorPhaseTrace.finish("dayGameCompletion", since: completionStarted) }
            let fixtures = current.fixtures.filter { $0.date == current.gameDate }
            guard fixtures.count == 5, Set(fixtures.flatMap { [$0.homeID, $0.awayID] }).count == 10,
                  fixtures.filter({ $0.includes(current.controlledClubID) }).count == 1 else { throw ManagerWorldError.invalidFile }
            play.matches[index].completedRevision = resultRevision
            play.matches[index].rotationAfter = try play.matches[index].followingStarters()
            for (team, starter) in play.matches[index].rotationAfter { play.nextStarters[team] = starter }
            for fixture in fixtures where fixture.id != game.fixture.id {
                guard play.match(fixtureID: fixture.id) == nil else { throw ManagerPlayError.invalidTransition }
                var decisions: [ManagerClubAILineupDecision] = []
                let home = try playTeam(fixture.homeID, in: current, play: play, confirmation: nil, decisions: &decisions)
                let away = try playTeam(fixture.awayID, in: current, play: play, confirmation: nil, decisions: &decisions)
                var simulated = try ManagerMatchEngine.make(fixture: fixture, home: home, away: away,
                    rules: game.rules,
                    seed: ManagerSeasonPlay.seed(world: current, fixture: fixture))
                try ManagerMatchEngine.finish(&simulated)
                var match = ManagerPlayedMatch(game: simulated, startCommand: nil, confirmation: nil,
                    startedRevision: resultRevision, completedRevision: resultRevision,
                    rotationBefore: [home.teamID: home.starterID, away.teamID: away.starterID], rotationAfter: [:],
                    clubAIDecisions: current.training?.clubAI == nil ? nil : decisions.sorted { $0.teamID < $1.teamID })
                match.rotationAfter = try match.followingStarters()
                for (team, starter) in match.rotationAfter { play.nextStarters[team] = starter }
                play.matches.append(match)
            }
        }
        var next = current; next.play = play; next.revision = resultRevision
        let approvedFuturePayrollLimit = game.complete && game.fixture.round == 15
            ? ManagerFuturePayrollLimit.fromRoundCompletion(in: next, command: payload, resultRevision: resultRevision) : nil
        next.play?.receipts.append(ManagerPlayReceipt(command: payload, resultRevision: resultRevision,
            resultingGameDate: current.gameDate, resultEventCount: game.events.count, closedDates: [], closedFixtureIDs: [],
            approvedFuturePayrollLimit: approvedFuturePayrollLimit))
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func advanceDate(_ command: ManagerAdvanceDateCommand, for career: ManagerCareer) throws -> ManagerWorld {
        let current = try playWorld(for: career)
        let payload = ManagerPlayCommand.date(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        var play = current.play ?? ManagerSeasonPlay(adoptedAt: current.gameDate)
        let plan = try play.datePlan(in: current, kind: command.kind, from: current.gameDate, revision: current.revision)
        let resultRevision = current.revision + 1
        let receipt = ManagerPlayReceipt(command: payload, resultRevision: resultRevision,
            resultingGameDate: plan.target, resultEventCount: nil, closedDates: plan.dates, closedFixtureIDs: plan.fixtures)
        play.receipts.append(receipt)
        var next = current; next.play = play; next.gameDate = plan.target; next.revision = resultRevision
        try ManagerTrainingRules.applyClosedDates(plan.dates, to: &next, resultRevision: resultRevision)
        next.finances = try ManagerClubFinanceRules.closing(receipt, from: current)
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func changePitcher(_ command: ManagerChangePitcherCommand, for career: ManagerCareer) throws -> ManagerWorld {
        let current = try playWorld(for: career)
        let payload = ManagerPlayCommand.changePitcher(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        guard var play = current.play,
              let index = play.matches.firstIndex(where: { $0.game.fixture.id == command.fixtureID }),
              !play.matches[index].game.complete,
              play.matches[index].game.fixture.includes(current.controlledClubID),
              play.matches[index].game.fixture.date == current.gameDate,
              play.matches[index].game.events.count == command.expectedEventCount else {
            throw ManagerPlayError.invalidTransition
        }
        var game = play.matches[index].game
        let own = game.home.teamID == current.controlledClubID ? game.home : game.away
        guard game.rules.pitchingVersion == 1, game.pitching?.managedTeamID == current.controlledClubID,
              game.canChangePitcher(teamID: current.controlledClubID),
              game.currentPitcherID(for: own) == command.outgoingPitcherID else {
            throw ManagerPlayError.invalidTransition
        }
        try ManagerMatchEngine.applyPitcherChange(&game, to: command.incomingPitcherID, source: .manual)
        let revision = current.revision + 1
        play.matches[index].game = game
        play.receipts.append(ManagerPlayReceipt(command: payload, resultRevision: revision,
            resultingGameDate: current.gameDate, resultEventCount: game.events.count,
            closedDates: [], closedFixtureIDs: []))
        var next = current; next.play = play; next.revision = revision
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func setTactics(_ command: ManagerSetTacticsCommand, for career: ManagerCareer) throws -> ManagerWorld {
        let current = try playWorld(for: career)
        let payload = ManagerPlayCommand.setTactics(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        guard var play = current.play,
              let index = play.matches.firstIndex(where: { $0.game.fixture.id == command.fixtureID }),
              !play.matches[index].game.complete,
              play.matches[index].game.fixture.includes(current.controlledClubID),
              play.matches[index].game.fixture.date == current.gameDate,
              play.matches[index].game.events.count == command.expectedEventCount,
              play.matches[index].game.rules.tacticsVersion == 1,
              play.matches[index].game.tactics?.managedTeamID == current.controlledClubID else {
            throw ManagerPlayError.invalidTransition
        }
        var game = play.matches[index].game
        guard game.tactics?.openingPlan != nil || (command.defense == nil && command.attack == nil),
              command.attack.map({ game.mayQueue($0) }) ?? true,
              game.acceptsTacticsScope(command.instruction, owner: current.controlledClubID) else { throw ManagerPlayError.invalidTransition }
        guard game.changesTactics(command.instruction, for: current.controlledClubID) else { return current }
        try ManagerMatchEngine.applyTacticsChange(&game, commandID: command.id,
            batting: command.batting, pitching: command.pitching, defense: command.defense, attack: command.attack,
            batterID: command.batterID, fielderOrder: command.fielderOrder, battingChangesCount: command.battingChangesCount)
        let revision = current.revision + 1
        play.matches[index].game = game
        play.receipts.append(ManagerPlayReceipt(command: payload, resultRevision: revision,
            resultingGameDate: current.gameDate, resultEventCount: game.events.count,
            closedDates: [], closedFixtureIDs: []))
        var next = current; next.play = play; next.revision = revision
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func changeBatter(_ command: ManagerChangeBatterCommand, for career: ManagerCareer) throws -> ManagerWorld {
        let current = try playWorld(for: career)
        let payload = ManagerPlayCommand.changeBatter(command)
        if try isPlayRetry(payload, in: current) { return current }
        try requirePlayCurrent(payload, in: current)
        guard var play = current.play,
              let index = play.matches.firstIndex(where: { $0.game.fixture.id == command.fixtureID }),
              !play.matches[index].game.complete,
              play.matches[index].game.fixture.includes(current.controlledClubID),
              play.matches[index].game.fixture.date == current.gameDate,
              play.matches[index].game.events.count == command.expectedEventCount else {
            throw ManagerPlayError.invalidTransition
        }
        var game = play.matches[index].game
        if let target = command.target {
            guard game.availableFieldSubstitutes(target, teamID: current.controlledClubID)
                .contains(where: { $0.id == command.incomingBatterID }) else { throw ManagerPlayError.invalidTransition }
            try ManagerMatchEngine.applyFieldSubstitution(&game, command: command, teamID: current.controlledClubID, target: target)
        } else {
            guard game.canChangeBatter(teamID: current.controlledClubID), game.nextOrder == command.expectedOrderIndex,
                  game.nextBatterID == command.outgoingBatterID else { throw ManagerPlayError.invalidTransition }
            try ManagerMatchEngine.applyBatterChange(&game, commandID: command.id, incomingID: command.incomingBatterID)
        }
        let revision = current.revision + 1
        play.matches[index].game = game
        play.receipts.append(ManagerPlayReceipt(command: payload, resultRevision: revision,
            resultingGameDate: current.gameDate, resultEventCount: game.events.count,
            closedDates: [], closedFixtureIDs: []))
        var next = current; next.play = play; next.revision = revision
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    private func playWorld(for career: ManagerCareer) throws -> ManagerWorld {
        guard let world = try load(for: career) else { throw ManagerWorldError.missingWorld }
        return world
    }

    private func isPlayRetry(_ command: ManagerPlayCommand, in world: ManagerWorld) throws -> Bool {
        if let receipt = world.play?.receipts.first(where: { $0.id == command.id }) {
            guard receipt.command == command else { throw ManagerWorldError.conflict }
            return true
        }
        guard world.preparation?.commandIDs.contains(command.id) != true,
              world.training?.receipts.contains(where: { $0.id == command.id }) != true else { throw ManagerWorldError.conflict }
        return false
    }

    private func requirePlayCurrent(_ command: ManagerPlayCommand, in world: ManagerWorld) throws {
        guard command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision == world.revision, command.expectedGameDate == world.gameDate else {
            throw ManagerWorldError.conflict
        }
    }

    private func playTeam(_ teamID: String, in world: ManagerWorld, play: ManagerSeasonPlay,
                           confirmation: ManagerConfirmLineupCommand?,
                           decisions: inout [ManagerClubAILineupDecision]) throws -> ManagerMatchTeam {
        let roster = world.roster(teamID)
        let lineup: ManagerLineup, starter: UUID
        if teamID == world.controlledClubID {
            guard let confirmation else { throw ManagerPlayError.missingConfirmation }
            lineup = confirmation.lineup; starter = confirmation.starterID
        } else if let ai = world.training?.clubAI {
            guard let rotation = ai.rotations[teamID] else { throw ManagerWorldError.invalidFile }
            let selected = try ManagerClubAIRules.select(roster: roster, teamID: teamID,
                rotation: rotation, scheduledStarterID: play.nextStarters[teamID], settings: ai.settings, flexible: world.hasRegistrationChanges(through: world.revision))
            lineup = selected.lineup; starter = selected.starterID; decisions.append(selected.decision)
        } else {
            lineup = ManagerLineupRules.suggest(roster: roster)
            guard let candidate = play.nextRotationStarter(in: lineup, teamID: teamID) else { throw ManagerWorldError.invalidFile }
            starter = candidate
        }
        let team = ManagerMatchTeam(teamID: teamID, players: roster, lineup: lineup, starterID: starter,
            battingSides: world.battingSides?.subset(for: roster, in: world),
            registrationVersion: world.hasRegistrationChanges(through: world.revision) ? 1 : nil)
        try team.validate()
        return team
    }
}
