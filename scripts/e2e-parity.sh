#!/usr/bin/env bash
# Automated feature parity test: the 18 checks of docs/feature-parity-checklist.md, through the web UI routes,
# with three users (A, B, C). Every request goes web -> the right backend service, like a real browser.
#
# Usage: scripts/e2e-parity.sh [base-url] [host-header]
#   scripts/e2e-parity.sh http://localhost:8080                              (docker compose)
#   scripts/e2e-parity.sh http://127.0.0.1 dev.eventboard.localtest.me       (kind, dev)
# Needs: bash, curl, jq, GNU date. Creates three new users and a few posts with random names.
# Takes about 1 to 2 minutes (it waits for the expiry job, which runs every 30 seconds).
set -euo pipefail

BASE="${1:-http://localhost:8080}"
HOST_HEADER="${2:-}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
RUN="$(date +%s)$RANDOM"
PASSWORD="Passw0rd1"
N=0

ok() { N=$((N + 1)); echo "ok $N - $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# req <user> <curl args...>   one cookie jar per user (anon, a, b, c)
req() {
  local u="$1"; shift
  local args=(-sS -b "$WORK/$u.jar" -c "$WORK/$u.jar")
  [ -n "$HOST_HEADER" ] && args+=(-H "Host: $HOST_HEADER")
  curl "${args[@]}" "$@"
}
code() { local u="$1"; shift; req "$u" -o /dev/null -w '%{http_code}' "$@"; }
token_from() { grep -o 'name="__RequestVerificationToken"[^>]*value="[^"]*"' | sed -n 1p | sed 's/.*value="//; s/"$//'; }
# Anti-forgery token of a signed-in user (it is bound to the user, so read it again for every user).
tok() { req "$1" "$BASE/ActivityPost/Create" | token_from; }
json_post() { local u="$1" path="$2" body="$3"; req "$u" -X POST "$BASE$path" -H 'Content-Type: application/json' -H "RequestVerificationToken: $(tok "$u")" -d "$body"; }
form_post() { local u="$1" path="$2"; shift 2; req "$u" -X POST "$BASE$path" --data-urlencode "__RequestVerificationToken=$(tok "$u")" "$@"; }
must_succeed() { echo "$1" | jq -e '.success == true' > /dev/null 2>&1 || fail "$2 answered: $1"; }
# contains <text> <fixed string>: no pipe into grep -q (with pipefail that can fail by SIGPIPE).
contains() { grep -qF -- "$2" <<< "$1"; }
must_refuse() { echo "$1" | jq -e '.success == false' > /dev/null 2>&1 || fail "$2 should be refused, answered: $1"; }

# Dates as the create form sends them (yyyy-MM-ddTHH:mm). Past dates are allowed by the API.
when() { date -u -d "$1" +%Y-%m-%dT%H:%M; }

# search_status <title>: status of a post on the board search (all statuses)
search_status() { req anon -G "$BASE/Home/Search" --data-urlencode "q=$1" --data-urlencode "statusFilter=Open,Closed,Expired" | jq -r '.[0].status // "none"'; }

# wait_notification <user> <title>: notifications go through the outbox (every 2 s), so poll for up to 20 s.
wait_notification() {
  local u="$1" title="$2" i
  for i in $(seq 1 20); do
    if req "$u" "$BASE/Notification/GetUnread" | jq -e --arg t "$title" 'map(.title // .Title) | index($t) != null' > /dev/null 2>&1; then return 0; fi
    sleep 1
  done
  fail "user $u did not get the notification \"$title\""
}

register() {
  local u="$1" name="$2" email="$3" t c
  t="$(req "$u" "$BASE/Login/Register" | token_from)"
  [ -n "$t" ] || fail "no anti-forgery token on the register page"
  c="$(code "$u" -X POST "$BASE/Login/Register" --data-urlencode "__RequestVerificationToken=$t" \
    --data-urlencode "DisplayName=$name" --data-urlencode "Email=$email" \
    --data-urlencode "Password=$PASSWORD" --data-urlencode "ConfirmPassword=$PASSWORD")"
  [ "$c" = "302" ] || fail "register $email returned $c"
}

# create_post <user> <title> <mode fifo|owner> <maxMembers> <deadline> <activityDate>  -> prints postId
create_post() {
  local body resp
  body="$(jq -nc --arg t "$2" --arg m "$3" --argjson n "$4" --arg d "$5" --arg a "$6" \
    '{title:$t, category:"Sports", description:"Created by e2e-parity.sh", location:"Bangkok", maxMembers:$n, deadline:$d, activityDate:$a, mode:$m}')"
  resp="$(json_post "$1" /ActivityPost/Create "$body")"
  must_succeed "$resp" "create post $2"
  echo "$resp" | jq -r '.postId'
}

A_NAME="Alice $RUN"; B_NAME="Bob $RUN"; C_NAME="Carol $RUN"
A_MAIL="a$RUN@example.com"; B_MAIL="b$RUN@example.com"; C_MAIL="c$RUN@example.com"
SOON="$(when '+2 days')"; LATER="$(when '+3 days')"; PAST="$(when '-2 days')"; YESTERDAY="$(when '-1 day')"

# 1. board without login, search and filters
[ "$(code anon "$BASE/Home/Index")" = "200" ] || fail "board does not load without login"
req anon -G "$BASE/Home/Search" --data-urlencode "q=x" --data-urlencode "categories=Sports" --data-urlencode "location=Bangkok" \
  --data-urlencode "sortBy=newest" --data-urlencode "statusFilter=Open" | jq -e 'type == "array"' > /dev/null || fail "search with filters"
ok "board loads without login, search with filters answers"

# 2. register A, log out, log in again with Remember me
register a "$A_NAME" "$A_MAIL"
[ "$(code a "$BASE/MyBoard/Index")" = "200" ] || fail "A is not logged in after register"
c="$(code a -X POST "$BASE/Login/Logout" --data-urlencode "__RequestVerificationToken=$(tok a)")"
[ "$c" = "302" ] || fail "logout returned $c"
[ "$(code a "$BASE/MyBoard/Index")" = "302" ] || fail "My Board still open after logout"
t="$(req a "$BASE/Login/Index" | token_from)"
c="$(code a -X POST "$BASE/Login/Index" --data-urlencode "__RequestVerificationToken=$t" \
  --data-urlencode "Email=$A_MAIL" --data-urlencode "Password=$PASSWORD" --data-urlencode "RememberMe=true")"
[ "$c" = "302" ] || fail "login returned $c"
[ "$(code a "$BASE/MyBoard/Index")" = "200" ] || fail "A is not logged in after login"
ok "register A (logged in at once), log out, log in with Remember me"

# 3. register B and C
register b "$B_NAME" "$B_MAIL"
register c "$C_NAME" "$C_MAIL"
ok "register B and C"

# 4. A creates a FIFO post and an owner-selects post, the manage page shows each of them
#    (like the original app, the manage page shows one post: the newest, or the one in the URL)
FIFO_T="FIFO $RUN"; OWNER_T="Owner $RUN"
FIFO="$(create_post a "$FIFO_T" fifo 2 "$SOON" "$LATER")"
OWNER="$(create_post a "$OWNER_T" owner 5 "$SOON" "$LATER")"
contains "$(req a "$BASE/ActivityPost/Index")" "$OWNER_T" || fail "manage page does not show the newest post"
contains "$(req a "$BASE/ActivityPost/Index/$FIFO")" "$FIFO_T" || fail "manage page does not show the FIFO post"
ok "A creates a FIFO and an owner-selects post, manage page shows both"

# 5. B joins the FIFO post and is accepted at once
resp="$(json_post b /Event/SubmitApplication "$(jq -nc --argjson p "$FIFO" --arg n "$B_NAME" '{postId:$p, applicantName:$n, message:"hi"}')")"
echo "$resp" | jq -e '.success == true and .accepted == true' > /dev/null || fail "B join FIFO answered: $resp"
ok "B joins the FIFO post and is accepted at once"

# 6. notifications for the join
wait_notification a "New Member Joined"
wait_notification b "Application Accepted"
ok "A gets \"New Member Joined\", B gets \"Application Accepted\""

# 7. C fills the FIFO post: it closes, A and every member get "Activity is Now Full"
resp="$(json_post c /Event/SubmitApplication "$(jq -nc --argjson p "$FIFO" --arg n "$C_NAME" '{postId:$p, applicantName:$n, message:"hi"}')")"
must_succeed "$resp" "C join FIFO"
[ "$(search_status "$FIFO_T")" = "Closed" ] || fail "full FIFO post is not Closed"
wait_notification a "Activity is Now Full"
wait_notification b "Activity is Now Full"
# Same as the original app: the member who fills the post is not in the "full" list (the query runs
# before his application is saved). He gets "Application Accepted" instead. Kept on purpose (parity).
wait_notification c "Application Accepted"
ok "full FIFO post becomes Closed, A and B get \"Activity is Now Full\", C gets \"Application Accepted\""

# 8. B applies to the owner-selects post, A accepts, B gets a notification
resp="$(form_post b /ActivityPost/Apply --data-urlencode "postId=$OWNER" --data-urlencode "applicantName=$B_NAME" --data-urlencode "message=please")"
must_succeed "$resp" "B apply owner-selects"
APP="$(echo "$resp" | jq -r '.applicationId')"
wait_notification a "New Application"
resp="$(form_post a /ActivityPost/AcceptApplication --data-urlencode "applicationId=$APP" --data-urlencode "postId=$OWNER")"
must_succeed "$resp" "A accept application"
req b -X POST "$BASE/Notification/MarkAllRead" -H "RequestVerificationToken: $(tok b)" > /dev/null
wait_notification b "Application Accepted"
ok "B applies to the owner-selects post, A accepts, B gets \"Application Accepted\""

# 9. close, delete to archive, restore, hard delete; restore is blocked for a full post
ARCH_T="Archive $RUN"
ARCH="$(create_post a "$ARCH_T" owner 3 "$SOON" "$LATER")"
must_succeed "$(form_post a /ActivityPost/ClosePost --data-urlencode "id=$ARCH")" "close post"
[ "$(search_status "$ARCH_T")" = "Closed" ] || fail "closed post is not Closed"
must_succeed "$(form_post a /ActivityPost/ClosePost --data-urlencode "id=$ARCH")" "delete post (second close)"
contains "$(req a "$BASE/ActivityPost/Archive")" "$ARCH_T" || fail "deleted post is not in the archive"
must_succeed "$(form_post a /ActivityPost/RestorePost --data-urlencode "id=$ARCH")" "restore post"
[ "$(search_status "$ARCH_T")" = "Open" ] || fail "restored post is not Open"
must_succeed "$(form_post a /ActivityPost/HardDeletePost --data-urlencode "id=$ARCH")" "hard delete"
[ "$(search_status "$ARCH_T")" = "none" ] || fail "hard deleted post still found"
must_refuse "$(form_post a /ActivityPost/RestorePost --data-urlencode "id=$FIFO")" "restore of a full post"
ok "close, archive, restore, hard delete work; restore of a full post is blocked"

# 10. A invites B from B's profile, B sees it on My Board with A's name, accepts, A gets a notification
INV_T="Invite $RUN"
INV="$(create_post a "$INV_T" owner 5 "$SOON" "$LATER")"
B_ID="$(req a -G "$BASE/People/Search" --data-urlencode "q=$B_NAME" | jq -r '.[0].id')"
[ -n "$B_ID" ] && [ "$B_ID" != "null" ] || fail "B not found by people search"
must_succeed "$(form_post a /Invitation/Send --data-urlencode "receiverId=$B_ID" --data-urlencode "postId=$INV" --data-urlencode "message=join us")" "send invitation"
wait_notification b "New Invitation"
board_b="$(req b "$BASE/MyBoard/Index")"
contains "$board_b" "$A_NAME" || fail "B's My Board does not show A's name on the invitation"
contains "$board_b" '/Profile/Index?username=' || fail "invitation has no link to A's profile"
INV_ID="$(echo "$board_b" | grep -o 'data-invitation-id="[0-9]*"' | sed -n 1p | grep -o '[0-9]*')"
[ -n "$INV_ID" ] || fail "no invitation id on B's My Board"
must_succeed "$(form_post b /Invitation/Respond --data-urlencode "invitationId=$INV_ID" --data-urlencode "action=accept")" "accept invitation"
wait_notification a "Invitation Accepted"
contains "$(req a "$BASE/ActivityPost/Index/$INV")" "$B_NAME" || fail "no application for B after the accepted invitation"
ok "invitation: B sees it with A's name and profile link, accepts, application created, A notified"

# 11. calendar shows the post in the month of its activity date
Y="${LATER:0:4}"; M="$((10#${LATER:5:2}))"
contains "$(req a "$BASE/Calendar/Index?year=$Y&month=$M")" "$FIFO_T" || fail "calendar $Y-$M does not show the FIFO post"
ok "calendar shows the post in the right month"

# 12. profile page with history and counts
A_ID="$(req a -G "$BASE/People/Search" --data-urlencode "q=$A_NAME" | jq -r '.[0].id')"
profile="$(req a "$BASE/Profile/Index")"
contains "$profile" "$A_NAME" || fail "profile does not show A's name"
ok "profile page loads"

# 13. edit the profile (tags, interests, avatar URL)
TAG="e2etag$RUN"
t="$(echo "$profile" | token_from)"
c="$(code a -X POST "$BASE/Profile/UpdateProfile" --data-urlencode "__RequestVerificationToken=$t" \
  --data-urlencode "UserId=$A_ID" --data-urlencode "DisplayName=$A_NAME" --data-urlencode "Email=$A_MAIL" \
  --data-urlencode "About=I like sports" --data-urlencode "AvatarUrl=https://example.com/a.png" \
  --data-urlencode "Tags=$TAG" --data-urlencode "Interests=football")"
