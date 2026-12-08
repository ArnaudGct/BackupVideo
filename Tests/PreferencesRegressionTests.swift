import Foundation

@main
struct PreferencesRegressionTests {
    @MainActor
    static func main() throws {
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
        print("✅ Initialisation, exclusions et chemins hors ligne préservés")
    }
}
