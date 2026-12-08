import Foundation

struct PersistedProjectState: Codable, Equatable {
    var isSelected: Bool
    var customSettings: ProjectSettings?
}

final class ProjectStateStore {
    static let shared = ProjectStateStore()

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let backupStorageKey: String
    private var states: [String: PersistedProjectState]

    init(userDefaults: UserDefaults = .standard, storageKey: String = "projectStates.v1") {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.backupStorageKey = storageKey + ".backup"
        if let data = userDefaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: PersistedProjectState].self, from: data) {
            states = decoded
        } else if let data = userDefaults.data(forKey: storageKey + ".backup"),
                  let decoded = try? JSONDecoder().decode([String: PersistedProjectState].self, from: data) {
            states = decoded
        } else {
            states = [:]
        }
    }

    func state(for projectURL: URL) -> PersistedProjectState? {
        let key = projectKey(for: projectURL)
        if let saved = states[key] { return saved }
        let old = projectURL.standardizedFileURL.path
        guard key != old, let legacy = states.removeValue(forKey: old) else { return nil }
        states[key] = legacy
        persist()
        return legacy
    }

    func save(_ project: VideoProject) {
        states[projectKey(for: project.url)] = PersistedProjectState(
            isSelected: project.isSelected,
            customSettings: project.customSettings
        )
        persist()
    }

    func save(_ projects: [VideoProject]) {
        for project in projects {
            states[projectKey(for: project.url)] = PersistedProjectState(
                isSelected: project.isSelected,
                customSettings: project.customSettings
            )
        }
        persist()
    }

    private func projectKey(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard let volume = try? BackupVolume.identity(at: url) else { return path }
        return volume + "|" + path
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(states) else { return }
        if userDefaults.data(forKey: storageKey) == data {
            if userDefaults.data(forKey: backupStorageKey) == nil { userDefaults.set(data, forKey: backupStorageKey) }
            return
        }
        if let previousData = userDefaults.data(forKey: storageKey),
           (try? JSONDecoder().decode([String: PersistedProjectState].self, from: previousData)) != nil {
            userDefaults.set(previousData, forKey: backupStorageKey)
        } else if userDefaults.data(forKey: backupStorageKey) == nil {
            userDefaults.set(data, forKey: backupStorageKey)
        }
        userDefaults.set(data, forKey: storageKey)
    }
}
