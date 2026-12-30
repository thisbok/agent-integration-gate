# Integration test gate: claim, provenance check, scope, gate record, and pre-push check.
# Startup and test commands (build, up, smoke, api-test, api-scenarios) differ per project: edit the "project fills in" section.
# Every recipe that touches docker goes through scripts/, which load .env, .env.local, and the caller's
# environment in one place (scripts/lib.sh), so make and the scripts always agree on IT_PROJECT.
.PHONY: help claim release who code-check gate-record scope prepush install-hook public-scan test build up reset smoke api-test api-scenarios inventory local-up local-down local-test bench

export IT_KEY := $(or $(K),$(IT_KEY))
CLAIM_CHECK = @scripts/claim.sh check
# Test targets refuse to run on containers that are not the current commits (DESIGN.md F3)
CODE_CHECK = @scripts/code-check.sh >/dev/null || { echo "code-check FAIL: run make code-check K=$(IT_KEY) to see why"; exit 1; }

help:          ## list commands
	@grep -E "^[a-z-]+:.*##" Makefile | sed "s/:.*##/ :/"

# --- claim (AGENTS.md 2.1) ---
claim:         ## claim the environment (make claim K=<key> [N="note"] [WAIT=1] [ADOPT=1])
	@NOTE="$(N)" WAIT=$(or $(WAIT),0) ADOPT=$(or $(ADOPT),0) scripts/claim.sh claim
release:       ## release and stop containers (make release K=<key> [KEEP=1] [FORCE=1, only after the user approves])
	@KEEP=$(or $(KEEP),0) FORCE=$(or $(FORCE),0) scripts/claim.sh release
who:           ## who holds the environment, and how long it has been idle
	@scripts/claim.sh who
code-check:    ## are the running app containers the current commits of each *_DIR? (make code-check K=<key> [S="<services>"])
	@S="$(S)" scripts/code-check.sh
gate-record:   ## record the gate for the running commits; prepush requires it (make gate-record K=<key> [S="<services>"])
	@S="$(S)" scripts/gate-record.sh

# --- scope and pre-push (no claim needed) ---
scope:         ## compute gate scope from changed services (make scope C="ledger" [KIND="contract schema"])
	@test -n "$(C)" || { echo 'C="<changed service> ..." is required'; exit 2; }
	@python3 scripts/scope.py $(foreach k,$(or $(KIND),code),--kind $(k)) $(C)
prepush:       ## pre-push check (make prepush W=<worktree> [T=develop] [TEST=1] [OFFLINE=1])
	@test -n "$(W)" || { echo "W=<worktree path> is required"; exit 2; }
	@TEST=$(or $(TEST),0) OFFLINE=$(or $(OFFLINE),0) scripts/prepush-check.sh $(W) $(or $(T),develop)
install-hook:  ## install the pre-push hook in a service repository (make install-hook W=<repo>)
	@test -n "$(W)" || { echo "W=<repo path> is required"; exit 2; }
	@scripts/install-hook.sh $(W)
public-scan:   ## pre-publish scan: denylist, paths, private IPs, emails, secrets (docs/PUBLISHING.md)
	@scripts/public-scan.sh
test:          ## tests for this repository's own scripts (no docker needed)
	@tests/run.sh

# --- project fills in: start each with $(CLAIM_CHECK) so nothing runs without a claim ---
dir_of = $(shell sed -n 's/^$(1)=//p' .env.local .env 2>/dev/null | head -n 1)
GATEWAY_DIR := $(call dir_of,GATEWAY_DIR)
GATEWAY_KOTLIN_DIR := $(call dir_of,GATEWAY_KOTLIN_DIR)
GATEWAY_RUST_DIR := $(call dir_of,GATEWAY_RUST_DIR)
build:         ## build the app images from each repository's HEAD (S="gateway-rust" to build only some)
	$(CLAIM_CHECK)
	@for app in $(or $(S),api-key-service gateway-java gateway-kotlin gateway-rust); do \
	  case $$app in \
	    api-key-service) d=$(GATEWAY_DIR); f=backend/exec-services/api-key-service/Dockerfile ;; \
	    gateway-java)    d=$(GATEWAY_DIR); f=backend/api-gateway/Dockerfile ;; \
	    gateway-kotlin)  d=$(GATEWAY_KOTLIN_DIR); f=Dockerfile ;; \
	    gateway-rust)    d=$(GATEWAY_RUST_DIR); f=Dockerfile ;; \
	    *) echo "unknown app: $$app"; exit 2 ;; \
	  esac; \
	  scripts/build-image.sh $$app $$d $$f || exit 1; \
	done
up:            ## start middleware, then apps; wait for healthy (P=<profile>)
	$(CLAIM_CHECK)
	scripts/dc.sh $(if $(P),--profile $(P)) up -d --wait
reset:         ## delete containers and database volumes, then start from schema and seed
	$(CLAIM_CHECK)
	scripts/dc.sh down -v --remove-orphans
	$(MAKE) up
smoke:         ## startup, health, connections (ARGS="--module gateway-rust")
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@python3 runner/run.py smoke $(ARGS)
api-test:      ## API cases (ARGS="--module <module> --kind auth")
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@python3 runner/run.py api-test $(ARGS)
api-scenarios: ## cross-service scenarios (S="signed_flow interop")
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@python3 runner/run.py scenarios $(S)
inventory:     ## rebuild catalog/inventory.tsv from the gateways' route configuration
	@python3 runner/run.py inventory

# --- without docker: the same runner against natively started gateways and local doubles. NOT the gate:
# --- no claim, no code-check, working-tree builds. Report such a run as "local doubles", never as a gate result.
bench: ## measure the three gateways one at a time under the same limits (bench/run.sh; needs k6 and the built images)
	bench/run.sh $(S)

local-up:      ## start the doubles (redis, api-key-service) and every gateway that has a build
	@scripts/local.sh up
local-down:    ## stop what local-up started
	@scripts/local.sh down
local-test:    ## smoke, API cases and scenarios against local-up (ARGS, S as above)
	@python3 runner/run.py smoke; a=$$?; python3 runner/run.py api-test $(ARGS); b=$$?; python3 runner/run.py scenarios $(S); c=$$?; \
	  echo "local doubles run, not a gate result"; [ $$a = 0 ] && [ $$b = 0 ] && [ $$c = 0 ]
