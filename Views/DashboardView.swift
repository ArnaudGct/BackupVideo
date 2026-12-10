import AppKit
import SwiftUI

enum WorkspacePage: String, CaseIterable {
    case prepare = "Préparation", transfer = "Transfert", archives = "Archives", settings = "Réglages"
    var icon: String {
        switch self {
        case .prepare: "square.stack.3d.up"
        case .transfer: "arrow.left.arrow.right"
        case .archives: "archivebox"
        case .settings: "gearshape"
        }
    }
}

struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(Studio.font(17, .semibold)).accessibilityAddTraits(.isHeader) }
}

struct DiskPath: View {
    let url: URL
    var body: some View {
        Text(verbatim: url.path).lineLimit(1).truncationMode(.middle)
            .help(url.path)
    }
}

struct DashboardView: View {
    private static let sidebarMark = Bundle.main.url(forResource: "BackupVideoMark", withExtension: "svg")
        .flatMap(NSImage.init(contentsOf:))

    @Bindable var viewModel: BackupViewModel
    @ObservedObject var updateManager: UpdateManager
    @AppStorage("hasAcceptedDisclaimer") private var accepted = false
    @ViewState private var page: WorkspacePage = .prepare
    @ViewState private var focus: URL?
    @ViewState private var editedSection: CopySection?
    @ViewState private var showBatch = false
    @ViewState private var showPlanDetails = false
    @ViewState private var restoreTests = Set<UUID>()
    @Environment(\.colorScheme) var scheme
    private var selected: [VideoProject] { viewModel.projects.filter(\.isSelected) }
    private var busy: Bool { viewModel.progress.isRunning || viewModel.scanInProgress }

