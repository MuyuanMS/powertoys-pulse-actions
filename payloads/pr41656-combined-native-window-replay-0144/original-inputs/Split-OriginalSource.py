import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parent
parts = []
with (root / "original-source.zip").open("rb") as stream:
    while data := stream.read(64 * 1024 * 1024):
        path = root / ("original-source.zip.part" + str(len(parts) + 1).zfill(2))
        path.write_bytes(data)
        parts.append({"path": path.name, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
inputs = json.loads((root / "frozen-inputs.private.json").read_text())
inputs["source_archive_parts"] = parts
inputs["source_archive_transport"] = "Stage sealed64MiB parts, not the110342317-byte full ZIP exceeding GitHub's100MiB blob limit. Guest reconstructs byte-exact ZIP in its owned root and verifies the original whole-archive SHA256 before expansion."
(root / "frozen-inputs.private.json").write_text(json.dumps(inputs, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"parts": parts, "whole_zip_retained_local_only": True}))
