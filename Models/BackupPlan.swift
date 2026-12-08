import Foundation

enum CopySection: Hashable, Sendable {
    case archive, rush, render, custom(UUID)
}

struct BackupJob: Sendable {
    let section: CopySection
    let label: String
    let source: URL
    let destination: URL
    let exclusions: [String]
    let fullArchive: Bool

    var receptionName: String {
        let root = destination.deletingLastPathComponent().deletingLastPathComponent()
        let parts = root.pathComponents
        if parts.count > 3 && parts[1] == "Volumes" {
            return parts[2] + " · " + root.lastPathComponent
        }
        return root.lastPathComponent
    }
}

struct BackupProjectPlan: Sendable {
    let project: VideoProject
    let jobs: [BackupJob]
    let incomplete: [String]

    init(project: VideoProject, settings: ProjectSettings) throws {
        self.project = project
        for name in [project.clientName, project.projectName, project.url.lastPathComponent] {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw BackupEngineError.invalidPath(name)
            }
        }
        var jobs: [BackupJob] = []
        var incomplete: [String] = []
        func folder(_ section: CopySection, _ path: String, destinations: [URL]) throws {
            try BackupInventory.validateRelativePath(path)
            if destinations.isEmpty { incomplete.append("Choisir une destination pour « " + path + " » ou désactiver cette copie.") }
            for destination in Set(destinations) {
                jobs.append(BackupJob(section: section, label: path,
                    source: project.url.appendingPathComponent(path),
                    destination: destination.appendingPathComponent(project.clientName).appendingPathComponent(project.projectName),
                    exclusions: [], fullArchive: false))
            }
        }
        let renderPath = settings.useRenderSubfolder && !settings.renderSubfolderName.isEmpty
            ? settings.renderFolderName + "/" + settings.renderSubfolderName : settings.renderFolderName
        if settings.showRendersBackup && settings.enableRendersBackup {
            try folder(.render, renderPath, destinations: settings.rendersDestinationURLs)
        }
        if settings.showRushBackup && settings.enableRushBackup {
            try folder(.rush, settings.rushFolderName, destinations: settings.rushDestinationURLs)
        }
        for category in settings.customBackupCategories where category.isEnabled {
            try folder(.custom(category.id), category.relativePath, destinations: category.destinationURLs)
        }
        if settings.enableProjectsBackup {
            if settings.projectsDestinationURLs.isEmpty { incomplete.append("Choisir une destination pour l’archive ou désactiver cette copie.") }
            var exclusions: [String] = []
            if settings.showRushBackup && settings.deleteRushsInArchive { exclusions.append(settings.rushFolderName) }
            if settings.showRendersBackup && settings.deleteRendersInArchive { exclusions.append(renderPath) }
            exclusions += settings.customBackupCategories.filter(\.excludeFromArchive).map(\.relativePath)
            try exclusions.forEach(BackupInventory.validateRelativePath)
            for destination in Set(settings.projectsDestinationURLs) {
                jobs.append(BackupJob(section: .archive, label: "Archive", source: project.url,
                    destination: destination.appendingPathComponent(project.clientName).appendingPathComponent(project.url.lastPathComponent),
                    exclusions: exclusions, fullArchive: exclusions.isEmpty))
            }
        }
        self.incomplete = incomplete
        self.jobs = jobs.sorted { $0.destination.path < $1.destination.path }
    }

    static func validateDestinations(_ plans: [Self], protectedRoots: [URL] = []) throws {
        var targets: [URL] = []
        let sources = (protectedRoots + plans.map { $0.project.url }).map {
            BackupPaths.canonicalURL($0).path.precomposedStringWithCanonicalMapping.lowercased()
        }
        for (project, job) in plans.flatMap({ plan in plan.jobs.map { (plan.project, $0) } }) {
            let origin = BackupPaths.canonicalURL(job.source)
            let projectRoot = BackupPaths.canonicalURL(project.url).pathComponents
            guard origin.pathComponents.starts(with: projectRoot) else {
                throw BackupEngineError.invalidPath(job.source.path)
            }
            let target = BackupPaths.canonicalURL(job.destination)
            let key = target.path.precomposedStringWithCanonicalMapping.lowercased()
            for previous in targets {
                let other = previous.path.precomposedStringWithCanonicalMapping.lowercased()
                guard key != other, !key.hasPrefix(other + "/"), !other.hasPrefix(key + "/") else {
                    throw BackupEngineError.nameCollision(target.path)
                }
            }
            for source in sources {
                guard key != source, !key.hasPrefix(source + "/"), !source.hasPrefix(key + "/"), source != "/" else {
                    throw BackupEngineError.overlappingPaths
                }
            }
            targets.append(target)
        }
    }
}
