import Foundation

@MainActor extension ManagerWorldStore {
    func saveCoachPlacement(_ command: ManagerCoachPlacementCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career), var staff = current.coachStaff else {
            throw ManagerWorldError.missingWorld
        }
        if let saved = staff.changes.first(where: { $0.id == command.id }) {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard staff.presetCommands == nil else { throw ManagerWorldError.conflict }
        guard command.expectedRevision == current.revision, current.revision < Int.max,
              command.expectedGameDate == current.gameDate,
              command.coachID.map({ id in staff.choices(in: command.specialty).contains { $0.id == id } }) ?? true else {
            throw ManagerWorldError.conflict
        }
        guard staff.assigned(in: command.specialty)?.id != command.coachID else { return current }
        staff.changes.append(command)
        var next = current
        next.coachStaff = staff
        next.revision += 1
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func saveCoachPreset(_ command: ManagerCoachPresetCommand, for career: ManagerCareer) throws -> ManagerWorld {
        switch command.action {
        case .recruit, .attendance, .upgrade: throw ManagerWorldError.conflict
        case .save, .activate, .dismiss: break
        }
        guard let current = try load(for: career), var staff = current.coachStaff else { throw ManagerWorldError.missingWorld }
        if let saved = staff.presetCommands?.first(where: { $0.id == command.id }) {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard command.expectedRevision == current.revision, current.revision < Int.max,
              command.expectedGameDate == current.gameDate else { throw ManagerWorldError.conflict }
        let before = staff.presetState
        var after = before
        try after.apply(command.action)
        guard after != before else { return current }
        staff.presetCommands = (staff.presetCommands ?? []) + [command]
        var next = current
        next.coachStaff = staff
        next.revision += 1
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    func savedCoachUpgrade(_ request: ManagerCoachUpgradeRequest, for career: ManagerCareer)
        throws -> (world: ManagerWorld, result: ManagerCoachUpgradeResult)? {
        guard let world = try load(for: career) else { throw ManagerWorldError.missingWorld }
        return try savedCoachUpgrade(request, in: world).map { (world, $0) }
    }

    private func savedCoachUpgrade(_ request: ManagerCoachUpgradeRequest, in world: ManagerWorld) throws -> ManagerCoachUpgradeResult? {
        guard let saved = world.coachStaff?.presetCommands?.first(where: { $0.id == request.id }) else { return nil }
        guard saved.expectedRevision == request.expectedRevision, saved.expectedGameDate == request.expectedGameDate,
              case let .upgrade(result) = saved.action, result.quote.coachID == request.coachID else {
            throw ManagerWorldError.conflict
        }
        return result
    }

    func upgradeCoach(_ request: ManagerCoachUpgradeRequest, for career: ManagerCareer)
        throws -> (world: ManagerWorld, result: ManagerCoachUpgradeResult) {
        guard let current = try load(for: career), var staff = current.coachStaff else { throw ManagerCoachUpgradeError.notOwned }
        if let replay = try savedCoachUpgrade(request, in: current) { return (current, replay) }
        guard current.revision < Int.max, request.expectedRevision == current.revision,
              request.expectedGameDate == current.gameDate else { throw ManagerCoachUpgradeError.outdated }
        guard current.play?.activeMatch == nil else { throw ManagerCoachUpgradeError.matchInProgress }
        let state = staff.presetState
        let quote = try ManagerCoachUpgradeRules.quote(for: request.coachID, state: state)
        let budget = try ManagerCoachUpgradeRules.budget(in: current, revision: current.revision, spent: ManagerCoachUpgradeRules.spent(in: current))
        guard budget.available >= quote.costWon else { throw ManagerCoachUpgradeError.insufficientFunds }
        let result = ManagerCoachUpgradeRules.result(for: quote, seed: current.seed, attempt: state.upgradeAttempts)
        let saved = ManagerCoachPresetCommand(id: request.id, expectedRevision: request.expectedRevision,
                                              expectedGameDate: request.expectedGameDate, action: .upgrade(result))
        staff.presetCommands = (staff.presetCommands ?? []) + [saved]
        var next = current
        next.coachStaff = staff
        next.revision += 1
        try commit(next, for: career, expectedRevision: current.revision)
        return (next, result)
    }

    func enrollCoachRecruitment(_ command: ManagerCoachRecruitmentEnrollCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        var staff = current.coachStaff ?? .unregistered(for: current.controlledClubID)
        if case let .existingTeamV1(saved) = staff.recruitmentOrigin, saved.id == command.id {
            guard saved == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard staff.recruitmentOrigin == nil, command.expectedRevision == current.revision,
              current.revision < Int.max, command.expectedGameDate == current.gameDate else { throw ManagerWorldError.conflict }
        staff.recruitmentOrigin = .existingTeamV1(command)
        var next = current
        next.coachStaff = staff; next.revision += 1
        try commit(next, for: career, expectedRevision: current.revision)
        return next
    }

    func drawCoaches(_ command: ManagerCoachDrawCommand, for career: ManagerCareer) throws -> (world: ManagerWorld, result: ManagerCoachDrawResult) {
        guard let current = try load(for: career), var staff = current.coachStaff else { throw ManagerWorldError.missingWorld }
        if let prior = staff.presetCommands?.first(where: { $0.id == command.id }) {
            guard prior.expectedRevision == command.expectedRevision, prior.expectedGameDate == command.expectedGameDate,
                  case let .recruit(result) = prior.action, result.size == command.size else { throw ManagerWorldError.conflict }
            return (current, result)
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard command.expectedRevision == current.revision, current.revision < Int.max,
              command.expectedGameDate == current.gameDate, let tickets = staff.recruitmentTickets(in: current),
              tickets >= command.size.ticketCost else { throw ManagerWorldError.conflict }
        let result = ManagerCoachDrawResult(size: command.size, cards: ManagerCoachDrawRules.cards(
            seed: current.seed, after: staff.presetState.drawCount, size: command.size))
        let receipt = ManagerCoachPresetCommand(id: command.id, expectedRevision: command.expectedRevision,
                                                expectedGameDate: command.expectedGameDate, action: .recruit(result))
        staff.presetCommands = (staff.presetCommands ?? []) + [receipt]
        var next = current
        next.coachStaff = staff; next.revision += 1
        try commit(next, for: career, expectedRevision: current.revision)
        return (next, result)
    }

    func claimCoachAttendance(_ command: ManagerCoachAttendanceCommand, for career: ManagerCareer,
                              now: Date = Date()) throws -> (world: ManagerWorld, reward: ManagerCoachAttendanceReward) {
        guard let current = try load(for: career), var staff = current.coachStaff, staff.recruitmentOrigin != nil else {
            throw ManagerWorldError.missingWorld
        }
        if let prior = staff.presetCommands?.first(where: { $0.id == command.id }) {
            guard prior.expectedRevision == command.expectedRevision, prior.expectedGameDate == command.expectedGameDate,
                  case let .attendance(reward) = prior.action, reward.day == command.localDay else { throw ManagerWorldError.conflict }
            return (current, reward)
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        let state = staff.presetState
        guard command.expectedRevision == current.revision, current.revision < Int.max,
              command.expectedGameDate == current.gameDate, command.localDay == ManagerCoachAttendanceRules.day(for: now),
              state.attendance.last.map({ command.localDay > $0.day }) ?? true,
              let rewardTickets = ManagerCoachAttendanceRules.tickets(on: state.attendance.count + 1) else {
            throw ManagerWorldError.conflict
        }
        let reward = ManagerCoachAttendanceReward(day: command.localDay, tickets: rewardTickets)
        let receipt = ManagerCoachPresetCommand(id: command.id, expectedRevision: command.expectedRevision,
                                                expectedGameDate: command.expectedGameDate, action: .attendance(reward))
        staff.presetCommands = (staff.presetCommands ?? []) + [receipt]
        var next = current
        next.coachStaff = staff; next.revision += 1
        try commit(next, for: career, expectedRevision: current.revision)
        return (next, reward)
    }

    func saveTrainingPlan(_ command: ManagerSaveTrainingPlanCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        // A committed response can be lost; inspect the complete saved command before CAS.
        if let receipt = current.training?.receipts.first(where: { $0.id == command.id }) {
            guard receipt.command == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard current.preparation?.commandIDs.contains(command.id) != true,
              current.play?.receipts.contains(where: { $0.id == command.id }) != true else {
            throw ManagerWorldError.conflict
        }
        guard current.play?.activeMatch == nil else { throw ManagerTrainingError.activeMatch }
        guard command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision == current.revision,
              command.expectedGameDate == current.gameDate else { throw ManagerWorldError.conflict }
        try command.plan.validate(roster: current.roster(current.controlledClubID))
        try command.clubAI?.validate()
        if let existing = current.training?.clubAI, let requested = command.clubAI, existing.settings != requested {
            throw ManagerTrainingError.conflict
        }
        let adoptingAI = command.clubAI != nil && current.training?.clubAI == nil
        if let plan = current.training?.plan,
           !adoptingAI,
           plan.focus == command.plan.focus,
           plan.overrides.sorted(by: { $0.playerID.uuidString < $1.playerID.uuidString })
            == command.plan.overrides.sorted(by: { $0.playerID.uuidString < $1.playerID.uuidString }) {
            return current
        }
        let next = try ManagerTrainingRules.plannedWorld(command, in: current)
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }
}
