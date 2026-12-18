# Integration test gate: claim, provenance check, scope, gate record, and pre-push check.
# Startup and test commands (build, up, smoke, api-test, api-scenarios) differ per project: edit the "project fills in" section.
# Every recipe that touches docker goes through scripts/, which load .env, .env.local, and the caller's
# environment in one place (scripts/lib.sh), so make and the scripts always agree on IT_PROJECT.
.PHONY: help claim release who code-check gate-record scope prepush install-hook public-scan test build up reset smoke api-test api-scenarios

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
build:         ## build artifacts and images; call scripts/build-image.sh per app
	$(CLAIM_CHECK)
	@echo "Connect your build script here (docs/ADOPTING.md)"; exit 1
up:            ## start middleware, then apps; wait for healthy (P=<profile>)
	$(CLAIM_CHECK)
	scripts/dc.sh $(if $(P),--profile $(P)) up -d --wait
reset:         ## delete containers and database volumes, then start from schema and seed
	$(CLAIM_CHECK)
	scripts/dc.sh down -v --remove-orphans
	$(MAKE) up
smoke:         ## startup, health, connections, ERROR logs
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@echo "Connect your smoke script here"; exit 1
api-test:      ## API cases (ARGS="--module <module> --kind auth")
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@echo "Connect your case runner here (docs/TEST-MODEL.md)"; exit 1
api-scenarios: ## cross-service scenarios (S="deposit withdraw")
	$(CLAIM_CHECK)
	$(CODE_CHECK)
	@echo "Connect your scenario runner here (docs/TEST-MODEL.md)"; exit 1
