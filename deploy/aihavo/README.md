# ai.havo.co.id — Open WebUI + Hermes agent + OmniRoute

Live deployment of a **no-local-model** stack:

```
Browser ──https──► nginx (ai.havo.co.id) ──► Open WebUI :8088
                                               │
                                               │ OpenAI-compatible /v1
                                               ▼
                                          Hermes agent :8642
                                               │  model.provider=custom
                                               ▼
                                          OmniRoute :20128  ──► external providers
                                          (holds the API keys, routing, fallback)
```

- **Open WebUI** — the chat frontend at `https://ai.havo.co.id`.
- **Hermes** — the agent. Its OpenAI-compatible API server (`:8642`, internal only) is
  what Open WebUI talks to. Hermes forwards model calls to OmniRoute.
- **OmniRoute** — the single gateway holding provider credentials (`:20128`, dashboard + `/v1`).
- **No Ollama/vLLM**: `ENABLE_OLLAMA_API=false`, no local model container. All models come
  from providers connected in OmniRoute.

This is deployed as the **existing Portainer stack `openwebui` (id 64)** on the `local`
endpoint (project name `openwebui`). The old `openwebui_open-webui` and `openwebui_ollama`
volumes are left untouched; this stack uses fresh volumes.

## Services

| Service | Image | Ports | Notes |
|---|---|---|---|
| `open-webui` | `ghcr.io/open-webui/open-webui:main` | `127.0.0.1:8088 -> 8080` | frontend; nginx proxies `ai.havo.co.id` here |
| `hermes` | `nousresearch/hermes-agent:stable` | internal `8642` | OpenAI-compatible API server + agent |
| `omniroute` | `cheaperinference/omniroute:latest-web` | `20128` | dashboard + `/v1`; `REQUIRE_API_KEY=true` |
| `redis` | `redis:8-alpine` | internal | OmniRoute rate limiter |
| `hermes-init` | `alpine:3.20` | – | one-shot: writes `config.yaml` into the Hermes volume |
| `omniroute-key-init` | `alpine:3.20` | – | one-shot: logs into OmniRoute and writes a real API key into Hermes' `.env` |

Volumes: `webui-data`, `hermes-data`, `omniroute-data`, `omniroute-redis`.

## Stack environment variables (set in Portainer, not in this file)

| Name | Purpose |
|---|---|
| `OMNIROUTE_JWT_SECRET` | OmniRoute session signing (e.g. `openssl rand -base64 48`) |
| `OMNIROUTE_API_KEY_SECRET` | OmniRoute key-at-rest encryption (`openssl rand -hex 32`) |
| `OMNIROUTE_INITIAL_PASSWORD` | OmniRoute dashboard password (also seeds `omniroute-key-init`) |
| `HERMES_API_SERVER_KEY` | Bearer key Open WebUI uses for Hermes (`:8642`) |
| `WEBUI_SECRET_KEY` | Open WebUI session secret (`openssl rand -hex 32`) |
| `OMNI_MODEL` | Model id Hermes requests from OmniRoute (default `auto/best-coding`) |
| `OMNI_BASE_URL` | `http://omniroute:20128/v1` |

How the wiring is done:

- Open WebUI: `OPENAI_API_BASE_URL`/`OPENAI_API_BASE_URLS = http://hermes:8642/v1`,
  `OPENAI_API_KEY`/`OPENAI_API_KEYS = ${HERMES_API_SERVER_KEY}`, `ENABLE_OLLAMA_API=false`.
- Hermes: `API_SERVER_ENABLED=true`, `API_SERVER_HOST=0.0.0.0` (container-internal),
  `API_SERVER_KEY=${HERMES_API_SERVER_KEY}`. `hermes-init` writes:
  ```yaml
  model:
    provider: custom
    default: "<OMNI_MODEL>"
    base_url: "http://omniroute:20128/v1"
    api_mode: chat_completions
    key_env: OMNIROUTE_API_KEY
  ```
- `omniroute-key-init` logs into OmniRoute with `OMNIROUTE_INITIAL_PASSWORD`, creates an API
  key, and writes `OMNIROUTE_API_KEY=...` to the Hermes volume (`/opt/data/.env`).
- OmniRoute has `REQUIRE_API_KEY=true`, so `/v1` is not anonymous.

## One-time setup after deploy

1. **Connect a provider in OmniRoute** (no local models):
   - Open `https://hermes.havo.co.id/dashboard` (or `http://<server-ip>:20128/dashboard`)
   - Log in with `OMNIROUTE_INITIAL_PASSWORD`.
   - **Providers → add** OpenAI / Anthropic / OpenRouter / Gemini / … and paste its API key.
   - `auto/best-coding` (the default) routes across whatever providers are connected.
2. **Create the Open WebUI admin**:
   - Open `https://ai.havo.co.id/auth` → Sign up. The first account becomes admin.
   - Models should list `hermes-agent`; chatting sends the turn through Hermes → OmniRoute.
3. After the admin exists, set `ENABLE_SIGNUP=false` and redeploy if you want to close signups.

To pin a specific model instead of `auto/best-coding`: set `OMNI_MODEL` in the Portainer
stack environment to an id from `http://<server-ip>:20128/v1/models`, then redeploy.

## Free combo (NVIDIA + Cloudflare Playground)

Combo **`free`** uses `priority` fallback and contains only API/browser providers — **no
web-session providers** (the combo tester skips those, which is why DuckDuckGo was removed):

- **NVIDIA NIM (`nvidia/*`)** primary — `nvidia/nvidia/nemotron-3-ultra-550b-a55b`
  (requires an `NVIDIA_API_KEY` connection)
