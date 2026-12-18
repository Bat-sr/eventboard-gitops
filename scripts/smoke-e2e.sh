#!/usr/bin/env bash
# Small end-to-end smoke test through the web: health, register, login page, create a post, see it on the board.
# It is NOT the full parity test (see docs/feature-parity-checklist.md). It is a quick "is the whole chain alive" check.
#
# Usage: scripts/smoke-e2e.sh [base-url] [host-header]
#   scripts/smoke-e2e.sh http://localhost:8080                                       (docker compose)
#   scripts/smoke-e2e.sh http://127.0.0.1 dev.eventboard.localtest.me                (kind, dev)
# Needs: curl, grep, sed. It creates one new user with a random e-mail address.
set -euo pipefail

BASE="${1:-http://localhost:8080}"
HOST_HEADER="${2:-}"
JAR="$(mktemp)"
trap 'rm -f "$JAR"' EXIT

curl_web() {
  if [ -n "$HOST_HEADER" ]; then
    curl -sS -H "Host: $HOST_HEADER" "$@"
  else
    curl -sS "$@"
  fi
}

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

token_from() { grep -o 'name="__RequestVerificationToken"[^>]*value="[^"]*"' | sed -n 1p | sed 's/.*value="//; s/"$//'; }

# 1. health
code="$(curl_web -o /dev/null -w '%{http_code}' "$BASE/healthz/ready")"
[ "$code" = "200" ] || fail "/healthz/ready returned $code"
ok "web is ready"
version_json="$(curl_web "$BASE/version")"
case "$version_json" in *'"version"'*) ;; *) fail "/version has no version field: $version_json" ;; esac
ok "/version answers"

# 2. register a new user (web -> user-service)
email="smoke$(date +%s)$RANDOM@example.com"
page="$(curl_web -c "$JAR" -b "$JAR" "$BASE/Login/Register")"
tok="$(printf '%s' "$page" | token_from)"
[ -n "$tok" ] || fail "no anti-forgery token on the register page"
code="$(curl_web -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' -X POST "$BASE/Login/Register" \
  --data-urlencode "__RequestVerificationToken=$tok" \
  --data-urlencode "DisplayName=Smoke User" \
  --data-urlencode "Email=$email" \
  --data-urlencode "Password=Passw0rd1" \
  --data-urlencode "ConfirmPassword=Passw0rd1")"
[ "$code" = "302" ] || fail "register returned $code (expected 302 redirect to Home)"
ok "registered $email and got the login cookie"

# 3. the home board loads for the signed-in user (web -> event-service)
code="$(curl_web -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' "$BASE/Home/Index")"
[ "$code" = "200" ] || fail "/Home/Index returned $code"
ok "home board loads"

# 4. my board loads (needs the user token to reach event-service and user-service)
code="$(curl_web -c "$JAR" -b "$JAR" -o /dev/null -w '%{http_code}' "$BASE/MyBoard/Index")"
[ "$code" = "200" ] || fail "/MyBoard/Index returned $code"
ok "my board loads"

# 5. create a post as JSON (web -> event-service) and find it on the board
page="$(curl_web -c "$JAR" -b "$JAR" "$BASE/ActivityPost/Create")"
tok="$(printf '%s' "$page" | token_from)"
[ -n "$tok" ] || fail "no anti-forgery token on the create page"
title="Smoke post $(date +%s)"
deadline="$(date -u -d '+2 days' +%Y-%m-%dT%H:%M 2> /dev/null || date -u -v+2d +%Y-%m-%dT%H:%M)"
activity="$(date -u -d '+3 days' +%Y-%m-%dT%H:%M 2> /dev/null || date -u -v+3d +%Y-%m-%dT%H:%M)"
body="$(printf '{"title":"%s","category":"Sports","description":"Created by smoke-e2e.sh","location":"Bangkok","maxMembers":3,"deadline":"%s","activityDate":"%s","mode":"fifo"}' "$title" "$deadline" "$activity")"
resp="$(curl_web -c "$JAR" -b "$JAR" -X POST "$BASE/ActivityPost/Create" \
  -H 'Content-Type: application/json' -H "RequestVerificationToken: $tok" -d "$body")"
case "$resp" in *'"success":true'*) ;; *) fail "create post answered: $resp" ;; esac
ok "post created"
board="$(curl_web -c "$JAR" -b "$JAR" "$BASE/Home/Index")"
case "$board" in *"$title"*) ;; *) fail "the new post is not on the board" ;; esac
ok "the new post is on the board"

echo
echo "Smoke test passed."
