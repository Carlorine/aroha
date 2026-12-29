import SwiftUI
import Observation
import ArohaCore
import ArohaDesign

/// Where the view gets its groups and leaves the decisions: `LibraryCenter`, or something made up for a picture.
struct LibraryMatchSource {
    /// Only what is unmatched or everything, part of a title, where to start, how many.
    var groups: @MainActor (Bool, String, Int, Int) async -> LibraryGroupPage
    var files: @MainActor (String) async -> [String]
    var search: @MainActor (String) async throws -> [LibrarySubject]
    var assign: @MainActor (String, LibrarySubject, Int?) async throws -> Void
    var keep: @MainActor (String) async -> Void
    var undo: @MainActor (String) async -> Void

    @MainActor static func library(_ id: String) -> LibraryMatchSource {
        let center = LibraryCenter.shared
        return LibraryMatchSource(
            groups: { await center.groups(id, isOpen: $0, words: $1, start: $2, limit: $3) },
            files: { await center.files($0, in: id) },
            search: { try await center.search($0) },
            assign: { try await center.assign($0, in: id, to: $1, start: $2) },
            keep: { await center.keep($0, in: id) },
            undo: { await center.undo($0, in: id) })
    }
}

@MainActor @Observable
final class LibraryMatchModel {
    struct Decision: Equatable { let group: String; let text: String }

    static let page = 100

    private(set) var groups: [LibraryGroup] = []
    private(set) var total = 0
    private(set) var isLoaded = false
    /// Only what is unmatched, else everything.
    private(set) var isOpen: Bool
    private(set) var words = ""

    /// The group that is unfolded, and what belongs to it.
    private(set) var current: String?
    private(set) var files: [String] = []
    var query = ""
    /// What the search found, nil before one.
    private(set) var found: [LibrarySubject]?
    private(set) var isSearching = false
    /// Which of the files' numbers is the work's first episode. Empty: found out by itself.
    var start = ""
    private(set) var problem: String?
    private(set) var isBusy = false
    /// The last one, to take back.
    private(set) var last: Decision?

    @ObservationIgnored private let source: LibraryMatchSource
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isLoadingMore = false

    init(_ source: LibraryMatchSource, isOpen: Bool = true) { self.source = source; self.isOpen = isOpen }

    // MARK: The list

    func show(isOpen: Bool, words: String) async {
        guard isOpen != self.isOpen || words != self.words else { return }
        if isOpen != self.isOpen { fold() }
        (self.isOpen, self.words) = (isOpen, words)
        await load(Self.page)
    }

    /// Something changed. As many rows as before, so that the list stays where it is.
    func reload() async { await load(max(Self.page, groups.count)) }

    private func load(_ limit: Int) async {
        turn += 1
        let turn = turn
        let page = await source.groups(isOpen, words, 0, limit)
        guard turn == self.turn else { return }
        (groups, total, isLoaded) = (page.groups, page.total, true)
        if let current, !groups.contains(where: { $0.id == current }) { fold() }
        if current == nil, isOpen, let first = groups.first { await unfold(first) }
    }

    /// The next page, once one of the last rows is there.
    func rowAppeared(_ id: String) async {
        guard groups.count < total, !isLoadingMore, let place = groups.lastIndex(where: { $0.id == id }), place >= groups.count - 20 else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let turn = turn
        let page = await source.groups(isOpen, words, groups.count, Self.page)
        guard turn == self.turn else { return }
        let known = Set(groups.map(\.id))
        groups += page.groups.filter { !known.contains($0.id) }
        total = page.groups.isEmpty ? groups.count : page.total
    }

    // MARK: One group

    func toggle(_ group: LibraryGroup) async {
        if current == group.id { fold() } else { await unfold(group) }
    }

    private func fold() {
        (current, files, query, found, start, problem) = (nil, [], "", nil, "", nil)
    }

    private func unfold(_ group: LibraryGroup) async {
        fold()
        current = group.id
        query = group.title
        let files = await source.files(group.id)
        if current == group.id { self.files = files }
    }

    /// The works to choose from: what was searched for, else the likeliest.
    func choices(_ group: LibraryGroup) -> [LibrarySubject] { found ?? group.candidates }

    /// The numbers of the files may count on from an earlier season.
    func asksForStart(_ group: LibraryGroup) -> Bool {
        guard let first = group.episodes.min(), let last = group.episodes.max() else { return false }
        return first > 1 || choices(group).contains { $0.eps > 0 && last > $0.eps }
    }

