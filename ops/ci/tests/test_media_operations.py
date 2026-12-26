from __future__ import annotations

import argparse
import base64
from contextlib import redirect_stdout
import csv
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]


def load_module(name: str, relative_path: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative_path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


storage_report = load_module("storage_report", "ops/ci/supabase-storage-report.py")
hosted_media = load_module("hosted_media", "ops/ci/supabase-hosted-media-test.py")
auth_disposal = load_module("auth_disposal", "ops/ci/supabase-auth-disposal.py")


def postgres_array(values) -> str:
    return "{" + ",".join(sorted(values)) + "}"


def bucket_rows():
    return [
        {
            "id": name,
            "public": str(values[0]).lower(),
            "file_size_limit": str(values[1]),
            "allowed_mime_types": postgres_array(values[2]),
        }
        for name, values in sorted(storage_report.EXPECTED_BUCKETS.items())
    ]


def policy_rows():
    return [
        {
            "policyname": name,
            "cmd": values[0],
            "roles": postgres_array(values[1]),
        }
        for name, values in sorted(storage_report.EXPECTED_POLICIES.items())
    ]


class StorageReportTests(unittest.TestCase):
    def run_report(self, *, buckets, policies, objects=0, rls=True, flag="--allow-empty"):
        results = {
            "storage-status": buckets,
            "storage-policies": policies,
            "storage-rls": [{"enabled": str(rls).lower()}],
            "storage-objects": [{"count": str(objects)}],
        }
        environment = {
            "SUPABASE_ID": "a" * 20,
            "SUPABASE_ACCESS_TOKEN": "test-token",
        }
        output = io.StringIO()
        code = None
        with (
            patch.object(storage_report, "run_query", side_effect=lambda _sql, stem, _ref: results[stem]),
            patch.dict(os.environ, environment, clear=False),
            patch.object(sys, "argv", ["supabase-storage-report.py", flag]),
            redirect_stdout(output),
        ):
            try:
                storage_report.main()
            except SystemExit as error:
                code = error.code
        return code, output.getvalue()

    def test_empty_pre_media_state_passes_only_allow_empty(self):
        code, output = self.run_report(buckets=[], policies=[])
        self.assertIsNone(code, output)
        self.assertIn("empty pre-media", output)
        code, _ = self.run_report(buckets=[], policies=[], flag="--require-configured")
        self.assertEqual(code, 1)

    def test_exact_configuration_passes_both_gated_modes(self):
        for flag in ("--allow-empty", "--require-configured"):
            with self.subTest(flag=flag):
                code, output = self.run_report(
                    buckets=bucket_rows(), policies=policy_rows(), flag=flag
                )
                self.assertIsNone(code, output)

    def test_empty_bucket_state_with_legacy_policy_is_rejected(self):
        code, output = self.run_report(buckets=[], policies=policy_rows())
        self.assertEqual(code, 1)
        self.assertIn("bucket configuration differs", output)

    def test_objects_are_rejected_in_both_gated_modes(self):
        for flag, buckets, policies in (
            ("--allow-empty", [], []),
            ("--require-configured", bucket_rows(), policy_rows()),
        ):
            with self.subTest(flag=flag):
                code, output = self.run_report(
                    buckets=buckets, policies=policies, objects=1, flag=flag
                )
                self.assertEqual(code, 1)
                self.assertIn("storage.objects contains 1", output)

    def test_bucket_policy_and_rls_drift_are_rejected(self):
        drifted_buckets = bucket_rows()
        drifted_buckets[0]["public"] = "false"
        code, output = self.run_report(buckets=drifted_buckets, policies=policy_rows())
        self.assertEqual(code, 1)
        self.assertIn("bucket configuration differs: avatars", output)

        drifted_policies = policy_rows()
        drifted_policies[0]["roles"] = "{anon}"
        code, output = self.run_report(buckets=bucket_rows(), policies=drifted_policies)
        self.assertEqual(code, 1)
        self.assertIn("policy configuration differs", output)

        code, output = self.run_report(
            buckets=bucket_rows(), policies=policy_rows(), rls=False
        )
        self.assertEqual(code, 1)
        self.assertIn("RLS is not enabled", output)

    def test_duplicate_inventory_rows_are_rejected(self):
        rows = bucket_rows()
        code, output = self.run_report(buckets=rows + [rows[0]], policies=policy_rows())
        self.assertNotEqual(code, None)
        self.assertIn("Duplicate Storage bucket", str(code))


class PublicKeyTests(unittest.TestCase):
    def make_test(self, key: str):
        test = object.__new__(hosted_media.HostedMediaTest)
        test.ref = "a" * 20
        test.anon_key = key
        return test

    def legacy_key(self, **claims) -> str:
        payload = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
        return f"header.{payload}.signature"

    def test_publishable_and_valid_legacy_anon_keys_pass_format_checks(self):
        self.make_test("sb_publishable_test")._validate_public_key()
        self.make_test(
            self.legacy_key(role="anon", ref="a" * 20, exp=time.time() + 3600)
        )._validate_public_key()

    def test_privileged_mismatched_expired_and_malformed_keys_are_rejected(self):
        keys = (
            "sb_secret_test",
            self.legacy_key(role="service_role", ref="a" * 20),
            self.legacy_key(role="anon", ref="b" * 20),
            self.legacy_key(role="anon", ref="a" * 20, exp=time.time() - 1),
            "not-a-key",
            "header.not-base64!.signature",
        )
        for key in keys:
            with self.subTest(key=key[:24]):
                with self.assertRaises(RuntimeError):
                    self.make_test(key)._validate_public_key()


class HostedCleanupTests(unittest.TestCase):
    path = "owner/parent/object"

    def make_test(self):
        test = object.__new__(hosted_media.HostedMediaTest)
        test.baseline_approved = True
        test.email_prefix = "sparrow-media-test-"
        test.conversation_ids = []
        test.uploaded_objects = {("owner", "posts", self.path)}
        test.users = {"owner": {"token": "token"}}
        test.baseline_counts = {"storage.objects": 0}
        test.baseline_buckets = {}
        test.checks = 0
        test.execute = Mock()
        test.discover_uploaded_objects = Mock()
        test.validate_storage_authorization = Mock()
        test.signed_download = Mock(return_value="https://example.invalid/signed")
        test.remove = Mock(return_value=(200, b"delete"))
        test.expect = Mock(side_effect=lambda result, _allowed, _context: result[1])
        test.json_body = Mock(return_value=[{"name": self.path}])
        test.require_api_object_absent = Mock()
        test.require_old_signed_url_denied = Mock()
        test.object_count = Mock(side_effect=[1, 0])
        test.public_counts = Mock(return_value={})
        test.auth_counts = Mock(return_value={})
        test.query = Mock(return_value=[{"count": "0"}])
        test.bucket_configuration = Mock(return_value={})
        return test

    def test_success_uses_storage_api_before_auth_delete(self):
        test = self.make_test()
        test.cleanup()
        self.assertEqual(test.execute.call_count, 2)
        parent_sql = test.execute.call_args_list[0].args[0]
        auth_sql = test.execute.call_args_list[1].args[0]
        self.assertIn("DELETE FROM public.posts", parent_sql)
        self.assertIn("DELETE FROM public.stories", parent_sql)
        self.assertNotIn("DELETE FROM storage.objects", parent_sql + auth_sql)
        self.assertIn("DELETE FROM auth.users", auth_sql)
        test.signed_download.assert_called_once()
        test.remove.assert_called_once_with("owner", "posts", self.path)
        test.require_api_object_absent.assert_called_once_with("owner", "posts", self.path)
        test.require_old_signed_url_denied.assert_called_once()

    def test_denied_upload_attempt_is_verified_absent_without_delete(self):
        test = self.make_test()
        test.object_count = Mock(return_value=0)
        test.cleanup()
        test.remove.assert_not_called()
        test.signed_download.assert_not_called()
        test.require_api_object_absent.assert_called_once_with("owner", "posts", self.path)
        self.assertEqual(test.execute.call_count, 2)

    def test_failed_storage_cleanup_retains_auth_identities(self):
        test = self.make_test()
        test.expect = Mock(side_effect=RuntimeError("delete denied"))
        with self.assertRaisesRegex(RuntimeError, "identities were retained"):
            test.cleanup()
        self.assertEqual(test.execute.call_count, 1)
        self.assertIn("DELETE FROM public.posts", test.execute.call_args.args[0])
        test.public_counts.assert_not_called()

    def test_inexact_delete_response_retains_auth_identities(self):
        test = self.make_test()
        test.json_body = Mock(return_value=[{"name": "some/other/object"}])
        with self.assertRaisesRegex(RuntimeError, "identities were retained"):
            test.cleanup()
        self.assertEqual(test.execute.call_count, 1)


class DisposalConfigurationTests(unittest.TestCase):
    def test_reviewed_constants_match_across_operations_scripts(self):
        report_buckets = {
            name: (name, values[0], values[1], frozenset(values[2]))
            for name, values in storage_report.EXPECTED_BUCKETS.items()
        }
        self.assertEqual(auth_disposal.EXPECTED_MEDIA_BUCKETS, report_buckets)
        disposal_policies = {
            name: (values[0], set(values[1]))
            for name, values in auth_disposal.EXPECTED_MEDIA_POLICIES.items()
        }
        self.assertEqual(disposal_policies, storage_report.EXPECTED_POLICIES)
        hosted_buckets = {
            name: (values[0], values[1], frozenset(values[2]))
            for name, values in storage_report.EXPECTED_BUCKETS.items()
        }
        self.assertEqual(hosted_media.EXPECTED_BUCKETS, hosted_buckets)
        hosted_policies = {
            name: (values[0], set(values[1]))
            for name, values in hosted_media.EXPECTED_POLICIES.items()
        }
        self.assertEqual(hosted_policies, storage_report.EXPECTED_POLICIES)

    def test_transaction_guards_cover_storage_policies_and_rls(self):
        user_id = "00000000-0000-4000-8000-000000000001"
        for applied in (False, True):
            with self.subTest(applied=applied):
                sql = auth_disposal.deletion_sql(user_id, media_storage_applied=applied)
                self.assertIn("Storage RLS is not enabled", sql)
                self.assertIn("pg_policies", sql)
                self.assertIn("DELETE FROM auth.users", sql)
                self.assertNotIn("DELETE FROM storage.objects", sql)
        configured = auth_disposal.deletion_sql(user_id, media_storage_applied=True)
        self.assertIn("reviewed Storage policies changed", configured)
        self.assertIn("Sparrow media owner staging read", configured)


def write_csv(path: Path, fieldnames: list[str], rows: list[dict]) -> None:
    with path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def make_disposal_inventory(root: Path, *, media_applied: bool, prefix="disposal") -> None:
    baseline = "20261218000006"
    media = "20261218000007"
    versions = [baseline, media] if media_applied else [baseline]
    (root / "ops/ci").mkdir(parents=True)
    (root / "supabase/migrations").mkdir(parents=True)
    (root / "ops/ci/reviewed-remote-baseline.txt").write_text(baseline + "\n")
    for version in versions:
        (root / f"supabase/migrations/{version}_fixture.sql").write_text("-- fixture\n")
    write_csv(root / f"{prefix}-history.csv", ["version"], [{"version": version} for version in versions])
    write_csv(
        root / f"{prefix}-counts.csv",
        ["relation", "row_count"],
        [
            {"relation": "auth.users", "row_count": 1},
            {"relation": "public.profiles", "row_count": 0},
            {"relation": "public.monetization_catalog", "row_count": 22},
        ],
    )
    buckets = [
        {
            "id": name,
            "name": values[0],
            "public": str(values[1]).lower(),
            "file_size_limit": values[2],
            "allowed_mime_types": postgres_array(values[3]),
        }
        for name, values in sorted(auth_disposal.EXPECTED_MEDIA_BUCKETS.items())
    ] if media_applied else []
    write_csv(
        root / f"{prefix}-storage-buckets.csv",
        ["id", "name", "public", "file_size_limit", "allowed_mime_types"],
        buckets,
    )
    policies = [
        {"policyname": name, "cmd": values[0], "roles": postgres_array(values[1])}
        for name, values in sorted(auth_disposal.EXPECTED_MEDIA_POLICIES.items())
    ] if media_applied else []
    write_csv(root / f"{prefix}-storage-policies.csv", ["policyname", "cmd", "roles"], policies)
    write_csv(root / f"{prefix}-storage-rls.csv", ["enabled"], [{"enabled": "true"}])
    write_csv(
        root / f"{prefix}-storage-counts.csv",
        ["bucket_count", "object_count"],
        [{"bucket_count": len(buckets), "object_count": 0}],
    )


class DisposalInventoryTests(unittest.TestCase):
    def run_in_workspace(self, media_applied: bool, callback) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            make_disposal_inventory(root, media_applied=media_applied)
            previous = Path.cwd()
            try:
                os.chdir(root)
                callback(root)
            finally:
                os.chdir(previous)

    def test_exact_pre_media_and_post_media_inventories_pass(self):
        for applied in (False, True):
            with self.subTest(applied=applied):
                self.run_in_workspace(
                    applied,
                    lambda _root: self.assertIs(
                        auth_disposal.validate_inventory("disposal", expected_auth_users=1),
                        applied,
                    ),
                )

    def test_data_storage_policy_and_rls_drift_are_rejected(self):
        def drift(root: Path) -> None:
            counts_path = root / "disposal-counts.csv"
            with counts_path.open(newline="") as handle:
                rows = list(csv.DictReader(handle))
            rows[1]["row_count"] = "1"
            write_csv(counts_path, ["relation", "row_count"], rows)
            with self.assertRaisesRegex(RuntimeError, "Unexpected data"):
                auth_disposal.validate_inventory("disposal", expected_auth_users=1)

        self.run_in_workspace(False, drift)

        def objects(root: Path) -> None:
            path = root / "disposal-storage-counts.csv"
            write_csv(path, ["bucket_count", "object_count"], [{"bucket_count": 0, "object_count": 1}])
            with self.assertRaisesRegex(RuntimeError, "Storage objects"):
                auth_disposal.validate_inventory("disposal", expected_auth_users=1)

        self.run_in_workspace(False, objects)

        def policy(root: Path) -> None:
            path = root / "disposal-storage-policies.csv"
            with path.open(newline="") as handle:
                rows = list(csv.DictReader(handle))
            write_csv(path, ["policyname", "cmd", "roles"], rows[1:])
            with self.assertRaisesRegex(RuntimeError, "Storage configuration differs"):
                auth_disposal.validate_inventory("disposal", expected_auth_users=1)

        self.run_in_workspace(True, policy)

        def rls(root: Path) -> None:
            write_csv(root / "disposal-storage-rls.csv", ["enabled"], [{"enabled": "false"}])
            with self.assertRaisesRegex(RuntimeError, "RLS is not enabled"):
                auth_disposal.validate_inventory("disposal", expected_auth_users=1)

        self.run_in_workspace(True, rls)

    def test_delete_rejects_every_prepared_hash_drift_before_mutation(self):
        fields = {
            "inventory_sha256": "confirm-counts.csv",
            "history_sha256": "confirm-history.csv",
            "storage_configuration_sha256": "confirm-storage-buckets.csv",
            "storage_policies_sha256": "confirm-storage-policies.csv",
            "storage_rls_sha256": "confirm-storage-rls.csv",
        }
        user_id = "00000000-0000-4000-8000-000000000001"
        for changed_field in fields:
            with self.subTest(field=changed_field), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                for filename in fields.values():
                    (root / filename).write_bytes(b"current-" + filename.encode())
                target = {
                    "user_id": user_id,
                    "media_storage_applied": False,
                    **{
                        field: hashlib.sha256((root / filename).read_bytes()).hexdigest()
                        for field, filename in fields.items()
                    },
                }
                target[changed_field] = hashlib.sha256(b"prepared-but-different").hexdigest()
                (root / "disposal-target.json").write_text(json.dumps(target))
                previous = Path.cwd()
                try:
                    os.chdir(root)
                    with (
                        patch.object(auth_disposal, "project_ref", return_value="a" * 20),
                        patch.object(auth_disposal, "validate_inventory", return_value=False),
                        patch.object(auth_disposal, "target_from_host") as target_from_host,
                        patch.object(auth_disposal, "run_query") as run_query,
                    ):
                        with self.assertRaisesRegex(RuntimeError, "changed after backup"):
                            auth_disposal.delete(argparse.Namespace(prefix="confirm"))
                        target_from_host.assert_not_called()
                        run_query.assert_not_called()
                finally:
                    os.chdir(previous)


if __name__ == "__main__":
    unittest.main()
