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

/// A read-only snapshot for the entry disclosure; opening it never advances a career.
struct PlayerEntryDetail {
    let id: UUID
    let name: String
    let role: PlayerRole
    let roleDetail: String
    let number: Int
    let appearance: PlayerAppearance
    let overall: PlayerEntryOverall
    let axes: [HomeAbilityValue]
    let year: Int
    let season: Season

    enum Season {
        case recorded(PersonalSeasonTotals, PersonalSeasonCoverage?)
        case unrecorded
        case unavailable
    }

    @MainActor static func load(id: UUID, in context: ModelContext) throws -> Self {
        let players = try context.fetch(FetchDescriptor<CareerPlayer>(predicate: #Predicate { $0.id == id }))
        guard players.count == 1, let player = players.first,
              PlayerRole(rawValue: player.roleRaw) != nil else { throw TrainingError.invalidRecord }
        _ = try player.lifecycle
        let profiles = try context.fetch(FetchDescriptor<PlayerAbilities>(predicate: #Predicate { $0.playerID == id }))
        let calendars = try context.fetch(FetchDescriptor<CareerCalendarState>(predicate: #Predicate { $0.playerID == id }))
        let overall: PlayerEntryOverall = profiles.count > 1 ? .unavailable : .read(player: player, abilities: profiles.first)
        let axes: [HomeAbilityValue]
        if case .rated = overall {
            axes = HomeAbilitySummary(player: player, abilities: profiles.first).axes.map {
                HomeAbilityValue(id: $0.id, label: $0.label, current: $0.current, initial: nil)
            }
        } else { axes = [] }
        let year = try GameDate(player.gameDate).year
        let season: Season
        if calendars.isEmpty { season = .unrecorded }
        else if calendars.count != 1 { season = .unavailable }
        else {
            do {
                let summary = try CareerSeasonStore.load(player: player, state: calendars[0], year: year, in: context)
                season = .recorded(summary.totals, summary.coverage)
            } catch { season = .unavailable }
        }
        return Self(id: id, name: player.name, role: player.role, roleDetail: player.roleDetail,
                    number: player.jerseyNumber,
                    appearance: ManagementPlayerAffiliation.read(player: player, calendar: calendars.first).appearance,
                    overall: overall, axes: axes, year: year, season: season)
    }

    var seasonMetrics: [(String, String)] {
        guard case .recorded(let totals, let coverage) = season else { return [] }
        let line = totals.line
        if role == .batter {
            return [("출전", "\(totals.games)경기"), ("타율", totals.average), ("홈런", "\(line.homeRuns)"),
                    ("타점", "\(line.rbi)"), ("출루율", coverage?.value("OBP") ?? "미집계"),
                    ("OPS", coverage?.value("OPS") ?? "미집계")]
        }
        return [("등판", "\(totals.games)경기"), ("이닝", totals.innings), ("탈삼진", "\(line.pitchingStrikeouts)"),
                ("ERA", coverage?.value("ERA") ?? "미집계"), ("승", coverage?.value("W") ?? "미집계"),
                ("패", coverage?.value("L") ?? "미집계")]
    }
}
