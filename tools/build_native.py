#!/usr/bin/env python3
"""Build a native executable from an AIL source file through the C99 backend."""

from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]


def main() -> int:
    parser = argparse.ArgumentParser(description="Compile an AIL program to a native executable")
    parser.add_argument("source", type=pathlib.Path, help="Input .ail file")
    parser.add_argument("-o", "--output", type=pathlib.Path, default=pathlib.Path("a.out"))
    parser.add_argument("--zig", default="zig", help="Zig 0.14.1 compiler executable")
    parser.add_argument("--cc", default="cc", help="C99 compiler executable")
    args = parser.parse_args()

    source = args.source.resolve()
    output = args.output.resolve()
    if not source.is_file():
        parser.error(f"source file does not exist: {source}")
    if source == output:
        parser.error("output path must not overwrite the AIL source file")
    try:
        zig_version = subprocess.check_output([args.zig, "version"], text=True).strip()
    except (OSError, subprocess.CalledProcessError) as exc:
        parser.error(f"cannot execute Zig compiler: {exc}")
    if zig_version != "0.14.1":
        parser.error(f"AIL currently requires Zig 0.14.1, found {zig_version}")

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="ail-build-") as temp_dir:
        temp = pathlib.Path(temp_dir)
        ailc = temp / ("ailc.exe" if os.name == "nt" else "ailc")
        generated_c = temp / "program.c"

        subprocess.run(
            [
                args.zig,
                "build-exe",
                "compiler/main.zig",
                "-O",
                "ReleaseFast",
                f"-femit-bin={ailc}",
            ],
            cwd=ROOT,
            check=True,
        )
        subprocess.run([str(ailc), str(source), str(generated_c)], cwd=ROOT, check=True)

        c_text = generated_c.read_text(encoding="utf-8")
        if "ail_fn_main(void)" not in c_text:
            raise SystemExit("AIL native build requires a zero-argument fn main()")
        generated_c.write_text(
            c_text + "\nint main(void) { (void)ail_fn_main(); return 0; }\n",
            encoding="utf-8",
        )
        subprocess.run(
            [args.cc, "-std=c99", "-O2", str(generated_c), "-o", str(output)],
            cwd=ROOT,
            check=True,
        )

    print(f"Built native executable: {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
