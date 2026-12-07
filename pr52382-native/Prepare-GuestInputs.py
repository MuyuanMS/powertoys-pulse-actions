import hashlib
import json
import pathlib
import subprocess
import xml.etree.ElementTree as ET

HERE = pathlib.Path(__file__).resolve().parent
OWNER = HERE.parents[1]
SOURCE = OWNER.parent / "access-restored-pr52382" / "exact-head"
QUAL = OWNER.parent / "pr-update-20261205-1842" / "pr52382" / "first-build-qualification.private.json"
HEAD = "8521c40d6ac95cea2e28a5e3fc012bd4ebe78474"
TREE = "127cf5e7dba99c3d10d738987472cbb3637ecfe3"


def git(*arguments):
    return subprocess.check_output(["git", "-C", str(SOURCE), *arguments])


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save(name, value):
    (HERE / name).write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


if git("rev-parse", "HEAD").decode().strip() != HEAD or git("rev-parse", "HEAD^{tree}").decode().strip() != TREE:
    raise ValueError("Original source identity changed")
if git("status", "--porcelain", "--untracked-files=no").strip():
    raise ValueError("Original tracked source changed")
q = json.loads(QUAL.read_text(encoding="utf-8-sig"))
for path, entry in q["input_files"].items():
    if sha(pathlib.Path(path)).upper() != entry["sha256"].upper():
        raise ValueError(f"Approved source hash changed: {path}")
tracked = []
gitlinks = []
index_entries = [item for item in git("ls-files", "--stage", "-z").split(b"\0") if item]
blob_names = [item.split(b"\t", 1)[0].decode().split()[1] for item in index_entries
              if not item.startswith(b"160000 ")]
batch = subprocess.run(["git", "-C", str(SOURCE), "cat-file", "--batch"],
                       input=("\n".join(blob_names) + "\n").encode(),
                       capture_output=True, check=True).stdout
raw = {}
offset = 0
for blob in blob_names:
    end = batch.index(b"\n", offset)
    header = batch[offset:end].split()
    if header[0].decode() != blob or header[1] != b"blob":
        raise ValueError("Unexpected pinned Git batch object")
    length = int(header[2])
    data = batch[end + 1:end + 1 + length]
    raw[blob] = data
    offset = end + 2 + length
for item in index_entries:
    if not item:
        continue
    mode_blob_stage, name = item.split(b"\t", 1)
    mode, blob, stage = mode_blob_stage.decode().split()
    relative = name.decode("utf-8")
    path = SOURCE / pathlib.Path(*pathlib.PurePosixPath(relative).parts)
    if mode == "160000":
        gitlinks.append({"relative_path": relative, "commit": blob})
    else:
        data = raw[blob]
        actual_blob = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
        if actual_blob != blob:
            raise ValueError(f"Pinned raw Git blob integrity mismatch: {relative}")
        tracked.append({"relative_path": relative, "source_checkout_path": str(path), "sha256": hashlib.sha256(data).hexdigest(),
                        "bytes": len(data), "blob_sha": blob, "mode": mode})
save("original-full-raw-source.private.json", {
    "head_sha": HEAD, "tree_sha": TREE, "files": tracked, "gitlinks": gitlinks,
    "raw_eol_and_git_blob_verified": True, "source_tree_clean": True,
    "raw_blob_source": "git cat-file --batch, not newline-normalized working-tree copies or followed symlink targets",
})
projects = []
for path, entry in q["literal_project_graph"].items():
    relative = str(pathlib.Path(path).relative_to(SOURCE))
    root = ET.parse(path).getroot()
    imports = [dict(e.attrib) for e in root.iter() if e.tag.rsplit("}", 1)[-1] in ("Import", "Sdk")]
    packages = [dict(e.attrib) for e in root.iter() if e.tag.rsplit("}", 1)[-1] == "PackageReference"]
    projects.append({"relative_path": relative, "sha256": entry["sha256"].lower(),
                     "imports": imports, "package_references": packages,
                     "original_references": [str(pathlib.Path(p).relative_to(SOURCE)) for p in entry["literal_references"]]})
save("original-22-project-closure.private.json", projects)
writers = []
for path in q["input_files"]:
    if pathlib.Path(path).suffix not in (".props", ".targets", ".csproj", ".vcxproj"):
        continue
    root = ET.parse(path).getroot()
    for target in root.iter():
        if target.tag.rsplit("}", 1)[-1] != "Target":
            continue
        operations = [{"task": e.tag.rsplit("}", 1)[-1], "attributes": dict(e.attrib)}
                      for e in target.iter() if e.tag.rsplit("}", 1)[-1] in
                      ("Exec", "WriteLinesToFile", "Copy", "Move", "Delete", "MakeDir", "MSBuild")]
        if operations:
            writers.append({"relative_path": str(pathlib.Path(path).relative_to(SOURCE)),
                            "sha256": sha(pathlib.Path(path)), "target": dict(target.attrib), "operations": operations})
save("original-source-writer-edges.private.json", writers)
receipt = OWNER / "pr52585" / "native-47769929895-artifacts" / "pr52585-current-original-native-results" / "original-x64" / "native-failure.private.json"
tools = json.loads(receipt.read_text(encoding="utf-8-sig"))["tools"]
selected = [t for t in tools if t["path"].endswith(("MSBuild.exe", "cl.exe", "rc.exe", "vcpkg.exe"))]
save("expected-guest-tools.private.json", {
    "source_receipt": str(receipt), "source_receipt_sha256": sha(receipt),
    "qualified_run": 47769929895, "producer_source": "0600ab13164011fe26fdbf7cc592e333ea006b5",
    "runner_label": "windows-2025-vs2026", "image_version": "20261129.326.1",
    "tools": selected, "msbuild_source_commit": "8df097b6fde5c4f0c66326c9a68d450cfa1810c6",
    "vcpkg_source_commit": "51bf87ca6e9bf3e622d84ff323bd202ab1ca0c0b",
    "compatibility": "Own original global.json SDK11.0.100 and Cpp.Build.props SDK26100 with VisualStudioVersion18 => v145 match this exact guest. Directory 14.52.37025 and cl.exe file/product 19.52/14.52.37029 remain distinct, compared by exact SHA256; no minor-bin equivalence assumed.",
})
print(json.dumps({"raw_source_files": len(tracked), "gitlinks": len(gitlinks), "original_projects": len(projects),
                  "source_writer_targets": len(writers), "host_evaluation_restore_compiler_runtime": 0}))
