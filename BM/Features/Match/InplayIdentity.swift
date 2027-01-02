import SwiftUI

/// Keep the two role assignments stable across team changes, replays and relaunches.
enum InplayForm: String, CaseIterable, Sendable {
    case basic = "a", compact = "b", loaded = "c"

    static func pitching(_ id: String?) -> Self { select(id, prefix: "pitch-form-v1/") }
    static func batting(_ id: String?) -> Self { select(id, prefix: "bat-form-v1/") }

    // Separate salts let players who share a windup finish differently.
    static func pitchingFinish(_ id: String?) -> Self? {
        guard let id, !id.isEmpty else { return nil }
        return select(id, prefix: "pitch-finish-v1/")
    }

    static func battingFinish(_ id: String?) -> Self? {
        guard let id, !id.isEmpty else { return nil }
        return select(id, prefix: "bat-finish-v1/")
    }

    private static func select(_ id: String?, prefix: String) -> Self {
        guard let id, !id.isEmpty else { return .basic }
        switch MatchNPCFielders.hash(prefix + id) % 3 {
        case 1: return .compact
        case 2: return .loaded
        default: return .basic
        }
    }
}

/// A presentation value only. Team kit belongs to the game, never to the facial seed.
struct InplayIdentity: Equatable {
    let id: String
    let appearance: PlayerAppearance
    let number: Int?

    static func manager(_ player: ManagerWorldPlayer, away: Bool = false) -> Self {
        let id = player.id.uuidString
        let look = face(seed: "manager-roster-face-v1/" + id, useParts: false)
        return Self(id: id, appearance: look.wearing(teamID: player.teamID, away: away), number: player.number)
    }

    static func career(_ id: String, teamID: String, away: Bool = false) -> Self {
        let look = face(seed: "career-match-face-v1/" + id, useParts: true)
        return Self(id: id, appearance: look.wearing(teamID: teamID, away: away), number: nil)
    }

    /// The official slot includes substitutions. Old games can have just the NPC roster.
    static func opponentAtPlate(in match: CareerMatch) -> String? {
        guard match.ownPitcherActive, !match.completed, !match.offense else { return nil }
        if let team = match.playerRecords?.homeTeam(batting: match.half), team.lineup.count == 9,
           !team.pitching.isEmpty {
            let relief = match.currentPitcherIndex(home: !match.isHome) > 0
            let id = team.batterID(order: match.benchOrder, relief: relief)
            if !id.isEmpty { return id }
        }
        guard let batter = match.npcBatter else { return nil }
        let id = batter.position == "P" ? (match.opponentPitcher?.id ?? batter.id) : batter.id
        return id.isEmpty ? nil : id
    }

    static func opponentName(_ id: String, in match: CareerMatch) -> String {
        if let pitcher = match.opponentPitcher, pitcher.id == id { return pitcher.displayName }
        if let batter = match.npcAttack?.team(home: !match.isHome).batters.first(where: { $0.id == id }) {
            return batter.displayName
        }
        return match.benchName(id, careerName: "상대 타자")
    }

    static func opposingBatter(_ id: String?, teamID: String?, away: Bool) -> Self {
        guard let id, !id.isEmpty else {
            return Self(id: "", appearance: PlayerAppearance().wearing(teamID: teamID, away: away), number: nil)
        }
        return career(id, teamID: teamID ?? "", away: away)
    }

    /// The batting camera stays open while the career player leads off first base.
    /// Read the next hitter from this game's lineup, including any pinch hitter.
    static func teammateAtPlate(in match: CareerMatch) -> String? {
        guard match.role == "batter", match.offense, !match.completed, !match.ownAtBat,
              let ledger = match.playerRecords else { return nil }
        let team = ledger.homeTeam(batting: match.half)
        let id = team.batterID(order: match.benchOrder, relief: match.currentPitcherIndex(home: match.isHome) > 0)
        return id == ledger.careerID.uuidString ? nil : id
    }

    static func teammate(_ id: String, wearing kit: PlayerAppearance) -> Self {
        var look = career(id, teamID: kit.uniformTeamID ?? "", away: kit.uniformAway).appearance
        look.kit = kit.kit
        look.schoolKitID = kit.schoolKitID
        return Self(id: id, appearance: look, number: nil)
    }

