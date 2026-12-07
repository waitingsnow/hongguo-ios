import SwiftUI

@MainActor
struct PlayerEpisodePanel: View {
    @ObservedObject private var session: PlayerSession
    @ObservedObject private var app: AppModel
    @ScaledMetric(relativeTo: .subheadline) private var episodeWidth: CGFloat = 49

    private let select: (Int) -> Void
    private let horizontalInset: CGFloat = 20
    private let maximumContentWidth: CGFloat = 680
    private var colors: ThemeColors { app.appearance }
    private var episodes: [Episode] { session.detail.episodes }

    init(session: PlayerSession, select: @escaping (Int) -> Void) {
        self.session = session
        self.app = session.app
        self.select = select
    }

    var body: some View {
        PlayerPanel(title: "选集", colors: colors) {
            VStack(spacing: 0) {
                header
                GeometryReader { geometry in
                    let width = min(geometry.size.width, maximumContentWidth)
                    if width > horizontalInset * 2 {
                        episodeGrid(width: width)
                    }
                }
            }
        }
    }

    private func episodeGrid(width: CGFloat) -> some View {
        let spacing: CGFloat = 10
        let gridWidth = width - horizontalInset * 2
        let minimumTileWidth = max(44, min(episodeWidth, 108))
        let columns = max(1, Int((gridWidth + spacing) / (minimumTileWidth + spacing)))
        let rows = (episodes.count + columns - 1) / columns
        let tileWidth = (gridWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns)

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    ForEach(0..<rows, id: \.self) { row in
                        let firstIndex = row * columns
                        let lastIndex = min(firstIndex + columns, episodes.count)
                        HStack(spacing: spacing) {
                            ForEach(Array(episodes[firstIndex..<lastIndex].enumerated()), id: \.element.id) { offset, episode in
                                let index = firstIndex + offset
                                PlayerPanelOption(title: "\(episode.index)", selected: index == session.index,
                                                  colors: colors, showsCheckmark: true) {
                                    select(index)
                                }
                                .frame(width: tileWidth)
                            }
                        }
                        .frame(width: gridWidth, alignment: .leading)
                        .id(row)
                    }
                }
                .padding(.horizontal, horizontalInset)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("player.episodeGrid")
            .onAppear {
                guard episodes.indices.contains(session.index), session.index >= columns else { return }
                proxy.scrollTo(session.index / columns, anchor: .top)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.detail.drama.title)
                .foregroundStyle(colors.ink)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Text(episodeSummary)
                .foregroundStyle(colors.muted)
        }
        .font(.playbackHeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 10)
        .frame(maxWidth: maximumContentWidth)
        .frame(maxWidth: .infinity)
        .background(colors.background)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var episodeSummary: String {
        let total = "共 \(episodes.count) 集"
        guard episodes.indices.contains(session.index) else { return total }
        return "\(total) · 正在播放第 \(episodes[session.index].index) 集"
    }
}

private struct PlayerPanel<Content: View>: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let colors: ThemeColors
    @ViewBuilder let content: () -> Content

    private var scheme: ColorScheme { colors.dark ? .dark : .light }

    var body: some View {
        NavigationStack {
            content()
                .appBackground(colors)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarColorScheme(scheme, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .tint(colors.accent)
        .environment(\.colorScheme, scheme)
        .preferredColorScheme(scheme)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}

private struct PlayerPanelOption: View {
    let title: String
    let selected: Bool
    let colors: ThemeColors
    var showsCheckmark = false
    let action: () -> Void

    private let shape = RoundedRectangle(cornerRadius: 10)

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 4)
                .padding(.vertical, 10)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: showsCheckmark ? 48 : 44)
                .foregroundStyle(selected ? colors.accent : colors.ink)
                .background(selected ? colors.soft : colors.surface, in: shape)
                .overlay {
                    if selected { shape.strokeBorder(colors.accent, lineWidth: 1) }
                }
                .overlay(alignment: .topTrailing) {
                    if selected && showsCheckmark {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(colors.accent)
                            .padding(5)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