[ "$c" = "302" ] || fail "update profile returned $c"
contains "$(req a "$BASE/Profile/Index")" "$TAG" || fail "profile does not show the new tag"
ok "profile edit is saved"

# 14. people page and search
[ "$(code a "$BASE/People/Index")" = "200" ] || fail "people page"
req a -G "$BASE/People/Search" --data-urlencode "q=$TAG" | jq -e --arg id "$A_ID" 'map(.id) | index($id) != null' > /dev/null || fail "people search by tag does not find A"
ok "people page lists users, search finds A by tag"

# 15. reviews after the activity date: post review, anonymous direct review, update it
PAST_T="Past $RUN"
PASTP="$(create_post a "$PAST_T" owner 5 "$PAST" "$YESTERDAY")"
must_succeed "$(form_post b /Review/Submit --data-urlencode "postId=$PASTP" --data-urlencode "revieweeId=$A_ID" --data-urlencode "revieweeName=$A_NAME" --data-urlencode "rating=5" --data-urlencode "comment=great")" "post review"
must_refuse "$(form_post b /Review/Submit --data-urlencode "postId=$FIFO" --data-urlencode "revieweeId=$A_ID" --data-urlencode "revieweeName=$A_NAME" --data-urlencode "rating=5")" "review before the activity date"
must_succeed "$(form_post c /Review/Submit --data-urlencode "revieweeId=$A_ID" --data-urlencode "revieweeName=$A_NAME" --data-urlencode "rating=4" --data-urlencode "comment=nice" --data-urlencode "isAnonymous=true")" "direct anonymous review"
must_succeed "$(form_post c /Review/Update --data-urlencode "revieweeId=$A_ID" --data-urlencode "rating=2" --data-urlencode "comment=updated" --data-urlencode "isAnonymous=true")" "update direct review"
contains "$(req a "$BASE/Profile/Index")" "Anonymous User" || fail "anonymous review does not show \"Anonymous User\""
ok "reviews: after the activity only, anonymous review shows \"Anonymous User\", update works"