    func search() async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines), group = current
        guard !words.isEmpty, !isSearching else { return }
        isSearching = true
        problem = nil
        defer { isSearching = false }
        do {
            let subjects = try await source.search(words)
            if current == group { found = subjects }
        } catch {
            if current == group { problem = error.localizedDescription }
        }
    }

    // MARK: Decisions

    func assign(_ group: LibraryGroup, _ subject: LibrarySubject) async {
        let first = asksForStart(group) ? Int(start.trimmingCharacters(in: .whitespaces)) : nil
        await decide(group, "「\(group.title)」设为「\(subject.title)」") { try await self.source.assign(group.id, subject, first) }
    }

    func keep(_ group: LibraryGroup) async {
        await decide(group, "「\(group.title)」不是动画") { await self.source.keep(group.id) }
    }

    func undo(_ group: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await source.undo(group)
        if last?.group == group { last = nil }
        await reload()
    }

    /// Afterwards the next one is unfolded.
    private func decide(_ group: LibraryGroup, _ text: String, _ work: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do { try await work() } catch {
            problem = error.localizedDescription
            return
        }
        last = Decision(group: group.id, text: text)
        let next = isOpen ? neighbour(of: group.id) : nil
        fold()
        if let next { await unfold(next) }
        await reload()
    }

    private func neighbour(of id: String) -> LibraryGroup? {
        guard let place = groups.firstIndex(where: { $0.id == id }) else { return nil }
        if place + 1 < groups.count { return groups[place + 1] }
        return place > 0 ? groups[place - 1] : nil
    }
}

// MARK: - Words

enum LibraryMatchText {
    static func reason(_ reason: LibraryGroup.Reason) -> String {
        switch reason {
        case .waiting: "等待识别"
        case .nothing: "没有找到"
        case .several: "有几部相近"
        case .mismatch: "年份或集数不符"
        case .contradiction: "季数前后不一"
        case .unreadable: "看不出第几季"
        case .range: "一个文件有多集"
        }
    }

    static func status(_ status: LibraryGroup.Status) -> String {
        switch status {
        case .matched(_, let title), .assigned(_, let title): title
        case .kept: "不是动画"
        case .unmatched(let why): reason(why)
        }
    }

    /// "第 2 季 · 第 1–12 集 · 12 个文件"
    static func detail(_ group: LibraryGroup) -> String {
        var parts: [String] = []
        if let year = group.year { parts.append(String(year)) }
        if let season = group.season { parts.append("第 \(season) 季") }
        if group.season != nil, let first = group.episodes.min(), let last = group.episodes.max() {
            parts.append(first == last ? "第 \(first) 集" : "第 \(first)–\(last) 集")
        }
        parts.append("\(group.files) 个文件")
        return parts.joined(separator: " · ")
    }

    static func detail(_ subject: LibrarySubject) -> String {
        [subject.year.map(String.init), subject.eps > 0 ? "\(subject.eps) 集" : nil].compactMap(\.self).joined(separator: " · ")
    }

    static let shownFiles = 3

    /// The names of the first files, and how many more there are.
    static func files(_ paths: [String]) -> (names: [String], more: Int) {
        (paths.prefix(shownFiles).map { ($0 as NSString).lastPathComponent }, max(paths.count - shownFiles, 0))
    }
}

extension LibraryGroup {
    /// The user decided about it.
    var isDecided: Bool {
        switch status {
        case .assigned, .kept: true
        default: false
        }
    }

    var isOpenQuestion: Bool { if case .unmatched = status { true } else { false } }
}

// MARK: - Views

struct LibraryMatchSheet: View {
    let account: ServerAccount
    @State private var model: LibraryMatchModel
    @Environment(\.dismiss) private var dismiss

    init(account: ServerAccount, isOpen: Bool) {
        self.account = account
        _model = State(initialValue: LibraryMatchModel(.library(account.id), isOpen: isOpen))
    }

    private struct Stamp: Equatable { let unmatched: Int; let scanned: Date? }

    var body: some View {
        let state = LibraryCenter.shared.state(account.id)
        LibraryMatchView(title: account.effectiveName, model: model) { dismiss() }
            .frame(width: 640, height: 520)
            .task(id: Stamp(unmatched: state.unmatched, scanned: state.scanned)) { await model.reload() }
    }
}

struct LibraryMatchView: View {
    let title: String
    let model: LibraryMatchModel
    let close: () -> Void
    @State private var words = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            ArohaHairline()
            if model.groups.isEmpty {
                if model.isLoaded { empty } else { LoadingStateView() }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.groups) { group in
                            LibraryMatchRow(group: group, model: model)
                                .onAppear { Task { await model.rowAppeared(group.id) } }
                            ArohaHairline()
                        }
                    }
                }
            }
            if let last = model.last {
                ArohaHairline()
                HStack(spacing: 10) {
                    Text(last.text).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 0)
                    Button("撤销") { Task { await model.undo(last.group) } }
                        .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Theme.accent)
                        .disabled(model.isBusy)
                }
                .font(.system(size: FontSize.body))
                .padding(.horizontal, 18).frame(height: 36)
            }
        }
        .background(Theme.background)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: FontSize.heading, weight: .semibold)).foregroundStyle(Theme.onBackground).lineLimit(1)
            ArohaSegmentedPicker(options: [(true, "未识别"), (false, "全部")], selection: Binding(
                get: { model.isOpen }, set: { isOpen in Task { await model.show(isOpen: isOpen, words: model.words) } }))
                .fixedSize()
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: FontSize.caption, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                TextField("筛选", text: $words).textFieldStyle(.plain).font(.system(size: FontSize.control))
                    .onChange(of: words) { Task { await model.show(isOpen: model.isOpen, words: words.trimmingCharacters(in: .whitespaces)) } }
            }
            .padding(.horizontal, 9).frame(width: 150, height: 28)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.outline))
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.tertiaryText) }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    @ViewBuilder private var empty: some View {
        if !model.words.isEmpty {
            EmptyStateView(symbol: "magnifyingglass", title: "没有找到「\(model.words)」")
        } else if model.isOpen {
            EmptyStateView(symbol: "checkmark.circle", title: "都识别好了")
        } else {
            EmptyStateView(symbol: "folder", title: "这里还没有内容")
        }
    }
}

