import hashlib
import json
import subprocess
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parent
head = "f0d6c56baab7843e38eff6e8c92dbca5e7b70450"
graph_path = root.parent / "windows2022-qualification-0144" / "transitive-package-closure.private.json"
graph = json.loads(graph_path.read_text())


def digest(data):
    return hashlib.sha256(data).hexdigest()


listing = subprocess.run(
    ["git", "-C", r"C:\PowerToys", "ls-tree", "-r", "-z", head],
    capture_output=True, check=True,
).stdout
blobs = []
for row in listing.split(b"\0"):
    if not row:
        continue
    metadata, path = row.split(b"\t", 1)
    mode, kind, sha = metadata.split()
    if kind == b"blob":
        blobs.append((mode, sha, path.decode()))
objects = subprocess.Popen(
    ["git", "-C", r"C:\PowerToys", "cat-file", "--batch"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE,
)
source_files = []
with zipfile.ZipFile(root / "original-source.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
    archive.comment = head.encode()
    for mode, sha, path in blobs:
        objects.stdin.write(sha + b"\n")
        objects.stdin.flush()
        object_sha, kind, length = objects.stdout.readline().split()
        length = int(length)
        data = objects.stdout.read(length)
        separator = objects.stdout.read(1)
        git_sha = hashlib.sha1(b"blob " + str(length).encode() + b"\0" + data).hexdigest().encode()
        if object_sha != sha or kind != b"blob" or separator != b"\n" or git_sha != sha:
            raise RuntimeError("Raw Git object response differs")
        entry = zipfile.ZipInfo(path, date_time=(1980, 1, 1, 0, 0, 0))
        entry.external_attr = int(mode, 8) << 16
        entry.compress_type = zipfile.ZIP_DEFLATED
        archive.writestr(entry, data)
        source_files.append({"path": path.replace("/", "\\"), "sha256": digest(data), "bytes": len(data), "git_blob": sha.decode(), "git_mode": mode.decode()})
objects.stdin.close()
if objects.wait() != 0:
    raise RuntimeError("Raw Git batch read failed")

with zipfile.ZipFile(root / "original-source.zip") as archive:
    for entry in source_files:
        data = archive.read(entry["path"].replace("\\", "/"))
        if digest(data) != entry["sha256"] or len(data) != entry["bytes"]:
            raise RuntimeError("Raw original archive input differs: " + entry["path"])
old_inventory = json.loads((root.parent / "native-inputs-qualified-0144" / "frozen-inputs.private.json").read_text())
by_path = {entry["path"]: entry for entry in source_files}
for entry in old_inventory["source_files"]:
    if by_path[entry["path"]]["sha256"] != entry["sha256"]:
        raise RuntimeError("Previously sealed original620 input changed")

archive_records = []
for path in sorted(root.glob("*.zip")) + sorted(root.glob("*.nupkg")):
    data = path.read_bytes()
    archive_records.append({"path": path.name, "sha256": digest(data), "bytes": len(data)})

packages = []
security = json.loads((root / "package-security.actual.private.json").read_text(encoding="utf-8-sig"))
for package in security:
    path = root / Path(package["path"]).name
    if package["verify_exit"] != 0 or digest(path.read_bytes()) != package["sha256"]:
        raise RuntimeError("Unverified original package")
    log = Path(package["verify_log"]).read_text(encoding="utf-8-sig")
    if "Successfully verified package" not in log or "error NU" in log:
        raise RuntimeError("No authentic successful signature verdict")
    code_files = []
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            if not entry.is_dir() and entry.filename.split("/")[0].lower() in ("build", "sdk", "include", "bin", "tools"):
                data = archive.read(entry)
                code_files.append({"path": entry.filename.replace("/", "\\"), "sha256": digest(data), "bytes": len(data)})
    packages.append({"id": package["id"], "version": package["version"], "archive": path.name,
                     "sha256": package["sha256"], "code_files": code_files})

frozen = {
    "number": 41656, "head_sha": head,
    "source_archive": "original-source.zip", "source_files": source_files,
    "source_scope": "Every raw blob in the exact original Git tree, not a directory allowlist",
    "old_620_inputs_identical": True,
    "literal_path": "src\\modules\\fancyzones\\FancyZonesLib\\FancyZonesData\\AppZoneHistory.cpp",
    "literal_file": "literal-AppZoneHistory.cpp",
    "literal_sha256": "6c7d058d933eb3d2cd1de9d914d0c19a31ba135b545950abda517842b52564e0",
    "archives": archive_records, "packages": packages, "graph": graph["own_project_graph"],
    "gitlinks": [
        {"path": "deps\\spdlog", "commit": "616866fcf40340ea25a8f218369bad810ef58e72", "archive": "gitlink-spdlog.zip"},
        {"path": "deps\\expected-lite", "commit": "95b9cb015fa17baa749c2b396b335906e1596a9e", "archive": "gitlink-expected-lite.zip"},
        {"path": "deps\\cziplib", "commit": "81314fff0a882b72a9ad321e7a3311660125b56e", "archive": "gitlink-cziplib.zip"},
    ],
    "headless_tests": [
        "AppZoneHistoryParse", "AppZoneHistoryParseEmpty", "AppZoneHistoryParseInvalid",
        "AppLastZoneInvalidWindow", "AppLastZoneNullWindow", "AppLastZoneRemoveNullWindow",
    ],
    "configuration": "Release", "platform": "x64",
    "package_root": "packages",
    "supersedes_old_package_root": "Earlier retained recipes incorrectly resolved relative imports to src\\packages. Exact original XML normalizes to tree\\packages, for all eight projects.",
}
(root / "frozen-inputs.private.json").write_text(json.dumps(frozen, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"source_files_verified": len(source_files), "original_signed_packages": len(packages),
                  "transitive_projects": len(frozen["graph"]), "headless_tests": len(frozen["headless_tests"])}))
