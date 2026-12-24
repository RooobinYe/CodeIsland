import AppKit
import SwiftUI
import CodeIslandCore

// MARK: - Compact right wing (notch-level bar)

/// Right side of the notch bar: status indicators and `active/total` session
/// count when collapsed, or header controls when expanded.
struct CompactRightWing: View {
    var appState: AppState
    let expanded: Bool
    let hasNotch: Bool
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(SettingsKey.soundEnabled) private var soundEnabled = SettingsDefaults.soundEnabled
    @AppStorage(SettingsKey.quietHoursEnabled) private var quietHoursEnabled = SettingsDefaults.quietHoursEnabled
    @AppStorage(SettingsKey.quietHoursStart) private var quietHoursStart = SettingsDefaults.quietHoursStart
    @AppStorage(SettingsKey.quietHoursEnd) private var quietHoursEnd = SettingsDefaults.quietHoursEnd
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Re-evaluated on every re-render; the compact bar redraws often enough
    /// that the moon appears/disappears close to the window edges.
    private var inQuietHours: Bool {
        guard soundEnabled, quietHoursEnabled else { return false }
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return SoundManager.isInQuietHours(
            minutesSinceMidnight: (c.hour ?? 0) * 60 + (c.minute ?? 0),
            start: quietHoursStart,
            end: quietHoursEnd
        )
    }

    var body: some View {
        HStack(spacing: 6) {
            if expanded {
                ExpandedHeaderControls(soundEnabled: $soundEnabled)
            } else {
                // Quiet hours active — explains why event sounds are silent.
                if inQuietHours {
                    Image(systemName: "moon.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .help(l10n["quiet_hours"])
                }

                // Glance completion dot — an agent finished while collapsed;
                // cleared as soon as the panel expands.
                if appState.glanceCompletionActive {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                }

                if appState.followUps.hintActive {
                    // Follow-up reminder fired while collapsed: badge the bell and
                    // bounce it on each reminder, until the island is opened or
                    // the item resolves.
                    Image(systemName: "bell.badge.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.orange)
                        .symbolEffect(.bounce, value: appState.followUps.hintPulse)
                        .help(l10n["follow_up_hint"])
                } else if appState.status == .waitingApproval || appState.status == .waitingQuestion {
                    // A session is blocked on the user.
                    Image(systemName: "bell.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.orange)
                        .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                }

                // Session count: active / total
                HStack(spacing: 1) {
                    let active = appState.activeSessionCount
                    let total = appState.totalSessionCount
                    if active > 0 {
                        Text("\(active)")
                            .foregroundStyle(.white)
                        Text("/")
                            .foregroundStyle(.tertiary)
                    }
                    Text("\(total)")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13, weight: .bold, design: .monospaced))
            }
        }
        .padding(.trailing, 6)
        // Its natural width, reported so the collapsed bar can make room for
        // it clear of the notch (CompactRightWingLayout).
        .fixedSize(horizontal: true, vertical: false)
        .background(GeometryReader { geo in
            Color.clear.preference(key: CompactRightWingWidthKey.self, value: expanded ? 0 : geo.size.width)
        })
    }
}

// MARK: - Header controls

struct NotchIconButton: View {
    let icon: String
    var tint: Color = .primary
    var tooltip: String? = nil
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The drawn circle, and the hit target around it.
    static let circleSize: CGFloat = 22
    static let hitSize: CGFloat = 24

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering ? AnyShapeStyle(tint) : AnyShapeStyle(tint.secondary))
                .frame(width: Self.circleSize, height: Self.circleSize)
                .background(
                    Circle()
                        .fill(hovering ? AnyShapeStyle(tint.tertiary) : AnyShapeStyle(tint.quaternary))
                )
                .scaleEffect(hovering && !reduceMotion ? 1.1 : 1.0)
                .frame(width: Self.hitSize, height: Self.hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(NotchAnimation.micro) { hovering = h } }
        .help(tooltip ?? "")
        // Icon-only: VoiceOver would otherwise read the symbol name
        // ("gearshape"), in English, instead of what the button does.
        .accessibilityLabel(tooltip ?? icon)
    }
}

/// The expanded header's buttons: sound, Settings, and Quit, which asks once.
private struct ExpandedHeaderControls: View {
    @Binding var soundEnabled: Bool
    @StateObject private var quit = QuitConfirmation()
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 4pt between 24pt hit targets keeps the 6pt gap between the circles.
        HStack(spacing: 4) {
            NotchIconButton(icon: soundEnabled ? "speaker.wave.2" : "speaker.slash", tooltip: soundEnabled ? l10n["mute"] : l10n["enable_sound_tooltip"]) {
                soundEnabled.toggle()
            }
            NotchIconButton(icon: "gearshape", tooltip: l10n["settings"]) {
                SettingsWindowController.shared.show()
            }
            QuitConfirmButton(confirmation: quit)
        }
        // The pill is wider than the icon: the other buttons slide over to
        // make room, or with Reduce Motion simply move.
        .animation(reduceMotion ? nil : NotchAnimation.micro, value: quit.isArmed)
    }
}

