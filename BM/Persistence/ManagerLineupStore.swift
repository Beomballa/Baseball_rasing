import Foundation

@MainActor extension ManagerWorldStore {
    func saveDefaults(_ command: ManagerSaveLineupCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        let preparation = current.preparation ?? ManagerPreparationState()
        // A committed response may have been lost. Inspect the full saved command before CAS.
        if let saved = preparation.defaults, saved.id == command.id {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard !preparation.commandIDs.contains(command.id) else { throw ManagerWorldError.conflict }
        guard current.play?.activeMatch == nil else { throw ManagerPlayError.invalidTransition }
        guard current.play?.receipts.contains(where: { $0.id == command.id }) != true,
              current.training?.receipts.contains(where: { $0.id == command.id }) != true else { throw ManagerWorldError.conflict }
        try requireCurrent(command.expectedRevision, date: command.expectedGameDate, in: current)
        let issues = ManagerLineupRules.issues(command.lineup, in: current)
        guard issues.isEmpty else { throw ManagerLineupError.invalidLineup(issues) }
        if preparation.defaults?.lineup == command.lineup { return current }
        var next = current
        var state = preparation
        state.defaults = command
        next.preparation = state
        next.revision += 1
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func confirmFixture(_ command: ManagerConfirmLineupCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        let preparation = current.preparation ?? ManagerPreparationState()
        if let saved = preparation.confirmations.first(where: { $0.id == command.id }) {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard !preparation.commandIDs.contains(command.id) else { throw ManagerWorldError.conflict }
        guard current.play?.activeMatch == nil else { throw ManagerPlayError.invalidTransition }
        guard current.play?.receipts.contains(where: { $0.id == command.id }) != true,
              current.training?.receipts.contains(where: { $0.id == command.id }) != true else { throw ManagerWorldError.conflict }
        try requireCurrent(command.expectedRevision, date: command.expectedGameDate, in: current)
        let issues = ManagerLineupRules.issues(command.lineup, in: current)
        guard issues.isEmpty else { throw ManagerLineupError.invalidLineup(issues) }
        guard command.lineup.rotation.contains(command.starterID) else { throw ManagerLineupError.invalidStarter }
        guard let fixture = current.nextFixture, fixture.id == command.fixtureID,
              fixture.includes(current.controlledClubID), fixture.date >= current.gameDate else {
            throw ManagerLineupError.invalidFixture
        }
        if let saved = preparation.confirmations.first(where: { $0.fixtureID == command.fixtureID }),
           saved.lineup == command.lineup, saved.starterID == command.starterID { return current }
        var next = current
        var state = preparation
        state.confirmations.removeAll { $0.fixtureID == command.fixtureID }
        state.confirmations.append(command)
        next.preparation = state
        next.revision += 1
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func saveTacticsSetup(_ command: ManagerSaveTacticsSetup, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        var state = current.preparation ?? ManagerPreparationState()
        if let saved = state.tacticsSetups?.first(where: { $0.id == command.id }) {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard !state.commandIDs.contains(command.id),
              current.play?.receipts.contains(where: { $0.id == command.id }) != true,
              current.training?.receipts.contains(where: { $0.id == command.id }) != true else { throw ManagerWorldError.conflict }
        try requireCurrent(command.expectedRevision, date: command.expectedGameDate, in: current)
        guard command.plan?.hasValidFieldingPlacements ?? true else { throw ManagerWorldError.invalidFile }
        if let action = command.action {
            guard command.fixtureID == nil else { throw ManagerWorldError.invalidFile }
            switch action {
            case .savePreset(let slot):
                guard let plan = command.plan else { throw ManagerWorldError.invalidFile }
                if state.preset(slot)?.plan == plan { return current }
            case .defaultPreset(let slot):
                guard command.plan == nil, state.preset(slot)?.plan != nil else { throw ManagerWorldError.invalidFile }
                if state.defaultPreset() == slot { return current }
            case .useCustom:
                guard command.plan == nil else { throw ManagerWorldError.invalidFile }
                if state.defaultPreset() == nil { return current }
            }
        } else if let fixture = command.fixtureID {
            guard current.play?.activeMatch == nil, current.nextFixture?.id == fixture,
                  current.play?.match(fixtureID: fixture) == nil else { throw ManagerLineupError.invalidFixture }
            if state.fixtureTactics(fixture)?.plan == command.plan { return current }
        } else {
            guard let plan = command.plan else { throw ManagerWorldError.invalidFile }
            if (state.customTactics()?.plan ?? .balanced) == plan { return current }
        }
        state.tacticsSetups = (state.tacticsSetups ?? []) + [command]
        var next = current; next.preparation = state; next.revision += 1
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    private func requireCurrent(_ revision: Int, date: String, in world: ManagerWorld) throws {
        guard revision >= 0, revision < Int.max, revision == world.revision, date == world.gameDate else {
            throw ManagerWorldError.conflict
        }
    }
}
