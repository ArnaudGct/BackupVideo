import AppKit
import SwiftUI

struct UpdatePrompt: ViewModifier {
  @ObservedObject var updates: UpdateManager
  var openDownload: (URL) -> Bool = { NSWorkspace.shared.open($0) }
  func body(content: Content) -> some View {
    content.alert(item: $updates.notice) { notice in
      switch notice {
      case .available(let version):
        return Alert(
          title: Text("Mise à jour de BackupVideo"),
          message: Text(
            verbatim: String(
              format: "La version %@ est disponible. Version installée : %@.", version.version,
              updates.installed)),
          primaryButton: .default(Text("Télécharger la mise à jour")) {
            Task { await updates.downloadLatest(offered: version, open: openDownload) }
          },
          secondaryButton: .cancel(Text("Plus tard")) { updates.remindLater(version) })
      case .current:
        return Alert(
          title: Text("BackupVideo est à jour"),
          message: Text(verbatim: String(format: "Version installée : %@", updates.installed)))
      case .noRelease:
        return Alert(title: Text("Aucune version stable disponible"))
      case .downloadFailed:
        return Alert(
          title: Text("Impossible d’ouvrir le téléchargement"),
          message: Text("Réessayez depuis les réglages de BackupVideo."))
      case .unavailable:
        return Alert(
          title: Text("Impossible de vérifier les mises à jour"),
          message: Text("Vérifiez votre connexion, puis réessayez."))
      }
    }
  }
}
