import SwiftUI
import UIKit

/// A read-only playback of cards that the store has already awarded.
struct ManagerCoachDrawPresentation: Equatable {
    let cards: [ManagerCoachCard]
    private(set) var revealed = 0
    private(set) var selectedIndex: Int?
    let featuredIndex: Int?

    init(cards: [ManagerCoachCard], completed: Bool = false) {
        self.cards = cards
        featuredIndex = cards.indices.reduce(nil as Int?) { best, index in
            guard let best else { return index }
            return cards[index].grade.effectStep > cards[best].grade.effectStep ? index : best
        }
        if completed { revealAll() }
    }

    var isComplete: Bool { revealed == cards.count }
    var shownIndex: Int? { isComplete ? featuredIndex : revealed > 0 ? revealed - 1 : nil }
    var selectedCard: ManagerCoachCard? { selectedIndex.map { cards[$0] } }
    var otherIndices: [Int] { cards.indices.filter { $0 != featuredIndex } }

    mutating func revealNext() {
        guard !isComplete else { return }
        revealed += 1
        if isComplete { selectedIndex = featuredIndex }
    }

    mutating func revealAll() {
        guard !isComplete else { return }
        revealed = cards.count
        selectedIndex = featuredIndex
    }

    mutating func select(_ index: Int) {
        guard isComplete, cards.indices.contains(index) else { return }
        selectedIndex = index
    }
}

@MainActor enum ManagerCoachScoutArt: Int {
    case ticket, envelope

    private static let sprites: [UIImage] = {
        guard let atlas = UIImage(named: "ManagerCoachScoutProps")?.cgImage else { return [] }
        let reference = [CGRect(x: 0.046, y: 0.232, width: 0.419, height: 0.534),
                         CGRect(x: 0.543, y: 0.134, width: 0.403, height: 0.701)]
        return reference.compactMap { crop in
            let scale = CGAffineTransform(scaleX: CGFloat(atlas.width), y: CGFloat(atlas.height))
            return atlas.cropping(to: crop.applying(scale).integral).map { UIImage(cgImage: $0) }
        }
    }()

    @ViewBuilder var image: some View {
        if Self.sprites.indices.contains(rawValue) {
            Image(uiImage: Self.sprites[rawValue]).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            Image(systemName: self == .ticket ? "ticket.fill" : "envelope.open.fill")
                .resizable().scaledToFit().foregroundStyle(ManagerInfoPalette.gold).padding(32).accessibilityHidden(true)
        }
    }
}

