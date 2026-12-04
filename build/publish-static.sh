#!/bin/bash
# Publish a tested build to static.intentapp.dev: CloudFront over the private
# bucket s3://$STATIC_BUCKET. CI runs this on main after the boot test, with
# credentials for the intent-os CI role. Layout:
#   os/iso/<build>/                 ISOs, SHA256SUMS, Apple silicon image (immutable)
#   os/iso/latest/, os/iso/latest.json   the newest installer (short cache)
#   os/repo/<arch>/                 the intent-os pacman repo
#   os/channel/channel.env          the update channel
#   arch/<date>/<repo>/os/x86_64/   the Arch snapshot: databases and the packages
#                                   an install downloads, with their .sig files
#   arch/alarm/<build>/aarch64/<repo>/  the Arch Linux ARM databases and packages
#                                   the aarch64 build used (Arch Linux ARM has no archive)
# Devices try these URLs first and fall through to the upstream hosts, so a
# file missing here only costs a 403.
#
# Usage: build/publish-static.sh <x86_64 out dir> <aarch64 out dir>
# Env: STATIC_BUCKET, STATIC_DISTRIBUTION_ID, STATIC_URL, BUILD_ID, ARCHIVE_DATE,
#      PUBLISH_ISO=1 when this build made new installers (SHA256SUMS in the cwd).
set -euo pipefail

S3=s3://${STATIC_BUCKET:?}
IMMUTABLE="public, max-age=31536000, immutable"
MUTABLE="public, max-age=60"
ARCHIVE=https://archive.archlinux.org/repos
JOBS=16

log() { printf '\n==> %s\n' "$*"; }
warn() { echo "::warning::$*"; }

# pacman sends "+" in a file name as is, and S3 reads a "+" in a URL path as
# a space. So a key with "+" (glibc-2.44+r78+...) also gets a copy whose
# name has spaces there, which is the key such a request finds.
#   plus_alias <key> <cache-control>
plus_alias() {
  [[ $1 == *+* ]] || return 0
  aws s3 cp --only-show-errors --metadata-directive REPLACE --cache-control "$2" \
    "$S3/$1" "$S3/${1//+/ }"
}

# put <file> <key> <cache-control>
put() {
  aws s3 cp --only-show-errors --cache-control "$3" "$1" "$S3/$2"
  plus_alias "$2" "$3"
}

# copy <from key> <to key>: a server-side copy, so unchanged packages are not
# downloaded again for each snapshot.
copy() {
  aws s3 cp --only-show-errors --metadata-directive REPLACE --cache-control "$IMMUTABLE" \
    "$S3/$1" "$S3/$2"
  plus_alias "$2" "$IMMUTABLE"
}

# keys <prefix>: every key under the prefix.
keys() {
  aws s3api list-objects-v2 --bucket "$STATIC_BUCKET" --prefix "$1" \
    --query 'Contents[].Key' --output text | tr '\t' '\n' | grep -v '^None$' || true
}

# One snapshot file: copy it from an older snapshot, else from the local
# build output (aarch64) or archive.archlinux.org (x86_64). A file that
# cannot be fetched stays missing: devices then get it upstream.
#   snapshot-file <key> <suffix shared across snapshots> <existing keys file>
#                 <local file or -> <download url or ->
snapshot_file() {
  local key=$1 suffix=$2 existing=$3 file=$4 url=$5 src tmp
  src=$(awk -v s="$suffix" 'length($0) > length(s) && substr($0, length($0) - length(s) + 1) == s { print; exit }' "$existing")
  if [[ -n $src ]]; then
    copy "$src" "$key"
  elif [[ $file != - && -f $file ]]; then
    put "$file" "$key" "$IMMUTABLE"
  elif [[ $url != - ]]; then
    tmp=$(mktemp)
    if curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 --max-time 900 -o "$tmp" "$url"; then
      put "$tmp" "$key" "$IMMUTABLE"
    elif [[ $key != *.sig ]]; then
      warn "could not fetch $url"
    fi
    rm -f "$tmp"
  elif [[ $key != *.sig ]]; then
    warn "no source for $key"
  fi
}

