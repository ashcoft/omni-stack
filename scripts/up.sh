#!/usr/bin/env bash
#
# Bring up (or just prepare) the omni-stack.
#   ./scripts/up.sh                 # prepare + provision key + docker compose up -d
#   ./scripts/up.sh -f docker-compose.yml -f docker-compose.ui.yml   # + Hermes UI
#   INIT_ONLY=1 ./scripts/up.sh     # prepare files only, do not start
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OMNI_HOST_URL="http://127.0.0.1:20128"

need() { command -v "$1" >/dev/null 2>&1 || { echo "ERROR: '$1' is required but not installed." >&2; exit 1; }; }
need docker
need awk
need curl
need openssl
docker compose version >/dev/null 2>&1 || { echo "ERROR: Docker Compose v2 ('docker compose') is required." >&2; exit 1; }

# ── .env ─────────────────────────────────────────────────────────────────────
if [ ! -f .env ]; then
  cp .env.example .env
  echo "[init] created .env from .env.example"
fi

get_env() { grep -E "^$1=" .env 2>/dev/null | tail -n1 | cut -d= -f2- || true; }

# set KEY=VALUE, replacing an existing line or appending if absent
upsert() {
  local key="$1" val="$2" file="${3:-.env}"
  if grep -q -E "^${key}=" "$file" 2>/dev/null; then
    awk -v k="$key" -v v="$val" '
      BEGIN { done = 0 }
      $0 ~ ("^" k "=") && !done { print k "=" v; done = 1; next }
      { print }
      END { if (!done) print k "=" v }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
  else
    printf '%s=%s\n' "$key" "$val" >> "$file"
  fi
}

# ── Secrets ──────────────────────────────────────────────────────────────────
jwt="$(get_env JWT_SECRET)"
if [ -z "$jwt" ]; then jwt="$(openssl rand -base64 48 | tr -d '\n')"; upsert JWT_SECRET "$jwt"; echo "[init] generated JWT_SECRET"; fi
apikey="$(get_env API_KEY_SECRET)"
if [ -z "$apikey" ]; then apikey="$(openssl rand -hex 32)"; upsert API_KEY_SECRET "$apikey"; echo "[init] generated API_KEY_SECRET"; fi
initpw="$(get_env INITIAL_PASSWORD)"
if [ -z "$initpw" ]; then initpw="$(openssl rand -base64 18 | tr -d '\n')"; upsert INITIAL_PASSWORD "$initpw"; echo "[init] generated INITIAL_PASSWORD"; fi

# Hermes dashboard / API-server secrets (used only by `make up-ui`)
if [ -z "$(get_env HERMES_DASHBOARD_BASIC_AUTH_USERNAME)" ]; then
  upsert HERMES_DASHBOARD_BASIC_AUTH_USERNAME admin
fi
if [ -z "$(get_env HERMES_DASHBOARD_BASIC_AUTH_PASSWORD)" ]; then
  upsert HERMES_DASHBOARD_BASIC_AUTH_PASSWORD "$(openssl rand -base64 12 | tr -d '\n')"
  echo "[init] generated Hermes dashboard password (see .env)"
fi
if [ -z "$(get_env HERMES_DASHBOARD_BASIC_AUTH_SECRET)" ]; then
  upsert HERMES_DASHBOARD_BASIC_AUTH_SECRET "$(openssl rand -hex 32)"
fi
if [ -z "$(get_env HERMES_API_SERVER_KEY)" ]; then
  upsert HERMES_API_SERVER_KEY "$(openssl rand -hex 24)"
fi

# ── Workspace (must be an absolute host path) ────────────────────────────────
ws="$(get_env OPENHANDS_WORKSPACE_PATH)"
if [ -z "$ws" ] || [ "$ws" = "/absolute/path/to/workspace" ]; then
  ws="$ROOT/workspace"; upsert OPENHANDS_WORKSPACE_PATH "$ws"
fi
case "$ws" in /*) ;; *) ws="$ROOT/$ws"; upsert OPENHANDS_WORKSPACE_PATH "$ws" ;; esac
mkdir -p "$ws"

# ── UIDs / GIDs ──────────────────────────────────────────────────────────────
sanuid="$(get_env SANDBOX_USER_ID)"; [ -n "$sanuid" ] || { sanuid="$(id -u)"; upsert SANDBOX_USER_ID "$sanuid"; }
huid="$(get_env HERMES_UID)";         [ -n "$huid" ]   || { huid="$(id -u)";   upsert HERMES_UID "$huid"; }
hgid="$(get_env HERMES_GID)";         [ -n "$hgid" ]   || { hgid="$(id -g)";   upsert HERMES_GID "$hgid"; }
dgid="$(get_env DOCKER_GID)"
if [ -z "$dgid" ] || [ "$dgid" = "999" ]; then
  if [ -S /var/run/docker.sock ]; then
    dgid="$(stat -c '%g' /var/run/docker.sock 2>/dev/null || echo 999)"
    upsert DOCKER_GID "$dgid"
  fi
fi

# ── Render Hermes config (missing, template, or OMNI_MODEL changed) ──────────
omni_model="$(get_env OMNI_MODEL)"
omni_base="$(get_env OMNI_BASE_URL)"
need_render=0
[ -f hermes/config.yaml ] || need_render=1
if grep -q "__OMNI_MODEL__" hermes/config.yaml 2>/dev/null; then need_render=1; fi
if [ -f hermes/config.yaml ] && ! grep -q "__OMNI_MODEL__" hermes/config.yaml 2>/dev/null; then
  cur_model="$(awk '/^[[:space:]]*default:/{sub(/^[[:space:]]*default:[[:space:]]*/,""); gsub(/^"|"$/,""); print; exit}' hermes/config.yaml)"
  [ "$cur_model" = "$omni_model" ] || need_render=1
