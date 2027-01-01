#!/usr/bin/env python3
"""Validate a structured Supabase dry-run against the reviewed migration set.

The apply mode additionally requires an empty application/Auth/Storage inventory,
apart from the exact fixed monetization-catalog rows. Pending migrations may not
overwrite a pre-existing Storage bucket configuration without separate review.
No credential or application-row values are printed.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
from pathlib import Path
import re
import sys


VERSION = re.compile(r"([0-9]+)_.*\.sql\Z")
FIXED_CONFIG_COUNTS = {"public.monetization_catalog": 22}


def rows(path: Path) -> list[dict[str, str]]:
    with path.open(newline="") as handle:
        return list(csv.DictReader(handle))


def version_lines(path: Path) -> list[str]:
    return [line.strip() for line in path.read_text().splitlines() if line.strip()]


def version_of(filename: str) -> str:
    match = VERSION.fullmatch(filename)
    if not match:
        raise ValueError(f"Invalid migration filename: {filename}")
    return match.group(1)


def load_plan(path: Path) -> dict:
    lines = [line for line in path.read_text(errors="replace").splitlines() if line.strip()]
    if len(lines) != 1:
        raise ValueError("Expected exactly one structured CLI result; raw output was not trusted.")
    payload = json.loads(lines[0])
    if not isinstance(payload, dict) or payload.get("_tag") == "Error":
        raise ValueError("The CLI did not return a successful structured plan.")
    return payload


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--history", type=Path, required=True)
    parser.add_argument("--counts", type=Path, required=True)
    parser.add_argument("--storage-counts", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--reviewed-pending", type=Path, required=True)
    parser.add_argument("--migrations-dir", type=Path, default=Path("supabase/migrations"))
    parser.add_argument("--mode", choices=("review", "apply", "apply-result"), default="review")
    parser.add_argument("--previous-plan", type=Path)
    parser.add_argument("--previous-history", type=Path)
    args = parser.parse_args()

    try:
        plan = load_plan(args.plan)
        local_files = sorted(
            (path.name for path in args.migrations_dir.glob("*.sql")),
            key=version_of,
        )
        local_versions = [version_of(name) for name in local_files]
        if len(local_versions) != len(set(local_versions)):
            raise ValueError("Duplicate local migration versions.")
        history_rows = rows(args.history)
        remote_versions = [row["version"] for row in history_rows]
        if len(remote_versions) != len(set(remote_versions)):
            raise ValueError("Duplicate remote migration versions.")
        remote_set = set(remote_versions)
        local_set = set(local_versions)
        remote_only = sorted(remote_set - local_set)
        if remote_only:
            raise ValueError(f"Remote-only migration versions require review: {', '.join(remote_only)}")

        baseline = version_lines(args.baseline)
        reviewed_pending = version_lines(args.reviewed_pending)
        if remote_versions == sorted(local_versions):
            expected_pending: list[str] = []
            state = "complete"
        elif remote_versions == sorted(baseline):
            expected_pending = reviewed_pending
            state = "reviewed-baseline"
        else:
            raise ValueError("Remote history is neither the reviewed baseline nor the complete reviewed set; no apply is allowed.")

        expected_versions = [version_of(name) for name in expected_pending]
        actual_pending = [version for version in local_versions if version not in remote_set]
        if actual_pending != expected_versions:
            raise ValueError(
                "Pending versions differ from the reviewed allowlist: "
                + ", ".join(actual_pending)
            )

        migrations = plan.get("migrations")
        if not isinstance(migrations, list) or any(not isinstance(name, str) for name in migrations):
            raise ValueError("The structured plan has no valid migrations list.")
        if migrations != expected_pending:
            raise ValueError("The CLI plan differs from the exact reviewed filename allowlist.")
        expected_dry_run = args.mode != "apply-result"
        if plan.get("dryRun") is not expected_dry_run:
            raise ValueError("The structured result has the wrong dryRun value for this gate.")
        if plan.get("seeds") != [] or plan.get("roles") != []:
            raise ValueError("Seeds and custom roles are forbidden.")
        expected_up_to_date = not expected_pending
        if plan.get("upToDate") is not expected_up_to_date:
            raise ValueError("The CLI upToDate flag is inconsistent with the reviewed plan.")

        if args.previous_plan and args.mode != "apply-result":
            previous = load_plan(args.previous_plan)
            if previous.get("migrations") != migrations:
                raise ValueError("The fresh apply plan changed after review; apply is forbidden.")
        if args.previous_history and args.mode != "apply-result":
            previous_versions = [row["version"] for row in rows(args.previous_history)]
            if previous_versions != remote_versions:
                raise ValueError("Remote history changed after review; apply is forbidden.")

        blocking: dict[str, int] = {}
        counts = {row["relation"]: int(row["row_count"]) for row in rows(args.counts)}
        for relation, count in counts.items():
            if count and FIXED_CONFIG_COUNTS.get(relation) != count:
                blocking[relation] = count
        storage_rows = rows(args.storage_counts)
        if len(storage_rows) != 1:
            raise ValueError("Storage counts are incomplete.")
        bucket_count = int(storage_rows[0]["bucket_count"])
        object_count = int(storage_rows[0]["object_count"])
        if object_count:
            blocking["storage.objects"] = object_count
        if args.mode == "apply" and expected_pending and bucket_count:
            blocking["storage.buckets"] = bucket_count

        if args.mode == "apply" and expected_pending and blocking:
            raise ValueError(
                "Existing data/Storage configuration requires explicit review before these data-moving migrations: "
                + ", ".join(f"{key}={value}" for key, value in sorted(blocking.items()))
            )

        message = (
            f"Approved {state} plan: {len(migrations)} pending migration(s); "
            f"remote history {len(remote_versions)} row(s); seeds/roles none."
        )
        if blocking:
            message += " Existing data is reported and blocks a non-empty apply."
        elif expected_pending:
            message += " Exact data gate passed for apply."
        print("::notice::" + message)
        print("Reviewed plan: " + (", ".join(migrations) if migrations else "none (already complete)"))
        summary_path = os.environ.get("GITHUB_STEP_SUMMARY", "")
        summary = Path(summary_path) if summary_path else None
        if summary:
            with summary.open("a") as handle:
                handle.write("\n### Reviewed migration gate\n\n" + message + "\n\n")
                handle.write("```text\n" + "\n".join(migrations) + "\n```\n")
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"::error::Migration gate rejected the run: {error}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
