{
  config,
  pkgs,
  pkgs-master,
  ...
}:
{
  imports = [
    ../../modules/home-manager/modules/pkgs-master.nix
    ../../modules/home-manager/term/apps/neovim.nix
    ../../modules/home-manager/term/apps/emacs.nix

    ../../modules/home-manager/term/development/base.nix
    ../../modules/home-manager/term/development/aws.nix
    ../../modules/home-manager/term/development/language/all.nix
  ];

  stylix.targets.neovim.enable = false; # Disable neovim, it managed by https://github.com/badele/vide
  stylix.targets.emacs.enable = false; # Disable emacs, it managed by https://github.com/badele/idem

  programs = {
    git = {
      enable = true;
      signing = {
        key = config.home.userconf.user.gpg.id;
        signByDefault = true;
      };

      settings = {
        user = {
          name = config.home.userconf.user.contact.name;
          email = config.home.userconf.user.contact.email;
        };

        core.pager = "delta";
        interactive.difffilter = "delta --color-only --features=interactive";
        delta.side-by-side = true;
        delta.navigate = true;
        merge.conflictstyle = "diff3";
      };
    };
  };

  # Ollama remote (hangar16, via Caddy)
  home.sessionVariables = {
    OLLAMA_HOST = "https://ollama.ma-cabane.net";
  };

  home.packages = with pkgs; [
    # AI
    claude-code
    pkgs-master.codex
    ollama

    binutils
    pax-utils
  ];

}
