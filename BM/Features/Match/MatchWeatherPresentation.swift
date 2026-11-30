import SwiftUI

/// 표시 시간만 관리한다. 정비 프레임·벽시계가 경기 재개 자격이나 판정을 바꾸지 않는다.
struct MatchWeatherWait: Equatable {
    var remaining = 3.0
    mutating func advance(_ seconds: Double, active: Bool) {
        guard active, seconds.isFinite, seconds > 0 else { return }
        remaining = max(0, remaining - seconds)
        if remaining < 0.001 { remaining = 0 }
    }
    mutating func skip() { remaining = 0 }
}

struct MatchWeatherResumeControls: View {
    let ready: Bool
    let nextPitch: Int
    let saving: Bool
    let acknowledged: Bool
    let notice: () -> Void
    let skip: () -> Void
    let resume: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button(action: notice) { VStack(alignment: .leading, spacing: 3) {
                Text(ready ? "재개 가능 · 입력 잠김" : "정비 중 · 입력 잠김").font(.subheadline.bold())
                Text("다음 \(nextPitch)구").font(.caption).foregroundStyle(GameTheme.boardMuted)
            }.frame(minHeight: 44).contentShape(Rectangle())}
                .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityIdentifier("weatherNoticeReplay")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if ready {
                Button("경기 재개", action: resume).buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityHint("같은 타석의 준비로 돌아갑니다. 투구는 실행하지 않습니다.")
                    .accessibilityIdentifier("weatherResume").disabled(!acknowledged)
            } else {
                Button("정비 연출 건너뛰기", action: skip).buttonStyle(MatchPixelButtonStyle(primary: true))
                    .accessibilityHint("연출만 넘기고 경기 재개 입력을 기다립니다.")
                    .accessibilityIdentifier("weatherSkip").disabled(!acknowledged)
            }
        }.disabled(saving)
    }
}

/// V264 A의 공지와 같은 아웃·점유·카운트를 읽는다. 상태를 바꾸는 명령은 포함하지 않는다.
struct MatchWeatherSituation: View {
    let match: CareerMatch
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(match.outs)아웃").font(.headline)
                HStack(spacing: 4) { ForEach(0..<3) { i in Circle().fill(i < match.outs ? GameTheme.gold : GameTheme.boardMuted).frame(width: 8, height: 8) } }
                    .accessibilityHidden(true)
            }
            Text("B \(match.balls) · S \(match.strikes)").font(.subheadline.bold())
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            VStack(spacing: 5) {
                bag(1)
                HStack(spacing: 18) { bag(2); bag(0) }
            }.accessibilityHidden(true)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(match.outs)아웃 · \(match.balls)볼 \(match.strikes)스트라이크 · " + (match.bases.enumerated().filter { $0.element }.map { "\($0.offset+1)루" }.joined(separator: "·").isEmpty ? "주자 없음" : match.bases.enumerated().filter { $0.element }.map { "\($0.offset+1)루" }.joined(separator: "·") + " 점유"))
    }
    private func bag(_ index: Int) -> some View {
        Rectangle().fill(match.bases[index] ? GameTheme.gold : GameTheme.boardMuted).frame(width: 10, height: 10).rotationEffect(.degrees(45))
    }
}

/// 승인된 비·눈 입자와 파울 지역 정비 동선을 현재 구장 위에 그린다. 선수·베이스 좌표는 바꾸지 않는다.
struct MatchWeatherOverlay: View {
    let kind: MatchWeather.Kind
    let stopped: Bool
    let working: Bool
    let role: PlayerRole
    let paused: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/12, paused: paused)) { time in
            Canvas { context, size in
                let t = paused ? 2.2 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 120)
                let intensity = stopped ? 1.0 : 0.28
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: kind == .snow ? 0xb9ced2 : 0x344c55).opacity(stopped ? 0.12 : 0.04)))
                for i in 0..<Int(120 * intensity) {
                    let depth = Double((i*37)%101)/100
                    let x = (Double(i*67%277)/277 + t*(kind == .snow ? 0.007 : 0.06) + (kind == .snow ? sin(t+Double(i))*0.012 : 0)).truncatingRemainder(dividingBy: 1)*size.width
                    let y = (Double(i*97%281)/281 + t*(kind == .snow ? 0.025+depth*0.025 : 0.36+depth*0.2)).truncatingRemainder(dividingBy: 1)*size.height
                    if kind == .snow {
                        context.fill(Path(CGRect(x: x.rounded(), y: y.rounded(), width: depth > 0.7 ? 2 : 1, height: 1)), with: .color(Color(hex: 0xd8e5e5).opacity(0.35+depth*0.4)))
                    } else {
                        var line = Path(); line.move(to: CGPoint(x:x,y:y)); line.addLine(to: CGPoint(x:x-2,y:y+5+depth*5))
                        context.stroke(line, with: .color(Color(hex: 0xc5dadd).opacity(0.3+depth*0.25)), lineWidth: 1)
                    }
                }
                if stopped {
                    // 타자 발과 홈플레이트를 피한 빈 파울 지역에만 물·적설과 작업자를 둔다.
                    let x = size.width*(role == .batter ? 0.82 : 0.11), y = size.height*0.86
                    let u = max(1, size.width/276)
                    let p = working && !paused ? (sin(t*1.3)+1)/2 : 0.5
                    let shift = CGFloat(p*8)*u
                    context.fill(Path(CGRect(x:x-12*u,y:y+2*u,width:28*u,height:3*u)), with: .color(Color(hex:kind == .snow ? 0xd6e2df : 0x718f91).opacity(0.65)))
                    if working {
                        func dot(_ dx: CGFloat,_ dy: CGFloat,_ w: CGFloat,_ h: CGFloat,_ color: Int) {
                            context.fill(Path(CGRect(x:x+shift+dx*u,y:y+dy*u,width:w*u,height:h*u)), with: .color(Color(hex:color)))
                        }
                        dot(-2,-4,2,4,0x253c47);dot(1,-4,2,4,0x253c47)
                        dot(-3,-10,6,6,0xdeb35e);dot(-2,-13,4,3,0xb89577);dot(-3,-14,6,2,0xd2dbd4)
                        dot(2,-8,5,2,0x536b6c);dot(6,-7,1,8,0x687f82);dot(4,1,7,2,0xbfcaca)
                    }
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
