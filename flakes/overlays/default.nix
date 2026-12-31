{ inputs }:
[
  # Volatile AI packages — pulled from nixpkgs-unstable so they keep updating
  # even though the base nixpkgs is pinned to a stable channel.
  # Use `import` (not legacyPackages) to pass allowUnfree — legacyPackages uses default config.
  (
    final: prev:
    let
      unstable = import inputs.nixpkgs-unstable {
        system = final.stdenv.hostPlatform.system;
        config.allowUnfree = true;
      };
    in
    {
      inherit (unstable) ollama open-webui;
    }
  )

  # Radio package from external flake input
  (
    final: prev:
    prev.lib.optionalAttrs (inputs ? radio) {
      radio = inputs.radio.packages.${final.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
        meta = (old.meta or { }) // {
          mainProgram = "radio";
        };
      });
    }
  )
]