    private static func face(seed: String, useParts: Bool) -> PlayerAppearance {
        let bits = MatchNPCFielders.hash(seed)
        var look = PlayerAppearance()
        look.skin = Int(bits % UInt64(PlayerAppearance.skinColors.count))
        look.hair = Int((bits >> 8) % UInt64(PlayerAppearance.hairColors.count))
        look.hairStyle = Int((bits >> 16) % UInt64(PlayerAppearance.hairNames.count))
        look.eyeShape = Int((bits >> 24) % UInt64(PlayerAppearance.eyeNames.count))
        look.browShape = Int((bits >> 32) % UInt64(PlayerAppearance.browNames.count))
        look.expression = Int((bits >> 40) % UInt64(PlayerAppearance.expressionNames.count))
        if useParts {
            look.creationVersion = 1
            look.portraitParts = PlayerPortraitParts(face: Int((bits >> 48) % 4),
                eyes: Int((bits >> 50) % 3), gaze: Int((bits >> 53) % 3), ears: Int((bits >> 56) % 3))
        }
        return look
    }
}

/// Small, hashable subset consumed by the distant sprites and their raster cache.
struct InplayColors: Hashable, Sendable {
    let skin: Int
    let hair: Int
    let cut: Int?
    var key: String { "\(skin)-\(hair)-\(cut ?? -1)" }
    init(_ look: PlayerAppearance?, includeCut: Bool = true) {
        skin = look.map { PlayerAppearance.skinColors[$0.skin] } ?? 0xefbe91
        hair = look.map { PlayerAppearance.hairColors[$0.hair] } ?? 0x263b48
        cut = includeCut ? look?.hairStyle : nil
    }
}

struct InplayCast {
    var batterLeft: Bool?
    var battingFinish: InplayForm?
    var startsAtBarrel = false
    var plate: MatchPlateTrace?
    var lastPlate = false
    var fixtureKey = ""
    var visitingClub: String?
    var onDeck: OnDeckHitter?
    var defense: [String: InplayIdentity] = [:]
    var runners: [String: InplayIdentity] = [:]

    @MainActor static func manager(game: ManagerMatchGame, event: ManagerMatchEvent?,
                                   batting: ManagerMatchTeam, defending: ManagerMatchTeam) -> Self {
        var result = Self()
        result.fixtureKey = game.fixture.id.uuidString
        result.visitingClub = game.away.teamID
        result.batterLeft = ManagerBatterPresentation.side(in: game, event: event) == .left
        result.battingFinish = InplayForm.battingFinish(event?.batterID.uuidString)
        result.startsAtBarrel = event?.pitches.last == .inPlay && event?.tactics?.attack != .bunt
        for position in DetailedFieldRules.names {
            let id = position == "P" ? (event?.pitcherID ?? game.currentPitcherID(for: defending)) : defending.lineup.defense[position]
            if let id, let player = defending.player(id) {
                result.defense[position] = .manager(player, away: defending.teamID == game.away.teamID)
            }
        }
        let ids = (event?.basesBefore ?? game.bases) + (event?.basesAfter ?? []) + [event?.batterID]
        for case let id? in ids {
            if let player = batting.player(id) {
                result.runners[id.uuidString] = .manager(player, away: batting.teamID == game.away.teamID)
            }
        }
        return result
    }

    @MainActor static func replay(_ replay: InplayReplay, in match: CareerMatch, own: PlayerAppearance, number: Int) -> Self {
        switch replay {
        case .field(let play):
            return career(match, half: play.half, order: play.order, runners: play.runners, own: own, number: number)
        case .homeRun(let event):
            return career(match, half: event.half, order: event.order, runners: event.runners, own: own, number: number)
        }
    }

