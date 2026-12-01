#!/usr/bin/env bash
# Prove hooks.js against real n8n images, before an n8n bump merges.
#
#   test/run.sh                  # the version pinned in docker-compose.yml
#   test/run.sh 3.5.0 2.46.7     # explicit versions; "latest" works too
#   HOOK=/path/to/hooks.js test/run.sh 3.5.0
#
# WHY. hooks.js reaches into n8n by absolute path, and n8n moves those paths
# between minors (2.45.x removed the file the hook used to require, and n8n
# exited at startup). Checking that a path exists is not enough, so this runs
# the hook: n8n starts with it loaded, the OIDC login redirects, the callback
# issues a session cookie, n8n accepts that cookie on authenticated routes, the
# first SSO user claims the instance owner and the second one becomes a member.
#
# Needs podman or docker (ENGINE=docker|podman, default: podman if installed).
# It uses a throwaway SQLite database inside throwaway containers and touches
# no host and no real identity provider.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
hook=${HOOK:-$here/../hooks.js}
compose=$here/../docker-compose.yml
port=${PORT:-5678}
image=${IMAGE:-docker.n8n.io/n8nio/n8n}
engine=${ENGINE:-$(command -v podman >/dev/null && echo podman || echo docker)}
base=http://127.0.0.1:$port

if [ $# -eq 0 ]; then
  v=$(sed -n 's#^[[:space:]]*image:[[:space:]]*docker.n8n.io/n8nio/n8n:\([0-9][0-9.]*\).*#\1#p' "$compose" | head -n1)
  [ -n "$v" ] || { echo "no n8n image pin found in $compose" >&2; exit 2; }
  set -- "$v"
fi

name=oidc-hook-test
cleanup() { $engine rm -f "$name-n8n" "$name-idp" >/dev/null 2>&1 || true; }
trap cleanup EXIT
logs() { $engine logs "$name-n8n" 2>&1 | grep -E "$1" | head -5 || true; }

# login <user> <workdir>: full OIDC round-trip, leaves the session in <workdir>/<user>.jar.
# Prints nothing on success, the reason on failure.
login() {
  local jar=$2/$1.jar state
  curl -s -o /dev/null -D "$2/$1.login" -c "$jar" "$base/auth/oidc/login"
  state=$(grep -i '^location' "$2/$1.login" | sed -E 's/.*[?&]state=([a-f0-9]+).*/\1/' | tr -d '\r' || true)
  [ -n "$state" ] || { echo "/auth/oidc/login did not redirect to the provider"; return; }
  curl -s -o /dev/null -D "$2/$1.cb" -b "$jar" -c "$jar" "$base/auth/oidc/callback?code=$1&state=$state"
  grep -q 'n8n-auth=' "$2/$1.cb" ||
    echo "callback issued no session cookie: $(grep -i '^location' "$2/$1.cb" | tr -d '\r')"
}
role() { curl -s -b "$2/$1.jar" "$base/rest/login" | grep -o '"role":"[^"]*"' | head -n1 | cut -d'"' -f4; }

fails=0
for version in "$@"; do
  img=$image:$version
  echo "=== n8n $version ($engine)"
  cleanup
  $engine pull -q "$img" >/dev/null
  echo "    image $($engine image inspect -f '{{index .RepoDigests 0}}' "$img" 2>/dev/null || echo "$img")"
  $engine run -d --name "$name-idp" -p "$port:5678" --entrypoint node \
    -v "$here/idp.js:/idp.js:ro" "$img" /idp.js </dev/null >/dev/null
  # N8N_ADDITIONAL_NON_UI_ROUTES=auth matches production: without it n8n's SPA
  # fallback answers /auth/oidc/* with index.html before the hook's routes.
  $engine run -d --name "$name-n8n" --network "container:$name-idp" \
    -v "$hook:/opt/n8n-oidc/hooks.js:ro" \
    -e EXTERNAL_HOOK_FILES=/opt/n8n-oidc/hooks.js -e N8N_ENCRYPTION_KEY=test \
    -e N8N_ADDITIONAL_NON_UI_ROUTES=auth -e N8N_SECURE_COOKIE=false \
    -e EXTERNAL_FRONTEND_HOOKS_URLS=/assets/oidc-frontend-hook.js \
    -e N8N_DIAGNOSTICS_ENABLED=false \
    -e OIDC_ISSUER_URL=http://127.0.0.1:9999 -e OIDC_CLIENT_ID=t -e OIDC_CLIENT_SECRET=t \
    -e "OIDC_REDIRECT_URI=$base/auth/oidc/callback" \
    "$img" </dev/null >/dev/null

  up=0
  for _ in $(seq 1 60); do
    if curl -sf "$base/healthz" >/dev/null; then up=1; break; fi
    sleep 3
  done
  if [ $up -eq 0 ]; then
    echo "FAIL  n8n did not start with the hook"
    logs "Cannot find module|Error:|External hook|failed|OIDC Hook"
    fails=$((fails + 1)); continue
  fi
  # n8n listens before it runs the ready hooks, so /healthz can answer for a
  # moment and then the process exits on a hook that throws. Let it get past
  # that, then require the container to still be running.
  sleep 8
  if [ "$($engine inspect -f '{{.State.Running}}' "$name-n8n" 2>/dev/null)" != true ]; then
    echo "FAIL  n8n started and then exited (the hook threw in n8n.ready?)"
    logs "Cannot find module|Error:|External hook|failed|OIDC Hook"
    fails=$((fails + 1)); continue
  fi
  if ! $engine logs "$name-n8n" 2>&1 | grep -q 'OIDC routes registered'; then
    echo "FAIL  the hook did not register its routes"
    logs "OIDC Hook|External hook|Error"
    fails=$((fails + 1)); continue
  fi

  work=$(mktemp -d)
  err=$(login alice "$work")
  [ -z "$err" ] && err2=$(login bob "$work") || err2=
  if [ -n "$err$err2" ]; then
    echo "FAIL  $err$err2"
    logs "Callback error|OIDC Hook"
    fails=$((fails + 1)); continue
  fi
  a=$(curl -s -b "$work/alice.jar" -o /dev/null -w '%{http_code}' "$base/rest/login")
  b=$(curl -s -b "$work/alice.jar" -o /dev/null -w '%{http_code}' "$base/rest/workflows")
  c=$(curl -s -o /dev/null -w '%{http_code}' "$base/rest/login")
  ra=$(role alice "$work"); rb=$(role bob "$work")
  fe=$(curl -s -o /dev/null -w '%{http_code} %{content_type}' "$base/assets/oidc-frontend-hook.js")
  sso=$(curl -s "$base/rest/settings" | grep -c '"loginUrl":"/auth/oidc/login"' || true)
  if [ "$a" = 200 ] && [ "$b" = 200 ] && [ "$c" = 401 ] &&
     [ "$ra" = global:owner ] && [ "$rb" = global:member ] &&
     [ "${fe%% *}" = 200 ] && [[ "$fe" == *javascript* ]]; then
    echo "PASS  startup, redirect, cookie accepted (login $a, workflows $b, no-cookie $c), roles alice=$ra bob=$rb, frontend hook $fe, settings sso=$sso (informational)"
  else
    echo "FAIL  login $a, workflows $b, no-cookie $c, roles alice=$ra bob=$rb, frontend hook '$fe', settings sso=$sso"
    logs "Callback error|OIDC Hook|Error"
    fails=$((fails + 1))
  fi
done

[ "$fails" -eq 0 ]
