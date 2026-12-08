import SwiftUI
import CoreText

// Use the back-deployable SwiftUI property wrapper on SDKs offering both forms.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
enum BackupVideoEntry {
    @MainActor static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--verify-archive" {
            guard arguments.count == 2 || arguments.count == 3 else {
                FileHandle.standardError.write(Data("Usage : BackupVideo --verify-archive ARCHIVE [MANIFESTE]\n".utf8))
                exit(64)
            }
            do {
                let url = URL(fileURLWithPath: arguments[1])
                let manifest = arguments.count == 3 ? URL(fileURLWithPath: arguments[2]) : nil
                let result = try await FileManagerService().verifyArchive(at: url, receiptURL: manifest, rate: 80 * 1_048_576, checkPause: {}, status: { _ in })
                print("\(result.items.count) éléments contrôlés, \(result.reservations) réserves, \(result.exclusions.count) exclusions.")
                exit(result.reservations == 0 && result.exclusions.isEmpty ? 0 : 2)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        if let font = Bundle.main.url(forResource: "Outfit", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
        BackupVideoApp.main()
    }
}

struct BackupVideoApp: App {
    @ViewState private var viewModel = BackupViewModel()
    @StateObject private var updates = UpdateManager()
    var body: some Scene {
        Window("BackupVideo", id: "atelier") {
            DashboardView(viewModel: viewModel, updateManager: updates)
                .navigationTitle("BackupVideo")
                .tint(Studio.primary)
        }
        // Pour macOS, permet d'avoir une fenêtre resizable proprement avec des limites
        .defaultSize(width: 1030, height: 730)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Réglages…") { NotificationCenter.default.post(name: .archiveSettings, object: nil) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button("Vérifier les mises à jour…") { Task { await updates.check(manual: true) } }
                    .disabled(updates.checking)
            }
            CommandGroup(after: .importExport) {
                Divider()
                Button("Vérifier une archive…") { viewModel.verifyExistingArchive() }
                    .disabled(viewModel.progress.isRunning || viewModel.scanInProgress)
                Button("Exporter le manifeste d’une archive…") { viewModel.exportManifest() }
                    .disabled(viewModel.progress.isRunning)
                Button("Exporter le diagnostic…") { LoggerService.shared.exportDiagnostic() }
                Button("Afficher le journal local") {
                    LoggerService.shared.openLogFile()
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
    }
}
