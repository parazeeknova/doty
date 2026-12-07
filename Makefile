.PHONY: sync rebuild hooks-install hooks-check

sync:
	$(MAKE) -C apos install

rebuild:
	@if command -v apos >/dev/null; then exec apos $(ARGS); fi; \
	exec nix run .#apos -- $(ARGS)

hooks-install:
	git config --local core.hooksPath .githooks

hooks-check:
	@.githooks/pre-commit --check

