SHELL := /bin/bash

.PHONY: help init up up-ui down logs ps health reconfigure reset

help:
	@echo "omni-stack targets:"
	@echo "  make init          Prepare .env (secrets, paths) + render Hermes config, don't start"
	@echo "  make up            Prepare and start the stack (OmniRoute + OpenHands + Hermes)"
	@echo "  make up-ui         Also start the Hermes web dashboard (:9119)"
	@echo "  make up-public     Expose OpenHands (:12000) + OmniRoute (:12001) on the sandbox host"
	@echo "  make ps            Show container status"
	@echo "  make logs          Follow all container logs"
	@echo "  make health        Probe OmniRoute /healthz"
	@echo "  make reconfigure   Re-render hermes/config.yaml from .env and restart"
	@echo "  make down          Stop the stack (keeps volumes/data)"
	@echo "  make reset         Stop and DELETE volumes (destroys OmniRoute + OpenHands data)"

init:
	@INIT_ONLY=1 ./scripts/up.sh

up:
	@./scripts/up.sh

up-ui:
	@./scripts/up.sh -f docker-compose.yml -f docker-compose.ui.yml

up-public:
	@./scripts/up.sh -f docker-compose.yml -f docker-compose.ui.yml -f docker-compose.expose.yml

ps:
	@docker compose ps

logs:
	@docker compose logs -f --tail=200

health:
	@curl -fsS http://127.0.0.1:20128/healthz && echo " omniroute: OK" || echo "omniroute: not ready"

reconfigure:
	@rm -f hermes/config.yaml && ./scripts/up.sh

down:
	@docker compose down

reset:
	@docker compose down -v
