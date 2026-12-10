import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum CollisionResolution: String {
    case replace
    case merge
    case skip
}

@MainActor
@Observable
class BackupViewModel {
    private var isRestoringConfiguration = false

    var config = BackupConfiguration() {
        didSet {
            guard !isRestoringConfiguration else { return }
            persistGlobalConfigurationMetadata()
        }
    }
    var gentleDiskMode: Bool = (UserDefaults.standard.object(forKey: "gentleDiskMode") as? Bool ?? true) {
        didSet { UserDefaults.standard.set(gentleDiskMode, forKey: "gentleDiskMode") }
    }
    var scanInProgress = false
    var scanSummary = ""
    var scanIssues: [String] = []
    var lastAuditedURL: URL?
    var archiveAuditMessage = ""
    var showArchiveAudit = false
    private var activeIOLimit: Int64?
    var projects: [VideoProject] = [] {
        didSet { ProjectStateStore.shared.save(projects) }
    }
    var progress = BackupProgress() { didSet { updateDock() } }
    var collisionPolicy = CollisionPolicy(rawValue: UserDefaults.standard.string(forKey: "collisionPolicy") ?? "") ?? .merge {
        didSet { UserDefaults.standard.set(collisionPolicy.rawValue, forKey: "collisionPolicy") }
    }
    var dockScope = DockScope(rawValue: UserDefaults.standard.string(forKey: "dockScope") ?? "") ?? .session {
        didSet { UserDefaults.standard.set(dockScope.rawValue, forKey: "dockScope"); updateDock() }
    }

    private func updateDock() {
        let p = progress
        let count = p.isRunning && dockScope != .hidden ? max(0, p.totalProjects - p.completedProjects) : 0
        let fraction = dockScope == .project ? p.work.projectFraction : p.work.sessionFraction
        BackupDock.shared.update(count: count, progress: count > 0 && p.work.sessionBytes > 0 ? floor(fraction * 100) / 100 : nil)
    }

    var customBackupCategories: [CustomBackupCategory] = [] {
        didSet { saveCustomBackupCategories() }
    }

    var rushFolderName: String = UserDefaults.standard.string(forKey: "rushFolderName") ?? "Rushs" {
        didSet { UserDefaults.standard.set(rushFolderName, forKey: "rushFolderName") }
    }
    var renderFolderName: String = UserDefaults.standard.string(forKey: "renderFolderName") ?? "Rendus" {
        didSet { UserDefaults.standard.set(renderFolderName, forKey: "renderFolderName") }
    }
    var renderSubfolderName: String = UserDefaults.standard.string(forKey: "renderSubfolderName") ?? "" {
        didSet { UserDefaults.standard.set(renderSubfolderName, forKey: "renderSubfolderName") }
    }
    
    var namingFormat: ProjectNamingFormat = ProjectNamingFormat(rawValue: UserDefaults.standard.string(forKey: "namingFormat") ?? "") ?? .client_project {
        didSet {
            UserDefaults.standard.set(namingFormat.rawValue, forKey: "namingFormat")
            scanProjects() // Rescan if format changes
        }
    }
    var useRenderSubfolder: Bool = UserDefaults.standard.object(forKey: "useRenderSubfolder") as? Bool ?? false {
        didSet { UserDefaults.standard.set(useRenderSubfolder, forKey: "useRenderSubfolder") }
    }
    
    var deleteRushsInArchive: Bool = UserDefaults.standard.object(forKey: "deleteRushsInArchive") as? Bool ?? false {
        didSet { UserDefaults.standard.set(deleteRushsInArchive, forKey: "deleteRushsInArchive") }
    }
    
    var deleteRendersInArchive: Bool = UserDefaults.standard.object(forKey: "deleteRendersInArchive") as? Bool ?? false {
        didSet { UserDefaults.standard.set(deleteRendersInArchive, forKey: "deleteRendersInArchive") }
    }
    
    var enableRendersBackup: Bool = UserDefaults.standard.object(forKey: "enableRendersBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableRendersBackup, forKey: "enableRendersBackup") }
    }
    var enableProjectsBackup: Bool = UserDefaults.standard.object(forKey: "enableProjectsBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableProjectsBackup, forKey: "enableProjectsBackup") }
    }
    var enableRushBackup: Bool = UserDefaults.standard.object(forKey: "enableRushBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enableRushBackup, forKey: "enableRushBackup") }
    }
    var showRendersBackup: Bool = UserDefaults.standard.object(forKey: "showRendersBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showRendersBackup, forKey: "showRendersBackup") }
    }
    var showRushBackup: Bool = UserDefaults.standard.object(forKey: "showRushBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showRushBackup, forKey: "showRushBackup") }
    }
    var rendersFolderIsBackup: Bool = UserDefaults.standard.object(forKey: "rendersFolderIsBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(rendersFolderIsBackup, forKey: "rendersFolderIsBackup") }
    }
    var rushFolderIsBackup: Bool = UserDefaults.standard.object(forKey: "rushFolderIsBackup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(rushFolderIsBackup, forKey: "rushFolderIsBackup") }
    }
    
