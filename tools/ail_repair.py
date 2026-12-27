#!/usr/bin/env python3
"""AI repair orchestrator: validate, retrieve context, apply proposals, verify, rollback."""
from __future__ import annotations

import argparse
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

from ail_context import (
    WORD_RE,
    _retrieve_index,
    _safe_project_path,
    build_project_index,
    sha256,
)

CONFIG_SCHEMA = "ail.validation.v1"
PROPOSAL_SCHEMA = "ail.repair-proposal.v1"
REQUEST_SCHEMA = "ail.repair-request.v1"
MAX_STEPS = 32
MAX_TIMEOUT = 600
MAX_OUTPUT = 24_000


def load_config(root: Path, config_path: str | None) -> dict:
    path = Path(config_path) if config_path else root / ".ail-validation.json"
    if not path.is_absolute():
        path = root / path
    config = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(config, dict) or config.get("schema") != CONFIG_SCHEMA:
        raise ValueError(f"validation config must use schema {CONFIG_SCHEMA}")
    steps = config.get("steps")
    if not isinstance(steps, list) or not steps or len(steps) > MAX_STEPS:
        raise ValueError(f"validation config must contain 1..{MAX_STEPS} steps")
    seen = set()
    normalized = []
    for item in steps:
        if not isinstance(item, dict):
            raise ValueError("each validation step must be an object")
        step_id, argv = item.get("id"), item.get("argv")
        timeout = item.get("timeout_seconds", 120)
        if not isinstance(step_id, str) or not step_id or step_id in seen:
            raise ValueError("validation step IDs must be unique non-empty strings")
        if not isinstance(argv, list) or not argv or not all(isinstance(arg, str) for arg in argv):
            raise ValueError(f"step {step_id}: argv must be a non-empty string array")
        if type(timeout) is not int or timeout < 1 or timeout > MAX_TIMEOUT:
            raise ValueError(f"step {step_id}: timeout_seconds must be 1..{MAX_TIMEOUT}")
        seen.add(step_id)
        normalized.append({"id": step_id, "argv": argv, "timeout_seconds": timeout})
    return {"schema": CONFIG_SCHEMA, "steps": normalized}


def run_validation(root: Path, config: dict) -> dict:
    results = []
    for step in config["steps"]:
        started = time.monotonic()
        try:
            completed = subprocess.run(
                step["argv"], cwd=root, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, encoding="utf-8", errors="replace",
                timeout=step["timeout_seconds"], check=False, shell=False,
            )
            result = {
                "id": step["id"], "argv": step["argv"],
                "exit_code": completed.returncode, "timed_out": False,
                "stdout": completed.stdout[-MAX_OUTPUT:],
                "stderr": completed.stderr[-MAX_OUTPUT:],
                "duration_ms": round((time.monotonic() - started) * 1000),
                "passed": completed.returncode == 0,
            }
        except subprocess.TimeoutExpired as exc:
            result = {
                "id": step["id"], "argv": step["argv"], "exit_code": None,
                "timed_out": True,
                "stdout": (exc.stdout or b"").decode("utf-8", "replace")[-MAX_OUTPUT:] if isinstance(exc.stdout, bytes) else (exc.stdout or "")[-MAX_OUTPUT:],
                "stderr": (exc.stderr or b"").decode("utf-8", "replace")[-MAX_OUTPUT:] if isinstance(exc.stderr, bytes) else (exc.stderr or "")[-MAX_OUTPUT:],
                "duration_ms": round((time.monotonic() - started) * 1000),
                "passed": False,
            }
        except OSError as exc:
            result = {
                "id": step["id"], "argv": step["argv"], "exit_code": None,
                "timed_out": False, "stdout": "", "stderr": str(exc),
                "duration_ms": round((time.monotonic() - started) * 1000),
                "passed": False,
            }
        results.append(result)
        if not result["passed"]:
            break
    return {
        "schema": "ail.validation-result.v1",
        "passed": bool(results) and all(item["passed"] for item in results),
        "steps": results,
    }


def _context_for_failure(root: Path, validation: dict, max_tokens: int) -> dict:
    index = build_project_index(str(root))
    pieces = []
    for step in validation["steps"]:
        if not step["passed"]:
            pieces.extend([step["id"], " ".join(step["argv"]), step["stdout"], step["stderr"]])
    query = " ".join(pieces)
    if not query.strip():
        query = "main"
    result = _retrieve_index(
        index, query, max_tokens, True,
        lambda relative: _safe_project_path(root, relative).read_bytes(),
    )
    if not result["items"] and index["symbols"]:
        fallback = index["symbols"][0]["name"]
        result = _retrieve_index(
            index, fallback, max_tokens, True,
            lambda relative: _safe_project_path(root, relative).read_bytes(),
        )
        result["fallback_query"] = fallback
    return result


