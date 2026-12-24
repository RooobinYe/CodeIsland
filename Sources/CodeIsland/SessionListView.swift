import AppKit
import SwiftUI
import CodeIslandCore

// MARK: - Session list metrics

/// When the expanded session list scrolls, and how tall it may get.
enum SessionListMetrics {
    /// The window budgets this much per visible session
    /// (PanelHeightMetrics.desiredHeight).
    static let heightPerSession: CGFloat = 90

    static func scrollHeight(maxVisibleSessions: Int) -> CGFloat {
        CGFloat(maxVisibleSessions) * heightPerSession
    }

    /// Scroll once there are more sessions than the setting shows — or fewer,
    /// but taller than the room budgeted for them: cards with an approval row
    /// or a long reply run well past 90pt each, and four of them used
    /// to push the list and its footer off the bottom of the window with no
    /// way to reach them.
    ///
    /// Compact rows go by height alone: the window is still sized for
    /// `maxVisibleSessions` cards, and one-line rows fill that room — eight
    /// fit where five cards did — before the list scrolls.
    static func needsScroll(
        isCompletionCard: Bool,
        sessionCount: Int,
        contentHeight: CGFloat,
        maxVisibleSessions: Int,
        density: SessionListDensity = .comfortable
    ) -> Bool {
        guard !isCompletionCard else { return false }
        let tooTall = contentHeight > scrollHeight(maxVisibleSessions: maxVisibleSessions) + 0.5
        switch density {
        case .comfortable: return sessionCount > maxVisibleSessions || tooTall
        case .compact: return tooTall
        }
    }
}

// MARK: - Session list view

/// Clean macOS inset list: sessions sit directly on the black panel separated
/// by whitespace and left visual anchors rather than nested boxes or ruled
/// lines. Hovering highlights a row with a concentric
/// `IslandGeometry.rowCornerRadius` surface.
struct SessionListView: View {
    var appState: AppState
    /// When set, only show this session (auto-expand on completion).
    var onlySessionId: String? = nil
    @AppStorage(SettingsKey.maxVisibleSessions) private var maxVisibleSessions = SettingsDefaults.maxVisibleSessions
    @AppStorage(SettingsKey.sessionListDensity) private var densityRaw = SettingsDefaults.sessionListDensity
    @AppStorage(SettingsKey.contentFontSize) private var contentFontSize = SettingsDefaults.contentFontSize
    @AppStorage(SettingsKey.showProjectName) private var showProjectName = SettingsDefaults.showProjectName
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Natural height of the session list, scrolling or not. Owned by the
    /// panel so the next open starts from the last measurement.
    @Binding var contentHeight: CGFloat
    /// The order on screen is held while the pointer is over the list.
    @State private var orderFreeze = SessionOrderFreeze()
    @State private var thawTask: Task<Void, Never>?
    /// Row currently under the pointer, so adjacent hairlines step aside.
    @State private var hoveredSessionId: String?

    private var density: SessionListDensity {
        // The completion card is one full row whatever the setting.
        onlySessionId == nil ? SessionListDensity(storedValue: densityRaw) : .comfortable
    }

    private var orderedSessionIds: [String] {
        orderFreeze.apply(appState.sessionListOrder())
    }

    private var sessionIds: [String] {
        if let only = onlySessionId {
            // A card whose session is gone shows nothing (the AiWork
            // watchers drop sessions without moving the surface). Falling
            // through would render every session as a completion card, and
            // their replies size against each other without settling (#357).
            return appState.sessions[only] != nil ? [only] : []
        }
        return orderedSessionIds
    }

