from hashlib import sha256
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "dist" / "AIL_AI_PACKAGE.zip"
FILES = [
    ("AI_BOOT.txt", "package/AI_BOOT.txt"),
    ("START_HERE.txt", "package/START_HERE.txt"),
    ("LANGUAGE_SPEC.txt", "docs/CORE_SPEC.md"),
    ("SYNTAX_DRAFT.txt", "docs/SYNTAX_DRAFT.md"),
    ("AI_RULES.txt", "AI_RULES.md"),
    ("ROADMAP.txt", "ROADMAP.md"),
    ("FRONTEND_STATUS.txt", "compiler/FRONTEND.md"),
    ("DIAGNOSTICS.txt", "docs/DIAGNOSTICS.md"),
    ("EXAMPLES/hello.ail", "examples/hello.ail"),
    ("COMPILER/lexer.zig", "compiler/lexer.zig"),
    ("COMPILER/parser.zig", "compiler/parser.zig"),
    ("COMPILER/expression.zig", "compiler/expression.zig"),
    ("COMPILER/statements.zig", "compiler/statements.zig"),
    ("COMPILER/symbols.zig", "compiler/symbols.zig"),
    ("COMPILER/typecheck.zig", "compiler/typecheck.zig"),
    ("COMPILER/diagnostic.zig", "compiler/diagnostic.zig"),
    ("COMPILER/function_calls.zig", "compiler/function_calls.zig"),
    ("COMPILER/frontend.zig", "compiler/frontend.zig"),
    ("COMPILER/COMPILER_BUILD.txt", "package/COMPILER_BUILD.txt"),
]

def main():
    payloads = []
    for archive_name, source_name in FILES:
        source = ROOT / source_name
        if not source.is_file():
            raise SystemExit(f"Required package input missing: {source_name}")
        payloads.append((archive_name, source.read_bytes()))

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
    print(f"Packaged {len(payloads)} files with SHA-256 manifest")

if __name__ == "__main__":
    main()
