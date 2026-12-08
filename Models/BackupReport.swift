import Foundation

struct BackupReport {
    struct ProjectResult: Identifiable {
        let id = UUID()
        let project: VideoProject
        let success: Bool
        let destinations: [String]
        let published: [BackupJob]
        let errorDescription: String?
        let sourceCleanupEligible: Bool
        let warnings: [String]
        let fullArchive: Bool
    }
    
    var results: [ProjectResult] = []
    
    var allSuccessful: Bool { 
        !results.isEmpty && results.allSatisfy { $0.success && $0.warnings.isEmpty }
    }
    
    var title: String {
        if results.contains(where: { !$0.success }) { return "Transferts incomplets" }
        if results.contains(where: { !$0.warnings.isEmpty }) { return "Transferts avec réserves" }
        if !results.isEmpty && results.allSatisfy(\.fullArchive) { return "Archives complètes vérifiées" }
        return "Dossiers sélectionnés vérifiés"
    }

    var successfulProjects: [VideoProject] {
        results.filter { $0.success }.map { $0.project }
    }

    var cleanupEligibleProjects: [VideoProject] {
        results.filter { $0.success && $0.sourceCleanupEligible && $0.warnings.isEmpty }.map { $0.project }
    }
    
    mutating func addResult(project: VideoProject, success: Bool, destinations: [String], errorDescription: String? = nil, sourceCleanupEligible: Bool = false, warnings: [String] = [], fullArchive: Bool = false, published: [BackupJob] = []) {
        results.append(ProjectResult(
            project: project,
            success: success,
            destinations: destinations, published: published,
            errorDescription: errorDescription,
            sourceCleanupEligible: sourceCleanupEligible,
            warnings: warnings, fullArchive: fullArchive
        ))
    }
}
