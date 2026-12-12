{ pkgs, inputs, ... }:
{
  imports = [ ./pi ];

  home.packages = [
    inputs.codex.packages.${pkgs.stdenv.hostPlatform.system}.default
    pkgs.grok-build
  ];
  nixpkgs.config.allowUnfreePackages = [
    "claude-code"
    "grok-build"
  ];
  # The store copy is read-only; updates come from nixpkgs.
  home.sessionVariables.GROK_DISABLE_AUTOUPDATER = "1";
  programs.claude-code.enable = true;
  # Nix's system-only CA default omits macOS's built-in public roots.
  programs.claude-code.package =
    if pkgs.stdenv.hostPlatform.isDarwin then
      pkgs.symlinkJoin {
        name = "claude-code-macos";
        paths = [ pkgs.claude-code ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram $out/bin/claude \
            --set-default CLAUDE_CODE_CERT_STORE bundled,system
        '';
      }
    else
      pkgs.claude-code;
}
