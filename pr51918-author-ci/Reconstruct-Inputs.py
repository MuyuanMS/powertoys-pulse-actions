import argparse
import hashlib
import io
import json
import os
import stat
import zipfile
from pathlib import Path


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def relative_path(value):
    if not isinstance(value, str) or not value or "\\" in value or ":" in value or "\0" in value:
        raise ValueError("Unsafe portable member")
    parts = value.split("/")
    if any(part in ("", ".", "..") or part.endswith((" ", ".")) for part in parts):
        raise ValueError("Unsafe portable member components")
    reserved = {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)), *(f"LPT{i}" for i in range(1, 10))}
    if any(part.split(".", 1)[0].upper() in reserved for part in parts):
        raise ValueError("Reserved Windows member name")
    return Path(*parts)


class SplitReader(io.RawIOBase):
    def __init__(self, paths):
        self.paths = paths
        self.sizes = [path.stat().st_size for path in paths]
        self.starts = []
        total = 0
        for size in self.sizes:
            self.starts.append(total)
            total += size
        self.length = total
        self.position = 0

    def readable(self):
        return True

    def seekable(self):
        return True

    def tell(self):
        return self.position

    def seek(self, offset, whence=0):
        position = offset if whence == 0 else self.position + offset if whence == 1 else self.length + offset
        if position < 0:
            raise ValueError("Negative archive seek")
        self.position = position
        return position

    def read(self, size=-1):
        size = max(0, self.length - self.position) if size < 0 else min(size, max(0, self.length - self.position))
        result = []
        while size:
            index = next(i for i in range(len(self.paths) - 1, -1, -1) if self.starts[i] <= self.position)
            offset = self.position - self.starts[index]
            amount = min(size, self.sizes[index] - offset)
            if not amount:
                raise ValueError("Invalid split archive offset")
            with self.paths[index].open("rb") as stream:
                stream.seek(offset)
                data = stream.read(amount)
            if len(data) != amount:
                raise ValueError("Truncated split archive")
            result.append(data)
            size -= amount
            self.position += amount
        return b"".join(result)


def verify(packet, manifest, destination=None):
    catalog_path = packet / relative_path(manifest["catalog"]["path"])
    if digest(catalog_path) != manifest["catalog"]["sha256"] or catalog_path.stat().st_size != manifest["catalog"]["bytes"]:
        raise ValueError("Frozen member catalog changed")
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    expected = {entry["path"]: entry for entry in catalog["files"]}
    if len(expected) != len(catalog["files"]) or len({name.casefold() for name in expected}) != len(expected):
        raise ValueError("Duplicate frozen Windows member namespace")
    chunks = []
    complete = hashlib.sha256()
    archive_bytes = 0
    for chunk in manifest["chunks"]:
        path = packet / relative_path(chunk["path"])
        if path.stat().st_size != chunk["bytes"] or not 0 < chunk["bytes"] <= 64 * 1024 * 1024:
            raise ValueError("Split chunk size mismatch")
        own = hashlib.sha256()
        with path.open("rb") as stream:
            while data := stream.read(1024 * 1024):
                own.update(data)
                complete.update(data)
        if own.hexdigest() != chunk["sha256"]:
            raise ValueError("Split chunk hash mismatch")
        archive_bytes += chunk["bytes"]
        chunks.append(path)
    if archive_bytes != manifest["archive"]["bytes"] or complete.hexdigest() != manifest["archive"]["sha256"]:
        raise ValueError("Reconstructed full archive hash mismatch")
    if destination is not None:
        if destination.exists() or not destination.is_absolute():
            raise ValueError("Use a fresh absolute owned-guest extraction directory")
        for ancestor in destination.parents:
            if ancestor.exists() and (ancestor.is_symlink() or ancestor.is_junction()):
                raise ValueError("Unqualified extraction ancestor")
        destination.mkdir(parents=True)
    seen = set()
    measured = {item["id"]: [] for item in catalog["input_sets"]}
    roots = [(item["id"], item["portable_root"].replace("\\", "/") + "/") for item in catalog["input_sets"]]
    with zipfile.ZipFile(SplitReader(chunks)) as archive:
        if len(archive.infolist()) != len(expected):
            raise ValueError("Unexpected ZIP member count")
        for member in archive.infolist():
            name = member.filename
            relative = relative_path(name)
            mode = member.external_attr >> 16
            if member.is_dir() or member.flag_bits & 1 or stat.S_ISLNK(mode) or stat.S_IFMT(mode) not in (0, stat.S_IFREG):
                raise ValueError("Non-regular or encrypted ZIP member")
            if member.compress_type != zipfile.ZIP_DEFLATED or name not in expected or name in seen:
                raise ValueError("Unexpected ZIP member namespace or compression")
            entry = expected[name]
            if member.file_size != entry["bytes"]:
                raise ValueError("ZIP expanded-size mismatch")
            target = destination / relative if destination is not None else None
            if target is not None:
                target.parent.mkdir(parents=True, exist_ok=True)
            output = target.open("xb") if target is not None else None
            own = hashlib.sha256()
            length = 0
            try:
                with archive.open(member) as stream:
                    while data := stream.read(1024 * 1024):
                        length += len(data)
                        if length > entry["bytes"]:
                            raise ValueError("ZIP expanded-size limit exceeded")
                        own.update(data)
                        if output is not None:
                            output.write(data)
            finally:
                if output is not None:
                    output.close()
            if length != entry["bytes"] or own.hexdigest() != entry["sha256"]:
                raise ValueError("Original ZIP member byte/hash mismatch")
            identity, prefix = next((identity, prefix) for identity, prefix in roots if name.startswith(prefix))
            measured[identity].append((name[len(prefix):].replace("/", "\\"), length, own.hexdigest()))
            seen.add(name)
    for item in catalog["input_sets"]:
        entries = sorted(measured[item["id"]])
        tree = hashlib.sha256()
        for relative, size, own in entries:
            tree.update((relative.replace("\\", "/") + "\0" + str(size) + "\0" + own + "\n").encode("utf-8"))
        if len(entries) != item["files"] or sum(entry[1] for entry in entries) != item["bytes"] or tree.hexdigest() != item["tree_sha256"]:
            raise ValueError("Original expanded root seal mismatch")
    return {"number": 51918, "files_verified": len(seen), "bytes_verified": sum(entry["bytes"] for entry in expected.values()),
            "input_roots_verified": len(roots), "chunks_verified": len(chunks), "archive_sha256": complete.hexdigest(),
            "extracted": destination is not None, "native_programs_executed": 0}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--packet", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--destination")
    args = parser.parse_args()
    packet = Path(args.packet)
    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    destination = Path(args.destination) if args.destination else None
    if destination is not None and (os.environ.get("GITHUB_ACTIONS") != "true" or
                                    os.environ.get("RUNNER_OS") != "Windows" or
                                    os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted"):
        raise ValueError("Extraction is only for the coordinator-owned disposable hosted Windows guest")
    print(json.dumps(verify(packet, manifest, destination)))
