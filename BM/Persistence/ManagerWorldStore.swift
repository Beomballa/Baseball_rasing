import Foundation
import os

// Encode one immutable candidate while the main actor validates it. No file or store
// crosses the queue boundary. Waiting keeps the revision check and commit indivisible.
private struct PendingWorldEncoding {
    private struct Output: Sendable {
        let bytes: Result<Data, Error>
        let finished: TimeInterval
    }
    private let result: OSAllocatedUnfairLock<Output?>
    private let work: DispatchWorkItem
    private let started: TimeInterval?

    @MainActor init(_ world: ManagerWorld) {
        started = ManagerSpectatorPhaseTrace.mark()
        let box = OSAllocatedUnfairLock<Output?>(initialState: nil)
        result = box
        work = DispatchWorkItem(qos: .userInitiated) { @Sendable in
            let data = Result { try JSONEncoder().encode(world) }
            let output = Output(bytes: data, finished: ProcessInfo.processInfo.systemUptime)
            box.withLock { $0 = output }
        }
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    @MainActor func finish() -> Result<Data, Error> {
        work.wait()
        guard let output = result.withLock({ $0 }) else { return .failure(ManagerWorldError.invalidFile) }
        ManagerSpectatorPhaseTrace.finish("worldEncoding", since: started, at: output.finished)
        return output.bytes
    }
}

@MainActor final class ManagerWorldStore {
    typealias Write = (Data, URL) throws -> Void
    let directory: URL
    let connectionDirectory: URL
    private let write: Write
    private let connectionWrite: Write
    private let profileURL: URL
    private let checkWorkspace: Bool
    private struct ValidatedRead {
        let career: ManagerCareer
        let data: Data
        let world: ManagerWorld
    }
    private var validatedRead: ValidatedRead?
    #if DEBUG
    private(set) var fullReadValidationCount = 0
    #endif

    private struct Connection: Codable, Equatable {
        enum Phase: String, Codable { case initializing, connected }
        let version: Int
        let managerID: UUID
        let worldID: UUID
        let seed: UInt64
        let phase: Phase
    }

    init(profileURL: URL, write: @escaping Write = { try $0.write(to: $1, options: .atomic) },
         connectionWrite: @escaping Write = { try $0.write(to: $1, options: .atomic) }, checkWorkspace: Bool = true) {
        directory = profileURL.appendingPathExtension("worlds-v1")
        connectionDirectory = profileURL.appendingPathExtension("connections-v1")
        self.write = write
        self.connectionWrite = connectionWrite
        self.profileURL = profileURL
        self.checkWorkspace = checkWorkspace
    }

    func url(for managerID: UUID) -> URL { directory.appendingPathComponent(managerID.uuidString + ".json") }
    func connectionURL(for managerID: UUID) -> URL { connectionDirectory.appendingPathComponent(managerID.uuidString + ".json") }

