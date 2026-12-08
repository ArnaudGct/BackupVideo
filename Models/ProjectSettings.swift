import Foundation

struct ProjectSettings: Codable, Equatable, Hashable {
    // Destinations
    var rendersDestinationURLs: [URL] = []
    var projectsDestinationURLs: [URL] = []
    var rushDestinationURLs: [URL] = []
    var customBackupCategories: [CustomBackupCategory] = []
    
    // Options de sauvegarde
    var enableRendersBackup: Bool = true
    var enableProjectsBackup: Bool = true
    var enableRushBackup: Bool = true
    var showRendersBackup: Bool = true
    var showRushBackup: Bool = true
    var rendersFolderIsBackup: Bool = true
    var rushFolderIsBackup: Bool = true
    
    // Options de nettoyage (Archive)
    var deleteRushsInArchive: Bool = false
    var deleteRendersInArchive: Bool = false
    
    // Architecture des dossiers
    var rushFolderName: String = "Rushs"
    var renderFolderName: String = "Rendus"
    var renderSubfolderName: String = ""
    var useRenderSubfolder: Bool = false

    private enum CodingKeys: String, CodingKey {
        case rendersDestinationURLs, projectsDestinationURLs, rushDestinationURLs, customBackupCategories
        case enableRendersBackup, enableProjectsBackup, enableRushBackup
        case showRendersBackup, showRushBackup, rendersFolderIsBackup, rushFolderIsBackup
        case deleteRushsInArchive, deleteRendersInArchive
        case rushFolderName, renderFolderName, renderSubfolderName, useRenderSubfolder
    }

    init(
        rendersDestinationURLs: [URL] = [],
        projectsDestinationURLs: [URL] = [],
        rushDestinationURLs: [URL] = [],
        customBackupCategories: [CustomBackupCategory] = [],
        enableRendersBackup: Bool = true,
        enableProjectsBackup: Bool = true,
        enableRushBackup: Bool = true,
        showRendersBackup: Bool = true,
        showRushBackup: Bool = true,
        rendersFolderIsBackup: Bool = true,
        rushFolderIsBackup: Bool = true,
        deleteRushsInArchive: Bool = false,
        deleteRendersInArchive: Bool = false,
        rushFolderName: String = "Rushs",
        renderFolderName: String = "Rendus",
        renderSubfolderName: String = "",
        useRenderSubfolder: Bool = false
    ) {
        self.rendersDestinationURLs = rendersDestinationURLs
        self.projectsDestinationURLs = projectsDestinationURLs
        self.rushDestinationURLs = rushDestinationURLs
        self.customBackupCategories = customBackupCategories
        self.enableRendersBackup = enableRendersBackup
        self.enableProjectsBackup = enableProjectsBackup
        self.enableRushBackup = enableRushBackup
        self.showRendersBackup = showRendersBackup
        self.showRushBackup = showRushBackup
        self.rendersFolderIsBackup = rendersFolderIsBackup
        self.rushFolderIsBackup = rushFolderIsBackup
        self.deleteRushsInArchive = deleteRushsInArchive
        self.deleteRendersInArchive = deleteRendersInArchive
        self.rushFolderName = rushFolderName
        self.renderFolderName = renderFolderName
        self.renderSubfolderName = renderSubfolderName
        self.useRenderSubfolder = useRenderSubfolder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rendersDestinationURLs = try container.decodeIfPresent([URL].self, forKey: .rendersDestinationURLs) ?? []
        projectsDestinationURLs = try container.decodeIfPresent([URL].self, forKey: .projectsDestinationURLs) ?? []
        rushDestinationURLs = try container.decodeIfPresent([URL].self, forKey: .rushDestinationURLs) ?? []
        customBackupCategories = try container.decodeIfPresent([CustomBackupCategory].self, forKey: .customBackupCategories) ?? []
        let legacyRendersFolderWasBackup = try container.decodeIfPresent(Bool.self, forKey: .rendersFolderIsBackup) ?? true
        let legacyRushFolderWasBackup = try container.decodeIfPresent(Bool.self, forKey: .rushFolderIsBackup) ?? true
        enableRendersBackup = (try container.decodeIfPresent(Bool.self, forKey: .enableRendersBackup) ?? true) && legacyRendersFolderWasBackup
        enableProjectsBackup = try container.decodeIfPresent(Bool.self, forKey: .enableProjectsBackup) ?? true
        enableRushBackup = (try container.decodeIfPresent(Bool.self, forKey: .enableRushBackup) ?? true) && legacyRushFolderWasBackup
        showRendersBackup = try container.decodeIfPresent(Bool.self, forKey: .showRendersBackup) ?? true
        showRushBackup = try container.decodeIfPresent(Bool.self, forKey: .showRushBackup) ?? true
        rendersFolderIsBackup = true
        rushFolderIsBackup = true
        deleteRushsInArchive = try container.decodeIfPresent(Bool.self, forKey: .deleteRushsInArchive) ?? false
        deleteRendersInArchive = try container.decodeIfPresent(Bool.self, forKey: .deleteRendersInArchive) ?? false
        rushFolderName = try container.decodeIfPresent(String.self, forKey: .rushFolderName) ?? "Rushs"
        renderFolderName = try container.decodeIfPresent(String.self, forKey: .renderFolderName) ?? "Rendus"
        renderSubfolderName = try container.decodeIfPresent(String.self, forKey: .renderSubfolderName) ?? ""
        useRenderSubfolder = try container.decodeIfPresent(Bool.self, forKey: .useRenderSubfolder) ?? false
    }
}
