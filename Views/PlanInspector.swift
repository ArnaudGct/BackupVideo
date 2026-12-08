import SwiftUI
import AppKit

struct PlanInspector: View {
    @Binding var project: VideoProject
    @Bindable var viewModel: BackupViewModel
    @Binding var edited: CopySection?
    @ViewState private var children: [String] = []
    private var settings: ProjectSettings { project.customSettings ?? viewModel.globalSettings }
    private var plan: Result<BackupProjectPlan, Error> { Result { try BackupProjectPlan(project: project, settings: settings) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan du montage").font(Studio.font(12, .medium)).foregroundStyle(.secondary)
                    Text(project.projectName).font(Studio.font(22, .semibold)).lineLimit(1).truncationMode(.middle).help(project.projectName)
                }
                Spacer()
                Button("Calculer la taille") { viewModel.measureProject(project) }
                    .buttonStyle(StudioButton(primary: false))
            }
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                DiskPath(url: project.url)
                if project.totalSize != nil { Text(project.sizeFormatted).font(Studio.font(12)).foregroundStyle(.secondary) }
            }.font(Studio.font(13))
            switch plan {
            case .success(let plan):
                let sections: [CopySection] = [.archive] + (settings.showRushBackup ? [.rush] : []) + (settings.showRendersBackup ? [.render] : []) + settings.customBackupCategories.map { .custom($0.id) }
                ForEach(sections, id: \.self) { section in
                    let jobs = plan.jobs.filter { $0.section == section }
                    VStack(alignment: .leading, spacing: 7) {
                        Button { edited = edited == section ? nil : section } label: {
                            HStack(spacing: 9) {
                                Image(systemName: section == .archive ? "archivebox" : "folder")
                                    .foregroundStyle(Studio.link).frame(width: 17)
                                Text(title(section)).font(Studio.font(15, .semibold)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(scope(section, jobs: jobs, archive: plan.jobs.first { $0.section == .archive }))
                                    .foregroundStyle(.secondary).font(Studio.font(12))
                                Image(systemName: edited == section ? "chevron.up" : "chevron.down").font(.caption2)
                            }.contentShape(Rectangle()).frame(minHeight: 28)
                        }.buttonStyle(.plain).accessibilityLabel("Modifier " + title(section))
                        ForEach(jobs, id: \.destination) { job in
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                                Text(job.receptionName).font(Studio.font(12, .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140, alignment: .leading).help(job.receptionName)
                                DiskPath(url: job.destination)
                            }.padding(.leading, 26).font(Studio.font(13))
                            if section == .archive {
                                let contents = children.filter { !job.exclusions.contains($0) }
                                if !contents.isEmpty {
                                    Text("Inclus · " + contents.joined(separator: ", ")).font(Studio.font(12)).foregroundStyle(.secondary)
                                        .lineLimit(2).help(contents.joined(separator: "\n")).padding(.leading, 26)
                                }
                                if !job.exclusions.isEmpty {
                                    Text("Exclus · " + job.exclusions.joined(separator: ", ")).font(Studio.font(12)).foregroundStyle(.orange).padding(.leading, 26)
                                }
                            }
                        }
                        if edited == section { editor(section) }
                    }.padding(.vertical, 7)
                    Divider()
                }
                ForEach(plan.incomplete, id: \.self) { Label($0, systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
                if plan.jobs.isEmpty && plan.incomplete.isEmpty { Text("Activez au moins une copie pour ce montage.").foregroundStyle(.secondary) }
            case .failure(let error): Text(error.localizedDescription).foregroundStyle(.red)
            }
        }
        .task(id: project.id) {
            let url = project.url
            let names = await Task.detached(priority: .utility) {
                (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
            }.value
            if !Task.isCancelled { children = names }
        }

    }

    private func title(_ section: CopySection) -> String {
        switch section {
        case .archive: "Archive du montage"
        case .rush: settings.rushFolderName
        case .render: settings.useRenderSubfolder && !settings.renderSubfolderName.isEmpty ? settings.renderFolderName + "/" + settings.renderSubfolderName : settings.renderFolderName
        case .custom(let id): settings.customBackupCategories.first { $0.id == id }?.relativePath ?? ""
        }
    }

    private func scope(_ section: CopySection, jobs: [BackupJob], archive: BackupJob?) -> String {
        if section == .archive {
            guard let archive else { return enabled(section) ? "Destination requise" : "Désactivée" }
            return archive.exclusions.isEmpty ? "Intégrale" : "Avec exclusions"
        }
        if !jobs.isEmpty { return "\(jobs.count) copie\(jobs.count > 1 ? "s" : "") séparée\(jobs.count > 1 ? "s" : "")" }
        if enabled(section) { return "Destination requise" }
        let path = title(section)
        guard let archive, !archive.exclusions.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return "Hors copie" }
        return "Dans l’archive"
    }

    private func update(_ body: (inout ProjectSettings) -> Void) {
        var next = settings
        body(&next)
        project.customSettings = next
    }
    private func enabled(_ section: CopySection) -> Bool {
        switch section {
        case .archive: settings.enableProjectsBackup
        case .rush: settings.enableRushBackup
        case .render: settings.enableRendersBackup
        case .custom(let id): settings.customBackupCategories.first { $0.id == id }?.isEnabled == true
        }
    }
    private func destinations(_ section: CopySection) -> [URL] {
        switch section {
        case .archive: settings.projectsDestinationURLs
        case .rush: settings.rushDestinationURLs
        case .render: settings.rendersDestinationURLs
        case .custom(let id): settings.customBackupCategories.first { $0.id == id }?.destinationURLs ?? []
        }
    }
    private func configure(_ section: CopySection, enabled: Bool, urls: [URL]) {
        update { s in
            switch section {
            case .archive: s.enableProjectsBackup = enabled; s.projectsDestinationURLs = urls
            case .rush: s.enableRushBackup = enabled; s.rushDestinationURLs = urls
            case .render: s.enableRendersBackup = enabled; s.rendersDestinationURLs = urls
            case .custom(let id):
                if let i = s.customBackupCategories.firstIndex(where: { $0.id == id }) {
                    s.customBackupCategories[i].isEnabled = enabled
                    s.customBackupCategories[i].destinationURLs = urls
                }
            }
        }
    }
    private func editor(_ section: CopySection) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Modifications mémorisées pour ce montage").font(Studio.font(12, .medium)).foregroundStyle(Studio.link)
            Toggle(section == .archive ? "Archiver le montage" : "Copier séparément", isOn: Binding(get: { enabled(section) }, set: {
                configure(section, enabled: $0, urls: destinations(section))
            }))
            if section != .archive {
                Toggle("Exclure de l’archive du montage", isOn: Binding(get: {
                    switch section {
                    case .rush: return settings.deleteRushsInArchive
                    case .render: return settings.deleteRendersInArchive
                    case .custom(let id): return settings.customBackupCategories.first { $0.id == id }?.excludeFromArchive == true
                    case .archive: return false
                    }
                }, set: { value in update { s in
                    switch section {
                    case .rush: s.deleteRushsInArchive = value
                    case .render: s.deleteRendersInArchive = value
                    case .custom(let id):
                        if let i = s.customBackupCategories.firstIndex(where: { $0.id == id }) { s.customBackupCategories[i].excludeFromArchive = value }
                    case .archive: break
                    }
                }}))
            }
            ForEach(destinations(section), id: \.self) { url in
                HStack {
                    DiskPath(url: url).font(Studio.font(13))
                    Spacer()
                    Button("Retirer") { configure(section, enabled: enabled(section), urls: destinations(section).filter { $0 != url }) }
                }
            }
            Button { choose(section) } label: { Label("Ajouter une destination…", systemImage: "plus") }
        }.buttonStyle(StudioButton(primary: false)).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
    }
    private func choose(_ section: CopySection) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var urls = destinations(section)
        for url in panel.urls {
            BookmarkManager.shared.rememberSelection(url)
            BookmarkManager.shared.saveBookmark(for: url, key: url.path)
            if !urls.contains(url) { urls.append(url) }
        }
        configure(section, enabled: true, urls: urls)
    }
}
