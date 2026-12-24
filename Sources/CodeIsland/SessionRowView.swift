import AppKit
import SwiftUI
import CodeIslandCore

// MARK: - Jump feedback helpers

func shouldTriggerJumpFailureFeedback(_ jumpChecks: [Bool]) -> Bool {
    !jumpChecks.contains(true)
}

/// Namespace for the session row's jump animation utilities.
enum JumpAnimationHelper {
    static let shakeSequence = [8, -8, 6, -6, 3, -3, 0]
    static let shakeStepDuration: UInt64 = 35_000_000

    @MainActor
    static func runShake(offset: Binding<CGFloat>) async {
        for value in shakeSequence {
            withAnimation(.easeInOut(duration: 0.035)) {
                offset.wrappedValue = CGFloat(value)
            }
            try? await Task.sleep(nanoseconds: shakeStepDuration)
        }
    }
}

enum JumpValidationOutcome: Equatable {
    case success
    case failed
    case cancelled
}

func evaluateJumpValidation(
    delays: [UInt64],
    isCancelled: () -> Bool = { Task.isCancelled },
    sleep: (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) },
    checkSucceeded: () async -> Bool
) async -> JumpValidationOutcome {
    for delay in delays {
        await sleep(delay)
        if isCancelled() { return .cancelled }
        if await checkSucceeded() { return .success }
    }

    return isCancelled() ? .cancelled : .failed
}

// MARK: - Identity line

/// The row header's git branch next to a long project name.
enum BranchLabelMetrics {
    /// Characters a squeezed branch keeps. The project name outranks it,
    /// and with no floor a long name left the branch an icon and "…".
    static let minimumCharacters = 12

    /// The branch's full width when it is short, else room for
    /// `minimumCharacters` (middle-truncated).
    static func minimumWidth(for label: String, fontSize: CGFloat) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
        let glyph = ("M" as NSString).size(withAttributes: [.font: font]).width
        let full = (label as NSString).size(withAttributes: [.font: font]).width
        return (min(full, glyph * CGFloat(minimumCharacters)) + 1).rounded(.up)
    }
}

private struct SessionIdentityLine: View {
    let session: SessionSnapshot
    let sessionId: String
    let projectFontSize: CGFloat
    let projectColor: Color
    let sessionFontSize: CGFloat
    let sessionColor: Color
    let dividerColor: Color
    @AppStorage(SettingsKey.showGitBranch) private var showGitBranch = SettingsDefaults.showGitBranch
    @AppStorage(SettingsKey.showProjectName) private var showProjectName = SettingsDefaults.showProjectName

    private var displaySessionId: String { session.displaySessionId(sessionId: sessionId) }

    var body: some View {
        // With the status chip beside it the row can run out of room at large
        // text sizes. The short id goes first then: a name read whole beats an
        // id. A name too long either way keeps the id and truncates, as before.
        ViewThatFits(in: .horizontal) {
            line(showsShortId: true)
            line(showsShortId: false)
            line(showsShortId: true)
        }
    }

