{
  config,
  lib,
  pkgs,
  antigravity,
  zen-browser,
  claude-code,
  ...
}:

{
  home.username = "sid";
  home.homeDirectory = "/home/sid";
  home.stateVersion = "26.05";

  home.sessionVariables = {
    EDITOR = "nvim";
    VISUAL = "nvim";
  };

  programs = {
    obsidian = {
      enable = true;
      vaults.notes.target = "Documents/Obsidian";
    };

    zellij = {
      enable = true;
      extraConfig = ''
        default_mode "locked"
        default_layout "compact"
        theme "gruvbox-dark"
        on_force_close "quit"
        copy_command "wl-copy"
        mouse_mode true
        pane_frames false
        support_kitty_keyboard_protocol true
        show_startup_tips false

        keybinds preset="unlock-first" {
          locked {
            bind "Alt Enter" { NewPane; }
            bind "Alt q" { CloseFocus; }
          }
          normal {
            bind "Alt Enter" { NewPane; SwitchToMode "locked"; }
            bind "Alt q" { CloseFocus; SwitchToMode "locked"; }
          }
        }
      '';
    };

    zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion = {
        enable = true;
        highlight = "fg=#665c54";
        strategy = [
          "history"
          "completion"
        ];
      };
      syntaxHighlighting.enable = true;
      history = {
        size = 100000;
        save = 100000;
        ignoreAllDups = true;
        ignoreSpace = true;
        share = true;
        extended = true;
      };
      setOptions = [
        "AUTO_CD"
        "AUTO_PUSHD"
        "PUSHD_IGNORE_DUPS"
        "HIST_REDUCE_BLANKS"
        "INTERACTIVE_COMMENTS"
        "COMPLETE_IN_WORD"
      ];
      oh-my-zsh = {
        enable = true;
        theme = "";
        plugins = [
          "git"
          "gitfast"
          "golang"
          "docker"
          "docker-compose"
          "sudo"
          "extract"
          "command-not-found"
          "colored-man-pages"
          "history-substring-search"
          "flutter"
        ];
      };
      shellAliases = {
        vi = "nvim";
        vim = "nvim";
        ll = "ls -lah --color=auto";
        la = "ls -A";
        gs = "git status -sb";
        gundo = "git reset --soft HEAD~1";
        dc = "docker compose";
        dcu = "docker compose up -d";
        dcd = "docker compose down";
        dcl = "docker compose logs -f --tail=100";
        dps = ''docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"'';
        gotest = "go test ./...";
        gor = "go run .";
        gomt = "go mod tidy";
        reload = "exec zsh";
      };
      initContent = ''
        # Source local untracked secrets (e.g. GEMINI_API_KEY) if present
        [[ -f ~/.secrets ]] && source ~/.secrets

        source ${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme
        [[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh
        source ${pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh
        bindkey '^ ' autosuggest-accept
        bindkey '^[[A' history-substring-search-up
        bindkey '^[[B' history-substring-search-down
        zstyle ':completion:*:git-checkout:*' sort false
        zstyle ':completion:*:descriptions' format '[%d]'
        zstyle ':completion:*' list-colors "''${(s.:.)LS_COLORS}"
        zstyle ':completion:*' menu no
        zstyle ':fzf-tab:*' fzf-flags --color=bg+:#3c3836,bg:#282828,spinner:#fe8019,hl:#928374 \
          --color=fg:#ebdbb2,header:#928374,info:#83a598,pointer:#fe8019 \
          --color=marker:#8ec07c,fg+:#ebdbb2,prompt:#fe8019,hl+:#fe8019
        zstyle ':fzf-tab:*' switch-group ',' '.'
        zstyle ':fzf-tab:complete:cd:*' fzf-preview 'ls -lah --color=always -- $realpath 2>/dev/null | head -n 80'
        export GOPATH="$HOME/go"
        export GOBIN="$HOME/go/bin"
        export PATH="$GOBIN:$HOME/.local/bin:$PATH"
        export EDITOR="nvim"
        export VISUAL="nvim"
        export GPG_TTY="$(tty)"
        export SSH_AUTH_SOCK="$(gpgconf --list-dirs agent-ssh-socket)"
        update() {
              (
                set -e
                cd /etc/nixos

                # Bypass ISP Fastly congestion during updates via WARP WireGuard tunnel_only (leaves local DNS untouched)
                if command -v warp-cli >/dev/null 2>&1 && systemctl is-active --quiet cloudflare-warp; then
                  sudo warp-cli --accept-tos registration show >/dev/null 2>&1 || sudo warp-cli --accept-tos registration new >/dev/null
                  sudo warp-cli --accept-tos mode tunnel_only >/dev/null
                  sudo warp-cli --accept-tos tunnel protocol set WireGuard >/dev/null
                  sudo warp-cli --accept-tos connect >/dev/null
                  trap 'sudo warp-cli --accept-tos disconnect >/dev/null 2>&1 || true' EXIT
                  for _ in {1..15}; do
                    warp-cli --accept-tos status 2>/dev/null | grep -q "Connected" && break
                    sleep 0.5
                  done
                fi

                sudo nix run .#update-antigravity -- /etc/nixos/antigravity/versions.json
                sudo nix flake update
                sudo git add .

                # Only commit and push if flake.lock (or other files) actually changed
                if ! sudo git diff --cached --quiet; then
                  sudo git commit -s -m "incremental"
                  sudo GIT_TERMINAL_PROMPT=0 git push || echo "Warning: git push failed, continuing with rebuild..."
                else
                  echo "No flake changes to commit; skipping git commit/push."
                fi

                sudo nixos-rebuild switch --flake .#workstation
              )
            }
      '';
    };
  };

  systemd.user.services.hyprpolkitagent = {
    Unit = {
      Description = "hyprpolkitagent";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Install.WantedBy = [ "graphical-session.target" ];
    Service = {
      Type = "simple";
      ExecStart = "${pkgs.hyprpolkitagent}/libexec/hyprpolkitagent";
      Restart = "on-failure";
      RestartSec = 1;
      TimeoutStopSec = 10;
    };
  };

  # Symlink entire nvim directory so colorschemes and configs are available
  xdg.configFile."nvim" = {
    source = config.lib.file.mkOutOfStoreSymlink "/home/sid/nvim";
    force = true;
  };

  xdg.mimeApps = {
    enable = true;
    defaultApplications = {
      "text/markdown" = [ "marktext.desktop" ];
      "text/x-markdown" = [ "marktext.desktop" ];

      # Preserved existing defaults from ~/.config/mimeapps.list
      "x-scheme-handler/http" = [ "zen.desktop" ];
      "x-scheme-handler/https" = [ "zen.desktop" ];
      "x-scheme-handler/chrome" = [ "zen.desktop" ];
      "text/html" = [ "zen.desktop" ];
      "application/x-extension-htm" = [ "zen.desktop" ];
      "application/x-extension-html" = [ "zen.desktop" ];
      "application/x-extension-shtml" = [ "zen.desktop" ];
      "application/xhtml+xml" = [ "zen.desktop" ];
      "application/x-extension-xhtml" = [ "zen.desktop" ];
      "application/x-extension-xht" = [ "zen.desktop" ];
      "x-scheme-handler/antigravity" = [ "antigravity-hub.desktop" ];
      "x-scheme-handler/bruno" = [ "bruno.desktop" ];
      "x-scheme-handler/postman" = [ "Postman.desktop" ];
      "x-scheme-handler/web+msteams" = [ "teams-for-linux.desktop" ];
    };
    associations.added = {
      "text/markdown" = [ "marktext.desktop" ];
      "text/x-markdown" = [ "marktext.desktop" ];
      "x-scheme-handler/http" = [
        "zen.desktop"
        "firefox.desktop"
      ];
      "x-scheme-handler/https" = [
        "zen.desktop"
        "firefox.desktop"
      ];
      "x-scheme-handler/chrome" = [
        "zen.desktop"
        "firefox.desktop"
      ];
      "text/html" = [ "zen.desktop" ];
      "application/x-extension-htm" = [ "zen.desktop" ];
      "application/x-extension-html" = [ "zen.desktop" ];
      "application/x-extension-shtml" = [ "zen.desktop" ];
      "application/xhtml+xml" = [ "zen.desktop" ];
      "application/x-extension-xhtml" = [ "zen.desktop" ];
      "application/x-extension-xht" = [ "zen.desktop" ];
      "x-scheme-handler/antigravity" = [ "antigravity-hub.desktop" ];
      "x-scheme-handler/web+msteams" = [ "teams-for-linux.desktop" ];
    };
  };

  home.packages = with pkgs; [
    neovim
    marktext
    claude-code.packages.${pkgs.stdenv.hostPlatform.system}.default
    alacritty
    foot
    waybar
    hyprpaper
    zapzap
    cloudflared
    cloudflare-ddns
    cloudflare-cli
    hypridle
    rofi-unwrapped
    nwg-look
    dunst
    wl-clipboard
    wl-gammarelay-rs
    networkmanagerapplet
    luarocks
    kdePackages.dolphin
    pavucontrol
    dconf-editor
    chromium
    playwright
    teams-for-linux
    postman
    bruno
    bruno-cli
    zen-browser.packages.${pkgs.stdenv.hostPlatform.system}.default

    # Self-managed Google Antigravity suite (Hub, FHS IDE, CLI)
    antigravity.packages.${pkgs.stdenv.hostPlatform.system}.antigravity
    antigravity.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-ide
    antigravity.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli

    git
    git-lfs
    wget
    curl
    tree
    fzf
    jq
    yq
    eza
    ripgrep
    fd
    unzip
    p7zip
    bottom
    gcc
    gnumake
    cmake
    websocat
    zig
    go
    grim
    gimp
    spotify
    spotify-tray
    playerctl
    gopls
    nodejs_22
    nodenv
    lua
    (lib.lowPrio luajit)
    lua-language-server
    tree-sitter
    nil
    sassc
    docker-compose
    (python3.withPackages (ps: [
      ps.python-lsp-server
      ps.pylsp-rope
      ps.python-lsp-black
    ]))
    (google-cloud-sdk.withExtraComponents [
      google-cloud-sdk.components.gke-gcloud-auth-plugin
      google-cloud-sdk.components.kubectl
    ])
    zsh-fzf-tab
    zsh-powerlevel10k
    zsh-completions
    fastfetch
    cargo
    blueman
  ];
}