    var globalSettings: ProjectSettings {
        ProjectSettings(
            rendersDestinationURLs: config.rendersDestinationURLs,
            projectsDestinationURLs: config.projectsDestinationURLs,
            rushDestinationURLs: config.rushDestinationURLs,
            customBackupCategories: customBackupCategories,
            enableRendersBackup: enableRendersBackup,
            enableProjectsBackup: enableProjectsBackup,
            enableRushBackup: enableRushBackup,
            showRendersBackup: showRendersBackup,
            showRushBackup: showRushBackup,
            rendersFolderIsBackup: rendersFolderIsBackup,
            rushFolderIsBackup: rushFolderIsBackup,
            deleteRushsInArchive: deleteRushsInArchive,
            deleteRendersInArchive: deleteRendersInArchive,
            rushFolderName: rushFolderName,
            renderFolderName: renderFolderName,
            renderSubfolderName: renderSubfolderName,
            useRenderSubfolder: useRenderSubfolder
        )
    }

    init() {
        // Do not persist the empty default paths before restoreBookmarks has read
        // the existing preferences (especially when a disk is offline).
        isRestoringConfiguration = true
        defer { isRestoringConfiguration = false }
        config.deleteOriginalProject = UserDefaults.standard.bool(forKey: "deleteOriginalProject")

        let unifiedFoldersMigrationKey = "unifiedFolderBackupModelInitialized"
        if !UserDefaults.standard.bool(forKey: unifiedFoldersMigrationKey) {
            // Conserve le comportement exact de l'ancien couple « type + activée ».
            enableRushBackup = rushFolderIsBackup && enableRushBackup
            enableRendersBackup = rendersFolderIsBackup && enableRendersBackup
            rushFolderIsBackup = true
            rendersFolderIsBackup = true
            UserDefaults.standard.set(true, forKey: unifiedFoldersMigrationKey)
        }

        let migrationKey = "dynamicArchiveExclusionsInitialized"
        if !UserDefaults.standard.bool(forKey: migrationKey) {
            // Missing keys already default to false; never reset an explicit choice.
            UserDefaults.standard.set(true, forKey: migrationKey)
        }
    }
    
    var showConfirmationDialog: Bool = false
    var showArchiveConfigPopover: Bool = false
    
    var backupReport: BackupReport?
    var showReportDialog: Bool = false
    
    private var backupTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    
    private var pauseCheckpoint: @Sendable () async throws -> Void {
        { [weak self] in
            while await self?.acknowledgePause() == true {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            try Task.checkCancellation()
        }
    }

    private var displayStatus: @Sendable (BackupTransferStatus) -> Void {
        { [weak self] value in Task { @MainActor in
            guard let self, self.progress.isRunning else { return }
            self.handleTransferStatus(value)
        } }
    }

    func setAllSelected(_ selected: Bool) {
        projects = projects.map { project in
            var result = project
            result.isSelected = selected
            return result
        }
    }

    func measureProject(_ project: VideoProject) {
        guard !progress.isRunning, !scanInProgress else { return }
        scanInProgress = true
        scanGeneration += 1
        let generation = scanGeneration
        scanTask = Task(priority: .utility) {
            defer { if generation == scanGeneration { scanInProgress = false } }
            do {
                let bytes = try await fileManagerService.measuredSize(at: project.url)
                if generation == scanGeneration, let index = projects.firstIndex(where: { $0.id == project.id }) {
                    projects[index].totalSize = bytes
                }
            } catch { if !Task.isCancelled { scanIssues.append(error.localizedDescription) } }
        }
    }

    func exportManifest() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choisissez l’archive dont vous souhaitez emporter le manifeste."
        guard panel.runModal() == .OK, let archive = panel.url else { return }
        exportManifest(for: archive)
    }

    func exportManifest(for archive: URL) {
        let save = NSSavePanel()
        save.nameFieldStringValue = archive.lastPathComponent + ".manifest.json"
        guard save.runModal() == .OK, let target = save.url else { return }
        do {
            let transaction = try ArchiveTransaction(archive, readOnly: true)
            try withExtendedLifetime(transaction) {
                let root = BackupPaths.canonicalURL(archive).pathComponents
                let output = BackupPaths.canonicalURL(target).pathComponents
                guard !output.starts(with: root), !output.starts(with: transaction.state.pathComponents) else {
                    throw BackupIssue("Enregistrer le manifeste à côté de l’archive.")
                }
                try Data(contentsOf: transaction.manifest).write(to: target, options: .atomic)
            }
        } catch { errorMessage = error.localizedDescription; showErrorAlert = true }
    }

    func verifyExistingArchive() {
        guard !progress.isRunning, !scanInProgress else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.message = "Choisissez le dossier archivé ou le fichier sauvegardé."
        guard panel.runModal() == .OK, let archive = panel.url else { return }
        verifyArchive(at: archive)
    }

