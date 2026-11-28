# AGENTS.md — omni-stack operations memory

Purpose: one docker-compose stack wiring OmniRoute (LLM gateway) + OpenHands (self-hosted) + Hermes.

## Verified component facts (do not change without re-checking upstream)
- OmniRoute image `cheaperinference/omniroute:latest`. Dashboard **and** the OpenAI-compatible proxy
  are on **:20128** (`/v1`); `:20129` is the server-to-server API; `:20132` live WS. Needs Redis.
  Env: `DATA_DIR=/app/data`, `REDIS_URL`, `JWT_SECRET`, `API_KEY_SECRET`, `INITIAL_PASSWORD`,
  `REQUIRE_API_KEY`, `APP_BIND_HOST`, `OMNIROUTE_MEMORY_MB`. Healthcheck: `node healthcheck.mjs`;
  `/healthz` is public. `/v1/models` needs a credential even when `REQUIRE_API_KEY=false`;
  `/v1/chat/completions` does not. `sk-omniroute-local` is a magic local-bypass token in this build.
  Keys are created headlessly: `POST /api/auth/login {password}` → `auth_token` cookie →
  `POST /api/keys {name}` → `{key}`. `scripts/up.sh` automates this.
- OpenHands classic image `ghcr.io/all-hands-ai/openhands:0.9` is **v0.9.8**; runtime image
  `ghcr.io/all-hands-ai/runtime:0.9-nikolaik`. Needs `/var/run/docker.sock`, `extra_hosts
  host.docker.internal:host-gateway`, `WORKSPACE_MOUNT_PATH=<abs host path>` mounted at
  `/opt/workspace_base`, `SANDBOX_USER_ID`, `SANDBOX_RUNTIME_CONTAINER_IMAGE`. LLM via
  `LLM_MODEL=openai/<id>`, `LLM_BASE_URL`, `LLM_API_KEY`, `CUSTOM_LLM_PROVIDER=openai`. App on :3000.
  Its `/api/*` is JWT-gated; the browser UI mints its own token over the websocket, so no extra env.
- Hermes image `nousresearch/hermes-agent:stable` (v0.23.x). `HERMES_HOME=/opt/data` (mount
  `./hermes`). Gateway: `command: ["gateway","run"]`, supervised by s6. Config `config.yaml` with
  `model.provider: custom`, `default`, `base_url`, `api_mode: chat_completions`, `key_env`. Secrets in
  `.env`. Dashboard is an s6 service: set `HERMES_DASHBOARD=1` + basic-auth vars + `API_SERVER_ENABLED`
  (binds non-loopback → fails closed without an auth provider). `-z` one-shot errors
  `service_manager_unavailable` when exec'd; use dashboard/messaging. First boot runs a bounded (300s)
  default-plugin git clone; needs GitHub.

## Repo conventions
- `scripts/up.sh` is the single bootstrap path: fills secrets/paths/UIDs, renders
  `hermes/config.yaml` (auto-syncs when `OMNI_MODEL` changes), provisions the OmniRoute key, starts.
- UID/GID fields are intentionally blank in `.env.example` — auto-filled from the host user so the
  Hermes container chowns `./hermes` to the right owner.
- Keep all published ports on `127.0.0.1`.
- `make up-ui` uses `docker-compose.ui.yml` overlay (not a compose profile) to add the dashboard.

## Validation used
- `docker compose config -q` and `docker compose -f docker-compose.yml -f docker-compose.ui.yml config -q`.
- End-to-end: OmniRoute `/healthz` 200, key provisioned, both agents reach `http://omniroute:20128/v1/models`
  (200), OpenHands `:3000` 200, Hermes dashboard `:9119` → 302 to `/login` page.