struct ManagerCoachScoutBackdrop: View {
    var body: some View {
        GeometryReader { size in
            Image("LockerRoomV59").resizable().interpolation(.none).scaledToFill()
                .frame(width: size.size.width, height: size.size.height)
                .clipped().brightness(-0.2).saturation(0.56)
                .overlay(LinearGradient(colors: [ManagerInfoPalette.canvas.opacity(0.78),
                                                ManagerInfoPalette.canvas.opacity(0.43),
                                                ManagerInfoPalette.canvas.opacity(0.26)],
                                       startPoint: .top, endPoint: .bottom))
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

@MainActor struct ManagerCoachDrawStage: View {
    @Binding var presentation: ManagerCoachDrawPresentation
    let isOwned: (ManagerCoachCard) -> Bool
    let canPlace: (ManagerCoachCard, ManagerCoachPresetSlot) -> Bool
    let onBack: () -> Void
    let onLibrary: () -> Void
    let onBoard: (ManagerCoachCard, ManagerCoachPresetSlot) -> Void
    @State private var pickingPreset = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private var gold: Color { ManagerInfoPalette.gold }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(spacing: 11) {
                        if presentation.cards.count == 1 {
                            stage(height: min(460, max(282, viewport.size.height * 0.57)))
                            if presentation.isComplete {
                                Text(isOwned(presentation.cards[0]) ? "보유 코치에 추가됨" : "최근에 영입했던 코치")
                                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                                    .padding(.vertical, 8)
                            }
                        } else {
                            stage(height: min(320, max(220, viewport.size.height * 0.40)))
                        }
                        if presentation.cards.count > 1 {
                            if presentation.isComplete {
                                let cellHeight = min(92, max(55, viewport.size.height * 0.11))
                                completedGrid(cellHeight: cellHeight)
                            }
                            else { revealStrip }
                        }
                    }.frame(maxWidth: 580).frame(maxWidth: .infinity)
                        .padding(.bottom, 9)
                }.accessibilityIdentifier("managerCoachDrawScroll")
                dock
            }
        }
        .background(ManagerInfoPalette.canvas.ignoresSafeArea())
        .foregroundStyle(ManagerInfoPalette.ink)
        .sheet(isPresented: $pickingPreset) {
            presetPicker
        }
        .task {
            guard presentation.cards.count == 1, !presentation.isComplete else { return }
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            }
            animate { presentation.revealAll() }
        }
    }

    private var presetPicker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top) {
                    Text("프리셋에 배치").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button("닫기") { pickingPreset = false }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true)).fixedSize()
                        .accessibilityIdentifier("managerCoachDrawPlaceCancel")
                }
                if let card = presentation.selectedCard {
                    Text("\(card.specialty.coachName) · \(card.grade.rawValue) 등급 · \(card.specialty.label)")
                        .managementFont(.helper).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                    ForEach(ManagerCoachPresetSlot.allCases) { slot in
                        Button(slot.label) {
                            pickingPreset = false
                            onBoard(card, slot)
                        }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                            .disabled(!canPlace(card, slot))
                            .accessibilityIdentifier("managerCoachDrawPlace-\(slot.rawValue)")
                    }
                }
                Text("같은 분야를 교체하거나 빈 자리에 배치합니다. 저장하고 적용하기 전까지 현재 배치는 바뀌지 않습니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(maxWidth: 500).frame(maxWidth: .infinity, alignment: .center)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ManagerInfoPalette.ink)
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.backward").font(.body.weight(.semibold))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("코치 영입으로 돌아가기")
                .accessibilityIdentifier("managerCoachDrawBack")
            Text(presentation.isComplete ? "영입 결과" : "카드 개봉")
                .managementFont(.label).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(presentation.isComplete ? "managerCoachRecruitResults" : "managerCoachDrawHeading")
            Spacer(minLength: 6)
            Text("\(presentation.cards.count)장").managementFont(.helper).monospacedDigit()
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(ManagerInfoPalette.panel)
                .overlay(Capsule().strokeBorder(ManagerInfoPalette.rule))
                .accessibilityIdentifier("managerCoachDrawTotal")
        }.padding(.horizontal, 12).padding(.vertical, 2)
            .background(ManagerInfoPalette.canvas)
            .overlay(alignment: .bottom) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
    }

    private func stage(height: CGFloat) -> some View {
        VStack(spacing: 8) {
            if presentation.isComplete {
                Text(presentation.cards.count > 1 ? "이번 최고 등급" : "이번에 영입한 코치")
                    .managementFont(.helper).foregroundStyle(gold)
            } else {
                Text("\(presentation.revealed) / \(presentation.cards.count)장 공개")
                    .managementFont(.helper).foregroundStyle(gold).monospacedDigit()
                    .accessibilityIdentifier("managerCoachDrawProgress")
            }
            if let index = presentation.shownIndex {
                let card = presentation.cards[index]
                if presentation.isComplete {
                    Button { animate { presentation.select(index) } } label: {
                        featureCard(card, isSelected: presentation.selectedIndex == index, height: height - 48)
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(card.specialty.coachName), \(card.grade.rawValue) 등급, \(card.specialty.label)")
                        .accessibilityAddTraits(presentation.selectedIndex == index ? [.isSelected] : [])
                        .accessibilityIdentifier("managerCoachDrawFeatured")
                } else {
                    featureCard(card, isSelected: false, height: height - 48)
                        .id(index).transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92)),
                            removal: .opacity))
                }
            } else {
                ManagerCoachScoutArt.envelope.image
                    .frame(maxWidth: 244, minHeight: height - 48, maxHeight: height - 48)
                    .transition(.opacity)
            }
        }.padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: presentation.cards.count == 1 ? height : nil)
            .background { ManagerCoachScoutBackdrop().clipped() }
            .overlay(alignment: .bottom) { Rectangle().fill(gold.opacity(0.35)).frame(height: 1) }
    }

    private func featureCard(_ card: ManagerCoachCard, isSelected: Bool, height: CGFloat) -> some View {
        let single = presentation.cards.count == 1
        let portraitSize = min(single ? 215 : 168, max(112, height * 0.66))
        return VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                ManagerCoachPortrait(position: card.specialty, size: portraitSize)
                    .frame(maxWidth: .infinity).padding(.top, 6)
                rank(card.grade, large: true).padding(5)
            }.frame(minHeight: portraitSize)
            Text(card.specialty.coachName).managementFont(.sectionTitle).fixedSize(horizontal: false, vertical: true)
            Text(card.specialty.label).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(8).frame(idealWidth: single ? 218 : 184, maxWidth: single ? 261 : 231)
            .background {
                Rectangle().fill(LinearGradient(colors: [Color(hex: 0x174244), ManagerInfoPalette.canvas],
                                               startPoint: .topLeading, endPoint: .bottomTrailing))
            }.overlay { Rectangle().strokeBorder(gold, lineWidth: 2) }
            .overlay { Rectangle().strokeBorder(gold.opacity(0.5), lineWidth: 1).padding(4) }
            .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(card.specialty.coachName), \(card.grade.rawValue) 등급, \(card.specialty.label)")
            .accessibilityHint(isSelected ? "선택됨" : "")
    }

    private func completedGrid(cellHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("나머지 \(presentation.otherIndices.count)장").managementFont(.helper)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 7), count: 3), spacing: 7) {
                ForEach(presentation.otherIndices, id: \.self) { index in
                    let card = presentation.cards[index]
                    Button { animate { presentation.select(index) } } label: {
                        thumbnail(card, selected: presentation.selectedIndex == index, height: cellHeight)
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(card.specialty.coachName), \(card.grade.rawValue) 등급, \(card.specialty.label)")
                        .accessibilityAddTraits(presentation.selectedIndex == index ? [.isSelected] : [])
                        .accessibilityIdentifier("managerCoachRecruitResult-\(index)")
                }
            }
        }.padding(.horizontal, 14)
    }

    private var revealStrip: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5), count: 5), spacing: 5) {
            ForEach(presentation.cards.indices, id: \.self) { index in
                let card = presentation.cards[index]
                if index < presentation.revealed {
                    thumbnail(card, selected: false, height: 48)
                        .accessibilityLabel("\(index + 1)번, \(card.grade.rawValue) 등급, \(card.specialty.coachName)")
                        .accessibilityIdentifier("managerCoachDrawRevealed-\(index)")
                } else {
                    Image(systemName: "baseball").foregroundStyle(ManagerInfoPalette.muted)
                        .frame(maxWidth: .infinity, minHeight: 48).background(ManagerInfoPalette.panel)
                        .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
                        .accessibilityLabel("\(index + 1)번, 아직 개봉하지 않은 카드")
                        .accessibilityIdentifier("managerCoachDrawUnopened-\(index)")
                }
            }
        }.padding(.horizontal, 14)
            .accessibilityElement(children: .contain)
    }

    private func thumbnail(_ card: ManagerCoachCard, selected: Bool, height: CGFloat) -> some View {
        ZStack(alignment: .topTrailing) {
            ManagerCoachPortrait(position: card.specialty, size: height + 10)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .top)
                .clipped()
            rank(card.grade, large: false).padding(3)
        }.background(Color(hex: 0x12333e))
            .overlay(Rectangle().strokeBorder(selected ? gold : ManagerInfoPalette.rule,
                                              lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
    }

    private func rank(_ grade: ManagerCoachGrade, large: Bool) -> some View {
        Text(grade.rawValue).font(.system(size: large ? 24 : 12, weight: .bold, design: .serif))
            .foregroundStyle(grade.effectStep >= ManagerCoachGrade.A.effectStep ? gold : ManagerInfoPalette.ink)
            .padding(.horizontal, large ? 8 : 4).padding(.vertical, 3)
            .background(ManagerInfoPalette.canvas)
            .overlay(Rectangle().strokeBorder(gold.opacity(large ? 0.95 : 0.58)))
    }

    private var dock: some View {
        VStack(alignment: .leading, spacing: 7) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
            if presentation.isComplete, let card = presentation.selectedCard {
                let owned = isOwned(card)
                Text("선택 · \(card.specialty.coachName) · \(card.grade.rawValue) 등급")
                    .managementFont(.helper).foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerCoachDrawSelection")
                if !owned {
                    Text("현재 보유하지 않은 카드입니다.").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }
                layout {
                    Button("프리셋에 배치") { pickingPreset = true }
                        .buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(!owned || !ManagerCoachPresetSlot.allCases.contains { canPlace(card, $0) })
                        .accessibilityIdentifier("managerCoachDrawPlace")
                    Button("코치 보관함", action: onLibrary)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .accessibilityIdentifier("managerCoachDrawLibrary")
                }
            } else {
                layout {
                    Button("다음 카드") { animate { presentation.revealNext() } }
                        .buttonStyle(ManagementButtonStyle(compact: true))
                        .accessibilityIdentifier("managerCoachDrawNext")
                    if presentation.cards.count > 1 {
                        Button("모두 공개") { animate { presentation.revealAll() } }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                            .accessibilityIdentifier("managerCoachDrawRevealAll")
                    }
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, 9).frame(maxWidth: 580)
            .frame(maxWidth: .infinity).background(ManagerInfoPalette.canvas)
            .overlay(alignment: .top) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
    }

    private func animate(_ action: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22), action)
    }
}
