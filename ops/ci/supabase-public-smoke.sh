#!/usr/bin/env bash
# Read-only Supabase Auth/Data API smoke check for CI.
# Requires SUPABASE_URL and SUPABASE_ANON_KEY in the environment. Never prints
# credential values or response rows.
set -euo pipefail

: "${SUPABASE_URL:?SUPABASE_URL is required}"
: "${SUPABASE_ANON_KEY:?SUPABASE_ANON_KEY is required}"

base_url="${SUPABASE_URL%/}"
key_format="$(
python3 - <<'PY'
import base64
import json
import os
import time
from urllib.parse import urlsplit


def fail(message):
    raise SystemExit('::error::' + message)


key = os.environ['SUPABASE_ANON_KEY'].strip()
url = os.environ['SUPABASE_URL'].strip()
if key.startswith('sb_secret_'):
    fail('SUPABASE_ANON_KEY contains a secret key. Use only the public anon/publishable key.')
if key.startswith('sb_') and not key.startswith('sb_publishable_'):
    fail('SUPABASE_ANON_KEY has an unrecognized or privileged Supabase key format.')

if key.startswith('sb_publishable_'):
    if len(key) == len('sb_publishable_'):
        fail('SUPABASE_ANON_KEY is an empty publishable key.')
    print('publishable')
else:
    parts = key.split('.')
    if len(parts) != 3:
        fail('SUPABASE_ANON_KEY must be a legacy anon JWT or an sb_publishable_ key.')
    try:
        payload = parts[1] + '=' * (-len(parts[1]) % 4)
        claims = json.loads(base64.urlsafe_b64decode(payload))
    except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
        fail('SUPABASE_ANON_KEY is not a valid anon JWT or publishable key.')
    if not isinstance(claims, dict) or claims.get('role') != 'anon':
        fail('SUPABASE_ANON_KEY must have the anon role; privileged JWTs are forbidden.')
    expiry = claims.get('exp')
    if expiry is not None:
        try:
            expired = float(expiry) <= time.time()
        except (TypeError, ValueError):
            fail('SUPABASE_ANON_KEY has an invalid JWT expiry claim.')
        if expired:
            fail('SUPABASE_ANON_KEY is expired; replace it with the current public key.')
    project_ref = (urlsplit(url).hostname or '').split('.')[0]
    if claims.get('ref') not in (None, project_ref):
        fail('SUPABASE_URL and SUPABASE_ANON_KEY belong to different projects.')
    print('legacy-jwt')
PY
)"
printf 'Public Supabase key format: %s (value hidden).\n' "$key_format"

# Auth health is public; the apikey header also checks that the gateway accepts
# the configured project credential without exposing it in process output.
curl --fail --silent --show-error \
  --connect-timeout 10 --max-time 30 \
  --output /dev/null \
  -H "apikey: $SUPABASE_ANON_KEY" \
  "$base_url/auth/v1/health"

request_profiles() {
  local mode="$1"
  local output_file="$2"
  local -a headers=(-H "apikey: $SUPABASE_ANON_KEY")

  # Opaque publishable keys are not JWTs. Current Supabase guidance sends them
  # on apikey only. Legacy anon JWTs normally use both headers. If a project
  # gateway behaves differently, the caller retries once with the other mode.
  if [ "$mode" = "both" ]; then
    headers+=(-H "Authorization: Bearer $SUPABASE_ANON_KEY")
  fi

  curl --silent --show-error \
    --connect-timeout 10 --max-time 30 \
    --output "$output_file" \
    --write-out '%{http_code}' \
    "$base_url/rest/v1/profiles?select=id&limit=1" \
    "${headers[@]}"
}

primary_mode=apikey
fallback_mode=both
if [ "$key_format" = "legacy-jwt" ]; then
  primary_mode=both
  fallback_mode=apikey
fi

primary_code=$(request_profiles "$primary_mode" /tmp/sparrow-smoke-primary.json)
success_file=/tmp/sparrow-smoke-primary.json
if [ "$primary_code" != "200" ]; then
  fallback_code=$(request_profiles "$fallback_mode" /tmp/sparrow-smoke-fallback.json)
  if [ "$fallback_code" = "200" ]; then
    success_file=/tmp/sparrow-smoke-fallback.json
    printf 'Data API check passed with the alternate %s header mode.\n' "$fallback_mode"
  else
    python3 - "$primary_mode" "$primary_code" "$fallback_mode" "$fallback_code" <<'PY'
import json
import re
import sys

primary_mode, primary_code, fallback_mode, fallback_code = sys.argv[1:]
categories = set()
codes = set()
for path in ('/tmp/sparrow-smoke-primary.json', '/tmp/sparrow-smoke-fallback.json'):
    try:
        with open(path) as handle:
            payload = json.load(handle)
    except (OSError, ValueError):
        continue
    if not isinstance(payload, dict):
        continue
    code = payload.get('code')
    if isinstance(code, str) and re.fullmatch(r'[0-9A-Z]{5}', code):
        codes.add(code)
    # Classify only; never print response text, which could echo request data.
    text = ' '.join(
        str(payload.get(key, ''))
        for key in ('message', 'error', 'error_description', 'hint', 'details')
    ).lower()
    if 'jwt' in text:
        categories.add('JWT validation')
    if 'api key' in text or 'apikey' in text or 'api-key' in text:
        categories.add('API key validation')
    if 'permission' in text or 'row-level' in text or 'rls' in text:
        categories.add('role/RLS authorization')

status = (
    f'Supabase Data API check failed ({primary_mode} HTTP {primary_code}, '
    f'{fallback_mode} HTTP {fallback_code})'
)
if categories:
    print('::notice::Non-secret error categories: ' + ', '.join(sorted(categories)) + '.')
if codes:
    print('::notice::Non-secret PostgREST/Postgres codes: ' + ', '.join(sorted(codes)) + '.')
if '42501' in codes or 'role/RLS authorization' in categories:
    print(
        '::error::' + status + '. The public credential reached a permission/RLS response. '
        'Review explicit table grants and RLS policies; do not substitute a secret key, '
        'disable RLS, or broaden anonymous access just to make the check pass.'
    )
elif '404' in (primary_code, fallback_code):
    print('::error::' + status + '. Review and apply the pending schema migrations first.')
else:
    print(
        '::error::' + status + '. Verify that SUPABASE_URL and SUPABASE_ANON_KEY '
        'are the current public pair for the same project; never substitute SUPABASE_SECRET_KEY.'
    )
raise SystemExit(1)
PY
  fi
fi

python3 - "$success_file" <<'PY'
import json
import sys

with open(sys.argv[1]) as handle:
    payload = json.load(handle)
if not isinstance(payload, list):
    raise SystemExit('::error::Supabase Data API returned an unexpected non-list response.')
print('Auth health and profiles Data API checks passed; response rows were not printed.')
PY
