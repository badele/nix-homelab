# flake output homelabCatalog: non-NixOS components (catalog/), for the docs
{ inputs, ... }:
{
  flake.homelabCatalog = import ../../catalog {
    inherit (inputs.nixpkgs) lib;
    pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  };
}
