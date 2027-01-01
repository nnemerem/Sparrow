#!/usr/bin/env python3
"""Report and optionally gate the reviewed hosted Storage configuration."""

from __future__ import annotations

import argparse
import csv
import os
from pathlib import Path
import re
import subprocess

EXPECTED_BUCKETS = {
    "avatars": (True, 5242880, {"image/jpeg", "image/png", "image/webp"}),
    "posts": (False, 52428800, {"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"}),
    "reels": (False, 104857600, {"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"}),
    "stories": (False, 52428800, {"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"}),
    "chat": (False, 26214400, {"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"}),
}
EXPECTED_POLICIES = {
    "Sparrow media read": ("SELECT", {"anon", "authenticated"}),
    "Sparrow media owner staging read": ("SELECT", {"authenticated"}),
    "Sparrow media owner upload": ("INSERT", {"authenticated"}),
    "Sparrow media owner delete": ("DELETE", {"authenticated"}),
}


def run_query(sql: str, stem: str, ref: str) -> list[dict[str, str]]:
    command = [
        "supabase", "db", "query", sql, "--read-only",
        f"--remote={ref}", "--agent=no", "--output", "csv",
    ]
    with open(f"{stem}.csv", "wb") as output, open(f"{stem}-error.log", "wb") as error:
        result = subprocess.run(command, stdout=output, stderr=error, check=False)
    if result.returncode:
        raise RuntimeError(f"Storage query failed: {stem}; see the sanitized error artifact")
    with open(f"{stem}.csv", newline="") as handle:
        return list(csv.DictReader(handle))


def postgres_array(value: str) -> set[str]:
    stripped = value.strip()
    if stripped in ("", "NULL"):
        return set()
    if not (stripped.startswith("{") and stripped.endswith("}")):
        raise ValueError("Invalid PostgreSQL array in Storage report")
    inner = stripped[1:-1]
    if not inner:
        return set()
    return {item.strip().strip('"').replace('""', '"') for item in inner.split(",")}


def main() -> None:
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--require-configured", action="store_true")
    mode.add_argument(
        "--allow-empty",
        action="store_true",
        help="Accept the reviewed pre-media zero-bucket state, or the exact configured state",
    )
    args = parser.parse_args()
    ref = os.environ.get("SUPABASE_ID", "").strip()
    if not re.fullmatch(r"[a-z]{20}", ref) or not os.environ.get("SUPABASE_ACCESS_TOKEN", "").strip():
        raise SystemExit("::error::Valid hosted CLI configuration is required; values are hidden")

    try:
        buckets = run_query(
            "SELECT id, public, file_size_limit, allowed_mime_types FROM storage.buckets ORDER BY id",
            "storage-status",
            ref,
        )
        policies = run_query(
            "SELECT policyname, cmd, roles FROM pg_policies "
            "WHERE schemaname = 'storage' AND tablename = 'objects' ORDER BY policyname",
            "storage-policies",
            ref,
        )
        rls = run_query(
            "SELECT c.relrowsecurity AS enabled FROM pg_class c "
            "JOIN pg_namespace n ON n.oid = c.relnamespace "
            "WHERE n.nspname = 'storage' AND c.relname = 'objects'",
            "storage-rls",
            ref,
        )
        object_rows = run_query(
            "SELECT count(*) AS count FROM storage.objects",
            "storage-objects",
            ref,
        )
        if len(object_rows) != 1:
            raise ValueError("Storage object count is incomplete")
        object_count = int(object_rows[0]["count"])
        actual_buckets = {
            row["id"]: (
                row["public"].strip().lower() == "true",
                int(row["file_size_limit"]),
                postgres_array(row["allowed_mime_types"]),
            )
            for row in buckets
        }
        actual_policies = {}
        for row in policies:
            name = row["policyname"]
            if name in actual_policies:
                raise ValueError("Duplicate Storage policy in inventory")
            actual_policies[name] = (row["cmd"], postgres_array(row["roles"]))
        bucket_ids = [row["id"] for row in buckets]
        if len(bucket_ids) != len(set(bucket_ids)):
            raise ValueError("Duplicate Storage bucket in inventory")
        problems = []
        empty_pre_media = args.allow_empty and not actual_buckets and not actual_policies
        if not empty_pre_media:
            if actual_buckets != EXPECTED_BUCKETS:
                for name in sorted(set(EXPECTED_BUCKETS) | set(actual_buckets)):
                    if actual_buckets.get(name) != EXPECTED_BUCKETS.get(name):
                        problems.append(f"bucket configuration differs: {name}")
            if actual_policies != EXPECTED_POLICIES:
                for name in sorted(set(EXPECTED_POLICIES) | set(actual_policies)):
                    if actual_policies.get(name) != EXPECTED_POLICIES.get(name):
                        problems.append(f"policy configuration differs: {name}")
        # Both gated paths start from zero objects. The apply path must not let
        # the acceptance test mistake pre-existing user objects for its fixtures;
        # disposal must not delete an account whose media may still be referenced.
        if (args.require_configured or args.allow_empty) and object_count:
            problems.append(f"storage.objects contains {object_count} row(s)")
        if len(rls) != 1 or rls[0]["enabled"].strip().lower() != "true":
            problems.append("storage.objects RLS is not enabled")

        lines = [
            f"Storage buckets: {len(actual_buckets)}; objects: {object_count}; policies: {len(actual_policies)}; RLS enabled: "
            f"{len(rls) == 1 and rls[0]['enabled'].strip().lower() == 'true'}.",
            "Bucket visibility: " + ", ".join(
                f"{name}={'public' if values[0] else 'private'}" for name, values in sorted(actual_buckets.items())
            ),
        ]
        gate = args.require_configured or args.allow_empty
        if problems:
            lines.extend("Configuration problem: " + problem for problem in problems)
        elif empty_pre_media:
            lines.append("Reviewed empty pre-media Storage state passed for disposal; no buckets or objects are present.")
        else:
            lines.append("Reviewed Storage bucket, MIME/size, policy, and RLS configuration passed.")
        for line in lines:
            print(("::error::" if gate and problems else "::notice::") + line)
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary:
            with open(summary, "a") as handle:
                handle.write("\n### Hosted Storage configuration\n\n```text\n" + "\n".join(lines) + "\n```\n")
        if gate and problems:
            raise SystemExit(1)
        if problems:
            print("::warning::Storage configuration is not yet applied or differs from review; see the lines above.")
    except (OSError, ValueError, KeyError, csv.Error, RuntimeError) as error:
        raise SystemExit(f"::error::Storage configuration report failed: {error}")


if __name__ == "__main__":
    main()
