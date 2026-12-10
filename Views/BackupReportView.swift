import SwiftUI

struct BackupReportView: View {
    @Bindable var viewModel: BackupViewModel
    let report: BackupReport
    @Binding var restoreTests: Set<UUID>
    @ViewState private var cleanup = false
    private var candidates: [BackupReport.ProjectResult] { report.results.filter { $0.sourceCleanupEligible } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dernière sauvegarde").font(Studio.font(13, .medium)).foregroundStyle(.secondary)
            ForEach(report.results) { result in
                HStack(spacing: 8) {
                    Image(systemName: result.success && result.warnings.isEmpty ? "checkmark.circle" : "exclamationmark.circle")
                        .foregroundStyle(result.success && result.warnings.isEmpty ? Studio.link : Color.orange)
                    Text(result.project.projectName).font(Studio.font(21, .semibold))
                }
                if let message = result.errorDescription, !message.isEmpty {
                    DisclosureGroup("Sauvegarde incomplète · voir le détail") {
                        Text(message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.foregroundStyle(.orange)
                }
                ForEach(result.published, id: \.destination) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(job.section == .archive
                                     ? (job.fullArchive ? "Archive intégrale" : "Archive avec exclusions")
                                     : "Copie séparée · " + job.label)
                        Text(result.warnings.isEmpty ? "Copie vérifiée" : "Transfert avec réserves").foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(job.receptionName).font(Studio.font(13, .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140, alignment: .leading).help(job.receptionName)
                            DiskPath(url: job.destination)
                        }
                        if !job.exclusions.isEmpty { Text("Exclus · " + job.exclusions.joined(separator: ", ")).foregroundStyle(.secondary) }
                        HStack(spacing: 8) {
                            Button { viewModel.verifyArchive(at: job.destination) } label: { Label("Vérifier", systemImage: "checkmark.shield") }
                                .buttonStyle(StudioButton(primary: true)).accessibilityLabel("Vérifier cette copie")
                            Button { NSWorkspace.shared.activateFileViewerSelecting([job.destination]) } label: {
                                Label("Ouvrir dans le Finder", systemImage: "folder")
                            }.buttonStyle(StudioButton(primary: false)).accessibilityLabel("Ouvrir dans le Finder")
                            Button("Exporter le manifeste…") { viewModel.exportManifest(for: job.destination) }
                                .buttonStyle(StudioButton(primary: false))
                        }
                    }.disabled(viewModel.progress.isRunning).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
                }
                if !result.warnings.isEmpty {
                    DisclosureGroup("Afficher les avertissements") {
                        ForEach(Array(result.warnings.enumerated()), id: \.offset) { _, warning in
                            Text(warning).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.foregroundStyle(.orange)
                }
                if result.fullArchive && result.success {
                    Toggle("J’ai rouvert ce montage et testé un export, sources hors ligne.", isOn: Binding(get: {
                        restoreTests.contains(result.id)
                    }, set: { value in
                        if value { restoreTests.insert(result.id) } else { restoreTests.remove(result.id) }
                    }))
                    Text(restoreTests.contains(result.id) ? "Essai de restauration confirmé pour ce montage." : "Pour cet essai, ouvrez une copie de travail de l’archive. Adobe peut écrire son journal à côté du projet.")
                        .font(Studio.font(13)).foregroundStyle(.secondary)
                }
                if viewModel.config.deleteOriginalProject && !result.sourceCleanupEligible {
                    Text("Original conservé. La copie intégrale sans réserve et l’indépendance physique des supports sont requises.")
                        .font(Studio.font(13)).foregroundStyle(.secondary)
                }
                Divider()
            }
            if !candidates.isEmpty {
                Button("Examiner la mise à la corbeille…") { cleanup = true }
                    .buttonStyle(StudioButton(primary: false)).disabled(!candidates.allSatisfy { restoreTests.contains($0.id) })
            }
        }.alert("Mettre les originaux à la corbeille ?", isPresented: $cleanup) {
            Button("Conserver les originaux", role: .cancel) {}
            Button("Mettre à la corbeille", role: .destructive) {
                viewModel.confirmDeletionAndFinish(restorationConfirmed: candidates.allSatisfy { restoreTests.contains($0.id) })
            }
        } message: { Text("BackupVideo vérifiera de nouveau chaque copie avant de déplacer les originaux sélectionnés (" + String(candidates.count) + ").") }
    }
}
