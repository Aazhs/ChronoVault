#!/usr/bin/env bash
# Live smoke test against a real Supabase project (see app/test/cloud/live_supabase_test.dart).
# Creates two throwaway, pre-confirmed users with the Admin API, runs the test,
# then deletes the users (and with them their workspaces and history).
#
#   SUPABASE_URL=https://<ref>.supabase.co SUPABASE_ANON_KEY=<publishable key> \
#   SUPABASE_SERVICE_ROLE_KEY=<service role key, never commit> scripts/live_smoke.sh
set -euo pipefail
: "${SUPABASE_URL:?}" "${SUPABASE_ANON_KEY:?}" "${SUPABASE_SERVICE_ROLE_KEY:?}"
here="$(cd "$(dirname "$0")/.." && pwd)"
run="$(date +%s)-$RANDOM"
pass="Live-$(openssl rand -hex 12)"
ids=()

create_user() {
  curl -fsS -X POST "$SUPABASE_URL/auth/v1/admin/users" \
    -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" \
    -H "Content-Type: application/json" \
    -d "{\"email\":\"$1\",\"password\":\"$pass\",\"email_confirm\":true}" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'
}

delete_user() {
  local auth=(-H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY")
  # Their blobs in Storage, per workspace they created.
  for ws in $(curl -fsS "$SUPABASE_URL/rest/v1/workspaces?created_by=eq.$1&select=id" "${auth[@]}" |
              python3 -c 'import json,sys; print(" ".join(w["id"] for w in json.load(sys.stdin)))'); do
    names=$(curl -fsS -X POST "$SUPABASE_URL/storage/v1/object/list/snapshots" "${auth[@]}" \
      -H "Content-Type: application/json" -d "{\"prefix\":\"$ws\",\"limit\":1000}" |
      python3 -c "import json,sys; print(json.dumps(['$ws/'+o['name'] for o in json.load(sys.stdin)]))")
    # Storage rejects an empty prefixes list for an empty default workspace.
    if [[ "$names" == "[]" ]]; then continue; fi
    curl -fsS -X DELETE "$SUPABASE_URL/storage/v1/object/snapshots" "${auth[@]}" \
      -H "Content-Type: application/json" -d "{\"prefixes\":$names}" >/dev/null || true
  done
  # Workspaces they own go first (history is append-only for users, so this
  # uses the service role), then the auth user.
  curl -fsS -X DELETE "$SUPABASE_URL/rest/v1/workspaces?created_by=eq.$1" \
    -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" >/dev/null || true
  curl -fsS -X DELETE "$SUPABASE_URL/auth/v1/admin/users/$1" \
    -H "apikey: $SUPABASE_SERVICE_ROLE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_ROLE_KEY" >/dev/null || true
}

cleanup() { for id in "${ids[@]:-}"; do [ -n "$id" ] && delete_user "$id"; done; }
trap cleanup EXIT

a="cv-live-a-$run@example.com"; b="cv-live-b-$run@example.com"
ids+=("$(create_user "$a")")
if [[ ${CV_LIVE_FOLDER_ONLY:-0} == 1 ]]; then
  cd "$here/app"
  env -u SUPABASE_SERVICE_ROLE_KEY -u SUPABASE_ACCESS_TOKEN \
    CV_LIVE_SUPABASE=1 CV_LIVE_EMAIL_A="$a" CV_LIVE_PASSWORD="$pass" \
    flutter test --no-pub test/cloud/live_folder_test.dart --reporter expanded
  exit 0
fi
ids+=("$(create_user "$b")")

cd "$here/app"
CV_LIVE_SUPABASE=1 CV_LIVE_EMAIL_A="$a" CV_LIVE_EMAIL_B="$b" CV_LIVE_PASSWORD="$pass" \
  flutter test test/cloud/live_supabase_test.dart --reporter expanded