    func verifyArchive(at archive: URL) {
        guard !progress.isRunning, !scanInProgress else { return }
        var portable: URL?
        if !FileManager.default.fileExists(atPath: ArchiveTransaction.stateURL(for: archive).path) {
            let picker = NSOpenPanel()
            picker.showsHiddenFiles = true
            picker.allowedContentTypes = [.json]
            picker.message = "Sélectionnez le manifeste JSON associé à cette archive déplacée."
            guard picker.runModal() == .OK, let url = picker.url else { return }
            portable = url
        }
        progress = BackupProgress()
        progress.isRunning = true
        progress.operationStatus = "Vérification"
        progress.currentDestination = archive
        progress.currentItemName = archive.lastPathComponent
        let rate: Int64? = gentleDiskMode ? 80 * 1_048_576 : nil
        backupTask = Task {
            defer { progress.isRunning = false; backupTask = nil }
            do {
                let receipt = try await fileManagerService.verifyArchive(at: archive, receiptURL: portable, rate: rate, checkPause: pauseCheckpoint, status: displayStatus)
                archiveAuditMessage = "\(receipt.items.count) éléments contrôlés."
                if receipt.reservations > 0 { archiveAuditMessage += " Avertissements : \(receipt.reservations)." }
                if !receipt.exclusions.isEmpty { archiveAuditMessage += " Dossiers exclus : \(receipt.exclusions.count)." }
                if receipt.accessGrantObserved {
                    archiveAuditMessage += " macOS a ajouté une autorisation d’accès au dossier depuis sa sélection dans le Finder. Les autres métadonnées et les contenus ont été contrôlés."
                }
            } catch is CancellationError { archiveAuditMessage = "Contrôle interrompu." }
            catch { archiveAuditMessage = "Contrôle incomplet. " + error.localizedDescription }
            lastAuditedURL = archive
            showArchiveAudit = true
        }
    }


    private func acknowledgePause() -> Bool {
        if progress.isPaused && !progress.pauseAcknowledged { progress.pauseAcknowledged = true }
        return progress.isPaused
    }

    func pauseBackup() {
        progress.isPaused = true
        progress.work.setWaiting(true)
    }
    
    func resumeBackup() {
        progress.work.setWaiting(collisionAlert != nil)
        lastProgressDate = nil
        lastCopiedBytes = progress.copiedBytes
        progress.pauseAcknowledged = false
        progress.isPaused = false
    }
    
    func stopBackup() {
        progress.isStopped = true
        progress.pauseAcknowledged = false
        progress.isPaused = false
        backupTask?.cancel()
        if let sheet = collisionAlert?.window {
            if let parent = sheet.sheetParent { parent.endSheet(sheet, returnCode: .abort) }
            else if NSApp.modalWindow === sheet { NSApp.stopModal(withCode: .abort) }
        }
    }
    
    private var collisionAlert: NSAlert?

    var showErrorAlert: Bool = false
    var errorMessage: String = ""
    
    var confirmationMessage: String {
        projects.filter(\.isSelected).map { project in
            let settings = project.customSettings ?? globalSettings
            do {
                let plan = try BackupProjectPlan(project: project, settings: settings)
                var lines = [project.url.lastPathComponent]
                lines += plan.jobs.map { $0.label + " → " + $0.destination.path }
                lines += plan.incomplete
                for exclusion in archiveExclusions(for: settings) where settings.enableProjectsBackup {
                    let covered = plan.jobs.contains { job in
                        !job.fullArchive && job.source != project.url &&
                        (job.label == exclusion.path || exclusion.path.hasPrefix(job.label + "/"))
                    }
                    lines.append(exclusion.path + (covered ? " · copie séparée" : " · exclu de toutes les copies intégrales de ce dossier"))
                }
                return lines.joined(separator: "\n")
            } catch { return project.url.lastPathComponent + " · " + error.localizedDescription }
        }.joined(separator: "\n\n")
    }

    private func archiveExclusions(for settings: ProjectSettings) -> [(name: String, path: String)] {
        var exclusions: [(String, String)] = []
        if settings.showRushBackup && settings.deleteRushsInArchive {
            exclusions.append((displayFolderPath(from: settings.rushFolderName), settings.rushFolderName))
        }
        if settings.showRendersBackup && settings.deleteRendersInArchive {
            let renderPath = settings.useRenderSubfolder && !settings.renderSubfolderName.isEmpty
                ? settings.renderFolderName + "/" + settings.renderSubfolderName
                : settings.renderFolderName
            exclusions.append((displayFolderPath(from: renderPath), renderPath))
        }
        exclusions.append(contentsOf: settings.customBackupCategories
            .filter(\.excludeFromArchive)
            .map { ($0.pathComponents.joined(separator: " / "), $0.relativePath) })
        return exclusions
    }

    private func displayFolderPath(from path: String) -> String {
        path.split(separator: "/").map(String.init).joined(separator: " / ")
    }

