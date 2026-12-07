import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent
outcome = json.loads((root / "outcome.private.json").read_text())
gate = json.loads((root / "live-gate.private.json").read_text(encoding="utf-8-sig"))
activity = json.loads((root / "live-activity.private.json").read_text(encoding="utf-8-sig"))
literal = json.loads((root / "live-literal.private.json").read_text(encoding="utf-8-sig"))
assert gate["reason"] == "current" and activity["head_sha"] == outcome["head_sha"]
assert activity["source_updated_at"] == outcome["source_updated_at"]
assert literal["body_sha256"] == "59b7bc5d14374f563da099f077d245a9cdf1f54d72e874a41c7689e37619d0f1"
outcome["last_live_gate"] = gate
outcome["last_live_literal"] = literal
outcome["new_actual_run_id"] = None
outcome["new_actual_source_sha"] = None
outcome["actual_replay_pending"] = True
(root / "outcome.private.json").write_text(json.dumps(outcome, indent=2) + "\n", encoding="utf-8")
files = []
for path in sorted(root.rglob("*")):
    if not path.is_file() or path == root / "manifest.private.json":
        continue
    data = path.read_bytes()
    if len(data) >= 100 * 1024 * 1024:
        raise RuntimeError("Portable file exceeds GitHub blob limit")
    files.append({"path": str(path), "packet_relative_path": str(path.relative_to(root)),
                  "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
manifest = {key: outcome[key] for key in ("number", "head_sha", "source_updated_at", "suite_revision", "publish_candidate")}
manifest["files"] = files
manifest["input_packet_ready"] = True
manifest["actual_replay_executed"] = False
path = root / "manifest.private.json"
path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"path": str(path), "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                  "bytes": path.stat().st_size, "portable_files": len(files)}))
