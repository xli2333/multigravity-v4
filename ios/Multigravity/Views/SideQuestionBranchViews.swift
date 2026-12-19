import SwiftUI


// MARK: - /btw Side Question Branch UI Components

enum CompactMarkdownPreviewRenderer {
    private static let hrRegex = try! NSRegularExpression(pattern: #"^([-*_]\s*){3,}$"#)
    private static let tableSepRegex = try! NSRegularExpression(pattern: #"^\|?[\s:]*-{3,}[\s:]*(?:\|[\s:]*-{3,}[\s:]*)+\|?$"#)
    private static let quoteRegex = try! NSRegularExpression(pattern: #"^(?:>\s*)+"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^#{1,6}\s+"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^[-*+]\s+"#)
    private static let imageRegex = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)
    private static let htmlBrRegex = try! NSRegularExpression(pattern: #"(?i)<br\s*/?>"#)
    private static let inlineFenceRegex = try! NSRegularExpression(pattern: #"(?:^|\s)(?:```|~~~)[A-Za-z0-9_-]*(?=\s|$)"#)
    private static let brokenImgRegex = try! NSRegularExpression(pattern: #"!\[[^\]]*(?:\]\([^)]*)?$"#)
    private static let brokenLinkRegex = try! NSRegularExpression(pattern: #"\[([^\[\]]+)\]\([^\)]*$"#)
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)

    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let unified = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleanedLines: [String] = []
        for line in unified.split(separator: "\n", omittingEmptySubsequences: true) {
            var t = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty || t.hasPrefix("```") || t.hasPrefix("~~~") { continue }
            if matches(hrRegex, t) || matches(tableSepRegex, t) { continue }
            t = replace(quoteRegex, in: t, with: "").trimmingCharacters(in: .whitespaces)
            t = replace(headingRegex, in: t, with: "")
            t = replace(bulletRegex, in: t, with: "• ")
            if t.hasPrefix("|") && t.hasSuffix("|") && t.filter({ $0 == "|" }).count >= 2 {
                let inner = t.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                t = inner.split(separator: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
            }
            t = replace(imageRegex, in: t, with: "$1")
            t = replace(htmlBrRegex, in: t, with: " ")
            t = replace(inlineFenceRegex, in: t, with: " ")
            t = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                cleanedLines.append(t)
            }
        }
        guard !cleanedLines.isEmpty else { return "" }
        let flat = replace(whitespaceRegex, in: cleanedLines.joined(separator: " "), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return repairTruncatedInlineMarkdown(flat)
    }

    static func attributed(_ raw: String, fontSize: CGFloat) -> AttributedString {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return AttributedString() }
        let processed = MathSymbolProcessor.process(normalized)
        var attr = MarkdownContentView.renderInlineMarkdown(processed, size: fontSize, enableInlineCopyLinks: false)
        // Strip interactive link attributes so tapping anywhere on the compact card opens the branch.
        let linkRanges = attr.runs.compactMap { $0.link != nil ? $0.range : nil }
        for range in linkRanges {
            attr[range].link = nil
        }
        return attr
    }

    private static func repairTruncatedInlineMarkdown(_ text: String) -> String {
        var suffix = ""
        var body = text
        if body.hasSuffix("…") {
            suffix = "…"
            body.removeLast()
        } else if body.hasSuffix("...") {
            suffix = "..."
            body.removeLast(3)
        }

        body = replace(brokenImgRegex, in: body, with: "")
        body = replace(brokenLinkRegex, in: body, with: "$1")

        // Balance an unclosed trailing inline code backtick.
        var chars = Array(body)
        var inCode = false
        var lastBacktick = -1
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "`" {
                inCode.toggle()
                if inCode { lastBacktick = i }
            }
            i += 1
        }
        if inCode && lastBacktick >= 0 {
            let after = String(chars[(lastBacktick + 1)...]).trimmingCharacters(in: .whitespaces)
            if after.isEmpty {
                body = String(chars[..<lastBacktick]).trimmingCharacters(in: .whitespaces)
            } else {
                body = body.trimmingCharacters(in: .whitespaces) + "`"
            }
        }

        // Balance unclosed ***, **, ~~, * outside code spans.
        chars = Array(body)
        var stack: [(delim: String, pos: Int)] = []
        inCode = false
        i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                i += 2
                continue
            }
            if chars[i] == "`" {
                inCode.toggle()
                i += 1
                continue
            }
            if inCode {
                i += 1
                continue
            }
            if i + 2 < chars.count && chars[i] == "*" && chars[i + 1] == "*" && chars[i + 2] == "*" {
                if stack.last?.delim == "***" {
                    stack.removeLast()
                } else {
                    stack.append(("***", i))
                }
                i += 3
                continue
            }
            if i + 1 < chars.count && chars[i] == "*" && chars[i + 1] == "*" {
                if stack.last?.delim == "**" {
                    stack.removeLast()
                } else if stack.last?.delim == "***" {
                    stack[stack.count - 1].delim = "*"
                } else {
                    stack.append(("**", i))
                }
                i += 2
                continue
            }
            if i + 1 < chars.count && chars[i] == "~" && chars[i + 1] == "~" {
                if stack.last?.delim == "~~" {
                    stack.removeLast()
                } else {
                    stack.append(("~~", i))
                }
                i += 2
                continue
            }
            if chars[i] == "*" {
                let prevSpace = (i == 0 || chars[i - 1].isWhitespace)
                let nextSpace = (i + 1 >= chars.count || chars[i + 1].isWhitespace)
                if !(prevSpace && nextSpace) {
                    if stack.last?.delim == "*" {
                        stack.removeLast()
                    } else if stack.last?.delim == "***" {
                        stack[stack.count - 1].delim = "**"
                    } else {
                        stack.append(("*", i))
                    }
                }
            }
            i += 1
        }

        while let top = stack.popLast() {
            let curChars = Array(body)
            let afterIdx = top.pos + top.delim.count
            if afterIdx <= curChars.count && String(curChars[afterIdx...]).trimmingCharacters(in: .whitespaces).isEmpty {
                body = String(curChars[..<top.pos]).trimmingCharacters(in: .whitespaces)
            } else {
                body = body.trimmingCharacters(in: .whitespaces) + top.delim
            }
        }

        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? "" : body + suffix
    }

    private static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return regex.firstMatch(in: s, range: range) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in s: String, with template: String) -> String {
        let range = NSRange(s.startIndex..<s.endIndex, in: s)
        return regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }
}

