{ ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      # Custom packages: nix build .#<name>
      packages = lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
        # Tang server image for the RouterOS container of the RB4011 (32-bit ARM, armv7).
        # Cross-compiled from x86_64: the cross toolchain and glibc come from the binary cache,
        # only jansson, jose, http-parser and tang are built locally. Built and uploaded by:
        # just mikrotik-tang-image, just mikrotik-tang-upload (infra/network/rb4011/README.md).
        tang-mikrotik =
          let
            cross = pkgs.pkgsCross.armv7l-hf-multiplatform;
            # Man pages are built with the native (x86_64, cached) asciidoc: the spliced
            # cross one rebuilds inkscape, glib, cairo… for nothing.
            jose = cross.jose.override { asciidoc = pkgs.asciidoc; };
            tang = cross.tang.override {
              inherit jose;
              asciidoc-full = pkgs.asciidoc-full;
            };
          in
          cross.dockerTools.buildLayeredImage {
            name = "tang";
            tag = tang.version;
            # busybox: a shell for /container/shell when troubleshooting
            contents = [
              tang
              jose
              cross.busybox
            ];
            config = {
              # Standalone mode (no socket activation). Keys are not generated here:
              # they come from infra/network/rb4011/secrets.sops.yaml, mounted on /var/db/tang.
              Entrypoint = [
                "${tang}/libexec/tangd"
                "--listen"
                "--port=7654"
                "/var/db/tang"
              ];
              ExposedPorts."7654/tcp" = { };
              Volumes."/var/db/tang" = { };
            };
          };
      };
    };
}
