{ pkgs, ... }:
{
  imports = [
    ./terminal.nix
    ./fonts.nix
    ./ghostty.nix
    ./skills.nix
    ./trash.nix
  ];

  services.home-manager.autoExpire = {
    enable = true;
    timestamp = "-30 days";
  };

  home.packages = [ pkgs.gh ];
  programs.git.settings.credential."https://github.com".helper = "!${pkgs.gh}/bin/gh auth git-credential";

  # Never change
  home.stateVersion = "24.05";
}