# 16. a post whose deadline has passed becomes Expired (expiry job runs every 30 s)
for i in $(seq 1 30); do
  [ "$(search_status "$PAST_T")" = "Expired" ] && break
  [ "$i" = 30 ] && fail "post with a past deadline did not become Expired in 90 s"
  sleep 3
done
must_succeed "$(form_post a /ActivityPost/ClosePost --data-urlencode "id=$PASTP")" "close expired post"
must_refuse "$(form_post a /ActivityPost/RestorePost --data-urlencode "id=$PASTP")" "restore of an expired post"
ok "post with a past deadline becomes Expired, restore of an expired post is blocked"

# 17. mark read and mark all read
first="$(req a "$BASE/Notification/GetUnread" | jq -r '.[0].id // .[0].Id')"
[ -n "$first" ] && [ "$first" != "null" ] || fail "A has no unread notification to mark"
must_succeed "$(req a -X POST "$BASE/Notification/MarkRead" -H "RequestVerificationToken: $(tok a)" --data-urlencode "id=$first")" "mark read"
req a "$BASE/Notification/GetUnread" | jq -e --argjson id "$first" 'map(.id // .Id) | index($id) == null' > /dev/null || fail "marked notification is still unread"
must_succeed "$(req a -X POST "$BASE/Notification/MarkAllRead" -H "RequestVerificationToken: $(tok a)")" "mark all read"
req a "$BASE/Notification/GetUnread" | jq -e 'length == 0' > /dev/null || fail "notifications left after mark all read"
ok "mark read and mark all read"

# 18. /version on the web (the APIs are checked by the CI job directly)
req anon "$BASE/version" | jq -e '.version' > /dev/null || fail "/version"
ok "/version answers"

echo
echo "Feature parity test passed: $N of 18 checks."
