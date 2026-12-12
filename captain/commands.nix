# Privileged commands the Captain may run as root, by name: `captain-run <name>`.
# Every change here is a reviewed change to the flake and takes effect only on rebuild.
#
#   <name> = {
#     program = "/absolute/path";  # no shells or interpreters
#     args = [ "fixed" "arguments" ];
#     description = "optional";
#   };
#
# Names use lowercase letters, digits and hyphens.
{ pkgs }:
{
  # EXAMPLE: harmless placeholder that proves the path end to end. Replace or remove it.
  example-uptime = {
    program = "/usr/bin/uptime";
    args = [ ];
    description = "Example: print system uptime.";
  };
}