    private func folderName(from path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
    
    private let fileManagerService = FileManagerService()
    
    func addSourceURL() {
        if let url = showOpenPanel() {
            guard !config.sourceURLs.contains(url) else { return }
            config.sourceURLs.append(url)
            BookmarkManager.shared.saveBookmarks(for: config.sourceURLs, key: "sourceURLs")
            scanProjects()
        }
    }

    func removeSourceURL(at index: Int) {
        guard config.sourceURLs.indices.contains(index) else { return }
        config.sourceURLs.remove(at: index)
        BookmarkManager.shared.saveBookmarks(for: config.sourceURLs, key: "sourceURLs")
        scanProjects()
    }

    func addCustomBackupCategory(parentPath: [String] = []) {
        var folderName = "Nouveau dossier"
        var suffix = 2
        while allConfiguredFolderPaths.contains(parentPath + [folderName]) {
            folderName = "Nouveau dossier \(suffix)"
            suffix += 1
        }
        customBackupCategories.append(CustomBackupCategory(name: folderName, pathComponents: parentPath + [folderName], isEnabled: false))
    }

    func removeCustomBackupCategory(id: UUID) {
        customBackupCategories.removeAll { $0.id == id }
    }

    func persistBackupDestinations() {
        BookmarkManager.shared.saveBookmarks(for: config.rendersDestinationURLs, key: "rendersDestinationURLs")
        BookmarkManager.shared.saveBookmarks(for: config.projectsDestinationURLs, key: "projectsDestinationURLs")
        BookmarkManager.shared.saveBookmarks(for: config.rushDestinationURLs, key: "rushDestinationURLs")
        saveCustomBackupCategories()
    }

    var allConfiguredFolderPaths: [[String]] {
        var paths = customBackupCategories.map(\.pathComponents)
        paths.append(pathComponents(from: rushFolderName))
        var renderPath = pathComponents(from: renderFolderName)
        if useRenderSubfolder { renderPath += pathComponents(from: renderSubfolderName) }
        paths.append(renderPath)
        return paths.filter { !$0.isEmpty }
    }
    
    func addRendersDestinationURL() {
        if let url = showOpenPanel() {
            config.rendersDestinationURLs.append(url)
            BookmarkManager.shared.saveBookmarks(for: config.rendersDestinationURLs, key: "rendersDestinationURLs")
        }
    }
    
    func removeRendersDestinationURL(at index: Int) {
        guard config.rendersDestinationURLs.indices.contains(index) else { return }
        config.rendersDestinationURLs.remove(at: index)
        BookmarkManager.shared.saveBookmarks(for: config.rendersDestinationURLs, key: "rendersDestinationURLs")
    }
    
    func addProjectsDestinationURL() {
        if let url = showOpenPanel() {
            config.projectsDestinationURLs.append(url)
            BookmarkManager.shared.saveBookmarks(for: config.projectsDestinationURLs, key: "projectsDestinationURLs")
        }
    }
    
    func removeProjectsDestinationURL(at index: Int) {
        guard config.projectsDestinationURLs.indices.contains(index) else { return }
        config.projectsDestinationURLs.remove(at: index)
        BookmarkManager.shared.saveBookmarks(for: config.projectsDestinationURLs, key: "projectsDestinationURLs")
    }
    
    func addRushDestinationURL() {
        if let url = showOpenPanel() {
            config.rushDestinationURLs.append(url)
            BookmarkManager.shared.saveBookmarks(for: config.rushDestinationURLs, key: "rushDestinationURLs")
        }
    }
    
    func removeRushDestinationURL(at index: Int) {
        guard config.rushDestinationURLs.indices.contains(index) else { return }
        config.rushDestinationURLs.remove(at: index)
        BookmarkManager.shared.saveBookmarks(for: config.rushDestinationURLs, key: "rushDestinationURLs")
    }
    
    private func showOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Sélectionner"
        
        if panel.runModal() == .OK {
            if let url = panel.url { BookmarkManager.shared.rememberSelection(url) }
            return panel.url
        }
        return nil
    }
    
    func scanProjects() {
        guard !progress.isRunning else { return }
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        let sourceURLs = config.sourceURLs
        scanInProgress = !sourceURLs.isEmpty
        scanIssues = []
        scanSummary = ""
        guard !sourceURLs.isEmpty else {
            projects = []
            return
        }
        
        scanTask = Task(priority: .utility) {
            let format = await MainActor.run(resultType: ProjectNamingFormat.self, body: { self.namingFormat })
            var newProjects: [VideoProject] = []
            var omitted = 0
            var issues: [String] = []
            for sourceURL in sourceURLs {
                do {
                    _ = BookmarkManager.shared.startAccessing(url: sourceURL)
                    defer { BookmarkManager.shared.stopAccessing(url: sourceURL) }
                    try BookmarkManager.shared.validateSelection(sourceURL)
                    let scan = try await fileManagerService.scanForProjects(at: sourceURL, format: format)
                    newProjects += scan.projects
                    omitted += scan.omitted
                    issues += scan.issues
                } catch is CancellationError { return }
                catch {
                    await MainActor.run {
                        issues.append(sourceURL.path + " · " + error.localizedDescription)
                        self.log("Erreur lors du scan de \(sourceURL.path) : \(error.localizedDescription)", type: .error)
                    }
                }
            }

            var seen = Set<URL>()
            newProjects = newProjects.filter { seen.insert($0.url).inserted }
            guard !Task.isCancelled, generation == scanGeneration, !progress.isRunning else { return }

            await MainActor.run {
                for i in newProjects.indices {
                    if let persisted = ProjectStateStore.shared.state(for: newProjects[i].url) {
                        newProjects[i].isSelected = persisted.isSelected
                        newProjects[i].customSettings = persisted.customSettings
                    }
                }
                self.projects = newProjects.sorted { $0.projectName.localizedStandardCompare($1.projectName) == .orderedAscending }
                self.scanInProgress = false
                self.scanIssues = issues
                self.scanSummary = "\(self.projects.count) projets · \(omitted) dossiers hors format · \(issues.count) accès impossibles"
                self.log("Scanner terminé : \(self.projects.count) projets trouvés dans \(sourceURLs.count) emplacements.", type: .info)
            }
        }
    }
    
