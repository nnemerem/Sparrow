#!/usr/bin/env python3
"""Guard and execute disposal of exactly one reviewed Supabase Auth account.

This is intentionally separate from migration apply. It never prints the user ID,
email, tokens, backup contents, or other account fields. The caller must upload a
recovery backup successfully between the prepare and delete steps. Pre-media
projects must have zero buckets/policies; post-media projects must retain the
exact reviewed bucket/policy configuration and RLS, with zero Storage objects.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys


UUID = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}\Z")
FIXED_CATALOG = "public.monetization_catalog"
FIXED_CATALOG_ROWS = 22
MEDIA_MIGRATION_VERSION = "20261218000007"
# name, public, file_size_limit, allowed MIME types
EXPECTED_MEDIA_BUCKETS = {
    "avatars": ("avatars", True, 5242880, frozenset({"image/jpeg", "image/png", "image/webp"})),
    "posts": ("posts", False, 52428800, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "reels": ("reels", False, 104857600, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "stories": ("stories", False, 52428800, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "chat": ("chat", False, 26214400, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
}
EXPECTED_MEDIA_POLICIES = {
    "Sparrow media read": ("SELECT", frozenset({"anon", "authenticated"})),
    "Sparrow media owner staging read": ("SELECT", frozenset({"authenticated"})),
    "Sparrow media owner upload": ("INSERT", frozenset({"authenticated"})),
    "Sparrow media owner delete": ("DELETE", frozenset({"authenticated"})),
}


def read_csv(path: Path) -> list[dict[str, str]]:
    with path.open(newline="") as handle:
        return list(csv.DictReader(handle))


def run_query(sql: str, stem: str, ref: str, *, read_only: bool = True, file: Path | None = None) -> None:
    command = ["supabase", "db", "query"]
    if file is not None:
        command += ["--file", str(file)]
    else:
        command.append(sql)
    if read_only:
        command.append("--read-only")
    else:
        command.append("--yes")
    command += [f"--remote={ref}", "--agent=no", "--output", "csv"]
    with open(f"{stem}.csv", "wb") as output, open(f"{stem}-error.log", "wb") as error:
        result = subprocess.run(command, stdout=output, stderr=error, check=False)
    if result.returncode:
        raise RuntimeError(f"Hosted query {stem} failed with exit code {result.returncode}; details were not printed")


def project_ref() -> str:
    ref = os.environ.get("SUPABASE_ID", "").strip()
    if not re.fullmatch(r"[a-z]{20}", ref):
        raise RuntimeError("A valid SUPABASE_ID is required; its value is hidden")
    if not os.environ.get("SUPABASE_ACCESS_TOKEN", "").strip():
        raise RuntimeError("SUPABASE_ACCESS_TOKEN is required; its value is hidden")
    return ref


def postgres_array(value: str) -> frozenset[str]:
    stripped = value.strip()
    if stripped in ("", "NULL"):
        return frozenset()
    if not (stripped.startswith("{") and stripped.endswith("}")):
        raise RuntimeError("Invalid PostgreSQL array in Storage inventory")
    inner = stripped[1:-1]
    if not inner:
        return frozenset()
    return frozenset(item.strip().strip('"').replace('""', '"') for item in inner.split(","))


def media_bucket_configuration(prefix: str) -> dict[str, tuple[str, bool, int, frozenset[str]]]:
    rows = read_csv(Path(f"{prefix}-storage-buckets.csv"))
    actual = {}
    for row in rows:
        bucket_id = row["id"]
        if bucket_id in actual:
            raise RuntimeError("Duplicate Storage bucket in disposal inventory")
        actual[bucket_id] = (
            row["name"],
            row["public"].strip().lower() == "true",
            int(row["file_size_limit"]),
            postgres_array(row["allowed_mime_types"]),
        )
    return actual


def media_policy_configuration(prefix: str) -> dict[str, tuple[str, frozenset[str]]]:
    actual = {}
    for row in read_csv(Path(f"{prefix}-storage-policies.csv")):
        name = row["policyname"]
        if name in actual:
            raise RuntimeError("Duplicate Storage policy in disposal inventory")
        actual[name] = (row["cmd"], postgres_array(row["roles"]))
    rls = read_csv(Path(f"{prefix}-storage-rls.csv"))
    if len(rls) != 1 or rls[0]["enabled"].strip().lower() != "true":
        raise RuntimeError("Storage objects RLS is not enabled; disposal is forbidden")
    return actual


def validate_inventory(prefix: str, *, expected_auth_users: int) -> bool:
    baseline = [
        line.strip()
        for line in Path("ops/ci/reviewed-remote-baseline.txt").read_text().splitlines()
        if line.strip()
    ]
    history = [row["version"] for row in read_csv(Path(f"{prefix}-history.csv"))]
    local_versions = sorted(
        match.group(1)
        for path in Path("supabase/migrations").glob("*.sql")
        if (match := re.fullmatch(r"([0-9]+)_.*\.sql", path.name))
    )
    if history != sorted(baseline) and history != local_versions:
        raise RuntimeError("Hosted migration history matches neither the reviewed baseline nor the complete reviewed set")

    counts = {row["relation"]: int(row["row_count"]) for row in read_csv(Path(f"{prefix}-counts.csv"))}
    if counts.get("auth.users") != expected_auth_users:
        raise RuntimeError(f"Expected exactly {expected_auth_users} Auth user(s); inventory changed")
    for relation, count in counts.items():
        if relation == "auth.users":
            continue
        expected = FIXED_CATALOG_ROWS if relation == FIXED_CATALOG else 0
        if count != expected:
            raise RuntimeError(f"Unexpected data in {relation}; disposal is forbidden")
    if FIXED_CATALOG not in counts or "public.profiles" not in counts:
        raise RuntimeError("Required public inventory relations are missing")

    storage_rows = read_csv(Path(f"{prefix}-storage-counts.csv"))
    if len(storage_rows) != 1:
        raise RuntimeError("Storage inventory is incomplete")
    bucket_count = int(storage_rows[0]["bucket_count"])
    object_count = int(storage_rows[0]["object_count"])
    if object_count != 0:
        raise RuntimeError("Storage objects are present; disposal is forbidden")
    media_applied = MEDIA_MIGRATION_VERSION in history
    buckets = media_bucket_configuration(prefix)
    if len(buckets) != bucket_count:
        raise RuntimeError("Storage bucket inventory is incomplete")
    policies = media_policy_configuration(prefix)
    if media_applied:
        if buckets != EXPECTED_MEDIA_BUCKETS or policies != EXPECTED_MEDIA_POLICIES:
            raise RuntimeError("Reviewed private Storage configuration differs; disposal is forbidden")
    elif buckets or policies:
        raise RuntimeError("Unexpected pre-media Storage configuration; disposal is forbidden")
    return media_applied


def target_from_host(ref: str, stem: str) -> str:
    run_query("SELECT id::text AS user_id FROM auth.users ORDER BY id", stem, ref)
    rows = read_csv(Path(f"{stem}.csv"))
    if len(rows) != 1:
        raise RuntimeError("The hosted target is not exactly one Auth account")
    user_id = rows[0].get("user_id", "")
    if not UUID.fullmatch(user_id):
        raise RuntimeError("The hosted Auth account ID is not a valid UUID")
    return user_id.lower()


def write_private(path: Path, content: str) -> None:
    path.write_text(content)
    path.chmod(stat.S_IRUSR | stat.S_IWUSR)


def prepare(args: argparse.Namespace) -> None:
    ref = project_ref()
    media_applied = validate_inventory(args.prefix, expected_auth_users=1)
    user_id = target_from_host(ref, f"{args.prefix}-target")
    target = {
        "user_id": user_id,
        "media_storage_applied": media_applied,
        "inventory_sha256": hashlib.sha256(Path(f"{args.prefix}-counts.csv").read_bytes()).hexdigest(),
        "history_sha256": hashlib.sha256(Path(f"{args.prefix}-history.csv").read_bytes()).hexdigest(),
        "storage_configuration_sha256": hashlib.sha256(Path(f"{args.prefix}-storage-buckets.csv").read_bytes()).hexdigest(),
        "storage_policies_sha256": hashlib.sha256(Path(f"{args.prefix}-storage-policies.csv").read_bytes()).hexdigest(),
        "storage_rls_sha256": hashlib.sha256(Path(f"{args.prefix}-storage-rls.csv").read_bytes()).hexdigest(),
    }
    write_private(Path("disposal-target.json"), json.dumps(target, indent=2) + "\n")
    print("::notice::Prepared exactly one reviewed Auth account for disposal; its identifier is hidden.")


def deletion_sql(user_id: str, *, media_storage_applied: bool) -> str:
    if not UUID.fullmatch(user_id):
        raise RuntimeError("Refusing to generate deletion SQL for an invalid UUID")
    if media_storage_applied:
        storage_guard = """  IF (SELECT count(*) FROM storage.objects) <> 0 THEN
    RAISE EXCEPTION 'Disposal guard: Storage objects changed';
  END IF;
  IF EXISTS (
    WITH expected(id, name, public, file_size_limit, allowed_mime_types) AS (
      VALUES
        ('avatars', 'avatars', true, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]),
        ('posts', 'posts', false, 52428800, ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
        ('reels', 'reels', false, 104857600, ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
        ('stories', 'stories', false, 52428800, ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[]),
        ('chat', 'chat', false, 26214400, ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/quicktime']::text[])
    )
    SELECT 1 FROM expected
    FULL JOIN storage.buckets actual ON actual.id = expected.id
    WHERE expected.id IS NULL OR actual.id IS NULL
       OR actual.name IS DISTINCT FROM expected.name
       OR actual.public IS DISTINCT FROM expected.public
       OR actual.file_size_limit IS DISTINCT FROM expected.file_size_limit
       OR actual.allowed_mime_types IS DISTINCT FROM expected.allowed_mime_types
  ) THEN
    RAISE EXCEPTION 'Disposal guard: reviewed Storage configuration changed';
  END IF;
  IF EXISTS (
    WITH expected(policyname, cmd, roles) AS (
      VALUES
        ('Sparrow media read', 'SELECT', ARRAY['anon', 'authenticated']::text[]),
        ('Sparrow media owner staging read', 'SELECT', ARRAY['authenticated']::text[]),
        ('Sparrow media owner upload', 'INSERT', ARRAY['authenticated']::text[]),
        ('Sparrow media owner delete', 'DELETE', ARRAY['authenticated']::text[])
    ), actual AS (
      SELECT policyname::text, cmd::text, roles::text[] FROM pg_policies
      WHERE schemaname = 'storage' AND tablename = 'objects'
    )
    SELECT 1 FROM expected
    FULL JOIN actual ON actual.policyname = expected.policyname
    WHERE expected.policyname IS NULL OR actual.policyname IS NULL
       OR actual.cmd IS DISTINCT FROM expected.cmd
       OR actual.roles IS DISTINCT FROM expected.roles
  ) THEN
    RAISE EXCEPTION 'Disposal guard: reviewed Storage policies changed';
  END IF;"""
    else:
        storage_guard = """  IF (SELECT count(*) FROM storage.buckets) <> 0
     OR (SELECT count(*) FROM storage.objects) <> 0
     OR EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'storage' AND tablename = 'objects') THEN
    RAISE EXCEPTION 'Disposal guard: pre-media Storage state changed';
  END IF;"""
    return f"""BEGIN ISOLATION LEVEL SERIALIZABLE;
DO $disposal$
DECLARE
  v_target constant uuid := '{user_id}';
  v_table regclass;
  v_count bigint;
  v_expected bigint;
BEGIN
  LOCK TABLE auth.users IN ACCESS EXCLUSIVE MODE;
  LOCK TABLE storage.buckets IN ACCESS EXCLUSIVE MODE;
  LOCK TABLE storage.objects IN ACCESS EXCLUSIVE MODE;

  IF (SELECT count(*) FROM auth.users) <> 1 THEN
    RAISE EXCEPTION 'Disposal guard: expected one Auth user';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_target) THEN
    RAISE EXCEPTION 'Disposal guard: reviewed Auth user changed';
  END IF;
{storage_guard}
  IF (SELECT c.relrowsecurity FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'storage' AND c.relname = 'objects') IS NOT TRUE THEN
    RAISE EXCEPTION 'Disposal guard: Storage RLS is not enabled';
  END IF;

  FOR v_table IN
    SELECT c.oid::regclass
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
    ORDER BY c.oid::regclass::text
  LOOP
    EXECUTE format('LOCK TABLE %s IN ACCESS EXCLUSIVE MODE', v_table);
    EXECUTE format('SELECT count(*) FROM %s', v_table) INTO v_count;
    IF v_table = 'public.monetization_catalog'::regclass THEN
      v_expected := 22;
    ELSE
      v_expected := 0;
    END IF;
    IF v_count <> v_expected THEN
      RAISE EXCEPTION 'Disposal guard: public data changed in %', v_table;
    END IF;
  END LOOP;

  DELETE FROM auth.users WHERE id = v_target;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'Disposal guard: expected to delete one Auth user';
  END IF;

  IF (SELECT count(*) FROM auth.users) <> 0
     OR (SELECT count(*) FROM auth.identities) <> 0
     OR (SELECT count(*) FROM auth.sessions) <> 0
     OR (SELECT count(*) FROM auth.refresh_tokens) <> 0 THEN
    RAISE EXCEPTION 'Disposal guard: Auth cleanup incomplete; rolling back';
  END IF;
