import hashlib
import json
import posixpath
import re
import xml.etree.ElementTree as ET
import zipfile
from collections import deque
from pathlib import Path

root = Path(__file__).resolve().parent
inputs = json.loads((root / "frozen-inputs.private.json").read_text())
actual_results = root.parent / "native-47774848119-artifacts" / "pr41656-f0d6c56-original-literal-native" / "results"
ns = {"m": "http://schemas.microsoft.com/developer/msbuild/2003"}
source_zip = zipfile.ZipFile(root / inputs["source_archive"])
sources = {name.lower(): name for name in source_zip.namelist() if not name.endswith("/")}
dependency_data = {}
for link in inputs["gitlinks"]:
    with zipfile.ZipFile(root / link["archive"]) as archive:
        for entry in archive.infolist():
            if not entry.is_dir():
                path = link["path"].replace("\\", "/") + "/" + entry.filename.split("/", 1)[1]
                dependency_data[path.lower()] = (path, archive.read(entry))
package_data = {}
for package in inputs["packages"]:
    with zipfile.ZipFile(root / package["archive"]) as archive:
        for entry in archive.infolist():
            if not entry.is_dir():
                path = "packages/" + package["id"] + "." + package["version"] + "/" + entry.filename
                package_data[path.lower()] = (path, archive.read(entry))


def read(path):
    key = path.lower()
    if key in sources:
        return source_zip.read(sources[key])
    if key in dependency_data:
        return dependency_data[key][1]
    return package_data[key][1]


def exists(path):
    key = path.lower()
    return key in sources or key in dependency_data or key in package_data


sdk_root = Path(r"C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0")
windows = sdk_root / "um" / "Windows.h"
if hashlib.sha256(windows.read_bytes()).hexdigest() != "b337d661d03a4abefb7b86a2742ce1ad5d19b57cd8b858bd13e7bbcc1dbeeaaa":
    raise RuntimeError("Read-only SDK-name catalog does not match the actual original SDK Windows.h anchor")
sdk_names = {str(path.relative_to(sdk_root / area)).replace("\\", "/").lower()
             for area in ("um", "shared", "ucrt", "winrt", "cppwinrt")
             if (sdk_root / area).is_dir()
             for path in (sdk_root / area).rglob("*") if path.is_file()}
standard = set("""algorithm any array atomic barrier bit bitset cassert cctype cerrno cfenv cfloat charconv chrono
cinttypes climits clocale cmath codecvt compare complex concepts condition_variable coroutine csetjmp csignal
cstdarg cstddef cstdint cstdio cstdlib cstring ctgmath ctime cuchar cwchar cwctype deque exception execution
expected filesystem format forward_list fstream functional future initializer_list iomanip ios iosfwd iostream
istream iterator latch limits list locale map memory memory_resource mutex new numbers numeric optional ostream
print queue random ranges ratio regex scoped_allocator semaphore set shared_mutex source_location span spanstream
sstream stack stdexcept stop_token streambuf string string_view strstream syncstream system_error thread tuple
type_traits typeindex typeinfo unordered_map unordered_set utility valarray variant vector version""".split())
vc_headers = {"intrin.h", "atlbase.h", "atlcomcli.h", "atlstr.h", "comdef.h", "comip.h", "comutil.h", "crtdbg.h",
              "ppl.h", "ppltasks.h", "concurrent_vector.h", "concurrent_unordered_map.h", "eh.h",
              "cppunittest.h", "cppunittestassert.h", "cppunittestlogger.h"}
