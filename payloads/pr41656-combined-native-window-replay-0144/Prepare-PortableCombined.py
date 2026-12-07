import hashlib
import json
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent
checkout = Path(r"C:\pt-pulse-native-41656-0144")
baseline = "4f661f3aa23847853dbbce7c458c55f6cc74dd5e"
assert subprocess.check_output(["git", "-C", str(checkout), "rev-parse", "HEAD"]).decode().strip() == baseline
source = checkout / "payloads" / "pr41656-source-complete-native-0144"
manifest_path = source / "manifest.private.json"
manifest = json.loads(manifest_path.read_text(encoding="utf-8-sig"))
destination = root / "original-inputs"
destination.mkdir(exist_ok=True)
equivalence = []
for entry in manifest["files"]:
    if "packet_relative_path" not in entry:
        continue
    name = entry["packet_relative_path"]
    data = (source / name).read_bytes()
    assert hashlib.sha256(data).hexdigest() == entry["sha256"] and len(data) == entry["bytes"], name
    (destination / name).write_bytes(data)
    equivalence.append({"path": "original-inputs\\" + name, "sha256": entry["sha256"], "bytes": entry["bytes"]})
assert len(equivalence) == 38
for name in ("manifest.private.json", ".gitattributes"):
    (destination / name).write_bytes((source / name).read_bytes())
(root / ".gitattributes").write_bytes((source / ".gitattributes").read_bytes())
runtime = root.parent / "actual-native-runtime-0144"
for name in ("Capture-BuiltNativeInputs.ps1", "Invoke-OriginalWindowRuntime.ps1"):
    (root / name).write_bytes((runtime / name).read_bytes())
original_workflow = checkout / ".github" / "workflows" / "refresh-dashboard-data.yml"
(root / "baseline-workflow.yml").write_bytes(original_workflow.read_bytes())
proof = {
    "number": 41656, "head_sha": "f0d6c56baab7843e38eff6e8c92dbca5e7b70450",
    "suite_revision": "559a29d00e1b6768e1333080b864125231190729",
    "coordinator_baseline_commit": baseline,
    "prior_successful_reference_run": 47792505726,
    "prior_guest_disposed_and_binaries_unavailable": True,
    "portable_input_count": len(equivalence), "all_38_inputs_byte_identical": True,
    "original_manifest_sha256": hashlib.sha256(manifest_path.read_bytes()).hexdigest(),
    "original_manifest_bytes": manifest_path.stat().st_size,
    "files": equivalence,
    "native_recipe": "Unchanged coordinator4f661f3 corrected reconstruction before both extractions, nested under original-inputs",
    "replay": "One justified fresh original/literal build replay; new run/source and receipt identities must be recorded, never relabeled47792505726."
}
(root / "unchanged-input-equivalence.private.json").write_text(json.dumps(proof, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"original_inputs_verified": len(equivalence), "original_manifest_sha256": proof["original_manifest_sha256"]}))