END
$disposal$;
COMMIT;
"""


def verify_auth_empty(ref: str, stem: str) -> None:
    run_query(
        "SELECT (SELECT count(*) FROM auth.users) AS users, "
        "(SELECT count(*) FROM auth.identities) AS identities, "
        "(SELECT count(*) FROM auth.sessions) AS sessions, "
        "(SELECT count(*) FROM auth.refresh_tokens) AS refresh_tokens",
        stem,
        ref,
    )
    rows = read_csv(Path(f"{stem}.csv"))
    if len(rows) != 1 or any(int(value) != 0 for value in rows[0].values()):
        raise RuntimeError("Auth users/identities/sessions/refresh tokens are not all empty")


def delete(args: argparse.Namespace) -> None:
    ref = project_ref()
    media_applied = validate_inventory(args.prefix, expected_auth_users=1)
    target_path = Path("disposal-target.json")
    target = json.loads(target_path.read_text())
    user_id = target.get("user_id", "")
    if not isinstance(user_id, str) or not UUID.fullmatch(user_id):
        raise RuntimeError("The reviewed target file is invalid")
    if target.get("media_storage_applied") is not media_applied:
        raise RuntimeError("The reviewed Storage migration state changed; deletion is forbidden")
    for field, filename in (
        ("inventory_sha256", f"{args.prefix}-counts.csv"),
        ("history_sha256", f"{args.prefix}-history.csv"),
        ("storage_configuration_sha256", f"{args.prefix}-storage-buckets.csv"),
        ("storage_policies_sha256", f"{args.prefix}-storage-policies.csv"),
        ("storage_rls_sha256", f"{args.prefix}-storage-rls.csv"),
    ):
        digest = hashlib.sha256(Path(filename).read_bytes()).hexdigest()
        if target.get(field) != digest:
            raise RuntimeError(f"Reviewed inventory changed after backup ({field}); deletion is forbidden")
    if target_from_host(ref, f"{args.prefix}-target") != user_id.lower():
        raise RuntimeError("The hosted Auth account changed after backup; deletion is forbidden")

    sql_path = Path("disposal-delete.sql")
    write_private(sql_path, deletion_sql(user_id.lower(), media_storage_applied=media_applied))
    run_query("", f"{args.prefix}-delete", ref, read_only=False, file=sql_path)
    verify_auth_empty(ref, f"{args.prefix}-postdelete")
    sql_path.unlink(missing_ok=True)
    print("::notice::Disposed exactly one Auth account; users, identities, sessions, and refresh tokens are empty.")


def verify(args: argparse.Namespace) -> None:
    ref = project_ref()
    validate_inventory(args.prefix, expected_auth_users=0)
    verify_auth_empty(ref, f"{args.prefix}-auth-verify")
    print("::notice::Verified zero Auth accounts, no application/Storage objects, and the reviewed Storage configuration; history is unchanged.")


def main() -> None:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    for name, handler in (("prepare", prepare), ("delete", delete), ("verify", verify)):
        subparser = subparsers.add_parser(name)
        subparser.add_argument("--prefix", required=True)
        subparser.set_defaults(handler=handler)
    args = parser.parse_args()
    try:
        args.handler(args)
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"::error::Auth disposal stopped: {error}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
