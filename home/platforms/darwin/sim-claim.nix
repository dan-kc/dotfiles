{
  pkgs,
  device,
  xcrun ? "/usr/bin/xcrun",
}:
pkgs.writeShellApplication {
  name = "sim-claim";
  runtimeInputs = [
    pkgs.nodejs
    pkgs.coreutils
    pkgs.jq
  ];
  text = ''
    udid="''${SIM_CLAIM_DEVICE:-${device}}"
    xcrun="${xcrun}"
  ''
  + builtins.readFile ./sim-claim.sh;
}
