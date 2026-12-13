# coder.havo.co.id — OpenHands (self-hosted) replaces the old coder service

`coder.havo.co.id` used to proxy to a `code-server` container that was stopped, which is why
nginx answered **502** on every path. This directory replaces that service with **OpenHands**,
wired to **OmniRoute** for models.

**Deployed state on this host:** Portainer stack `coder` (id 34) now runs `openhands`
(image `ghcr.io/all-hands-ai/openhands:0.9`) on `127.0.0.1:8086` inside the
`openwebui_aihavo` network. The existing vhost already proxied `localhost:8086`, so nginx
needed no change: `https://coder.havo.co.id/` returns 200.

```
Browser ──https──► nginx (coder.havo.co.id) ──► OpenHands :3000
                                                    │ OpenAI-compatible /v1
                                                    ▼
                                               OmniRoute :20128 ──► providers
```

## Files

| File | Purpose |
|---|---|
| `docker-compose.yml` | OpenHands service, as deployed in stack `coder` |
| `nginx-coder.havo.co.id.conf` | reference vhost; the live one already points at `:8086` |
| `env.example` | the environment variables the stack expects |

## 1. Check what is actually there first

The 502 may simply be a stopped `openhands` container that already exists.

```bash
docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | grep -Ei 'openhands|coder'
ss -lntp | grep -E ':(3000|8443|8080)\b'
nginx -T | grep -B3 -A12 'server_name coder.havo.co.id'
```

- An `openhands` container exists but is stopped: `docker start openhands`, then go to step 4.
- Something else (Coder, code-server) holds 3000: stop it before deploying this stack.
- The vhost points at a port nothing listens on: that is the entire 502.

## 2. Deploy the stack

Portainer → **Stacks → Add stack → coder**, paste `docker-compose.yml`, and add the
variables from `env.example` under **Environment variables**. Or on the host:

```bash
cd /opt/coder && docker compose --env-file .env up -d
```

`OMNI_NETWORK` must be the Docker network that already carries OmniRoute
(`docker network ls | grep -i openwebui`; a stack network is usually `<stack>_default`).
OpenHands then reaches the gateway as `http://omniroute:20128/v1`.

If OmniRoute publishes `20128` on the host instead, leave `OMNI_NETWORK` unset and set
`OMNI_BASE_URL=http://host.docker.internal:20128/v1`.

## 3. Variables that matter

| Name | Purpose |
|---|---|
| `OMNI_BASE_URL` | `http://omniroute:20128/v1` (in-network) or `http://host.docker.internal:20128/v1` |
| `OMNIROUTE_API_KEY` | bearer key for `/v1`; OmniRoute runs with `REQUIRE_API_KEY=true` |
| `OMNI_MODEL` | model id OmniRoute serves, e.g. `auto/best-coding`; list with `curl -H "Authorization: Bearer $OMNIROUTE_API_KEY" $OMNI_BASE_URL/models` |
| `OPENHANDS_WORKSPACE_PATH` | absolute host path mounted into the sandbox as the workspace |
| `DOCKER_GID` | `stat -c %g /var/run/docker.sock` — OpenHands launches sandbox containers through it |
| `GITHUB_TOKEN` | optional; see the GitHub section |

Do **not** put the OpenHands Cloud API key here: it authenticates against
`app.all-hands.dev`, not against a self-hosted instance. Models come from OmniRoute.

## 4. nginx vhost (already in place on this host)

Only needed on a fresh host. On the current server the vhost exists and proxies `:8086`.

```bash
cp nginx-coder.havo.co.id.conf /etc/nginx/sites-available/coder.havo.co.id
ln -sf /etc/nginx/sites-available/coder.havo.co.id /etc/nginx/sites-enabled/
nginx -t && systemctl reload nginx
certbot --nginx -d coder.havo.co.id --redirect      # first run only
```

Verify from outside:

```bash
curl -sI https://coder.havo.co.id/ | head -3      # expect 200, not 502
```

## 5. Connect GitHub the way this agent does

Two shapes; pick one.

**A. Personal access token (fastest).** OpenHands UI → **Settings → GitHub → Add token**
with a fine-grained PAT limited to the repos it needs: Contents RW, Pull requests RW,
Workflows RW, Metadata R. It is stored in the `openhands-state` volume and survives
restarts. The compose file also passes `GITHUB_TOKEN`, which is what makes `git push`
work inside a conversation's sandbox.

**B. GitHub App (better for a shared instance).** Create an App with Contents, Pull
requests, Workflows and Issues permissions, install it on the `ashcoft` account, then set
`GITHUB_APP_ID`, `GITHUB_APP_PRIVATE_KEY` (PEM with escaped newlines) and
`GITHUB_APP_INSTALLATION_ID`. Tokens are minted per installation instead of one
long-lived PAT.

Either way the clone URL is plain HTTPS (`https://github.com/ashcoft/<repo>.git`); no SSH
key is required.

## 6. Skills and extensions

Skills load from the workspace, so they travel with the repository:

```
<workspace>/.openhands/skills/<skill-name>/SKILL.md     # project skills
<workspace>/.openhands/microagents/<name>.md            # repo context for every task
```

To give every conversation the same toolkit, copy them into the state volume once (they
persist across restarts):

```bash
docker cp ./skills/. openhands:/.openhands/skills/
docker cp ./microagents/. openhands:/.openhands/microagents/
```

Extensions/plugins are installed from **Settings → Extensions** in the UI and live in the
same state volume.

## 7. Verify the replacement

```bash
docker logs --tail=50 openhands          # expect "Uvicorn running on http://0.0.0.0:3000"
curl -sI https://coder.havo.co.id/      # 200
```

Then in the UI: start a conversation, confirm the model list comes from OmniRoute, and
clone a repository to prove the GitHub wiring.

## Notes

- OpenHands' internal `3000` is published on `127.0.0.1:8086` only; nginx is the sole public
  entry point. `3000` on the host belongs to Excalidraw, so do not reuse it.
- The sandbox runtime image is pinned to match the app image (`0.9` / `0.9-nikolaik`); keep
  the pair in step when upgrading.
- If `coder.havo.co.id` must stay a different product, publish this stack on another
  loopback port instead — change `127.0.0.1:3000:3000` and the `proxy_pass` together.
