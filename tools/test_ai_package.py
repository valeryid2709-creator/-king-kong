import hashlib
import json
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "dist" / "AIL_AI_PACKAGE.zip"

def verify():
    subprocess.run([sys.executable, str(ROOT / "tools" / "build_ai_package.py")], check=True)
    first = hashlib.sha256(PACKAGE.read_bytes()).hexdigest()
    subprocess.run([sys.executable, str(ROOT / "tools" / "build_ai_package.py")], check=True)
    second = hashlib.sha256(PACKAGE.read_bytes()).hexdigest()
    if first != second:
        raise SystemExit("FAIL: package build is not deterministic")

    with zipfile.ZipFile(PACKAGE) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise SystemExit("FAIL: duplicate archive paths")
        manifest = archive.read("MANIFEST.sha256.txt").decode("utf-8").splitlines()
        if not manifest or manifest[0] != "AIL_PACKAGE_MANIFEST_V1":
            raise SystemExit("FAIL: invalid manifest header")
        if f"FILES={len(names)}" != manifest[1]:
            raise SystemExit("FAIL: manifest file count mismatch")
        if manifest[2] != "HASH=SHA256":
            raise SystemExit("FAIL: unsupported manifest hash")
        entries = {}
        for line in manifest[3:]:
            digest, name = line.split("  ", 1)
            entries[name] = digest
        expected = set(names) - {"MANIFEST.sha256.txt"}
        if set(entries) != expected:
            raise SystemExit("FAIL: manifest paths do not match archive")
        for name, digest in entries.items():
            actual = hashlib.sha256(archive.read(name)).hexdigest()
            if actual != digest:
                raise SystemExit(f"FAIL: checksum mismatch: {name}")

        index = json.loads(archive.read("INDEX.json"))
        if index.get("schema") != "ail.ai-package-index.v1":
            raise SystemExit("FAIL: unsupported package index schema")
        indexed = index.get("entries", [])
        paths = [entry.get("path") for entry in indexed]
        ids = [entry.get("id") for entry in indexed]
        if len(paths) != len(set(paths)) or len(ids) != len(set(ids)):
            raise SystemExit("FAIL: duplicate index path or ID")
        content_files = set(names) - {"INDEX.json", "MANIFEST.sha256.txt"}
        if set(paths) != content_files:
            raise SystemExit("FAIL: index does not cover every content file")
        path_set = set(paths)
        for entry in indexed:
            if not isinstance(entry.get("load_priority"), int):
                raise SystemExit("FAIL: missing numeric load priority")
            if not entry.get("role"):
                raise SystemExit("FAIL: missing file role")
            if any(dep not in path_set and dep != "INDEX.json" for dep in entry.get("dependencies", [])):
                raise SystemExit(f"FAIL: unresolved dependency in index: {entry.get('path')}")
    print(f"PASS: deterministic ZIP, {len(names)} entries, index graph and SHA-256 verified")

if __name__ == "__main__":
    verify()
