SHELL := /bin/bash
.DEFAULT_GOAL := apply

TF ?= terraform
KUBECTL ?= kubectl
SHARED_VARS := -var-file=../terraform.tfvars
CLUSTER_VARS := $(if $(wildcard cluster/terraform.tfvars),-var-file=terraform.tfvars,-var-file=terraform.tfvars.example)

.PHONY: apply apply-cluster apply-platform init-cluster init-platform destroy destroy-cluster-only drain configure-access check

apply: init-cluster init-platform
	$(TF) -chdir=cluster apply $(CLUSTER_VARS) $(SHARED_VARS)
	$(TF) -chdir=platform apply $(SHARED_VARS)

apply-cluster: init-cluster
	$(TF) -chdir=cluster apply $(CLUSTER_VARS) $(SHARED_VARS)

apply-platform: init-platform
	$(TF) -chdir=platform apply $(SHARED_VARS)

init-cluster: BACKEND_CONFIG = $(CLUSTER_BACKEND_CONFIG)
init-platform: BACKEND_CONFIG = $(PLATFORM_BACKEND_CONFIG)

# Terraform can exit successfully after ignoring partial backend configuration.
init-cluster init-platform: init-%:
	@set -eu; \
	if [[ -z "$(BACKEND_CONFIG)" ]]; then \
	  $(TF) -chdir=$* init; \
	else \
	  status=0; \
	  output=$$($(TF) -chdir=$* init -backend=true -input=false -no-color "-backend-config=$(BACKEND_CONFIG)" 2>&1) || status=$$?; \
	  if [[ "$$output" == *'Missing backend configuration'* ]]; then \
	    printf '%s\n' 'Enable backend "s3" in $*/versions.tf before passing backend configuration.' >&2; \
	    exit 1; \
	  fi; \
	  printf '%s\n' "$$output"; \
	  exit "$$status"; \
	fi

destroy: init-cluster init-platform
	$(MAKE) drain
	$(TF) -chdir=platform destroy $(SHARED_VARS)
	$(TF) -chdir=cluster destroy $(CLUSTER_VARS) $(SHARED_VARS)

destroy-cluster-only: init-cluster init-platform
	TF="$(TF)" KUBECTL="$(KUBECTL)" bash drain.sh --verify-empty
	$(TF) -chdir=cluster destroy $(CLUSTER_VARS) $(SHARED_VARS)

drain:
	TF="$(TF)" KUBECTL="$(KUBECTL)" bash drain.sh

configure-access:
	bash configure-access.sh

check:
	$(TF) fmt -check -recursive
	$(TF) -chdir=cluster init -backend=false
	$(TF) -chdir=cluster validate
	$(TF) -chdir=cluster test
	$(TF) -chdir=platform init -backend=false
	$(TF) -chdir=platform validate
	$(TF) -chdir=platform test