/// The power button, which asks once (QuitConfirmation): the first click
/// turns it into a red "QUIT?" pill, a second click within three seconds
/// quits. The pill grows to the left, so the pointer that armed it stays on
/// it; leaving it reverts the button. The row it sits in owns the
/// confirmation, so it can animate (and make room for) the wider pill.
struct QuitConfirmButton: View {
    @ObservedObject var confirmation: QuitConfirmation
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    static let tint: Color = .red
    static let pillText: Color = .red
    static let pillFontSize: CGFloat = 10
    static let pillPadding: CGFloat = 7

    /// The armed pill's width for its (localized) text — kept short enough
    /// to fit beside the notch (see PanelChromeTests).
    static func pillWidth(for text: String) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: pillFontSize, weight: .bold)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + pillPadding * 2
    }

    init(confirmation: QuitConfirmation) {
        self.confirmation = confirmation
    }

    var body: some View {
        let armed = confirmation.isArmed
        Button {
            confirmation.press()
        } label: {
            ZStack(alignment: .trailing) {
                if armed {
                    Text(l10n["quit_confirm"])
                        .font(.system(size: Self.pillFontSize, weight: .bold, design: .monospaced))
                        .foregroundStyle(Self.pillText)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, Self.pillPadding)
                        .frame(height: NotchIconButton.circleSize)
                        .background(Capsule().fill(hovering ? AnyShapeStyle(Self.tint.tertiary) : AnyShapeStyle(Self.tint.quaternary)))
                        .transition(.opacity)
                } else {
                    Image(systemName: "power")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hovering ? AnyShapeStyle(Self.tint) : AnyShapeStyle(Self.tint.secondary))
                        .frame(width: NotchIconButton.circleSize, height: NotchIconButton.circleSize)
                        .background(Circle().fill(hovering ? AnyShapeStyle(Self.tint.tertiary) : AnyShapeStyle(Self.tint.quaternary)))
                        .scaleEffect(hovering && !reduceMotion ? 1.1 : 1.0)
                        .transition(.opacity)
                }
            }
            .frame(minWidth: NotchIconButton.hitSize, minHeight: NotchIconButton.hitSize, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(NotchAnimation.micro) { hovering = h }
            if !h { confirmation.cancel() }
        }
        .onDisappear { confirmation.cancel() }
        .onChange(of: armed) { _, isArmed in
            // The label changes under VoiceOver's cursor without being read.
            if isArmed { AccessibilityNotification.Announcement(l10n["quit_confirm_hint"]).post() }
        }
        .help(armed ? l10n["quit_confirm_hint"] : l10n["quit"])
        .accessibilityLabel(armed ? l10n["quit_confirm_hint"] : l10n["quit"])
    }
}

// MARK: - Idle Indicator Bar

/// The hovered idle bar's right side: the "0" count and the three header
/// buttons, or — while Quit is armed — the two buttons and the pill.
enum IdleIndicatorLayout {
    static let countFontSize: CGFloat = 13
    static let countSpacing: CGFloat = 8
    static let buttonSpacing: CGFloat = 4
    static let trailingPadding: CGFloat = 6

    /// Wide enough for either state, so arming Quit doesn't resize the bar.
    static func hoveredWidth(quitText: String) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: countFontSize, weight: .bold)
        let count = ("0" as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let soundAndSettings = 2 * NotchIconButton.hitSize + 2 * buttonSpacing
        let unarmed = count + countSpacing + NotchIconButton.hitSize
        let armed = QuitConfirmButton.pillWidth(for: quitText)
        return soundAndSettings + Swift.max(unarmed, armed) + trailingPadding
    }
}

struct IdleIndicatorBar: View {
    let notchW: CGFloat
    let notchHeight: CGFloat
    let hasNotch: Bool
    let hovered: Bool
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(SettingsKey.soundEnabled) private var soundEnabled = SettingsDefaults.soundEnabled
    @StateObject private var quit = QuitConfirmation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: hasNotch ? CompactRightWingLayout.leadingLip + notchW : 0)

            // Right: expanded shows text + buttons, collapsed shows nothing.
            if hovered {
                HStack(spacing: IdleIndicatorLayout.countSpacing) {
                    // Gives way to the quit pill: the hovered bar is only as
                    // wide as the wider of the two (IdleIndicatorLayout).
                    if !quit.isArmed {
                        Text("0")
                            .font(.system(size: IdleIndicatorLayout.countFontSize, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: IdleIndicatorLayout.buttonSpacing) {
                        NotchIconButton(icon: soundEnabled ? "speaker.wave.2" : "speaker.slash", tooltip: soundEnabled ? l10n["mute"] : l10n["enable_sound_tooltip"]) {
                            soundEnabled.toggle()
                        }
                        NotchIconButton(icon: "gearshape", tooltip: l10n["settings"]) {
                            SettingsWindowController.shared.show()
                        }
                        QuitConfirmButton(confirmation: quit)
                    }
                }
                .padding(.trailing, IdleIndicatorLayout.trailingPadding)
                .fixedSize()
                .transition(.opacity)
            }
        }
        .frame(height: notchHeight)
        .animation(NotchAnimation.micro, value: hovered)
        // The buttons go with the hover, and an armed pill with them
        // (QuitConfirmButton cancels when it disappears).
        .animation(reduceMotion ? nil : NotchAnimation.micro, value: quit.isArmed)
    }
}
