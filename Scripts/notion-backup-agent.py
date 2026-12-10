import fcntl
import json
import os
import pathlib
import re
import subprocess
import tempfile
import time
import unicodedata
from urllib.parse import unquote, urlsplit

ROOT = pathlib.Path(__file__).resolve().parent
UUID = re.compile(r"[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}", re.I)


def identifier(value):
    if not isinstance(value, str) or not UUID.fullmatch(value):
        raise ValueError("Identifiant du catalogue invalide.")
    return value.lower()


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, data):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, encoding="utf-8", delete=False) as file:
        json.dump(data, file, ensure_ascii=False)
        file.flush()
        os.fsync(file.fileno())
    os.replace(file.name, path)


def source_url(receipt):
    url = urlsplit(receipt["url"])
    if url.scheme != "file" or url.netloc or not url.path.startswith("/") or url.query or url.fragment:
        raise ValueError("Lien de dossier CreateVideo invalide.")
    return pathlib.Path(unquote(url.path)).resolve(strict=True)


def resolve(job, catalogue, test_id):
    project_id, client_id = identifier(job["id"]), identifier(job["client"])
    cache = read(catalogue)
    owners = [x for x in cache["rows"]["clients"]
              if (x.get("notionPage") or "").lower() == client_id and not x.get("is_archived")]
    if len(owners) != 1:
        raise ValueError("Le client Notion doit être identifié dans le catalogue CreateVideo.")
    owner = owners[0]
    linked = [x for x in cache["rows"]["projects"]
              if (x.get("notionPage") or "").lower() == project_id and not x.get("is_archived")]
    if len(linked) > 1 or (linked and linked[0].get("client_id", "").lower() != owner["id"].lower()):
        raise ValueError("Le lien du projet et de son client dans CreateVideo est ambigu.")
    receipts = []
    if linked:
        tracker = identifier(linked[0]["id"])
        alias_data = cache.get("aliases", [])
        aliases = dict(zip(alias_data[::2], alias_data[1::2])) if isinstance(alias_data, list) else alias_data
        aliases = {identifier(key): identifier(value) for key, value in aliases.items()}
        def canonical(value):
            visited = set()
            value = identifier(value)
            while value in aliases:
                if value in visited:
                    raise ValueError("Alias du catalogue invalide.")
                visited.add(value)
                value = aliases[value]
            return identifier(value)
        receipts = [row for row in cache.get("folders", []) if canonical(row["project"]) == tracker]
    automated_path = catalogue.with_suffix("") / "automatisation" / f"{project_id.upper()}.json"
    if automated_path.is_file():
        automated = read(automated_path)
        candidate = source_url(automated)
        marker = candidate / ".createvideo-project"
        matches = marker.is_file() and not marker.is_symlink() and marker.read_text().strip().lower() == project_id
        if matches or (linked and identifier(automated["project"]) == tracker):
            receipts.append(automated)
    paths = {source_url(receipt) for receipt in receipts}
    if len(paths) != 1:
        raise ValueError("Reliez ce projet à un seul dossier dans CreateVideo.")
    folder = paths.pop()
    marker = folder / ".createvideo-project"
    if marker.is_symlink() or (marker.exists() and marker.read_text().strip().lower() != project_id):
        raise ValueError("Le dossier appartient à un autre projet dans CreateVideo.")
    if not folder.is_dir() or (project_id != test_id and "[TEST]" in folder.name.upper()):
        raise ValueError("Dossier du projet indisponible.")
    for row in cache.get("folders", []):
        if linked and canonical(row["project"]) != tracker:
            try:
                other = source_url(row)
            except OSError:
                continue
            same_path = unicodedata.normalize("NFC", str(other)) == unicodedata.normalize("NFC", str(folder))
            if same_path:
                raise ValueError("Le dossier de travail est partagé entre plusieurs projets.")
    return {"project": folder.as_uri(), "client": owner["name"], "title": job["title"], "version": job["version"]}


def main():
    config = read(ROOT / "Configuration.json")
    path = ROOT / "Demandes.json"
    history = read(path) if path.exists() else {}
    known_test = identifier(config["test"])
    service = config.get("dockerService", "")
    if not isinstance(service, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", service):
        raise ValueError("Renseignez dockerService dans Configuration.json.")
    database = config.get("notionProjects")
    override = f" -e PORTAL_NOTION_PROJECTS={identifier(database)}" if database is not None else ""
    remote = (f"set -- $(/usr/bin/docker ps -q --filter label=com.docker.swarm.service.name={service})\n"
              '[ "$#" -eq 1 ] || exit 69\n'
              f'exec /usr/bin/docker exec -i{override} "$1" node -')
    with (ROOT / "read-notion-final-backups.cjs").open("rb") as script:
        result = subprocess.run(["/usr/bin/ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                                 "-o", "ConnectTimeout=8", config["host"], remote],
                                stdin=script, stdout=subprocess.PIPE, check=True, timeout=40)
    jobs = json.loads(result.stdout)
    for job in sorted(jobs, key=lambda row: row["at"]):
        project = identifier(job["id"])
        if project != known_test and (not config["production"] or "[TEST]" in job["title"].upper()):
            continue
        if not (config["since"] <= job["at"] <= int(time.time() * 1000) + 60000) or not re.fullmatch(r"V[1-5]", job["version"]):
            continue
        key = f'{project}|{job["version"]}|{job["at"]}'
        previous = history.get(key, {})
        if previous.get("status") in {"done", "stopped"} or previous.get("next", 0) > time.time():
            continue
        attempts = 1 + previous.get("attempts", 0)
        try:
            payload = resolve(job, pathlib.Path(config["catalogue"]), known_test)
            request = ROOT / "Travail.json"
            save(request, payload)
            transfer = subprocess.run([ROOT / "backup-finale", "--notion", request], capture_output=True, text=True)
            if transfer.returncode == 80:
                history[key] = {"status": "stopped", "attempts": attempts, "date": int(time.time())}
                print(f"{project} {job['version']} arrêtée à la demande de l’utilisateur", flush=True)
            elif transfer.returncode == 0:
                history[key] = {"status": "done", "attempts": attempts, "date": int(time.time())}
                print(f"{project} {job['version']} copiée, tailles contrôlées", flush=True)
            else:
                raise ValueError(transfer.stderr.strip()[:500] or "Le moteur est déjà en cours de transfert.")
        except (OSError, ValueError, KeyError) as error:
            history[key] = {"status": "retry", "attempts": attempts, "next": int(time.time()) + min(900, 60 * attempts),
                            "message": str(error)[:500]}
            print(f"{project} {job['version']} en attente : {str(error)[:500]}", flush=True)
        save(path, history)


if __name__ == "__main__":
    os.umask(0o077)
    with (ROOT / "Agent.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(0)
        main()
