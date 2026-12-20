{ pkgs, ... }:
{
  home.packages = [
    (pkgs.writeShellScriptBin "mind-map" ''
      set -eu
      cd "$HOME/projects/mind-map"
      exec nix develop -c bash -ec '
        if [[ ! -x desktop/node_modules/.bin/electron || desktop/package-lock.json -nt desktop/node_modules/.package-lock.json ]]; then
          npm ci --prefix desktop
        fi
        exec npm --prefix desktop start
      '
    '')
  ];
}
