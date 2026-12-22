{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
  ];

  system.stateVersion = "26.05";

  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    settings = {
      General = {
        Enable = "Source,Sink,Media,Socket";
        Experimental = true; # Enables enhanced A2DP codecs (AAC/SBC-XQ) and battery status
        FastConnectable = true;
      };
    };
  };
  nixpkgs.config.allowUnfree = true;
  nix.settings = {
    max-jobs = "auto";
    cores = 0;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    http-connections = 50;
    max-substitution-jobs = 32;
    download-buffer-size = 67108864;
    connect-timeout = 5;
    stalled-download-timeout = 15; # Fail over quickly if an Asian mirror stalls mid-download
    fallback = true;

    # Lower priority number = queried first
    substituters = [
      "https://cache.nixos.org?priority=10"
      "https://nix-community.cachix.org?priority=40"
      "https://claude-code.cachix.org?priority=41"
      "https://mirrors.ustc.edu.cn/nix-channels/store?priority=50"
    ];

    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
    ];
    trusted-users = [
      "root"
      "@wheel"
    ];
  };

  boot = {
    binfmt = {
      emulatedSystems = [ "aarch64-linux" ];
      # Preloads static qemu-aarch64 with kernel 'F' (fixBinary) so Docker --platform linux/arm64 and chroots also work.
      preferStaticEmulators = true;
    };
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
    kernelPackages = pkgs.linuxPackages; # Default LTS kernel (always supported by OpenZFS)
    # Disable AHCI LPM (med_power_with_dipm) and cap SATA Gen3 -> Gen2 (3.0Gbps) for uniform RAIDZ1 link stability
    kernelParams = [
      "btusb.enable_autosuspend=0"
      "ahci.mobile_lpm_policy=1"
      # shortcut: global 3.0Gbps SATA cap until ata1 cable/PSU 5V rail are verified; remove once 6.0Gbps scrubs cleanly
      "libata.force=3.0Gbps"
    ];
    supportedFilesystems = [ "zfs" ];
    zfs = {
      forceImportRoot = false;
      devNodes = "/dev/disk/by-partuuid"; # Ensures reliable boot import across identical SATA SSDs
    };
  };

  networking = {
    hostName = "workstation";
    hostId = "8425e349"; # Required by ZFS to identify this machine's pool
    networkmanager.enable = true;
    # Prefer wired Ethernet (enp42s0 IPv4) over secondary Wi-Fi IPv6 (wlp41s0)
    getaddrinfo.precedence = {
      "::ffff:0:0/96" = 100;
      "::1/128" = 50;
      "::/0" = 40;
      "2002::/16" = 30;
      "::/96" = 20;
      "fc00::/7" = 5;
    };
  };

  time.timeZone = "Asia/Calcutta";

  users = {
    defaultUserShell = pkgs.zsh;
    # Pin rtkit outside the 400-999 dynamic system-user range so non-userns containers
    # (e.g. containers.media's nsncd on UID 997) cannot exhaust rtkit's internal RLIMIT_NPROC=3.
    users.rtkit.uid = 45;
    groups.rtkit.gid = 45;
    users.sid = {
      isNormalUser = true;
      extraGroups = [
        "networkmanager"
        "docker"
        "wheel"
        "video"
      ];
      shell = pkgs.zsh;
    };
  };

  programs = {
    appimage = {
      enable = true;
      binfmt = true;
      package = pkgs.appimage-run.override {
        extraPkgs = pkgs: [
          pkgs.freetype
        ];
      };
    };
    hyprland.enable = true;
    hyprlock.enable = true;
    seahorse.enable = true;
    nix-ld = {
      enable = true;
      libraries = with pkgs; [ stdenv.cc.cc ];
    };
    # Login shell only. Prompt, aliases, and plugins live in home.nix.
    zsh.enable = true;
    git = {
      enable = true;
      config = {
        credential."https://github.com".helper = [
          ""
          "!${lib.getExe pkgs.gh} auth git-credential"
        ];
        credential."https://gist.github.com".helper = [
          ""
          "!${lib.getExe pkgs.gh} auth git-credential"
        ];
      };
    };
    mtr.enable = true;
    gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
      pinentryPackage = pkgs.pinentry-gnome3;
      settings = {
        default-cache-ttl = 1800;
        max-cache-ttl = 7200;
        allow-loopback-pinentry = "";
      };
    };
  };

  environment = {
    # Materialize CA bundle as a regular file so Antigravity Hub's sbox (localcert) does not hit a dangling /nix/store symlink
    etc."ssl/certs/ca-certificates.crt".mode = "0444";
    sessionVariables.NIXOS_OZONE_WL = "1";
    systemPackages = with pkgs; [
      openssl
      gtk3
      gtkmm3
      gsettings-qt
      neovim
      gh
      glib
      polkit_gnome
      tailscale
      gnupg
      pinentry-gnome3
      gcr_4
      libsecret
      gnome-keyring
      zsh
      rtkit
      smartmontools
    ];
  };

  fonts.packages = with pkgs; [ meslo-lgs-nf ];
  virtualisation.docker.enable = true;
  systemd.services.docker.unitConfig.RequiresMountsFor = "/var/lib/docker";

  security = {
    rtkit.enable = true; # Required for PipeWire audio threads to get realtime priority
    polkit.enable = true;
    pam.services = {
      ly.enableGnomeKeyring = true;
      login.enableGnomeKeyring = true;
    };
    sudo.wheelNeedsPassword = false;
  };
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 16 * 1024; # 16 GiB
    }
  ];

  fileSystems."/var/lib/docker" = {
    device = "zhome/docker";
    fsType = "zfs";
  };

  fileSystems."/home/sid/mnt" = {
    device = "/dev/disk/by-uuid/6d8a6aa4-9cec-4865-9b51-b1a20100051d";
    fsType = "ext4";
    options = [
      "defaults"
      "noatime"
      "nofail"
    ];
  };

  systemd.tmpfiles.rules = [
    "d /home/sid/mnt 0775 sid users -"
  ];

  boot.zswap = {
    enable = true;
    compressor = "zstd";
    maxPoolPercent = 25;
  };

  services = {
    fstrim.enable = true;
    zfs = {
      autoScrub.enable = true;
      # zhome uses pool-level autotrim=on; disable redundant weekly full-pool trim
      trim.enable = false;
    };
    blueman.enable = true;
    postgresql = {
      enable = true;
      ensureDatabases = [ "mydatabase" ];
      authentication = pkgs.lib.mkOverride 10 ''
        #type database  DBuser  auth-method
        local all       all     trust
      '';
    };
    dbus.packages = [
      pkgs.gcr_4
      pkgs.gnome-keyring
    ];
    tailscale.enable = true;
    cloudflare-warp = {
      enable = true;
      package = pkgs.cloudflare-warp.override { headless = true; };
      openFirewall = false;
    };
    printing.enable = true;
    openssh = {
      enable = true;
      settings.PermitRootLogin = "no";
    };
    gnome.gnome-keyring.enable = true;
    pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      wireplumber.enable = true; # Manages Bluetooth SPA endpoints and codec switching
    };
    displayManager.ly = {
      enable = true;
      x11Support = false;
      settings = {
        # shortcut: workaround for nixpkgs#602271 (ly.nix references finalConfig.tty); remove once nixos-unstable updates past 39b5f66
        tty = lib.mkDefault 1;
        animation = "matrix";
        clock = "%a %d %b %H:%M";
        default_input = "login";
        load = true;
        save = true;
        clear_password = true;
      };
    };
    xserver.xkb = {
      layout = "us";
      options = "eurosign:e,caps:escape";
    };
  };

  # Prevent rapid multi-interface resolvconf updates at boot from tripping nscd start-limit-hit
  systemd.services.nscd.unitConfig.StartLimitBurst = 30;

  # Provide /bin/bash symlink for tools and sandboxes expecting an FHS bash path
  system.activationScripts.binbash = ''
    mkdir -m 0755 -p /usr/bin
    ln -sfn ${pkgs.bashInteractive}/bin/bash /usr/bin/.bash.tmp
    mv -f /usr/bin/.bash.tmp /usr/bin/bash
  '';
}
