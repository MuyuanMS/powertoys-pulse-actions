import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent
old = root.parent / "native-inputs-qualified-0144"
actual = root.parent / "native-47774848119-artifacts" / "pr41656-f0d6c56-original-literal-native" / "results"
outcome = json.loads((root / "outcome.private.json").read_text())
retained = {}
for entry in json.loads((old / "manifest.private.json").read_text())["files"]:
    data = Path(entry["path"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != entry["sha256"] or len(data) != entry["bytes"]:
        raise RuntimeError("Previous sealed29 packet changed")
    retained[entry["path"]] = {key: entry[key] for key in ("path", "sha256", "bytes")}
for path in [old / "manifest.private.json", actual / "native-validation.actual.private.json",
             actual / "exact-FancyZonesLib-build.log", actual / "exact-FancyZonesLib.binlog"] + sorted(actual.glob("exact-*-expanded.xml")):
    data = path.read_bytes()
    retained[str(path)] = {"path": str(path), "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}
outcome["retained_evidence"] = list(retained.values())
outcome["last_live_gate"] = json.loads((root / "live-gate.private.json").read_text(encoding="utf-8-sig"))
activity = json.loads((root / "live-activity.private.json").read_text(encoding="utf-8-sig"))
if outcome["last_live_gate"]["reason"] != "current" or activity["head_sha"] != outcome["head_sha"] or activity["source_updated_at"] != outcome["source_updated_at"]:
    raise RuntimeError("Latest source gate changed")
literal = json.loads((root / "live-literal.private.json").read_text(encoding="utf-8-sig"))
if literal["body_sha256"] != "59b7bc5d14374f563da099f077d245a9cdf1f54d72e874a41c7689e37619d0f1":
    raise RuntimeError("Latest posted literal changed")
outcome["live_literal"] = literal
audit = json.loads((root / "source-include-audit.private.json").read_text())
outcome["source_audit"] = {"projects": len(audit["projects"]), "literal_include_edges": len(audit["include_edges"]),
                         "unresolved": len(audit["unresolved"]), "macro_includes": len(audit["macro_include_directives"]),
                         "documented_noncompiled_platform_requirements": len(audit["noncompiled_platform_requirements"])}
inputs = json.loads((root / "frozen-inputs.private.json").read_text())
outcome["source_transport"] = {"parts": inputs["source_archive_parts"],
                             "stage_only_packet_relative_path_files": True,
                             "whole_original_source_zip_local_only": True,
                             "reason": "Full original ZIP110342317 bytes exceeds GitHub100MiB blob limit; two sealed parts reconstruct identical bytes in guest."}
(root / "outcome.private.json").write_text(json.dumps(outcome, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"retained_evidence": len(retained), "old29_verified": True, "latest_gate": outcome["last_live_gate"]["checked_at"]}))