    /// Never fill an old play from the current lineup. A replacement that batted in
    /// a later half cannot appear on defense in an earlier one.
    @MainActor static func career(_ match: CareerMatch, half: Int, order: Int, runners: [DetailedRunner],
                                  own: PlayerAppearance, number: Int, live: Bool = false) -> Self {
        var result = Self(batterLeft: OpponentBatterSide.at(order: order) == .left)
        guard let ledger = match.playerRecords else { return result }
        result.fixtureKey = ledger.fixtureID
        result.visitingClub = ledger.away.teamID
        if live { result.onDeck = OnDeckHitter.career(match, own: own, number: number) }
        let defenseHome = half.isMultiple(of: 2)
        let team = defenseHome ? ledger.home : ledger.away
        let offense = defenseHome ? ledger.away : ledger.home
        func identity(_ id: String, defending: Bool) -> InplayIdentity {
            if id == ledger.careerID.uuidString {
                return InplayIdentity(id: id, appearance: own, number: number)
            }
            return .career(id, teamID: defending ? team.teamID : offense.teamID,
                           away: defending ? !defenseHome : defenseHome)
        }
        let trace = live ? nil : ledger.plateTrace?.last { $0.half == half && $0.order == order }
        result.plate = trace
        result.lastPlate = match.completed && trace != nil && trace?.id == ledger.plateTrace?.last?.id
        for row in team.batting.prefix(9) where row.position != "P" {
            let replacement = team.slotChanges?.last {
                $0.position == row.position && ($0.half < half || ($0.half == half && $0.order <= order))
            }?.incoming
                ?? team.runnerChanges?.last { $0.position == row.position && $0.half < half }?.replacement
            result.defense[row.position] = identity(replacement ?? row.id, defending: true)
        }
        let pitcher = live ? (match.ownPitcherActive && !match.offense ? ledger.careerID.uuidString : match.npcActivePitcher?.id) : trace?.pitcher
        if let pitcher { result.defense["P"] = identity(pitcher, defending: true) }
        result.battingFinish = InplayForm.battingFinish(runners.first { $0.from == 0 }?.profile.id)
        for runner in runners {
            if let id = runner.profile.id { result.runners[id] = identity(id, defending: false) }
        }
        return result
    }
}

