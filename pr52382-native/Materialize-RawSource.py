import hashlib
import json
import pathlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1]).resolve()
packet = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
head = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"]).decode().strip()
tree = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD^{tree}"]).decode().strip()
if head != packet["head_sha"] or tree != packet["tree_sha"]:
    raise ValueError("Guest source head/tree mismatch")
entries = packet["files"]
batch = subprocess.run(["git", "-C", str(root), "cat-file", "--batch"],
                       input=("\n".join(p["blob_sha"] for p in entries) + "\n").encode(),
                       capture_output=True, check=True).stdout
offset = 0
for entry in entries:
    end = batch.index(b"\n", offset)
    header = batch[offset:end].split()
    length = int(header[2])
    data = batch[end + 1:end + 1 + length]
    offset = end + 2 + length
    if header[0].decode() != entry["blob_sha"] or header[1] != b"blob" or len(data) != entry["bytes"]:
        raise ValueError("Guest raw Git object binding mismatch")
    if hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise ValueError(f"Guest original raw source hash mismatch: {entry['relative_path']}")
    relative = pathlib.PurePosixPath(entry["relative_path"])
    if relative.is_absolute() or ".." in relative.parts:
        raise ValueError("Invalid original path")
    path = root / pathlib.Path(*relative.parts)
    if path.is_symlink():
        path.unlink()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
print(json.dumps({"head_sha": head, "tree_sha": tree, "exact_raw_files_materialized": len(entries),
                  "literal_lane": "unchanged original, no suggestion overlay or provider bypass",
                  "product_code_executed": False}))
