import SwiftUI
import CodeIslandCore

/// Top-level notch panel shell: manages collapsed/expanded sizing, top-edge
/// hover reveal, and routing between the header bar and the session list.
struct NotchPanelView: View {
    var appState: AppState
    let hasNotch: Bool
    let notchHeight: CGFloat
    let notchW: CGFloat
    let screenWidth: CGFloat

    @AppStorage(SettingsKey.smartSuppress) private var smartSuppress = SettingsDefaults.smartSuppress
    @AppStorage(SettingsKey.hideWhenNoSession) private var hideWhenNoSession = SettingsDefaults.hideWhenNoSession
    @AppStorage(SettingsKey.collapsedWidthScale) private var collapsedWidthScale = SettingsDefaults.collapsedWidthScale
    @AppStorage(SettingsKey.hapticOnHover) private var hapticOnHover = SettingsDefaults.hapticOnHover
    @AppStorage(SettingsKey.hapticIntensity) private var hapticIntensity = SettingsDefaults.hapticIntensity

    /// Grace before a mouse-out closes the island (and the idle indicator's un-hover).
    @State private var hoverTimer: Timer?
    @State private var isHovered = false
    /// Whether the pointer was in the top-edge band at its last move — the
    /// island opens on arriving there, not on every move along it.
    @State private var pointerAtTopEdge = false
    @State private var idleHovered = false
    /// Window height and chrome for the completion card's reply area.
    @State private var cardSpace = CompletionCardSpace()
    /// Measured width of the collapsed right wing (0 until first laid out).
    @State private var rightWingWidth: CGFloat = 0
    /// The session list's natural height, kept while the island is collapsed
    /// so opening doesn't lay out unscrolled first and then jump to scrolled.
    @State private var listContentHeight: CGFloat = 0

    private var isActive: Bool { !appState.sessions.isEmpty }
    /// First launch / no-session state still renders a visible marker so the
    /// app doesn't disappear behind the physical notch.
    private var showIdleIndicator: Bool { !isActive && !hideWhenNoSession }
    private var showBar: Bool {
        isActive && !appState.hidesCollapsedBar(hideWhenNoSession: hideWhenNoSession)
    }
    private var shouldShowExpanded: Bool { showBar && appState.surface.isExpanded }
    private var isNotchShell: Bool { !showBar && !showIdleIndicator }
    private var isIdleAtRest: Bool { showIdleIndicator && !idleHovered }

    private var mascotSize: CGFloat { min(27, notchHeight - 6) }
    private var compactWingWidth: CGFloat { mascotSize + 14 }
    private var effectiveNotchW: CGFloat {
        NotchWidthMetrics.effectiveNotchWidth(notchW: notchW, collapsedWidthScale: collapsedWidthScale)
    }

    private var panelWidth: CGFloat {
        let nw = effectiveNotchW
        let lip = CompactRightWingLayout.leadingLip
        if showIdleIndicator {
            guard idleHovered else { return notchW }
            let content = IdleIndicatorLayout.hoveredWidth(quitText: L10n.shared["quit_confirm"])
            return lip + nw + CompactRightWingLayout.room(contentWidth: content, minimum: compactWingWidth)
        }
        if isNotchShell { return notchW }
        if shouldShowExpanded { return min(max(nw + 200, 580), maxPanelWidth) }
        return lip + nw + collapsedRightRoom
    }

    private var maxPanelWidth: CGFloat { min(620, screenWidth - 40) }

    private var collapsedRightRoom: CGFloat {
        let working: CGFloat = appState.status == .idle ? 0 : 10
        return CompactRightWingLayout.room(contentWidth: rightWingWidth, minimum: compactWingWidth + working)
    }

    /// Collapsed bars hang off the notch's right, so they shift right to keep
    /// the notch centred; expanded stays centred.
    private var barOffset: CGFloat {
        guard (showBar && !shouldShowExpanded) || (showIdleIndicator && !isIdleAtRest) else { return 0 }
        return (panelWidth - effectiveNotchW) / 2 - CompactRightWingLayout.leadingLip
    }

    private func openFromTopEdge() {
        if showIdleIndicator {
            guard !idleHovered else { return }
            hoverTimer?.invalidate()
            hoverTimer = nil
            playOpenHaptic()
            withAnimation(NotchAnimation.micro) { idleHovered = true }
            return
        }
        guard showBar, appState.surface == .collapsed else { return }
        if smartSuppress,
           let delegate = NSApp.delegate as? AppDelegate,
           let pc = delegate.panelController,
           pc.isActiveTerminalForeground() {
            return
        }
        playOpenHaptic()
        withAnimation(NotchAnimation.open) {
            appState.surface = .sessionList
            appState.cancelCompletionQueue()
            if appState.activeSessionId == nil {
                appState.activeSessionId = appState.sessions.keys.sorted().first
            }
        }
    }