    var body: some View {
        let ids = sessionIds
        let totalSessionCount = ids.count
        let density = self.density
        let needsScroll = SessionListMetrics.needsScroll(
            isCompletionCard: onlySessionId != nil,
            sessionCount: totalSessionCount,
            contentHeight: contentHeight,
            maxVisibleSessions: maxVisibleSessions,
            density: density
        )
        // Compact rows share their column widths so the status words line up.
        let fontSize = CGFloat(contentFontSize)
        let compactColumns: (project: CGFloat, status: CGFloat) = density == .compact
            ? (
                CompactSessionRowMetrics.projectColumnWidth(
                    names: ids.compactMap {
                        appState.sessions[$0]?.headline(showProjectName: showProjectName).text
                    },
                    fontSize: fontSize,
                    cap: CompactSessionRowMetrics.projectColumnCap(fontSize: fontSize)
                ),
                CompactSessionRowMetrics.statusColumnWidth(fontSize: CompactSessionRowMetrics.statusFontSize(fontSize))
            )
            : (0, 0)

        let content = VStack(spacing: 0) {
            ForEach(ids, id: \.self) { sessionId in
                if let session = appState.sessions[sessionId] {
                    SessionRowView(
                        appState: appState,
                        sessionId: sessionId,
                        session: session,
                        isCompletion: onlySessionId != nil,
                        density: density,
                        compactProjectWidth: compactColumns.project,
                        compactStatusWidth: compactColumns.status,
                        isHovered: hoveredSessionId == sessionId,
                        onHoverChanged: { inside in
                            withAnimation(NotchAnimation.micro) {
                                if inside {
                                    hoveredSessionId = sessionId
                                } else if hoveredSessionId == sessionId {
                                    hoveredSessionId = nil
                                }
                            }
                        }
                    )
                }
            }

            // "Show all sessions" — hover with delay to expand.
            if onlySessionId != nil && appState.sessions.count > 1 {
                SessionsExpandLink(count: appState.sessions.count) {
                    withAnimation(NotchAnimation.open) {
                        appState.surface = .sessionList
                        appState.cancelCompletionQueue()
                    }
                }
            }
        }
        .padding(.top, IslandGeometry.listTopPadding)
        .padding(.horizontal, IslandGeometry.listInset)
        .padding(.bottom, IslandGeometry.listInset)
        // The same in both branches: inside the scroll view the content still
        // lays out at its natural height, so switching never flips it back.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        // Cards needing you sort to the top — but not while the pointer is on
        // the list, where a row moving would put another under the cursor
        // just as it clicks. The list re-sorts once the pointer leaves.
        .contentShape(Rectangle())
        .onHover { inside in
            guard onlySessionId == nil else { return }
            thawTask?.cancel()
            thawTask = nil
            if inside {
                orderFreeze.freeze(appState.sessionListOrder())
            } else {
                hoveredSessionId = nil
                thawTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: SessionOrderFreeze.releaseDelay)
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : NotchAnimation.micro) { orderFreeze.thaw() }
                }
            }
        }

        VStack(spacing: 0) {
            if needsScroll {
                ThinScrollView(maxHeight: SessionListMetrics.scrollHeight(maxVisibleSessions: maxVisibleSessions)) {
                    content
                }
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: IslandGeometry.expandedCornerRadius,
                        bottomTrailingRadius: IslandGeometry.expandedCornerRadius,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                )
            } else {
                content
            }
        }
    }
}

// MARK: - Thin scroll view & overlay scroller

/// The session list's scroll area: hugs short content, scrolls past
/// `maxHeight`, with a thin overlay scrollbar whatever the system's
/// "Show scroll bars" preference.
///
/// A SwiftUI ScrollView, not an NSScrollView hosting the cards: the nested
/// NSHostingView was built inside the open animation's first frame — after
/// the animation's clock had started — and its 50–90ms showed as a stutter
/// every time a scrolling list opened.
private struct ThinScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) {
            content.background(OverlayScrollerStyle())
        }
        // Order matters (as in PanelFittedScrollArea): fixedSize proposes no
        // height, so the ScrollView reports its content's and the frame caps it.
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keeps the scroller of the NSScrollView behind a SwiftUI ScrollView a thin
/// light overlay. AppKit puts the system's preferred style back (legacy with
/// a mouse attached or "Show scroll bars: Always") on its own schedule, and a
/// legacy scroller took 13pt off every row. Without an NSScrollView to find,
/// the system's scroller simply stays.
private struct OverlayScrollerStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ probe: Probe, context: Context) { probe.apply() }

    final class Probe: NSView {
        private weak var styledScrollView: NSScrollView?
        private var styleObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let scrollView = enclosingScrollView else { return }
            if styledScrollView !== scrollView {
                styledScrollView = scrollView
                styleObservation = scrollView.observe(\.scrollerStyle) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            }
            if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
            if scrollView.verticalScroller?.controlSize != .mini { scrollView.verticalScroller?.controlSize = .mini }
            if scrollView.scrollerKnobStyle != .light { scrollView.scrollerKnobStyle = .light }
        }

        /// Never in the way of the rows it sits behind.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Expand link

private struct SessionsExpandLink: View {
    let count: Int
    let action: () -> Void
    @State private var hovering = false
    @State private var hoverTimer: Timer?

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: IslandGeometry.hairline)
                Text("\(count) \(L10n.shared["n_sessions"])")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(hovering ? .primary : .secondary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(hovering ? .secondary : .tertiary)
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: IslandGeometry.hairline)
            }
            .padding(.top, 8)
            .padding(.bottom, 2)
            .padding(.horizontal, IslandGeometry.rowHorizontalPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(NotchAnimation.micro) { hovering = h }
            hoverTimer?.invalidate()
            hoverTimer = nil
            if h {
                hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { _ in
                    Task { @MainActor in action() }
                }
            }
        }
    }
}