# snapshot_dir <layout> <prefix> <repo>: where a repo's files go.
#   x86_64: arch/<date>/<repo>/os/x86_64   alarm: arch/alarm/<build>/aarch64/<repo>
snapshot_dir() {
  if [[ $1 == alarm ]]; then echo "$2/aarch64/$3"; else echo "$2/$3/os/x86_64"; fi
}

# snapshot <layout> <prefix> <downloads.txt> <local dir with <repo>/ or -> <archive url or ->
# Packages first, databases last, so a database never names a file that is
# still on its way.
snapshot() {
  local layout=$1 prefix=$2 list=$3 dir=$4 url=$5 existing repo file f d
  existing=$(mktemp)
  if [[ $layout == alarm ]]; then keys arch/alarm/; else keys arch/ | { grep -v '^arch/alarm/' || true; }; fi > "$existing"
  while read -r repo file; do
    d=$(snapshot_dir "$layout" "$prefix" "$repo")
    for f in "$file" "$file.sig"; do
      grep -qxF "$d/$f" "$existing" && continue
      printf '%s\n' "$d/$f" "/${d#"$prefix"/}/$f" "$existing" \
        "$([[ $dir == - ]] && echo - || echo "$dir/$repo/$f")" \
        "$([[ $url == - ]] && echo - || echo "$url/$repo/os/x86_64/$f")"
    done
  done < "$list" | xargs -r -d '\n' -n 5 -P "$JOBS" "$0" snapshot-file
  # Keys with "+" published before their space-named copies existed.
  { grep -F '+' "$existing" || true; } | while read -r key; do
    grep -qxF "${key//+/ }" "$existing" || plus_alias "$key" "$IMMUTABLE"
  done
  local tmp
  tmp=$(mktemp)
  # Every repo the devices use, even one no install downloads from.
  { awk '{print $1}' "$list"
    if [[ $dir != - ]]; then find "$dir" -mindepth 1 -maxdepth 1 -type d -printf '%f\n'; else printf '%s\n' core extra; fi
  } | sort -u | while read -r repo; do
    if [[ $dir != - ]]; then
      cp "$dir/$repo/$repo.db" "$tmp"
    else
      curl -fsSL --retry 5 --retry-all-errors -o "$tmp" "$url/$repo/os/x86_64/$repo.db"
    fi
    put "$tmp" "$(snapshot_dir "$layout" "$prefix" "$repo")/$repo.db" "$IMMUTABLE"
  done
  rm -f "$existing" "$tmp"
}

