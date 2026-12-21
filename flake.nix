{
  description = "workstation";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    antigravity = {
      url = "path:./antigravity";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zen-browser = {
      url = "github:youwen5/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Keep claude-code on its own nixpkgs lock so hashes match claude-code.cachix.org
    claude-code = {
      url = "github:sadjow/claude-code-nix";
    };
    jellymail = {
      url = "git+file:///home/sid/projects/jellymail";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  nixConfig = {
    extra-substituters = [
      "https://cache.nixos.org?priority=10"
      "https://nix-community.cachix.org?priority=40"
      "https://claude-code.cachix.org?priority=41"
      "https://mirrors.ustc.edu.cn/nix-channels/store?priority=50"
    ];
    extra-trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
    ];
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      antigravity,
      zen-browser,
      claude-code,
      jellymail,
      ...
    }:
    {
      apps.x86_64-linux.update-antigravity = antigravity.apps.x86_64-linux.update;

      nixosConfigurations.workstation = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit jellymail; };
        modules = [
          ./configuration.nix
          ./local-dns.nix
          ./media-container.nix
          ./mail-container.nix
          ./llm-container.nix
          {
            nixpkgs.overlays = [ claude-code.overlays.default ];
          }
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.backupFileExtension = "hm-backup";
            home-manager.extraSpecialArgs = {
              inherit antigravity zen-browser claude-code;
            };
            home-manager.users.sid = ./home.nix;
          }
        ];
      };
    };
}
