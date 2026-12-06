import Foundation

@MainActor extension ManagerWorldStore {
    func saveTrainingPlan(_ command: ManagerSaveTrainingPlanCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        // A committed response can be lost; inspect the complete saved command before CAS.
        if let receipt = current.training?.receipts.first(where: { $0.id == command.id }) {
            guard receipt.command == command else { throw ManagerWorldError.conflict }
            return current
        }
        guard current.preparation?.defaults?.id != command.id,
              current.preparation?.confirmations.contains(where: { $0.id == command.id }) != true,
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
