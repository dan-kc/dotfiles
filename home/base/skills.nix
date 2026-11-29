{ lib, pkgs, ... }:
let
  skills = [
    ./skills/audit-prose
    ./skills/audit-tests
    ./skills/cleanup-machine
    ./skills/yeet
  ];

  explicitOnly = "disable-model-invocation: true\n";

  codexSkill =
    skill:
    let
      skillText = builtins.readFile (skill + "/SKILL.md");
    in
    if lib.hasInfix explicitOnly skillText then
      assert lib.assertMsg (builtins.pathExists (
        skill + "/agents/openai.yaml"
      )) "${baseNameOf skill} needs agents/openai.yaml for its Codex invocation policy";
      pkgs.runCommand "${baseNameOf skill}-codex-skill" { } ''
        mkdir -p "$out"
        cp -R ${skill}/. "$out/"
        chmod -R u+w "$out"
        substituteInPlace "$out/SKILL.md" \
          --replace-fail ${lib.escapeShellArg explicitOnly} ""
      ''
    else
      skill;

  install = root: skill: source: {
    "${root}/${baseNameOf skill}".source = source;
  };
in
{
  home.file = lib.mkMerge (
    lib.concatMap (skill: [
      (install ".claude/skills" skill skill)
      (install ".agents/skills" skill (codexSkill skill))
      # Antigravity honours disable-model-invocation.
      (install ".gemini/config/skills" skill skill)
    ]) skills
    ++ [
      {
        # pi and codex both read ~/.agents/skills.
        ".agents/skills/bro".source = ./skills/pstack/bro;
        ".agents/skills/unslop".source = ./skills/pstack/unslop;
        ".claude/skills/unslop".source = ./skills/pstack/unslop;
        ".gemini/config/skills/bro".source = ./skills/pstack/bro;
        ".gemini/config/skills/unslop".source = ./skills/pstack/unslop;
        ".pi/agent/skills/bro".source = ./skills/pstack/bro;
      }
    ]
  );
}
