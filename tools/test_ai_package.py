import hashlib
import json
import re
import subprocess
import sys
import zipfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "dist" / "AIL_AI_PACKAGE.zip"
MANIFEST_NAME = "MANIFEST.sha256.txt"
INDEX_NAME = "INDEX.json"


def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")


def validate_index(index: dict, content_files: set[str], archive_order: list[str]) -> None:
    if index.get("schema") != "ail.ai-package-index.v1":
        fail("unsupported package index schema")
    entries = index.get("entries")
    if not isinstance(entries, list):
        fail("index entries must be an array")

    paths: list[str] = []
    ids: list[str] = []
    graph: dict[str, list[str]] = {}
    for entry in entries:
        if not isinstance(entry, dict):
            fail("index entry must be an object")
        path = entry.get("path")
        entry_id = entry.get("id")
        role = entry.get("role")
        priority = entry.get("load_priority")
        dependencies = entry.get("dependencies")

        if not isinstance(path, str) or not path:
            fail("index entry has no path")
        parsed_path = PurePosixPath(path)
        if parsed_path.is_absolute() or "\\" in path or any(part in ("", ".", "..") for part in parsed_path.parts):
            fail(f"unsafe archive path: {path}")
        if path not in content_files:
            fail(f"index references missing file: {path}")
        if not isinstance(entry_id, str) or not entry_id or not re.fullmatch(r"[a-z0-9_]+", entry_id):
            fail(f"invalid stable entry ID: {entry_id!r}")
        if not isinstance(role, str) or not role.strip():
            fail(f"missing file role: {path}")
        if type(priority) is not int or priority < 0:
            fail(f"invalid load priority: {path}")
        if not isinstance(dependencies, list) or any(not isinstance(dep, str) for dep in dependencies):
            fail(f"dependencies must be string array: {path}")
        if len(dependencies) != len(set(dependencies)):
            fail(f"duplicate dependency: {path}")
        if path in dependencies:
            fail(f"self dependency: {path}")
        for dependency in dependencies:
            if dependency not in content_files and dependency != INDEX_NAME:
                fail(f"unresolved dependency in index: {path} -> {dependency}")

        paths.append(path)
        ids.append(entry_id)
        graph[path] = [dep for dep in dependencies if dep != INDEX_NAME]

    if len(paths) != len(set(paths)) or len(ids) != len(set(ids)):
        fail("duplicate index path or ID")
    if set(paths) != content_files:
        fail("index does not cover every content file")
    if paths != archive_order:
        fail("index order differs from deterministic archive content order")

    # The retrieval graph must be acyclic so an agent can load dependencies
    # without recursion loops or ambiguous partial-context expansion.
    state: dict[str, int] = {}

    def visit(path: str) -> None:
        status = state.get(path, 0)
        if status == 1:
            fail(f"dependency cycle contains {path}")
        if status == 2:
            return
        state[path] = 1
        for dependency in graph[path]:
            visit(dependency)
        state[path] = 2

    for path in graph:
        visit(path)


def verify() -> None:
    subprocess.run([sys.executable, str(ROOT / "tools" / "build_ai_package.py")], check=True)
    first = hashlib.sha256(PACKAGE.read_bytes()).hexdigest()
    subprocess.run([sys.executable, str(ROOT / "tools" / "build_ai_package.py")], check=True)
    second = hashlib.sha256(PACKAGE.read_bytes()).hexdigest()
    if first != second:
        fail("package build is not deterministic")

    with zipfile.ZipFile(PACKAGE) as archive:
        infos = archive.infolist()
        names = [info.filename for info in infos]
        if len(names) != len(set(names)):
            fail("duplicate archive paths")
        if INDEX_NAME not in names or MANIFEST_NAME not in names:
            fail("required index or manifest is missing")
        for info in infos:
            path = PurePosixPath(info.filename)
            if path.is_absolute() or "\\" in info.filename or any(part in ("", ".", "..") for part in path.parts):
                fail(f"unsafe ZIP entry path: {info.filename}")
            if info.date_time != (1980, 1, 1, 0, 0, 0):
                fail(f"non-deterministic timestamp: {info.filename}")
            if info.compress_type != zipfile.ZIP_DEFLATED:
                fail(f"unexpected compression method: {info.filename}")

        manifest = archive.read(MANIFEST_NAME).decode("utf-8").splitlines()
        if len(manifest) < 3 or manifest[0] != "AIL_PACKAGE_MANIFEST_V1":
            fail("invalid manifest header")
        if manifest[1] != f"FILES={len(names)}":
            fail("manifest file count mismatch")
        if manifest[2] != "HASH=SHA256":
            fail("unsupported manifest hash")

        entries: dict[str, str] = {}
        for line in manifest[3:]:
            parts = line.split("  ", 1)
            if len(parts) != 2:
                fail("malformed manifest entry")
            digest, name = parts
            if not re.fullmatch(r"[0-9a-f]{64}", digest):
                fail(f"invalid SHA-256 digest for {name}")
            if name in entries:
                fail(f"duplicate manifest path: {name}")
            entries[name] = digest

        expected = set(names) - {MANIFEST_NAME}
        if set(entries) != expected:
            fail("manifest paths do not match archive")
        for name, digest in entries.items():
            actual = hashlib.sha256(archive.read(name)).hexdigest()
            if actual != digest:
                fail(f"checksum mismatch: {name}")

        index = json.loads(archive.read(INDEX_NAME))
        content_order = [name for name in names if name not in {INDEX_NAME, MANIFEST_NAME}]
        validate_index(index, set(content_order), content_order)

    # Exercise the generated symbol index against the actual packaged source hashes.
    sys.path.insert(0, str(ROOT / "tools"))
    from ail_context import retrieve_context
    context = retrieve_context(str(PACKAGE), "main", max_tokens=2000)
    if not context["items"]:
        fail("symbol retrieval returned no main function snippets")
    if context["estimated_tokens"] > 2000:
        fail("context retrieval exceeded its token budget")

    print(f"PASS: deterministic ZIP, {len(names)} entries, safe paths, acyclic index, SHA-256, and symbol retrieval verified")


if __name__ == "__main__":
    verify()
