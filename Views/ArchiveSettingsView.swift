import SwiftUI

struct ArchiveSettingsView: View {
    @Bindable var viewModel: BackupViewModel
    @ObservedObject var updates: UpdateManager

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            StudioSettingsSection("Origines des montages") {
                ForEach(Array(viewModel.config.sourceURLs.enumerated()), id: \.element) { index, url in
                    HStack {
                        DiskPath(url: url)
                        Spacer()
                        Button("Retirer") { viewModel.removeSourceURL(at: index) }
                    }
                }
                Button { viewModel.addSourceURL() } label: { Label("Ajouter une origine", systemImage: "folder.badge.plus") }
            }
            StudioSettingsSection("Sauvegardes automatiques") {
                Text("Si le dossier de destination existe déjà")
                ValueChoice(prompt: "Action en cas de dossier existant", icon: "folder", selection: $viewModel.collisionPolicy,
                            values: CollisionPolicy.allCases, name: { $0.title })
                Text(viewModel.collisionPolicy.explanation).foregroundStyle(.secondary)
            }
            StudioSettingsSection("Icône du Dock") {
                ValueChoice(prompt: "Progression dans le Dock", icon: "chart.pie", selection: $viewModel.dockScope,
                            values: DockScope.allCases, name: { $0.title })
                if viewModel.dockScope != .hidden {
                    Text("La pastille indique le nombre de montages restants, montage en cours compris.").foregroundStyle(.secondary)
                }
            }
            StudioSettingsSection("Mises à jour") {
                Text(verbatim: "Version installée : \(updates.installed)")
                Button("Rechercher les mises à jour") { Task { await updates.check(manual: true) } }
                    .disabled(updates.checking)
            }
            StudioSettingsSection("Plan par défaut") {
                Text("Ces choix s’appliquent aux montages qui utilisent les réglages généraux.")
                    .foregroundStyle(.secondary)
                InternalStructureConfigView(
                    namingFormat: $viewModel.namingFormat,
                    rushFolderName: $viewModel.rushFolderName,
                    renderFolderName: $viewModel.renderFolderName,
                    renderSubfolderName: $viewModel.renderSubfolderName,
                    useRenderSubfolder: $viewModel.useRenderSubfolder,
                    customCategories: $viewModel.customBackupCategories,
                    showRendersBackup: $viewModel.showRendersBackup,
                    showRushBackup: $viewModel.showRushBackup,
                    rendersDestinationURLs: $viewModel.config.rendersDestinationURLs,
                    rushDestinationURLs: $viewModel.config.rushDestinationURLs,
                    projectsDestinationURLs: $viewModel.config.projectsDestinationURLs,
                    enableRendersBackup: $viewModel.enableRendersBackup,
                    enableRushBackup: $viewModel.enableRushBackup,
                    enableProjectsBackup: $viewModel.enableProjectsBackup,
                    deleteRushsInArchive: $viewModel.deleteRushsInArchive,
                    deleteRendersInArchive: $viewModel.deleteRendersInArchive,
                    onAddRendersDestination: { viewModel.addRendersDestinationURL() },
                    onRemoveRendersDestination: { viewModel.removeRendersDestinationURL(at: $0) },
                    onAddRushDestination: { viewModel.addRushDestinationURL() },
                    onRemoveRushDestination: { viewModel.removeRushDestinationURL(at: $0) },
                    onAddProjectsDestination: { viewModel.addProjectsDestinationURL() },
                    onRemoveProjectsDestination: { viewModel.removeProjectsDestinationURL(at: $0) },
                    onAddCustomDestination: { selectDestination(for: $0) },
                    onRemoveCustomDestination: { id, index in
                        guard let categoryIndex = viewModel.customBackupCategories.firstIndex(where: { $0.id == id }),
                              viewModel.customBackupCategories[categoryIndex].destinationURLs.indices.contains(index) else { return }
                        viewModel.customBackupCategories[categoryIndex].destinationURLs.remove(at: index)
                    },
                    onPersistConfiguration: { viewModel.persistBackupDestinations() }
                )
            }
            StudioSettingsSection("Pendant la copie") {
                Toggle("Mode doux pendant le montage", isOn: $viewModel.gentleDiskMode)
                Text("La copie et la relecture se partagent un débit cible de 80 Mio/s.")
                    .foregroundStyle(.secondary)
            }
            StudioSettingsSection("Après la restauration") {
                Toggle("Proposer la mise à la corbeille des originaux admissibles", isOn: $viewModel.config.deleteOriginalProject)
            }
        }
        .font(Studio.font(14))
        .buttonStyle(StudioButton(primary: false))
        .toggleStyle(.switch)
    }

    private func selectDestination(for categoryID: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Sélectionner"
        guard panel.runModal() == .OK, let url = panel.url,
              let index = viewModel.customBackupCategories.firstIndex(where: { $0.id == categoryID }),
              !viewModel.customBackupCategories[index].destinationURLs.contains(url) else { return }
        BookmarkManager.shared.rememberSelection(url)
        viewModel.customBackupCategories[index].destinationURLs.append(url)
    }

}

private struct StudioSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Studio.font(14, .semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 12) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .background {
                    // Let the panel use the page gutter so headings and controls share a left edge.
                    RoundedRectangle(cornerRadius: 10).fill(Studio.settingsPanel)
                        .padding(.horizontal, -14)
                }
        }
    }
}