    func startBackup() {
        let selectedProjects = projects.filter { $0.isSelected }
        guard !progress.isRunning, !scanInProgress, config.isValid, !selectedProjects.isEmpty else { return }
        scanTask?.cancel()
        scanGeneration += 1
        verifiedFullArchives.removeAll()
        showReportDialog = false
        backupReport = nil
        archiveAuditMessage = ""
        lastAuditedURL = nil
        LoggerService.shared.startSession()
        let snapshot = selectedProjects.map { $0.customSettings ?? globalSettings }
        activeIOLimit = gentleDiskMode ? 80 * 1_048_576 : nil
        
        progress = BackupProgress()
        progress.isRunning = true
        progress.isStopped = false
        progress.pauseAcknowledged = false
        progress.isPaused = false
        progress.totalProjects = selectedProjects.count
        progress.completedProjects = 0
        progress.currentFileProgress = 0
        progress.copiedBytes = 0
        progress.totalBytes = 0
        progress.writtenFiles = nil
        progress.verifiedFiles = nil
        progress.publishedFiles = nil
        progress.currentDestination = nil
        progress.currentItemName = selectedProjects.first?.projectName ?? ""
        progress.operationStatus = "Préparation"
        progress.currentFileName = ""
        progress.logs.removeAll()
        
        backupTask = Task(priority: .utility) {
            await self.executeBackup(for: selectedProjects, settings: snapshot)
        }
    }
    
    private var verifiedFullArchives: [URL: [URL]] = [:]

    private func executeBackup(for selectedProjects: [VideoProject], settings: [ProjectSettings]) async {
        let checkPause = pauseCheckpoint
        let sources = config.sourceURLs
        let allDestinations = Set(settings.flatMap {
            $0.rendersDestinationURLs + $0.projectsDestinationURLs + $0.rushDestinationURLs
                + $0.customBackupCategories.flatMap(\.destinationURLs)
        })
        for source in sources { _ = BookmarkManager.shared.startAccessing(url: source) }
        for destination in allDestinations { _ = BookmarkManager.shared.startAccessing(url: destination) }
        defer {
            for source in sources { BookmarkManager.shared.stopAccessing(url: source) }
            for destination in allDestinations { BookmarkManager.shared.stopAccessing(url: destination) }
            progress.isRunning = false
            backupTask = nil
        }

        var report = BackupReport()
        var partialDestinations: [String] = []
        var published: [BackupJob] = []
        var processing: VideoProject?
        do {
            let plans = try zip(selectedProjects, settings).map { try BackupProjectPlan(project: $0.0, settings: $0.1) }
            try await fileManagerService.validatePlans(plans, protectedRoots: sources + projects.map(\.url))
            for plan in plans {
                guard let origin = sources.first(where: { plan.project.url.deletingLastPathComponent().standardizedFileURL.path == $0.standardizedFileURL.path }) else {
                    throw BackupIssue("La sélection a changé. Relancer le scan.")
                }
                try BookmarkManager.shared.validateSelection(origin)
                for job in plan.jobs {
                    try BookmarkManager.shared.validateSelection(job.destination.deletingLastPathComponent().deletingLastPathComponent())
                }
            }
            try Task.checkCancellation()
            progress.measuringPlan = true
            let sizes = try await fileManagerService.plannedBytes(plans, checkPause: checkPause) { [weak self] detail in
                Task { @MainActor in
                    guard let self, self.progress.measuringPlan else { return }
                    self.progress.planDetail = detail
                    self.progress.lastActivity = Date()
                }
            }
            progress.measuringPlan = false
            progress.work.sessionBytes = sizes.flatMap { $0 }.reduce(0, +)
            progress.work.started = Date()
            for (projectIndex, plan) in plans.enumerated() {
                progress.work.projectBytes = sizes[projectIndex].reduce(0, +)
                progress.work.projectSettled = 0
                try await checkPause()
                let project = plan.project
                processing = project
                partialDestinations = []
                published = []
                var destinations: [String] = []
                var errors: [String] = []
                var warnings: [String] = []
                var fullArchives: [URL] = []
                log("Début du traitement de \(project.projectName)...", type: .info)
                if plan.jobs.isEmpty { errors.append("Aucune sauvegarde activée avec une destination.") }
                for (jobIndex, job) in plan.jobs.enumerated() {
                    try await checkPause()
                    resetSpeedTracker()
                    progress.work.jobBytes = sizes[projectIndex][jobIndex]
                    defer {
                        progress.work.finishJob()
                        transferGeneration = UUID()
                    }
                    progress.currentDestination = job.destination
                    progress.currentItemName = "\(project.projectName) (\(job.label))"
                    do {
                        let expected = try await fileManagerService.prepareDestination(source: job.source, destination: job.destination)
                        let resolution = try await handleCollision(sourceURL: job.source, destURL: job.destination, itemName: job.label, expected: expected)
                        try Task.checkCancellation()
                        if resolution == .skip {
                            errors.append("Transfert « \(job.label) » ignoré vers \(job.destination.path) : non vérifié.")
                            log("⏭️ \(errors.last!)", type: .warning)
                            continue
                        }
                        guard let origin = sources.first(where: { project.url.deletingLastPathComponent().standardizedFileURL.path == $0.standardizedFileURL.path }) else { throw BackupEngineError.invalidPath(project.url.path) }
                        try BookmarkManager.shared.validateSelection(origin)
                        try BookmarkManager.shared.validateSelection(job.destination.deletingLastPathComponent().deletingLastPathComponent())
                        let transferWarnings = try await performVerifiedTransfer(from: job.source, to: job.destination, resolution: resolution,
                            excludedRootFolders: job.exclusions, expected: expected, checkPause: checkPause)
                        warnings += transferWarnings
                        destinations.append("\(job.label) → \(job.destination.path)")
                        published.append(job)
                        partialDestinations = destinations
                        if job.fullArchive { fullArchives.append(job.destination) }
                        log("✅ Transfert « \(job.label) » vérifié : \(project.projectName) → \(job.destination.path)", type: .success)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        LoggerService.shared.recordFailure(error)
                        let description = "\(job.label) → \(job.destination.path) : \(error.localizedDescription)"
                        errors.append(description)
                        log("❌ \(project.projectName) — \(description)", type: .error)
                    }
                }
                var independent = !fullArchives.isEmpty && errors.isEmpty && warnings.isEmpty && config.deleteOriginalProject
                if independent {
                    for archive in fullArchives {
                        if !(await fileManagerService.qualifyForCleanup(source: project.url, destination: archive)) { independent = false }
                    }
                }
                if independent {
                    verifiedFullArchives[project.url] = fullArchives
                }
                report.addResult(project: project, success: errors.isEmpty, destinations: destinations,
                    errorDescription: errors.isEmpty ? nil : errors.joined(separator: "\n"),
                    sourceCleanupEligible: independent, warnings: warnings, fullArchive: !fullArchives.isEmpty, published: published)
                processing = nil
                progress.completedProjects += 1
            }
            backupReport = report
            showReportDialog = true
            let incomplete = report.results.filter { !$0.success }.count
            log(incomplete == 0 ? "Sauvegarde terminée : tous les transferts demandés ont été vérifiés."
                : "Sauvegarde terminée : \(incomplete) projet(s) incomplet(s) ou en erreur. Les originaux ont été conservés.",
                type: incomplete == 0 ? .success : .warning)
            // No automatic whole-source rescan after an already expensive backup.
        } catch is CancellationError {
            if let processing {
                report.addResult(project: processing, success: false, destinations: partialDestinations, errorDescription: "Interrompu avant la fin du projet.", published: published)
            }
            let done = Set(report.results.map { $0.project.url })
            for project in selectedProjects where !done.contains(project.url) {
                report.addResult(project: project, success: false, destinations: [], errorDescription: "En attente au moment de l’arrêt.")
            }
            backupReport = report
            showReportDialog = true
            log("Sauvegarde interrompue. Les fichiers déjà validés restent disponibles ; aucun original n’a été supprimé.", type: .warning)
            progress.operationStatus = "Interrompue"
        } catch {
            log("Sauvegarde arrêtée : \(error.localizedDescription)", type: .error)
            errorMessage = error.localizedDescription
            showErrorAlert = true
            progress.operationStatus = "Erreur"
        }
    }

