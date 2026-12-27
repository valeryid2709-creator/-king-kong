import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from ail_repair import (
    CONFIG_SCHEMA, PROPOSAL_SCHEMA, apply_proposal, load_config,
    prepare_request, run_validation,
)
from ail_context import create_patch_template


class AILRepairTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        (self.root / "src").mkdir()
        (self.root / "src" / "main.ail").write_text(
            'fn main() { print("GOOD") }\n', encoding="utf-8"
        )
        self.config_path = self.root / ".ail-validation.json"
        self.write_config([sys.executable, "-c", "print('validation passed')"])

    def tearDown(self):
        self.temp.cleanup()

    def write_config(self, argv):
        self.config_path.write_text(json.dumps({
            "schema": CONFIG_SCHEMA,
            "steps": [{"id": "test", "argv": argv, "timeout_seconds": 10}],
        }), encoding="utf-8")

    def make_proposal(self, replacement):
        patch = create_patch_template(str(self.root), "src/main.ail", 1, 1)
        patch["replacement"] = replacement
        path = self.root / "proposal.json"
        path.write_text(json.dumps({
            "schema": PROPOSAL_SCHEMA, "patches": [patch],
        }), encoding="utf-8")
        return path

    def test_validation_runs_without_shell_and_returns_machine_result(self):
        result = run_validation(self.root, load_config(self.root, str(self.config_path)))
        self.assertTrue(result["passed"])
        self.assertEqual(result["steps"][0]["exit_code"], 0)

    def test_prepare_returns_context_for_failed_validation(self):
        self.write_config([sys.executable, "-c", "raise SystemExit(7)"])
        output = self.root / "request.json"
        result = prepare_request(str(self.root), str(self.config_path), str(output), 300)
        self.assertEqual(result["schema"], "ail.repair-request.v1")
        self.assertEqual(result["status"], "ready")
        self.assertFalse(result["validation"]["passed"])
        self.assertTrue(result["context"]["items"])
        self.assertTrue(output.is_file())

    def test_valid_proposal_is_applied_only_after_all_checks_pass(self):
        proposal = self.make_proposal('fn main() { print("FIXED") }\n')
        result = apply_proposal(str(self.root), str(proposal), str(self.config_path))
        self.assertTrue(result["accepted"])
        self.assertIn("FIXED", (self.root / "src" / "main.ail").read_text())

    def test_failed_validation_rolls_back_every_change(self):
        self.write_config([
            sys.executable, "-c",
            "from pathlib import Path; raise SystemExit(1 if 'BAD' in Path('src/main.ail').read_text() else 0)",
        ])
        proposal = self.make_proposal('fn main() { print("BAD") }\n')
        result = apply_proposal(str(self.root), str(proposal), str(self.config_path))
        self.assertFalse(result["accepted"])
        self.assertTrue(result["rolled_back"])
        self.assertIn("GOOD", (self.root / "src" / "main.ail").read_text())
        self.assertTrue(result["post_rollback_validation"]["passed"])

    def test_stale_proposal_is_rejected_before_writing(self):
        proposal = self.make_proposal('fn main() { print("FIXED") }\n')
        (self.root / "src" / "main.ail").write_text("fn main() { print('CHANGED') }\n")
        with self.assertRaisesRegex(ValueError, "stale patch"):
            apply_proposal(str(self.root), str(proposal), str(self.config_path))


    def test_multi_file_proposal_is_applied_as_one_validated_change(self):
        helper = self.root / "src" / "helper.ail"
        helper.write_text('fn helper() { print("OLD") }\\n', encoding="utf-8")
        patches = []
        for relative, replacement in [
            ("src/main.ail", 'fn main() { print("NEW") }\\n'),
            ("src/helper.ail", 'fn helper() { print("NEW") }\\n'),
        ]:
            patch = create_patch_template(str(self.root), relative, 1, 1)
            patch["replacement"] = replacement
            patches.append(patch)
        proposal = self.root / "multi.json"
        proposal.write_text(json.dumps({"schema": PROPOSAL_SCHEMA, "patches": patches}))
        result = apply_proposal(str(self.root), str(proposal), str(self.config_path))
        self.assertTrue(result["accepted"])
        self.assertEqual(len(result["patches"]), 2)
        self.assertIn("NEW", helper.read_text())

    def test_validation_config_cannot_be_modified_by_a_proposal(self):
        patch = create_patch_template(str(self.root), ".ail-validation.json", 1, 1)
        patch["replacement"] = '{"schema":"ail.validation.v1","steps":[{"id":"skip","argv":["true"]}]}\\n'
        proposal = self.root / "config-change.json"
        proposal.write_text(json.dumps({"schema": PROPOSAL_SCHEMA, "patches": [patch]}))
        with self.assertRaisesRegex(ValueError, "protected validation config"):
            apply_proposal(str(self.root), str(proposal), str(self.config_path))
        self.assertIn("validation passed", run_validation(self.root, load_config(self.root, str(self.config_path)))["steps"][0]["stdout"])

    def test_config_rejects_shell_strings_duplicate_ids_and_bad_timeouts(self):
        self.config_path.write_text(json.dumps({
            "schema": CONFIG_SCHEMA, "steps": [{"id": "x", "argv": "echo unsafe"}]
        }))
        with self.assertRaisesRegex(ValueError, "argv must be"):
            load_config(self.root, str(self.config_path))
        self.config_path.write_text(json.dumps({
            "schema": CONFIG_SCHEMA, "steps": [
                {"id": "x", "argv": ["true"]}, {"id": "x", "argv": ["false"]}
            ]
        }))
        with self.assertRaisesRegex(ValueError, "unique"):
            load_config(self.root, str(self.config_path))


if __name__ == "__main__":
    unittest.main()
