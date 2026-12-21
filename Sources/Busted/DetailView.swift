import BustedCore
import SwiftUI

struct DetailView: View {
    @ObservedObject var model: AppModel
    let changes: [Change]
    @State private var selected: UUID?

    init(model: AppModel, changes: [Change], initial: UUID?) {
        self.model = model; self.changes = changes
        _selected = State(initialValue: initial.flatMap { id in changes.first { $0.id == id }?.id } ?? changes.first?.id)
    }

    var body: some View {
        if let change = changes.first(where: { $0.id == selected }) {
            VStack(spacing: 0) {
                if changes.count > 1 {
                    HStack {
                        Label(change.offline ? "离线变更" : "同批变更", systemImage: change.offline ? "moon.zzz" : "square.stack.3d.up")
                        Text("\(changes.count) 条").foregroundStyle(.secondary)
                        Spacer()
                        Picker("记录", selection: $selected) {
                            ForEach(changes) { Text("\($0.name) · \($0.kind.label)").tag(Optional($0.id)) }
                        }.labelsHidden().frame(maxWidth: 320)
                    }.padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }
                ChangeDetail(model: model, change: change).id(change.id)
            }
        } else {
            ContentUnavailableView("这条记录已不在历史中", systemImage: "clock", description: Text("记录可能已过期或被清理。"))
        }
    }
}

private struct ChangeDetail: View {
    @ObservedObject var model: AppModel
    let change: Change
    @State private var selectedFile: String?
    @State private var showAll = false

    init(model: AppModel, change: Change) {
        self.model = model; self.change = change
        _selectedFile = State(initialValue: change.files.first?.id)
    }
    private var file: FileChange? { change.files.first { $0.id == selectedFile } ?? change.files.first }

    var body: some View {
        VStack(spacing: 0) {
            summary
            Divider()
            if change.files.isEmpty { topology }
            else {
                HSplitView {
                    sidebar.frame(minWidth: 178, idealWidth: 235, maxWidth: 320, maxHeight: .infinity)
                    if let file {
                        FileDiffPane(file: file, showAll: $showAll).id(file.id)
                            .frame(minWidth: 375, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(change.name).font(.title2.weight(.semibold)).lineLimit(1)
                Label(change.kind.label, systemImage: change.kind.symbol).font(.caption.weight(.medium))
                    .foregroundStyle(change.kind == .link ? Color.orange : .accentColor)
                if change.offline { Text("离线").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(change.timestamp.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary).font(.caption)
            }
            PathText(change.path).lineLimit(2)
            HStack {
                ForEach(change.agents, id: \.self) { label in
                    let color = agentColor((change.mountsAfter + change.mountsBefore).first { $0.label == label }?.color ?? "blue")
                    Text(label).font(.caption).padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.16), in: Capsule())
                }
                Spacer()
                Button("打开 SKILL.md") { FileActions.edit(change.path, change.instruction) }.disabled(change.kind == .removed || change.instruction == nil)
                Button("在 Finder 中显示") { FileActions.reveal(change.path) }
                Menu("更多") {
                    Button("复制路径") { FileActions.copy(change.path) }
                    Button("静音此 Skill 1 小时") { model.mute(change.path) }
                    Button("永久静音此 Skill") { model.mute(change.path, permanently: true) }
                }.fixedSize()
            }.controlSize(.small)
        }.padding(15)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(change.files.count) 个文件").font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(12)
            List(selection: $selectedFile) {
                ForEach(change.files) { file in
                    FileRow(file: file, preferred: file.path == change.instruction).tag(file.id)
                }
            }.listStyle(.sidebar)
        }
    }

    private var topology: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(change.quickSummary.isEmpty ? "无文本差异" : change.quickSummary, systemImage: change.kind.symbol).font(.headline)
                if !change.mountsBefore.isEmpty { mounts("变更前", change.mountsBefore) }
                if !change.mountsAfter.isEmpty { mounts("变更后", change.mountsAfter) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
    }
    private func mounts(_ title: String, _ mounts: [Mount]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline.weight(.semibold))
            ForEach(mounts) { mount in Label { PathText(mount.path) } icon: { Image(systemName: mount.isLink ? "link" : "folder") } }
        }
    }
}

