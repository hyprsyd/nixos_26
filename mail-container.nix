{ config, pkgs, lib, jellymail, ... }:

let
  domain = "mail.jellyfin.quest";
  mailDomain = "jellyfin.quest";
  jellymailPkg = jellymail.packages.${pkgs.stdenv.hostPlatform.system}.default;

  # Parse /run/secrets/mail.env without shell evaluation or logging secret values
  extractStalwartSecrets = pkgs.writeText "extract-stalwart-secrets.py" ''
    import grp
    import os
    import pathlib
    import pwd

    ENV_PATH = pathlib.Path("/run/secrets/mail.env")
    OUT_DIR = pathlib.Path("/run/stalwart-secrets")
    MAPPING = {
        "STALWART_ADMIN_PASS": "admin_pass",
        "STALWART_SID_PASS": "sid_pass",
        "STALWART_NOTIFY_PASS": "notify_pass",
        "BREVO_SMTP_USER": "brevo_user",
        "BREVO_SMTP_PASS": "brevo_pass",
    }

    values = {k: "" for k in MAPPING}
    for raw in ENV_PATH.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        key, val = line.split("=", 1)
        key = key.strip()
        if key not in MAPPING:
            continue
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        values[key] = val

    uid = pwd.getpwnam("stalwart").pw_uid
    gid = grp.getgrnam("stalwart").gr_gid
    OUT_DIR.mkdir(mode=0o750, parents=True, exist_ok=True)
    os.chown(OUT_DIR, 0, gid)
    os.chmod(OUT_DIR, 0o750)

    os.umask(0o377)
    for key, filename in MAPPING.items():
        target = OUT_DIR / filename
        fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o400)
        os.fchown(fd, uid, gid)
        os.fchmod(fd, 0o400)
        with os.fdopen(fd, "wb") as f:
            f.write(values[key].encode("utf-8"))
  '';

  extractNginxAuth = pkgs.writeText "extract-nginx-auth.py" ''
    import grp
    import os
    import pathlib
    import pwd
    import subprocess
    import sys

    ENV_PATH = pathlib.Path("/run/secrets/mail.env")
    OUT_DIR = pathlib.Path("/run/nginx-mail")
    OUT_FILE = OUT_DIR / "htpasswd"
    KEY = "WEBMAIL_GATE_PASS"

    password = ""
    for raw in ENV_PATH.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        key, val = line.split("=", 1)
        if key.strip() != KEY:
            continue
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        password = val

    if not password:
        print(f"{KEY} is missing or empty in {ENV_PATH}", file=sys.stderr)
        sys.exit(1)

    res = subprocess.run(
        ["${pkgs.apacheHttpd}/bin/htpasswd", "-nbBi", "sid"],
        input=password.encode("utf-8"),
        capture_output=True,
        check=True,
    )
    if not res.stdout.strip():
        print("htpasswd produced empty output", file=sys.stderr)
        sys.exit(1)

    uid = pwd.getpwnam("nginx").pw_uid
    gid = grp.getgrnam("nginx").gr_gid
    OUT_DIR.mkdir(mode=0o750, parents=True, exist_ok=True)
    os.chown(OUT_DIR, 0, gid)
    os.chmod(OUT_DIR, 0o750)

    os.umask(0o377)
    fd = os.open(OUT_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o400)
    os.fchown(fd, uid, gid)
    os.fchmod(fd, 0o400)
    with os.fdopen(fd, "wb") as f:
        f.write(res.stdout)
  '';

  checkCloudflaredMail = pkgs.writeShellScript "check-cloudflared-mail" ''
    if ! ${pkgs.jq}/bin/jq -e '(.TunnelID | strings | length) > 0' /run/secrets/cloudflared-mail.json >/dev/null 2>&1; then
      echo "cloudflared-mail: /run/secrets/cloudflared-mail.json has no TunnelID yet; skipping start" >&2
      exit 1
    fi
  '';

  startCloudflaredMail = pkgs.writeShellScript "start-cloudflared-mail" ''
    set -euo pipefail
    cred="$CREDENTIALS_DIRECTORY/cloudflared-mail.json"
    tunnel_id="$(${pkgs.jq}/bin/jq -er '.TunnelID' "$cred")"
    cat > /run/cloudflared-mail/config.yml <<EOF
    tunnel: $tunnel_id
    credentials-file: $cred
    edge-ip-version: "4"
    ingress:
      - hostname: ${domain}
        service: http://127.0.0.1:80
        originRequest:
          httpHostHeader: ${domain}
      - service: http_status:404
    EOF
    exec ${pkgs.cloudflared}/bin/cloudflared tunnel --config /run/cloudflared-mail/config.yml --no-autoupdate run
  '';
