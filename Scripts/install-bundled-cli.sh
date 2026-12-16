#!/bin/bash
set -euo pipefail

candidate="$1"
bin_dir="$2"
local_bin="$3"
installed="$bin_dir/val"
owner="$bin_dir/.val.sha256"
link="$local_bin/val"
. "$4"

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }

[[ -f "$candidate" && ! -L "$candidate" && -x "$candidate" ]] || exit 1
mkdir -p "$bin_dir" "$local_bin"

lock_dir="$bin_dir/.val-install-lock"
mkdir "$lock_dir" 2>/dev/null || exit 1
printf 'pid=%s\n' "$$" > "$lock_dir/owner"
chmod 600 "$lock_dir/owner"
finish() {
  status=$?
  if [[ "$(cat "$lock_dir/owner" 2>/dev/null || true)" == "pid=$$" && -f "$bin_dir/.val-install-transaction" ]]; then
    cli_txn_recover "$bin_dir" || status=1
  fi
  if [[ "$(cat "$lock_dir/owner" 2>/dev/null || true)" == "pid=$$" ]]; then
    rm -f "$lock_dir/owner"
    rmdir "$lock_dir" 2>/dev/null || true
  fi
  exit "$status"
}
trap finish EXIT
cli_txn_recover "$bin_dir"

if [[ -e "$installed" || -L "$installed" ]]; then
  [[ -f "$installed" && ! -L "$installed" && -x "$installed" ]] || exit 1
  [[ -f "$owner" && ! -L "$owner" ]] || exit 1
  recorded="$(tr -d '[:space:]' < "$owner")"
  [[ "$recorded" =~ ^[0-9a-f]{64}$ ]] || exit 1
  [[ "$(sha256 "$installed")" == "$recorded" ]] || exit 1
fi

if [[ -e "$owner" || -L "$owner" ]]; then
  [[ -f "$owner" && ! -L "$owner" && -e "$installed" ]] || exit 1
fi

if [[ -L "$link" ]]; then
  [[ "$(readlink "$link")" == "$installed" ]] || exit 1
elif [[ -e "$link" ]]; then
  exit 1
fi

candidate_hash="$(sha256 "$candidate")"
if [[ ! -e "$installed" || "$(sha256 "$installed")" != "$candidate_hash" ]]; then
  cli_txn_install "$bin_dir" "$candidate" "$candidate_hash" "bundled app CLI refresh"
fi

cli_prune_recoveries "$bin_dir"

if [[ ! -L "$link" ]]; then
  temporary="$local_bin/.val.link.$$"
  ln -s "$installed" "$temporary"
  mv "$temporary" "$link"
fi