    private func log(_ message: String, type: LogEntry.LogType) {
        if progress.logs.count >= 1000 { progress.logs.removeFirst(100) }
        progress.logs.append(LogEntry(message: message, type: type))
        let prefix: String
        switch type {
        case .info: prefix = "INFO"
        case .success: prefix = "SUCCESS"
        case .warning: prefix = "WARNING"
        case .error: prefix = "ERROR"
        }
        LoggerService.shared.log("[\(prefix)] \(message)")
    }
    
    func confirmDeletionAndFinish(restorationConfirmed: Bool) {
        guard restorationConfirmed, let report = backupReport, !progress.isRunning else { return }
        let candidates = report.cleanupEligibleProjects
        let archives = verifiedFullArchives
        showReportDialog = false
        progress = BackupProgress()
        progress.isRunning = true
        progress.operationStatus = "Vérification avant déplacement à la corbeille"
        backupTask = Task {
            defer { progress.isRunning = false; backupTask = nil }
            for project in candidates {
                if Task.isCancelled { break }
                guard let destinations = archives[project.url], !destinations.isEmpty else { continue }
                do {
                    try await fileManagerService.trashSourceIfFullyVerified(project.url, destinations: destinations, restorationConfirmed: restorationConfirmed, rate: activeIOLimit, checkPause: pauseCheckpoint, status: displayStatus)
                    log("🗑️ Original déplacé dans la corbeille après re-vérification : \(project.projectName)", type: .info)
                } catch {
                    log("Original conservé — \(project.projectName) : \(error.localizedDescription)", type: .warning)
                }
            }
            backupReport = nil
            verifiedFullArchives.removeAll()
            progress.isRunning = false
            scanProjects()
        }
    }

    func closeReport() {
        self.showReportDialog = false
        self.backupReport = nil
        verifiedFullArchives.removeAll()
    }
    
