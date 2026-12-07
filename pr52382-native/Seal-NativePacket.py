import hashlib
import json
import pathlib
import shutil
from datetime import datetime, timezone

HERE = pathlib.Path(__file__).resolve().parent
BASE = HERE.parents[2]
PRIOR = BASE / "pr-update-20261206-0709" / "pr52382"
CURRENT = HERE.parent


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(part)
    return h.hexdigest()


def seal(path):
    return {"path": str(path), "sha256": digest(path), "bytes": path.stat().st_size}


def save(name, data):
    (HERE / name).write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


prior_manifest = json.loads((PRIOR / "manifest.private.json").read_text(encoding="utf-8-sig"))
for entry in prior_manifest["files"] + prior_manifest["retained_external_files"]:
    actual = seal(pathlib.Path(entry["path"]))
    if actual["sha256"] != entry["sha256"] or actual["bytes"] != entry["bytes"]:
        raise ValueError(f"Retained immutable seal mismatch: {entry['path']}")
prior_outcome = json.loads((PRIOR / "outcome.private.json").read_text(encoding="utf-8-sig"))
assignment = json.loads((CURRENT / "assignment.private.json").read_text(encoding="utf-8-sig"))
gate = json.loads((HERE / "gate-final.private.json").read_text(encoding="utf-8-sig"))
if gate["action"] != "continue_review" or gate["live_head_sha"] != prior_outcome["head_sha"]:
    raise ValueError("Final live gate changed; do not seal obsolete executable")
native_sources = []
prefix = "C:\\Program Files\\Microsoft Visual Studio\\18\\Enterprise\\VC\\vcpkg\\"
for entry in prior_manifest["retained_external_files"]:
    if entry["path"].startswith(prefix) and pathlib.Path(entry["path"]).suffix in {".props", ".targets", ".task"}:
        relative = entry["path"][len(prefix):]
        target = HERE / "installed-native-sources" / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(entry["path"], target)
        if digest(target) != entry["sha256"]:
            raise ValueError(f"Audited native source copy differs: {entry['path']}")
        native_sources.append({**entry, "vcpkg_relative_path": relative, "private_source_path": str(target)})
if len(native_sources) != 8:
    raise ValueError("Approved eight native child/property/import source identities not fully recovered")
save("installed-native-source-whitelist.private.json", {
    "purpose": "Exact source-only identity whitelist from approved original native child audit; original guest installed sources must match before evaluation. No old vcpkg binary reused, no installed source redirected.",
    "files": native_sources,
    "on_drift": "Retain exact actual file hash and stop before restore/evaluation/compiler for newly named source audit.",
})
excluded = {"manifest.private.json", "outcome.private.json", "execution-inputs.private.json"}
inputs = []
for path in sorted(HERE.rglob("*")):
    if path.is_file() and path.name not in excluded:
        inputs.append({**seal(path), "relative_path": str(path.relative_to(HERE))})
save("execution-inputs.private.json", {
    "number": 52382, "head_sha": prior_outcome["head_sha"],
    "files": inputs,
    "sdk_archive_transport": "Archive >100MB may be omitted from Git transport; workflow recovers the exact frozen original URL and SHA512 before checking this SHA256 list.",
    "self_hash_excluded": True,
})
now = datetime.now(timezone.utc).isoformat()
save("outcome.private.json", {
    "number": 52382, "identity": "MuyuanMS", "upstream_repo": "microsoft/PowerToys",
    "fork_repo": "MuyuanMS/PowerToys", "fork_pr": 1300,
    "head_sha": prior_outcome["head_sha"], "tree_sha": prior_outcome["tree_sha"],
    "source_updated_at": prior_outcome["source_updated_at"],
    "suite_revision": assignment["suite_revision"],
    "phase": "needs_validation", "outcome": "native_inputs_source_qualified_guest_job_ready",
    "operation": "recover_exact_native_inputs_and_prepare_original_headless_guest_job",
    "live_gate": gate, "requests_used": 3, "count_known": False, "round": 3,
    "history": prior_outcome["history"], "new_cloud_requests": 0, "request_pending": False,
    "request_count_note": "Known minimum3 consumed; actual all-session/all-actor total remains UNKNOWN. No fourth request, feature push or native worker CI mutation.",
    "publish_candidate": False, "approval_recommended": False,
    "required_validation_complete": False, "review_complete": False,
    "guest_job_ready": True, "guest_job_executed": False,
    "host_evaluation_restore_compile_runtime": 0, "clipboard_ui_hook_activation": 0,
    "raw_original_files": 9867, "literal_original_projects": 22, "original_native_projects": 6,
    "native_payloads_recovered_hash_verified": 2, "real_original_native_configs": 5,
    "baseline_port_files_recovered_hash_verified": 24, "implementation_source_files_recovered_blob_verified": 15,
    "sdk11_original_archive_hash_verified": True, "native_signature_validation": "Own guest pre-restore gate; not executed on shared host",
    "qualified_packet_path": str(HERE / "source-guest-qualification.private.json"),
    "executable_path": str(HERE / "Invoke-PR52382Guest.ps1"),
    "workflow_path": str(HERE / "validation-original-headless.workflow.yml"),
    "execution_inputs_path": str(HERE / "execution-inputs.private.json"),
    "manifest_path": str(HERE / "manifest.private.json"),
    "next_operation": "Parent transports sealed pr52382-native packet, reserves native slot after53585/41656, and dispatches exact original headless guest workflow. Verify frozen hashes/image/tools, retain actual child/import/restore/codegen/build evidence. No runtime tests in this job.",
    "old_seals_immutable": True, "shared_host_mutation": False,
    "worker_ci_push_or_dispatch": False, "parent_registry_dashboard_upstream_writes": False,
    "gh_token_removed_finally": True, "no_auth_to_product_children": True,
    "no_security_tls_cert_proxy_bypass": True, "nested_agents": 0,
    "completed_at": now, "released": True,
})
files = [seal(path) for path in sorted(HERE.rglob("*")) if path.is_file() and path.name != "manifest.private.json"]
external = [
    PRIOR / "manifest.private.json", PRIOR / "outcome.private.json",
    CURRENT / "assignment.private.json",
    HERE.parents[1] / "pr52585" / "native-inputs-qualified-0144" / "native-package-provider-audit.private.json",
    HERE.parents[1] / "pr52585" / "native-inputs-qualified-0144" / "sdk11-archive-binary-identities.private.json",
    HERE.parents[1] / "pr52585" / "native-inputs-qualified-0144" / "provider-metadata" / "sdk11-releases.response",
    HERE.parents[1] / "pr52585" / "native-47769929895-artifacts" / "pr52585-current-original-native-results" / "original-x64" / "native-failure.private.json",
]
save("manifest.private.json", {
    "schema_version": 1, "number": 52382, "head_sha": prior_outcome["head_sha"],
    "purpose": "Sealed exact original runnable headless guest prerequisite packet, NOT executed product validation or public candidate",
    "files": files, "retained_external_files": [seal(path) for path in external],
    "self_hash_excluded": True, "runtime_validation_complete": False,
})
print(json.dumps({"outcome_path": str(HERE / "outcome.private.json"), "manifest": seal(HERE / "manifest.private.json"),
                  "local_sealed_files": len(files), "retained_external_files": len(external),
                  "runnable_source_qualified_guest_job": True, "executed": False}))
