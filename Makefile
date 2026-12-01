# kruzer-platform entry point. Two layers (specs/fase-0/plan.md §1):
#   infra    → creates the cluster for ENV and writes the contract in ~/.kruzer/<env>/
#   platform → bootstraps Argo CD; Argo CD deploys everything else from Git
# Usage: make up [ENV=local]

ENV         ?= local
KRUZER_HOME ?= $(HOME)/.kruzer
CLUSTER_DIR := clusters/$(ENV)
PROVIDER     = $(shell yq -e '.provider' $(CLUSTER_DIR)/infra.yaml 2>/dev/null)
TOOLS       := multipass kubectl helm yq jq gh gitleaks kubeconform shellcheck openssl

export ENV KRUZER_HOME

.DEFAULT_GOAL := help
.PHONY: help check-tools hooks config lint scan infra-up infra-down platform-up status

help: ## Show available targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'
	@echo ""
	@echo "  ENV=$(ENV)   (environments: $$(ls clusters | tr '\n' ' '))"

check-tools: ## Check that the required local tools are installed
	@missing=""; for t in $(TOOLS); do command -v $$t >/dev/null 2>&1 || missing="$$missing $$t"; done; \
	if [ -n "$$missing" ]; then echo "Missing tools:$$missing (see README → Requirements)"; exit 1; fi; \
	echo "All tools present: $(TOOLS)"

hooks: ## Enable the gitleaks pre-commit hook
	@git config core.hooksPath .githooks
	@echo "pre-commit hook enabled (.githooks/pre-commit)"

config: ## Show the resolved (non-sensitive) config of ENV
	@test -d $(CLUSTER_DIR) || { echo "environment '$(ENV)' not found ($(CLUSTER_DIR))"; exit 1; }
	@echo "# $(CLUSTER_DIR)/infra.yaml"; yq '.' $(CLUSTER_DIR)/infra.yaml
	@echo ""; echo "# $(CLUSTER_DIR)/values.yaml"; yq '.' $(CLUSTER_DIR)/values.yaml
	@echo ""; echo "# local material: $(KRUZER_HOME)/$(ENV)/"

lint: ## Static checks: YAML, shellcheck, pinned versions, manifests, portability
	@./scripts/lint.sh

scan: ## Scan the whole Git history and the working tree for secrets (gitleaks)
	@gitleaks git --redact --no-banner --config .gitleaks.toml --exit-code 1 .
	@gitleaks dir --redact --no-banner --config .gitleaks.toml --exit-code 1 .

# ---- Infra layer: dispatched to infra/<provider>/ ----------------------------

define infra_dispatch
	@test -d $(CLUSTER_DIR) || { echo "environment '$(ENV)' not found ($(CLUSTER_DIR)): provider not implemented"; exit 1; }
	@test -x infra/$(PROVIDER)/$(1).sh || { echo "provider '$(PROVIDER)' not implemented (infra/$(PROVIDER)/$(1).sh)"; exit 1; }
	@./infra/$(PROVIDER)/$(1).sh
endef

infra-up: ## Create or start the cluster of ENV and write the contract
	$(call infra_dispatch,up)

infra-down: ## Destroy the cluster of ENV
	$(call infra_dispatch,down)

# ---- Platform layer: provider-agnostic, reads only the infra contract ---------

platform-up: ## Bootstrap the platform on the cluster of ENV (Argo CD + GitOps)
	@./bootstrap/bootstrap.sh

status: ## Show nodes and pods of ENV (uses the infra contract)
	@KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl get nodes -o wide
	@KUBECONFIG=$(KRUZER_HOME)/$(ENV)/kubeconfig kubectl get pods -A
