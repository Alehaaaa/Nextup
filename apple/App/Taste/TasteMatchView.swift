import SwiftUI
import NextupKit

/// Rate what you know. Suggestions stay on Home, out of the round.
struct TasteMatchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var deck = TasteDeck()
    @State private var drag = CGSize.zero
    @State private var flight: Flight?
    @State private var committing = false
    @State private var backdrop: URL?
    @State private var active = false
    @State private var asksReset = false
    @State private var showsHistory = false
    @FocusState private var keyboardFocus: Bool

    private struct Flight {
        let ids: Set<String>
        let direction: Direction?
    }

    private enum Direction: CaseIterable {
        case up, left, right, down
        var name: String {
            switch self { case .up: "Love"; case .left: "Dislike"; case .right: "Like"; case .down: "Hate" }
        }
        var arrow: String {
            switch self { case .up: "↑"; case .left: "←"; case .right: "→"; case .down: "↓" }
        }
        var exit: CGSize {
            switch self {
            case .up: CGSize(width: 0, height: -115)
            case .down: CGSize(width: 0, height: 115)
            case .left: CGSize(width: -138, height: 0)
            case .right: CGSize(width: 138, height: 0)
            }
        }

        var vote: TasteVote {
            switch self { case .up: .love; case .left: .pass; case .right: .like; case .down: .hate }
        }
    }

    var body: some View {
        GeometryReader { room in
            ScrollView {
                Group {
                    if deck.isPair {
                        comparison(width: room.size.width, height: room.size.height)
                    } else if let card = deck.cards.first {
                        let wide = room.size.width >= 680
                        let height = max(174, min(wide ? 440 : 315, room.size.height - (wide ? 62 : 275)))
                        if wide {
                            HStack(alignment: .center, spacing: 40) {
                                draggablePoster(card, height: height)
                                controls(card, stacked: false).frame(width: 336, alignment: .leading)
                            }
                        } else {
                            VStack(spacing: 17) {
                                draggablePoster(card, height: height)
                                controls(card, stacked: true).frame(maxWidth: 416)
                            }
                        }
                    } else if deck.loading {
                        ProgressView("Loading watch history…")
                    } else {
                        ContentUnavailableView {
                            Label("No Watched Titles to Rate", systemImage: "rectangle.stack")
                        } description: {
                            Text(deck.issue ?? "Checking your watch history.")
                        } actions: {
                            Button("Refresh Watch History") { Task { await deck.advance(model, refreshHistory: true) } }
                        }
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: deck.cards.map(\.id))
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: room.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            let surface = Theme.background
            ZStack {
                surface
                if let backdrop {
                    HeroArt(url: backdrop, progressive: true)
                        .id(backdrop)
                        .opacity(0.35)
                        .transition(.opacity)
                }
                LinearGradient(colors: [surface.opacity(0.18), surface.opacity(0.74), surface],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
        .onChange(of: deck.cards.first?.id, initial: true) {
            guard let card = deck.cards.first else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                backdrop = card.item.backdropURL ?? card.item.posterURL
            }
        }
        .navigationTitle("Taste Match")
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .focused($keyboardFocus)

        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space], phases: [.down]) { press in
            guard active, !asksReset, !showsHistory else { return .ignored }
            guard let card = deck.cards.first, !deck.loading, !committing else { return .handled }
            if press.key == .space {
                vote(card, .skip)
            } else if deck.isPair {
                switch press.key {
                case .leftArrow: vote(card, .like)
                case .rightArrow: if let other = deck.cards.last { vote(other, .like) }
                default: return .ignored
                }
            } else {
                switch press.key {
                case .leftArrow: vote(card, .pass)
                case .rightArrow: vote(card, .like)
                case .upArrow: vote(card, .love)
                case .downArrow: vote(card, .hate)
                default: return .ignored
                }
            }
            return .handled
        }
        #endif
        .onAppear { active = true; keyboardFocus = true }
        .onDisappear { active = false; committing = false; flight = nil; drag = .zero }
        .task(id: model.accountsRevision) { await deck.begin(model) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Taste Options", systemImage: "ellipsis.circle") {
                    #if os(iOS)
                    NavigationLink(value: AppPage.movieDNA) { Label("Movie DNA", systemImage: "waveform.path") }
                    #endif
                    Button("Rating History", systemImage: "clock") { showsHistory = true }
                    Button("Reset Taste Ratings…", systemImage: "arrow.counterclockwise", role: .destructive) { asksReset = true }
                        .disabled(deck.loading)
                }
            }
        }
        .confirmationDialog("Reset your Taste Match ratings?", isPresented: $asksReset) {
            Button("Reset Taste Ratings", role: .destructive) { Task { await deck.reset(model) } }
        } message: { Text("This clears your Taste Match ratings and its shelf on Home. Your watch history and watchlist stay as they are.") }
        .sheet(isPresented: $showsHistory, onDismiss: { keyboardFocus = true }) { history }
    }

    private func controls(_ card: TasteCandidate, stacked: Bool) -> some View {
        VStack(alignment: stacked ? .center : .leading, spacing: 14) {
            VStack(alignment: stacked ? .center : .leading, spacing: 6) {
                Text("From your watch history").font(.callout).foregroundStyle(.secondary)
                Text(card.item.title).font(stacked ? .title2.weight(.semibold) : .largeTitle.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(stacked ? .center : .leading)
                Text(metadata(card)).font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: stacked ? .center : .leading, spacing: 8) {
                Text("What did you think?").font(.headline)
                HStack(spacing: 8) { reaction(.up, card); reaction(.down, card) }
                HStack(spacing: 8) { reaction(.left, card); reaction(.right, card) }
            }
            footer(card)
        }
    }

    private func metadata(_ card: TasteCandidate) -> String {
        [card.item.year.map(String.init), card.item.kind == .movie ? "Movie" : "TV show"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func reaction(_ direction: Direction, _ card: TasteCandidate) -> some View {
        let active = (flight?.direction ?? dragDirection(drag, threshold: 38)) == direction
        return Button {
            vote(card, direction.vote)
        } label: {
            HStack(spacing: 9) {
                keyCap(direction.arrow)
                Text(direction.name).fontWeight(.medium)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 34)
            .contentShape(.rect)
        }
        .buttonStyle(.bordered)
        .tint(active ? Theme.accent : .secondary)
        .disabled(deck.loading || committing)
        .accessibilityLabel(direction.name)
        .help("\(direction.name) (\(direction.arrow))")
    }

    private func keyCap(_ label: String) -> some View {
        Text(label).font(.system(.callout, design: .monospaced).weight(.semibold))
            .frame(width: 23, height: 23)
            .background(.primary.opacity(0.08), in: .rect(cornerRadius: 5))
            .accessibilityHidden(true)
    }

    private func footer(_ card: TasteCandidate) -> some View {
        HStack(spacing: 15) {
            Button { vote(card, .skip) } label: {
                HStack(spacing: 5) {
                    Text(deck.isPair ? "Neither" : "Skip")
                    #if os(macOS)
                    Text("Space").font(.caption.monospaced()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.primary.opacity(0.09), in: .rect(cornerRadius: 4))
                        .accessibilityHidden(true)
                    #endif
                }
            }
            .disabled(deck.loading || committing)
            .help("Move on without rating (Space)")
            Button("Undo", systemImage: "arrow.uturn.backward") {
                deck.undo(model)
                keyboardFocus = true
            }
            .disabled(!deck.canUndo || committing)
            if !deck.isPair {
                Button("Haven’t seen it") {
                    vote(card, .skip, incorrectHistory: true)
                }
                .disabled(deck.loading || committing)
            }
        }
        .buttonStyle(.plain)
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func comparison(width: CGFloat, height: CGFloat) -> some View {
        let posterHeight = max(154, min(320, min(height - 186, (width - 72) * 0.63)))
        return VStack(spacing: 13) {
            Text("Which did you like more?").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 18) {
                ForEach(Array(deck.cards.enumerated()), id: \.element.id) { index, card in
                    Button { vote(card, .like) } label: {
                        VStack(spacing: 8) {
                            poster(card, height: posterHeight)
                            Text(card.item.title).font(.headline).multilineTextAlignment(.center).lineLimit(2)
                            HStack(spacing: 6) {
                                #if os(macOS)
                                keyCap(index == 0 ? "←" : "→")
                                #endif
                                Text(metadata(card)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: posterHeight / 1.48)
                    }
                    .buttonStyle(.plain)
                    .modifier(FlightStyle(offset: flight?.ids.contains(card.id) == true ? flight?.direction?.exit ?? .zero : .zero,
                                          exiting: flight?.ids.contains(card.id) == true))
                    .disabled(deck.loading || committing)
                    .accessibilityLabel("Pick \(card.item.title)")
                }
            }
            if let first = deck.cards.first { footer(first) }
        }
    }

    private func poster(_ card: TasteCandidate, height: CGFloat) -> some View {
        ArtworkImage(url: card.item.posterURL, fallbackURL: card.item.backdropURL)
            .frame(width: height / 1.48, height: height)
            .clipShape(.rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.10)) }
            .accessibilityHidden(true)
            .id(card.id)
            .transition(.opacity)
    }

    private struct FlightStyle: ViewModifier {
        let offset: CGSize
        let exiting: Bool

        func body(content: Content) -> some View {
            content.scaleEffect(exiting ? 0.94 : 1)
                .offset(offset)
                .opacity(exiting ? 0.05 : 1)
        }
    }

    private func draggablePoster(_ card: TasteCandidate, height: CGFloat) -> some View {
        poster(card, height: height)
            .overlay(alignment: .top) {
                if let direction = flight?.direction ?? dragDirection(drag, threshold: 38) {
                    Text(direction.name).font(.headline).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule).padding(.top, 12)
                }
            }
            .modifier(FlightStyle(offset: singleOffset(card), exiting: flight?.ids.contains(card.id) == true))
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 12).onChanged {
                guard !deck.loading, !committing else { return }
                drag = $0.translation
            }.onEnded {
                let direction = dragDirection($0.translation, threshold: 56)
                if let direction {
                    vote(card, direction.vote)
                } else {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { drag = .zero }
                }
            })
    }

    private func dragDirection(_ value: CGSize, threshold: CGFloat) -> Direction? {
        let horizontal = abs(value.width), vertical = abs(value.height)
        if horizontal >= threshold, horizontal > vertical * 1.25 { return value.width > 0 ? .right : .left }
        if vertical >= threshold, vertical > horizontal * 1.25 { return value.height < 0 ? .up : .down }
        return nil
    }

    private func singleOffset(_ card: TasteCandidate) -> CGSize {
        if let flight, flight.ids.contains(card.id) { return flight.direction?.exit ?? .zero }
        guard !reduceMotion else { return .zero }
        return CGSize(width: min(48, max(-48, drag.width)), height: min(28, max(-28, drag.height)))
    }

    private func vote(_ card: TasteCandidate, _ preference: TasteVote, incorrectHistory: Bool = false) {
        guard active, !committing, !deck.loading, deck.cards.contains(where: { $0.id == card.id }) else { return }
        committing = true
        keyboardFocus = true
        let ids: Set<String> = preference == .skip ? Set(deck.cards.map(\.id)) : [card.id]
        let direction: Direction? = deck.isPair && preference == .like
            ? (deck.cards.first?.id == card.id ? .left : .right)
            : Direction.allCases.first { $0.vote == preference }
        let finish: @MainActor () -> Void = {
            guard active, committing else { return }
            Task {
                await deck.choose(card, preference, in: model, incorrectHistory: incorrectHistory)
                flight = nil
                drag = .zero
                committing = false
            }
        }
        if reduceMotion {
            finish()
        } else {
            withAnimation(.easeIn(duration: 0.18), completionCriteria: .logicallyComplete) {
                flight = Flight(ids: ids, direction: direction)
            } completion: {
                finish()
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Rating History").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { showsHistory = false }.keyboardShortcut(.cancelAction)
            }
            if deck.profile.ratingHistory.isEmpty {
                ContentUnavailableView("No Ratings Yet", systemImage: "star")
            } else {
                let watched = Dictionary(model.watchedHistory.recentlyWatched(limit: 1_000)
                    .map { ($0.item.id, $0.item) }, uniquingKeysWith: { first, _ in first })
                List(deck.profile.ratingHistory, id: \.id) { record in
                    if let item = watched[record.id] {
                        HStack {
                            Text(item.title)
                            Spacer()
                            if [.pairWinner, .pairOther].contains(record.vote) {
                                Text(ratingLabel(record.vote)).foregroundStyle(.secondary)
                            } else {
                                Menu(ratingLabel(record.vote)) {
                                    ForEach(Direction.allCases, id: \.self) { direction in
                                        Button(direction.name) { deck.editRating(item, vote: direction.vote, in: model) }
                                    }
                                    Divider()
                                    Button("Remove Rating", role: .destructive) { deck.editRating(item, vote: nil, in: model) }
                                }
                                .fixedSize()
                                .accessibilityLabel("Rating for \(item.title)")
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 470, height: 370)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func ratingLabel(_ vote: TasteVote) -> String {
        switch vote {
        case .love: "Loved"; case .like: "Liked"; case .hate: "Hated"; case .pass: "Disliked"
        case .pairWinner: "Preferred"; case .pairOther: "Other pick"; case .skip: "Skipped"
        }
    }
}