edges = []
missing = []
macro_includes = []
noncompiled_platform_requirements = []
project_receipts = []
external_fmt_definitions = []
for project in inputs["graph"]:
    project_path = project["project"].replace("\\", "/")
    directory = posixpath.dirname(project_path)
    xml = ET.fromstring(read(project_path))
    actual_path = actual_results / ("exact-" + posixpath.basename(project_path).split(".")[0] + "-expanded.xml")
    actual_bytes = actual_path.read_bytes()
    expanded = ET.fromstring(actual_bytes)
    actual_include_expressions = list(dict.fromkeys(node.text or "" for node in expanded.findall(".//m:AdditionalIncludeDirectories", ns)))
    if any("SPDLOG_FMT_EXTERNAL" in (node.text or "") for node in expanded.findall(".//m:PreprocessorDefinitions", ns)):
        raise RuntimeError("Original project selects an external fmt provider")
    roots = []
    for node in xml.findall(".//m:ItemDefinitionGroup/m:ClCompile/m:AdditionalIncludeDirectories", ns):
        for entry in (node.text or "").split(";"):
            if not entry or "%" in entry or "$(VCInstallDir)" in entry:
                continue
            entry = entry.replace("\\", "/")
            entry = entry.replace("$(ProjectDir)", directory + "/")
            if "$(" not in entry:
                roots.append(posixpath.normpath(posixpath.join(directory, entry)))
    roots += ["deps/spdlog/include", "deps", "packages"]
    roots += ["packages/" + package["id"] + "." + package["version"] + "/include"
              for package in inputs["packages"] if package["id"].startswith("microsoft.windows.")]
    roots += [directory + "/Generated Files"]
    roots = list(dict.fromkeys(roots))
    queue = deque()
    compile_files = []
    for node in xml.findall(".//m:ClCompile", ns):
        if "Include" not in node.attrib:
            continue
        name = node.attrib["Include"].replace("\\", "/")
        path = posixpath.normpath(name.replace("$(ProjectDir)", directory + "/")
                                 if name.startswith("$(ProjectDir)") else posixpath.join(directory, name))
        if exists(path):
            compile_files.append(path)
            queue.append((path, (posixpath.dirname(path),), True))
        pch = node.find("m:PrecompiledHeaderFile", ns)
        pch_name = pch.text if pch is not None else "pch.h"
        pch_path = posixpath.normpath(posixpath.join(posixpath.dirname(path), pch_name))
        if exists(pch_path):
            queue.append((pch_path, (posixpath.dirname(pch_path),), True))
    for node in xml.findall(".//m:ForcedIncludeFiles", ns):
        for name in (node.text or "").split(";"):
            if name and "$(" not in name and "%" not in name:
                path = posixpath.normpath(posixpath.join(directory, name.replace("\\", "/")))
                if exists(path):
                    queue.append((path, (posixpath.dirname(path),), True))
    header_resource_roots = []
    for item_type in ("ClInclude", "ResourceCompile"):
        for node in xml.findall(".//m:" + item_type, ns):
            if "Include" not in node.attrib:
                continue
            name = node.attrib["Include"].replace("\\", "/")
            path = posixpath.normpath(name.replace("$(ProjectDir)", directory + "/")
                                     if name.startswith("$(ProjectDir)") else posixpath.join(directory, name))
            if exists(path):
                header_resource_roots.append(path)
                queue.append((path, (posixpath.dirname(path),), item_type == "ResourceCompile"))
    visited = set()
    while queue:
        path, stack, native_required = queue.popleft()
        if (path.lower(), native_required) in visited:
            continue
        visited.add((path.lower(), native_required))
        text = read(path).decode("utf-8-sig", errors="replace")
        text = re.sub(r"/\*.*?\*/", lambda match: re.sub(r"[^\n]", " ", match.group()), text, flags=re.S)
        if re.search(r"^\s*#\s*define\s+SPDLOG_FMT_EXTERNAL\b", text, re.M):
            external_fmt_definitions.append(path)
        guards = []
        continuation = False
        for line_number, line in enumerate(text.splitlines(), 1):
            if continuation:
                guards[-1] += " " + line.strip().rstrip("\\")
                continuation = line.rstrip().endswith("\\")
                continue
            condition = re.match(r"\s*#\s*(if|ifdef|ifndef|elif|else|endif)\b(.*)", line)
            if condition:
                operation = condition[1]
                if operation in ("if", "ifdef", "ifndef"):
                    guards.append(line.strip().rstrip("\\"))
                elif operation in ("elif", "else") and guards:
                    guards[-1] = guards[-1].split(" -> ")[0] + " -> " + line.strip().rstrip("\\")
                elif operation == "endif" and guards:
                    guards.pop()
                continuation = operation != "endif" and line.rstrip().endswith("\\")
                continue
            match = re.match(r"\s*#\s*include\s*([<\"])([^>\"]+)[>\"]", line)
            if not match:
                if re.match(r"\s*#\s*include\b", line):
                    macro_includes.append({"project": project_path, "file": path, "line": line_number, "directive": line.strip()})
                continue
            quote, name = match.groups()
            name = name.replace("\\", "/")
            search = list(stack) + roots if quote == '"' else roots
            candidates = [posixpath.normpath(posixpath.join(base, name)) for base in search]
            resolved = next((candidate for candidate in candidates if exists(candidate)), None)
            item = {"project": project_path, "file": path, "line": line_number, "include": name,
                    "conditional_context": list(guards), "native_compile_reachable": native_required}
            if resolved:
                item.update(kind="frozen_original_or_signed_package", resolved=resolved)
                inactive = any(guard == "#ifndef _WIN32" or guard.startswith("#ifdef _WIN32 -> #else") for guard in guards)
                queue.append((resolved, tuple(dict.fromkeys([posixpath.dirname(resolved)] + list(stack))), native_required and not inactive))
            elif name.lower().startswith("winrt/") or name.lower().startswith("winrt.") or "Generated Files/" in name:
                item["kind"] = "original_signed_CppWinRT_or_audited_generated_input"
            elif name.lower() in sdk_names:
                item["kind"] = "actual_original_SDK26100_provider"
            elif name.lower() in standard or name.lower() in vc_headers:
                item["kind"] = "actual_original_VS17_VC14.44_provider"
            elif name.lower() in ("version_gen.h", "resource.h") or name.lower().startswith("xaml"):
                item["kind"] = "original_version_resource_generator"
            elif name == "endian.h" and any(guard == "#ifndef _WIN32" for guard in guards):
                item.update(kind="inactive_original_non_Windows_branch", reason="Original WIL excludes this entire endian.h region with #ifndef _WIN32.")
            elif path.startswith("deps/spdlog/") and name in ("unistd.h", "sys/syscall.h", "pthread.h", "pthread_np.h", "lwp.h", "thread.h") and any(guard.startswith("#ifdef _WIN32 -> #else") for guard in guards):
                item.update(kind="inactive_original_non_Windows_branch", reason="Original spdlog selects the _WIN32 branch, not this Unix-only branch.")
            elif path.startswith("deps/spdlog/") and name.startswith("fmt/") and any("!defined(SPDLOG_FMT_EXTERNAL) -> #else" in guard for guard in guards):
                item.update(kind="inactive_original_external_fmt_branch", reason="Original project and reachable headers do not define SPDLOG_FMT_EXTERNAL; pinned bundled fmt headers resolve and remain frozen.")
            elif name == "experimental/string_view" and any('FMT_HAS_INCLUDE("experimental/string_view")' in guard for guard in guards):
                item.update(kind="optional_vendor_header_guarded_by_has_include", reason="Original include is conditional on actual header availability; MSVC1944 language-standard branch uses frozen-provider string_view.")
            elif name == "android/log.h" and "#ifdef __ANDROID__" in guards:
                item.update(kind="inactive_original_non_Windows_branch", reason="Original Android sink includes this header only under __ANDROID__.")
            elif name == "xlocale.h" and any("__APPLE__" in guard and "__FreeBSD__" in guard for guard in guards):
                item.update(kind="inactive_original_non_Windows_branch", reason="Original fmt includes this header only on Apple/FreeBSD.")
            elif not native_required and path in ("deps/spdlog/include/spdlog/details/tcp_client.h",
                                                  "deps/spdlog/include/spdlog/sinks/syslog_sink.h",
                                                  "deps/spdlog/include/spdlog/sinks/systemd_sink.h"):
                item.update(kind="noncompiled_listed_platform_header_requirement", reason="Original project lists this portable library header, but no original native compile/PCH/resource root reaches it on this lane. No POSIX provider substitution or project/source edits.")
                noncompiled_platform_requirements.append(item)
            else:
                item["kind"] = "unresolved"
                missing.append(item)
            edges.append(item)
    project_receipts.append({"project": project_path, "compile_roots": compile_files,
                             "listed_header_resource_roots": header_resource_roots, "original_include_roots": roots,
                             "actual_expanded_include_expressions": actual_include_expressions,
                             "actual_expanded_path": str(actual_path), "actual_expanded_sha256": hashlib.sha256(actual_bytes).hexdigest(),
                             "actual_expanded_bytes": len(actual_bytes), "reachable_files": len(visited)})