- **Cloudflare Playground (`cfp/*`)** fallback — `openai/gpt-oss-120b`,
  `deepseek-ai/deepseek-v4-flash-0731`, `deepseek-ai/deepseek-v4-pro-0813`,
  `zai-org/glm-4.7-flash`, `zai-org/glm-5.2`, `moonshotai/kimi-k2.6`,
  `google/gemma-4-26b-a4b-it`, `qwen/qwen2.5-coder-32b-instruct`,
  `deepseek-ai/deepseek-r1-distill-qwen-32b`

`cfp` is browser-backed, so OmniRoute must run the **`cheaperinference/omniroute:latest-web`** image
(Chromium/Playwright); the base image fails it with “needs Playwright”. The stack uses `latest-web`
and an 8192 MB heap.

It is exposed in Open WebUI as a second OpenAI connection pointing at `http://omniroute:20128/v1`,
restricted to `model_ids: ["free"]`. Open WebUI therefore lists two models:

- **`hermes-agent`** — the agent (Open WebUI → Hermes → OmniRoute `OMNI_MODEL`)
- **`free`** — this free combo (Open WebUI → OmniRoute directly)

Recreate the combo with (see `free-combo.json`):

```bash
curl -b omniroute-cookies -X POST https://hermes.havo.co.id/api/combos \
  -H 'Content-Type: application/json' --data @free-combo.json
```

> Provider-account notes:
> - **NVIDIA NIM**: free credits with an `nvapi-…` key; Nemotron Ultra is the primary.
> - **OpenRouter**: keys from a **BYOK-only** workspace get HTTP 404 “BYOK capacity” for hosted
>   `:free` models. Use a non-BYOK key / add credits, or leave OpenRouter out.
> - **z.ai**: a key that only works on `api.z.ai/api/paas/v4` cannot use OmniRoute's `zai` provider
>   (it targets the coding-plan endpoint), and GLM-4.7-flash needs `thinking:{type:"disabled"}`,
>   which the generic OpenAI-compatible node does not inject. So z.ai is not in the combo.
> - Some Cloudflare models duplicate tokens or emit tool-call text; only verified-clean models are
>   listed.

To make the **agent** itself use the free combo, set `OMNI_MODEL=free` in the Portainer stack
environment and redeploy (`hermes-init` rewrites `config.yaml`).

## Skills Manager tool + skills (Open WebUI)

Installed into **Workspace → Tools**:

- **`openwebui_skills_manager`** — Fu-Jie's [OpenWebUI Skills Manager](https://openwebui.com/posts/openwebui_skills_manager_tool_b4bce8e4)
  v0.3.4. It manages native Workspace Skills and installs `SKILL.md` packages from GitHub / Hugging Face URLs.
  Valves set: `SHOW_STATUS=true`, `REQUIRE_CONFIRMATION=false`, `ALLOW_OVERWRITE_ON_CREATE=true`,
  `TRUSTED_DOMAINS=github.com,huggingface.co,githubusercontent.com`.

Installed skills (**Workspace → Skills**): `docker`, `docx`, `xlsx`, `pdf`, `pptx`, `mcp-builder`,
`frontend-design`, `webapp-testing`, `skill-creator`.

A workspace model **Free + Skills** (`free-skills`) wraps the `free` model with the Skills Manager
tool and all 9 skills attached, so you can select it directly in Open WebUI.

Try in chat:

- "List my skills"
- "Install all skills from https://github.com/anthropics/skills"
- "Install skill from https://github.com/anthropics/skills/tree/main/skills/xlsx"
- "Create a skill named meeting-notes with content ..."

> GitHub: the tool fetches **public** GitHub URLs and uses `api.github.com` for directory discovery.
> v0.3.4 has no GitHub-token valve; for private repos or higher rate limits, a small patch adding a
> token valve is needed.

## nginx

`nginx-ai.havo.co.id.conf` is the `sites-available/ai.havo.co.id` vhost. It proxies
`https://ai.havo.co.id` to `127.0.0.1:8088` with WebSocket upgrade, `client_max_body_size 100m`,
3600s read/send timeouts and `proxy_buffering off` for streaming. Reload with
`nginx -t && systemctl reload nginx` (or Webmin → Nginx → Apply Changes).

`nginx-hermes.havo.co.id.conf` is the `sites-available/hermes.havo.co.id` vhost. It redirects
HTTP to HTTPS and proxies `https://hermes.havo.co.id` to OmniRoute at `127.0.0.1:20128`, so the
gateway dashboard is reachable at `https://hermes.havo.co.id/dashboard`.

Certificate: the server's `/root/script/cert.sh` (SSL Consolidator) manages the `havo.co.id`
Let's Encrypt certificate. `hermes.havo.co.id` was added to its `HAVO_DOMAINS` list and the cert was
expanded with `cert.sh` (menu option 2, HAVO only), so renewals include it. The `hermes` vhost uses
`/etc/letsencrypt/live/havo.co.id/{fullchain,privkey}.pem`.


## Security / operations notes

- OmniRoute's dashboard on `:20128` is plain HTTP and reachable externally. It is
  password-protected and `/v1` requires an API key, but restrict `20128` at the firewall or
  put it behind HTTPS when you are done adding providers.
- Open WebUI signup is open until the first admin is created. Create it immediately, then
  disable signups.
- Hermes' API server (`:8642`) is **not** published; only Open WebUI can reach it over the
  compose network. Note Hermes logs a warning that its terminal backend is `local`
  (commands run inside its container, not the host).
- First boot logs `install out of sync (pnpm…)` and may spend a few minutes syncing the
  plugin catalog from GitHub; the gateway/API server run regardless.
- OmniRoute listens on `0.0.0.0:20128`; `redis` and `hermes` have no host ports.
