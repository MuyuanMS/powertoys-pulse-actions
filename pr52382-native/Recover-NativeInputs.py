import hashlib
import json
import pathlib
import shutil
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
OWNER = HERE.parents[1]
PRIOR = OWNER / "pr52585" / "native-inputs-qualified-0144"
SOURCE = OWNER.parent / "access-restored-pr52382" / "exact-head"
QUAL = OWNER.parent / "pr-update-20261205-1842" / "pr52382" / "first-build-qualification.private.json"


def digest(path, algorithm="sha256"):
    h = hashlib.new(algorithm)
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def seal(path):
    return {"path": str(path), "sha256": digest(path), "bytes": path.stat().st_size}


def save(name, value):
    (HERE / name).write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def recover_file(old, destination, expected, algorithm="sha256"):
    if digest(old, algorithm) != expected:
        raise ValueError(f"Retained payload integrity mismatch: {old}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        if digest(destination, algorithm) != expected:
            raise ValueError(f"Existing private payload mismatch: {destination}")
    else:
        shutil.copyfile(old, destination)
    if digest(destination, algorithm) != expected:
        raise ValueError(f"Private payload copy mismatch: {destination}")


q = json.loads(QUAL.read_text(encoding="utf-8-sig"))
configs = []
for project in q["literal_project_graph"]:
    config = pathlib.Path(project).parent / "packages.config"
    if config.exists():
        configs.append({
            "relative_path": str(config.relative_to(SOURCE)),
            **seal(config),
            "packages": [dict(p.attrib) for p in ET.parse(config).getroot()],
        })
save("original-packages-config-union.private.json", configs)
needed = {(p["id"], p["version"]) for c in configs for p in c["packages"]}
audit = json.loads((PRIOR / "native-package-provider-audit.private.json").read_text(encoding="utf-8-sig"))
recovered = []
for name, version in sorted(needed):
    entries = [p for p in audit if p["id"] == name and p["version"] == version]
    if len(entries) != 1:
        raise ValueError(f"Uniquely pinned original provider receipt missing: {name} {version}")
    p = entries[0]
    old = pathlib.Path(p["archive_path"])
    archive = HERE / "payloads" / old.name
    recover_file(old, archive, p["sha512"], "sha512")
    if digest(archive) != p["sha256"]:
        raise ValueError(f"Secondary retained package hash mismatch: {name}")
    contents = []
    with zipfile.ZipFile(archive) as z:
        if ".signature.p7s" not in z.namelist():
            raise ValueError(f"Exact original package signature entry missing: {name}")
        for member in z.infolist():
            if member.is_dir():
                continue
            relative = pathlib.PurePosixPath(member.filename)
            if relative.is_absolute() or ".." in relative.parts or ":" in member.filename or "\\" in member.filename:
                raise ValueError(f"Unsafe archive member: {member.filename}")
            data = z.read(member)
            contents.append({"path": member.filename, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)})
            if member.filename.lower().endswith((".props", ".targets", ".tasks", ".xml", ".nuspec", ".ps1")):
                target = HERE / "package-sources" / f"{name}.{version}" / pathlib.Path(*relative.parts)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
    recovered.append({
        "id": name, "version": version, "original_provider_endpoint": p["endpoint"],
        "original_provider_http_status": p["http_status"],
        "retained_source": str(old), **seal(archive), "sha512": digest(archive, "sha512"),
        "signature_entry_present": True,
        "signature_validation": "Must run original signed NuGet6.6.1 verify -Signatures in owned guest before restore",
        "contents": contents,
    })
save("native-package-payloads.private.json", recovered)

baseline = json.loads((PRIOR / "vcpkg-baseline-closure.private.json").read_text(encoding="utf-8-sig"))
own = json.loads((SOURCE / "vcpkg.json").read_text(encoding="utf-8-sig"))
if own != baseline["root_manifest"] or own["builtin-baseline"] != "56bb2411609227288b70117ead2c47585ba07713":
    raise ValueError("Original native baseline graph is incompatible with retained port closure")
inputs = []
for item in baseline["raw_inputs"]:
    old = pathlib.Path(item["raw_path"])
    destination = HERE / "vcpkg-baseline-inputs" / pathlib.Path(*pathlib.PurePosixPath(item["path"]).parts)
    recover_file(old, destination, item["sha256"])
    inputs.append({**item, "repository_path": item["path"], **seal(destination), "retained_source": str(old)})
save("vcpkg-baseline-closure.private.json", {**baseline, "raw_inputs": inputs, "own_manifest": seal(SOURCE / "vcpkg.json")})

nuget = json.loads((PRIOR / "nuget-original6.6.1" / "original-url-binary.private.json").read_text(encoding="utf-8-sig"))
nuget_path = HERE / "payloads" / "nuget.exe"
recover_file(pathlib.Path(nuget["path"]), nuget_path, nuget["sha256"])
save("nuget-original6.6.1.private.json", {**nuget, **seal(nuget_path), "retained_source": nuget["path"]})
sdk = json.loads((PRIOR / "sdk11-archive-binary-identities.private.json").read_text(encoding="utf-8-sig"))
sdk_old = pathlib.Path(sdk["archive_path"])
sdk_new = HERE / "payloads" / sdk_old.name
recover_file(sdk_old, sdk_new, sdk["sha512"], "sha512")
save("sdk11-original-archive.private.json", {
    "original_url": sdk["original_url"], "sdk_version": sdk["sdk_version"],
    "official_sha512": sdk["sha512"], **seal(sdk_new),
    "retained_source": str(sdk_old), "official_metadata_path": sdk["official_metadata_path"],
    "entries": sdk["entries"],
})

print(json.dumps({"packages_recovered": len(recovered), "native_configs": len(configs),
                  "baseline_ports": baseline["ports"], "port_files_recovered": len(inputs),
                  "sdk_archive_hash_verified": True, "native_binaries_executed": False}))
