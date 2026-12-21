.PHONY: help build install test integration integration-run system-test capture-fixtures capture-fixtures-run lint console server clean all

help:
	@echo "MKIt - available targets:"
	@echo ""
	@echo "  make build    - Build the gem (rake package)"
	@echo "  make install  - Build and install the gem locally"
	@echo "  make test     - Run specs in spec/ (Minitest)"
	@echo "  make integration - Run integration/ against a real Docker (docker:dind, needs docker compose)"
	@echo "  make system-test - Run integration/system/ against a real mkitd (MKIT_SSH=user@host)"
	@echo "  make capture-fixtures - Record real Docker payloads into spec/fixtures/docker/"
	@echo "  make lint     - Run RuboCop on lib/ and bin/"
	@echo "  make console  - Open a Pry console (rake console)"
	@echo "  make server   - Run mkitd in development (no ssl, ./config)"
	@echo "  make clean    - Remove built gems"
	@echo "  make all      - lint, test and build"
	@echo ""

build:
	bundle exec rake package

install:
	bundle exec rake install

# the specs run in parallel (JOBS at a time, one process each; each one has its own in-memory database)
JOBS ?= $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)

test:
	@out=$$(find spec -name '*_spec.rb' | sort | xargs -P $(JOBS) -n 1 script/run_spec; echo "STATUS=$$?"); \
	printf '%s\n' "$$out" | grep -v '^STATUS='; \
	printf '%s\n' "$$out" | grep -E ': [0-9]+ runs, ' | sed 's/^.*: //' | \
	  awk '{r+=$$1; a+=$$3; f+=$$5; e+=$$7; s+=$$9} END {printf "\n%d runs, %d assertions, %d failures, %d errors, %d skips\n", r, a, f, e, s}'; \
	status=$$(printf '%s\n' "$$out" | sed -n 's/^STATUS=//p'); [ "$$status" = 0 ] || exit 1; \
	if command -v node >/dev/null 2>&1; then node --test spec/ui/*.test.mjs || exit 1; fi

# real Docker daemon (docker:dind in compose), nothing touches the host daemon
integration:
	docker compose -f docker-compose.integration.yml run --rm tests; \
	status=$$?; docker compose -f docker-compose.integration.yml down; exit $$status

# against a real mkitd (see integration/system/README.md): MKIT_SSH=user@host make system-test
system-test:
	@for f in rollout_under_load stop_mid_rollout update_mid_rollout parallel_services supervisor_restarts supervisor_recreates stop_is_respected probes creation_failed; do \
		echo; echo "######## $$f"; \
		integration/system/$$f.sh || exit 1; \
	done

# runs inside the tests container of docker-compose.integration.yml (needs MKIT_DOCKER_SOCKET)
integration-run:
	@for f in $$(find integration -name '*_spec.rb' | sort); do \
		echo "== $$f"; \
		bundle exec ruby -Ilib -Iintegration $$f || exit 1; \
	done

# records the payloads of the real daemon into spec/fixtures/docker/ (commit them when the Docker version changes)
capture-fixtures:
	docker compose -f docker-compose.integration.yml run --rm -e MKIT_TARGET=capture-fixtures-run tests; \
	status=$$?; docker compose -f docker-compose.integration.yml down; exit $$status

# Podman is recorded on the host that has it (rootful, its socket as a member of the socket group):
#   MKIT_RUNTIME=podman MKIT_SOCKET=/run/podman/podman.sock bundle exec ruby -Ilib -Iintegration integration/capture_fixtures.rb

# inside the tests container; the files it writes get the owner of the checkout, not root
capture-fixtures-run:
	bundle exec ruby -Ilib -Iintegration integration/capture_fixtures.rb
	chown -R $$(stat -c %u:%g Makefile) spec/fixtures

lint:
	bundle exec rubocop lib/ bin/

console:
	bundle exec rake console

server:
	bundle exec bin/mkitd --no-ssl -e development

clean:
	rm -f mkit-*.gem

all: lint test build

.DEFAULT_GOAL := help