    private var didRestore = false
    func restoreBookmarks() {
        guard !didRestore else { return }
        didRestore = true
        isRestoringConfiguration = true
        defer {
            isRestoringConfiguration = false
            persistGlobalConfigurationMetadata()
        }

        var sources = restoredURLs(bookmarkKey: "sourceURLs", pathKey: "sourceURLPaths.v1")
        if sources.isEmpty, let legacySource = BookmarkManager.shared.getURL(forKey: "sourceURL") { sources = [legacySource] }
        config.sourceURLs = sources
        
        config.rendersDestinationURLs = restoredURLs(
            bookmarkKey: "rendersDestinationURLs",
            pathKey: "rendersDestinationURLPaths.v1"
        )
        
        config.projectsDestinationURLs = restoredURLs(
            bookmarkKey: "projectsDestinationURLs",
            pathKey: "projectsDestinationURLPaths.v1"
        )
        
        config.rushDestinationURLs = restoredURLs(
            bookmarkKey: "rushDestinationURLs",
            pathKey: "rushDestinationURLPaths.v1"
        )

        if let data = UserDefaults.standard.data(forKey: "customBackupCategories"),
           var categories = try? JSONDecoder().decode([CustomBackupCategory].self, from: data) {
            for index in categories.indices {
                let identifier = categories[index].id.uuidString
                categories[index].destinationURLs = restoredURLs(
                    bookmarkKey: "customBackupCategory.\(identifier)",
                    pathKey: "customBackupCategory.paths.\(identifier)"
                )
            }
            customBackupCategories = categories
        }
        scanProjects()
    }

    private func saveCustomBackupCategories() {
        var metadata = customBackupCategories
        for index in metadata.indices { metadata[index].destinationURLs = [] }
        if let data = try? JSONEncoder().encode(metadata) {
            UserDefaults.standard.set(data, forKey: "customBackupCategories")
        }
        for category in customBackupCategories {
            BookmarkManager.shared.saveBookmarks(for: category.destinationURLs, key: "customBackupCategory.\(category.id.uuidString)")
            UserDefaults.standard.set(
                category.destinationURLs.map(\.path),
                forKey: "customBackupCategory.paths.\(category.id.uuidString)"
            )
        }
    }

    private func persistGlobalConfigurationMetadata() {
        let defaults = UserDefaults.standard
        defaults.set(config.sourceURLs.map(\.path), forKey: "sourceURLPaths.v1")
        defaults.set(config.rendersDestinationURLs.map(\.path), forKey: "rendersDestinationURLPaths.v1")
        defaults.set(config.projectsDestinationURLs.map(\.path), forKey: "projectsDestinationURLPaths.v1")
        defaults.set(config.rushDestinationURLs.map(\.path), forKey: "rushDestinationURLPaths.v1")
        defaults.set(config.deleteOriginalProject, forKey: "deleteOriginalProject")
    }

    private func restoredURLs(bookmarkKey: String, pathKey: String) -> [URL] {
        BookmarkManager.shared.restoredURLs(key: bookmarkKey, paths: UserDefaults.standard.stringArray(forKey: pathKey) ?? [])
    }

