# sample-merged-root-consumer — demonstrates the GIS-346 materialized
# merged root end to end, hermetically (a local mock registry serves
# packages packed from providers/ -- no live registry, no auth, no
# network beyond 127.0.0.1).
#
# What it shows:
#   - acme-dblib:     PACKAGE com.acme.db, package NAME != namespace --
#                     resolves anyway via the merged root (GIS-358)
#   - acme-strutils:  PACKAGE com.acme.util -- merges into the SAME root:
#                     two packages, ONE FGLLDPATH entry
#   - legacy-report:  flat pre-PACKAGE package -- keeps its own store
#                     entry on FGLLDPATH (legacy passthrough)
#   - clash-dblib:    also declares com.acme.db -- `make clash` shows the
#                     hard install error instead of silent shadowing
#                     (GIS-359)
#
#   make run       pack providers, install via the mock registry, show the
#                  merged root + lock ownership, compile + run consumer.4gl
#   make where     fglcomp --verbose: watch each IMPORT FGL resolve (merged
#                  root vs retained store dir)
#   make relink    delete .fglpkg/merged, rebuild it with `fglpkg relink`
#   make clash     attempt to install clash-dblib -- hard error (GIS-359)
#   make clean     remove everything install/pack wrote
#
# Uses the Go fglpkg BUILT IN THIS REPO (bin/fglpkg-go), built on demand.
# Requires a Genero SDK (fglcomp/fglrun) and python3 (mock registry).
#
# Windows: run this from Git Bash. Native GNU Make for Windows defaults
# SHELL to cmd.exe regardless of which shell invoked it (it does not
# honor an inherited $SHELL the way Unix make does), but every recipe
# below is POSIX sh (eval, $(...), for loops) -- so force it explicitly.
ifeq ($(OS),Windows_NT)
SHELL := C:/Program Files/Git/bin/bash.exe
.SHELLFLAGS := -c
PATHSEP := ;
EXE := .exe
else
PATHSEP := :
endif

REPO := $(abspath ../../..)
FGLPKG ?= $(REPO)/bin/fglpkg-go$(EXE)
FIXTURES := registry-fixtures
GENERO_MAJOR := $(shell fglcomp -V 2>/dev/null | sed -n '1s/^fglcomp \([0-9][0-9]*\)\..*/\1/p')
VARIANT := genero$(GENERO_MAJOR)
PROVIDERS := acme-dblib acme-strutils legacy-report clash-dblib

.PHONY: run install fixtures where relink clash clean

run: install
	@eval "$$($(FGLPKG) env --shell sh)"; \
	echo; echo "-- FGLLDPATH (one merged entry + the legacy store dir):"; \
	echo "$$FGLLDPATH" | tr '$(PATHSEP)' '\n'; echo; \
	fglcomp -M consumer.4gl && fglrun consumer.42m

echo:
	echo "env: $$($(FGLPKG) env --shell sh)"
	$(FGLPKG) env --shell sh > xx

install: fixtures
	./with-registry.sh $(FGLPKG) install
	@echo; echo "-- merged root (.fglpkg/merged) assembled from both namespaced packages:"; \
	find .fglpkg/merged -type f | sort
	@echo; echo "-- namespace ownership recorded in fglpkg.lock:"; \
	grep -n '"generoPackages"\|"materialized"' fglpkg.lock || true

# Compile every provider module with the local fglcomp, pack each provider
# with fglpkg (pack records the generoPackages namespaces, GIS-346 Phase 1),
# and lay down the mock registry's packages.json beside the zips.
fixtures: $(FGLPKG)
	@mkdir -p $(FIXTURES)
	@set -e; for p in $(PROVIDERS); do \
	  ( cd providers/$$p && \
	    find . -name '*.4gl' -exec fglcomp -M {} \; && \
	    $(FGLPKG) pack -o $(CURDIR)/$(FIXTURES)/$$p-1.0.0-$(VARIANT).zip ) >/dev/null; \
	  echo "packed $$p-1.0.0-$(VARIANT).zip"; \
	done
	@sed 's/@VARIANT@/$(VARIANT)/g' packages.json.in > $(FIXTURES)/packages.json

# Watch the compiler resolve each IMPORT FGL: the namespaced modules load
# out of .fglpkg/merged/..., the legacy one out of its retained store dir.
where: install
	@eval "$$($(FGLPKG) env --shell sh)"; \
	fglcomp -M --verbose consumer.4gl 2>&1 | grep -E 'parsing|loading'

# The merged root is a derived cache: delete it, then rebuild it offline
# from the per-package stores. Running relink twice shows idempotency.
relink: install
	@echo "-- simulating a stale/deleted cache: rm -rf .fglpkg/merged"; \
	rm -rf .fglpkg/merged; \
	$(FGLPKG) relink --local; \
	find .fglpkg/merged -type f | sort; \
	echo "-- and again (idempotent):"; \
	$(FGLPKG) relink --local

# clash-dblib declares com.acme.db, which acme-dblib already owns. The
# install must abort with a hard error naming both packages (GIS-359),
# leaving the merged root intact. The manifest/lock are backed up around
# the attempt, and a final plain install re-syncs the store.
clash: install
	@cp fglpkg.json .fglpkg.json.bak; cp fglpkg.lock .fglpkg.lock.bak; \
	echo "-- attempting: fglpkg install clash-dblib@1.0.0 (same namespace as acme-dblib)"; \
	if ./with-registry.sh $(FGLPKG) install clash-dblib@1.0.0; then \
	  mv .fglpkg.json.bak fglpkg.json; mv .fglpkg.lock.bak fglpkg.lock; \
	  echo "ERROR: the clash install unexpectedly SUCCEEDED"; exit 1; \
	fi; \
	mv .fglpkg.json.bak fglpkg.json; mv .fglpkg.lock.bak fglpkg.lock; \
	echo; echo "-- hard error as designed (GIS-359). acme-dblib's merged module survived:"; \
	ls -l .fglpkg/merged/com/acme/db/Connection.42m; \
	./with-registry.sh $(FGLPKG) install >/dev/null

# build the Go reference binary on demand
$(FGLPKG):
	cd $(REPO) && PATH=$$HOME/sdk/go/bin:$$PATH go build -o bin/fglpkg-go$(EXE) ./cmd/fglpkg

clean:
	rm -rf .fglpkg fglpkg.lock consumer.42m $(FIXTURES) .fglpkg.json.bak .fglpkg.lock.bak
	find providers -name '*.42m' -delete
