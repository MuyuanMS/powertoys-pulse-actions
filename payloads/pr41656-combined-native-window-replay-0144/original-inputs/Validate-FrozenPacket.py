import hashlib
import json
import posixpath
import re
import subprocess
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parent
inputs = json.loads((root / "frozen-inputs.private.json").read_text())
ns = {"m": "http://schemas.microsoft.com/developer/msbuild/2003"}
with zipfile.ZipFile(root / inputs["source_archive"]) as archive:
    original = {entry.filename: archive.read(entry) for entry in archive.infolist() if not entry.is_dir()}
    dependency_files = set()
    for link in inputs["gitlinks"]:
        with zipfile.ZipFile(root / link["archive"]) as dependency:
            for entry in dependency.infolist():
                if not entry.is_dir():
                    dependency_files.add(link["path"].replace("\\", "/") + "/" + entry.filename.split("/", 1)[1])
    for entry in inputs["source_files"]:
        data = original[entry["path"].replace("\\", "/")]
        assert hashlib.sha256(data).hexdigest() == entry["sha256"] and len(data) == entry["bytes"]
    for project in inputs["graph"]:
        path = project["project"].replace("\\", "/")
        xml = ET.fromstring(original[path])
        refs = [
            posixpath.normpath(posixpath.join(posixpath.dirname(path), node.attrib["Include"].replace("\\", "/"))).replace("/", "\\")
            for node in xml.findall(".//m:ProjectReference", ns)
        ]
        assert refs == project["references"], path
        config = project["config"].replace("\\", "/")
        if project.get("config_present", True):
            assert hashlib.sha256(original[config]).hexdigest() == project["config_sha256"], config
        else:
            assert config not in original, config
        for node in xml.findall(".//m:Import", ns):
            imported = node.attrib["Project"].replace("\\", "/")
            if "packages/" in imported:
                resolved = posixpath.normpath(posixpath.join(posixpath.dirname(path), imported))
                assert resolved.startswith("packages/"), resolved
                package_folder, package_file = resolved[len("packages/"):].split("/", 1)
                package = next(p for p in inputs["packages"] if (p["id"] + "." + p["version"]).lower() == package_folder.lower())
                assert any(p["path"].replace("\\", "/").lower() == package_file.lower() for p in package["code_files"]), resolved
        for item_type in ("ClCompile", "ClInclude", "ResourceCompile"):
            for node in xml.findall(".//m:" + item_type, ns):
                if "Include" not in node.attrib:
                    continue
                item = node.attrib["Include"].replace("\\", "/")
                project_relative = not item.startswith("$(ProjectDir)")
                item = item.replace("$(ProjectDir)", posixpath.dirname(path) + "/")
                if "$(" in item:
                    raise RuntimeError("Unresolved original compile input: " + item)
                resolved = posixpath.normpath(posixpath.join(posixpath.dirname(path), item) if project_relative else item)
                assert resolved in original or resolved in dependency_files or "/Generated Files/" in resolved, resolved

    spec = original["src/modules/fancyzones/FancyZonesTests/UnitTests/AppZoneHistoryTests.Spec.cpp"].decode("utf-8-sig")
    stripped = re.sub(r'"(?:\\.|[^"\\])*"', lambda m: " " * len(m.group()), spec)
    selected = []
    for method in inputs["headless_tests"]:
        matches = list(re.finditer(r"TEST_METHOD\s*\(\s*" + re.escape(method) + r"\s*\)", stripped))
        assert len(matches) == 1, method
        start = stripped.index("{", matches[0].end())
        depth = 1
        end = start + 1
        while depth:
            depth += (stripped[end] == "{") - (stripped[end] == "}")
            end += 1
        body = spec[start:end]
        assert not re.search(r"WindowCreate|CreateWindow|ShowWindow|SetForegroundWindow|SendInput|SetWindowsHook|RegisterClass", body), method
        selected.append(method)
    assert len(selected) == 6
    assert "ShowWindow(hWnd, SW_SHOW)" in original["src/modules/fancyzones/FancyZonesTests/UnitTests/Util.cpp"].decode()
    assert "return reinterpret_cast<HWND>(++s_nextWindow)" in original["src/modules/fancyzones/FancyZonesTests/UnitTests/Util.h"].decode()

for entry in inputs["archives"]:
    data = (root / entry["path"]).read_bytes()
    assert hashlib.sha256(data).hexdigest() == entry["sha256"] and len(data) == entry["bytes"]
assert hashlib.sha256((root / inputs["literal_file"]).read_bytes()).hexdigest() == inputs["literal_sha256"]
audit = json.loads((root / "source-include-audit.private.json").read_text())
assert audit["head_sha"] == inputs["head_sha"] and len(audit["projects"]) == 8
assert not audit["unresolved"] and not audit["macro_include_directives"]
workspaces_path = "src/modules/Workspaces/WindowProperties/WorkspacesWindowPropertyUtils.h"
assert any(edge.get("resolved") == workspaces_path for edge in audit["include_edges"])
assert len(inputs["source_files"]) == 6523 and inputs["old_620_inputs_identical"]
listing = subprocess.run(["git", "-C", r"C:\PowerToys", "ls-tree", "-r", "-z", inputs["head_sha"]],
                         capture_output=True, check=True).stdout
actual_gitlinks = {}
for row in listing.split(b"\0"):
    if row:
        metadata, path = row.split(b"\t", 1)
        mode, kind, sha = metadata.split()
        if kind == b"commit":
            actual_gitlinks[path.decode().replace("/", "\\")] = sha.decode()
assert actual_gitlinks == {link["path"]: link["commit"] for link in inputs["gitlinks"]}
transport_hash = hashlib.sha256()
transport_bytes = 0
for entry in inputs["source_archive_parts"]:
    data = (root / entry["path"]).read_bytes()
    assert hashlib.sha256(data).hexdigest() == entry["sha256"] and len(data) == entry["bytes"]
    assert len(data) < 100 * 1024 * 1024
    transport_hash.update(data)
    transport_bytes += len(data)
archive_record = next(entry for entry in inputs["archives"] if entry["path"] == inputs["source_archive"])
assert transport_hash.hexdigest() == archive_record["sha256"] and transport_bytes == archive_record["bytes"]
literal_includes = re.findall(rb"^\s*#\s*include.*$", (root / inputs["literal_file"]).read_bytes(), re.M)
original_includes = re.findall(rb"^\s*#\s*include.*$", original[inputs["literal_path"].replace("\\", "/")], re.M)
assert literal_includes == original_includes
print(json.dumps({"source_files": len(inputs["source_files"]), "projects": len(inputs["graph"]),
                  "transitive_configs": 5, "native_package_imports": "exact-original-root-packages",
                  "headless_methods": selected, "compiler_or_restore_or_runtime_executed": False}))
