BackupVideo 1.4.0 pour macOS

BackupVideo archive des projets vidéo dans des dossiers consultables depuis le Finder. Le plan indique les copies, les destinations et les exclusions de chaque projet. Le réglage de débit doux est actif à la première utilisation. Une préférence déjà enregistrée garde sa valeur.

Installer BackupVideo

[Télécharger le DMG macOS depuis GitHub Releases](https://github.com/ArnaudGct/BackupVideo/releases/latest). Ouvrir le DMG puis déplacer BackupVideo dans Applications. La version stable 1.4.0 contient les exécutables Apple Silicon et Intel pour macOS 14 ou ultérieur. Elle porte une signature locale ad hoc. Elle n’est pas notarisée par Apple.

Dans Préparation, la case de l’en-tête sélectionne ou désélectionne tous les montages. Un tiret indique une sélection partielle. Les cases de chaque ligne choisissent les projets à copier. Cliquer sur le nom d’un montage ouvre directement ses paramètres. Sélectionner un dossier pour modifier ses destinations, puis enregistrer. L’annulation conserve le plan précédent. Le transfert s’ouvre au lancement. Archives conserve le dernier rapport de la session et permet de révéler le dossier dans le Finder, de relire la destination ou d’emporter son manifeste.

Les suites du dossier Tests couvrent la reprise, les collisions, la vérification des archives et les préférences avec des fichiers générés pour les essais. Les essais sur partage SMB et sur un jeu de 200 Go restent à effectuer.

Préparer la copie

Choisir les origines et les destinations. Au premier lancement après migration, un ancien chemin dépourvu d’identité de volume fiable exige une nouvelle sélection. La liste des projets lit le premier niveau des origines. Le calcul des tailles se lance à la demande.

Consulter le plan avant de lancer. Les dossiers de travail configurés, y compris les projets décochés, sont protégés contre un recouvrement par une destination. Les dossiers activés sans destination interrompent le lancement. Une source d’archives finales gagne à être stabilisée en fermant le montage et les exports.

Copier et vérifier

Pour une copie neuve, le moteur lit le contenu du fichier source une fois, calcule SHA-256 au fil de l’écriture, synchronise le fichier puis relit sa destination. Le mode doux vise environ 80 Mio/s en cumulant les lectures et écritures de contenu. Deux destinations donnent lieu à deux transferts séquentiels. Le plafond décrit les appels de l’application. Les caches système, les métadonnées et le serveur de fichiers influencent l’activité physique.

« Remplacer » construit une génération complète. « Compléter » garde les éléments supplémentaires de l’ancienne archive. Une fusion inchangée réutilise les fichiers identiques. Lors d’une fusion modifiée, le moteur essaie de cloner les éléments conservés sur le volume destination. En l’absence de clonage, il les recopie et les relit. Il faut alors disposer d’assez de place pour la génération en préparation et l’ancienne. Une réservation d’espace ajustée à la taille protège la fin du transfert.

Un dossier de suivi caché .BackupVideo-… à côté de l’archive conserve le manifeste et le journal de publication. Garder ce dossier lors d’un déplacement, ou exporter le manifeste depuis le menu Fichier. Si un panneau Finder ajoute une autorisation macOS au dossier archivé, le contrôle autonome la signale comme réserve et vérifie le reste. Le contrôle avant la corbeille exige toujours une égalité exacte. Le manifeste couvre les éléments du projet source inclus dans cette opération. Les anciens fichiers supplémentaires conservés lors d’une fusion restent hors de ce périmètre.

Le basculement utilise l’échange de noms du volume si disponible. Le repli par deux renommages exclusifs garde une version récupérable. Après interruption, reprendre la sauvegarde vers le même emplacement. Le moteur examine le journal avant d’écrire. Une identité ambiguë interrompt la reprise et conserve les éléments concernés. La relecture confirme les octets présentés par le système de fichiers. La tenue après coupure électrique dépend aussi du support et du serveur.

Restaurer

Depuis le menu Fichier, « Vérifier une archive » contrôle les données, les liens et les métadonnées enregistrées depuis la destination. Pour transporter le projet, exporter son manifeste à côté du dossier, puis choisir ce fichier pendant le contrôle au nouvel emplacement. Un manifeste contient les noms relatifs des fichiers. L’export de diagnostic proposé séparément utilise des compteurs et des codes d’erreur.

L’archive conserve les liens internes sous une forme relative. Une cible externe, absente ou exclue entraîne une réserve. Les ACL, les permissions, les propriétaires, les dates de modification des fichiers et dossiers, les attributs et les fourches de ressources entrent dans le contrôle. L’attribut de provenance du système et le drapeau de compression physique sont exclus du contrat.

Avant de libérer l’original, ouvrir le projet restauré avec ses sources indisponibles et lancer un export. Dans Premiere Pro, vérifier les médias externes et les proxys. Pour les compositions After Effects liées, rassembler aussi leurs dépendances, polices et modules. Le logiciel exige la confirmation de cet essai, une archive complète sans réserve, un support physique indépendant identifiable et une nouvelle comparaison avant toute mise à la corbeille. L’identité physique d’un NAS distant reste indéterminée pour ce contrôle.

Mises à jour macOS

Au lancement, au retour dans l’application et ensuite toutes les six heures, BackupVideo vérifie sa dernière version stable. Dans Réglages, la rubrique « Mises à jour » affiche la version installée et propose « Rechercher les mises à jour ». La vérification est aussi accessible dans le menu BackupVideo. L’alerte native reprend celle de Tracker. « Plus tard » reporte cette version pendant 24 heures. Le bouton de téléchargement revérifie la version et ouvre le DMG dans le navigateur.

Le dépôt public `ArnaudGct/BackupVideo` distribue le DMG depuis GitHub Releases. Si GitHub masque le dépôt, la même app consulte le manifeste BackupVideo sur le serveur de Tracker et ouvre `/downloads/backupvideo?minimum_version=…` dans une session web autorisée. Une release publique absente, une limite GitHub et une erreur réseau ont des résultats distincts. Le workflow « Distribution macOS » synchronise la version stable et son empreinte sur le serveur à chaque publication, lors d’un changement de release et toutes les six heures. L’accès de publication est propre à BackupVideo.

Tests et distribution

Les commandes « bash Tests/run_reliability.sh » et « bash Tests/run_preferences_regression.sh » utilisent des données synthétiques. Un environnement Xcode équipé de Swift Testing ou XCTest dispose aussi de la cible de tests SwiftPM. La commande « ./build_and_run.sh » produit un bundle de développement dans un dossier temporaire neuf et le lance. L’option --no-open effectue uniquement la compilation.

Une révision Git propre et le fichier VERSION déterminent le paquet. « ./release.sh --local » construit un ZIP universel pour les essais internes, signé ad hoc. Pour reproduire le DMG 1.4.0 signé localement, utiliser « ./release.sh --stable-local » sur le tag v1.4.0. « ./release.sh --public » exige le tag vVERSION, une identité DEVELOPER_ID_APPLICATION et un profil NOTARY_PROFILE du trousseau. Il signe, soumet à Apple, agrafe le ticket et contrôle le DMG monté. Une sortie existante est conservée.

L’exécutable du bundle accepte aussi --verify-archive ARCHIVE [MANIFESTE]. Code de sortie 0 pour un contrôle complet, 2 pour un contrôle avec réserves ou exclusions, 1 pour un échec et 64 pour des arguments invalides.