private struct LibraryMatchRow: View {
    let group: LibraryGroup
    let model: LibraryMatchModel

    var body: some View {
        let isUnfolded = model.current == group.id
        VStack(alignment: .leading, spacing: 12) {
            Button { Task { await model.toggle(group) } } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.title).font(.system(size: FontSize.text, weight: .semibold)).foregroundStyle(Theme.onBackground).lineLimit(1)
                        Text(LibraryMatchText.detail(group)).font(.system(size: FontSize.footnote)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(LibraryMatchText.status(group.status))
                        .font(.system(size: FontSize.footnote, weight: .medium))
                        .foregroundStyle(group.isOpenQuestion ? Theme.accent : Theme.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .trailing)
                    Image(systemName: "chevron.right")
                        .font(.system(size: FontSize.mini, weight: .bold)).foregroundStyle(Theme.tertiaryText)
                        .rotationEffect(.degrees(isUnfolded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isUnfolded { unfolded }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .background(isUnfolded ? Theme.surfaceLow : .clear)
    }

    private var unfolded: some View {
        let files = LibraryMatchText.files(model.files), choices = model.choices(group)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if !group.folder.isEmpty { Text(group.folder).foregroundStyle(Theme.secondaryText) }
                ForEach(Array(files.names.enumerated()), id: \.offset) { Text($0.element) }
                if files.more > 0 { Text("还有 \(files.more) 个") }
            }
            .font(.system(size: FontSize.footnote)).foregroundStyle(Theme.tertiaryText).lineLimit(1).truncationMode(.middle)

            if !choices.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(choices) { subject in
                            LibraryChoice(subject: subject) { Task { await model.assign(group, subject) } }
                        }
                    }
                }
                .scrollIndicators(.never)
                .disabled(model.isBusy)
            } else if model.found != nil {
                Text("没有找到").font(.system(size: FontSize.body)).foregroundStyle(Theme.tertiaryText)
            }
            if let problem = model.problem {
                Text(problem).font(.system(size: FontSize.body)).foregroundStyle(Theme.error)
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: FontSize.caption, weight: .medium)).foregroundStyle(Theme.tertiaryText)
                    TextField("搜索作品", text: Bindable(model).query).textFieldStyle(.plain).font(.system(size: FontSize.control))
                        .onSubmit { Task { await model.search() } }
                    if model.isSearching { ProgressView().controlSize(.mini) }
                }
                .modifier(LibraryFieldBox())
                if model.asksForStart(group) {
                    HStack(spacing: 8) {
                        Text("起始集").foregroundStyle(Theme.secondaryText)
                        TextField("起始集", text: Bindable(model).start, prompt: .example("自动"))
                            .textFieldStyle(.plain).frame(width: 34)
                    }
                    .font(.system(size: FontSize.control))
                    .fixedSize()
                    .modifier(LibraryFieldBox())
                    .help("文件里的第几集是这部作品的第 1 集")
                }
                if group.isDecided {
                    ArohaPill("撤销") { Task { await model.undo(group.id) } }.disabled(model.isBusy)
                } else {
                    ArohaPill("不是动画") { Task { await model.keep(group) } }.disabled(model.isBusy)
                }
            }
        }
    }
}

private struct LibraryFieldBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9).frame(height: 28)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.outline))
    }
}

/// A work, set with one click.
private struct LibraryChoice: View {
    let subject: LibrarySubject
    let choose: () -> Void
    private static let size = CGSize(width: 84, height: 119)

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 4) {
                ArtworkImage(subject.cover, size: Self.size, title: subject.title)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
                Text(subject.title).font(.system(size: FontSize.footnote, weight: .medium)).foregroundStyle(Theme.onBackground)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Text(LibraryMatchText.detail(subject)).font(.system(size: FontSize.tag)).foregroundStyle(Theme.tertiaryText).lineLimit(1)
            }
            .frame(width: Self.size.width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .help(subject.title == subject.name ? subject.title : "\(subject.title)\n\(subject.name)")
    }
}
