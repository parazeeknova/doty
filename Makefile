.PHONY: sync rebuild

sync:
	nix develop --command $(MAKE) -C wabi install

rebuild:
	@if command -v doty >/dev/null; then exec doty $(ARGS); fi; \
	exec nix run .#doty -- $(ARGS)

