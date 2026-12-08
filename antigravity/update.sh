set -euo pipefail

VERSIONS_FILE="${1:-./versions.json}"
if [[ ! -f "$VERSIONS_FILE" ]]; then
  echo "Error: versions file not found: $VERSIONS_FILE" >&2
  exit 1
fi

TMP_JSON="$(mktemp "$(dirname "$VERSIONS_FILE")/.versions.json.XXXXXX")"
trap 'rm -f "$TMP_JSON" "${TMP_JSON}.new"' EXIT
cp "$VERSIONS_FILE" "$TMP_JSON"

check_url() {
  curl -sfIL --connect-timeout 10 --max-time 30 "$1" >/dev/null
}

# 1. Antigravity (2.0 Hub)
update_hub() {
  local json ver bid url cur_ver cur_bid hash
  if ! json="$(curl -sfL --connect-timeout 10 --max-time 20 \
    "https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/releases")"; then
    echo "[antigravity] warning: failed to reach releases API; keeping current pin" >&2
    return 0
  fi
  ver="$(jq -r '.[0].version // empty' <<<"$json")"
  bid="$(jq -r '.[0].execution_id // empty' <<<"$json")"
  if [[ -z "$ver" || -z "$bid" ]]; then
    echo "[antigravity] warning: unexpected API payload; keeping current pin" >&2
    return 0
  fi
  cur_ver="$(jq -r '.antigravity.version // ""' "$TMP_JSON")"
  cur_bid="$(jq -r '.antigravity.buildId // ""' "$TMP_JSON")"
  if [[ "$ver" == "$cur_ver" && "$bid" == "$cur_bid" ]]; then
    echo "[antigravity] up to date ($ver-$bid)"
    return 0
  fi
  url="https://storage.googleapis.com/antigravity-public/antigravity-hub/${ver}-${bid}/linux-x64/Antigravity.tar.gz"
  if ! check_url "$url"; then
    echo "[antigravity] warning: tarball not available at $url; keeping $cur_ver-$cur_bid" >&2
    return 0
  fi
  echo "[antigravity] updating ${cur_ver:-none} -> $ver ($bid)..."
  hash="$(nix --extra-experimental-features nix-command store prefetch-file --json --name "Antigravity-${ver}.tar.gz" "$url" | jq -r '.hash')"
  jq --arg v "$ver" --arg b "$bid" --arg u "$url" --arg h "$hash" \
    '.antigravity = {version: $v, buildId: $b, url: $u, hash: $h}' "$TMP_JSON" > "${TMP_JSON}.new"
  mv "${TMP_JSON}.new" "$TMP_JSON"
}

# 2. Antigravity IDE
update_ide() {
  local json raw_url url sha256 ver bid cur_ver cur_bid hash
  if ! json="$(curl -sfL --connect-timeout 10 --max-time 20 \
    "https://antigravity-ide-auto-updater-974169037036.us-central1.run.app/api/update/linux-x64/stable/latest")"; then
    echo "[antigravity-ide] warning: failed to reach update API; keeping current pin" >&2
    return 0
  fi
  raw_url="$(jq -r '.url // empty' <<<"$json")"
  sha256="$(jq -r '.sha256hash // empty' <<<"$json")"
  if [[ -z "$raw_url" || -z "$sha256" ]]; then
    echo "[antigravity-ide] warning: unexpected API payload; keeping current pin" >&2
    return 0
  fi
  url="${raw_url// /%20}"
  if [[ "$url" =~ /antigravity/stable/([0-9.]+)-([0-9]+)/ ]]; then
    ver="${BASH_REMATCH[1]}"
    bid="${BASH_REMATCH[2]}"
  else
    echo "[antigravity-ide] warning: could not parse version from $url; keeping current pin" >&2
    return 0
  fi
  cur_ver="$(jq -r '."antigravity-ide".version // ""' "$TMP_JSON")"
  cur_bid="$(jq -r '."antigravity-ide".buildId // ""' "$TMP_JSON")"
  if [[ "$ver" == "$cur_ver" && "$bid" == "$cur_bid" ]]; then
    echo "[antigravity-ide] up to date ($ver-$bid)"
    return 0
  fi
  if ! check_url "$url"; then
    echo "[antigravity-ide] warning: tarball not available at $url; keeping $cur_ver-$cur_bid" >&2
    return 0
  fi
  echo "[antigravity-ide] updating ${cur_ver:-none} -> $ver ($bid)..."
  hash="$(nix --extra-experimental-features nix-command hash convert --hash-algo sha256 --to sri "$sha256")"
  jq --arg v "$ver" --arg b "$bid" --arg u "$url" --arg h "$hash" \
    '."antigravity-ide" = {version: $v, buildId: $b, url: $u, hash: $h}' "$TMP_JSON" > "${TMP_JSON}.new"
  mv "${TMP_JSON}.new" "$TMP_JSON"
}

# 3. Antigravity CLI (agy)
update_cli() {
  local json ver url sha512 bid cur_ver cur_bid hash
  if ! json="$(curl -sfL --connect-timeout 10 --max-time 20 \
    "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json")"; then
    echo "[antigravity-cli] warning: failed to reach manifest API; keeping current pin" >&2
    return 0
  fi
  ver="$(jq -r '.version // empty' <<<"$json")"
  url="$(jq -r '.url // empty' <<<"$json")"
  sha512="$(jq -r '.sha512 // empty' <<<"$json")"
  if [[ -z "$ver" || -z "$url" || -z "$sha512" ]]; then
    echo "[antigravity-cli] warning: unexpected API payload; keeping current pin" >&2
    return 0
  fi
  if [[ "$url" =~ /antigravity-cli/[0-9.]+-([0-9]+)/ ]]; then
    bid="${BASH_REMATCH[1]}"
  else
    bid="unknown"
  fi
  cur_ver="$(jq -r '."antigravity-cli".version // ""' "$TMP_JSON")"
  cur_bid="$(jq -r '."antigravity-cli".buildId // ""' "$TMP_JSON")"
  if [[ "$ver" == "$cur_ver" && "$bid" == "$cur_bid" ]]; then
    echo "[antigravity-cli] up to date ($ver-$bid)"
    return 0
  fi
  if ! check_url "$url"; then
    echo "[antigravity-cli] warning: tarball not available at $url; keeping $cur_ver-$cur_bid" >&2
    return 0
  fi
  echo "[antigravity-cli] updating ${cur_ver:-none} -> $ver ($bid)..."
  hash="$(nix --extra-experimental-features nix-command hash convert --hash-algo sha512 --to sri "$sha512")"
  jq --arg v "$ver" --arg b "$bid" --arg u "$url" --arg h "$hash" \
    '."antigravity-cli" = {version: $v, buildId: $b, url: $u, hash: $h}' "$TMP_JSON" > "${TMP_JSON}.new"
  mv "${TMP_JSON}.new" "$TMP_JSON"
}

update_hub
update_ide
update_cli

if ! cmp -s "$TMP_JSON" "$VERSIONS_FILE"; then
  chmod 0644 "$TMP_JSON"
  mv "$TMP_JSON" "$VERSIONS_FILE"
  echo "Updated $VERSIONS_FILE"
fi
