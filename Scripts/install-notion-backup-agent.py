import os
import pathlib
import plistlib
import shutil
import subprocess
import sys

os.umask(0o077)
compiled, configuration = map(pathlib.Path, sys.argv[1:])
scripts = pathlib.Path(__file__).parent
library = pathlib.Path.home() / "Library"
root = library / "Application Support/BackupVideo/Sauvegarde Notion"
label = "fr.arnaudgct.backupvideo.notion"
plist = library / "LaunchAgents" / (label + ".plist")
if root.exists() or plist.exists():
    raise SystemExit("Un agent de sauvegarde Notion existe déjà.")
root.mkdir(mode=0o700)
shutil.copy2(compiled, root / "backup-finale")
shutil.copy2(configuration, root / "Configuration.json")
for name in ("notion-backup-agent.py", "read-notion-final-backups.cjs"):
    shutil.copy2(scripts / name, root / name)
with plist.open("xb") as f:
    plistlib.dump({"Label": label, "RunAtLoad": True, "StartInterval": 60,
                   "LimitLoadToSessionType": "Aqua", "ProgramArguments": [sys.executable, str(root / "notion-backup-agent.py")],
                   "StandardOutPath": str(root / "Demandes.log"), "StandardErrorPath": str(root / "Erreurs.log")}, f)
subprocess.run(["/usr/bin/plutil", "-lint", plist], check=True)
subprocess.run(["/bin/launchctl", "bootstrap", f"gui/{os.getuid()}", plist], check=True)
