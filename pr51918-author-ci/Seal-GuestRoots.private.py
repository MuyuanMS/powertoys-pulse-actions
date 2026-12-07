import hashlib
import json
import os
import sys
from pathlib import Path


def seal(root):
    entries = []
    for current, directories, files in os.walk(root, followlinks=False):
        for name in directories + files:
            path = Path(current) / name
            if path.is_symlink() or path.is_junction():
                raise ValueError(f"Unqualified reparse root: {path}")
        for name in files:
            path = Path(current) / name
            with path.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            entries.append({"path": str(path), "relative_path": str(path.relative_to(root)),
                            "sha256": digest, "bytes": path.stat().st_size})
    entries.sort(key=lambda entry: entry["relative_path"])
    tree = hashlib.sha256()
    for entry in entries:
        tree.update((entry["relative_path"].replace("\\", "/") + "\0" + str(entry["bytes"]) +
                     "\0" + entry["sha256"] + "\n").encode("utf-8"))
    return {"root": str(root), "files": len(entries), "bytes": sum(entry["bytes"] for entry in entries),
            "tree_sha256": tree.hexdigest(), "entries": entries}


if sys.argv[1] == "--verify-reused":
    packet = Path(sys.argv[2])
    contract = json.loads(Path(sys.argv[3]).read_text(encoding="utf-8-sig"))
    results = []
    for expected in contract["input_sets"]:
        if expected["id"] not in ("source", "packages-base", "packages-three", "packages-two"):
            continue
        relative = Path(expected["portable_root"])
        if relative.is_absolute() or ".." in relative.parts:
            raise ValueError("Unsafe reused-input root")
        root = packet / relative
        if not root.is_dir():
            raise FileNotFoundError(root)
        actual = seal(root)
        for key in ("files", "bytes", "tree_sha256"):
            if actual[key] != expected[key]:
                raise ValueError(f"Reused licensed/source input mismatch: {expected['id']}: {key}")
        results.append({"id": expected["id"], "files": actual["files"], "tree_sha256": actual["tree_sha256"]})
    if len(results) != 4:
        raise ValueError("Missing four exact source/licensed-package input contracts")
    print(json.dumps(results))
else:
    root = Path(sys.argv[1])
    if not root.is_dir():
        raise FileNotFoundError(root)
    print(json.dumps(seal(root)))
