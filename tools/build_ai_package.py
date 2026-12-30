import json
from hashlib import sha256
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from ail_context import build_symbol_index

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "dist" / "AIL_AI_PACKAGE.zip"
FILES = [
    ("AI_BOOT.txt", "package/AI_BOOT.txt"),
    ("SYMBOLS.json", None),
    ("START_HERE.txt", "package/START_HERE.txt"),
    ("PROJECT_IDENTITY.txt", "KERNOVADEV.txt"),
    ("LANGUAGE_SPEC.txt", "docs/CORE_SPEC.md"),
    ("OPTIMIZATION_ARCHITECTURE.txt", "docs/OPTIMIZATION_ARCHITECTURE.md"),
    ("SYNTAX_DRAFT.txt", "docs/SYNTAX_DRAFT.md"),
    ("AI_RULES.txt", "AI_RULES.md"),
    ("CONTEXT_ENGINE.txt", "docs/AI_CONTEXT_ENGINE.md"),
    ("REPAIR_ENGINE.txt", "docs/AI_REPAIR_ENGINE.md"),
    ("ROADMAP.txt", "ROADMAP.md"),
    ("FRONTEND_STATUS.txt", "compiler/FRONTEND.md"),
    ("DIAGNOSTICS.txt", "docs/DIAGNOSTICS.md"),
    ("EXAMPLES/hello.ail", "examples/hello.ail"),
    ("EXAMPLES/control_flow.ail", "examples/control_flow.ail"),
    ("EXAMPLES/primitive_types.ail", "examples/primitive_types.ail"),
    ("EXAMPLES/string_equality.ail", "examples/string_equality.ail"),
    ("EXAMPLES/function_calls.ail", "examples/function_calls.ail"),
    ("EXAMPLES/effects.ail", "examples/effects.ail"),
    ("EXAMPLES/interprocedural_constants.ail", "examples/interprocedural_constants.ail"),
    ("COMPILER/lexer.zig", "compiler/lexer.zig"),
    ("COMPILER/parser.zig", "compiler/parser.zig"),
    ("COMPILER/expression.zig", "compiler/expression.zig"),
    ("COMPILER/statements.zig", "compiler/statements.zig"),
    ("COMPILER/symbols.zig", "compiler/symbols.zig"),
    ("COMPILER/typecheck.zig", "compiler/typecheck.zig"),
    ("COMPILER/diagnostic.zig", "compiler/diagnostic.zig"),
    ("COMPILER/function_calls.zig", "compiler/function_calls.zig"),
    ("COMPILER/frontend.zig", "compiler/frontend.zig"),
    ("COMPILER/ir.zig", "compiler/ir.zig"),
    ("COMPILER/ir_opt.zig", "compiler/ir_opt.zig"),
    ("COMPILER/ir_lower.zig", "compiler/ir_lower.zig"),
    ("COMPILER/ir_verify.zig", "compiler/ir_verify.zig"),
    ("COMPILER/ir_dce.zig", "compiler/ir_dce.zig"),
    ("COMPILER/ir_effects.zig", "compiler/ir_effects.zig"),
    ("COMPILER/ir_interproc.zig", "compiler/ir_interproc.zig"),
    ("COMPILER/ir_inline.zig", "compiler/ir_inline.zig"),
    ("COMPILER/ir_local.zig", "compiler/ir_local.zig"),
    ("COMPILER/ir_gvn.zig", "compiler/ir_gvn.zig"),
    ("COMPILER/ir_sccp.zig", "compiler/ir_sccp.zig"),
    ("COMPILER/ir_cfg_opt.zig", "compiler/ir_cfg_opt.zig"),
    ("COMPILER/compile.zig", "compiler/compile.zig"),
    ("COMPILER/main.zig", "compiler/main.zig"),
    ("TOOLS/build_native.py", "tools/build_native.py"),
    ("COMPILER/c_backend.zig", "compiler/c_backend.zig"),
    ("IR_STATUS.txt", "compiler/IR.md"),
    ("COMPILER/COMPILER_BUILD.txt", "package/COMPILER_BUILD.txt"),
    ("TOOLS/ail_context.py", "tools/ail_context.py"),
    ("TOOLS/ail_repair.py", "tools/ail_repair.py"),
]

