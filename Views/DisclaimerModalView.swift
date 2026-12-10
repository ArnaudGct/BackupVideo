import SwiftUI

struct DisclaimerModalView: View {
    @AppStorage("hasAcceptedDisclaimer") private var hasAcceptedDisclaimer = false
    
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32))
                .foregroundColor(.yellow)
            
            VStack(spacing: 8) {
                Text("Avant votre première sauvegarde")
                    .font(.title)
                    .fontWeight(.bold)
                
                Text("Conditions d’utilisation")
                    .font(.headline)
                    .foregroundColor(.secondary)
            }
            
            ScrollView {
                Text("""
BackupVideo est fourni sans garantie.

Vous restez responsable de vos fichiers. L’auteur décline toute responsabilité en cas de perte de données ou de dommage lié à l’utilisation du logiciel.

Avant de supprimer un original, vérifiez que son montage se restaure depuis la sauvegarde.
""")
                .font(.body)
                .multilineTextAlignment(.leading)
                .padding()
            }
            .frame(maxHeight: 150)
            .background(Color(nsColor: .textBackgroundColor))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
            
            Button(action: {
                LoggerService.shared.log("[SUCCESS] L'utilisateur a explicitement accepté la décharge de responsabilité.")
                hasAcceptedDisclaimer = true
            }) {
                Text("Accepter les conditions")
                    .font(.headline)
                    .frame(maxWidth: .infinity)

            }
            .buttonStyle(StudioButton(primary: true))

            .controlSize(.large)
        }
        .padding(32)
        .frame(width: 500)
    }
}