    private func line(showsShortId: Bool) -> some View {
        let headline = session.headline(showProjectName: showProjectName)
        return HStack(spacing: 4) {
            Text(headline.text)
                .font(.system(size: projectFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(projectColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)

            if showGitBranch, let branch = session.gitBranch {
                let label = session.gitIsWorktree ? "\(branch) ⧉" : branch
                HStack(spacing: 2) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: max(sessionFontSize - 1, 8), weight: .semibold))
                    Text(label)
                        .font(.system(size: sessionFontSize, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(minWidth: BranchLabelMetrics.minimumWidth(for: label, fontSize: sessionFontSize))
                }
                .help(label)
                .foregroundStyle(sessionColor)
                .layoutPriority(1)
            }

            if let sessionLabel = headline.trailingSessionLabel {
                Text("#\(sessionLabel)")
                    .font(.system(size: sessionFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(sessionColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if showsShortId {
                    Text("·")
                        .font(.system(size: sessionFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(dividerColor)

                    Text("#\(shortSessionId(displaySessionId))")
                        .font(.system(size: sessionFontSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(sessionColor)
                        .fixedSize()
                }
            } else if showsShortId {
                Text("#\(shortSessionId(displaySessionId))")
                    .font(.system(size: sessionFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(sessionColor)
                    .fixedSize()
            }
        }
    }
}

// MARK: - Session row

/// One session in the expanded panel: sits directly on the dark panel with
/// zero nested box chrome at rest, highlights with a strictly concentric
/// continuous rounded rectangle on hover or alert, and uses Apple's semantic
/// `.primary` vs `.secondary` hierarchy to separate active work from completed
/// sessions at a glance.
struct SessionRowView: View {
    var appState: AppState
    let sessionId: String
    let session: SessionSnapshot
    var isCompletion: Bool = false
    var density: SessionListDensity = .comfortable
    /// Compact rows: column widths every row shares, so the words line up.
    var compactProjectWidth: CGFloat = 150
    var compactStatusWidth: CGFloat = 64
    var isHovered: Bool = false
    var onHoverChanged: (Bool) -> Void = { _ in }

    @State private var failureShakeOffset: CGFloat = 0
    @State private var jumpValidationTask: Task<Void, Never>?
    @AppStorage(SettingsKey.contentFontSize) private var contentFontSize = SettingsDefaults.contentFontSize
    @AppStorage(SettingsKey.aiMessageLines) private var aiMessageLines = SettingsDefaults.aiMessageLines
    @AppStorage(SettingsKey.showAgentDetails) private var showAgentDetails = SettingsDefaults.showAgentDetails
    @AppStorage(SettingsKey.autoCollapseAfterSessionJump) private var autoCollapseAfterSessionJump = SettingsDefaults.autoCollapseAfterSessionJump
    @AppStorage(SettingsKey.showModelLabel) private var showModelLabel = SettingsDefaults.showModelLabel
    @AppStorage(SettingsKey.showProjectName) private var showProjectName = SettingsDefaults.showProjectName

    private var fontSize: CGFloat { CGFloat(contentFontSize) }
    private var aiLineLimit: Int? { aiMessageLines > 0 ? aiMessageLines : nil }
    /// Cursor is blocked on a question answered inside its own UI (#265) —
    /// a display-only wait with no in-panel answer flow.
    private var showsExternalCursorQuestion: Bool {
        session.status == .waitingQuestion && session.cursorPendingQuestion != nil
    }
    private var cardStatus: SessionCardStatus { SessionCardStatus(session) }
    /// Resting rows (`done` / `idle`) in the multi-session list step down from
    /// `.primary` to `.secondary` so active work stands out at a glance.
    /// Hovering lifts contrast back to `.primary`, and the single completion
    /// pop-up card (`isCompletion`) always renders at full prominence.
    private var isMutedRow: Bool {
        cardStatus.isResting && !isCompletion && !isHovered
    }
    /// The completion card is a full row whatever the density.
    private var isCompactRow: Bool { density == .compact && !isCompletion }
    private var chipFontSize: CGFloat { SessionStatusChip.fontSize(content: fontSize) }

    /// What the row's live line shows: the running tool, or that the model is
    /// thinking. A row waiting on you shows its request instead, so only a
    /// tool that is not already on an approval row appears there.
    private enum LiveRow: Equatable {
        case tool(String)
        case thinking
    }

    private var liveRow: LiveRow? {
        switch cardStatus {
        case .working, .thinking:
            return session.currentTool.map(LiveRow.tool) ?? .thinking
        case .needsYou:
            guard !showsExternalCursorQuestion,
                  let tool = session.currentTool else { return nil }
            return .tool(tool)
        case .done, .idle, .stopped, .error:
            return nil
        }
    }

    var body: some View {
        Group {
            if isCompactRow {
                compactBody
            } else {
                comfortableBody
            }
        }
        .offset(x: failureShakeOffset)
        .contentShape(Rectangle())
        .onTapGesture { handleSessionClick() }
        .onHover { inside in onHoverChanged(inside) }
        .onDisappear {
            jumpValidationTask?.cancel()
            jumpValidationTask = nil
        }
    }

    // MARK: Comfortable row

    private var comfortableBody: some View {
        HStack(alignment: .top, spacing: 10) {
            mascotColumn

            VStack(alignment: .leading, spacing: 5) {
                comfortableHeader

                if showsExternalCursorQuestion {
                    cursorQuestionBlock
                }

                // Session title: first user prompt (hide when detailed mode shows chat history).
                if let prompt = session.lastUserPrompt, session.recentMessages.isEmpty {
                    SessionGlyphLine(kind: .prompt, text: prompt, fontSize: fontSize)
                }

                chatAndLiveRows
            }
        }
        .padding(.horizontal, IslandGeometry.rowHorizontalPadding)
        .padding(.vertical, IslandGeometry.rowVerticalPadding)
        .background(rowBackground)
    }

    /// Character + subagent icons.
    private var mascotColumn: some View {
        VStack(spacing: 3) {
            MascotView(source: session.mascotSource, size: 32)
            if showAgentDetails && !session.subagents.isEmpty {
                let sorted = session.subagents.values.sorted { $0.startTime < $1.startTime }
                let rows = stride(from: 0, to: sorted.count, by: 4).map {
                    Array(sorted[$0..<min($0 + 4, sorted.count)])
                }
                VStack(spacing: 1) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 1) {
                            ForEach(row, id: \.agentId) { sub in
                                MiniAgentIcon(active: sub.status != .idle, size: 8)
                                    .help(subagentTooltipText(sub, showModel: showModelLabel))
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 36)
    }

    /// Status word, project name + optional session label + short ID, tags.
    private var comfortableHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            SessionStatusChip(status: cardStatus, fontSize: chipFontSize)
                .layoutPriority(3)
            SessionIdentityLine(
                session: session,
                sessionId: sessionId,
                projectFontSize: fontSize + 2,
                projectColor: isMutedRow ? .secondary : .primary,
                sessionFontSize: fontSize,
                sessionColor: .secondary,
                dividerColor: Color(nsColor: .tertiaryLabelColor)
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                if let remote = session.remoteDisplayName {
                    SessionTag("@\(remote)", color: .blue, maxWidth: 110)
                        .help("@\(remote)")
                }
                if !session.subagents.isEmpty {
                    SessionTag("+\(session.subagents.count) Sub", color: .purple)
                }
                if session.isYoloMode == true {
                    SessionTag("YOLO", color: .red)
                }
                // Name only: the reasoning effort is still kept on the session
                // (tooltips, subagents), just not spelled out on the row.
                if showModelLabel, let modelName = ModelLabel.displayName(for: session.model) {
                    SessionTag(modelName, maxWidth: 120)
                        .help(session.model ?? modelName)
                }
                SessionTag(timeAgo(session.startTime))
                TerminalBadge(session: session)
            }
        }
    }

    /// Chat history + live status.
    @ViewBuilder
    private var chatAndLiveRows: some View {
        let live = liveRow
        if !session.recentMessages.isEmpty || live != nil {
            VStack(alignment: .leading, spacing: 3) {
                let visibleMessages = SessionCardMessages.visible(session.recentMessages)
                let fullReplyId = CompletionReplyMetrics.fullReplyId(in: visibleMessages, isCompletionCard: isCompletion)
                ForEach(visibleMessages) { msg in
                    ChatMessageRow(
                        text: msg.text,
                        isUser: msg.isUser,
                        fontSize: fontSize,
                        aiLineLimit: aiLineLimit,
                        isCompletionReply: msg.id == fullReplyId,
                        pinsHeight: isCompletion,
                        isMuted: isMutedRow
                    )
                }

                if let live {
                    liveRowView(live)
                }
            }
        }
    }

    @ViewBuilder
    private func liveRowView(_ row: LiveRow) -> some View {
        switch row {
        case .tool(let tool):
            HStack(alignment: .center, spacing: 6) {
                SessionToolChip(tool: tool, color: cardStatus.color, fontSize: fontSize)
                if let detail = session.toolDescription, !detail.isEmpty {
                    MorphText(
                        text: detail,
                        font: .system(size: fontSize, design: .monospaced),
                        color: .secondary,
                        streamsRapidly: SessionSnapshot.rapidStreamingSources
                            .contains(session.source)
                    )
                    .truncationMode(.tail)
                }
            }
        case .thinking:
            TypingIndicator(fontSize: fontSize, label: L10n.shared["typing_thinking"])
        }
    }

    // MARK: Requests

    /// Cursor asked a question in its own UI (#265). There is no hook
    /// channel to answer from here, so show the question plus a hint
    /// instead of an endless "thinking" indicator.
    private var cursorQuestionBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let question = session.cursorPendingQuestion, !question.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Text("?")
                        .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                        .foregroundStyle(SessionCardStatus.needsYou.color)
                    Text(question)
                        .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            Text(L10n.shared["cursor_question_answer_hint"])
                .font(.system(size: max(10, fontSize - 1), design: .monospaced))
                .foregroundStyle(SessionCardStatus.needsYou.color)
        }
    }

    // MARK: Compact row

    /// Opens up under the row only for a session that needs you, and only
    /// when there is something to show there.
    private var compactExpands: Bool {
        guard cardStatus == .needsYou else { return false }
        return showsExternalCursorQuestion || session.currentTool != nil
    }

    private var compactBody: some View {
        let status = cardStatus
        let expands = compactExpands
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                MascotView(source: session.mascotSource, size: 18)
                    .frame(width: 22)
                Text(session.headline(showProjectName: showProjectName).text)
                    .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(isMutedRow ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: compactProjectWidth, alignment: .leading)
                Text(status.label)
                    .font(.system(size: CompactSessionRowMetrics.statusFontSize(fontSize), weight: .bold, design: .monospaced))
                    .foregroundStyle(status.color)
                    .lineLimit(1)
                    .frame(width: compactStatusWidth, alignment: .leading)
                compactActivity
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: CompactSessionRowMetrics.rowHeight)

            if expands {
                VStack(alignment: .leading, spacing: 5) {
                    compactRequest
                }
                // Under the project name, clear of the mascot column.
                .padding(.leading, 30)
                .padding(.bottom, 8)
            }
        }
        .padding(.horizontal, IslandGeometry.compactHorizontalPadding)
        .background(rowBackground)
        .help(compactTooltip)
    }

    /// One line. A session that needs you shows its prompt here and its
    /// request below; a working one its tool; a resting one its reply, or
    /// failing that its prompt.
    @ViewBuilder
    private var compactActivity: some View {
        if cardStatus == .needsYou {
            if let prompt = session.lastUserPrompt {
                SessionGlyphLine(kind: .prompt, text: prompt, fontSize: max(10, fontSize - 1))
            }
        } else if case .tool(let tool)? = liveRow {
            HStack(spacing: 6) {
                SessionToolChip(tool: tool, color: cardStatus.color, fontSize: fontSize)
                if let detail = session.toolDescription, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: max(10, fontSize - 1), design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } else if cardStatus == .working || cardStatus == .thinking {
            if let prompt = session.lastUserPrompt {
                SessionGlyphLine(kind: .prompt, text: prompt, fontSize: max(10, fontSize - 1))
            } else if liveRow == .thinking {
                TypingIndicator(fontSize: max(10, fontSize - 1), label: L10n.shared["typing_thinking"])
            }
        } else if let reply = session.lastAssistantMessage {
            SessionGlyphLine(kind: .reply, text: reply, fontSize: max(10, fontSize - 1), isMuted: isMutedRow)
        } else if let prompt = session.lastUserPrompt {
            SessionGlyphLine(kind: .prompt, text: prompt, fontSize: max(10, fontSize - 1))
        }
    }

    @ViewBuilder
    private var compactRequest: some View {
        if showsExternalCursorQuestion {
            cursorQuestionBlock
        } else if let tool = session.currentTool {
            HStack(spacing: 6) {
                SessionToolChip(tool: tool, color: SessionCardStatus.needsYou.color, fontSize: fontSize)
                if let detail = session.toolDescription, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: fontSize, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    /// The row keeps one line; the hover shows who it is and the latest reply.
    private var compactTooltip: String {
        CompactSessionRowMetrics.tooltip(
            name: session.headline(showProjectName: showProjectName).text,
            latest: session.lastAssistantMessage.map(stripDirectives)
                ?? session.lastUserPrompt
        )
    }

    // MARK: Shared row surface & click jump

    private var hasAlertRail: Bool {
        cardStatus.railColor != .clear
    }

    /// Concentric continuous highlight surface: invisible at rest (pure macOS
    /// inset list), lifts to `.systemFill` on hover, and tints subtly with a
    /// leading edge rail for alert states (`needsYou`, `stopped`, `error`).
    private var rowBackground: some View {
        let shape = RoundedRectangle(cornerRadius: IslandGeometry.rowCornerRadius, style: .continuous)
        return ZStack(alignment: .leading) {
            if isHovered {
                shape.fill(Color(nsColor: .systemFill))
            } else if hasAlertRail {
                shape.fill(cardStatus.color.quinary)
            }
            if hasAlertRail {
                Rectangle()
                    .fill(cardStatus.railColor)
                    .frame(width: 3)
            }
        }
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private func handleSessionClick() {
        TerminalActivator.activate(session: session, sessionId: sessionId)

        guard autoCollapseAfterSessionJump, session.canJumpFromNotch else { return }

        jumpValidationTask?.cancel()
        jumpValidationTask = Task {
            let delays: [UInt64] = [120_000_000, 320_000_000, 640_000_000]
            let outcome = await evaluateJumpValidation(
                delays: delays,
                checkSucceeded: { await checkJumpSucceeded() }
            )

            switch outcome {
            case .success:
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    switch appState.surface {
                    case .sessionList, .completionCard:
                        withAnimation(NotchAnimation.close) {
                            appState.surface = .collapsed
                        }
                    default:
                        break
                    }
                }
            case .failed:
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    SoundManager.shared.preview("8bit_error")
                }
                guard !Task.isCancelled else { return }
                await runJumpFailureShakeAnimation()
            case .cancelled:
                return
            }
        }
    }

    private func checkJumpSucceeded() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let succeeded = TerminalVisibilityDetector.isSessionTabVisible(session)
                    || TerminalVisibilityDetector.isTerminalFrontmostForSession(session)
                continuation.resume(returning: succeeded)
            }
        }
    }

    @MainActor
    private func runJumpFailureShakeAnimation() async {
        await JumpAnimationHelper.runShake(offset: $failureShakeOffset)
    }

    private func timeAgo(_ date: Date) -> String {
        let seconds = Int(-date.timeIntervalSinceNow)
        if seconds < 60 { return "<1m" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }
}

// MARK: - Session row subviews

/// The exchange a row shows: your last prompt and the newest reply to it.
/// Replies before that prompt answered something no longer on the row, and
/// the agent's in-between notes are superseded by its latest one.
enum SessionCardMessages {
    static func visible(_ messages: [ChatMessage]) -> [ChatMessage] {
        guard let promptIndex = messages.lastIndex(where: \.isUser) else {
            return messages.last.map { [$0] } ?? []
        }
        let prompt = messages[promptIndex]
        guard let reply = messages[(promptIndex + 1)...].last else { return [prompt] }
        return [prompt, reply]
    }
}

/// The row's status word: inverted solid `.primary` pill for active states,
/// borderless `.secondary` grey text for resting states, and tinted semantic
/// pills for alerts (`needsYou`, `stopped`, `error`).
/// Also drawn by the Appearance settings preview.
struct SessionStatusChip: View {
    let status: SessionCardStatus
    let fontSize: CGFloat

    /// The word stays small at large text sizes — the header row has the
    /// project, branch and tags to fit too.
    static func fontSize(content: CGFloat) -> CGFloat {
        min(10, max(9, content - 2))
    }

    private var foreground: AnyShapeStyle {
        status.isActive ? AnyShapeStyle(.black) : AnyShapeStyle(status.color)
    }

    private var pillFill: AnyShapeStyle {
        if status.isActive { return AnyShapeStyle(.primary) }
        if status.isResting { return AnyShapeStyle(.clear) }
        return AnyShapeStyle(status.color.quaternary)
    }

    var body: some View {
        Text(status.label)
            .font(.system(size: fontSize, weight: .bold, design: .monospaced))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, status.isResting ? 0 : 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(pillFill)
            )
    }
}

/// `▸ Bash` — the running (or requested) tool, set apart from the chat lines.
struct SessionToolChip: View {
    let tool: String
    let color: Color
    let fontSize: CGFloat

    private var pillFill: AnyShapeStyle {
        color == .primary
            ? AnyShapeStyle(Color(nsColor: .systemFill))
            : AnyShapeStyle(color.quaternary)
    }

    var body: some View {
        Text("▸ \(ToolNameDisplay.compact(tool))")
            .font(.system(size: max(9, fontSize - 1), weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(pillFill)
            )
            // VoiceOver would read the triangle's Unicode name.
            .accessibilityLabel(String(format: L10n.shared["session_a11y_running_tool"], ToolNameDisplay.compact(tool)))
    }
}

/// The glyphs that tell chat lines apart: `›` your prompt, `●` the agent's
/// reply. Each sits in a box one monospaced character wide, so the text after
/// it starts at the same x whatever the glyph.
enum SessionGlyph {
    static let prompt = "›"
    static let reply = "●"
    static let promptColor = Color.secondary
    static let replyColor = Color.orange
    /// Your own words, a step quieter than the agent's.
    static let promptTextColor = Color.secondary
    /// The dot is drawn smaller than a letter, but laid out at full size so
    /// it centres on the first line.
    static let replyScale: CGFloat = 0.72

    /// One monospaced character: the glyph column's width.
    static func columnWidth(_ fontSize: CGFloat) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        return ("M" as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    /// What VoiceOver says for each glyph instead of its Unicode name.
    static var promptSpoken: String { L10n.shared["session_a11y_prompt"] }
    static var replySpoken: String { L10n.shared["session_a11y_reply"] }
}

/// One line led by a glyph — the prompt line on a full row, and the latest
/// activity on a compact row.
private struct SessionGlyphLine: View {
    enum Kind { case prompt, reply }
    let kind: Kind
    let text: String
    let fontSize: CGFloat
    var isMuted: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            glyph
            switch kind {
            case .prompt:
                Text(ChatMessageTextFormatter.literalText(text))
                    .font(.system(size: fontSize, design: .monospaced))
                    .foregroundStyle(SessionGlyph.promptTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            case .reply:
                AssistantReplyText(text: stripDirectives(text), fontSize: fontSize, lineLimit: 1)
                    .environment(\.islandMarkdownMuted, isMuted)
            }
        }
    }

    private var glyph: some View {
        let font = Font.system(size: fontSize, weight: .bold, design: .monospaced)
        return Group {
            switch kind {
            case .prompt:
                Text(SessionGlyph.prompt).font(font).foregroundStyle(SessionGlyph.promptColor)
                    .accessibilityLabel(SessionGlyph.promptSpoken)
            case .reply:
                Text(SessionGlyph.reply).font(font).foregroundStyle(isMuted ? .secondary : SessionGlyph.replyColor)
                    .scaleEffect(SessionGlyph.replyScale)
                    .accessibilityLabel(SessionGlyph.replySpoken)
            }
        }
        .frame(width: SessionGlyph.columnWidth(fontSize))
    }
}

/// Separate view so SwiftUI skips body re-evaluation when only unrelated parent
/// state changes (#52 perf).
private struct ChatMessageRow: View, Equatable {
    let text: String
    let isUser: Bool
    let fontSize: CGFloat
    let aiLineLimit: Int?
    var isCompletionReply = false
    var pinsHeight = false
    var isMuted = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.isUser == rhs.isUser
        && lhs.fontSize == rhs.fontSize && lhs.aiLineLimit == rhs.aiLineLimit
        && lhs.isCompletionReply == rhs.isCompletionReply && lhs.pinsHeight == rhs.pinsHeight
        && lhs.isMuted == rhs.isMuted
    }

    var body: some View {
        if isUser {
            HStack(alignment: .top, spacing: 5) {
                Text(SessionGlyph.prompt)
                    .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(SessionGlyph.promptColor)
                    .frame(width: SessionGlyph.columnWidth(fontSize))
                    .accessibilityLabel(SessionGlyph.promptSpoken)
                Text(ChatMessageTextFormatter.literalText(text))
                    .font(.system(size: fontSize, design: .monospaced))
                    .foregroundStyle(SessionGlyph.promptTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            HStack(alignment: .top, spacing: 5) {
                Text(SessionGlyph.reply)
                    .font(.system(size: fontSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(isMuted ? .secondary : SessionGlyph.replyColor)
                    .scaleEffect(SessionGlyph.replyScale)
                    .frame(width: SessionGlyph.columnWidth(fontSize))
                    .accessibilityLabel(SessionGlyph.replySpoken)
                AssistantReplyText(
                    text: stripDirectives(text),
                    fontSize: fontSize,
                    lineLimit: aiLineLimit,
                    isCompletionReply: isCompletionReply
                )
                .environment(\.islandMarkdownMuted, isMuted)
                .fixedSize(horizontal: false, vertical: pinsHeight && !isCompletionReply)
            }
        }
    }
}

// MARK: - Tags & terminal badge

private struct SessionTag: View {
    let text: String
    var color: Color = .secondary
    var maxWidth: CGFloat?

    static let fontSize: CGFloat = 9.5

    init(_ text: String, color: Color = .secondary, maxWidth: CGFloat? = nil) {
        self.text = text
        self.color = color
        self.maxWidth = maxWidth
    }

    private var fill: AnyShapeStyle {
        color == .secondary
            ? AnyShapeStyle(Color(nsColor: .tertiarySystemFill))
            : AnyShapeStyle(color.quaternary)
    }

    var body: some View {
        Text(text)
            .font(.system(size: Self.fontSize, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .hugWidth(of: text, fontSize: Self.fontSize, upTo: maxWidth.map { $0 - 12 })
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(fill)
            )
    }
}

/// Terminal icon + name badge (display only, not a button).
private struct TerminalBadge: View {
    let session: SessionSnapshot

    static let labelMaxWidth: CGFloat = 96

    private static let sourceBundleIds: [String: String] = [
        "cursor": "com.todesktop.230313mzl4w4u92",
        "trae": "com.trae.app",
        "traecn": "cn.trae.app",
        "qoder": "com.qoder.ide",
        "droid": "com.factory.app",
        "codebuddy": "com.tencent.codebuddy",
        "codybuddycn": "com.tencent.codebuddy.cn",
        "stepfun": "com.stepfun.app",
        "codex": "com.openai.codex",
        "opencode": "ai.opencode.desktop",
        "aiwork": "com.alipay.dtcoder.ide",
        "aiwork-cli": "com.alipay.dtcoder.ide",
    ]
    private static var termIconCache: [String: NSImage] = [:]

    private var termIcon: NSImage? {
        if session.isCLIHostedInForeignApp,
           let src = SessionSnapshot.normalizedSupportedSource(session.source),
           let icon = cliIcon(source: src, size: 13) {
            return icon
        }
        let bid = session.termBundleId ?? Self.sourceBundleIds[session.mascotSource]
        guard let bid else { return nil }
        if let cached = Self.termIconCache[bid] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        Self.termIconCache[bid] = icon
        return icon
    }

    private var badgeLabel: String? { session.terminalBadgeLabel }
    private let remoteColor: Color = .mint

    @ViewBuilder
    private func multiplexerChip(fg: Color, bg: AnyShapeStyle) -> some View {
        if let mux = session.multiplexerLabel {
            Text(mux)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(fg)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }

    @ViewBuilder
    private func hostHarnessChip(fg: Color, bg: AnyShapeStyle) -> some View {
        if let harness = session.hostHarnessLabel {
            Text(harness)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(fg)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .help(String(format: L10n.shared["hosted_by_harness_hint"], harness))
        }
    }

    var body: some View {
        Group {
            if session.isRemote {
                HStack(spacing: 4) {
                    Image(systemName: "network")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(remoteColor)
                    if let term = session.terminalName {
                        Text(term)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(remoteColor)
                            .lineLimit(1)
                            .hugWidth(of: term, fontSize: 9.5, upTo: Self.labelMaxWidth)
                    }
                    multiplexerChip(fg: remoteColor, bg: AnyShapeStyle(remoteColor.quaternary))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(remoteColor.quinary)
                )
            } else {
                HStack(spacing: 3) {
                    if let icon = termIcon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 13, height: 13)
                            .help(badgeLabel ?? "")
                            .accessibilityLabel(badgeLabel ?? "")
                    } else if let term = badgeLabel {
                        Text(term)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .hugWidth(of: term, fontSize: 9.5, upTo: Self.labelMaxWidth)
                    }
                    multiplexerChip(fg: .secondary, bg: AnyShapeStyle(Color(nsColor: .systemFill)))
                    hostHarnessChip(fg: .secondary, bg: AnyShapeStyle(Color(nsColor: .systemFill)))
                }
            }
        }
    }
}

private extension View {
    /// Monospaced label that hugs its text up to `cap` and truncates below
    /// that only when its row runs out of room. `.frame(maxWidth:)` alone
    /// would stretch a short label to the cap.
    @ViewBuilder
    func hugWidth(of text: String, fontSize: CGFloat, upTo cap: CGFloat?) -> some View {
        if let cap {
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
            let width = min(((text as NSString).size(withAttributes: [.font: font]).width + 1).rounded(.up), cap)
            frame(minWidth: 0, idealWidth: width, maxWidth: width, alignment: .leading)
        } else {
            self
        }
    }
}