struct InplayHead: View {
    let identity: InplayIdentity
    var role: PlayerRole = .batter
    var size: CGFloat
    var body: some View {
        ManagementPortrait(appearance: identity.appearance, role: role, number: identity.number ?? 0, detail: .head)
            .id(identity.id).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Always bound to one display snapshot, including the pre-contact snapshot in a replay.
struct InplayBaseRunner: Identifiable {
    let base: Int
    let athlete: InplayIdentity
    let name: String
    let line: String
    var id: String { "\(base)/\(athlete.id)" }
    var label: String { "\(base)루 · " + (athlete.number.map { "#\($0) " } ?? "") + name }

    @MainActor static func manager(_ shown: ManagerMatchGame) -> [Self] {
        let team = shown.battingTeam
        return shown.bases.enumerated().compactMap { index, id in
            guard let id, let player = team.player(id) else { return nil }
            let counts = shown.battingStats(for: id)
            let line = "\(counts.atBats)타수 \(counts.hits)안타 · \(counts.runs)득점"
            return Self(base: index + 1, athlete: .manager(player, away: team.teamID == shown.away.teamID),
                        name: player.name, line: line)
        }
    }

    @MainActor static func career(_ match: CareerMatch, own: PlayerAppearance, name: String, number: Int) -> [Self] {
        guard let ledger = match.playerRecords, match.bases.contains(true),
              let detail = MatchRunnerDetails.current(match, careerName: name, homeName: ledger.home.teamID, awayName: ledger.away.teamID)
        else { return [] }
        let away = match.half.isMultiple(of: 2)
        let team = away ? ledger.away : ledger.home
        return detail.runners.compactMap { row in
            guard row.identified, let id = ledger.runners[row.base - 1],
                  let counts = team.batting.first(where: { $0.id == id })?.counts else { return nil }
            let athlete: InplayIdentity = id == ledger.careerID.uuidString
                ? InplayIdentity(id: id, appearance: own, number: number)
                : .career(id, teamID: team.teamID, away: away)
            return Self(base: row.base, athlete: athlete, name: row.name,
                        line: "\(counts.atBats)타수 \(counts.hits)안타 · \(counts.runs)득점")
        }
    }
}

struct InplayRunnerMarkers: View {
    let runners: [InplayBaseRunner]
    let overhead: Bool
    @Binding var hidden: Bool
    @Binding var selected: InplayBaseRunner?
    let inspect: () -> Void
    var leadFielders: [FieldPoint]? = nil
    @State private var returnID: String?
    @AccessibilityFocusState private var focused: String?
    private let gold = Color(hex: 0xffcf69)
    private let navy = Color(hex: 0x092638)

    static func center(_ base: Int, size: CGSize, overhead: Bool, leadFielders: [FieldPoint]? = nil) -> CGPoint {
        if overhead {
            // Anchor the button above the initial lead so the pitch never moves a tap target.
            func foot(_ bag: Int) -> CGPoint {
                let point = InplayFieldProjection.point(DetailedFieldRules.bases[bag], size: size)
                guard let leadFielders else { return point }
                let offset = BaseLead(bag, windup: 0).fieldOffset(in: leadFielders, size: size)
                return CGPoint(x: point.x + offset.x, y: point.y + offset.y)
            }
            var anchor = foot(base)
            if base == 2, leadFielders != nil {
                // Right shifts can bring the second and third base buttons within one hit area.
                anchor.x = max(anchor.x, foot(3).x + 48)
            }
            let lift = min(size.height * 0.25, 26 + 27 * size.width / 310)
            return CGPoint(x: anchor.x, y: max(24, anchor.y - lift))
        }
        // Keep the three fixed touch targets above the infield, in diamond order.
        // The shallow peak leaves the centre scoreboard and right-hand toggle clear.
        let drop = min(10, max(0, size.height * 0.15 - 50))
        return CGPoint(x: 26 + CGFloat(3 - base) * 48, y: 25 + (base == 2 ? 0 : drop))
    }

    var body: some View {
        GeometryReader { area in
            if !hidden {
                ForEach(runners) { runner in
                    Button {
                        inspect()
                        returnID = runner.id
                        selected = runner
                    } label: {
                        badge(runner)
                    }.buttonStyle(.plain)
                        .accessibilityLabel(runner.label).accessibilityHint("이번 경기 기록 보기")
                        .accessibilityIdentifier("inplayRunner-\(runner.base)")
                        .accessibilityFocused($focused, equals: runner.id)
                        .position(Self.center(runner.base, size: area.size, overhead: overhead, leadFielders: leadFielders))
                }
            }
            Button { hidden.toggle() } label: {
                Image(systemName: hidden ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(gold)
                    .frame(width: 34, height: 30).background(navy.opacity(0.92), in: Capsule())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(hidden ? "주자 표시" : "주자 숨기기")
                .accessibilityIdentifier("inplayRunnerToggle")
                .position(x: area.size.width - 25, y: 25)
        }
        .sheet(item: $selected, onDismiss: { focused = returnID }) { runner in
            ScrollView {
                VStack(spacing: 12) {
                    InplayHead(identity: runner.athlete, size: 102)
                    Text(runner.label).font(.title3.bold()).foregroundStyle(gold)
                    Text("이번 경기").font(.caption.bold()).foregroundStyle(GameTheme.boardMuted)
                    Text(runner.line).font(.body.monospacedDigit())
                    Button("닫기") { selected = nil }
                        .font(.headline).foregroundStyle(navy)
                        .frame(maxWidth: .infinity, minHeight: 48).background(gold, in: ManagementStepFrame())
                        .accessibilityIdentifier("inplayRunnerClose")
                }.padding(24).frame(maxWidth: .infinity)
            }.foregroundStyle(GameTheme.boardInk).background(navy.ignoresSafeArea())
                .presentationDetents([.medium, .large])
        }
    }

    private func badge(_ runner: InplayBaseRunner) -> some View {
        VStack(spacing: 1) {
            ZStack(alignment: .bottomTrailing) {
                InplayHead(identity: runner.athlete, size: 32).background(navy).clipShape(Circle())
                    .overlay(Circle().strokeBorder(gold, lineWidth: 1.5))
                    .padding(.trailing, runner.athlete.number == nil ? 0 : 10)
                if let number = runner.athlete.number {
                    Text(String(number)).font(.system(size: 12, weight: .black, design: .rounded))
                        .foregroundStyle(navy).frame(minWidth: 19, minHeight: 16)
                        .background(gold, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(navy, lineWidth: 1))
                }
            }
            if overhead {
                Path { line in
                    line.move(to: .zero)
                    line.addLine(to: CGPoint(x: 11, y: 0))
                    line.addLine(to: CGPoint(x: 5.5, y: 5))
                    line.closeSubpath()
                }.fill(gold).frame(width: 11, height: 5)
            } else {
                Text("\(runner.base)루").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(gold).padding(.horizontal, 4).background(navy, in: Capsule())
            }
        }.frame(width: 48, height: 48).contentShape(Rectangle())
    }
}
