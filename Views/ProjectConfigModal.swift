import SwiftUI

struct ProjectConfigModal: View {
    @Environment(\.dismiss) var dismiss
    @Binding var project: VideoProject
    let globalSettings: ProjectSettings
    @Bindable var viewModel: BackupViewModel
    
    @ViewState private var followsGeneral: Bool
    @ViewState private var localSettings: ProjectSettings

    init(project: Binding<VideoProject>, globalSettings: ProjectSettings, viewModel: BackupViewModel) {
        self._project = project
        self.globalSettings = globalSettings
        self.viewModel = viewModel
        _localSettings = State(initialValue: project.wrappedValue.customSettings ?? globalSettings)
        _followsGeneral = State(initialValue: project.wrappedValue.customSettings == nil)
    }

    private var usesGeneralPlan: Bool { followsGeneral && localSettings == globalSettings }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Paramètres du montage").font(Studio.font(13, .medium)).foregroundStyle(.secondary)
                    Text(project.projectName).font(Studio.font(21, .semibold))
                        .lineLimit(2).help(project.projectName)
                    Text(project.clientName + " · " + (usesGeneralPlan ? "Plan général" : "Plan personnalisé"))
                        .font(Studio.font(13)).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(18)
            Divider()
            ScrollView {
                InternalStructureConfigView(
                    projectTitle: project.projectName,
                    namingFormat: .constant(viewModel.namingFormat),
                    rushFolderName: $localSettings.rushFolderName,
                    renderFolderName: $localSettings.renderFolderName,
                    renderSubfolderName: $localSettings.renderSubfolderName,
                    useRenderSubfolder: $localSettings.useRenderSubfolder,
                    customCategories: $localSettings.customBackupCategories,
                    showRendersBackup: $localSettings.showRendersBackup,
                    showRushBackup: $localSettings.showRushBackup,
                    rendersDestinationURLs: $localSettings.rendersDestinationURLs,
                    rushDestinationURLs: $localSettings.rushDestinationURLs,
                    projectsDestinationURLs: $localSettings.projectsDestinationURLs,
                    enableRendersBackup: $localSettings.enableRendersBackup,
                    enableRushBackup: $localSettings.enableRushBackup,
                    enableProjectsBackup: $localSettings.enableProjectsBackup,
                    deleteRushsInArchive: $localSettings.deleteRushsInArchive,
                    deleteRendersInArchive: $localSettings.deleteRendersInArchive,
                    onAddRendersDestination: { selectFolder(for: \.rendersDestinationURLs) },
                    onRemoveRendersDestination: { localSettings.rendersDestinationURLs.remove(at: $0) },
                    onAddRushDestination: { selectFolder(for: \.rushDestinationURLs) },
                    onRemoveRushDestination: { localSettings.rushDestinationURLs.remove(at: $0) },
                    onAddProjectsDestination: { selectFolder(for: \.projectsDestinationURLs) },
                    onRemoveProjectsDestination: { localSettings.projectsDestinationURLs.remove(at: $0) },
                    onAddCustomDestination: { selectFolder(forCustomCategory: $0) },
                    onRemoveCustomDestination: { id, index in
                        guard let categoryIndex = localSettings.customBackupCategories.firstIndex(where: { $0.id == id }),
                              localSettings.customBackupCategories[categoryIndex].destinationURLs.indices.contains(index) else { return }
                        localSettings.customBackupCategories[categoryIndex].destinationURLs.remove(at: index)
                    },
                    onPersistConfiguration: { }
                )
                    .padding(18)
            }
            Divider()
            HStack {
                if !usesGeneralPlan {
                    Button("Revenir au plan général") {
                        localSettings = globalSettings
                        followsGeneral = true
                    }.buttonStyle(StudioButton(primary: false))
                }
                Spacer()
                Button("Annuler") { dismiss() }
                    .buttonStyle(StudioButton(primary: false)).keyboardShortcut(.cancelAction)
                Button("Enregistrer") {
                    project.customSettings = usesGeneralPlan ? nil : localSettings
                    dismiss()
                }.buttonStyle(StudioButton(primary: true)).keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .frame(width: 610, height: min(610, (NSScreen.main?.visibleFrame.height ?? 800) - 100))
    }

    private func selectFolder(for keyPath: WritableKeyPath<ProjectSettings, [URL]>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        
        if panel.runModal() == .OK, let url = panel.url {
            BookmarkManager.shared.rememberSelection(url)
            BookmarkManager.shared.saveBookmark(for: url, key: url.path)
            localSettings[keyPath: keyPath].append(url)
        }
    }

    private func selectFolder(forCustomCategory id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let url = panel.url,
           let index = localSettings.customBackupCategories.firstIndex(where: { $0.id == id }),
           !localSettings.customBackupCategories[index].destinationURLs.contains(url) {
            BookmarkManager.shared.rememberSelection(url)
            localSettings.customBackupCategories[index].destinationURLs.append(url)
        }
    }

}