in
{
  fileSystems."/var/lib/nixos-containers/mail" = {
    device = "zhome/mail";
    fsType = "zfs";
  };

  systemd.services."container@mail".unitConfig.RequiresMountsFor = "/var/lib/nixos-containers/mail";

  services.sanoid = {
    enable = true;
    datasets."zhome/mail" = {
      autosnap = true;
      autoprune = true;
      hourly = 24;
      daily = 30;
    };
  };

  environment.systemPackages = [ jellymailPkg ];

  # Host loopback SMTP submission proxy (127.0.0.1:587 -> containers.mail 192.168.100.21:587)
  systemd.sockets.jellymail-submission-proxy = {
    description = "Host loopback SMTP submission proxy socket for Jellymail";
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "127.0.0.1:587" ];
  };

  systemd.services.jellymail-submission-proxy = {
    description = "Host loopback SMTP submission proxy to containers.mail";
    requires = [ "jellymail-submission-proxy.socket" "container@mail.service" ];
    after = [ "jellymail-submission-proxy.socket" "container@mail.service" ];
    serviceConfig = {
      ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 192.168.100.21:587";
      PrivateTmp = true;
    };
  };

  containers.mail = {
    autoStart = true;
    privateNetwork = true;
    hostAddress = "192.168.100.20";
    localAddress = "192.168.100.21";

    allowedDevices = [
      { node = "/dev/net/tun"; modifier = "rwm"; }
    ];

    # networking.nat.internalInterfaces = [ "ve-+" ] is already set in media-container.nix
    bindMounts = {
      "/dev/net/tun" = {
        hostPath = "/dev/net/tun";
        isReadOnly = false;
      };
      "/run/secrets/cloudflare.env" = {
        hostPath = "/etc/nixos/secrets/cloudflare.env";
        isReadOnly = true;
      };
      "/run/secrets/mail.env" = {
        hostPath = "/etc/nixos/secrets/mail.env";
        isReadOnly = true;
      };
      "/run/secrets/cloudflared-mail.json" = {
        hostPath = "/etc/nixos/secrets/cloudflared-mail.json";
        isReadOnly = true;
      };
    };

    config = { config, pkgs, lib, ... }: {
      system.stateVersion = "26.05";

      networking = {
        extraHosts = "127.0.0.1 ${domain} imap.${mailDomain}";
        useHostResolvConf = lib.mkForce false;
        nameservers = [ "192.168.100.20" ];
        firewall = {
          enable = true;
          checkReversePath = "loose";
          interfaces."tailscale0".allowedTCPPorts = [ 993 465 587 ];
          extraCommands = ''
            iptables -w -C nixos-fw -p tcp -s 192.168.100.20 --dport 587 -j nixos-fw-accept 2>/dev/null || iptables -w -A nixos-fw -p tcp -s 192.168.100.20 --dport 587 -j nixos-fw-accept
          '';
          extraStopCommands = ''
            iptables -w -D nixos-fw -p tcp -s 192.168.100.20 --dport 587 -j nixos-fw-accept 2>/dev/null || true
          '';
        };
      };
      services.resolved.enable = true;

      services.tailscale = {
        enable = true;
        extraSetFlags = [ "--accept-dns=false" ];
      };

      users.users.cloudflared = {
        isSystemUser = true;
        group = "cloudflared";
      };
      users.groups.cloudflared = { };

      users.users.jellymail = {
        isSystemUser = true;
        group = "jellymail";
      };
      users.groups.jellymail = { };

      # --- 1. Let's Encrypt TLS cert via Cloudflare DNS-01 (using Host Unbound) ---
      security.acme = {
        acceptTerms = true;
        defaults.email = "hyprsyd@gmail.com";
        certs."${domain}" = {
          extraDomainNames = [ "imap.${mailDomain}" ];
          dnsProvider = "cloudflare";
          dnsResolver = "192.168.100.20:53";
          # Verify TXT propagation directly against Cloudflare's authoritative NS instead of
          # local Unbound, which caches pre-challenge NXDOMAIN (SOA minimum 1800s)
          extraLegoFlags = [ "--dns.propagation.disable-rns" ];
          environmentFile = "/run/secrets/cloudflare.env";
          group = "stalwart";
          reloadServices = [ "stalwart.service" ];
        };
      };

      systemd.services."acme-order-renew-${domain}" = {
        path = [ pkgs.glibc.bin pkgs.gnugrep ];
        preStart = ''
          # Wait up to 15s for container DNS so initial ACME runs never race veth bring-up
          for _ in $(seq 1 15); do
            if getent ahostsv4 acme-v02.api.letsencrypt.org >/dev/null 2>&1; then
              break
            fi
            sleep 1
          done

          # Self-heal lego v5 orphaned accounts ("registration": null) if network ever drops mid-registration
          for acct in accounts/*/*/account.json; do
            if [ -f "$acct" ] && grep -q '"registration":[[:space:]]*null' "$acct"; then
              echo "Removing incomplete lego account directory $(dirname "$acct")..."
              rm -rf "$(dirname "$acct")"
            fi
          done
        '';
        serviceConfig = {
          RestartSec = lib.mkForce "60s";
        };
      };

      # --- 2. Stalwart Mail Server ---
      systemd.services.stalwart-secrets = {
        description = "Extract Stalwart secrets from /run/secrets/mail.env";
        before = [ "stalwart.service" ];
        wantedBy = [ "stalwart.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "stalwart-secrets";
          RuntimeDirectoryMode = "0750";
          ExecStart = "${pkgs.python3}/bin/python3 ${extractStalwartSecrets}";
        };
      };

      services.stalwart = {
        enable = true;
        stateVersion = "26.05";
        settings = {
          server.hostname = domain;
          server.max-size = 26214400;

          certificate."default" = {
            cert = "%{file:/var/lib/acme/${domain}/fullchain.pem}%";
            private-key = "%{file:/var/lib/acme/${domain}/key.pem}%";
          };

          server.tls = {
            certificate = "default";
            enable = true;
            implicit = false;
          };

          server.listener = {
            "smtp-local" = {
              bind = [ "127.0.0.1:25" ];
              protocol = "smtp";
            };
            "smtp-submission" = {
              bind = [ "0.0.0.0:587" ];
              protocol = "smtp";
            };
            "imaptls" = {
              bind = [ "0.0.0.0:993" ];
              protocol = "imap";
              tls.implicit = true;
            };
            "submissions" = {
              bind = [ "0.0.0.0:465" ];
              protocol = "smtp";
              tls.implicit = true;
            };
            "imap" = {
              bind = [ "127.0.0.1:143" ];
              protocol = "imap";
            };
            "http" = {
              bind = [ "127.0.0.1:8080" ];
              protocol = "http";
            };
          };

          auth.spf.verify.ehlo = "disable";
          auth.spf.verify.mail-from = "disable";
          auth.dmarc.verify = "disable";
          auth.iprev.verify = "disable";

          storage.directory = "in-memory";
          session.auth.directory = "'in-memory'";
          session.rcpt.directory = "'in-memory'";
          session.auth.mechanisms = "[plain, login]";

          directory."in-memory" = {
            type = "memory";
            principals = [
              {
                class = "domain";
                name = mailDomain;
              }
              {
                class = "admin";
                name = "admin";
                secret = "%{file:/run/stalwart-secrets/admin_pass}%";
              }
              {
                class = "individual";
                name = "sid";
                secret = "%{file:/run/stalwart-secrets/sid_pass}%";
                email = [ "sid@${mailDomain}" "@${mailDomain}" ];
              }
              {
                class = "individual";
                name = "notify";
                secret = "%{file:/run/stalwart-secrets/notify_pass}%";
                email = [ "notify@${mailDomain}" ];
              }
            ];
          };

          queue.route."brevo" = {
            type = "relay";
            address = "smtp-relay.brevo.com";
            port = 587;
            protocol = "smtp";
            tls.implicit = false;
            auth.username = "%{file:/run/stalwart-secrets/brevo_user}%";
            auth.secret = "%{file:/run/stalwart-secrets/brevo_pass}%";
          };

          queue.strategy.route = [
            {
              "if" = "is_local_domain('*', rcpt_domain)";
              "then" = "'local'";
            }
            {
              "else" = "'brevo'";
            }
          ];
        };
      };

      systemd.services.stalwart = {
        after = [ "stalwart-secrets.service" "acme-${domain}.service" ];
        wants = [ "stalwart-secrets.service" "acme-${domain}.service" ];
        serviceConfig = {
          ProcSubset = lib.mkForce "all";
          ProtectProc = lib.mkForce "default";
          RestrictNamespaces = lib.mkForce false;
          ProtectControlGroups = lib.mkForce false;
          ProtectKernelTunables = lib.mkForce false;
          ProtectKernelModules = lib.mkForce false;
          ProtectKernelLogs = lib.mkForce false;
          ProtectClock = lib.mkForce false;
        };
      };

      # --- 3. Roundcube Webmail behind local loopback Nginx ---
      services.roundcube = {
        enable = true;
        hostName = domain;
        maxAttachmentSize = 18;
        plugins = [ "archive" "zipdownload" ];
        extraConfig = ''
          $config['imap_host'] = 'tls://${domain}:143';
          $config['smtp_host'] = 'tls://${domain}:587';
          $config['smtp_user'] = '%u';
          $config['smtp_pass'] = '%p';
          $config['skin'] = 'elastic';
          $config['product_name'] = 'Jellymail';
        '';
      };

      systemd.services.nginx-mail-auth = {
        description = "Generate nginx Basic Auth htpasswd from /run/secrets/mail.env";
        before = [ "nginx.service" ];
        wantedBy = [ "nginx.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "nginx-mail";
          RuntimeDirectoryMode = "0750";
          ExecStart = "${pkgs.python3}/bin/python3 ${extractNginxAuth}";
        };
      };

      services.nginx = {
        appendHttpConfig = "limit_req_zone $http_cf_connecting_ip zone=mail_gate:10m rate=10r/m;";
        virtualHosts."${domain}" = {
          forceSSL = false;
          enableACME = false;
          listen = [ { addr = "127.0.0.1"; port = 80; } ];
          extraConfig = lib.mkAfter ''
            auth_basic "Jellymail";
            auth_basic_user_file /run/nginx-mail/htpasswd;
          '';
          locations."/".extraConfig = lib.mkAfter ''
            limit_req zone=mail_gate burst=20 nodelay;
          '';
          locations."~* \\.php(/|$)".extraConfig = lib.mkAfter ''
            limit_req zone=mail_gate burst=20 nodelay;
          '';
          locations."= /_ingest" = {
            priority = 100;
            proxyPass = "http://127.0.0.1:8025";
            extraConfig = ''
              auth_basic off;
              client_max_body_size 26M;
              proxy_http_version 1.1;
              proxy_request_buffering on;
            '';
          };
        };
      };

      systemd.services.nginx = {
        after = [ "nginx-mail-auth.service" ];
        wants = [ "nginx-mail-auth.service" ];
      };

      # --- 4. Jellymail Local HTTP Ingest Bridge ---
      systemd.services.jellymail-ingest = {
        description = "Local HTTP ingest bridge from Cloudflare Email Worker into Stalwart";
        wantedBy = [ "multi-user.target" ];
        after = [ "stalwart.service" ];
        wants = [ "stalwart.service" ];
        serviceConfig = {
          Type = "simple";
          User = "jellymail";
          Group = "jellymail";
          EnvironmentFile = "/run/secrets/mail.env";
          ExecStart = "${jellymailPkg}/bin/jellymail ingest";
          Restart = "always";
          RestartSec = "5s";
        };
      };

      # --- 5. Cloudflare Tunnel for Webmail ---
      systemd.services.cloudflared-mail = {
        description = "Cloudflare Tunnel for ${domain}";
        wantedBy = [ "multi-user.target" ];
        after = [ "nginx.service" "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          Type = "simple";
          User = "cloudflared";
          Group = "cloudflared";
          RuntimeDirectory = "cloudflared-mail";
          RuntimeDirectoryMode = "0750";
          # LoadCredential gives unprivileged cloudflared read access to 0600 root-owned secrets
          LoadCredential = [ "cloudflared-mail.json:/run/secrets/cloudflared-mail.json" ];
          ExecCondition = "+${checkCloudflaredMail}";
          ExecStart = "${startCloudflaredMail}";
          Restart = "on-failure";
          RestartSec = "10s";
        };
      };
    };
  };
}
