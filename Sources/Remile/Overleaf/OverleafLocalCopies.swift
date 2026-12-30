import SwiftUI

struct OverleafLocalCopies: View {
    private struct ClassifiedCopy: Identifiable {
        let project: OverleafConnection
        let section: String
        var id: String { section + ":" + project.id.uuidString }
    }

    @Environment(\.workspaceVisualTheme) private var theme
    @ObservedObject var library: OverleafLibrary
    @ObservedObject private var network = NetworkAccessState.shared
    let isOpen: (URL) -> Bool
    let didRemove: (URL) -> Void
    let close: () -> Void
    private let individual: UUID?
    @State private var selection: Set<UUID>
    @State private var checking: String?
    @State private var attempted: [OverleafConnection] = []
    @State private var failures: [UUID: String]?
    @State private var gitCopies: [UUID: Bool] = [:]
    @State private var allocatedBytes: [UUID: Int64] = [:]

    init(library: OverleafLibrary, initialSelection: UUID?, isOpen: @escaping (URL) -> Bool,
         didRemove: @escaping (URL) -> Void, close: @escaping () -> Void) {
        self.library = library
        self.isOpen = isOpen
        self.didRemove = didRemove
        self.close = close
        individual = initialSelection
        _selection = State(initialValue: initialSelection.map { [$0] } ?? [])
    }

    var body: some View {
        let projects = library.projects.filter { individual == nil || $0.id == individual }
        let issues: [UUID: String] = Dictionary(uniqueKeysWithValues: projects.compactMap { project in
            guard let hasCheckout = gitCopies[project.id] else { return (project.id, "Checking local copy…") }
            return library.localCopyIssue(project, hasCheckout: hasCheckout, isOpen: isOpen).map { (project.id, $0) }
        })
        let available = Set(projects.map(\.id)).subtracting(issues.keys)
        let selected = projects.filter { selection.contains($0.id) && available.contains($0.id) }
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: RemileControl.spacing) {
                RemileDialogTitle("Free Up Space")
                Text(failures == nil
                     ? (individual == nil ? "Local copies move to Trash. Overleaf projects are not deleted." : "The local copy moves to Trash. The Overleaf project is not deleted.")
                     : failures?.count == attempted.count ? "No local copies were moved. Review the reasons below."
                     : "Local copies are in Trash. Empty Trash to reclaim space.")
                    .font(RemileType.small).foregroundStyle(RemileStyle.secondaryInk)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            Divider()
            if let failures {
                results(failures)
            } else {
                selectionList(projects, issues: issues, available: available)
            }
            footer(selected)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(RemileType.control).foregroundStyle(RemileStyle.ink)
        .buttonStyle(RemileActionStyle())
        .task(id: projects.map(\.id)) { await measureCopies(projects) }
    }

