#!/usr/bin/env python3
"""Read-only hosted Supabase schema/history/exact-count inventory for CI.

Only metadata and COUNT(*) results are written. Application rows, Auth identities,
Storage object names, and credential values are never selected or printed.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
from pathlib import Path
import re
import subprocess
import sys


IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
FIXED_CONFIG_COUNTS = {"public.monetization_catalog": 22}


def read_csv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="") as handle:
        return list(csv.DictReader(handle))


def run_query(sql: str, stem: str, ref: str) -> None:
    command = [
        "supabase",
        "db",
        "query",
        sql,
        "--read-only",
        f"--remote={ref}",
        "--agent=no",
        "--output",
        "csv",
    ]
    with open(f"{stem}.csv", "wb") as output, open(f"{stem}-error.log", "wb") as error:
        result = subprocess.run(command, stdout=output, stderr=error, check=False)
    if result.returncode:
        print(f"::error::Read-only hosted query failed; see sanitized {stem}-error.log.")
        raise SystemExit(result.returncode)


def production_gate_status(args: argparse.Namespace, names: list[str], tables: list[dict[str, str]], grants: list[dict[str, str]], history: list[dict[str, str]]) -> list[str]:
    """Return a concise hosted grant-gate result, or reject completed-state drift."""
    if not args.production_grants:
        return []
    local_versions = sorted(
        match.group(1)
        for path in args.migrations_dir.glob("*.sql")
        if (match := re.fullmatch(r"([0-9]+)_.*\.sql", path.name))
    )
    remote_versions = [row["version"] for row in history]
    if remote_versions != local_versions:
        return [
            f"Production RLS/SELECT gate deferred: hosted history {len(remote_versions)} "
            f"does not equal the complete local set {len(local_versions)}."
        ]

    try:
        expected = json.loads(args.production_grants.read_text())
        expected_tables = expected["tables"]
        expected_rls = set(expected["rls_enabled"])
        expected_select = expected["select"]
        roles = ("PUBLIC", "anon", "authenticated", "service_role")
        if (
            not isinstance(expected_tables, list)
            or any(not isinstance(name, str) for name in expected_tables)
            or len(expected_tables) != len(set(expected_tables))
            or expected_rls != set(expected_tables)
            or not isinstance(expected_select, dict)
            or any(
                not isinstance(expected_select.get(role), list)
                or any(not isinstance(name, str) for name in expected_select[role])
                for role in roles
            )
        ):
            raise ValueError("invalid reviewed table/RLS/SELECT structure")
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
        raise SystemExit(f"::error::Reviewed production grant file is invalid: {error}")

    problems = []
    actual_tables = set(names)
    reviewed_tables = set(expected_tables)
    if actual_tables != reviewed_tables:
        problems.append(
            f"tables missing={sorted(reviewed_tables - actual_tables)} "
            f"unexpected={sorted(actual_tables - reviewed_tables)}"
        )
    actual_rls = {
        row["table_name"] for row in tables if row["rls_enabled"].strip().lower() == "true"
    }
    if actual_rls != reviewed_tables:
        problems.append(f"RLS missing={sorted(reviewed_tables - actual_rls)}")
    for role in roles:
        reviewed = set(expected_select[role])
        actual = {
            row["table_name"]
            for row in grants
            if row["grantee"] == role and row["privilege_type"] == "SELECT"
        }
        if actual != reviewed:
            problems.append(
                f"{role} SELECT missing={sorted(reviewed - actual)} "
                f"unexpected={sorted(actual - reviewed)}"
            )
    if problems:
        raise SystemExit("::error::Production RLS/SELECT gate rejected hosted state: " + "; ".join(problems))
    counts = ", ".join(f"{role}={len(expected_select[role])}" for role in roles)
    return [f"Production RLS/SELECT gate passed: tables={len(reviewed_tables)}, RLS={len(actual_rls)}, {counts}."]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", default="remote")
    parser.add_argument("--project-ref", default=os.environ.get("SUPABASE_ID", ""))
    parser.add_argument("--production-grants", type=Path)
    parser.add_argument("--migrations-dir", type=Path, default=Path("supabase/migrations"))
    args = parser.parse_args()
    ref = args.project_ref.strip()
    if not re.fullmatch(r"[a-z]{20}", ref):
        raise SystemExit("::error::A valid SUPABASE_ID is required; its value is hidden.")
    if not os.environ.get("SUPABASE_ACCESS_TOKEN", "").strip():
        raise SystemExit("::error::SUPABASE_ACCESS_TOKEN is required; its value is hidden.")

    prefix = args.prefix
    if not re.fullmatch(r"[A-Za-z0-9_-]+", prefix):
        raise SystemExit("::error::Invalid audit prefix.")
    run_query(
        "SELECT c.relname AS table_name, c.relrowsecurity AS rls_enabled "
        "FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        "WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') ORDER BY c.relname",
        f"{prefix}-tables",
        ref,
    )
    tables = read_csv(Path(f"{prefix}-tables.csv"))
    names = [row["table_name"] for row in tables]
    if len(names) != len(set(names)) or any(not IDENTIFIER.fullmatch(name) for name in names):
        raise SystemExit("::error::Unexpected public table identifier; manual review required.")

    run_query(
        "SELECT c.relname AS table_name, "
        "CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE a.grantee::regrole::text END AS grantee, "
        "a.privilege_type FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        "CROSS JOIN LATERAL aclexplode(COALESCE(c.relacl, acldefault('r', c.relowner))) AS a "
        "WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') "
        "ORDER BY c.relname, grantee, a.privilege_type",
        f"{prefix}-grants",
        ref,
    )
    run_query(
        "SELECT version, "
        "md5(COALESCE(array_to_string(statements, E'\\n'), '')) AS statements_md5 "
        "FROM supabase_migrations.schema_migrations ORDER BY version",
        f"{prefix}-history",
        ref,
    )
    run_query(
        "SELECT p.oid::regprocedure::text AS signature, p.prosecdef AS security_definer, "
        "COALESCE(array_to_string(p.proconfig, ','), '') AS settings, "
        "COALESCE(p.proacl::text, '') AS acl "
        "FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace "
        "WHERE n.nspname = 'public' ORDER BY signature",
        f"{prefix}-routines",
        ref,
    )
    run_query(
        "SELECT e.extname, n.nspname AS schema_name "
        "FROM pg_catalog.pg_extension e "
        "JOIN pg_catalog.pg_namespace n ON n.oid = e.extnamespace "
        "WHERE e.extname IN ('uuid-ossp', 'pgcrypto') ORDER BY e.extname",
        f"{prefix}-uuid-extensions",
        ref,
    )
    run_query(
        "SELECT n.nspname AS schema_name, p.proname AS function_name, "
        "pg_catalog.pg_get_function_identity_arguments(p.oid) AS arguments "
        "FROM pg_catalog.pg_proc p "
        "JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace "
        "WHERE p.proname IN ('uuid_generate_v4', 'gen_random_uuid') "
        "ORDER BY schema_name, function_name, arguments",
        f"{prefix}-uuid-functions",
        ref,
    )
    run_query(
        "SELECT c.relname AS table_name, a.attname AS column_name, "
        "pg_catalog.format_type(a.atttypid, a.atttypmod) AS data_type, "
        "COALESCE(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '') AS default_expression "
        "FROM pg_catalog.pg_class c "
        "JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace "
        "JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid "
        "LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = c.oid AND d.adnum = a.attnum "
        "WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') "
        "AND a.attnum > 0 AND NOT a.attisdropped "
        "AND (a.attname = 'id' OR COALESCE(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '') "
        "ILIKE '%uuid_generate_v4%') ORDER BY c.relname, a.attname",
        f"{prefix}-uuid-defaults",
        ref,
    )
    run_query(
        "SELECT schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check "
        "FROM pg_policies WHERE schemaname = 'public' ORDER BY tablename, policyname",
        f"{prefix}-policies",
        ref,
    )

    relations = [f"public.{name}" for name in names] + ["auth.users"]
    selects = []
    for relation in relations:
        schema, table = relation.split(".")
        if not IDENTIFIER.fullmatch(schema) or not IDENTIFIER.fullmatch(table):
            raise SystemExit("::error::Unsafe relation in count inventory.")
        literal = relation.replace("'", "''")
        selects.append(
            f"SELECT '{literal}' AS relation, "
            f"(SELECT count(*) FROM {schema}.{table}) AS row_count"
        )
    run_query("\nUNION ALL\n".join(selects) + "\nORDER BY relation", f"{prefix}-counts", ref)
    run_query(
        "SELECT (SELECT count(*) FROM storage.buckets) AS bucket_count, "
        "(SELECT count(*) FROM storage.objects) AS object_count",
        f"{prefix}-storage-counts",
        ref,
    )
    run_query(
        "SELECT id, name, public, file_size_limit, allowed_mime_types "
        "FROM storage.buckets ORDER BY id",
        f"{prefix}-storage-buckets",
        ref,
    )
    run_query(
        "SELECT policyname, cmd, roles FROM pg_policies "
        "WHERE schemaname = 'storage' AND tablename = 'objects' ORDER BY policyname",
        f"{prefix}-storage-policies",
        ref,
    )
    run_query(
        "SELECT c.relrowsecurity AS enabled FROM pg_class c "
        "JOIN pg_namespace n ON n.oid = c.relnamespace "
        "WHERE n.nspname = 'storage' AND c.relname = 'objects'",
        f"{prefix}-storage-rls",
        ref,
    )

    counts = {row["relation"]: int(row["row_count"]) for row in read_csv(Path(f"{prefix}-counts.csv"))}
    missing_counts = set(relations) - counts.keys()
    if missing_counts:
        raise SystemExit("::error::The exact-count inventory was incomplete; apply is forbidden.")
    storage_rows = read_csv(Path(f"{prefix}-storage-counts.csv"))
    if len(storage_rows) != 1:
        raise SystemExit("::error::Storage count inventory was incomplete; apply is forbidden.")
    bucket_count = int(storage_rows[0]["bucket_count"])
    object_count = int(storage_rows[0]["object_count"])
    bucket_rows = read_csv(Path(f"{prefix}-storage-buckets.csv"))
    if len(bucket_rows) != bucket_count:
        raise SystemExit("::error::Storage bucket inventory was incomplete; manual review is required.")
    bucket_visibility = ", ".join(
        f"{row['id']}={'public' if row['public'].strip().lower() == 'true' else 'private'}"
        for row in bucket_rows
    ) or "none"

    blocking = {
        relation: count
        for relation, count in counts.items()
        if count and FIXED_CONFIG_COUNTS.get(relation) != count
    }
    if object_count:
        blocking["storage.objects"] = object_count
    data_present = bool(blocking)

    grants = read_csv(Path(f"{prefix}-grants.csv"))
    history = read_csv(Path(f"{prefix}-history.csv"))
    rls_enabled = sum(row["rls_enabled"].strip().lower() == "true" for row in tables)
    production_status = production_gate_status(args, names, tables, grants, history)
    lines = production_status + [
        f"Hosted public tables: {len(names)}; RLS enabled: {rls_enabled}/{len(names)}.",
        f"Hosted migration history rows: {len(history)}.",
        f"Auth users: {counts['auth.users']}; Storage buckets: {bucket_count}; Storage objects: {object_count}.",
        "Storage bucket visibility: " + bucket_visibility,
        "Exact public/Auth counts: " + ", ".join(f"{relation}={counts[relation]}" for relation in relations),
        "Fixed configuration allowance: public.monetization_catalog must contain exactly 22 rows; it is not user content.",
        "Apply-blocking data: " + (", ".join(f"{key}={value}" for key, value in sorted(blocking.items())) if blocking else "none"),
    ]
    extensions = read_csv(Path(f"{prefix}-uuid-extensions.csv"))
    uuid_functions = read_csv(Path(f"{prefix}-uuid-functions.csv"))
    uuid_defaults = read_csv(Path(f"{prefix}-uuid-defaults.csv"))
    lines.append(
        "UUID extensions: "
        + (", ".join(f"{row['schema_name']}.{row['extname']}" for row in extensions) or "none")
    )
    lines.append(
        "UUID functions: "
        + (
            ", ".join(
                f"{row['schema_name']}.{row['function_name']}({row['arguments']})"
                for row in uuid_functions
            )
            or "none"
        )
    )
    def default_names(rows: list[dict[str, str]]) -> str:
        return ", ".join(f"public.{row['table_name']}.{row['column_name']}" for row in rows) or "none"

    uuid_v4_defaults = [row for row in uuid_defaults if "uuid_generate_v4" in row["default_expression"].lower()]
    random_uuid_defaults = [
        row for row in uuid_defaults
        if "gen_random_uuid" in row["default_expression"].lower()
        and "uuid_generate_v4" not in row["default_expression"].lower()
    ]
    missing_uuid_defaults = [
        row for row in uuid_defaults
        if row["data_type"].lower() == "uuid" and not row["default_expression"]
    ]
    lines.append(
        f"UUID defaults using uuid_generate_v4 ({len(uuid_v4_defaults)}): "
        + default_names(uuid_v4_defaults)
    )
    lines.append(
        f"UUID defaults using gen_random_uuid ({len(random_uuid_defaults)}): "
        + default_names(random_uuid_defaults)
    )
    lines.append(
        f"UUID id columns without defaults ({len(missing_uuid_defaults)}): "
        + default_names(missing_uuid_defaults)
    )
    for role in ("anon", "authenticated", "service_role"):
        granted = {
            row["table_name"]
            for row in grants
            if row["grantee"] == role and row["privilege_type"] == "SELECT"
        }
        missing = sorted(set(names) - granted)
        lines.append(f"{role} SELECT missing ({len(missing)}): " + (", ".join(missing) if missing else "none"))
    disabled = sorted(row["table_name"] for row in tables if row["rls_enabled"].strip().lower() != "true")
    lines.append("Tables without RLS: " + (", ".join(disabled) if disabled else "none"))

    report = "\n".join(lines) + "\n"
    Path(f"{prefix}-access-summary.txt").write_text(report)
    Path(f"{prefix}-data-present.txt").write_text("true" if data_present else "false")
    for line in lines:
        print("::notice::" + line)
    github_output = os.environ.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a") as output:
            output.write(f"data_present={'true' if data_present else 'false'}\n")
    github_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if github_summary:
        with open(github_summary, "a") as summary:
            summary.write("\n### Read-only hosted inventory\n\n```text\n" + report + "```\n")


if __name__ == "__main__":
    main()
