.PHONY: sync rebuild

sync:
	nix develop --command $(MAKE) -C wabi install

rebuild:
	nix develop $(filter --impure,$(ARGS)) --command bash -c 'rustc wabi/rebuild.rs -o wabi/rebuild && exec ./wabi/rebuild "$$@"' doty $(ARGS)

