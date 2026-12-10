import SwiftUI

struct ExecutionZoneView: View {
    @Bindable var viewModel: BackupViewModel
    @ViewState private var stopRequested = false
    @ViewState private var backgroundStopID: UUID? = nil
    @ViewState private var backgroundCommandError: String? = nil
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
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    transferProgress(now: timeline.date)
                }
                if let written = p.writtenFiles {
                    Text("\(written) fichiers écrits · \(p.verifiedFiles ?? 0) contrôlés · \(p.publishedFiles ?? 0) publiés")
                }
                if p.totalProjects > 0 { Text("\(p.completedProjects) sur \(p.totalProjects) montages traités").foregroundStyle(.secondary) }
                Divider()
                HStack {
                    Button(p.isPaused ? "Reprendre" : "Mettre en pause") {
                        if p.isPaused { viewModel.resumeBackup() } else { viewModel.pauseBackup() }
                    }.buttonStyle(StudioButton(primary: true))
                    Button("Arrêter…") { stopRequested = true }.buttonStyle(StudioButton(primary: false))
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if let backup = FinalBackupSnapshot.latest(), backup.isInProgress {
                    if p.isRunning { Divider() }
                    backgroundTransfer(backup)
                } else if !p.isRunning {
                    EmptyWorkspace(icon: "arrow.left.arrow.right", title: "Aucun transfert en cours",
                                   text: "Lancez une sauvegarde depuis Préparation ou contrôlez une copie depuis Archives.")
                }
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
        }.alert("Arrêter le transfert ?", isPresented: $stopRequested) {
            Button("Continuer le transfert", role: .cancel) {}
            Button("Arrêter", role: .destructive) { viewModel.stopBackup() }
        } message: { Text("Les copies terminées restent disponibles. Vous pourrez relancer les transferts restants.") }
    }

    @ViewBuilder private func transferProgress(now: Date) -> some View {
        if p.totalProjects > 0 && p.work.sessionBytes > 0 {
            progressLine("Toute la sauvegarde", fraction: p.work.sessionFraction,
                         eta: p.work.remaining(project: false, now: now))
            if p.work.projectBytes > 0 {
                progressLine("Montage en cours", fraction: p.work.projectFraction,
                             eta: p.work.remaining(project: true, now: now))
            }
        }
        if p.measuringPlan {
            Label("Mesure des fichiers à sauvegarder", systemImage: "list.bullet")
            if !p.planDetail.isEmpty { Text(p.planDetail).foregroundStyle(.secondary) }
        } else {
            if let index = p.itemNumber, let count = p.itemCount, count > 0 {
                Text("Élément \(index) sur \(count)").monospacedDigit().foregroundStyle(.secondary)
                ProgressView(value: Double(index - 1), total: Double(count)).accessibilityLabel("Contrôle des éléments")
            }
            if !p.currentFileName.isEmpty { Text(p.currentFileName).lineLimit(1).truncationMode(.middle).help(p.currentFileName) }
            if p.currentFileTotalBytes > 0 && ["Copie", "Comparaison", "Vérification"].contains(p.operationStatus) {
                let read = min(p.currentFileTotalBytes, max(0, p.currentFileProcessedBytes))
                ProgressView(value: Double(read) / Double(p.currentFileTotalBytes))
                    .accessibilityLabel("Progression du fichier")
                HStack {
                    Text("\(bytes(read)) sur \(bytes(p.currentFileTotalBytes))")
                    Spacer()
                    if p.speedMBps > 0, p.operationStatus == "Copie", now.timeIntervalSince(p.lastActivity) < 10 {
                        Text(String(format: "%.1f Mio/s", p.speedMBps))
                    }
                }.monospacedDigit().foregroundStyle(.secondary)
            }
        }
        let quiet = now.timeIntervalSince(p.lastActivity)
        if quiet >= 10, !p.isPaused, p.operationStatus != "En attente de votre choix" {
            Text("Dernière activité du moteur il y a " + BackupTime.duration(quiet))
                .font(Studio.font(12)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func progressLine(_ title: String, fraction: Double, eta: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(Studio.font(14, .medium))
                Spacer()
                Text("\(Int(floor(fraction * 100))) %").monospacedDigit()
            }
            ProgressView(value: fraction).accessibilityLabel(title)
            if let eta, !p.isPaused, Date().timeIntervalSince(p.lastActivity) < 15 {
                Text("Temps restant estimé · " + BackupTime.duration(eta))
                    .font(Studio.font(12)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private func backgroundTransfer(_ backup: FinalBackupSnapshot) -> some View {
        let command = backup.runID.flatMap { FinalBackupCommand.read(for: $0) }
        let paused = backup.state == "pause"
        let pending = command == .stop || (command == .pause && !paused) || (command == .resume && paused)
        let state: String = switch (backup.state, command) {
        case (_, .stop): "Arrêt demandé"
        case ("active", .pause): "Pause demandée"
        case ("pause", .resume): "Reprise demandée"
        case ("pause", _): "En pause"
        default: "En cours"
        }
        let fraction = backup.totalBytes > 0
            ? Double(max(0, min(backup.completedBytes, backup.totalBytes))) / Double(backup.totalBytes) : 0
        let project = [backup.project, backup.version].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Sauvegarde en arrière-plan", systemImage: "externaldrive")
                    .foregroundStyle(Studio.link).font(Studio.font(14, .semibold))
                Spacer()
                Text(state).foregroundStyle(.secondary)
            }
            if !project.isEmpty {
                Text(project).font(Studio.font(24, .semibold)).lineLimit(1).truncationMode(.middle).help(project)
            }
            if let phase = backup.phase {
                Text([backup.position, phase].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            } else {
                Text(backup.step).textSelection(.enabled)
            }
            if let destination = backup.destination {
                HStack {
                    Image(systemName: "folder").foregroundStyle(Studio.link)
                    DiskPath(url: destination)
                }
            }
            if backup.totalBytes > 0 {
                ProgressView(value: fraction)
                    .accessibilityLabel("Avancement de la sauvegarde en arrière-plan")
            } else {
                ProgressView().progressViewStyle(.linear).accessibilityLabel("Sauvegarde en arrière-plan en cours")
            }
            HStack {
                if backup.totalBytes > 0 {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down)))
                    Text("\(bytes(backup.completedBytes)) / \(bytes(backup.totalBytes))")
                }
                Spacer()
                if !paused, !pending, backup.phase == "Copie", let rate = backup.bytesPerSecond, rate >= 1_024, rate < Double(Int64.max) {
                    Text("\(bytes(Int64(rate)))/s")
                    if let remaining = remainingTime(for: backup, rate: rate) {
                        Text("Temps restant estimé · \(remaining)")
                    }
                }
            }.monospacedDigit().foregroundStyle(.secondary)
            if let file = backup.fileName, !file.isEmpty {
                Text(file).lineLimit(1).truncationMode(.middle).help(file)
            }
            if let written = backup.writtenFiles {
                Text(written == 1 ? "1 fichier écrit" : "\(written) fichiers écrits")
                    .foregroundStyle(.secondary)
            }
            if let run = backup.runID {
                Divider()
                HStack {
                    Button(paused ? "Reprendre" : "Mettre en pause") {
                        requestBackgroundCommand(paused ? .resume : .pause, for: run)
                    }
                    .buttonStyle(StudioButton(primary: true))
                    .disabled(pending)
                    Button("Arrêter…") { backgroundStopID = run }
                        .buttonStyle(StudioButton(primary: false))
                        .disabled(command == .stop)
                }
                if let backgroundCommandError {
                    Text(backgroundCommandError).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert("Arrêter la sauvegarde en arrière-plan ?", isPresented: Binding(
            get: { backgroundStopID != nil },
            set: { if !$0 { backgroundStopID = nil } }
        ), presenting: backgroundStopID) { run in
            Button("Continuer le transfert", role: .cancel) {}
            Button("Arrêter", role: .destructive) { requestBackgroundCommand(.stop, for: run) }
        } message: { _ in
            Text("Les copies terminées restent disponibles.")
        }
    }

    private func requestBackgroundCommand(_ command: FinalBackupCommand, for run: UUID) {
        do {
            try command.request(for: run)
            backgroundCommandError = nil
        } catch {
            backgroundCommandError = error.localizedDescription
        }
    }

    private func remainingTime(for backup: FinalBackupSnapshot, rate: Double) -> String? {
        let estimate = Double(max(0, backup.totalBytes - backup.completedBytes)) / rate
        guard estimate >= 1, estimate < 7 * 86_400 else { return nil }
        return BackupTime.duration(estimate)
    }
}
