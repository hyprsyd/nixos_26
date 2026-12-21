#!/usr/bin/env bash
set -euo pipefail

PUBKEY=""
UNITS=()
COMPOSES=()

usage() {
  cat >&2 <<'EOF'
Usage:
  install-logreader.sh --pubkey "ssh-ed25519 AAAA..." [--unit <unit.service> ...] [--compose <stack>=<abs-compose-file> ...]
EOF
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --pubkey)
      [ "$#" -ge 2 ] || usage
      PUBKEY="$2"
      shift 2
      ;;
    --unit)
      [ "$#" -ge 2 ] || usage
      UNITS+=("$2")
      shift 2
      ;;
    --compose)
      [ "$#" -ge 2 ] || usage
      COMPOSES+=("$2")
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "must run as root" >&2
  exit 1
fi

if [ -z "$PUBKEY" ]; then
  echo "--pubkey is required" >&2
  exit 2
fi

if [ "${#UNITS[@]}" -eq 0 ] && [ "${#COMPOSES[@]}" -eq 0 ]; then
  echo "at least one --unit or --compose is required" >&2
  exit 2
fi

if ! [[ "$PUBKEY" =~ ^(ssh-ed25519|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|ssh-rsa)[[:space:]][A-Za-z0-9+/=]+([[:space:]][A-Za-z0-9_.@:-]+)?$ ]]; then
  echo "invalid --pubkey format" >&2
  exit 2
fi

for u in "${UNITS[@]}"; do
  if ! [[ "$u" =~ ^[A-Za-z0-9@_.-]+$ ]] || [[ "$u" == -* ]]; then
    echo "invalid --unit: $u" >&2
    exit 2
  fi
done

