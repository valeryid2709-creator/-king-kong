from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "dist" / "AIL_AI_PACKAGE.zip"

FILES = [
    ("START_HERE.txt", "package/START_HERE.txt"),
    ("LANGUAGE_SPEC.txt", "docs/CORE_SPEC.md"),
    ("SYNTAX_DRAFT.txt", "docs/SYNTAX_DRAFT.md"),
    ("AI_RULES.txt", "AI_RULES.md"),
    ("ROADMAP.txt", "ROADMAP.md"),
    ("FRONTEND_STATUS.txt", "compiler/FRONTEND.md"),
    ("EXAMPLES/hello.ail", "examples/hello.ail"),
]

def main():
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(OUT, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
        for archive_name, source_name in FILES:
            source = ROOT / source_name
            if not source.is_file():
                raise SystemExit(f"Required package input missing: {source_name}")
            archive.write(source, archive_name)
    print(f"Created {OUT.relative_to(ROOT)} ({OUT.stat().st_size} bytes)")

if __name__ == "__main__":
    main()