def prepare_request(root_path: str, config_path: str | None, output_path: str, max_tokens: int) -> dict:
    root = Path(root_path).resolve()
    if not root.is_dir():
        raise ValueError(f"project root is not a directory: {root}")
    if max_tokens < 1:
        raise ValueError("max_tokens must be positive")
    config = load_config(root, config_path)
    validation = run_validation(root, config)
    request = {
        "schema": REQUEST_SCHEMA,
        "project_root": ".",
        "validation": validation,
        "status": "ready" if not validation["passed"] else "already_valid",
        "context": None,
        "repair_contract": {
            "proposal_schema": PROPOSAL_SCHEMA,
            "rules": [
                "Return only a JSON object matching the proposal schema.",
                "Use exact source paths and line ranges from the supplied context.",
                "Preserve unrelated code and make the smallest complete correction.",
                "Do not alter validation commands or tool configuration.",
                "Every patch must carry the current whole-file and target-range SHA-256 values.",
                "A proposal is accepted only when every configured validation step passes.",
            ],
        },
    }
    if not validation["passed"]:
        request["context"] = _context_for_failure(root, validation, max_tokens)
    Path(output_path).write_text(json.dumps(request, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    return request


def _prepare_updates(root: Path, proposal: dict, protected_paths: set[Path] | None = None) -> tuple[list[dict], list[dict]]:
    if not isinstance(proposal, dict) or proposal.get("schema") != PROPOSAL_SCHEMA:
        raise ValueError(f"proposal must use schema {PROPOSAL_SCHEMA}")
    patches = proposal.get("patches")
    if not isinstance(patches, list) or not patches or len(patches) > 32:
        raise ValueError("proposal must contain 1..32 patches")
    updates, seen_paths = [], set()
    for patch in patches:
        if not isinstance(patch, dict):
            raise ValueError("each patch must be an object")
        relative = patch.get("path")
        if not isinstance(relative, str) or relative in seen_paths:
            raise ValueError("patch paths must be unique strings")
        seen_paths.add(relative)
        target = _safe_project_path(root, relative)
        if protected_paths and target.resolve() in protected_paths:
            raise ValueError(f"proposal cannot modify protected validation config: {relative}")
        if not target.is_file() or target.is_symlink():
            raise ValueError(f"patch target is not a regular file: {relative}")
        original = target.read_bytes()
        if sha256(original) != patch.get("base_sha256"):
            raise ValueError(f"stale patch: base file changed: {relative}")
        start, end = patch.get("start_line"), patch.get("end_line")
        if type(start) is not int or type(end) is not int or start < 1 or end < start:
            raise ValueError(f"invalid line range: {relative}")
        lines = original.splitlines(keepends=True)
        if end > len(lines):
            raise ValueError(f"line range outside file: {relative}")
        selected = b"".join(lines[start - 1:end])
        if sha256(selected) != patch.get("expected_range_sha256"):
            raise ValueError(f"stale patch: target range changed: {relative}")
        replacement = patch.get("replacement")
        if not isinstance(replacement, str):
            raise ValueError(f"replacement must be a string: {relative}")
        updated = b"".join(lines[:start - 1]) + replacement.encode("utf-8") + b"".join(lines[end:])
        updates.append({
            "path": relative, "target": target, "original": original,
            "updated": updated, "mode": stat.S_IMODE(target.stat().st_mode),
            "old_sha256": sha256(original), "new_sha256": sha256(updated),
        })
    return updates, patches


def _atomic_write(target: Path, data: bytes, mode: int) -> None:
    fd, temporary = tempfile.mkstemp(prefix=".ail-repair-", dir=str(target.parent))
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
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


def apply_proposal(root_path: str, proposal_path: str, config_path: str | None) -> dict:
    root = Path(root_path).resolve()
    if not root.is_dir():
        raise ValueError(f"project root is not a directory: {root}")
    proposal = json.loads(Path(proposal_path).read_text(encoding="utf-8"))
    config = load_config(root, config_path)
    config_file = Path(config_path) if config_path else root / ".ail-validation.json"
    if not config_file.is_absolute():
        config_file = root / config_file
    updates, _ = _prepare_updates(root, proposal, {config_file.resolve()})
    applied = []
    try:
        for item in updates:
            _atomic_write(item["target"], item["updated"], item["mode"])
            applied.append(item)
    except Exception:
        for item in reversed(applied):
            _atomic_write(item["target"], item["original"], item["mode"])
        raise

    validation = run_validation(root, config)
    if not validation["passed"]:
        rollback_errors = []
        for item in reversed(applied):
            try:
                _atomic_write(item["target"], item["original"], item["mode"])
            except OSError as exc:
                rollback_errors.append({"path": item["path"], "error": str(exc)})
        post_rollback = run_validation(root, config) if not rollback_errors else None
        return {
            "schema": "ail.repair-result.v1", "accepted": False,
            "reason": "validation_failed", "rolled_back": not rollback_errors,
            "rollback_errors": rollback_errors, "validation": validation,
            "post_rollback_validation": post_rollback,
            "patches": [{"path": item["path"], "old_sha256": item["old_sha256"], "new_sha256": item["new_sha256"]} for item in updates],
        }
    return {
        "schema": "ail.repair-result.v1", "accepted": True,
        "reason": "all_validation_steps_passed", "rolled_back": False,
        "validation": validation,
        "patches": [{"path": item["path"], "old_sha256": item["old_sha256"], "new_sha256": item["new_sha256"]} for item in updates],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="AIL AI repair cycle: check, prepare context, apply, validate, rollback")
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "prepare"):
        command = sub.add_parser(name)
        command.add_argument("--root", required=True)
        command.add_argument("--config")
        if name == "prepare":
            command.add_argument("--output", default="AIL_REPAIR_REQUEST.json")
            command.add_argument("--max-tokens", type=int, default=4000)
    apply = sub.add_parser("apply")
    apply.add_argument("--root", required=True)
    apply.add_argument("--proposal", required=True)
    apply.add_argument("--config")
    args = parser.parse_args(argv)
    try:
        if args.command == "check":
            root = Path(args.root).resolve()
            result = run_validation(root, load_config(root, args.config))
            code = 0 if result["passed"] else 1
        elif args.command == "prepare":
            result = prepare_request(args.root, args.config, args.output, args.max_tokens)
            code = 0 if result["status"] == "already_valid" else 1
        else:
            result = apply_proposal(args.root, args.proposal, args.config)
            code = 0 if result["accepted"] else 1
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as exc:
        print(json.dumps({"schema": "ail.repair-error.v1", "error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, sort_keys=True, indent=2))
    return code


if __name__ == "__main__":
    raise SystemExit(main())