for entry in "${COMPOSES[@]}"; do
  if ! [[ "$entry" == *=* ]]; then
    echo "invalid --compose (expected stack=/abs/path): $entry" >&2
    exit 2
  fi
  stack="${entry%%=*}"
  cfile="${entry#*=}"
  if ! [[ "$stack" =~ ^[A-Za-z0-9_-]+$ ]] || [[ "$stack" == -* ]]; then
    echo "invalid compose stack name: $stack" >&2
    exit 2
  fi
  if ! [[ "$cfile" == /* ]] || [[ "$cfile" == *..* ]] || [ ! -f "$cfile" ]; then
    echo "invalid or missing compose file: $cfile" >&2
    exit 2
  fi
done

# Ensure unprivileged logreader system user exists (never in docker or sudo groups)
if ! id -u logreader >/dev/null 2>&1; then
  useradd --system --create-home --home-dir /var/lib/logreader --shell /bin/bash logreader
fi
passwd -l logreader >/dev/null 2>&1 || true
if getent group systemd-journal >/dev/null 2>&1; then
  usermod -G systemd-journal logreader
else
  usermod -G "" logreader
fi

# Double-check forbidden groups are absent
for grp in docker sudo wheel admin; do
  if id -nG logreader | tr ' ' '\n' | grep -qx "$grp"; then
    echo "ERROR: logreader unexpectedly belongs to group $grp" >&2
    exit 1
  fi
done

# Restricted authorized_keys
install -d -m 0700 -o logreader -g logreader /var/lib/logreader/.ssh
printf 'restrict,command="/usr/local/bin/read-logs.sh" %s\n' "$PUBKEY" > /var/lib/logreader/.ssh/authorized_keys
chown logreader:logreader /var/lib/logreader/.ssh/authorized_keys
chmod 0600 /var/lib/logreader/.ssh/authorized_keys

# Allowlist config (root-owned)
install -d -m 0755 -o root -g root /etc/logreader
{
  echo "# Managed by install-logreader.sh"
  echo "ALLOWED_UNITS=("
  for u in "${UNITS[@]}"; do
    printf '  "%s"\n' "$u"
  done
  echo ")"
  echo "ALLOWED_COMPOSE_STACKS=("
  for entry in "${COMPOSES[@]}"; do
    printf '  "%s"\n' "$entry"
  done
  echo ")"
} > /etc/logreader/allowlist.conf
chown root:root /etc/logreader/allowlist.conf
chmod 0644 /etc/logreader/allowlist.conf

# Forced-command dispatcher
cat > /usr/local/bin/read-logs.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

cmd="${SSH_ORIGINAL_COMMAND:-}"
if [ -z "$cmd" ] || [ "${#cmd}" -gt 200 ]; then
  echo "forbidden" >&2
  exit 1
fi
if ! [[ "$cmd" =~ ^[A-Za-z0-9_@.:[:space:]-]+$ ]]; then
  echo "forbidden" >&2
  exit 1
fi

# shellcheck disable=SC1091
source /etc/logreader/allowlist.conf

read -r -a args <<< "$cmd"
mode="${args[0]:-}"

validate_since() {
  [[ "$1" =~ ^[1-9][0-9]*[smhd]$ ]]
}

validate_lines() {
  [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 2000 ]
}

case "$mode" in
  systemd)
    if [ "${#args[@]}" -ne 4 ]; then
      echo "forbidden" >&2
      exit 1
    fi
    unit="${args[1]}"
    since="${args[2]}"
    lines="${args[3]}"
    if [[ "$unit" == -* ]] || ! [[ "$unit" =~ ^[A-Za-z0-9@_.-]+$ ]]; then
      echo "forbidden" >&2
      exit 1
    fi
    validate_since "$since" || { echo "forbidden" >&2; exit 1; }
    validate_lines "$lines" || { echo "forbidden" >&2; exit 1; }

    allowed=0
    for u in "${ALLOWED_UNITS[@]}"; do
      if [ "$u" = "$unit" ]; then
        allowed=1
        break
      fi
    done
    if [ "$allowed" -ne 1 ]; then
      echo "forbidden" >&2
      exit 1
    fi

    exec "$(command -v journalctl)" -u "$unit" --since "-$since" -n "$lines" --no-pager --output=short-iso
    ;;

  compose)
    if [ "${#args[@]}" -ne 5 ]; then
      echo "forbidden" >&2
      exit 1
    fi
    stack="${args[1]}"
    service="${args[2]}"
    since="${args[3]}"
    lines="${args[4]}"
    if [[ "$stack" == -* ]] || ! [[ "$stack" =~ ^[A-Za-z0-9_-]+$ ]]; then
      echo "forbidden" >&2
      exit 1
    fi
    if [[ "$service" == -* ]] || ! [[ "$service" =~ ^(all|[A-Za-z0-9_.-]+)$ ]]; then
      echo "forbidden" >&2
      exit 1
    fi
    validate_since "$since" || { echo "forbidden" >&2; exit 1; }
    validate_lines "$lines" || { echo "forbidden" >&2; exit 1; }

    allowed=0
    for entry in "${ALLOWED_COMPOSE_STACKS[@]}"; do
      if [ "${entry%%=*}" = "$stack" ]; then
        allowed=1
        break
      fi
    done
    if [ "$allowed" -ne 1 ]; then
      echo "forbidden" >&2
      exit 1
    fi

    exec /usr/bin/sudo -n /usr/local/sbin/logreader-compose-logs "$stack" "$service" "$since" "$lines"
    ;;

  *)
    echo "forbidden" >&2
    exit 1
    ;;
esac
EOF
chown root:root /usr/local/bin/read-logs.sh
chmod 0755 /usr/local/bin/read-logs.sh

if [ "${#COMPOSES[@]}" -gt 0 ]; then
  cat > /usr/local/sbin/logreader-compose-logs <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [ "$#" -ne 4 ]; then
  echo "forbidden" >&2
  exit 1
fi

stack="$1"
service="$2"
since="$3"
lines="$4"

if [[ "$stack" == -* ]] || ! [[ "$stack" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "forbidden" >&2
  exit 1
fi
if [[ "$service" == -* ]] || ! [[ "$service" =~ ^(all|[A-Za-z0-9_.-]+)$ ]]; then
  echo "forbidden" >&2
  exit 1
fi
if ! [[ "$since" =~ ^[1-9][0-9]*[smhd]$ ]]; then
  echo "forbidden" >&2
  exit 1
fi
if ! [[ "$lines" =~ ^[0-9]+$ ]] || [ "$lines" -lt 1 ] || [ "$lines" -gt 2000 ]; then
  echo "forbidden" >&2
  exit 1
fi

# shellcheck disable=SC1091
source /etc/logreader/allowlist.conf

compose_file=""
for entry in "${ALLOWED_COMPOSE_STACKS[@]}"; do
  if [ "${entry%%=*}" = "$stack" ]; then
    compose_file="${entry#*=}"
    break
  fi
done

if [ -z "$compose_file" ] || [ ! -f "$compose_file" ]; then
  echo "forbidden" >&2
  exit 1
fi

# Docker Go duration parser supports s/m/h but not d
docker_since="$since"
if [[ "$since" =~ ^([0-9]+)d$ ]]; then
  docker_since="$(( ${BASH_REMATCH[1]} * 24 ))h"
fi

project_dir="$(dirname "$compose_file")"
cmd=(
  /usr/bin/docker compose
  --project-name "$stack"
  --project-directory "$project_dir"
  -f "$compose_file"
  logs
  --no-color
  --timestamps
  --since "$docker_since"
  --tail "$lines"
)
if [ "$service" != "all" ]; then
  cmd+=(-- "$service")
fi

exec "${cmd[@]}"
EOF
  chown root:root /usr/local/sbin/logreader-compose-logs
  chmod 0755 /usr/local/sbin/logreader-compose-logs

  tmp_sudoers="$(mktemp)"
  cat > "$tmp_sudoers" <<'EOF'
Defaults:logreader !requiretty
logreader ALL=(root) NOPASSWD: /usr/local/sbin/logreader-compose-logs
EOF
  if ! visudo -cf "$tmp_sudoers"; then
    rm -f "$tmp_sudoers"
    echo "visudo validation failed" >&2
    exit 1
  fi
  install -m 0440 -o root -g root "$tmp_sudoers" /etc/sudoers.d/logreader
  rm -f "$tmp_sudoers"
else
  # Pure-systemd prod hardening: ensure no sudoers rule or docker wrapper lingers
  rm -f /etc/sudoers.d/logreader /usr/local/sbin/logreader-compose-logs
fi

echo "logreader installed successfully:"
id logreader
echo "allowed units: ${#UNITS[@]}, allowed compose stacks: ${#COMPOSES[@]}"
