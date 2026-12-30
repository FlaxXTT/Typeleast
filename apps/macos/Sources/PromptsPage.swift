import SwiftUI
import AppKit

/// Built-in Prompt Library backed by the native prompts.chat MCP server (https://prompts.chat/api/mcp).
struct PromptsPage: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var effectiveQuery = ""
    @State private var results: [PromptsChatItem] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredId: String?
    @State private var selectedId: String?
    @State private var detail: PromptsChatDetail?
    @State private var searching = false
    @State private var loadingDetail = false
    @State private var importingSkill = false
    @State private var registeringMcp = false
    @State private var statusMessage: String?
    @State private var copiedContent: String?
    @State private var errorMessage: String?

    private static let quickTopics: [(label: String, query: String)] = [
        (L10n.text("代码审查"), "code review"),
        (L10n.text("调试"), "debug"),
        (L10n.text("架构"), "architecture"),
        (L10n.text("写作"), "writing"),
        ("SQL", "sql"),
        (L10n.text("提示词"), "prompt engineer"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: HubPage.prompts.title) {
                Button {
                    registerBuiltinMcp()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 12, weight: .semibold))
                        Text(registeringMcp ? L10n.text("接入中…") : L10n.text("接入技能与 MCP"))
                            .font(Theme.captionFont.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(registeringMcp || !model.serviceState.isRunning)
                .help(L10n.text("将 prompts.chat 远程 MCP 注册到 技能与 MCP 库，便于分配给 Claude Code / Codex / OpenCode"))
            }

            VStack(alignment: .leading, spacing: 14) {
            // Search bar + quick topic pills
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.tertiary)
                        TextField(L10n.text("搜索社区提示词（支持中英文，如：代码审查、周报、code review）"), text: $query)
                            .textFieldStyle(.plain)
                            .font(Theme.rowFont)
                            .onSubmit { runSearch(query) }
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(Theme.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).stroke(Theme.border, lineWidth: 1))

                    Button {
                        runSearch(query)
                    } label: {
                        Text(searching ? L10n.text("搜索中…") : L10n.text("搜索"))
                            .font(Theme.rowFont.weight(.medium))
                            .foregroundColor(Theme.inkInverse)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                    }
                    .buttonStyle(.plain)
                    .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.serviceState.isRunning)
                }

                HStack(spacing: 6) {
                    ForEach(Self.quickTopics, id: \.query) { topic in
                        Button {
                            query = topic.query
                            runSearch(topic.query)
                        } label: {
                            Text(topic.label)
                                .font(Theme.captionFont)
                                .foregroundColor(Theme.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Theme.card, in: Capsule())
                                .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(searching || !model.serviceState.isRunning)
                    }
                    Spacer(minLength: 0)
                    if !effectiveQuery.isEmpty, effectiveQuery.lowercased() != query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                        Text("MCP: \(effectiveQuery)")
                            .font(Theme.captionFont)
                            .foregroundColor(Theme.tertiary)
                    }
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(Theme.captionFont)
                    .foregroundColor(Theme.success)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(Theme.captionFont)
                    .foregroundColor(Theme.warning)
            }

            // Split view: results list + detail preview
            HStack(alignment: .top, spacing: 14) {
                // Left list
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if results.isEmpty && !searching {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(L10n.text("内生 prompts.chat 提示词库"))
                                    .font(Theme.rowFont.weight(.semibold))
                                    .foregroundColor(Theme.ink)
                                Text(L10n.text("搜索后可复制，或存为 Skill。"))
                                    .font(Theme.captionFont)
                                    .foregroundColor(Theme.secondary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                        } else {
                            ForEach(results) { item in
                                let isSelected = selectedId == item.id
                                Button {
                                    select(item)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(item.title)
                                                .font(Theme.rowFont.weight(.semibold))
                                                .foregroundColor(Theme.ink)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                            if !item.category.isEmpty {
                                                Text(item.category)
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundColor(Theme.secondary)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Theme.window.opacity(0.6), in: Capsule())
                                            }
                                        }
                                        if !item.description.isEmpty {
                                            Text(item.description)
                                                .font(Theme.captionFont)
                                                .foregroundColor(Theme.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(isSelected || hoveredId == item.id ? Theme.selection : Theme.card,
                                                in: RoundedRectangle(cornerRadius: Theme.listGroupRadius))
                                    .overlay(RoundedRectangle(cornerRadius: Theme.listGroupRadius)
                                        .stroke(isSelected ? Theme.accent.opacity(0.55) : Theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .shadow(color: .black.opacity(hoveredId == item.id ? 0.14 : 0), radius: 3, y: 2)
                                .offset(y: hoveredId == item.id && !reduceMotion ? -3 : 0)
                                .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.65), value: hoveredId == item.id)
                                .contentShape(Rectangle())
                                .onHover { over in
                                    if over { hoveredId = item.id }
                                    else if hoveredId == item.id { hoveredId = nil }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 5)
                }
                .frame(width: 290)

                // Right preview pane
                VStack(alignment: .leading, spacing: 10) {
                    if loadingDetail {
                        Spacer()
                        HStack {
                            Spacer()
                            ProgressView().controlSize(.small)
                            Text(L10n.text("加载完整提示词…"))
                                .font(Theme.captionFont)
                                .foregroundColor(Theme.secondary)
                            Spacer()
                        }
                        Spacer()
                    } else if let detail {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(detail.title)
                                    .font(Theme.bodyFont.weight(.semibold))
                                    .foregroundColor(Theme.ink)
                                    .lineLimit(1)
                                if !detail.author.isEmpty {
                                    Text("by \(detail.author)")
                                        .font(Theme.captionFont)
                                        .foregroundColor(Theme.tertiary)
                                }
                            }
                            Spacer(minLength: 0)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(detail.content, forType: .string)
                                copiedContent = detail.content
                            } label: {
                                let copied = copiedContent == detail.content
                                Label(L10n.text(copied ? "已复制" : "复制"), systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(Theme.captionFont.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Theme.window, in: RoundedRectangle(cornerRadius: Theme.smallControlRadius))
                                    .overlay(RoundedRectangle(cornerRadius: Theme.smallControlRadius).stroke(Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Button {
                                importAsSkill(detail)
                            } label: {
                                Label(importingSkill ? L10n.text("导入中…") : L10n.text("导入为 Skill"), systemImage: "square.and.arrow.down")
                                    .font(Theme.captionFont.weight(.medium))
                                    .foregroundColor(Theme.inkInverse)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.smallControlRadius))
                            }
                            .buttonStyle(.plain)
                            .disabled(importingSkill)

                            if let url = URL(string: detail.link), !detail.link.isEmpty {
                                Button {
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.system(size: 13))
                                        .foregroundColor(Theme.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("prompts.chat")
                            }
                        }

                        Divider().overlay(Theme.border)

                        ScrollView {
                            Text(detail.content)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(L10n.text("选择左侧条目预览完整提示词"))
                                .font(Theme.captionFont)
                                .foregroundColor(Theme.tertiary)
                            Spacer()
                        }
                        Spacer()
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.border, lineWidth: 1))
            }
        }
            .padding([.horizontal, .bottom], Theme.pageInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func runSearch(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searching = true
        errorMessage = nil
        statusMessage = nil
        let client = ServiceClient.shared
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let response = try client.searchPromptsChatSync(query: trimmed, limit: 15)
                DispatchQueue.main.async {
                    self.searching = false
                    self.results = response.prompts
                    self.effectiveQuery = response.effectiveQuery
                    if let first = response.prompts.first {
                        self.select(first)
                    } else {
                        self.selectedId = nil
                        self.detail = nil
                        self.errorMessage = L10n.text("未找到匹配的提示词，试试英文关键词")
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.searching = false
                    self.errorMessage = L10n.text("连接 prompts.chat 失败，请检查网络后重试。")
                }
            }
        }
    }

    private func select(_ item: PromptsChatItem) {
        selectedId = item.id
        loadingDetail = true
        errorMessage = nil
        let client = ServiceClient.shared
        let targetId = item.id
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let fetched = try client.getPromptChatSync(id: targetId)
                DispatchQueue.main.async {
                    guard self.selectedId == targetId else { return }
                    self.loadingDetail = false
                    self.detail = fetched
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.selectedId == targetId else { return }
                    self.loadingDetail = false
                    self.detail = PromptsChatDetail(
                        id: item.id, slug: item.slug, title: item.title, description: item.description,
                        content: item.contentPreview, category: item.category, tags: item.tags,
                        author: item.author, link: item.link
                    )
                }
            }
        }
    }

    private func importAsSkill(_ item: PromptsChatDetail) {
        importingSkill = true
        errorMessage = nil
        statusMessage = nil
        let client = ServiceClient.shared
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try client.importPromptChatSkillSync(item)
                DispatchQueue.main.async {
                    self.importingSkill = false
                    self.statusMessage = L10n.text("已导入为本地 Skill，按 Fn + 空格可在 技能与 MCP 转盘调用。")
                }
            } catch {
                DispatchQueue.main.async {
                    self.importingSkill = false
                    self.errorMessage = L10n.text("导入 Skill 失败，请重试。")
                }
            }
        }
    }

    private func registerBuiltinMcp() {
        registeringMcp = true
        errorMessage = nil
        statusMessage = nil
        let client = ServiceClient.shared
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try client.registerPromptsChatMcpSync()
                DispatchQueue.main.async {
                    self.registeringMcp = false
                    self.statusMessage = L10n.text("已将 prompts_chat MCP 加入 技能与 MCP 库，可在设置 → 技能与 MCP 中分配给各 Agent。")
                }
            } catch {
                DispatchQueue.main.async {
                    self.registeringMcp = false
                    self.errorMessage = L10n.text("注册 prompts_chat MCP 失败，请重试。")
                }
            }
        }
    }
}
