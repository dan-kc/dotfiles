# The Captain runs the root commands in captain/commands.nix by name and nothing else.
# It runs as the `captain` user, which sudo lets run exactly those registry names.
{ config, lib, pkgs, ... }:
let
  account = "captain";
  uid = 551;
  gid = 551;
  auditLog = "/var/log/captain-run.log";
  sudoersFile = "sudoers.d/10-nix-darwin-extra-config";

  registry = import ../../captain/commands.nix { inherit pkgs; };

  # Programs that would turn a fixed entry back into free-form execution.
  interpreters = [
    "sh" "bash" "zsh" "dash" "ksh" "csh" "tcsh" "fish"
    "env" "sudo" "su" "login" "osascript" "xargs"
    "python" "python3" "perl" "ruby" "node"
  ];

  check = name: entry:
    let
      fail = msg: throw "captain/commands.nix: ${name}: ${msg}";
      unknownKeys = lib.subtractLists [ "program" "args" "description" ] (lib.attrNames entry);
      program = entry.program or (fail "missing program");
      args = entry.args or [ ];
      description = entry.description or null;
      isAbsolute = builtins.match "/[^[:space:]]*" program != null;
      hasDotDot = lib.elem ".." (lib.splitString "/" program);
      basename = baseNameOf program;
      singleLine = s: builtins.match "[^\n]*" s != null;
    in
    if builtins.match "[a-z0-9][a-z0-9-]{0,62}" name == null then
      fail "name must be lowercase letters, digits and hyphens"
    else if unknownKeys != [ ] then
      fail "unknown keys ${toString unknownKeys}"
    else if !(lib.isString program) || !isAbsolute || hasDotDot then
      fail "program must be an absolute path without spaces or '..'"
    else if lib.elem basename interpreters then
      fail "program ${basename} is a shell or interpreter"
    else if !(lib.isList args) || !(lib.all (a: lib.isString a && singleLine a) args) then
      fail "args must be a list of single-line strings"
    else if description != null && !(lib.isString description) then
      fail "description must be a string"
    else
      { inherit program args; };

  commands = lib.mapAttrs check registry;

  caseArm = name: c:
    "  ${lib.escapeShellArg name}) command=(${lib.escapeShellArgs ([ c.program ] ++ c.args)}) ;;";

  helper = pkgs.writeShellScript "captain-run-helper" ''
    set -u
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    umask 022
    cd /

    audit() {
      printf '%s name=%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> ${auditLog}
    }

    if [ "$(id -u)" -ne 0 ]; then
      echo "captain-run: must run as root through sudo" >&2
      exit 126
    fi
    if [ "$#" -ne 1 ]; then
      echo "usage: captain-run <name>" >&2
      audit - "refused=usage"
      exit 64
    fi

    name=$1
    case "$name" in
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList caseArm commands)}
      *)
        echo "captain-run: $name is not in the registry" >&2
        audit "$(printf %q "''${name:0:64}")" "refused=unknown"
        exit 64
        ;;
    esac

    # Let the command finish so its exit code is logged; the command itself gets default handlers.
    trap : INT TERM HUP
    audit "$name" "start"
    env -i PATH="$PATH" HOME=/var/root "''${command[@]}" < /dev/null
    status=$?
    audit "$name" "exit=$status"
    exit "$status"
  '';

  # The unprivileged entry point, so callers never name the store path themselves.
  frontend = pkgs.writeShellScriptBin "captain-run" ''
    exec /usr/bin/sudo -n ${helper} "$@"
  '';

  # One exact command line per entry: sudo itself refuses names outside the registry.
  sudoersRule = lib.optionalString (commands != { }) ''
    # Captain: run captain/commands.nix entries by name, as root, without a password.
    Cmnd_Alias CAPTAIN_COMMANDS = \
      ${lib.concatMapStringsSep ", \\\n  " (name: "${helper} ${name}") (lib.attrNames commands)}
    ${account} ALL = (root) NOPASSWD: CAPTAIN_COMMANDS
  '';
in
{
  users.knownGroups = [ account ];
  users.groups.${account} = {
    inherit gid;
    members = [ account ];
    description = "Captain";
  };

  users.knownUsers = [ account ];
  users.users.${account} = {
    inherit uid gid;
    description = "Captain";
    home = "/var/empty";
    shell = "/usr/bin/false";
    isHidden = true;
  };
  services.openssh.extraConfig = "DenyUsers ${account}";

  environment.systemPackages = [ frontend ];

  security.sudo.extraConfig = sudoersRule;

  # Refuse to activate a sudoers file macOS sudo cannot parse; nothing has changed yet at this point.
  system.checks.text = ''
    if ! /usr/sbin/visudo -cq -f ${config.environment.etc.${sudoersFile}.source}; then
      printf >&2 '\e[1;31merror: /etc/${sudoersFile} does not parse; aborting activation\e[0m\n'
      exit 1
    fi
  '';

  system.activationScripts.postActivation.text = ''
    # sudo refuses to run at all if any sudoers file is broken; drop ours rather than lose sudo.
    if ! /usr/bin/sudo -n /usr/bin/true 2>/dev/null; then
      /bin/rm -f /etc/${sudoersFile}
      printf >&2 '\e[1;31mwarning: sudo failed with the new sudoers; removed /etc/${sudoersFile}\e[0m\n'
    fi

    # The Captain must hold no rights beyond its sudoers rule and must not be able to log in.
    if /usr/sbin/dseditgroup -o checkmember -m ${account} admin >/dev/null 2>&1; then
      /usr/sbin/dseditgroup -o edit -d ${account} -t user admin
    fi
    /usr/bin/dscl . -delete /Users/${account} AuthenticationAuthority 2>/dev/null || true
    /usr/bin/touch ${auditLog}
    /usr/sbin/chown root:wheel ${auditLog}
    /bin/chmod 644 ${auditLog}
  '';
}
