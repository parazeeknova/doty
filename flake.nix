{
  # Vendored snapshot of parazeeknova/lennette packaging/hyprland at debeb9d
  # (Hyprland 0.57.2 private-overlay). Lennette is a private repo and a local
  # path pin would not clone, so the sub-flake ships inside this repo as a
  # locked path input. Re-vendor from a lennette checkout at the rev above
  # when the patches move, then refresh this flake's lock for the input.
  inputs.lennette-private.url = "path:./vendor/lennette-private";

  outputs =
    { self, ... }@args:
    let
      inputs = ((import ./.tack) { overrides = args.tackOverrides or { }; }) // {
        inherit self;
        lennette-private = args.lennette-private;
      };
    in
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [ (inputs.import-tree ./modules) ];
      systems = [ "x86_64-linux" ];
      perSystem =
        { system, ... }:
        {
          _module.args.pkgs = import inputs.nixpkgs {
            inherit system;
            config = {
              allowUnfree = true;
              android_sdk.accept_license = true;
            };
          };
        };
    };
}
