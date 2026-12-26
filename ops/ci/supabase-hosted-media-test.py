#!/usr/bin/env python3
"""Exercise hosted Auth, Data API, and Storage media authorization safely.

This acceptance test is intentionally restricted to an empty Sparrow project.
It creates random temporary users through public Auth signup, confirms only those
users with the CLI connection, exercises real HTTP APIs, and removes all temporary
resources. It never prints credentials, tokens, signed URLs, or response bodies.
"""

from __future__ import annotations

import base64
import csv
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import Request, urlopen
import uuid

UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\Z")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\Z")
EXPECTED_BUCKETS = {
    "avatars": (True, 5242880, frozenset({"image/jpeg", "image/png", "image/webp"})),
    "posts": (False, 52428800, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "reels": (False, 104857600, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "stories": (False, 52428800, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
    "chat": (False, 26214400, frozenset({"image/jpeg", "image/png", "image/webp", "video/mp4", "video/quicktime"})),
}
EXPECTED_POLICIES = {
    "Sparrow media read": ("SELECT", frozenset({"anon", "authenticated"})),
    "Sparrow media owner staging read": ("SELECT", frozenset({"authenticated"})),
    "Sparrow media owner upload": ("INSERT", frozenset({"authenticated"})),
    "Sparrow media owner delete": ("DELETE", frozenset({"authenticated"})),
}
JPEG = bytes((0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0xFF, 0xD9))
DENIED = {400, 401, 403, 404}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise RuntimeError(message)


def literal(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def uuid_list(values: list[str]) -> str:
    return ", ".join(literal(value) for value in values) or "NULL"


def postgres_array(value: str) -> frozenset[str]:
    stripped = value.strip()
    if stripped in ("", "NULL"):
        return frozenset()
    require(stripped.startswith("{") and stripped.endswith("}"), "Invalid PostgreSQL array in Storage inventory")
    inner = stripped[1:-1]
    if not inner:
        return frozenset()
    return frozenset(item.strip().strip('"').replace('""', '"') for item in inner.split(","))


class HostedMediaTest:
    def __init__(self) -> None:
        self.ref = os.environ.get("SUPABASE_ID", "").strip()
        self.url = os.environ.get("SUPABASE_URL", "").rstrip("/")
        self.anon_key = os.environ.get("SUPABASE_ANON_KEY", "").strip()
        self.access_token = os.environ.get("SUPABASE_ACCESS_TOKEN", "")
        require(re.fullmatch(r"[a-z]{20}", self.ref) is not None, "A valid SUPABASE_ID is required")
        parsed_url = urlsplit(self.url)
        require(
            parsed_url.scheme == "https"
            and parsed_url.hostname == f"{self.ref}.supabase.co"
            and parsed_url.path in ("", "/")
            and not parsed_url.query
            and not parsed_url.fragment
            and parsed_url.username is None
            and parsed_url.password is None
            and parsed_url.port is None,
            "SUPABASE_URL does not exactly match SUPABASE_ID",
        )
        require(self.anon_key and self.access_token, "Public and CLI credentials are required")
        self._validate_public_key()
        self.run_token = secrets.token_hex(8)
        self.email_prefix = f"sparrow-media-{self.run_token}-"
        self.temp = tempfile.TemporaryDirectory(prefix="sparrow-hosted-media-")
        self.temp_path = Path(self.temp.name)
        self.users: dict[str, dict[str, str]] = {}
        self.uploaded_objects: set[tuple[str, str, str]] = set()
        self.conversation_ids: list[str] = []
        self.baseline_counts: dict[str, int] = {}
        self.baseline_buckets: dict[str, tuple[bool, int, frozenset[str]]] = {}
        self.baseline_approved = False
        self.checks = 0

    def _validate_public_key(self) -> None:
        key = self.anon_key.strip()
        require(key and key not in {"your-anon-key-here", "your-publishable-key-here"}, "A public anon/publishable key is required")
        if key.startswith("sb_"):
            require(key.startswith("sb_publishable_") and len(key) > len("sb_publishable_"), "Use only an sb_publishable_ key, never a secret key")
            return
        parts = key.split(".")
        require(len(parts) == 3, "Use a legacy anon JWT or an sb_publishable_ key")
        try:
            payload = parts[1] + "=" * (-len(parts[1]) % 4)
            claims = json.loads(base64.urlsafe_b64decode(payload))
        except (ValueError, TypeError, json.JSONDecodeError) as error:
            raise RuntimeError("The legacy Supabase key is not a valid JWT") from error
        require(isinstance(claims, dict) and claims.get("role") == "anon", "The Supabase key must have the anon role")
        require(claims.get("ref") in (None, self.ref), "The Supabase key and project ID do not match")
        expiry = claims.get("exp")
        if expiry is not None:
            try:
                expired = float(expiry) <= time.time()
            except (TypeError, ValueError) as error:
                raise RuntimeError("The Supabase key has an invalid expiry") from error
            require(not expired, "The Supabase anon key is expired")

    def close(self) -> None:
        self.temp.cleanup()

    def redact(self, message: str) -> str:
        for value in (self.access_token, self.anon_key, self.url, self.ref):
            if value:
                message = message.replace(value, "<redacted>")
        return message

    def query(self, sql: str, stem: str) -> list[dict[str, str]]:
        command = [
            "supabase", "db", "query", sql, "--read-only",
            f"--remote={self.ref}", "--agent=no", "--output", "csv",
        ]
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        (self.temp_path / f"{stem}-error.log").write_text(self.redact(result.stderr))
        if result.returncode:
            raise RuntimeError(f"Hosted read query failed: {stem}")
        try:
            return list(csv.DictReader(io.StringIO(result.stdout)))
        except csv.Error as error:
            raise RuntimeError(f"Hosted read query returned invalid CSV: {stem}") from error

    def execute(self, sql: str, stem: str) -> None:
        path = self.temp_path / f"{stem}.sql"
        path.write_text(sql)
        path.chmod(0o600)
        command = [
            "supabase", "db", "query", "--file", str(path), "--yes",
            f"--remote={self.ref}", "--agent=no", "--output", "csv",
        ]
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        (self.temp_path / f"{stem}-error.log").write_text(self.redact(result.stderr))
        path.unlink(missing_ok=True)
        if result.returncode:
            raise RuntimeError(f"Hosted fixture mutation failed: {stem}")

    def http(
        self,
        method: str,
        path: str,
        *,
        token: str | None = None,
        json_body: dict | list | None = None,
        bytes_body: bytes | None = None,
        content_type: str | None = None,
        extra_headers: dict[str, str] | None = None,
        absolute_url: bool = False,
        public_without_auth: bool = False,
    ) -> tuple[int, bytes]:
        url = path if absolute_url else self.url + path
        headers = dict(extra_headers or {})
        if not public_without_auth:
            headers["apikey"] = self.anon_key
            if token:
                headers["Authorization"] = f"Bearer {token}"
            elif not self.anon_key.startswith("sb_publishable_"):
                headers["Authorization"] = f"Bearer {self.anon_key}"
        data = None
        if json_body is not None:
            data = json.dumps(json_body).encode()
            headers["Content-Type"] = "application/json"
        elif bytes_body is not None:
            data = bytes_body
            headers["Content-Type"] = content_type or "application/octet-stream"
        request = Request(url, data=data, headers=headers, method=method)
        try:
            with urlopen(request, timeout=45) as response:
                return response.status, response.read()
        except HTTPError as error:
            error.read()
            return error.code, b""
        except URLError as error:
            raise RuntimeError(f"Hosted HTTP request failed: {method} {path.split('?')[0]}") from error

    def expect(self, result: tuple[int, bytes], allowed: set[int], context: str) -> bytes:
        status, body = result
        require(status in allowed, f"{context}: unexpected HTTP {status}")
        self.checks += 1
        return body

    def expect_denied(self, result: tuple[int, bytes], context: str) -> None:
        self.expect(result, DENIED, context)

    def json_body(self, body: bytes, context: str) -> dict | list:
        try:
            payload = json.loads(body)
        except json.JSONDecodeError as error:
            raise RuntimeError(f"{context}: invalid JSON response") from error
        require(isinstance(payload, (dict, list)), f"{context}: unexpected JSON response")
        return payload

    def public_counts(self) -> dict[str, int]:
        tables = self.query(
            "SELECT c.relname AS table_name FROM pg_class c "
            "JOIN pg_namespace n ON n.oid = c.relnamespace "
            "WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') ORDER BY c.relname",
            "media-public-tables",
        )
        names = [row["table_name"] for row in tables]
        require(all(IDENTIFIER.fullmatch(name) for name in names), "Unsafe public table identifier")
        if not names:
            return {}
        selects = [
            f"SELECT 'public.{name}' AS relation, (SELECT count(*) FROM public.{name}) AS row_count"
            for name in names
        ]
        rows = self.query("\nUNION ALL\n".join(selects) + "\nORDER BY relation", "media-public-counts")
        return {row["relation"]: int(row["row_count"]) for row in rows}

    def auth_counts(self, stem: str) -> dict[str, int]:
        rows = self.query(
            "SELECT 'auth.users' AS relation, count(*) AS row_count FROM auth.users "
            "UNION ALL SELECT 'auth.identities', count(*) FROM auth.identities "
            "UNION ALL SELECT 'auth.sessions', count(*) FROM auth.sessions "
            "UNION ALL SELECT 'auth.refresh_tokens', count(*) FROM auth.refresh_tokens "
            "ORDER BY relation",
            stem,
        )
        return {row["relation"]: int(row["row_count"]) for row in rows}

    def bucket_configuration(self, stem: str) -> dict[str, tuple[bool, int, frozenset[str]]]:
        buckets = self.query(
            "SELECT id, public, file_size_limit, allowed_mime_types FROM storage.buckets ORDER BY id",
            stem,
        )
        actual = {}
        for row in buckets:
            require(row["id"] not in actual, "Duplicate Storage bucket in hosted baseline")
            actual[row["id"]] = (
                row["public"].strip().lower() == "true",
                int(row["file_size_limit"]),
                postgres_array(row["allowed_mime_types"]),
            )
        return actual

    def validate_storage_authorization(self, stem: str) -> None:
        rows = self.query(
            "SELECT policyname, cmd, roles FROM pg_policies "
            "WHERE schemaname = 'storage' AND tablename = 'objects' ORDER BY policyname",
            f"{stem}-policies",
        )
        policies = {}
        for row in rows:
            require(row["policyname"] not in policies, "Duplicate Storage policy in hosted baseline")
            policies[row["policyname"]] = (row["cmd"], postgres_array(row["roles"]))
        require(policies == EXPECTED_POLICIES, "Hosted Storage policies differ from the reviewed set")
        rls = self.query(
            "SELECT c.relrowsecurity AS enabled FROM pg_class c "
            "JOIN pg_namespace n ON n.oid = c.relnamespace "
            "WHERE n.nspname = 'storage' AND c.relname = 'objects'",
            f"{stem}-rls",
        )
        require(
            len(rls) == 1 and rls[0]["enabled"].strip().lower() == "true",
            "Hosted storage.objects RLS is not enabled",
        )

    def validate_empty_baseline(self) -> None:
        counts = self.public_counts()
        auth = self.auth_counts("media-auth-baseline")
        objects = int(self.query("SELECT count(*) AS count FROM storage.objects", "media-object-baseline")[0]["count"])
        require(all(count == 0 for count in auth.values()), "Hosted media test requires zero pre-existing Auth state")
        require(objects == 0, "Hosted media test requires zero pre-existing Storage objects")
        for relation, count in counts.items():
            expected = 22 if relation == "public.monetization_catalog" else 0
            require(count == expected, f"Hosted media test refuses non-empty baseline: {relation}")
        actual_buckets = self.bucket_configuration("media-bucket-baseline")
        require(actual_buckets == EXPECTED_BUCKETS, "Hosted bucket visibility/size/MIME configuration differs from the reviewed set")
        self.validate_storage_authorization("media-storage-baseline")
        self.baseline_counts = {**counts, **auth, "storage.objects": objects}
        self.baseline_buckets = actual_buckets
        self.baseline_approved = True

    def signup(self, label: str) -> None:
        email = f"{self.email_prefix}{label}@example.com"
        password = secrets.token_urlsafe(32)
        username = f"media_{self.run_token}_{label}"
        body = self.expect(
            self.http(
                "POST", "/auth/v1/signup",
                json_body={
                    "email": email,
                    "password": password,
                    "data": {"username": username, "display_name": "Temporary media test"},
                },
            ),
            {200, 201},
            f"Temporary Auth signup {label}",
        )
        payload = self.json_body(body, f"Temporary Auth signup {label}")
        candidate = payload.get("id") if isinstance(payload, dict) else None
        if not candidate and isinstance(payload, dict) and isinstance(payload.get("user"), dict):
            candidate = payload["user"].get("id")
        if not candidate:
            rows = self.query(
                f"SELECT id::text AS id FROM auth.users WHERE email = {literal(email)}",
                f"media-signup-{label}",
            )
            candidate = rows[0]["id"] if len(rows) == 1 else None
        require(isinstance(candidate, str) and UUID.fullmatch(candidate) is not None, f"Auth signup {label} returned no valid user ID")
        self.users[label] = {"id": candidate.lower(), "email": email, "password": password, "username": username}

    def confirm_and_sign_in(self) -> None:
        require(set(self.users) == {"owner", "other", "outsider"}, "Temporary user setup is incomplete")
        values = []
        for user in self.users.values():
            values.append(
                f"({literal(user['id'])}, {literal(user['username'])}, 'Temporary media test', '', "
                f"{literal(user['email'])}, now(), now())"
            )
        ids = uuid_list([user["id"] for user in self.users.values()])
        self.execute(
            f"UPDATE auth.users SET email_confirmed_at = COALESCE(email_confirmed_at, now()), "
            f"confirmed_at = COALESCE(confirmed_at, now()), updated_at = now() WHERE id IN ({ids});\n"
            "INSERT INTO public.profiles(id, username, display_name, bio, email, created_at, updated_at) VALUES\n"
            + ",\n".join(values)
            + "\nON CONFLICT (id) DO UPDATE SET username = EXCLUDED.username, "
              "display_name = EXCLUDED.display_name, bio = EXCLUDED.bio, email = EXCLUDED.email;",
            "media-confirm-users",
        )
        for label, user in self.users.items():
            body = self.expect(
                self.http(
                    "POST", "/auth/v1/token?grant_type=password",
                    json_body={"email": user["email"], "password": user["password"]},
                ),
                {200},
                f"Temporary Auth sign-in {label}",
            )
            payload = self.json_body(body, f"Temporary Auth sign-in {label}")
            token = payload.get("access_token") if isinstance(payload, dict) else None
            require(isinstance(token, str) and len(token) > 20, f"Auth sign-in {label} returned no access token")
            user["token"] = token

    def upload(self, user: str | None, bucket: str, path: str, *, content: bytes = JPEG, mime: str = "image/jpeg", upsert: bool = False) -> tuple[int, bytes]:
        require(bucket in EXPECTED_BUCKETS, "Unsafe Storage bucket fixture")
        token = self.users[user]["token"] if user else None
        if user is not None and path.split("/", 1)[0] == self.users[user]["id"]:
            # Track attempts, not only successful responses: a lost response can
            # hide a committed upload. Cleanup verifies absence before skipping
            # an attempted path that was correctly denied.
            self.uploaded_objects.add((user, bucket, path))
        return self.http(
            "POST", f"/storage/v1/object/{bucket}/{quote(path, safe='/')}",
            token=token, bytes_body=content, content_type=mime,
            extra_headers={"x-upsert": "true" if upsert else "false"},
        )

    def sign(self, user: str | None, bucket: str, path: str) -> tuple[int, bytes]:
        token = self.users[user]["token"] if user else None
        return self.http(
            "POST", f"/storage/v1/object/sign/{bucket}/{quote(path, safe='/')}",
            token=token, json_body={"expiresIn": 60},
        )

    def signed_download(self, user: str | None, bucket: str, path: str, context: str) -> str:
        body = self.expect(self.sign(user, bucket, path), {200}, context)
        payload = self.json_body(body, context)
        signed_path = payload.get("signedURL") if isinstance(payload, dict) else None
        require(isinstance(signed_path, str) and signed_path.startswith("/object/sign/"), f"{context}: invalid signed path")
        full_url = self.url + "/storage/v1" + signed_path
        status, downloaded = self.http("GET", full_url, absolute_url=True, public_without_auth=True)
        require(status == 200 and downloaded == JPEG, f"{context}: signed download failed validation")
        self.checks += 1
        return full_url

    def require_old_signed_url_denied(self, url: str, context: str) -> None:
        # A metadata-only delete can leave backend bytes readable through an
        # already-issued bearer URL. Reusing the exact pre-delete URL tests the
        # Storage serving path rather than trusting storage.objects counts.
        self.expect_denied(
            self.http("GET", url, absolute_url=True, public_without_auth=True),
            context,
        )

    def create_row(self, user: str, table: str, payload: dict, context: str) -> None:
        body = self.expect(
            self.http(
                "POST", f"/rest/v1/{table}", token=self.users[user]["token"],
                json_body=payload, extra_headers={"Prefer": "return=representation"},
            ),
            {200, 201},
            context,
        )
        rows = self.json_body(body, context)
        require(isinstance(rows, list) and len(rows) == 1, f"{context}: parent row was not returned")

    def remove(self, user: str, bucket: str, path: str) -> tuple[int, bytes]:
        require(bucket in EXPECTED_BUCKETS, "Unsafe Storage bucket fixture")
        return self.http(
            "DELETE", f"/storage/v1/object/{bucket}", token=self.users[user]["token"],
            json_body={"prefixes": [path]},
        )

    def listed_object_names(self, user: str, bucket: str, prefix: str) -> set[str]:
        body = self.expect(
            self.http(
                "POST", f"/storage/v1/object/list/{bucket}",
                token=self.users[user]["token"],
                json_body={"prefix": prefix, "limit": 100, "offset": 0},
            ),
            {200},
            "Storage object listing",
        )
        payload = self.json_body(body, "Storage object listing")
        require(isinstance(payload, list), "Storage object listing was not an array")
        names = set()
        for item in payload:
            require(isinstance(item, dict) and isinstance(item.get("name"), str), "Storage listing returned an invalid object")
            names.add(item["name"])
        return names

    def require_api_object_absent(self, user: str, bucket: str, path: str) -> None:
        parent = path.rsplit("/", 1)[0] if "/" in path else ""
        leaf = path.rsplit("/", 1)[-1]
        names = self.listed_object_names(user, bucket, parent)
        require(leaf not in names, "Storage API still lists an object after deletion")
        self.expect_denied(self.sign(user, bucket, path), "Deleted object can still be signed")

    def object_count(self, bucket: str, path: str, stem: str) -> int:
        require(bucket in EXPECTED_BUCKETS, "Unsafe Storage bucket fixture")
        rows = self.query(
            "SELECT count(*) AS count FROM storage.objects "
            f"WHERE bucket_id = {literal(bucket)} AND name = {literal(path)}",
            stem,
        )
        require(len(rows) == 1, f"Storage object count failed: {stem}")
        return int(rows[0]["count"])

    def discover_uploaded_objects(self, pattern: str) -> None:
        rows = self.query(
            "SELECT bucket_id, name, owner_id FROM storage.objects "
            f"WHERE owner_id IN (SELECT id::text FROM auth.users WHERE email LIKE {pattern})",
            "media-discover-cleanup-objects",
        )
        labels = {user["id"]: label for label, user in self.users.items()}
        for row in rows:
            bucket, path, owner_id = row["bucket_id"], row["name"], row["owner_id"]
            require(bucket in EXPECTED_BUCKETS and owner_id in labels, "Unexpected temporary Storage object owner/bucket")
            require(path.split("/", 1)[0] == owner_id, "Temporary Storage object escaped its owner folder")
            self.uploaded_objects.add((labels[owner_id], bucket, path))

    def run_checks(self) -> None:
        owner = self.users["owner"]["id"]
        other = self.users["other"]["id"]
        future_expiry = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat()
        new_id = lambda: str(uuid.uuid4())

        # Public avatar upload/read and owner-folder upload denial.
        avatar_path = f"{owner}/{new_id()}"
        self.expect(self.upload("owner", "avatars", avatar_path), {200}, "Owner avatar upload")
        self.expect_denied(self.upload("other", "avatars", f"{owner}/{new_id()}"), "Other-user avatar upload")
        self.expect_denied(self.upload(None, "avatars", f"{owner}/{new_id()}"), "Anonymous avatar upload")
        status, body = self.http(
            "GET", f"/storage/v1/object/public/avatars/{quote(avatar_path, safe='/')}",
            absolute_url=False, public_without_auth=True,
        )
        require(status == 200 and body == JPEG, "Public avatar download failed")
        self.checks += 1

        # A post can be staged by its owner, but nobody else can read it before
        # the parent row contains the exact reference.
        post_id, post_object = new_id(), new_id()
        post_path = f"{owner}/{post_id}/{post_object}"
        post_ref = f"supabase://posts/{post_path}"
        self.expect(self.upload("owner", "posts", post_path), {200}, "Owner post staging upload")
        self.expect_denied(self.upload("other", "posts", f"{owner}/{post_id}/{new_id()}"), "Other-user post upload")
        self.expect_denied(self.upload(None, "posts", f"{owner}/{post_id}/{new_id()}"), "Anonymous post upload")
        self.signed_download("owner", "posts", post_path, "Owner staged post read")
        self.expect_denied(self.sign("other", "posts", post_path), "Other-user staged post read")
        self.expect_denied(self.sign(None, "posts", post_path), "Anonymous staged post read")
        self.create_row(
            "owner", "posts",
            {"id": post_id, "user_id": owner, "caption": "temporary", "media": [{"url": post_ref, "type": "image"}], "post_type": "image"},
            "Owner post insert",
        )
        for user in ("owner", "other", None):
            self.signed_download(user, "posts", post_path, f"Published post read {user or 'anonymous'}")
        self.expect_denied(
            self.http("GET", f"/storage/v1/object/public/posts/{quote(post_path, safe='/')}", public_without_auth=True),
            "Private post public URL",
        )

        # Existing account audience functions govern subsequent signed reads.
        self.execute(f"UPDATE public.profiles SET is_private = true WHERE id = {literal(owner)}", "media-private-profile")
        self.expect_denied(self.sign("other", "posts", post_path), "Private post non-follower")
        self.expect_denied(self.sign(None, "posts", post_path), "Private post anonymous")
        self.signed_download("owner", "posts", post_path, "Private post owner")
        self.execute(f"INSERT INTO public.follows(follower_id, following_id) VALUES ({literal(other)}, {literal(owner)})", "media-follow")
        self.signed_download("other", "posts", post_path, "Private post follower")
        self.execute(f"INSERT INTO public.blocked_accounts(blocker_id, blocked_id) VALUES ({literal(owner)}, {literal(other)})", "media-block")
        self.expect_denied(self.sign("other", "posts", post_path), "Private post blocked user")
        self.execute(
            f"DELETE FROM public.blocked_accounts WHERE blocker_id = {literal(owner)} AND blocked_id = {literal(other)};\n"
            f"DELETE FROM public.follows WHERE follower_id = {literal(other)} AND following_id = {literal(owner)};\n"
            f"UPDATE public.profiles SET is_private = false WHERE id = {literal(owner)}",
            "media-restore-public-profile",
        )

        # Reels use the same private reference and audience path.
        reel_id, reel_object = new_id(), new_id()
        reel_path = f"{owner}/{reel_id}/{reel_object}"
        reel_ref = f"supabase://reels/{reel_path}"
        self.expect(self.upload("owner", "reels", reel_path), {200}, "Owner reel upload")
        self.create_row(
            "owner", "reels",
            {"id": reel_id, "user_id": owner, "caption": "temporary", "video_url": reel_ref, "duration_seconds": 1},
            "Owner reel insert",
        )
        self.signed_download("other", "reels", reel_path, "Other-user reel read")
        self.signed_download(None, "reels", reel_path, "Anonymous reel read")

        # Public, expired, and Close Friends stories have distinct boundaries.
        story_id, story_object = new_id(), new_id()
        story_path = f"{owner}/{story_id}/{story_object}"
        story_ref = f"supabase://stories/{story_path}"
        self.expect(self.upload("owner", "stories", story_path), {200}, "Owner public story upload")
        self.create_row(
            "owner", "stories",
            {"id": story_id, "user_id": owner, "media_url": story_ref, "thumbnail_url": story_ref, "media_type": "image", "audience": "everyone", "expires_at": future_expiry},
            "Owner public story insert",
        )
        self.signed_download(None, "stories", story_path, "Anonymous public story read")
        self.execute(f"UPDATE public.stories SET expires_at = now() - interval '1 second' WHERE id = {literal(story_id)}", "media-expire-story")
        self.expect_denied(self.sign("owner", "stories", story_path), "Expired story owner read")

        close_id, close_object = new_id(), new_id()
        close_path = f"{owner}/{close_id}/{close_object}"
        close_ref = f"supabase://stories/{close_path}"
        self.expect(self.upload("owner", "stories", close_path), {200}, "Owner Close Friends story upload")
        self.create_row(
            "owner", "stories",
            {"id": close_id, "user_id": owner, "media_url": close_ref, "thumbnail_url": close_ref, "media_type": "image", "audience": "close_friends", "expires_at": future_expiry},
            "Owner Close Friends story insert",
        )
        self.expect_denied(self.sign("other", "stories", close_path), "Close Friends non-friend")
        self.expect_denied(self.sign(None, "stories", close_path), "Close Friends anonymous")
        self.signed_download("owner", "stories", close_path, "Close Friends owner")
        self.execute(f"INSERT INTO public.close_friends(user_id, friend_id) VALUES ({literal(owner)}, {literal(other)})", "media-close-friend")
        self.signed_download("other", "stories", close_path, "Close Friends authorized friend")

        # Chat requires both the exact message reference and participation.
        conversation_id, message_id, message_object = new_id(), new_id(), new_id()
        self.conversation_ids.append(conversation_id)
        message_path = f"{owner}/{message_id}/{message_object}"
        message_ref = f"supabase://chat/{message_path}"
        self.execute(
            f"INSERT INTO public.conversations(id, created_by) VALUES ({literal(conversation_id)}, {literal(owner)});\n"
            f"INSERT INTO public.conversation_participants(conversation_id, user_id) VALUES "
            f"({literal(conversation_id)}, {literal(owner)}), ({literal(conversation_id)}, {literal(other)})",
            "media-conversation",
        )
        self.expect(self.upload("owner", "chat", message_path), {200}, "Owner chat upload")
        self.create_row(
            "owner", "messages",
            {"id": message_id, "conversation_id": conversation_id, "sender_id": owner, "content": "", "media_url": message_ref, "media_type": "image", "message_type": "image"},
            "Owner chat message insert",
        )
        self.signed_download("other", "chat", message_path, "Participant chat read")
        self.expect_denied(self.sign("outsider", "chat", message_path), "Non-participant chat read")
        self.expect_denied(self.sign(None, "chat", message_path), "Anonymous chat read")

        # Bucket MIME limits and immutable paths are enforced by Storage itself.
        self.expect_denied(
            self.upload("owner", "posts", f"{owner}/{new_id()}/{new_id()}", content=b"GIF89a", mime="image/gif"),
            "Disallowed Storage MIME type",
        )
        self.expect(
            self.upload("owner", "posts", post_path, content=JPEG + b"changed", upsert=True),
            {200} | DENIED,
            "Immutable object overwrite response",
        )
        self.signed_download("other", "posts", post_path, "Object after denied overwrite")

        # Remove calls can return an empty success result under RLS, so verify
        # the object afterward rather than trusting only the HTTP status.
        staging_parent, staging_object = new_id(), new_id()
        staging_path = f"{owner}/{staging_parent}/{staging_object}"
        self.expect(self.upload("owner", "posts", staging_path), {200}, "Owner delete-fixture upload")
        self.expect(self.remove("other", "posts", staging_path), {200} | DENIED, "Other-user delete response")
        require(self.object_count("posts", staging_path, "media-other-delete-count") == 1, "Other-user delete removed an owner object")
        self.checks += 1
        old_signed_url = self.signed_download("owner", "posts", staging_path, "Object after other-user delete")
        remove_body = self.expect(self.remove("owner", "posts", staging_path), {200}, "Owner delete response")
        removed = self.json_body(remove_body, "Owner delete response")
        require(isinstance(removed, list) and len(removed) == 1, "Owner delete did not return the removed object")
        self.checks += 1
        require(self.object_count("posts", staging_path, "media-owner-delete-count") == 0, "Owner object still exists after deletion")
        self.checks += 1
        self.require_api_object_absent("owner", "posts", staging_path)
        self.require_old_signed_url_denied(old_signed_url, "Pre-delete signed URL after owner deletion")
        self.uploaded_objects.discard(("owner", "posts", staging_path))

    def cleanup(self) -> None:
        if not self.baseline_approved:
            return
        pattern = literal(self.email_prefix + "%")
        self.discover_uploaded_objects(pattern)
        temporary_ids = f"(SELECT id FROM auth.users WHERE email LIKE {pattern})"
        conversations = uuid_list(self.conversation_ids)
        # Remove application references first. This makes every remaining object
        # an owner-readable staging object, including previously expired Stories
        # and chat media whose participant was removed during a negative test.
        self.execute(
            f"DELETE FROM public.posts WHERE user_id IN {temporary_ids};\n"
            f"DELETE FROM public.reels WHERE user_id IN {temporary_ids};\n"
            f"DELETE FROM public.stories WHERE user_id IN {temporary_ids};\n"
            f"DELETE FROM public.conversations WHERE id IN ({conversations});",
            "media-remove-parent-references",
        )

        cleanup_errors: list[RuntimeError] = []
        for user, bucket, path in sorted(self.uploaded_objects):
            try:
                require(user in self.users and "token" in self.users[user], "Storage cleanup has no temporary user token")
                count = self.object_count(bucket, path, "media-cleanup-before-count")
                if count == 0:
                    # Expected-denied and already-removed attempts need no delete.
                    # Verify both the API and signing path before skipping them.
                    self.require_api_object_absent(user, bucket, path)
                    continue
                require(count == 1, "Duplicate exact Storage object metadata")
                # Prove the exact bytes are retrievable immediately before the
                # delete, then require an exact-name delete response and denied
                # signing/listing afterward. Never delete storage.objects directly.
                old_signed_url = self.signed_download(user, bucket, path, "Storage cleanup pre-delete read")
                body = self.expect(self.remove(user, bucket, path), {200}, "Storage API cleanup delete")
                removed = self.json_body(body, "Storage API cleanup delete")
                require(
                    isinstance(removed, list)
                    and any(isinstance(item, dict) and item.get("name") == path for item in removed),
                    "Storage API did not confirm deletion of the exact object",
                )
                self.require_api_object_absent(user, bucket, path)
                self.require_old_signed_url_denied(old_signed_url, "Pre-delete signed URL after Storage cleanup")
                require(self.object_count(bucket, path, "media-cleanup-object-count") == 0, "Storage metadata remains after API deletion")
            except RuntimeError as error:
                cleanup_errors.append(error)
        if cleanup_errors:
            # Keep the temporary Auth identities so an operator can still
            # authorize and remove any surviving objects. Do not strand bytes by
            # deleting their owners after a failed Storage API cleanup.
            raise RuntimeError("Hosted Storage cleanup was incomplete; temporary identities were retained for manual review") from cleanup_errors[0]

        remaining_objects = self.query(
            "SELECT count(*) AS count FROM storage.objects "
            f"WHERE owner_id IN (SELECT id::text FROM auth.users WHERE email LIKE {pattern})",
            "media-temporary-objects-cleaned",
        )
        require(
            len(remaining_objects) == 1 and int(remaining_objects[0]["count"]) == 0,
            "Temporary Storage metadata remains; Auth identities were retained",
        )
        self.validate_storage_authorization("media-storage-before-auth-cleanup")
        self.execute(
            f"DELETE FROM auth.users WHERE email LIKE {pattern};",
            "media-cleanup-auth",
        )
        counts = self.public_counts()
        counts.update(self.auth_counts("media-auth-cleaned"))
        counts["storage.objects"] = int(self.query("SELECT count(*) AS count FROM storage.objects", "media-objects-cleaned")[0]["count"])
        require(counts == self.baseline_counts, "Post-test inventory differs from the approved empty baseline; manual review required")
        require(self.bucket_configuration("media-buckets-cleaned") == self.baseline_buckets, "Storage bucket configuration changed during the media test")
        self.validate_storage_authorization("media-storage-cleaned")
        remaining = self.query(
            f"SELECT count(*) AS count FROM auth.users WHERE email LIKE {pattern}",
            "media-temporary-users-cleaned",
        )
        require(int(remaining[0]["count"]) == 0, "Temporary Auth users remain")

    def run(self) -> None:
        try:
            self.validate_empty_baseline()
            for label in ("owner", "other", "outsider"):
                self.signup(label)
            self.confirm_and_sign_in()
            self.run_checks()
        finally:
            self.cleanup()
        print(f"PASS hosted Auth/Data/Storage media authorization and cleanup ({self.checks} HTTP checks)")


def main() -> None:
    test: HostedMediaTest | None = None
    try:
        test = HostedMediaTest()
        test.run()
    except (RuntimeError, OSError, KeyError, ValueError) as error:
        print(f"::error::Hosted media verification failed: {error}")
        raise SystemExit(1)
    finally:
        if test is not None:
            test.close()


if __name__ == "__main__":
    main()
