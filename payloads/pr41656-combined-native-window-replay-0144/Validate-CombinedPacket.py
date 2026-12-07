import ast
import difflib
import hashlib
import json
from pathlib import Path

import yaml

root = Path(__file__).resolve().parent
proof = json.loads((root / "unchanged-input-equivalence.private.json").read_text())
original = root / "original-inputs"
for entry in proof["files"]:
    data = (root / entry["path"]).read_bytes()
    assert hashlib.sha256(data).hexdigest() == entry["sha256"] and len(data) == entry["bytes"], entry["path"]
assert hashlib.sha256((original / "manifest.private.json").read_bytes()).hexdigest() == proof["original_manifest_sha256"]
inputs = json.loads((original / "frozen-inputs.private.json").read_text())
digest = hashlib.sha256()
size = 0
for entry in inputs["source_archive_parts"]:
    path = original / entry["path"]
    assert path.stat().st_size == entry["bytes"] and path.stat().st_size < 100 * 1024 * 1024
    part_hash = hashlib.sha256()
    with path.open("rb") as stream:
        while data := stream.read(1024 * 1024):
            part_hash.update(data)
            digest.update(data)
            size += len(data)
    assert part_hash.hexdigest() == entry["sha256"]
archive = next(entry for entry in inputs["archives"] if entry["path"] == inputs["source_archive"])
assert digest.hexdigest() == archive["sha256"] and size == archive["bytes"]
assert len(inputs["source_files"]) == 6523 and len(inputs["headless_tests"]) == 6
for package in inputs["packages"]:
    assert hashlib.sha256((original / package["archive"]).read_bytes()).hexdigest() == package["sha256"]
for entry in inputs["archives"]:
    if entry["path"] != inputs["source_archive"]:
        path = original / entry["path"]
        assert hashlib.sha256(path.read_bytes()).hexdigest() == entry["sha256"] and path.stat().st_size == entry["bytes"]
recipe = (original / "Invoke-OriginalNativeValidation.ps1").read_text()
assert recipe.index("$sourceStream = [IO.File]::Create") < recipe.index("Expand-FrozenArchive $sourceArchivePath $tree")
assert recipe.count("Expand-FrozenArchive $sourceArchivePath $tree") == 1
old_runtime = (root.parent / "actual-native-runtime-0144" / "Invoke-OriginalWindowRuntime.ps1").read_text()
new_runtime = (root / "Invoke-OriginalWindowRuntime.ps1").read_text()
new_adapter = new_runtime.split("Add-Type -TypeDefinition @'")[1].split("'@")[0]
new_adapter = new_adapter.replace('[DllImport("user32.dll",SetLastError=true)] static extern bool EnumWindows',
                                  '[DllImport("user32.dll")] static extern bool EnumWindows')
new_adapter = new_adapter.replace('if(!EnumWindows(fn,IntPtr.Zero))throw new Win32Exception(Marshal.GetLastWin32Error(),"Actual owned desktop EnumWindows observation failed");',
                                  'EnumWindows(fn,IntPtr.Zero);')
assert old_runtime.split("Add-Type -TypeDefinition @'")[1].split("'@")[0] == new_adapter
assert old_runtime.split("$methods = @(")[1].split("foreach ($tree")[0] == new_runtime.split("$methods = @(")[1].split("foreach ($tree")[0]
baseline_text = (root / "baseline-workflow.yml").read_text()
combined_text = (root / "combined-native.workflow.yml").read_text()
baseline = yaml.safe_load(baseline_text)
combined = yaml.safe_load(combined_text)
base_on = baseline.get("on", baseline.get(True))
new_on = combined.get("on", combined.get(True))
assert list(base_on) == list(new_on) == ["workflow_dispatch"]
assert set(base_on["workflow_dispatch"]["inputs"]) == set(new_on["workflow_dispatch"]["inputs"])
for name, entry in base_on["workflow_dispatch"]["inputs"].items():
    wanted = dict(entry)
    if name == "packet_path":
        wanted["default"] = r"payloads\pr41656-combined-native-window-replay-0144"
    assert new_on["workflow_dispatch"]["inputs"][name] == wanted
assert baseline["permissions"] == combined["permissions"]
assert baseline["concurrency"] == combined["concurrency"]
base_job = baseline["jobs"]["original-native"]
new_job = combined["jobs"]["original-native"]
assert base_job["runs-on"] == new_job["runs-on"] == "windows-2022"
assert base_job["timeout-minutes"] == new_job["timeout-minutes"] == 60
assert base_job["steps"][0] == new_job["steps"][0]
assert base_job["steps"][1]["env"] == new_job["steps"][1]["env"]
assert len(combined["jobs"]) == 1
steps = new_job["steps"]
assert steps[2]["id"] == "capture_built" and "Get-FileHash" in steps[2]["run"]
assert "Capture-BuiltNativeInputs.ps1" in steps[2]["run"] and "GITHUB_OUTPUT" in steps[2]["run"]
assert "Invoke-OriginalWindowRuntime.ps1" in steps[3]["run"]
assert steps[4]["if"] == steps[5]["if"] == "always()"
assert steps[5]["uses"] == base_job["steps"][-1]["uses"]
for path in root.glob("*.py"):
    ast.parse(path.read_text(), filename=path.name)
patch = "".join(difflib.unified_diff(baseline_text.splitlines(True), combined_text.splitlines(True),
                                   fromfile="a/.github/workflows/refresh-dashboard-data.yml",
                                   tofile="b/.github/workflows/refresh-dashboard-data.yml"))
(root / "workflow.patch").write_text(patch, encoding="utf-8")
result = {
    "original_inputs_byte_identical": 38, "original_manifest_sha256": proof["original_manifest_sha256"],
    "source_files": 6523, "split_transport_sha_and_size": "passed", "four_signed_package_bytes": "unchanged",
    "coordinator_archive_fix_preserved": True, "desktop_probe_unchanged_observer_additive_API_failure_guard": True,
    "original_six_window_method_selection_unchanged": True,
    "existing_workflow_inputs_lease_checkout_image_environment_transport_guard": "preserved",
    "single_guest_native_capture_runtime_and_always_binary_retention": "passed static structure",
    "python_ast_and_workflow_yaml": "passed", "host_native_compiler_restore_GUI_or_runtime_execution": False,
    "guest_CSharp_adapter": "Original probe/observer with additive EnumWindows API-failure check; reviewed, not compiled/executed on shared host"
}
(root / "local-validation.private.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
print(json.dumps(result))
