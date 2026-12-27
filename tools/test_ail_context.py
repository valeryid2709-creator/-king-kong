import json
import tempfile
import unittest
import zipfile
from pathlib import Path

from ail_context import (
    apply_targeted_patch,
    build_project_index,
    build_symbol_index,
    create_patch_template,
    retrieve_context,
    retrieve_project_context,
    scan_ail,
)


class AILContextTests(unittest.TestCase):
    def make_archive(self, path: Path, source: bytes) -> dict:
        index = build_symbol_index([("EXAMPLES/demo.ail", source)])
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("EXAMPLES/demo.ail", source)
            archive.writestr("SYMBOLS.json", json.dumps(index, sort_keys=True))
        return index

    def test_scans_signatures_and_ignores_fake_declarations_in_strings_and_comments(self):
        source = (
            b'project "demo"\n'
            b'// fn fake() { }\n'
            b'fn helper(value: number) -> number { return value }\n'
            b'fn main() { print("fn not_a_function() {}"); helper(2) }\n'
        )
        file_record, symbols = scan_ail("EXAMPLES/demo.ail", source)
        self.assertEqual(file_record["symbol_count"], 2)
        self.assertEqual(symbols[0]["signature"], "fn helper(value: number) -> number")
        self.assertEqual(symbols[1]["calls"], ["helper"])
        self.assertEqual(symbols[0]["byte_start"], source.index(b"fn helper"))

    def test_retrieval_adds_call_dependencies_and_respects_budget(self):
        source = (
            b'fn helper(value: number) -> number { return value }\n'
            b'fn calculate() -> number { return helper(7) }\n'
            b'fn unrelated() { print("skip") }\n'
        )
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "package.zip"
            self.make_archive(archive, source)
            result = retrieve_context(str(archive), "calculate", 200)
            self.assertEqual([item["role"] for item in result["items"]], ["match", "dependency"])
            self.assertIn("helper(7)", result["items"][0]["source"])
            self.assertLessEqual(result["estimated_tokens"], 200)
            tiny = retrieve_context(str(archive), "calculate", 1)
            self.assertEqual(tiny["items"], [])
            self.assertTrue(tiny["omitted_due_to_budget"])

    def test_stale_archive_index_is_rejected(self):
        source = b"fn main() { print(1) }\n"
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "package.zip"
            index = self.make_archive(archive, source)
            with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as output:
                output.writestr("EXAMPLES/demo.ail", b"fn main() { print(2) }\n")
                output.writestr("SYMBOLS.json", json.dumps(index, sort_keys=True))
            with self.assertRaisesRegex(ValueError, "stale symbol index"):
                retrieve_context(str(archive), "main")

    def test_project_index_build_query_and_stale_detection(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "src").mkdir()
            (root / "node_modules" / "ignored").mkdir(parents=True)
            helper = b"fn helper(value: number) -> number { return value }\n"
            main = b"fn main() -> number { return helper(3) }\n"
            (root / "src" / "helper.ail").write_bytes(helper)
            (root / "src" / "main.ail").write_bytes(main)
            (root / "node_modules" / "ignored" / "ignored.ail").write_text("fn ignored() {}\n")
            index_path = root / ".ail-index.json"
            index = build_project_index(str(root), str(index_path))
            self.assertEqual(len(index["source_files"]), 2)
            result = retrieve_project_context(str(root), str(index_path), "main", 200)
            self.assertEqual([item["role"] for item in result["items"]], ["match", "dependency"])
            (root / "src" / "main.ail").write_bytes(b"fn main() -> number { return 4 }\n")
            with self.assertRaisesRegex(ValueError, "stale symbol index"):
                retrieve_project_context(str(root), str(index_path), "main", 200)

    def test_targeted_patch_is_hash_bound_and_atomic(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "demo.ail"
            source.write_text('project "demo"\nfn main() { print(1) }\n', encoding="utf-8")
            patch = create_patch_template(str(root), "demo.ail", 2, 2)
            patch["replacement"] = "fn main() { print(2) }\n"
            patch_path = root / "patch.json"
            patch_path.write_text(json.dumps(patch), encoding="utf-8")
            result = apply_targeted_patch(str(root), str(patch_path), dry_run=True)
            self.assertTrue(result["dry_run"])
            self.assertIn("print(1)", source.read_text(encoding="utf-8"))
            result = apply_targeted_patch(str(root), str(patch_path))
            self.assertFalse(result["dry_run"])
            self.assertIn("print(2)", source.read_text(encoding="utf-8"))
            with self.assertRaisesRegex(ValueError, "stale patch"):
                apply_targeted_patch(str(root), str(patch_path))

    def test_empty_and_unsafe_inputs_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "unsafe source path"):
            build_symbol_index([("../escape.ail", b"fn main() {}")])
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / "package.zip"
            self.make_archive(archive, b"fn main() {}")
            with self.assertRaisesRegex(ValueError, "query must not be empty"):
                retrieve_context(str(archive), "  ")
            with self.assertRaisesRegex(ValueError, "unsafe project path"):
                create_patch_template(directory, "../outside.ail", 1, 1)


if __name__ == "__main__":
    unittest.main()
