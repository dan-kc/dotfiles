{ config, helmSource, lib, pkgs, ... }:
let
  account = "helmagent";
  uid = 552;
  home = "/Users/${account}";
  approver = config.system.primaryUser;
  prefix = "/usr/local/helm-sudo";
  state = "/var/db/helm-sudo";
  label = "dev.keone.helm-sudo";
  keys = lib.filter (line: line != "") (lib.splitString "\n" (builtins.readFile ./helm-sudo.keys));
  enrolled = keys != [ ];
  publicKeys = pkgs.writeText "helm-sudo.keys" (lib.concatMapStrings (key: key + "\n") keys);

  helm = pkgs.rustPlatform.buildRustPackage {
    pname = "helm-signed-sudo";
    version = helmSource.shortRev;
    src = helmSource;
    buildInputs = [ pkgs.sqlite ];
    cargoLock.lockFile = "${helmSource}/Cargo.lock";
    cargoBuildFlags = [ "-p" "helm" "-p" "helm-sudo" "-p" "helm-tui" ];
    cargoTestFlags = [ "-p" "helm-sudo" ];
    postInstall = ''
      for program in helm helm-tui helm-sudo-broker helm-sudo-key sudo; do
        test -x "$out/bin/$program"
      done
    '';
  };
in
{
  assertions = [
    {
      assertion = lib.all (key: builtins.match "[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=" key != null) keys;
      message = "helm-sudo.keys must contain one Base64 Ed25519 public key per line.";
    }
  ];

  users.knownUsers = [ account ];
  users.users.${account} = {
    inherit uid home;
    gid = 20;
    description = "Helm Agent";
    shell = "/bin/zsh";
    isHidden = false;
    createHome = true;
  };

  # The broker rejects symlinks. Copy the declared keys before launchd loads it.
  environment.etc."helm-sudo.keys.source".source = publicKeys;
  system.activationScripts.launchd.text = lib.mkBefore ''
    (
      set -eu
      fail() { echo "helm-sudo: $*" >&2; exit 1; }
      [[ $(/usr/bin/id -u ${account}) == ${toString uid} && $(/usr/bin/id -un ${toString uid}) == ${account} ]] ||
        fail "unexpected agent UID"
      groups=$(/usr/bin/id -G ${account})
      [[ " $groups " != *" 80 "* ]] || fail "agent belongs to admin"

      checkDirectory() {
        local path=$1 owner=$2
        [[ -d "$path" && ! -L "$path" && $(/usr/bin/stat -f %Su "$path") == "$owner" ]] ||
          fail "unexpected directory or owner at $path"
        [[ $(/bin/ls -lde "$path") != *$'\n'* ]] || fail "unexpected ACL on $path"
        (( (8#$(/usr/bin/stat -f %Lp "$path") & 0022) == 0 )) || fail "unsafe permissions on $path"
      }

      ensureDirectory() {
        local path=$1 owner=$2 group=$3 mode=$4
        if [[ ! -e "$path" && ! -L "$path" ]]; then
          /usr/bin/install -d -o "$owner" -g "$group" -m "$mode" "$path"
        fi
        checkDirectory "$path" "$owner"
        /usr/sbin/chown "$owner:$group" "$path"
        /bin/chmod "$mode" "$path"
      }

      checkDirectory /usr root
      if [[ ! -e /usr/local && ! -L /usr/local ]]; then
        /usr/bin/install -d -o root -g wheel -m 0755 /usr/local
      fi
      checkDirectory /usr/local root
      checkDirectory /private root
      checkDirectory /private/etc root
      checkDirectory /private/var root
      checkDirectory /private/var/db root
      ensureDirectory ${prefix} root wheel 0755
      ensureDirectory ${prefix}/agent root wheel 0755
      ensureDirectory ${state} root wheel 0755
      ensureDirectory ${state}/relay ${account} staff 0700
      ensureDirectory ${state}/approver ${approver} staff 0700

      /usr/bin/install -S -o root -g wheel -m 0755 ${helm}/bin/{helm,helm-tui,helm-sudo-broker,helm-sudo-key} ${prefix}/
      /usr/bin/install -S -o root -g wheel -m 0755 ${helm}/bin/sudo ${prefix}/agent/sudo
      /usr/bin/install -S -o root -g wheel -m 0600 /etc/helm-sudo.keys.source /etc/helm-sudo.keys
    )
  '';

  launchd.daemons.${label}.serviceConfig = {
    Label = label;
    ProgramArguments = [ "${prefix}/helm-sudo-broker" account ];
    UserName = "root";
    Umask = 63;
    KeepAlive = enrolled;
    RunAtLoad = enrolled;
    # Changing either store path reloads the daemon, including on revocation.
    EnvironmentVariables = {
      HELM_BUILD = "${helm}";
      HELM_TRUST = "${publicKeys}";
    };
  };

  home-manager.users.${account} =
    { lib, ... }:
    let
      agent = "dev.keone.helm";
      plist = pkgs.writeText "${agent}.plist" (lib.generators.toPlist { escape = true; } {
        Label = agent;
        ProgramArguments = [
          "/usr/bin/env"
          "-u"
          "HELM_TEST_MODE"
          "${prefix}/helm"
          "serve"
          "--listen"
          "127.0.0.1:4781"
        ];
        EnvironmentVariables = {
          HOME = home;
          HELM_BUILD = "${helm}";
          HELM_HOME = "${home}/.helm";
          HELM_PROJECTS = "${home}/projects";
          HELM_SUDO_RELAY = "${state}/relay/socket";
          PATH = "${prefix}/agent:${prefix}:${home}/.nix-profile/bin:/run/current-system/sw/bin:/usr/bin:/bin:/usr/sbin:/sbin";
        };
        WorkingDirectory = home;
        RunAtLoad = true;
        KeepAlive = true;
        Umask = 63;
      });
    in
    {
      imports = [
        ../../home/agents
        ../../home/base/colorscheme.nix
      ];
      home.stateVersion = "26.05";

      # A new account has no GUI domain for Home Manager to bootstrap into.
      home.activation.installHelmAgent = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        destination="$HOME/Library/LaunchAgents/${agent}.plist"
        run mkdir -p "$HOME/Library/LaunchAgents" "$HOME/projects"
        if ! cmp -s ${plist} "$destination"; then
          run /usr/bin/install -m 0644 ${plist} "$destination"
          if /bin/launchctl print "gui/$UID" >/dev/null 2>&1; then
            if /bin/launchctl print "gui/$UID/${agent}" >/dev/null 2>&1; then
              run /bin/launchctl bootout "gui/$UID/${agent}"
            fi
            run /bin/launchctl bootstrap "gui/$UID" "$destination"
          fi
        fi
      '';
    };
}