ROLE = {
    "AI_BOOT.txt": ("bootstrap", 0, []),
    "SYMBOLS.json": ("symbol_index", 1, []),
    "START_HERE.txt": ("package_protocol", 1, ["AI_BOOT.txt", "INDEX.json", "SYMBOLS.json"]),
    "PROJECT_IDENTITY.txt": ("project_identity", 1, []),
    "LANGUAGE_SPEC.txt": ("language_specification", 2, []),
    "OPTIMIZATION_ARCHITECTURE.txt": ("compiler_and_ai_architecture", 2, ["LANGUAGE_SPEC.txt"]),
    "SYNTAX_DRAFT.txt": ("provisional_syntax", 3, ["LANGUAGE_SPEC.txt"]),
    "AI_RULES.txt": ("agent_protocol", 2, ["AI_BOOT.txt"]),
    "CONTEXT_ENGINE.txt": ("ai_context_retrieval_protocol", 2, ["AI_BOOT.txt", "SYMBOLS.json", "TOOLS/ail_context.py"]),
    "REPAIR_ENGINE.txt": ("ai_repair_protocol", 2, ["AI_BOOT.txt", "CONTEXT_ENGINE.txt", "TOOLS/ail_repair.py"]),
    "ROADMAP.txt": ("implementation_roadmap", 5, []),
    "FRONTEND_STATUS.txt": ("implementation_status", 3, []),
    "DIAGNOSTICS.txt": ("diagnostic_contract", 3, []),
    "EXAMPLES/hello.ail": ("example", 4, ["SYNTAX_DRAFT.txt", "FRONTEND_STATUS.txt"]),
    "EXAMPLES/control_flow.ail": ("control_flow_example", 4, ["SYNTAX_DRAFT.txt", "FRONTEND_STATUS.txt"]),
    "EXAMPLES/primitive_types.ail": ("native_primitive_types_example", 4, ["SYNTAX_DRAFT.txt", "FRONTEND_STATUS.txt"]),
    "EXAMPLES/string_equality.ail": ("string_equality_example", 4, ["SYNTAX_DRAFT.txt", "FRONTEND_STATUS.txt"]),
    "EXAMPLES/function_calls.ail": ("user_function_calls_example", 4, ["SYNTAX_DRAFT.txt", "FRONTEND_STATUS.txt", "IR_STATUS.txt"]),
    "EXAMPLES/effects.ail": ("interprocedural_effects_example", 4, ["EXAMPLES/function_calls.ail", "IR_STATUS.txt"]),
    "EXAMPLES/interprocedural_constants.ail": ("interprocedural_constant_evaluation_example", 4, ["EXAMPLES/function_calls.ail", "IR_STATUS.txt"]),
    "COMPILER/lexer.zig": ("compiler_source", 6, []),
    "COMPILER/parser.zig": ("compiler_source", 6, ["COMPILER/lexer.zig"]),
    "COMPILER/expression.zig": ("compiler_source", 6, ["COMPILER/lexer.zig"]),
    "COMPILER/statements.zig": ("compiler_source", 6, ["COMPILER/lexer.zig"]),
    "COMPILER/symbols.zig": ("compiler_source", 6, ["COMPILER/lexer.zig", "COMPILER/statements.zig"]),
    "COMPILER/typecheck.zig": ("compiler_source", 6, ["COMPILER/lexer.zig", "COMPILER/expression.zig"]),
    "COMPILER/diagnostic.zig": ("compiler_source", 6, ["COMPILER/lexer.zig"]),
    "COMPILER/function_calls.zig": ("compiler_source", 6, ["COMPILER/lexer.zig", "COMPILER/parser.zig", "COMPILER/expression.zig", "COMPILER/statements.zig"]),
    "COMPILER/frontend.zig": ("compiler_source", 6, ["COMPILER/lexer.zig", "COMPILER/parser.zig", "COMPILER/statements.zig", "COMPILER/symbols.zig", "COMPILER/function_calls.zig"]),
    "COMPILER/ir.zig": ("compiler_source", 6, ["COMPILER/diagnostic.zig"]),
    "COMPILER/ir_opt.zig": ("compiler_source", 6, ["COMPILER/ir.zig"]),
    "COMPILER/ir_lower.zig": ("compiler_source", 6, ["COMPILER/lexer.zig", "COMPILER/expression.zig", "COMPILER/statements.zig", "COMPILER/symbols.zig", "COMPILER/frontend.zig", "COMPILER/ir.zig", "COMPILER/ir_verify.zig"]),
    "COMPILER/ir_verify.zig": ("compiler_source", 6, ["COMPILER/ir.zig"]),
    "COMPILER/ir_dce.zig": ("compiler_source", 6, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig", "COMPILER/ir_effects.zig"]),
    "COMPILER/ir_effects.zig": ("compiler_source", 5, ["COMPILER/ir.zig"]),
    "COMPILER/ir_interproc.zig": ("compiler_source", 5, ["COMPILER/ir.zig", "COMPILER/ir_effects.zig", "COMPILER/ir_opt.zig"]),
    "COMPILER/ir_inline.zig": ("compiler_source", 5, ["COMPILER/ir.zig", "COMPILER/ir_effects.zig"]),
    "COMPILER/ir_local.zig": ("compiler_source", 5, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig"]),
    "COMPILER/ir_gvn.zig": ("compiler_source", 5, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig"]),
    "COMPILER/ir_sccp.zig": ("compiler_source", 4, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig", "COMPILER/ir_cfg_opt.zig"]),
    "COMPILER/compile.zig": ("compiler_source", 5, ["COMPILER/frontend.zig", "COMPILER/ir_lower.zig", "COMPILER/ir_opt.zig", "COMPILER/ir_cfg_opt.zig", "COMPILER/ir_dce.zig", "COMPILER/ir_effects.zig", "COMPILER/ir_interproc.zig", "COMPILER/ir_inline.zig", "COMPILER/ir_local.zig", "COMPILER/ir_gvn.zig", "COMPILER/ir_sccp.zig", "COMPILER/c_backend.zig", "COMPILER/ir.zig"]),
    "COMPILER/ir_cfg_opt.zig": ("compiler_source", 6, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig"]),
    "COMPILER/main.zig": ("compiler_cli", 4, ["COMPILER/compile.zig"]),
    "TOOLS/build_native.py": ("native_build_driver", 4, ["COMPILER/main.zig", "COMPILER/compile.zig", "COMPILER/c_backend.zig"]),
    "COMPILER/c_backend.zig": ("compiler_source", 5, ["COMPILER/ir.zig", "COMPILER/ir_verify.zig"]),
    "IR_STATUS.txt": ("typed_ir_contract", 3, ["LANGUAGE_SPEC.txt", "OPTIMIZATION_ARCHITECTURE.txt", "COMPILER/ir.zig"]),
    "COMPILER/COMPILER_BUILD.txt": ("build_and_validation_guide", 3, ["FRONTEND_STATUS.txt", "IR_STATUS.txt"]),
    "TOOLS/ail_context.py": ("ai_context_retrieval_tool", 3, ["SYMBOLS.json"]),
    "TOOLS/ail_repair.py": ("ai_repair_orchestrator", 3, ["TOOLS/ail_context.py"]),
}

def make_index():
    entries = []
    for archive_name, _ in FILES:
        role, priority, dependencies = ROLE[archive_name]
        entries.append({
            "id": archive_name.lower().replace("/", ".").replace(".", "_"),
            "path": archive_name,
            "role": role,
            "load_priority": priority,
            "dependencies": dependencies,
        })
    return {
        "schema": "ail.ai-package-index.v1",
        "index_policy": "load_bootstrap_then_retrieve_task_relevant_files_and_dependencies",
        "paths_are_stable_ids": True,
        "entries": entries,
    }

def main():
    source_payloads = {}
    for archive_name, source_name in FILES:
        if source_name is None:
            continue
        source = ROOT / source_name
        if not source.is_file():
            raise SystemExit(f"Required package input missing: {source_name}")
        source_payloads[source_name] = source.read_bytes()

    symbol_sources = [
        (archive_name, source_payloads[source_name])
        for archive_name, source_name in FILES
        if source_name is not None and archive_name.lower().endswith(".ail")
    ]
    symbols_data = (json.dumps(
        build_symbol_index(symbol_sources), ensure_ascii=False, sort_keys=True, indent=2
    ) + "\n").encode("utf-8")

    payloads = []
    for archive_name, source_name in FILES:
        data = symbols_data if source_name is None else source_payloads[source_name]
        payloads.append((archive_name, data))

    index_data = (json.dumps(make_index(), ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode("utf-8")
    payloads.insert(1, ("INDEX.json", index_data))

    manifest = [
        "AIL_PACKAGE_MANIFEST_V1",
        "FILES=" + str(len(payloads) + 1),
        "HASH=SHA256",
    ]
    for name, data in payloads:
        manifest.append(f"{sha256(data).hexdigest()}  {name}")
    manifest_data = ("\n".join(manifest) + "\n").encode("utf-8")
    payloads.append(("MANIFEST.sha256.txt", manifest_data))

    OUT.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(OUT, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
        for name, data in payloads:
            info = ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = ZIP_DEFLATED
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            archive.writestr(info, data, compress_type=ZIP_DEFLATED, compresslevel=9)
    print(f"Created {OUT.relative_to(ROOT)} ({OUT.stat().st_size} bytes)")
    print(f"Packaged {len(payloads)} files with deterministic index and SHA-256 manifest")

if __name__ == "__main__":
    main()
