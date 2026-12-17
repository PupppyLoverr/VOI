#!/usr/bin/env bash
# Idempotent re-clone of the research set (shallow) into research/repos/.
# Reads research/repos.list: owner/repo <TAB> group <TAB> mode
#   mode "full"            -> git clone --depth 1
#   mode "sparse:<pats>"   -> --filter=blob:none --no-checkout + non-cone sparse-checkout patterns
# Clones are untrusted third-party code: never build/install/run them.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="$here/repos"
mkdir -p "$dest"
fail=0
while IFS=$'\t' read -r slug group mode; do
  case "$slug" in ''|\#*) continue;; esac
  dir="$dest/${slug%%/*}__${slug##*/}"
  if [ -d "$dir/.git" ]; then echo "skip  $slug (exists)"; continue; fi
  rm -rf "$dir"
  url="https://github.com/$slug"
  if [ "$mode" = full ]; then
    timeout 180 git clone --depth 1 -q "$url" "$dir"
  else
    pats="${mode#sparse:}"
    timeout 180 git clone --depth 1 -q --filter=blob:none --no-checkout "$url" "$dir" &&
      git -C "$dir" sparse-checkout init --no-cone &&
      (set -f; git -C "$dir" sparse-checkout set --no-cone $pats) &&
      timeout 300 git -C "$dir" checkout -q
  fi
  if [ $? -eq 0 ] && [ -d "$dir/.git" ]; then echo "ok    $slug"; else echo "FAIL  $slug"; rm -rf "$dir"; fail=1; fi
done < "$here/repos.list"
exit $fail
