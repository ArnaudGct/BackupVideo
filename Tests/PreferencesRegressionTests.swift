import Foundation

@main
struct PreferencesRegressionTests {
    @MainActor
    static func main() async throws {
        let domain = "BackupVideoPreferencesQA"
        // Never share the installed application's preferences domain.
        guard Bundle.main.bundleIdentifier == nil,
              ProcessInfo.processInfo.processName == domain else {
            fatalError("Test refusé : domaine de préférences non isolé")
        }
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: domain)
        defer { defaults.removePersistentDomain(forName: domain) }
        let source = "/Volumes/BackupVideoOfflineFixture/Source"
        let destination = "/Volumes/BackupVideoOfflineFixture/Archive"
        defaults.set([source], forKey: "sourceURLPaths.v1")
        defaults.set([destination], forKey: "projectsDestinationURLPaths.v1")
        defaults.set(true, forKey: "deleteRushsInArchive")
        defaults.set(true, forKey: "deleteRendersInArchive")
        defaults.set(false, forKey: "dynamicArchiveExclusionsInitialized")
        defaults.set(true, forKey: "unifiedFolderBackupModelInitialized")
        let model = BackupViewModel()
        guard defaults.stringArray(forKey: "sourceURLPaths.v1") == [source],
              defaults.stringArray(forKey: "projectsDestinationURLPaths.v1") == [destination],
              model.deleteRushsInArchive, model.deleteRendersInArchive else {
            fatalError("L'initialisation a écrasé des préférences existantes")
        }
        model.restoreBookmarks()
        guard model.config.sourceURLs.map(\.path) == [source],
              model.config.projectsDestinationURLs.map(\.path) == [destination],
              defaults.stringArray(forKey: "sourceURLPaths.v1") == [source],
              model.deleteRushsInArchive, model.deleteRendersInArchive else {
            fatalError("La restauration a perdu les chemins d'un disque absent")
        }
        precondition(model.collisionPolicy == .merge && model.dockScope == .session)
        let url = FileManager.default.temporaryDirectory
        let existing = try DestinationExpectation.capture(url)
        for policy in [CollisionPolicy.merge, .replace, .skip] {
            model.collisionPolicy = policy
            let action = try await model.handleCollision(sourceURL: url, destURL: url, itemName: "Rendus", expected: existing)
            precondition(action.rawValue == policy.rawValue)
        }
        model.dockScope = .project
        let restored = BackupViewModel()
        precondition(restored.collisionPolicy == .skip && restored.dockScope == .project)
        let newTarget = try await restored.handleCollision(sourceURL: url, destURL: url, itemName: "Rendus", expected: .absent)
        precondition(newTarget == .replace)
        precondition(BackupTime.duration(85) == "1 min 25 s" && BackupTime.duration(3692) == "1 h 1 min 32 s")
        var work = BackupWork()
        let start = Date()
        work.started = start
        work.sessionBytes = 200
        work.projectBytes = 100
        work.jobBytes = 80
        work.jobFraction = 0.5
        precondition(work.projectFraction == 0.4 && work.sessionFraction == 0.2)
        precondition(work.remaining(project: true, now: start.addingTimeInterval(10)) == 15)
        work.setWaiting(true, now: start.addingTimeInterval(10))
        precondition(work.remaining(project: false, now: start.addingTimeInterval(50)) == nil)
        work.setWaiting(false, now: start.addingTimeInterval(60))
        precondition(work.remaining(project: false, now: start.addingTimeInterval(60)) == 40)
        work.finishJob()
        precondition(work.projectFraction == 0.8 && work.sessionFraction == 0.4)
        print("✅ Actions automatiques, préférences persistantes, durées et progression pondérée")
        print("✅ Initialisation, exclusions et chemins hors ligne préservés")
    }
}