# The files a pacman database names (and their signatures).
db_files() {
  local tmp
  tmp=$(mktemp -d)
  tar -xf "$1" -C "$tmp"
  sed -n '/^%FILENAME%$/{n;p}' "$tmp"/*/desc | while read -r f; do echo "$f"; echo "$f.sig"; done
  rm -rf "$tmp"
}

# repo <arch> <dir>: new files first, databases last; then delete the files
# that neither the new nor the previous database lists (a device may be
# mid-update on the previous one).
repo() {
  local dir=$2 prefix=os/repo/$1 existing prev keep f key
  existing=$(mktemp) prev=$(mktemp) keep=$(mktemp)
  keys "$prefix/" > "$existing"
  aws s3 cp --only-show-errors "$S3/$prefix/intent-os.db" "$prev" 2>/dev/null || : > "$prev"
  local overwritten=() name uploads
  uploads=$(mktemp)
  for f in "$dir"/*; do
    name=${f##*/}
    [[ $name == intent-os.db* || $name == intent-os.files* ]] && continue
    # Rebuilt packages that keep their version (intent-appimage, DKMS
    # drivers) and re-signed T2 packages reuse a name with new bytes.
    grep -qxF "$prefix/$name" "$existing" && overwritten+=("/$prefix/$name")
    printf '%s\n%s\n' "$f" "$S3/$prefix/$name" >> "$uploads"
  done
  xargs -r -d '\n' -n 2 -P "$JOBS" aws s3 cp --only-show-errors --cache-control "$IMMUTABLE" < "$uploads"
  for f in "$dir"/*+*; do
    [[ -e $f ]] && plus_alias "$prefix/${f##*/}" "$IMMUTABLE"
  done
  rm -f "$uploads"
  if (( ${#overwritten[@]} )); then
    # The databases must not name new bytes that CloudFront still caches old.
    log "Refreshing ${#overwritten[@]} reused names in $prefix"
    local id
    id=$(aws cloudfront create-invalidation --distribution-id "$STATIC_DISTRIBUTION_ID" \
      --paths "${overwritten[@]}" --query Invalidation.Id --output text)
    # Reading the status needs cloudfront:GetInvalidation; without it, wait
    # as long as an invalidation usually takes.
    if ! aws cloudfront wait invalidation-completed --distribution-id "$STATIC_DISTRIBUTION_ID" --id "$id" 2>/dev/null; then
      warn "could not read invalidation $id; waiting 5 minutes instead"
      sleep 300
    fi
  fi
  for f in "$dir"/intent-os.db* "$dir"/intent-os.files*; do
    put "$f" "$prefix/${f##*/}" "$MUTABLE"
  done
  { ls "$dir"; if [[ -s $prev ]]; then db_files "$prev"; fi; } | sed "s|^|$prefix/|" |
    awk '{ print; if (index($0, "+")) { gsub(/\+/, " "); print } }' | sort -u > "$keep"
  { grep -vxF -f "$keep" "$existing" || true; } | while read -r key; do
    aws s3 rm --only-show-errors "$S3/$key"
  done
  rm -f "$existing" "$prev" "$keep"
}

# isos <x86 dir> <arm dir>: this build's installers, then the latest pointers.
isos() {
  local x86=$1 arm=$2 prefix=os/iso/$BUILD_ID f
  local files=("$x86"/iso/*.iso "$arm"/iso/*.iso SHA256SUMS
    "$arm"/asahi/*.zip "$arm"/asahi/installer_data.json "$arm"/asahi/install-apple-silicon.sh)
  for f in "${files[@]}"; do put "$f" "$prefix/${f##*/}" "$IMMUTABLE"; done
  local x86_iso arm_iso zip
  x86_iso=$(basename "$x86"/iso/*-x86_64.iso)
  arm_iso=$(basename "$arm"/iso/*-aarch64.iso)
  zip=$(basename "$arm"/asahi/*.zip)
  # Stable names for the README links.
  aws s3 cp --only-show-errors --metadata-directive REPLACE --cache-control "public, max-age=300" \
    "$S3/$prefix/$x86_iso" "$S3/os/iso/latest/intent-os-x86_64.iso"
  aws s3 cp --only-show-errors --metadata-directive REPLACE --cache-control "public, max-age=300" \
    "$S3/$prefix/$arm_iso" "$S3/os/iso/latest/intent-os-aarch64.iso"
  local sums
  sums=$(mktemp)
  {
    awk -v f="$x86_iso" '$2 == f || $2 == "./" f { print $1 "  intent-os-x86_64.iso" }' SHA256SUMS
    awk -v f="$arm_iso" '$2 == f || $2 == "./" f { print $1 "  intent-os-aarch64.iso" }' SHA256SUMS
  } > "$sums"
  [[ $(wc -l < "$sums") == 2 ]] || { echo "error: SHA256SUMS lacks $x86_iso or $arm_iso" >&2; exit 1; }
  put "$sums" os/iso/latest/SHA256SUMS "$MUTABLE"
  put "$arm/asahi/installer_data.json" os/iso/latest/installer_data.json "$MUTABLE"
  put "$arm/asahi/install-apple-silicon.sh" os/iso/latest/install-apple-silicon.sh "$MUTABLE"
  jq -n --arg build "$BUILD_ID" --arg date "$ARCHIVE_DATE" --arg base "$STATIC_URL/$prefix" \
    --arg x86 "$x86_iso" --arg arm "$arm_iso" --arg zip "$zip" '{
      build_id: $build, archive_date: $date,
      x86_64: "\($base)/\($x86)", aarch64: "\($base)/\($arm)",
      apple_silicon: "\($base)/\($zip)", sha256sums: "\($base)/SHA256SUMS"
    }' > "$sums"
  put "$sums" os/iso/latest.json "$MUTABLE"
  rm -f "$sums"
}

# prune <prefix> <depth regex> <kept name>...: delete snapshots no channel or
# installer names.
prune() {
  local prefix=$1 pattern=$2 name
  shift 2
  keys "$prefix" | sed -nE "s|^$prefix($pattern)/.*|\1|p" | sort -u | while read -r name; do
    if printf '%s\n' "$@" | grep -qxF "$name"; then continue; fi
    log "Deleting $prefix$name/"
    aws s3 rm --only-show-errors --recursive "$S3/$prefix$name/"
  done
}

main() {
  local x86=${1:?usage: $0 <x86_64 out dir> <aarch64 out dir>} arm=${2:?}
  : "${STATIC_DISTRIBUTION_ID:?}" "${STATIC_URL:?}" "${BUILD_ID:?}" "${ARCHIVE_DATE:?}"
  local channel prev_date="" prev_build="" latest
  channel=$(aws s3 cp "$S3/os/channel/channel.env" - 2>/dev/null || true)
  prev_date=$(sed -n 's/^ARCHIVE_DATE=//p' <<< "$channel")
  prev_build=$(sed -n 's/^BUILD_ID=//p' <<< "$channel")

  log "Arch snapshot $ARCHIVE_DATE (x86_64)"
  snapshot x86_64 "arch/$ARCHIVE_DATE" "$x86/arch/downloads.txt" - "$ARCHIVE/$ARCHIVE_DATE"
  log "Arch Linux ARM packages of build $BUILD_ID (aarch64)"
  snapshot alarm "arch/alarm/$BUILD_ID" "$arm/alarm/downloads.txt" "$arm/alarm" -

  if [[ -f $x86/keyring/intent-os.gpg ]]; then
    log "intent-os package repos"
    repo x86_64 "$x86/repo"
    repo aarch64 "$arm/repo"
  else
    warn "unsigned build: the intent-os repos are not published"
  fi

  if [[ ${PUBLISH_ISO:-0} == 1 ]]; then
    log "Installers"
    isos "$x86" "$arm"
  fi

  log "Update channel"
  put "$x86/channel.env" os/channel/channel.env "$MUTABLE"
  aws cloudfront create-invalidation --distribution-id "$STATIC_DISTRIBUTION_ID" --query Invalidation.Id --output text \
    --paths /os/channel/channel.env '/os/repo/x86_64/intent-os.*' '/os/repo/aarch64/intent-os.*' \
    '/os/iso/latest/*' /os/iso/latest.json

  # Keep the snapshots the new and the previous channel and the newest
  # installer name; delete the rest.
  latest=$(aws s3 cp "$S3/os/iso/latest.json" - 2>/dev/null || echo '{}')
  prune arch/ '[0-9]{4}/[0-9]{2}/[0-9]{2}' "$ARCHIVE_DATE" "$prev_date" "$(jq -r '.archive_date // empty' <<< "$latest")"
  prune arch/alarm/ '[^/]+' "$BUILD_ID" "$prev_build" "$(jq -r '.build_id // empty' <<< "$latest")"
  log "Published to $STATIC_URL"
}

case ${1:-} in
  snapshot-file) shift; snapshot_file "$@" ;;
  *) main "$@" ;;
esac