    private func playOpenHaptic() {
        guard hapticOnHover else { return }
        let performer = NSHapticFeedbackManager.defaultPerformer
        switch hapticIntensity {
        case 3:
            performer.perform(.levelChange, performanceTime: .now)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                performer.perform(.levelChange, performanceTime: .now)
            }
        case 2:
            performer.perform(.levelChange, performanceTime: .default)
        default:
            performer.perform(.alignment, performanceTime: .default)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if showBar {
                    HStack(spacing: 0) {
                        if shouldShowExpanded {
                            AppLogoView(size: 36, showBackground: false)
                                .padding(.leading, 6)
                        } else {
                            Color.clear
                                .frame(width: CompactRightWingLayout.leadingLip + effectiveNotchW)
                        }
                        Spacer(minLength: 0)
                        CompactRightWing(appState: appState, expanded: shouldShowExpanded, hasNotch: hasNotch)
                    }
                    .frame(height: notchHeight)
                    .onPreferenceChange(CompactRightWingWidthKey.self) { if $0 > 0 { rightWingWidth = $0 } }
                } else if showIdleIndicator {
                    IdleIndicatorBar(
                        notchW: effectiveNotchW,
                        notchHeight: notchHeight,
                        hasNotch: hasNotch,
                        hovered: idleHovered
                    )
                } else {
                    Spacer()
                        .frame(height: notchHeight)
                }

                // Below-notch expanded content.
                if shouldShowExpanded {
                    switch appState.surface {
                    case .completionCard:
                        SessionListView(
                            appState: appState,
                            onlySessionId: appState.justCompletedSessionId,
                            contentHeight: .constant(0)
                        )
                        .transition(.islandContent)
                    case .sessionList:
                        SessionListView(
                            appState: appState,
                            onlySessionId: nil,
                            contentHeight: $listContentHeight
                        )
                        .transition(.islandContent)
                    case .collapsed:
                        EmptyView()
                    }
                }
            }
            .recordsCompletionCardChrome(in: cardSpace)
            // Explicit height whenever collapsed so closing shrinks width and
            // height on one spring.
            .frame(width: panelWidth, height: shouldShowExpanded ? nil : notchHeight, alignment: .top)
            .clipped()
            .background(
                NotchPanelShape(
                    topExtension: shouldShowExpanded ? 14 : (isNotchShell || isIdleAtRest ? 0 : 3),
                    bottomRadius: shouldShowExpanded ? IslandGeometry.expandedCornerRadius : IslandGeometry.collapsedCornerRadius,
                    minHeight: notchHeight,
                    cornerStyle: shouldShowExpanded ? .continuous : .circular
                )
                .fill(.black)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                appState.followUps.pointerOverIsland = hovering
                if showIdleIndicator {
                    if hovering {
                        hoverTimer?.invalidate()
                        hoverTimer = nil
                    } else {
                        hoverTimer?.invalidate()
                        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
                            Task { @MainActor in
                                withAnimation(NotchAnimation.micro) { idleHovered = false }
                            }
                        }
                    }
                    return
                }
                if case .completionCard = appState.surface {
                    if hovering {
                        appState.completionHasBeenEntered = true
                    } else if appState.completionHasBeenEntered || appState.deferCollapseOnMouseLeave {
                        hoverTimer?.invalidate()
                        hoverTimer = nil
                        appState.deferCollapseOnMouseLeave = false
                        appState.cancelCompletionQueue()
                        withAnimation(NotchAnimation.close) {
                            appState.surface = .collapsed
                        }
                    }
                    return
                }
                if !hovering && !SettingsManager.shared.collapseOnMouseLeave { return }

                isHovered = hovering
                hoverTimer?.invalidate()
                hoverTimer = nil
                if !hovering {
                    hoverTimer = Timer.scheduledTimer(withTimeInterval: NotchHoverInteraction.collapseDelay, repeats: false) { _ in
                        Task { @MainActor in
                            guard !isHovered else { return }
                            withAnimation(NotchAnimation.close) {
                                appState.surface = .collapsed
                            }
                        }
                    }
                }
            }
            .onContinuousHover { phase in
                let atEdge: Bool
                if case .active(let location) = phase {
                    atEdge = NotchHoverInteraction.isAtTopEdge(y: location.y)
                } else {
                    atEdge = false
                }
                defer { pointerAtTopEdge = atEdge }
                guard atEdge, !pointerAtTopEdge else { return }
                openFromTopEdge()
            }
            .offset(x: barOffset)

            Spacer()
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardSpace.recordWindowHeight($0) }
        .environment(cardSpace)
        // The physical notch is always pure black; pin the subtree to Dark Aqua
        // so Apple semantic styles (.primary, .secondary, system fills) resolve
        // consistently even when macOS runs in Light Mode.
        .environment(\.colorScheme, .dark)
    }
}