/// 挂在父会话源消息卡片正下方的紧凑旁路分支子卡片（点击直接进入完整分支会话）。
public struct SideQuestionInlineCardsSection: View {
    public let items: [SideQuestionCardItem]
    public let onOpen: (String) -> Void

    public init(items: [SideQuestionCardItem], onOpen: @escaping (String) -> Void) {
        self.items = items
        self.onOpen = onOpen
    }

    public var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpen(item.cascadeId)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Rectangle()
                                .fill(Color.indigo.opacity(0.45))
                                .frame(width: 2.5)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Image(systemName: "questionmark.bubble")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.indigo)
                                    Text("旁路提问")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundColor(.indigo)
                                    Text("·")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(.secondary)
                                    Text(item.displayTitle)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if item.isRunning {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.indigo)
                                    } else if item.isError {
                                        Circle()
                                            .fill(Color.red)
                                            .frame(width: 6, height: 6)
                                    } else {
                                        Circle()
                                            .fill(Color.indigo.opacity(0.65))
                                            .frame(width: 6, height: 6)
                                    }
                                    Image(systemName: "chevron.right").flipsForRightToLeftLayoutDirection(true)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundColor(.secondary.opacity(0.75))
                                }

                                if let preview = item.answerPreview?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !preview.isEmpty {
                                    Text(CompactMarkdownPreviewRenderer.attributed(preview, fontSize: 12))
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                } else if item.isRunning {
                                    Text("正在独立生成回复...")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.indigo.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.indigo.opacity(0.20), lineWidth: 0.8)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 16)
            .padding(.top, 2)
            .padding(.bottom, 4)
        }
    }
}

/// 旁路分支会话顶部的来源与共享前文折叠横幅。
public struct BranchOriginBannerView: View {
    public let origin: SideQuestionOrigin
    public let hiddenCount: Int
    public let isExpanded: Bool
    public let isRunning: Bool
    public let isPromoting: Bool
    public let onToggleExpand: () -> Void
    public let onReturnToParent: () -> Void
    public let onPromoteToStandalone: (() -> Void)?

