import base64
import hashlib
import json
import pathlib
import subprocess

HERE = pathlib.Path(__file__).resolve().parent
SOURCES = [
    ("microsoft/msbuild", "8df097b6fde5c4f0c66326c9a68d450cfa1810c6",
     ["RoslynCodeTaskFactory.cs", "src/Framework/Utilities/TaskFactoryUtilities.cs",
      "src/Framework/FileUtilities.cs", "src/Framework/FileUtilities_TempFiles.cs",
      "src/Tasks/RoslynCodeTaskFactory/RoslynCodeTaskFactoryCompilers.cs"]),
    ("microsoft/vcpkg-tool", "51bf87ca6e9bf3e622d84ff323bd202ab1ca0c0b",
     ["src/vcpkg/commands.install.cpp", "src/vcpkg/base/system.process.cpp",
      "src/vcpkg/binarycaching.cpp", "src/vcpkg/base/downloads.cpp", "src/vcpkg/vcpkgpaths.cpp",
      "src/vcpkg/registries.cpp", "src/vcpkg/tools.cpp", "src/vcpkg/commands.build.cpp",
      "src/vcpkg/buildenvironment.cpp",
      "src/vcpkg/base/system.cpp"]),
]
existing = HERE / "implementation-source-recovery.private.json"
receipts = json.loads(existing.read_text(encoding="utf-8"))["receipts"] if existing.exists() else []


def api(endpoint):
    result = subprocess.run(["gh", "api", "--hostname", "github.com", endpoint],
                            capture_output=True, text=True, check=False)
    if result.returncode:
        raise RuntimeError(f"Exact source GET failed: {endpoint}; exit={result.returncode}; {result.stderr.strip()}")
    return json.loads(result.stdout)


try:
    for repo, commit, requested in SOURCES:
        pending = []
        for name in requested:
            matched = [r for r in receipts if r["repository"] == repo and r["commit"] == commit and
                       (r["repository_path"] == name or ("/" not in name and r["repository_path"].endswith("/" + name)))]
            if len(matched) == 1:
                if hashlib.sha256(pathlib.Path(matched[0]["path"]).read_bytes()).hexdigest() != matched[0]["sha256"]:
                    raise RuntimeError("Previously recovered source bytes changed")
            else:
                pending.append(name)
        if not pending:
            continue
        tree = api(f"repos/{repo}/git/trees/{commit}?recursive=1")
        if tree.get("truncated"):
            raise RuntimeError(f"Pinned source tree was truncated: {repo}@{commit}")
        blobs = [p for p in tree["tree"] if p["type"] == "blob"]
        for name in pending:
            matched = [p for p in blobs if p["path"] == name or
                       ("/" not in name and p["path"].endswith("/" + name))]
            if len(matched) != 1:
                raise RuntimeError(f"Exact selected implementation not uniquely identified: {repo}@{commit}:{name}")
            item = matched[0]
            blob = api(f"repos/{repo}/git/blobs/{item['sha']}")
            if blob["encoding"] != "base64":
                raise RuntimeError("Unexpected GitHub blob encoding")
            data = base64.b64decode(blob["content"])
            actual = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
            if actual != item["sha"]:
                raise RuntimeError(f"Git blob integrity mismatch: {item['path']}")
            path = HERE / "implementation-sources" / repo.split("/")[1] / pathlib.Path(*pathlib.PurePosixPath(item["path"]).parts)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            receipts.append({"repository": repo, "commit": commit, "repository_path": item["path"],
                             "blob_sha": actual, "path": str(path),
                             "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
    status = {"phase": "selected_implementations_recovered", "receipts": receipts,
              "product_binaries_executed": False, "transport": "Authenticated GitHub exact-commit/tree/blob read only"}
except Exception as error:
    status = {"phase": "exact_named_implementation_input_failure", "error": str(error),
              "receipts": receipts, "retried": False, "product_binaries_executed": False}
    (HERE / "implementation-source-recovery.private.json").write_text(json.dumps(status, indent=2) + "\n", encoding="utf-8")
    raise
(HERE / "implementation-source-recovery.private.json").write_text(json.dumps(status, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"phase": status["phase"], "recovered_files": len(receipts)}))
