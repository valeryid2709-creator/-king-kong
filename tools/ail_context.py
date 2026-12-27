#!/usr/bin/env python3
"""Deterministic AIL symbol indexing and budgeted context retrieval.

The index is deliberately limited to the currently supported top-level fn
shape. It is a navigation aid, not a replacement for the compiler parser.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import math
import os
import re
import stat
import sys
import tempfile
import zipfile
from collections import deque
from pathlib import Path, PurePosixPath
from typing import Iterable

SCHEMA = "ail.symbol-index.v1"
TOKEN_RE = re.compile(
    r'(?P<space>\s+)|(?P<line_comment>//[^\n]*|#[^\n]*)|'
    r'(?P<string>"(?:\\.|[^"\\])*")|(?P<ident>[A-Za-z_][A-Za-z0-9_]*)|'
    r'(?P<number>[0-9]+(?:\.[0-9]+)?)|(?P<punct>->|==|!=|<=|>=|&&|\|\||.)',
    re.DOTALL,
)
WORD_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")

def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()

def tokenize(source: str) -> list[tuple[str, str, int, int]]:
    result = []
    for match in TOKEN_RE.finditer(source):
        kind = match.lastgroup
        if kind not in ("space", "line_comment"):
            result.append((kind or "punct", match.group(), match.start(), match.end()))
    return result

def _matching(tokens, start: int, opening: str, closing: str) -> int | None:
    if start >= len(tokens) or tokens[start][1] != opening:
        return None
    depth = 0
    for index in range(start, len(tokens)):
        text = tokens[index][1]
        if text == opening:
            depth += 1
        elif text == closing:
            depth -= 1
            if depth == 0:
                return index
    return None

def _parameter_signature(tokens, start: int, end: int) -> list[dict]:
    params, segment, depth, ranges = [], start, 0, []
    for index in range(start, end):
        text = tokens[index][1]
        if text in ("(", "[", "{"):
            depth += 1
        elif text in (")", "]", "}"):
            depth -= 1
        elif text == "," and depth == 0:
            ranges.append((segment, index))
            segment = index + 1
    if segment < end:
        ranges.append((segment, end))
    for left, right in ranges:
        if left >= right:
            continue
        colon = next((i for i in range(left, right) if tokens[i][1] == ":"), None)
        if colon is None or colon == left or colon + 1 >= right:
            params.append({"name": tokens[left][1], "type": "unknown"})
        else:
            params.append({"name": tokens[left][1], "type": tokens[colon + 1][1]})
    return params

def scan_ail(path: str, source_bytes: bytes) -> tuple[dict, list[dict]]:
    try:
        source = source_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"{path}: source is not UTF-8") from exc
    tokens = tokenize(source)
    raw_functions, index = [], 0
    while index < len(tokens):
        if tokens[index][1] != "fn" or index + 2 >= len(tokens):
            index += 1
            continue
        if tokens[index + 1][0] != "ident" or tokens[index + 2][1] != "(":
            index += 1
            continue
        close_params = _matching(tokens, index + 2, "(", ")")
        if close_params is None:
            index += 1
            continue
        cursor, return_type = close_params + 1, "void"
        if cursor < len(tokens) and tokens[cursor][1] == "->":
            if cursor + 1 < len(tokens):
                return_type = tokens[cursor + 1][1]
                cursor += 2
        while cursor < len(tokens) and tokens[cursor][1] not in ("{", ";", "}"):
            cursor += 1
        if cursor >= len(tokens) or tokens[cursor][1] != "{":
            index = close_params + 1
            continue
        close_body = _matching(tokens, cursor, "{", "}")
        if close_body is None:
            index = cursor + 1
            continue
        raw_functions.append({
            "name": tokens[index + 1][1],
            "start": tokens[index][2],
            "end": tokens[close_body][3],
            "params": _parameter_signature(tokens, index + 3, close_params),
            "return_type": return_type,
            "body_token_start": cursor + 1,
            "body_token_end": close_body,
        })
        index = close_body + 1

    functions, encoded = [], source.encode("utf-8")
    for item in raw_functions:
        calls = set()
        for cursor in range(item["body_token_start"], max(item["body_token_start"], item["body_token_end"] - 1)):
            token = tokens[cursor]
            if token[0] == "ident" and tokens[cursor + 1][1] == "(" and token[1] != "print":
                calls.add(token[1])
        start, end, params = item["start"], item["end"], item["params"]
        signature = (
            f'fn {item["name"]}('
            + ", ".join(f'{p["name"]}: {p["type"]}' for p in params)
            + ")"
            + ("" if item["return_type"] == "void" else f' -> {item["return_type"]}')
        )
        functions.append({
            "id": f"{path}::{item['name']}", "path": path, "name": item["name"],
            "signature": signature, "parameters": params, "return_type": item["return_type"],
            "calls": sorted(calls),
            "line_start": source.count("\n", 0, start) + 1,
            "line_end": source.count("\n", 0, end) + 1,
            "byte_start": len(source[:start].encode("utf-8")),
            "byte_end": len(source[:end].encode("utf-8")),
            "source_sha256": sha256(encoded),
        })
    return {"path": path, "sha256": sha256(encoded), "symbol_count": len(functions)}, functions

def build_symbol_index(source_files: Iterable[tuple[str, bytes]]) -> dict:
    file_records, symbols, seen_paths = [], [], set()
    for path, data in sorted(source_files, key=lambda item: item[0]):
        parsed = PurePosixPath(path)
        if parsed.is_absolute() or "\\" in path or any(part in ("", ".", "..") for part in parsed.parts):
            raise ValueError(f"unsafe source path: {path}")
        if path in seen_paths:
            raise ValueError(f"duplicate source path: {path}")
        seen_paths.add(path)
        file_record, file_symbols = scan_ail(path, data)
        file_records.append(file_record)
        symbols.extend(file_symbols)
    symbols.sort(key=lambda item: (item["path"], item["byte_start"], item["name"]))
    return {
        "schema": SCHEMA, "offset_unit": "UTF-8 bytes", "line_numbering": "1-based inclusive",
        "scanner_scope": "top-level fn declarations in the currently supported AIL subset",
        "source_files": file_records, "symbols": symbols,
    }

def _load_verified(archive_path: str):
    archive = zipfile.ZipFile(archive_path, "r")
    try:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError("archive contains duplicate paths")
        index = json.loads(archive.read("SYMBOLS.json"))
        if not isinstance(index, dict):
            raise ValueError("symbol index must be a JSON object")
        if index.get("schema") != SCHEMA:
            raise ValueError("unsupported symbol index schema")
        seen, file_hashes = set(), {}
        for record in index.get("source_files", []):
            path = record.get("path")
            if not isinstance(path, str) or path not in names or path in seen:
                raise ValueError(f"missing or duplicate indexed source: {path!r}")
            seen.add(path)
            actual = sha256(archive.read(path))
            if actual != record.get("sha256"):
                raise ValueError(f"stale symbol index: {path}")
            file_hashes[path] = actual
        symbol_ids = [item.get("id") for item in index.get("symbols", [])]
        if len(symbol_ids) != len(set(symbol_ids)):
            raise ValueError("duplicate symbol IDs")
        for item in index.get("symbols", []):
            if item.get("path") not in seen:
                raise ValueError(f"symbol references unindexed file: {item.get('path')}")
            if item.get("source_sha256") != file_hashes[item["path"]]:
                raise ValueError(f"symbol hash mismatch: {item.get('id')}")
        return archive, index
    except Exception:
        archive.close()
        raise

def _score(query_terms: list[str], query: str, symbol: dict) -> int:
    name, signature, path = symbol["name"].lower(), symbol["signature"].lower(), symbol["path"].lower()
    score = 0
    if query.lower() == name:
        score += 1000
    elif name.startswith(query.lower()):
        score += 400
    elif query.lower() in name:
        score += 200
    for term in query_terms:
        if term == name:
            score += 180
        elif term in name:
            score += 90
        if term in signature:
            score += 35
        if term in path:
            score += 15
    return score

def _safe_project_path(root: Path, relative_path: str) -> Path:
    parsed = PurePosixPath(relative_path)
    if parsed.is_absolute() or "\\" in relative_path or any(part in ("", ".", "..") for part in parsed.parts):
        raise ValueError(f"unsafe project path: {relative_path}")
    root_resolved = root.resolve()
    candidate = root_resolved
    for part in parsed.parts:
        candidate = candidate / part
        if candidate.is_symlink():
            raise ValueError(f"symlink paths are not allowed: {relative_path}")
    target = candidate.resolve()
    if target != root_resolved and root_resolved not in target.parents:
        raise ValueError(f"project path escapes root: {relative_path}")
    return target


def build_project_index(root_path: str, output_path: str | None = None) -> dict:
    root = Path(root_path).resolve()
    if not root.is_dir():
        raise ValueError(f"project root is not a directory: {root}")
    ignored = {".git", ".hg", ".svn", "node_modules", "dist", "build", ".venv", "venv", ".cache", "target"}
    source_files = []
    for path in sorted(root.rglob("*.ail")):
        relative = path.relative_to(root)
        if any(part in ignored for part in relative.parts) or path.is_symlink():
            continue
        resolved = path.resolve()
        if root != resolved and root not in resolved.parents:
            continue
        source_files.append((relative.as_posix(), path.read_bytes()))
    index = build_symbol_index(source_files)
    if output_path is not None:
        output = Path(output_path)
        output.parent.mkdir(parents=True, exist_ok=True)
        payload = (json.dumps(index, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode("utf-8")
        output.write_bytes(payload)
    return index


def _retrieve_index(index: dict, query: str, max_tokens: int, include_dependencies: bool, read_source) -> dict:
    if not query.strip():
        raise ValueError("query must not be empty")
    if max_tokens < 1:
        raise ValueError("max_tokens must be positive")
    symbols = index["symbols"]
    query_terms = [term.lower() for term in WORD_RE.findall(query)]
    ranked = sorted(
        ((_score(query_terms, query, item), item) for item in symbols),
        key=lambda pair: (-pair[0], pair[1]["path"], pair[1]["name"]),
    )
    direct = [(score, item) for score, item in ranked if score > 0]
    if not direct:
        return {"schema": "ail.context-result.v1", "query": query, "max_tokens": max_tokens,
                "estimated_tokens": 0, "matches": [], "items": [], "message": "No matching AIL symbols found."}
    by_name = {}
    for item in symbols:
        by_name.setdefault(item["name"], []).append(item)
    selected, seen = [], set()
    queue = deque((item, "match", score) for score, item in direct)
    while queue:
        item, role, score = queue.popleft()
        if item["id"] in seen:
            continue
        seen.add(item["id"])
        selected.append((role, item, score))
        if include_dependencies:
            for name in item["calls"]:
                for dependency in by_name.get(name, []):
                    if dependency["id"] not in seen:
                        queue.append((dependency, "dependency", 0))
    line_cache, items, omitted, used_tokens = {}, [], [], 0
    for role, symbol, score in selected:
        path = symbol["path"]
        if path not in line_cache:
            line_cache[path] = read_source(path).decode("utf-8").splitlines()
        lines = line_cache[path]
        if symbol["line_start"] < 1 or symbol["line_end"] < symbol["line_start"] or symbol["line_end"] > len(lines):
            raise ValueError(f"invalid source range in symbol index: {symbol['id']}")
        snippet = "\n".join(lines[symbol["line_start"] - 1:symbol["line_end"]])
        estimate = max(1, math.ceil(len(snippet.encode("utf-8")) / 4))
        if used_tokens + estimate > max_tokens:
            omitted.append(symbol["id"])
            continue
        used_tokens += estimate
        items.append({
            "id": symbol["id"], "role": role, "score": score,
            "signature": symbol["signature"], "path": path,
            "line_start": symbol["line_start"], "line_end": symbol["line_end"],
            "estimated_tokens": estimate, "source": snippet,
        })
    return {
        "schema": "ail.context-result.v1", "query": query, "max_tokens": max_tokens,
        "token_estimator": "ceil(UTF-8 source bytes / 4); approximate, not tokenizer-measured",
        "estimated_tokens": used_tokens,
        "matches": [{"id": item["id"], "score": score, "signature": item["signature"]} for score, item in direct],
        "items": items, "omitted_due_to_budget": omitted,
    }


def retrieve_context(archive_path: str, query: str, max_tokens: int = 4000, include_dependencies: bool = True) -> dict:
    archive, index = _load_verified(archive_path)
    try:
        return _retrieve_index(index, query, max_tokens, include_dependencies, archive.read)
    finally:
        archive.close()


def retrieve_project_context(root_path: str, index_path: str, query: str, max_tokens: int = 4000, include_dependencies: bool = True) -> dict:
    root = Path(root_path).resolve()
    index = json.loads(Path(index_path).read_text(encoding="utf-8"))
    if not isinstance(index, dict) or index.get("schema") != SCHEMA:
        raise ValueError("unsupported project symbol index")
    file_hashes, seen = {}, set()
    for record in index.get("source_files", []):
        path = record.get("path")
        if not isinstance(path, str) or path in seen:
            raise ValueError(f"missing or duplicate indexed source: {path!r}")
        seen.add(path)
        target = _safe_project_path(root, path)
        actual = sha256(target.read_bytes())
        if actual != record.get("sha256"):
            raise ValueError(f"stale symbol index: {path}")
        file_hashes[path] = actual
    symbol_ids = [item.get("id") for item in index.get("symbols", [])]
    if len(symbol_ids) != len(set(symbol_ids)):
        raise ValueError("duplicate symbol IDs")
    for item in index.get("symbols", []):
        if item.get("path") not in seen or item.get("source_sha256") != file_hashes.get(item.get("path")):
            raise ValueError(f"invalid symbol source reference: {item.get('id')}")
    return _retrieve_index(
        index, query, max_tokens, include_dependencies,
        lambda relative: _safe_project_path(root, relative).read_bytes(),
    )


def create_patch_template(root_path: str, relative_path: str, start_line: int, end_line: int) -> dict:
    root = Path(root_path).resolve()
    target = _safe_project_path(root, relative_path)
    data = target.read_bytes()
    lines = data.splitlines(keepends=True)
    if start_line < 1 or end_line < start_line or end_line > len(lines):
        raise ValueError("patch line range is outside the file")
    selected = b"".join(lines[start_line - 1:end_line])
    return {
        "schema": "ail.targeted-patch.v1", "path": relative_path,
        "base_sha256": sha256(data), "start_line": start_line, "end_line": end_line,
        "expected_range_sha256": sha256(selected), "replacement": "",
    }


def apply_targeted_patch(root_path: str, patch_path: str, dry_run: bool = False) -> dict:
    root = Path(root_path).resolve()
    patch = json.loads(Path(patch_path).read_text(encoding="utf-8"))
    if not isinstance(patch, dict) or patch.get("schema") != "ail.targeted-patch.v1":
        raise ValueError("unsupported targeted patch schema")
    relative_path = patch.get("path")
    if not isinstance(relative_path, str):
        raise ValueError("patch path must be a string")
    target = _safe_project_path(root, relative_path)
    if not target.is_file():
        raise ValueError(f"patch target is not a file: {relative_path}")
    original = target.read_bytes()
    if sha256(original) != patch.get("base_sha256"):
        raise ValueError(f"stale patch: base file changed: {relative_path}")
    start_line, end_line = patch.get("start_line"), patch.get("end_line")
    if type(start_line) is not int or type(end_line) is not int or start_line < 1 or end_line < start_line:
        raise ValueError("invalid patch line range")
    lines = original.splitlines(keepends=True)
    if end_line > len(lines):
        raise ValueError("patch line range is outside the file")
    range_bytes = b"".join(lines[start_line - 1:end_line])
    if sha256(range_bytes) != patch.get("expected_range_sha256"):
        raise ValueError(f"stale patch: target range changed: {relative_path}")
    replacement = patch.get("replacement")
    if not isinstance(replacement, str):
        raise ValueError("patch replacement must be a string")
    updated = b"".join(lines[:start_line - 1]) + replacement.encode("utf-8") + b"".join(lines[end_line:])
    result = {
        "schema": "ail.patch-result.v1", "path": relative_path,
        "old_sha256": sha256(original), "new_sha256": sha256(updated),
        "replaced_lines": [start_line, end_line], "dry_run": dry_run,
    }
    if dry_run:
        return result
    mode = stat.S_IMODE(target.stat().st_mode)
    fd, temporary = tempfile.mkstemp(prefix=".ail-patch-", dir=str(target.parent))
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(updated)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, target)
    except Exception:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="AIL AI context retrieval and stale-safe patching")
    sub = parser.add_subparsers(dest="command", required=True)

    build_parser = sub.add_parser("build", help="build a project-wide AIL symbol index")
    build_parser.add_argument("--root", required=True)
    build_parser.add_argument("--output", default=None)

    query_parser = sub.add_parser("query", help="retrieve matching symbols and dependencies")
    source_group = query_parser.add_mutually_exclusive_group(required=True)
    source_group.add_argument("--archive")
    source_group.add_argument("--root")
    query_parser.add_argument("--index", default=None)
    query_parser.add_argument("--query", required=True)
    query_parser.add_argument("--max-tokens", type=int, default=4000)
    query_parser.add_argument("--no-dependencies", action="store_true")

    template_parser = sub.add_parser("patch-template", help="create a hash-bound patch template")
    template_parser.add_argument("--root", required=True)
    template_parser.add_argument("--path", required=True)
    template_parser.add_argument("--start-line", required=True, type=int)
    template_parser.add_argument("--end-line", required=True, type=int)

    apply_parser = sub.add_parser("apply", help="validate and atomically apply a targeted patch")
    apply_parser.add_argument("--root", required=True)
    apply_parser.add_argument("--patch", required=True)
    apply_parser.add_argument("--dry-run", action="store_true")

    args = parser.parse_args(argv)
    try:
        if args.command == "build":
            root = Path(args.root).resolve()
            output = args.output or str(root / ".ail-index.json")
            result = build_project_index(str(root), output)
            print(json.dumps({
                "schema": SCHEMA, "index": output,
                "source_files": len(result["source_files"]), "symbols": len(result["symbols"]),
            }, ensure_ascii=False, sort_keys=True, indent=2))
            return 0
        if args.command == "query":
            if args.archive:
                result = retrieve_context(args.archive, args.query, args.max_tokens, not args.no_dependencies)
            else:
                index_path = args.index or str(Path(args.root).resolve() / ".ail-index.json")
                result = retrieve_project_context(args.root, index_path, args.query, args.max_tokens, not args.no_dependencies)
        elif args.command == "patch-template":
            result = create_patch_template(args.root, args.path, args.start_line, args.end_line)
        else:
            result = apply_targeted_patch(args.root, args.patch, args.dry_run)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, json.JSONDecodeError) as exc:
        print(json.dumps({"error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, sort_keys=True, indent=2))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