    func load(for career: ManagerCareer) throws -> ManagerWorld? {
        let loadStarted = ManagerSpectatorPhaseTrace.mark()
        defer { ManagerSpectatorPhaseTrace.finish("load", since: loadStarted) }
        do {
            if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
            let connection = try readConnection(for: career)
            let data: Data
            do { data = try Data(contentsOf: url(for: career.id)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                validatedRead = nil
                if connection?.phase == .connected { throw ManagerWorldError.missingWorld }
                return nil
            }
            let world: ManagerWorld
            do {
                // Reuse only this store's last validated value; disk and connection checks still run.
                if let cached = validatedRead, cached.career == career, cached.data == data {
                    world = cached.world
                } else {
                    #if DEBUG
                    fullReadValidationCount += 1
                    #endif
                    world = try JSONDecoder().decode(ManagerWorld.self, from: data)
                    try world.validate(for: career)
                }
                if let connection {
                    guard connection.worldID == world.id, connection.seed == world.seed,
                          connection.phase == .connected || (world.revision == 0 && world.preparation == nil && world.play == nil && world.training == nil) else {
                        throw ManagerWorldError.invalidFile
                    }
                } else if world.preparation != nil || world.play != nil || world.training != nil {
                    throw ManagerWorldError.invalidFile
                }
            } catch { throw ManagerWorldError.invalidFile }
            validatedRead = ValidatedRead(career: career, data: data, world: world)
            return world
        } catch {
            validatedRead = nil
            throw error
        }
    }

    /// Explicit Continue establishes connection proof; an existing world aggregate is never rewritten by open.
    func open(for career: ManagerCareer) throws -> ManagerWorld {
        if let world = try load(for: career) {
            try connect(world, for: career)
            return world
        }
        let world = try ManagerWorldGeneration.make(for: career)
        if let connection = try readConnection(for: career) {
            guard connection.phase == .initializing, connection.worldID == world.id, connection.seed == world.seed else {
                throw ManagerWorldError.invalidFile
            }
        } else {
            try saveConnection(world, for: career, phase: .initializing)
        }
        try persist(world, for: career)
        try connect(world, for: career)
        return world
    }

    func openNextSeason(_ command: ManagerSeasonOpeningCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        if current.seasonRollover?.command == command {
            return current
        }
        guard !ManagerJobRules.commandIDs(in: current).contains(command.id),
              current.jobs?.receipts.contains(where: { $0.id == command.id }) != true else { throw ManagerWorldError.conflict }
        guard let validatedRead, validatedRead.world == current else { throw ManagerWorldError.invalidFile }
        let next = try ManagerSeasonRollover.open(command, from: current, previousBytes: validatedRead.data)
        try next.validate(for: career)
        try persist(next, for: career, validated: true)
        return next
    }

    func settle2028Payroll(_ command: ManagerYearEndPayrollCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        if let recorded = current.finances?.yearEnd {
            guard recorded.command == command else { throw ManagerWorldError.conflict }
            return current
        }
        let next = try ManagerClubFinanceRules.settle2028Payroll(command, in: current)
        try commit(next, for: career, expectedRevision: command.expectedRevision)
        return next
    }

    /// Foundation for later commands; current home/menu reads never call commit.
    func commit(_ world: ManagerWorld, for career: ManagerCareer, expectedRevision: Int) throws {
        let commitStarted = ManagerSpectatorPhaseTrace.mark()
        defer { ManagerSpectatorPhaseTrace.finish("commit", since: commitStarted) }
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        let transitionStarted = ManagerSpectatorPhaseTrace.mark()
        guard expectedRevision >= 0, expectedRevision < Int.max,
              current.revision == expectedRevision, world.revision == expectedRevision + 1,
              current.id == world.id, current.seed == world.seed, current.rules == world.rules,
              current.controlledClubID == world.controlledClubID, current.appointments == world.appointments,
              current.generationVersion == world.generationVersion,
              current.players.count <= world.players.count,
              zip(current.players, world.players).allSatisfy({ $0.hasSameIdentity(as: $1) && $0.teamID == $1.teamID }),
              current.fixtures == world.fixtures, current.seasonYear == world.seasonYear,
              current.seasonRollover == world.seasonRollover, world.gameDate >= current.gameDate else { throw ManagerWorldError.conflict }
        guard ManagerBattingSideTransition.permits(from: current, to: world, singleCommand: true),
              ManagerCoachStaff.permitsTransition(from: current, to: world) else {
            throw ManagerWorldError.conflict
        }
        if world.jobs != current.jobs {
            guard let receipt = world.jobs?.receipts.last,
                  try ManagerJobRules.apply(receipt.command, to: current) == world else { throw ManagerWorldError.conflict }
        }
        if world.market != current.market {
            guard let new = world.market?.receipts.last, new.resultRevision == world.revision,
                  try ManagerTransferRules.apply(new.command, to: current) == world else { throw ManagerWorldError.conflict }
        } else {
            guard current.japanMarket == world.japanMarket, current.players.count == world.players.count else {
                throw ManagerWorldError.conflict
            }
        }
        let dateReceipt = world.play?.receipts.last.flatMap { receipt -> ManagerPlayReceipt? in
            guard receipt.resultRevision == world.revision, case .date = receipt.command else { return nil }
            return receipt
        }
        if current.finances?.yearEnd != world.finances?.yearEnd {
            guard let new = world.finances?.yearEnd,
                  try ManagerClubFinanceRules.settle2028Payroll(new.command, in: current) == world else {
                throw ManagerWorldError.conflict
            }
        } else {
            let expectedFinances = try dateReceipt.map { try ManagerClubFinanceRules.closing($0, from: current) } ?? current.finances
            guard world.finances == expectedFinances else { throw ManagerWorldError.conflict }
        }
        if let receipt = world.play?.receipts.last, receipt.resultRevision == world.revision {
            let approval = ManagerFuturePayrollLimit.fromRoundCompletion(in: world, command: receipt.command,
                                                                         resultRevision: receipt.resultRevision)
            guard receipt.approvedFuturePayrollLimit == approval else { throw ManagerWorldError.conflict }
        }
        if let setups = current.preparation?.tacticsSetups {
            guard Array((world.preparation?.tacticsSetups ?? []).prefix(setups.count)) == setups else {
                throw ManagerWorldError.conflict
            }
        }
        if let training = current.training {
            guard let updated = world.training, updated.preservesPrefix(of: training) else { throw ManagerWorldError.conflict }
            if training.coachEffectsAdoptedRevision == nil, let newRevision = updated.coachEffectsAdoptedRevision {
                guard newRevision == dateReceipt?.resultRevision else { throw ManagerWorldError.conflict }
            }
        }
        if let play = current.play {
            guard let updated = world.play, updated.version == play.version, updated.adoptedAt == play.adoptedAt,
                  Array(updated.receipts.prefix(play.receipts.count)) == play.receipts else {
                throw ManagerWorldError.conflict
            }
        }
        var validatedCompletedGames = Set<UUID>()
        for match in current.play?.matches ?? [] {
            guard let updated = world.play?.match(fixtureID: match.game.fixture.id),
                  updated.clubAIDecisions == match.clubAIDecisions,
                  updated.game.home == match.game.home, updated.game.away == match.game.away,
                  updated.game.seed == match.game.seed, updated.game.rules == match.game.rules,
                  Array(updated.game.events.prefix(match.game.events.count)) == match.game.events,
                  !match.game.complete || updated.game == match.game else {
                throw ManagerWorldError.conflict
            }
            if let pitching = match.game.pitching {
                guard updated.game.pitching?.preservesPrefix(of: pitching) == true else { throw ManagerWorldError.conflict }
            } else if updated.game.pitching != nil { throw ManagerWorldError.conflict }
            if let tactics = match.game.tactics {
                guard updated.game.tactics?.preservesPrefix(of: tactics) == true else { throw ManagerWorldError.conflict }
            } else if updated.game.tactics != nil { throw ManagerWorldError.conflict }
            if let changes = match.game.battingChanges {
                guard updated.game.battingChanges?.preservesPrefix(of: changes) == true else { throw ManagerWorldError.conflict }
            } else if updated.game.battingChanges != nil { throw ManagerWorldError.conflict }
            // load proved the prior ledger, and the guard above compared every completed game in full.
            if match.game.complete { validatedCompletedGames.insert(match.game.fixture.id) }
        }
        ManagerSpectatorPhaseTrace.finish("transition", since: transitionStarted)
        // Small saves stay serial. Larger active games overlap CPU work, never writes.
        let largeGame = (validatedRead?.data.count ?? 0) >= 8 * 1024 * 1024 && current.play?.activeMatch != nil
        let pending = largeGame ? PendingWorldEncoding(world) : nil
        let validation = Result {
            try ManagerSpectatorPhaseTrace.measure("worldValidation") {
                try world.validate(for: career, reusing: ManagerValidatedCompletedGames(validatedCompletedGames))
            }
        }
        // Join exactly once, including rejected worlds. A writer failure never re-enters the wait.
        let encoded = pending?.finish()
        try validation.get()
        try connect(current, for: career)
        try persist(world, for: career, validated: true, encoded: encoded)
    }

    private func readConnection(for career: ManagerCareer) throws -> Connection? {
        let data: Data
        do { data = try Data(contentsOf: connectionURL(for: career.id)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        do {
            let connection = try JSONDecoder().decode(Connection.self, from: data)
            guard connection.version == 1, connection.managerID == career.id else { throw ManagerWorldError.invalidFile }
            return connection
        } catch { throw ManagerWorldError.invalidFile }
    }

    private func connect(_ world: ManagerWorld, for career: ManagerCareer) throws {
        if let connection = try readConnection(for: career), connection.phase == .connected { return }
        try saveConnection(world, for: career, phase: .connected)
    }

    private func saveConnection(_ world: ManagerWorld, for career: ManagerCareer, phase: Connection.Phase) throws {
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
        let connection = Connection(version: 1, managerID: career.id, worldID: world.id, seed: world.seed, phase: phase)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(connection)
        try FileManager.default.createDirectory(at: connectionDirectory, withIntermediateDirectories: true)
        try connectionWrite(data, connectionURL(for: career.id))
    }

    private func persist(_ world: ManagerWorld, for career: ManagerCareer, validated: Bool = false,
                         encoded: Result<Data, Error>? = nil) throws {
        do {
            if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
            // Only commit can pass true, after validating this unchanged value before connection writes.
            if !validated { try world.validate(for: career) }
            let encoder = JSONEncoder()
            // A successful commit needs the same Codable fields, not ordered JSON object keys.
            // Initialization, connections and backup encoding keep their existing behavior.
            if !validated { encoder.outputFormatting = [.sortedKeys] }
            let data = try encoded?.get() ?? ManagerSpectatorPhaseTrace.measure("worldEncoding") {
                try encoder.encode(world)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try ManagerSpectatorPhaseTrace.measure("atomicWorldWrite") { try write(data, url(for: career.id)) }
            // The next load still reads disk and connection proof before reusing these exact validated bytes.
            validatedRead = ValidatedRead(career: career, data: data, world: world)
        } catch {
            // A writer can commit and then throw; let the next load establish what actually reached disk.
            validatedRead = nil
            throw error
        }
    }
}

/// Proof for one synchronous commit only. Decoded and imported worlds never supply one.
struct ManagerValidatedCompletedGames {
    private let fixtureIDs: Set<UUID>

    fileprivate init(_ fixtureIDs: Set<UUID>) { self.fixtureIDs = fixtureIDs }

    func contains(_ game: ManagerMatchGame) -> Bool { game.complete && fixtureIDs.contains(game.fixture.id) }
}

/// A backup can contain several later commands; ordinary commits can adopt only in their one new start command.
@MainActor enum ManagerBattingSideTransition {
    static func permits(from old: ManagerWorld, to next: ManagerWorld, singleCommand: Bool) -> Bool {
        if let sides = old.battingSides { return next.version == 4 && next.battingSides == sides }
        guard old.version < 4 else { return false }
        guard let sides = next.battingSides else { return next.version < 4 }
        guard next.version == 4, sides.adoptedRevision > old.revision,
              let play = next.play else { return false }
        let priorReceipts = old.play?.receipts ?? []
        guard Array(play.receipts.prefix(priorReceipts.count)) == priorReceipts else { return false }
        let added = Array(play.receipts.dropFirst(priorReceipts.count))
        guard let adoption = added.first(where: { $0.id == sides.startCommandID }),
              adoption.resultRevision == sides.adoptedRevision,
              case .start(let start) = adoption.command,
              let match = play.match(fixtureID: start.fixtureID),
              match.startCommand == start, match.startedRevision == sides.adoptedRevision else { return false }
        if singleCommand {
            return old.play?.activeMatch == nil && added.count == 1 && adoption.resultRevision == next.revision
        }
        return true
    }
}


/// Opt-in monotonic wall time for a single command in the isolated QA app.
@MainActor enum ManagerSpectatorPhaseTrace {
    #if DEBUG
    private static var spans: [String: [Double]]?
    static func begin() {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
              args.contains("-app-entry-verification") else { return }
        spans = [:]
    }
    static func end() -> [String: [Double]] {
        defer { spans = nil }
        return spans ?? [:]
    }
    #endif

    static func mark() -> TimeInterval? {
        #if DEBUG
        if spans != nil { return ProcessInfo.processInfo.systemUptime }
        #endif
        return nil
    }

    static func finish(_ phase: String, since start: TimeInterval?, at end: TimeInterval? = nil) {
        #if DEBUG
        if let start { spans?[phase, default: []].append((end ?? ProcessInfo.processInfo.systemUptime) - start) }
        #endif
    }

    static func measure<T>(_ phase: String, _ action: () throws -> T) rethrows -> T {
        let start = mark()
        defer { finish(phase, since: start) }
        return try action()
    }
}
