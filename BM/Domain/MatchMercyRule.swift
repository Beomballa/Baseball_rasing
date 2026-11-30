import Foundation

/// 새 고교 경기의 시작 규칙과 실제 콜드 종료 반이닝을 함께 보존한다.
struct MatchMercyRule: Codable, Equatable {
    var version = 1
    var endedHalf: Int? = nil

    static func qualifies(half: Int, home: Int, away: Int) -> Bool {
        [14, 16].contains(half) && abs(home - away) >= 10
    }
}

extension CareerMatch {
    mutating func enableMercyRule(competition: String) {
        guard competition == "highschool", self.competition == nil, mercyRule == nil, extraInnings == nil,
              half == 0, homeOrder == 0, awayOrder == 0, playerRecords != nil else { return }
        if inningScores == nil { inningScores = MatchInningScores() }
        mercyRule = MatchMercyRule()
    }

    /// 세 번째 아웃 뒤에만 호출한다. 어필의 최종 점수와 도래한 공식 검토를 먼저 확정한다.
    mutating func finishMercyHalf() {
        guard mercyRule != nil, mercyRule?.endedHalf == nil,
              MatchMercyRule.qualifies(half: half, home: homeScore, away: awayScore) else { return }
        closeOfficialReview()
        mercyRule?.endedHalf = half
    }

    func validateMercyRule() throws {
        guard let rule = mercyRule else { return }
        guard rule.version == 1, competition == nil, extraInnings == nil, inningScores != nil,
              npcFielders?.competition == "highschool", playerRecords != nil else { throw MatchError.invalidRecord }
        if let ended = rule.endedHalf {
            guard completed, half == ended, outs == 0, balls == 0, strikes == 0,
                  MatchMercyRule.qualifies(half: ended, home: homeScore, away: awayScore),
                  let scores = inningScores, scores.away.indices.contains(ended / 2), scores.away[ended / 2] == nil,
                  officialReview?.pending == nil else { throw MatchError.invalidRecord }
        }
    }
}
