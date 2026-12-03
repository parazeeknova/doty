.PHONY: sync rebuild hooks-install hooks-check

sync:
	nix develop $(if $(filter 1,$(DOTY_SYNC_OFFLINE)),--offline) --command $(MAKE) -C wabi install

rebuild:
	@if command -v doty >/dev/null; then exec doty $(ARGS); fi; \
	exec nix run .#doty -- $(ARGS)

hooks-install:
	git config --local core.hooksPath .githooks

hooks-check:
	@.githooks/pre-commit --check

