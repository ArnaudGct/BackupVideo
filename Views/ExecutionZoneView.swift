import SwiftUI

struct ExecutionZoneView: View {
    @Bindable var viewModel: BackupViewModel
    @ViewState private var stopRequested = false
    private var p: BackupProgress { viewModel.progress }
    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if p.isRunning {
                HStack {
                    Label(p.isPaused ? (p.pauseAcknowledged ? "En pause" : "Pause demandée") : p.operationStatus,
                          systemImage: p.isPaused ? "pause.circle" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(Studio.link).font(Studio.font(14, .semibold))
                    Spacer()
                    if viewModel.gentleDiskMode { Label("80 Mio/s cumulés", systemImage: "leaf").foregroundStyle(.secondary) }
                }
                Text(p.currentItemName).font(Studio.font(24, .semibold)).lineLimit(1).truncationMode(.middle).help(p.currentItemName)
                if let url = p.currentDestination {
                    HStack {
                        Image(systemName: "externaldrive").foregroundStyle(Studio.link)
                        DiskPath(url: url)
                    }
                }
                if p.operationStatus == "Copie" || p.publishedFiles != nil {
                    ProgressView(value: p.currentFileProgress, total: 1).accessibilityLabel("Avancement du transfert")
                } else { ProgressView().progressViewStyle(.linear).accessibilityLabel("Opération en cours") }
                HStack {
                    if p.totalBytes > 0 { Text("\(bytes(p.copiedBytes)) / \(bytes(p.totalBytes))") }
                    Spacer()
                    if p.speedMBps > 0 { Text(String(format: "%.1f Mio/s", p.speedMBps)) }
                    if let eta = p.estimatedTimeRemaining, eta.isFinite, eta > 0 {
                        Text("≈ \(Int(eta.rounded(.up))) s")
                    }
                }.monospacedDigit().foregroundStyle(.secondary)
                if !p.currentFileName.isEmpty { Text(p.currentFileName).lineLimit(1).truncationMode(.middle).help(p.currentFileName) }
                if let written = p.writtenFiles {
                    Text("\(written) fichiers écrits · \(p.verifiedFiles ?? 0) vérifiés · \(p.publishedFiles ?? 0) publiés")
                }
                if p.totalProjects > 0 { Text("\(p.completedProjects) sur \(p.totalProjects) montages traités").foregroundStyle(.secondary) }
                Divider()
                HStack {
                    Button(p.isPaused ? "Reprendre" : "Mettre en pause") {
                        if p.isPaused { viewModel.resumeBackup() } else { viewModel.pauseBackup() }
                    }.buttonStyle(StudioButton(primary: true))
                    Button("Arrêter…") { stopRequested = true }.buttonStyle(StudioButton(primary: false))
                }
            } else {
                EmptyWorkspace(icon: "arrow.left.arrow.right", title: "Aucun transfert en cours",
                               text: "Lancez une sauvegarde depuis Préparation ou contrôlez une copie depuis Archives.")
            }
            if !p.logs.isEmpty {
                DisclosureGroup("Journal de diagnostic") {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(p.logs.suffix(100).reversed()) { entry in
                            Text(entry.formattedTime + "  " + entry.message).font(.caption).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.alert("Arrêter l’opération en cours ?", isPresented: $stopRequested) {
            Button("Continuer", role: .cancel) {}
            Button("Arrêter", role: .destructive) { viewModel.stopBackup() }
        } message: { Text("Les copies déjà publiées restent disponibles. Le transfert en cours sera interrompu. Relancez le même plan pour reprendre avec les mêmes emplacements.") }
    }
}
