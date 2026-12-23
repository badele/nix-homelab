# Provides `pkgs-master` (nixpkgs master branch) to Home Manager modules.
#
# Used to temporarily pull a package that is broken or outdated in the base
# nixpkgs but already fixed in master. Import this module from any profile that
# uses `pkgs-master.<package>`; remove it once no profile needs it anymore.
#
# Requires `_module.args.inputs = self.inputs` in the Home Manager user config.
{ inputs, pkgs, ... }:
{
  _module.args.pkgs-master = import inputs.nixpkgs-master {
    system = pkgs.stdenv.hostPlatform.system;
    config.allowUnfree = true;
  };
}