    private func selectionList(_ projects: [OverleafConnection], issues: [UUID: String], available: Set<UUID>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let allSelected = available.isSubset(of: selection)
            if individual != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let project = projects.first {
                            Text("Project on this Mac").font(RemileType.caption.weight(.semibold))
                                .foregroundStyle(RemileStyle.secondaryInk).accessibilityAddTraits(.isHeader)
                            projectLabel(project, detail: issues[project.id] ?? unverifiedNote(project))
                        } else {
                            Text("No local copy").foregroundStyle(RemileStyle.secondaryInk)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
                }.smoothScrolling()
            } else {
                HStack {
                    Text("Projects on this Mac").font(RemileType.control.weight(.semibold))
                    Spacer()
                    if !available.isEmpty {
                        Button(allSelected ? "Deselect All" : "Select All") { selection = allSelected ? [] : available }
                            .buttonStyle(RemileActionStyle(emphasis: .quiet)).disabled(checking != nil)
                    }
                }.padding(.horizontal, 20).padding(.vertical, RemileControl.spacing)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let eligible = projects.filter { available.contains($0.id) }
                        let pending = projects.filter { gitCopies[$0.id] == nil }
                        let unavailable = projects.filter { gitCopies[$0.id] != nil && issues[$0.id] != nil }
                        if projects.isEmpty {
                            Text("No local copies").foregroundStyle(RemileStyle.secondaryInk).padding(.vertical, 12)
                        }
                        if !eligible.isEmpty {
                            sectionHeading("Available", count: eligible.count)
                            ForEach(eligible.map { ClassifiedCopy(project: $0, section: "available") }) { row in
                                let project = row.project
                                let isSelected = selection.contains(project.id)
                                Button {
                                    if isSelected { selection.remove(project.id) }
                                    else { selection.insert(project.id) }
                                } label: {
                                    HStack(alignment: .top, spacing: RemileControl.spacing) {
                                        SymbolIcon(systemName: isSelected ? "checkmark.square" : "square")
                                            .accessibilityHidden(true)
                                        projectLabel(project, detail: unverifiedNote(project))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .background(isSelected ? theme.accent.opacity(0.10) : .clear)
                                }
                                    .buttonStyle(RemilePressStyle())
                                    .accessibilityElement(children: .combine)
                                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                    .disabled(checking != nil)
                                    .padding(.vertical, 7)
                            }
                        }
                        if !pending.isEmpty {
                            sectionHeading("Checking", count: pending.count)
                                .padding(.top, eligible.isEmpty ? 0 : 14)
                            ForEach(pending.map { ClassifiedCopy(project: $0, section: "checking") }) { row in
                                projectLabel(row.project, detail: nil)
                                    .padding(.vertical, 7)
                            }
                        }
                        if !unavailable.isEmpty {
                            sectionHeading("Unavailable", count: unavailable.count)
                                .padding(.top, eligible.isEmpty && pending.isEmpty ? 0 : 14)
                            ForEach(unavailable.map { ClassifiedCopy(project: $0, section: "unavailable") }) { row in
                                let project = row.project
                                projectLabel(project, detail: issues[project.id])
                                    .padding(.vertical, 7)
                            }
                        }
                    }.padding(.horizontal, 20).padding(.bottom, 12).scrollContentGutter()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.smoothScrolling().clipped()
            }
        }
    }

    private func sectionHeading(_ title: String, count: Int) -> some View {
        HStack {
            Text(title).font(RemileType.caption.weight(.semibold))
            Spacer()
            Text(count, format: .number).font(RemileType.caption.monospacedDigit())
        }
        .foregroundStyle(RemileStyle.secondaryInk).padding(.vertical, 6)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func unverifiedNote(_ project: OverleafConnection) -> String? {
        gitCopies[project.id] == false ? "Sync is unverified. Local edits move to Trash with this copy." : nil
    }

    private func projectLabel(_ project: OverleafConnection, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: RemileControl.spacing) {
                Text(project.name).lineLimit(2)
                Spacer(minLength: 0)
                Text(allocatedBytes[project.id].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                    .font(RemileType.caption.monospacedDigit()).foregroundStyle(RemileStyle.secondaryInk)
                    .frame(width: 76, alignment: .trailing)
            }
            Text(project.account).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            if let detail { Text(detail).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk) }
        }.accessibilityElement(children: .combine)
    }

    private func results(_ failures: [UUID: String]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let moved = attempted.count - failures.count
                if moved > 0 {
                    Text("\(moved) online-only")
                        .font(RemileType.control.weight(.semibold))
                }
                if !failures.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(failures.count) kept on this Mac")
                            .font(RemileType.control.weight(.semibold)).padding(.bottom, 8)
                        ForEach(attempted.filter { failures[$0.id] != nil }) { project in
                            if let failure = failures[project.id] {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(project.name).font(RemileType.control.weight(.medium))
                                        Text(project.account).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                    }
                                    Text(failure).font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20).scrollContentGutter()
        }.smoothScrolling()
    }

    private func footer(_ selected: [OverleafConnection]) -> some View {
        RemileActionBar {
            if let checking {
                HStack(spacing: RemileControl.spacing) {
                    RemileProgress().controlSize(.small)
                    Text("Making \(checking) online-only…").lineLimit(1).font(RemileType.caption)
                }
            } else if failures == nil && individual == nil {
                Text(selectionSummary(selected))
                    .font(RemileType.caption).foregroundStyle(RemileStyle.secondaryInk)
            }
        } actions: {
            if failures != nil {
                Button("Done", action: close).keyboardShortcut(.defaultAction).keyboardShortcut(.cancelAction)
            } else {
                Button("Cancel", action: close).keyboardShortcut(.cancelAction).disabled(checking != nil)
                Button("Make Online Only") { move(selected) }
                    .buttonStyle(RemileActionStyle(emphasis: .primary))
                    .disabled(selected.isEmpty || checking != nil || library.busy)
            }
        }
    }

    private func selectionSummary(_ selected: [OverleafConnection]) -> String {
        let sizes = selected.compactMap { allocatedBytes[$0.id] }
        guard !sizes.isEmpty, sizes.count == selected.count else { return "\(selected.count) selected" }
        let total = ByteCountFormatter.string(fromByteCount: sizes.reduce(0, +), countStyle: .file)
        return "\(selected.count) selected · \(total)"
    }

    private func measureCopies(_ projects: [OverleafConnection]) async {
        let roots = projects.map { (id: $0.id, url: library.root($0)) }
        gitCopies = [:]
        allocatedBytes = [:]
        let check = Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: roots.map { ($0.id, OverleafGit.hasCheckout($0.url)) })
        }
        let copies = await check.value
        guard !Task.isCancelled else { return }
        gitCopies = copies
        for root in roots {
            let task = Task.detached(priority: .utility) { Self.allocatedSize(root.url) }
            let bytes = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            allocatedBytes[root.id] = bytes
        }
    }

    nonisolated static func allocatedSize(_ root: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        var complete = true
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
            complete = false
            return false
        }) else { return nil }
        var bytes: Int64 = 0
        for case let file as URL in files {
            guard !Task.isCancelled, let values = try? file.resourceValues(forKeys: keys) else { return nil }
            if values.isSymbolicLink == true { files.skipDescendants(); continue }
            guard values.isRegularFile == true else { continue }
            guard let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize else { return nil }
            bytes += Int64(size)
        }
        return complete ? bytes : nil
    }

    private func move(_ projects: [OverleafConnection]) {
        let unverified = Set(projects.lazy.filter { gitCopies[$0.id] == false }.map(\.id))
        attempted = projects
        checking = projects.first?.name
        Task {
            failures = await library.freeSpace(projects, allowUnverified: unverified, isOpen: isOpen, didRemove: didRemove) { project in
                checking = project.name
            }
            checking = nil
        }
    }
}
