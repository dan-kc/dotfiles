{
  pkgs,
  lib,
  inputs,
  ...
}:
let
  codex = pkgs.codex.overrideAttrs {
    version = (lib.importTOML "${inputs.codex}/codex-rs/Cargo.toml").workspace.package.version;
    src = inputs.codex;
    sourceRoot = "source/codex-rs";
    buildCommit = inputs.codex.rev;
    # Changes with each codex bump; the build prints the new one.
    cargoHash = "sha256-VhI0Y14sF+WoMW8TF6tJe1/Km1qcJ0P582tU1Z3zsqs=";
  };
in
{
  imports = [ ./pi ];

  home.activation.codexSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run ${pkgs.python3.withPackages (ps: [ ps.tomlkit ])}/bin/python3 - <<'PY'
    from pathlib import Path
    import tomlkit

    path = Path.home() / ".codex/config.toml"
    original = path.read_text() if path.exists() else ""
    settings = tomlkit.parse(original)
    settings["approval_policy"] = "on-request"
    settings["sandbox_mode"] = "workspace-write"
    updated = tomlkit.dumps(settings)
    if updated != original:
        path.parent.mkdir(mode=0o700, exist_ok=True)
        path.touch(mode=0o600)
        path.write_text(updated)
    PY
  '';

  home.packages = [
    codex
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
