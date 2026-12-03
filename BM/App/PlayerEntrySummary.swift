import Foundation
import SwiftData

enum PlayerEntryOverall: Equatable {
    case rated(Int), unrecorded, unavailable

    var text: String {
        switch self {
        case .rated(let value): String(value)
        case .unrecorded: "미기록"
        case .unavailable: "조회 실패"
        }
    }

    @MainActor static func read(player: CareerPlayer, abilities: PlayerAbilities?) -> Self {
        guard let abilities else { return .unrecorded }
        guard PlayerRole(rawValue: player.roleRaw) != nil, abilities.playerID == player.id else { return .unavailable }
        let pitches = player.pitches
        guard Set(pitches.map(\.code)).count == pitches.count,
              pitches.allSatisfy({ PitchType(rawValue: $0.code) != nil && valid($0.mastery) }) else { return .unavailable }
        var raw = [abilities.mental]
        if player.role == .batter {
            raw += [player.contact, player.power, player.discipline, player.speed, player.defense, player.arm]
        } else {
            guard let velocity = abilities.velocity, let control = abilities.control,
                  let stuff = abilities.stuff, let stamina = abilities.stamina else { return .unrecorded }
            raw += [velocity, control, stuff, stamina]
        }
        guard raw.allSatisfy(valid) else { return .unavailable }
        let axes = HomeAbilitySummary(player: player, abilities: abilities).axes.map(\.current)
        guard axes.count == 6, axes.allSatisfy(valid) else { return .unrecorded }
        return .rated(Int((axes.reduce(0, +) / 6).rounded(.toNearestOrAwayFromZero)))
    }

    private static func valid(_ value: Double) -> Bool { value.isFinite && (0...100).contains(value) }
}

struct PlayerEntrySummary: Identifiable {
    let id: UUID
    let player: CareerPlayer
    let affiliation: ManagementPlayerAffiliation
    let overall: PlayerEntryOverall
    @MainActor static func load(in context: ModelContext) throws -> [Self] {
        let players = try context.fetch(FetchDescriptor<CareerPlayer>(sortBy: [SortDescriptor(\.createdAt)]))
        let calendars = try context.fetch(FetchDescriptor<CareerCalendarState>())
        let profiles = try context.fetch(FetchDescriptor<PlayerAbilities>())
        return try players.map { player in
            _ = try player.lifecycle
            guard PlayerRole(rawValue: player.roleRaw) != nil else { throw TrainingError.invalidRecord }
            let matches = profiles.filter { $0.playerID == player.id }
            return Self(id: player.id, player: player,
                        affiliation: .read(player: player, calendar: calendars.first { $0.playerID == player.id }),
                        overall: matches.count > 1 ? .unavailable : .read(player: player, abilities: matches.first))
        }
    }
}