source_zip.close()
if external_fmt_definitions:
    raise RuntimeError("A reachable original source selects an external fmt provider")
receipt = {"number": 41656, "head_sha": inputs["head_sha"], "projects": project_receipts, "include_edges": edges,
           "unresolved": missing, "macro_include_directives": macro_includes,
           "noncompiled_platform_requirements": noncompiled_platform_requirements,
           "audit_scope": "Conservative recursive literal includes of all original compile, listed header/resource and PCH/forced roots in eight projects; original search roots plus verified package/dependency roots; actual expanded project include expressions retained. Vendor SDK/STL and generated WinRT inputs are classified separately, not falsely claimed raw-frozen.",
           "sdk_catalog_anchor": {"path": str(windows), "sha256": hashlib.sha256(windows.read_bytes()).hexdigest()},
           "external_fmt_macro_definitions": external_fmt_definitions,
           "native_host_evaluation_compile_or_tests": False,
           "native_pass_claimed": False,
           "limitations": "Static source-closure audit, not a compiler preprocessor or native proof. SDK-name catalog is anchored to original SDK Windows.h; other vendor headers are provider requirements, not byte-equivalence claims. Guest retains original generation, provider existence, signature/trust, source identity and compilation checks."}
(root / "source-include-audit.private.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
print(json.dumps({"projects": len(project_receipts), "include_edges": len(edges), "unresolved": len(missing),
                  "macro_includes": len(macro_includes), "missing": missing[:40]}))
if missing or macro_includes:
    raise RuntimeError("Original source include closure is not qualified")