    func pathComponents(from path: String) -> [String] {
        path.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    
    // Suivi de progression et vitesse
    private var lastProgressDate: Date? = nil
    private var lastCopiedBytes: Int64 = 0
    
    private var transferGeneration = UUID()

    private func resetSpeedTracker() {
        lastProgressDate = nil
        progress.itemNumber = nil
        progress.itemCount = nil
        lastCopiedBytes = 0
        progress.speedMBps = 0
        progress.lastActivity = Date()
        progress.writtenFiles = nil
        progress.verifiedFiles = nil
        progress.publishedFiles = nil
        progress.operationStatus = "Préparation"
        progress.currentFileName = ""
        progress.currentFileProcessedBytes = 0
        progress.currentFileTotalBytes = 0
        progress.copiedBytes = 0
        progress.totalBytes = 0
        progress.currentFileProgress = 0
    }

    private func handleTransferStatus(_ status: BackupTransferStatus) {
        progress.lastActivity = Date()
        if status.phase == .preparing && status.fileName == "Nouvelle tentative après vérification" {
            resetSpeedTracker()
            progress.work.jobFraction = 0
        }
        switch status.phase {
        case .preparing: progress.operationStatus = "Préparation"
        case .comparing: progress.operationStatus = "Comparaison"
        case .copying: progress.operationStatus = "Copie"
        case .verifying: progress.operationStatus = "Vérification"
        case .finalizing: progress.operationStatus = "Contrôle final"
        case .published: progress.operationStatus = "Copie disponible"
        }
        if let value = status.writtenFiles { progress.writtenFiles = value }
        if let value = status.verifiedFiles { progress.verifiedFiles = value }
        if let value = status.publishedFiles {
            progress.publishedFiles = value
            progress.currentFileProgress = 1
            progress.work.jobFraction = 1
        }

        progress.itemNumber = status.itemNumber
        progress.itemCount = status.itemCount
        progress.currentFileName = status.fileName
        progress.currentFileProcessedBytes = status.processedBytes
        progress.currentFileTotalBytes = status.totalBytes
    }

    private func handleProgress(copied: Int64, total: Int64) {
        progress.copiedBytes = max(progress.copiedBytes, copied)
        progress.totalBytes = total
        progress.currentFileProgress = total > 0 ? min(1, Double(progress.copiedBytes) / Double(total)) : (progress.publishedFiles == nil ? 0 : 1)
        progress.lastActivity = Date()
        progress.work.jobFraction = progress.publishedFiles == nil ? min(0.999, progress.currentFileProgress) : 1
        let now = Date()
        if let last = lastProgressDate, now.timeIntervalSince(last) >= 1 {
            let speed = max(0, Double(copied - lastCopiedBytes) / now.timeIntervalSince(last) / 1_048_576)
            progress.speedMBps = speed
            lastProgressDate = now
            lastCopiedBytes = copied
        } else if lastProgressDate == nil {
            lastProgressDate = now
            lastCopiedBytes = copied
        }
    }

    private func performVerifiedTransfer(
        from sourceURL: URL,
        to destinationURL: URL,
        resolution: CollisionResolution,
        excludedRootFolders: [String] = [], expected: DestinationExpectation,
        checkPause: @escaping @Sendable () async throws -> Void
    ) async throws -> [String] {
        transferGeneration = UUID()
        let generation = transferGeneration
        let statusCallback: @Sendable (BackupTransferStatus) -> Void = { [weak self] status in
            Task { @MainActor in
                guard let self, self.transferGeneration == generation, self.progress.isRunning else { return }
                self.handleTransferStatus(status)
            }
        }
        let progressCallback: @Sendable (Int64, Int64) -> Void = { [weak self] copied, total in
            Task { @MainActor in
                guard let self, self.transferGeneration == generation, self.progress.isRunning else { return }
                self.handleProgress(copied: copied, total: total)
            }
        }

        let warnings = BackupWarningCollector()
        let warningCallback: @Sendable (String) -> Void = { [weak self] message in
            warnings.append(message)
            Task { @MainActor in self?.log(message, type: .warning) }
        }
        let metricsCallback: @Sendable (BackupTransferMetrics) -> Void = { [weak self] metrics in
            LoggerService.shared.record(metrics)
            guard metrics.final else { return }
            let message = String(format: "Moteur : %d fichiers copiés, %d réutilisés, %d lots ; source lue %.1f Mo, destination lue %.1f Mo, écrits %.1f Mo ; %.1f s.", metrics.copiedFiles, metrics.reusedFiles, metrics.verificationBatches, Double(metrics.sourceReadBytes)/1_048_576, Double(metrics.destinationReadBytes)/1_048_576, Double(metrics.writtenBytes)/1_048_576, metrics.elapsedSeconds)
            Task { @MainActor in self?.log(message, type: .info) }
        }
        switch resolution {
        case .merge:
            _ = try await fileManagerService.mergeItemAndVerify(
                from: sourceURL,
                to: destinationURL,
                excludedRootFolders: excludedRootFolders,
                checkPause: checkPause,
                statusCallback: statusCallback,
                warningCallback: warningCallback,
                metricsCallback: metricsCallback,
                ioBytesPerSecond: activeIOLimit, expected: expected,
                progressCallback: progressCallback
            )
        case .replace:
            let reserveInPlace: Bool
            if case .absent = expected, try BackupFileIdentity.read(sourceURL).isDirectory {
                let anchor = try BackupDestinationGuard(source: sourceURL, destination: destinationURL).anchor
                reserveInPlace = try BackupVolume.usesPortablePublication(at: anchor)
            } else {
                reserveInPlace = false
            }
            _ = try await fileManagerService.copyItemAndVerify(
                from: sourceURL,
                to: destinationURL,
                excludedRootFolders: excludedRootFolders,
                checkPause: checkPause,
                statusCallback: statusCallback,
                warningCallback: warningCallback,
                metricsCallback: metricsCallback,
                ioBytesPerSecond: activeIOLimit, expected: expected, reserveInPlace: reserveInPlace,
                rereadContent: config.deleteOriginalProject,
                progressCallback: progressCallback
            )
        case .skip:
            return []
        }
        return warnings.values
    }

    private func destinationDescription(_ destinationURL: URL) -> String {
        let components = destinationURL.standardizedFileURL.pathComponents
        if components.count > 2, components[1] == "Volumes" {
            return components.dropFirst(2).joined(separator: " › ")
        }
        return destinationURL.path
    }
}

extension BackupViewModel {
    func handleCollision(sourceURL: URL, destURL: URL, itemName: String, expected: DestinationExpectation) async throws -> CollisionResolution {
        try Task.checkCancellation()
        if case .absent = expected { return .replace }
        try Task.checkCancellation()
        if let action = CollisionResolution(rawValue: collisionPolicy.rawValue) { return action }
        progress.operationStatus = "En attente de votre choix"
        progress.work.setWaiting(true)
        defer { progress.work.setWaiting(progress.isPaused); collisionAlert = nil }
        let alert = NSAlert()
        collisionAlert = alert
        alert.messageText = "Une copie de « " + destURL.lastPathComponent + " » existe déjà."
        let volume = (try? destURL.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? destURL.deletingLastPathComponent().lastPathComponent
        alert.informativeText = "Destination : " + volume + " · " + itemName
            + "\n\nCompléter conserve les fichiers supplémentaires. Remplacer les retire. Ignorer passe à la copie suivante."
        alert.addButton(withTitle: "Compléter")
        let replace = alert.addButton(withTitle: "Remplacer")
        replace.hasDestructiveAction = true
        alert.addButton(withTitle: "Ignorer")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Se souvenir de mon choix pour les prochaines sauvegardes"
        let response: NSApplication.ModalResponse
        if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else { response = alert.runModal() }
        try Task.checkCancellation()
        let chosen: CollisionResolution
        switch response {
        case .alertFirstButtonReturn: chosen = .merge
        case .alertSecondButtonReturn: chosen = .replace
        case .alertThirdButtonReturn: chosen = .skip
        default: throw CancellationError()
        }
        if alert.suppressionButton?.state == .on, let policy = CollisionPolicy(rawValue: chosen.rawValue) { collisionPolicy = policy }
        return chosen
    }
}