private struct FileRow: View {
    let file: FileChange
    let preferred: Bool
    @State private var stats: DiffStats?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(file.operation).font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(file.operation == "A" ? Color.green : file.operation == "D" ? .red : .blue)
                Text(file.path).font(.system(.caption, design: .monospaced).weight(preferred ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                if file.isScript { Image(systemName: "terminal").font(.caption2).foregroundStyle(.orange).help("脚本文件") }
            }
            if let stats {
                Text("+\(stats.added)  −\(stats.removed)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary).padding(.leading, 16)
            }
        }
        .padding(.vertical, 3)
        .help(file.path)
        .task {
            let file = self.file
            stats = await Task.detached(priority: .utility) { file.stats }.value
        }
    }
}

private struct FileDiffPane: View {
    let file: FileChange
    @Binding var showAll: Bool
    @State private var diff: TextDiff?
    @State private var ready = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.path).font(.system(.caption, design: .monospaced).weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 10)
                if let diff {
                    if diff.coarse { Image(systemName: "info.circle").help("差异较大，按区块展示。") }
                    Toggle("完整文件", isOn: $showAll).toggleStyle(.checkbox)
                    Button("复制 Diff") { FileActions.copy(diff.unified) }
                }
            }.controlSize(.small).padding(10)
            Divider()
            if let diff { DiffRows(diff: diff, showAll: showAll) }
            else if ready { metadata }
            else { ProgressView("生成差异…").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task {
            let file = self.file
            diff = await Task.detached(priority: .userInitiated) { file.diff }.value
            ready = true
        }
    }

    private var metadata: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("没有可比较的文本快照", systemImage: "doc.text.magnifyingglass").font(.headline)
                Text("二进制文件、无法解码的文本或超过 512 KiB 的文件仅保留元信息。").foregroundStyle(.secondary)
                metadataBlock("之前", file.before)
                metadataBlock("之后", file.after)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }
    }
    private func metadataBlock(_ heading: String, _ state: FileState?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.subheadline.weight(.medium))
            if let state {
                Text("\(state.size.formatted()) 字节 · \(state.modified.formatted())").font(.caption)
                PathText("SHA-256  " + state.hash)
            } else { Text("文件不存在").foregroundStyle(.secondary) }
        }
    }
}

private struct DiffRows: View {
    let diff: TextDiff
    let showAll: Bool
    var body: some View {
        GeometryReader { proxy in
            if diff.rows.isEmpty {
                ContentUnavailableView("空文件", systemImage: "doc", description: Text("这个文件没有文本行。"))
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if showAll || diff.hunks().isEmpty {
                            ForEach(diff.rows) { DiffLine(row: $0) }
                        } else {
                            let hunks = diff.hunks()
                            ForEach(hunks, id: \.lowerBound) { range in
                                if range.lowerBound > (hunks.last(where: { $0.upperBound <= range.lowerBound })?.upperBound ?? 0) {
                                    fold
                                }
                                ForEach(diff.rows[range]) { DiffLine(row: $0) }
                            }
                            if hunks.last?.upperBound != diff.rows.count { fold }
                        }
                    }.frame(minWidth: proxy.size.width, alignment: .leading)
                }.background(Color(nsColor: .textBackgroundColor))
            }
        }
    }
    private var fold: some View {
        Label("已折叠未变更行", systemImage: "ellipsis").font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 18).padding(.vertical, 6)
            .background(.quaternary.opacity(0.55))
    }
}

private struct DiffLine: View {
    let row: TextDiff.Row
    private var marker: String { row.kind == .addition ? "+" : row.kind == .deletion ? "−" : " " }
    var body: some View {
        HStack(spacing: 0) {
            number(row.oldLine)
            number(row.newLine)
            Text(marker).fontWeight(.semibold).frame(width: 24)
                .foregroundStyle(row.kind == .addition ? Color.green : row.kind == .deletion ? .red : .secondary)
            Text(verbatim: row.text.replacingOccurrences(of: "\t", with: "    "))
                .textSelection(.enabled).fixedSize(horizontal: true, vertical: false)
            if !row.terminated { Image(systemName: "return").font(.caption2).foregroundStyle(.tertiary).padding(.leading, 6).help("末尾无换行") }
            Spacer(minLength: 10)
        }
        .font(.system(size: 12, design: .monospaced)).frame(minHeight: 19)
        .background(row.kind == .addition ? Color.green.opacity(0.14) : row.kind == .deletion ? .red.opacity(0.14) : .clear)
    }
    private func number(_ line: Int?) -> some View {
        Text(line.map(String.init) ?? "").foregroundStyle(.secondary).padding(.trailing, 6).frame(width: 43, alignment: .trailing)
    }
}
