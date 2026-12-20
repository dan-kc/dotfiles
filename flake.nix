{
  description = "dots...";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nix-darwin.url = "github:nix-darwin/nix-darwin/master";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager/master";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    sops-nix.url = "github:Mic92/sops-nix";

    helm = {
      url = "git+ssh://git@github.com/dan-kc/helm.git";
      flake = false;
    };


    fenix = {
      url = "github:nix-community/fenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Release tag; `home/agents` builds it with nixpkgs' recipe since upstream's flake is stale.
    codex = {
      url = "github:openai/codex/rust-v0.177.3";
      flake = false;
    };

    neovim = {
      url = "github:dan-kc/neovim";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lgtm = {
      url = "path:/Users/daniel/projects/lgtm";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    tuxedo-nixos.url = "github:sund3RRR/tuxedo-nixos";
    xremap-flake.url = "github:xremap/nix-flake";

    nix-colors.url = "github:misterio77/nix-colors";

    yazi-base16 = {
      url = "github:matt-dong-123/base16.yazi";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      nix-darwin,
      home-manager,
      self,
      ...
    }@inputs:
    let
      system = "x86_64-linux";
      mkDevShell =
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
          };
        in
        pkgs.mkShell {
          buildInputs = with pkgs; [
            sops
            age
            ssh-to-age
            opentofu
            awscli2
            jq
            git
            openssh
            shellcheck
          ];
        };
      mkMacHome =
        { username, modules }:
        home-manager.lib.homeManagerConfiguration {
          pkgs = import nixpkgs {
            system = "aarch64-darwin";
          };
          extraSpecialArgs = { inherit inputs; };
          modules = [
            {
              home = {
                inherit username;
                homeDirectory = "/Users/${username}";
              };
            }
          ]
          ++ modules;
        };
    in
    {
      devShells = {
        x86_64-linux.default = mkDevShell "x86_64-linux";
        aarch64-darwin.default = mkDevShell "aarch64-darwin";
      };
      nixosConfigurations = {
        box = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit inputs;
          };
          modules = [
            ./system/common
            ./system/box
          ];
        };
        plank = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit inputs;
          };
          modules = [
            ./system/common
            ./system/plank
          ];
        };
      };

      darwinConfigurations.mac-mini = nix-darwin.lib.darwinSystem {
        specialArgs.helmSource = inputs.helm;
        modules = [
          inputs.sops-nix.darwinModules.sops
          ./system/mac-mini
          home-manager.darwinModules.home-manager
          {
            home-manager.extraSpecialArgs = { inherit inputs; };
            home-manager.users.daniel.imports = [
              ./home/agents
              ./home/agents/shared.nix
              ./home/base/terminal.nix
              ./home/base/skills.nix
              ./home/base/open-code-review
              ./home/base/antigravity-cli.nix
              ./home/platforms/darwin/simulator.nix
              ./home/platforms/darwin/ssh-clipboard.nix
              {
                simulator.device = "FC7BC9E5-A0E3-4362-8967-50DAE5EEB04A";
                home.stateVersion = "26.05";
                home.sessionPath = [ "$HOME/.local/bin" ];
                home.file."Library/Application Support/lazygit/config.yml".source = ./home/base/lazygit.yml;
                programs.git.settings.url."git@github.com:".insteadOf = "https://github.com/";
                programs.ssh = {
                  enable = true;
                  enableDefaultConfig = false;
                  settings."github.com" = {
                    IdentityFile = "~/.ssh/github_ed25519";
                    IdentitiesOnly = true;
                  };
                };
              }
            ];
          }
        ];
      };

      # The MacBook uses standalone Home Manager.
      homeConfigurations = {
        danielcox = mkMacHome {
          username = "danielcox";
          modules = [
            ./home/base
            ./home/platforms/darwin

            ./home/personal
            ./home/agents/shared.nix
          ];
        };
      };
    };
}