    public init(
        origin: SideQuestionOrigin,
        hiddenCount: Int,
        isExpanded: Bool,
        isRunning: Bool = false,
        isPromoting: Bool = false,
        onToggleExpand: @escaping () -> Void,
        onReturnToParent: @escaping () -> Void,
        onPromoteToStandalone: (() -> Void)? = nil
    ) {
        self.origin = origin
        self.hiddenCount = hiddenCount
        self.isExpanded = isExpanded
        self.isRunning = isRunning
        self.isPromoting = isPromoting
        self.onToggleExpand = onToggleExpand
        self.onReturnToParent = onReturnToParent
        self.onPromoteToStandalone = onPromoteToStandalone
    }

    private var originLabel: String {
        let title = origin.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !origin.isSideQuestion {
            if !title.isEmpty {
                return String(localized: "分叉自「\(title)」")
            }
            return String(localized: "分叉自原会话")
        }
        if !title.isEmpty, let turn = origin.forkTurnNumber, turn > 0 {
            return String(localized: "承接自「\(title)」第 \(turn) 轮", locale: AppUILanguage.westernDigitLocale)
        }
        if !title.isEmpty {
            return String(localized: "承接自「\(title)」")
        }
        if let turn = origin.forkTurnNumber, turn > 0 {
            return String(localized: "承接自主会话第 \(turn) 轮", locale: AppUILanguage.westernDigitLocale)
        }
        return String(localized: "承接自主会话上下文")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: origin.isSideQuestion ? "questionmark.bubble" : "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.indigo)
                Text(originLabel)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if origin.isSideQuestion {
                    Text(isExpanded ? String(localized: "已展开前文") : String(localized: "前文默认折叠"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            if origin.isSideQuestion {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        expandPriorButton
                        if !origin.parentCascadeId.isEmpty {
                            returnToParentButton
                        }
                        Spacer(minLength: 4)
                        if let onPromote = onPromoteToStandalone {
                            promoteToStandaloneButton(onPromote: onPromote)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            expandPriorButton
                            if !origin.parentCascadeId.isEmpty {
                                returnToParentButton
                            }
                        }
                        if let onPromote = onPromoteToStandalone {
                            promoteToStandaloneButton(onPromote: onPromote)
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text(String(localized: "点击可快速返回原会话"))
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    Spacer(minLength: 4)

                    if !origin.parentCascadeId.isEmpty {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onReturnToParent()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.uturn.backward")
                                    .flipsForRightToLeftLayoutDirection(true)
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(String(localized: "返回原会话"))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundColor(.primary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color(uiColor: .tertiarySystemFill))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(1)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.indigo.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.indigo.opacity(0.22), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var expandPriorButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggleExpand()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                Text(isExpanded ? String(localized: "收起前文") : String(localized: "展开前文"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
    }

    @ViewBuilder
    private var returnToParentButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onReturnToParent()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.uturn.backward")
                    .flipsForRightToLeftLayoutDirection(true)
                    .font(.system(size: 9.5, weight: .bold))
                Text(String(localized: "回主会话"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
    }

    @ViewBuilder
    private func promoteToStandaloneButton(onPromote: @escaping () -> Void) -> some View {
        let promoteDisabled = isRunning || isPromoting
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onPromote()
        } label: {
            HStack(spacing: 4) {
                if isPromoting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                } else {
                    Image(systemName: "arrow.up.right.square")
                        .flipsForRightToLeftLayoutDirection(true)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(isPromoting ? String(localized: "转换中…") : String(localized: "转为独立对话"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.indigo)
            .clipShape(Capsule())
            .opacity(promoteDisabled ? 0.45 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(promoteDisabled)
        .layoutPriority(2)
    }
}

/// 展开共享前文时，区分共享历史与旁路分支消息的分隔线。
public struct BranchForkDividerView: View {
    public let onCollapse: () -> Void

    public var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.indigo.opacity(0.22))
                .frame(height: 1)

            Button(action: onCollapse) {
                HStack(spacing: 4) {
                    Image(systemName: "questionmark.bubble")
                        .font(.system(size: 10, weight: .semibold))
                    Text("以上为共享前文 · 以下为旁路分支")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundColor(.indigo)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.indigo.opacity(0.10))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)

            Rectangle()
                .fill(Color.indigo.opacity(0.22))
                .frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

