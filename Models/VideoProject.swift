import Foundation

struct VideoProject: Identifiable, Hashable {
    var id: URL { url.standardizedFileURL }
    let url: URL
    let clientName: String
    let projectName: String
    var totalSize: Int64? = nil
    var isSelected: Bool = true
    var customSettings: ProjectSettings? = nil
    
    var sizeFormatted: String {
        guard let totalSize else { return "À calculer" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalSize)
    }
}
