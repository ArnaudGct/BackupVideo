import SwiftUI

struct ProjectListView: View {
    @Bindable var viewModel: BackupViewModel
    @Binding var focus: URL?
    @ViewState private var editingProject: VideoProject?

    private var demo: URL? {
        let root = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Démonstration")
        return Bundle.main.bundleIdentifier == "com.arnaudgct.BackupVideo.development"
            && FileManager.default.fileExists(atPath: root.appendingPathComponent("Montages").path) ? root : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.projects.isEmpty {
                EmptyWorkspace(icon: "square.stack.3d.up", title: "Choisir les montages à archiver",
                    text: "Ajoutez le dossier qui contient vos projets. Chaque montage apparaîtra avec son propre plan de copie.")
                HStack {
                    Button("Ajouter une origine…") { viewModel.addSourceURL() }.buttonStyle(StudioButton(primary: true))
                    if let demo, viewModel.config.sourceURLs.isEmpty {
                        Button("Essayer la démonstration") { viewModel.loadDemo(demo) }.buttonStyle(StudioButton(primary: false))
                    }
                }
            } else {
                HStack {
                    SectionTitle("Montages")
                    Text("\(viewModel.projects.count)").foregroundStyle(.secondary).font(Studio.font(14))
                }
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        ProjectSelectionCheckbox(included: viewModel.projects.filter(\.isSelected).count,
                                                 total: viewModel.projects.count, select: viewModel.setAllSelected)
                            .fixedSize().frame(width: 18)
                        Text("Projet").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Client").frame(width: 92, alignment: .leading)
                        Text("Plan").frame(width: 94, alignment: .leading)
                    }.padding(.leading, 12).padding(.trailing, 22)
                        .font(Studio.font(12, .medium)).foregroundStyle(.secondary).frame(height: 28)
                        .background(Studio.panel)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach($viewModel.projects) { $project in
                                HStack(spacing: 12) {
                                    Toggle("Inclure " + project.projectName, isOn: Binding(
                                        get: { project.isSelected },
                                        set: { include in
                                            project.isSelected = include
                                            if include { focus = project.id }
                                        }
                                    ))
                                        .labelsHidden().toggleStyle(.checkbox).frame(width: 18)
                                    Button {
                                        focus = project.id
                                        editingProject = project
                                    } label: {
                                        HStack {
                                            Text(project.projectName).font(Studio.font(14, focus == project.id ? .semibold : .regular))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            Text(project.clientName).frame(width: 92, alignment: .leading).foregroundStyle(.secondary)
                                            Text(project.customSettings == nil ? "Général" : "Personnalisé")
                                                .frame(width: 80, alignment: .leading)
                                                .foregroundStyle(project.customSettings == nil ? Color.secondary : Studio.link)
                                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                                        }.lineLimit(1).truncationMode(.middle).frame(height: 36).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help("Paramètres du montage · " + project.url.path)
                                }.padding(.horizontal, 12).background(focus == project.id ? Studio.link.opacity(0.08) : Studio.paper)
                                Divider()
                            }
                        }
                    }.frame(height: min(148, CGFloat(viewModel.projects.count) * 37))
                }.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Studio.line)).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if viewModel.scanInProgress { ProgressView("Analyse des origines…").controlSize(.small) }
            if !viewModel.scanIssues.isEmpty {
                DisclosureGroup("Emplacements à contrôler") {
                    ForEach(viewModel.scanIssues, id: \.self) { Text($0).textSelection(.enabled) }
                }
            } else if viewModel.projects.isEmpty && !viewModel.scanSummary.isEmpty {
                Text(viewModel.scanSummary).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editingProject) { selection in
            if let index = viewModel.projects.firstIndex(where: { $0.id == selection.id }) {
                ProjectConfigModal(project: $viewModel.projects[index], globalSettings: viewModel.globalSettings, viewModel: viewModel)
            }
        }
    }
}

private struct ProjectSelectionCheckbox: View {
    let included: Int
    let total: Int
    let select: (Bool) -> Void

    var body: some View {
        // These two bounds express off, mixed and on. A single write saves the entire batch.
        let allIncluded = Binding(get: { included == total }, set: select)
        let anyIncluded = Binding<Bool>.constant(included > 0)
        Toggle("Inclure tous les montages", sources: [allIncluded, anyIncluded], isOn: \.self)
            .labelsHidden().toggleStyle(.checkbox)
            .help("Sélectionner ou désélectionner tous les montages")
    }
}

extension BackupViewModel {
    func loadDemo(_ root: URL) {
        guard Bundle.main.bundleIdentifier == "com.arnaudgct.BackupVideo.development", config.sourceURLs.isEmpty else { return }
        let source = root.appendingPathComponent("Montages", isDirectory: true)
        let archive = root.appendingPathComponent("Archives de démonstration", isDirectory: true)
        for url in [source, archive] {
            BookmarkManager.shared.rememberSelection(url)
        }
        config.sourceURLs = [source]
        config.projectsDestinationURLs = [archive]
        enableRendersBackup = false
        enableRushBackup = false
        BookmarkManager.shared.saveBookmarks(for: [source], key: "sourceURLs")
        persistBackupDestinations()
        scanProjects()
    }
}