fi
if [ "$need_render" = 1 ]; then
  awk -v m="$omni_model" -v b="$omni_base" '
    { gsub(/__OMNI_MODEL__/, m); gsub(/__OMNI_BASE_URL__/, b); print }
  ' hermes/config.yaml.tmpl > hermes/config.yaml
  echo "[init] rendered hermes/config.yaml (model=${omni_model}, base=${omni_base})"
fi

chmod 600 .env 2>/dev/null || true

if [ "${INIT_ONLY:-0}" = "1" ]; then
  echo "[init] prepared .env, hermes/config.yaml and workspace at $ws"
  exit 0
fi

# ── Start OmniRoute first so we can provision an API key ─────────────────────
echo "[up] starting OmniRoute (redis + omniroute) ..."
docker compose up -d redis omniroute

wait_health() {
  local tries="${WAIT_SECONDS:-180}" i
  for ((i = 0; i < tries; i += 3)); do
    if curl -fsS -m 3 "$OMNI_HOST_URL/healthz" >/dev/null 2>&1; then return 0; fi
    sleep 3
  done
  return 1
}

key_valid() {
  [ -n "${1:-}" ] || return 1
  [ "$(curl -s -o /dev/null -w '%{http_code}' -m 5 -H "Authorization: Bearer $1" "$OMNI_HOST_URL/v1/models")" = "200" ]
}

provision_key() {
  local pw jar resp newkey
  pw="$(get_env INITIAL_PASSWORD)"
  jar="$(mktemp)"
  if ! curl -fsS -m 10 -c "$jar" -X POST "$OMNI_HOST_URL/api/auth/login" \
        -H 'Content-Type: application/json' -d "{\"password\":\"$pw\"}" >/dev/null 2>&1; then
    rm -f "$jar"; echo "[key] WARN: could not log in to OmniRoute (INITIAL_PASSWORD changed?)" >&2; return 1
  fi
  resp="$(curl -fsS -m 10 -b "$jar" -X POST "$OMNI_HOST_URL/api/keys" \
            -H 'Content-Type: application/json' -d '{"name":"omni-stack"}' 2>/dev/null || true)"
  rm -f "$jar"
  newkey="$(printf '%s' "$resp" | sed -n 's/.*"key"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
  if [ -z "$newkey" ]; then echo "[key] WARN: OmniRoute key creation failed" >&2; return 1; fi
  upsert OMNIROUTE_API_KEY "$newkey"
  OMNIROUTE_API_KEY="$newkey"; export OMNIROUTE_API_KEY
  echo "[key] provisioned a new OmniRoute API key"
  return 0
}

if wait_health; then
  echo "[ok] OmniRoute is healthy at $OMNI_HOST_URL"
  cur_key="$(get_env OMNIROUTE_API_KEY)"
  if [ -n "$cur_key" ] && [ "$cur_key" != "sk-omniroute-local" ] && key_valid "$cur_key"; then
    echo "[key] existing OmniRoute API key is valid"
  else
    provision_key || echo "[key] continuing with the placeholder key (chat works while REQUIRE_API_KEY=false)"
  fi
else
  echo "[warn] OmniRoute did not report healthy within ${WAIT_SECONDS:-180}s; skipping key provisioning." >&2
  echo "       Check logs: docker compose logs omniroute" >&2
fi

# ── Keep Hermes .env in sync with the (possibly new) key ────────────────────
omni_key="$(get_env OMNIROUTE_API_KEY)"; [ -n "$omni_key" ] || omni_key="sk-omniroute-local"
[ -f hermes/.env ] || : > hermes/.env
upsert OMNIROUTE_API_KEY "$omni_key" hermes/.env
chmod 600 hermes/.env 2>/dev/null || true

# ── Start everything (agents pick up the key from .env / hermes/.env) ───────
if [ "${KEY_ONLY:-0}" = "1" ]; then
  echo "[key] KEY_ONLY=1 — OmniRoute is up and key provisioning is done; not starting the agents."
  exit 0
fi

echo "[up] starting full stack ..."
docker compose "$@" up -d

cat <<EOF

────────────────────────────────────────────────────────────────
 omni-stack is up. Loopback-only endpoints:
   OmniRoute dashboard : http://127.0.0.1:20128
   OpenHands           : http://127.0.0.1:3000
   Hermes dashboard    : http://127.0.0.1:9119   (make up-ui)
   OmniRoute health    : http://127.0.0.1:20128/healthz

 One manual step remains — give OmniRoute an upstream provider:
   1. Open http://127.0.0.1:20128 and log in
      (password = INITIAL_PASSWORD in .env).
   2. Under Providers, add at least one provider + its API key.
      (Until then, /v1/models lists models but chat fails with
       "No active credentials for provider ...".)
   3. Both agents use OMNI_MODEL=$(get_env OMNI_MODEL) through OmniRoute.
      To switch models, edit OMNI_MODEL in .env and run: make up
      (the Hermes config is re-rendered automatically).
────────────────────────────────────────────────────────────────
EOF
