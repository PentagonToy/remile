import SwiftUI

struct StorageUsage: Sendable {
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case reference = "Reference PDFs"
        case overleaf = "Overleaf copies"
        case other = "Metadata & other"
        case application = "App"
        var id: Self { self }
    }

    struct Locations: Hashable, Sendable {
        let application: URL
        let data: URL
        let reference: URL
        let support: URL
        let overleaf: URL

        var physicalPaths: Self {
            func physical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }
            return Self(application: physical(application), data: physical(data), reference: physical(reference),
                        support: physical(support), overleaf: physical(overleaf))
        }

        private func contains(_ parent: URL, _ item: URL) -> Bool {
            item.path == parent.path || item.path.hasPrefix(StorageUsage.directoryPrefix(parent))
        }

        var roots: [URL] {
            let candidates = Set([application, data, reference, support, overleaf])
            return candidates.filter { candidate in
                !candidates.contains { $0 != candidate && contains($0, candidate) }
            }
        }
    }

    var bytes: [Category: Int64] = [:]
    var incomplete = false
    var total: Int64 { bytes.values.reduce(0, +) }

    private static func directoryPrefix(_ directory: URL) -> String {
        let path = directory.path
        return path == "/" ? path : path + "/"
    }

    static func measure(_ requestedLocations: Locations) -> Self {
        let locations = requestedLocations.physicalPaths
        let applicationPrefix = directoryPrefix(locations.application)
        let overleafPrefix = directoryPrefix(locations.overleaf)
        let referencePrefix = directoryPrefix(locations.reference)
        var usage = Self()
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isSymbolicLinkKey, .fileAllocatedSizeKey,
            .totalFileAllocatedSizeKey, .ubiquitousItemDownloadingStatusKey
        ]
        let resourceKeys = Set(keys)
        let defaultReference = locations.support.appendingPathComponent("Reference", isDirectory: true)
        let manager = FileManager.default
        for root in locations.roots {
            guard manager.fileExists(atPath: root.path) else {
                if root == locations.data || root == locations.reference,
                   root != locations.support,
                   root != defaultReference { usage.incomplete = true }
                continue
            }
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, _ in
                usage.incomplete = true
                return true
            }) else {
                usage.incomplete = true
                continue
            }
            for case let file as URL in files {
                if Task.isCancelled { return usage }
                guard let values = try? file.resourceValues(forKeys: resourceKeys) else {
                    usage.incomplete = true
                    continue
                }
                if values.isSymbolicLink == true { files.skipDescendants(); continue }
                guard values.isRegularFile == true, values.ubiquitousItemDownloadingStatus != .notDownloaded else { continue }
                guard let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize else {
                    usage.incomplete = true
                    continue
                }
                let path = file.standardizedFileURL.path
                let category: Category
                if path.hasPrefix(applicationPrefix) { category = .application }
                else if path.hasPrefix(overleafPrefix) { category = .overleaf }
                else if path.hasPrefix(referencePrefix), file.pathExtension.lowercased() == "pdf" { category = .reference }
                else { category = .other }
                usage.bytes[category, default: 0] += Int64(size)
            }
        }
        return usage
    }
}

struct StorageUsageSection: View {
    let locations: StorageUsage.Locations
    @Environment(\.workspaceVisualTheme) private var theme
    @State private var usage: StorageUsage?

    var body: some View {
        PreferenceSection("On this Mac") {
            if let usage {
                if usage.total > 0 { bar(usage) }
                ForEach(StorageUsage.Category.allCases) { category in
                    LabeledContent {
                        Text(ByteCountFormatter.string(fromByteCount: usage.bytes[category, default: 0], countStyle: .file))
                            .monospacedDigit()
                    } label: {
                        HStack(spacing: RemileControl.spacing) {
                            RoundedRectangle(cornerRadius: theme == .retro ? 0 : 2)
                                .fill(color(category)).frame(width: 9, height: 9).accessibilityHidden(true)
                            Text(category.rawValue)
                        }
                    }
                }
                SettingsHint(usage.incomplete
                    ? "Some folders could not be measured. iCloud-only files are excluded."
                    : "iCloud-only files are excluded.")
            } else {
                PreferenceProgress("Calculating storage…").frame(minHeight: 150)
            }
        }
        .task(id: locations) {
            usage = nil
            let task = Task.detached(priority: .utility) { StorageUsage.measure(locations) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { usage = result }
        }
    }

    private func bar(_ usage: StorageUsage) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(StorageUsage.Category.allCases) { category in
                    let fraction = Double(usage.bytes[category, default: 0]) / Double(usage.total)
                    if fraction > 0 {
                        Rectangle().fill(color(category)).frame(width: geometry.size.width * fraction)
                    }
                }
            }
        }
        .frame(height: 15)
        .clipShape(RoundedRectangle(cornerRadius: theme.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .strokeBorder(theme == .pop ? RemilePop.edge : theme.ink.opacity(0.35), lineWidth: theme == .pop ? 1.5 : 1)
        }
        .accessibilityHidden(true)
    }

    private func color(_ category: StorageUsage.Category) -> Color {
        switch category {
        case .reference: theme == .retro ? theme.accent : RemileStyle.adaptive(RemilePalette.storageReference)
        case .overleaf: RemileStyle.success
        case .other: RemileStyle.adaptive(RemilePalette.storageMetadata)
        case .application: RemileStyle.adaptive(RemilePalette.storageApp)
        }
    }
}
