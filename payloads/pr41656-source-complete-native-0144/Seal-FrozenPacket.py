import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent
outcome = json.loads((root / "outcome.private.json").read_text())
files = []
for path in sorted(root.iterdir()):
    if path.is_file() and path.name != "manifest.private.json":
        data = path.read_bytes()
        entry = {"path": str(path), "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}
        if path.name != "original-source.zip":
            if len(data) >= 100 * 1024 * 1024:
                raise RuntimeError("Staged file exceeds GitHub blob limit")
            entry["packet_relative_path"] = path.name
        files.append(entry)
for entry in outcome["retained_evidence"]:
    data = Path(entry["path"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != entry["sha256"] or len(data) != entry["bytes"]:
        raise RuntimeError("Actual retained backend receipt changed")
    files.append(entry)
manifest = {
    "number": outcome["number"], "head_sha": outcome["head_sha"],
    "source_updated_at": outcome["source_updated_at"], "suite_revision": outcome["suite_revision"],
    "private_only": True, "publish_candidate": False, "files": files,
    "guest_path_rule": "Coordinator stages all packet_relative_path files together. Guest validates these relative paths and the exact manifest SHA256; original absolute paths retain local evidence provenance.",
    "self_hash_rule": "Manifest itself excluded; coordinator verifies its separately returned hash.",
}
path = root / "manifest.private.json"
path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
for entry in manifest["files"]:
    data = Path(entry["path"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != entry["sha256"] or len(data) != entry["bytes"]:
        raise RuntimeError("Packet seal failed")
print(json.dumps({"path": str(path), "files_verified": len(files),
                  "packet_files": sum("packet_relative_path" in f for f in files),
                  "sha256": hashlib.sha256(path.read_bytes()).hexdigest(), "bytes": path.stat().st_size}))