    private var workspace: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let image = Self.sidebarMark {
                        Image(nsImage: image).renderingMode(.original).interpolation(.high)
                            .accessibilityHidden(true)
                    }
                    Text("BackupVideo").font(Studio.font(18, .semibold))
                }.padding(.bottom, 5)
                Divider().padding(.bottom, 6)
                ForEach(WorkspacePage.allCases, id: \.self) { item in
                    Button { page = item } label: {
                        HStack(spacing: 9) {
                            Image(systemName: item.icon).frame(width: 17).foregroundStyle(page == item ? Studio.link : Color.secondary)
                            Text(item.rawValue)
                            Spacer()
                        }.font(Studio.font(14, page == item ? .semibold : .regular))
                            .padding(.horizontal, 9).frame(height: 30)
                            .background(page == item ? Studio.primary.opacity(scheme == .dark ? 0.65 : 0.13) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(page == item ? .isSelected : [])
                }
                Spacer()
                if viewModel.gentleDiskMode {
                    Label("Mode doux", systemImage: "leaf").font(Studio.font(12)).foregroundStyle(.secondary)
                        .help("Débit de copie et de vérification limité à 80 Mio/s cumulés.")
                }
            }.padding(12)
                .navigationSplitViewColumnWidth(min: 155, ideal: 186, max: 215)
        } detail: {
            VStack(spacing: 0) {
                PageBar(title: page.rawValue) {
                    if page == .prepare {
                        Button { viewModel.scanProjects() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.plain).help("Actualiser les montages").accessibilityLabel("Actualiser les montages").disabled(busy)
                    }
                    Spacer()
                    if page == .prepare && !viewModel.projects.isEmpty {
                        Button { viewModel.addSourceURL() } label: {
                            Label("Ajouter une origine…", systemImage: "folder.badge.plus")
                        }.buttonStyle(StudioButton(primary: false)).disabled(busy)
                    } else if page == .archives {
                        Button("Vérifier une archive…") { viewModel.verifyExistingArchive() }
                            .buttonStyle(StudioButton(primary: viewModel.backupReport == nil)).disabled(busy)
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch page {
                        case .prepare:
                            ProjectListView(viewModel: viewModel, focus: $focus)
                            if let index = viewModel.projects.firstIndex(where: { $0.id == focus }) {
                                Divider()
                                PlanInspector(project: $viewModel.projects[index], viewModel: viewModel, edited: $editedSection)
                                    .id(viewModel.projects[index].id)
                            }
                        case .settings: ArchiveSettingsView(viewModel: viewModel, updates: updateManager)
                        case .transfer: ExecutionZoneView(viewModel: viewModel)
                        case .archives:
                            if let url = viewModel.lastAuditedURL, !viewModel.archiveAuditMessage.isEmpty {
                                SectionTitle("Dernier contrôle")
                                DiskPath(url: url)
                                Text(viewModel.archiveAuditMessage).textSelection(.enabled)
                                Divider()
                            }
                            if let report = viewModel.backupReport {
                                BackupReportView(viewModel: viewModel, report: report, restoreTests: $restoreTests)
                            } else if viewModel.lastAuditedURL == nil {
                                EmptyWorkspace(icon: "archivebox", title: "Contrôler une archive", text: "Choisissez une copie sur son disque. Pour une archive déplacée, gardez son manifeste JSON à portée de main.")
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                        .disabled((page == .prepare || page == .settings) && busy)
                }
                if page == .prepare {
                    Divider()
                    HStack {
                        Text("\(selected.count) montage\(selected.count > 1 ? "s" : "") coché\(selected.count > 1 ? "s" : "")")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            if selected.count > 1 || focus != selected.first?.id { showBatch = true }
                            else { viewModel.startBackup() }
                        } label: { Label("Lancer la sauvegarde", systemImage: "arrow.right") }
                        .buttonStyle(StudioButton(primary: true)).disabled(selected.isEmpty || busy)
                    }.padding(.horizontal, 24).padding(.vertical, 12).background(Studio.panel)
                }
            }.background(Studio.paper)
        }
    }

    private var activeWorkspace: some View {
        workspace
        .font(Studio.font(14)).foregroundStyle(Studio.ink)
        .frame(minWidth: 740, minHeight: 500)
        .onAppear { viewModel.restoreBookmarks() }
        .onChange(of: focus) { _, _ in editedSection = nil }
        .onChange(of: viewModel.projects.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == focus }) { focus = selected.first?.id ?? ids.first }
        }
        .onChange(of: viewModel.progress.isRunning) { _, running in
            if running { page = .transfer }
            else if viewModel.showReportDialog || viewModel.showArchiveAudit { page = .archives }
        }
        .onChange(of: viewModel.showErrorAlert) { _, shown in if shown { page = .prepare } }
        .onChange(of: viewModel.backupReport?.results.first?.id) { _, _ in restoreTests.removeAll() }
        .onReceive(NotificationCenter.default.publisher(for: .archiveSettings)) { _ in page = .settings }
    }

    var body: some View {
        activeWorkspace
        .sheet(isPresented: $showBatch) {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("Sauvegarder les montages sélectionnés ?")
                Text("Dossier déjà présent : " + viewModel.collisionPolicy.title).foregroundStyle(.secondary)
                Text(selected.count == 1 ? "1 montage sélectionné" : "\(selected.count) montages sélectionnés")
                DisclosureGroup("Voir les dossiers et les destinations", isExpanded: $showPlanDetails) {
                    ScrollView { Text(viewModel.confirmationMessage).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 180)
                }
                HStack {
                    Spacer()
                    Button("Annuler") { showBatch = false }.buttonStyle(StudioButton(primary: false)).keyboardShortcut(.cancelAction)
                    Button("Lancer la sauvegarde") { showBatch = false; viewModel.startBackup() }
                        .buttonStyle(StudioButton(primary: true))
                }
            }.padding(24).frame(width: 500).onDisappear { showPlanDetails = false }
        }
        .sheet(isPresented: Binding(get: { !accepted }, set: { _ in })) { DisclaimerModalView().interactiveDismissDisabled() }
        .alert("Contrôle de l’archive", isPresented: $viewModel.showArchiveAudit) {
            Button("Fermer", role: .cancel) {}
        } message: { Text(viewModel.archiveAuditMessage) }
        .alert("Impossible de lancer la sauvegarde", isPresented: $viewModel.showErrorAlert) {
            Button("Revoir le plan") { page = .prepare }
            Button("Ouvrir les réglages") { page = .settings }
        } message: { Text(viewModel.errorMessage) }
        .modifier(UpdatePrompt(updates: updateManager))
        .task(id: accepted) {
            guard accepted else { return }
            while !Task.isCancelled {
                await updateManager.check()
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if accepted { Task { await updateManager.check() } }
        }
    }
}

extension Notification.Name { static let archiveSettings = Self("BackupVideo.settings") }

struct EmptyWorkspace: View {
    let icon: String, title: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Studio.link)
            SectionTitle(title)
            Text(text).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
    }
}
