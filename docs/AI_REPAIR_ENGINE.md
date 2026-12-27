# AIL Autonomous Repair Engine

STATUS=IMPLEMENTED_EXPERIMENTAL
VALIDATION_CONFIG=ail.validation.v1
REQUEST=ail.repair-request.v1
PROPOSAL=ail.repair-proposal.v1
RESULT=ail.repair-result.v1

## Purpose

The repair engine closes the deterministic engineering loop around an AI model.
It does not call or impersonate a model. Instead it emits a compact machine-readable
repair request for the model, accepts a hash-bound proposal, applies it transactionally,
runs the project's configured checks, and rolls back if validation fails.

## Configure project checks

Create .ail-validation.json in the project root:

    {
      "schema": "ail.validation.v1",
      "steps": [
        {
          "id": "ail-tests",
          "argv": ["python3", "-m", "unittest", "discover", "-s", "tests"],
          "timeout_seconds": 120
        }
      ]
    }

Commands are argv arrays, never shell strings. Each step runs in the project root.
The first failed step stops the sequence. A step has a bounded timeout; output is
truncated to a fixed size in the machine result. Treat this config as trusted project
configuration because it explicitly selects programs to execute.

## Repair cycle

1. Run checks:

       python3 TOOLS/ail_repair.py check --root ./project

2. If checks fail, produce an AI repair request with diagnostics and relevant AIL
   function context:

       python3 TOOLS/ail_repair.py prepare --root ./project --output repair-request.json --max-tokens 4000

3. Give repair-request.json to the AI. The AI returns a proposal:

       {
         "schema": "ail.repair-proposal.v1",
         "patches": [
           {
             "path": "src/main.ail",
             "base_sha256": "<exact hash from a patch template>",
             "start_line": 1,
             "end_line": 4,
             "expected_range_sha256": "<exact range hash>",
             "replacement": "..."
           }
         ]
       }

   Hashes and ranges must be copied from current source-bound patch templates or
   derived from the exact source. Never guess them.

4. Apply and validate:

       python3 TOOLS/ail_repair.py apply --root ./project --proposal repair-proposal.json

The apply command preflights every patch before writing any file. Paths must remain
inside the project root; duplicate target paths, stale whole-file hashes, stale range
hashes, invalid ranges, and malformed proposals are rejected. Multiple target files
are staged and replaced. If a replacement write fails, already written files are
restored. If project validation fails, all changed files are rolled back and checks
are run again against the restored state.

## Guarantees and limits

- No shell is used to execute validation commands.
- Validation command arrays are explicit trusted configuration, not AI-supplied patches.
- Each validation step has a bounded timeout and output cap.
- Patches are hash-bound and path-confined.
- Validation failure causes rollback; a failed rollback is reported explicitly.
- The engine never claims a repair succeeded unless every configured step passes.
- It does not generate patches itself; the connected AI proposes them.
- Compiler integration depends on the project's validation config. This engine does
  not yet synthesize source-span diagnostics that the compiler does not emit.
- Token estimates remain approximate unless a target model tokenizer is configured.
