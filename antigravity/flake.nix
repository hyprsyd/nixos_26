{
  description = "Latest Google Antigravity suite (Hub, IDE, CLI) directly from Google";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };
      versions = builtins.fromJSON (builtins.readFile ./versions.json);

      antigravity = pkgs.antigravity-hub.overrideAttrs (old: {
        version = versions.antigravity.version;
        src = pkgs.fetchurl {
          name = "Antigravity-${versions.antigravity.version}.tar.gz";
          url = versions.antigravity.url;
          hash = versions.antigravity.hash;
        };
        # Upstream renamed the Linux binary from antigravity to antigravity-app in 2.42.0
        postFixup =
          builtins.replaceStrings
            [ "$out/share/antigravity/antigravity " ]
            [ "$out/share/antigravity/antigravity-app " ]
            (old.postFixup or "");
      });

      antigravity-ide-unwrapped = pkgs.antigravity-ide.overrideAttrs (old: {
        version = versions.antigravity-ide.version;
        src = pkgs.fetchurl {
          name = "Antigravity_IDE-${versions.antigravity-ide.version}.tar.gz";
          url = versions.antigravity-ide.url;
          hash = versions.antigravity-ide.hash;
        };
        # Preserve existing ~/.antigravity-ide profile from jacopone/antigravity-nix
        preFixup = (old.preFixup or "") + ''
          gappsWrapperArgs+=( --add-flags '--user-data-dir="''${HOME}/.antigravity-ide"' )
        '';
      });

      antigravity-ide = antigravity-ide-unwrapped.fhs.overrideAttrs {
        name = "antigravity-ide-${versions.antigravity-ide.version}";
      };

      antigravity-cli = pkgs.antigravity-cli.overrideAttrs {
        version = versions.antigravity-cli.version;
        src = pkgs.fetchurl {
          url = versions.antigravity-cli.url;
          hash = versions.antigravity-cli.hash;
        };
      };

      updater = pkgs.writeShellApplication {
        name = "update-antigravity";
        runtimeInputs = [
          pkgs.curl
          pkgs.jq
          pkgs.nix
        ];
        text = builtins.readFile ./update.sh;
      };
    in
    {
      packages.${system} = {
        inherit antigravity antigravity-ide antigravity-cli;
        default = antigravity;
      };

      apps.${system}.update = {
        type = "app";
        program = "${updater}/bin/update-antigravity";
      };
    };
}
