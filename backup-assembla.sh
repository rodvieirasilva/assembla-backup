#!/usr/bin/env bash
# Back up every Assembla project in this account.
#
# What it does:
#   1. Lists all Spaces via the Assembla v1 API.
#   2. Saves each Space's metadata, repository tool URLs, tickets and file metadata as JSON.
#   3. Dumps every Subversion repository with `svnrdump` (needs subversion + SVN credentials).
#
# Requirements: curl, jq, and subversion for the repository dumps
#               (on this machine: /home/linuxbrew/.linuxbrew/bin is where svn lives).
#
# Usage:
#   ./backup-assembla.sh              # API data + SVN dumps when credentials are available
#   ./backup-assembla.sh --api-only   # only the API data, no repository dumps
#
# Credentials:
#   ASSEMBLA_KEY, ASSEMBLA_KEY_SECRET, ASSEMBLA_KEY_NAME  read from ./.env (never printed)
#   SVN_USER, SVN_PASSWORD                                optional env vars (or add them to .env)
#                                                         for the SVN repository dumps
#
# Output: ./backups/<UTC timestamp>/  (spaces/, svn/, backup.log, SHA256SUMS)
#
# Not covered by the API: wiki pages and binary files. Use
# Space Settings > Backup and Data Export in the Assembla UI for those.

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ENV_FILE=${ENV_FILE:-$ROOT/.env}
DEST_ROOT=${DEST_ROOT:-$ROOT/backups}
API_BASE=${API_BASE:-https://api.assembla.com/v1}
DEST="$DEST_ROOT/assembla"
LOG="$DEST/backup.log"
API_ONLY=0
[[ "${1:-}" == "--api-only" ]] && API_ONLY=1

command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
[[ -f "$ENV_FILE" ]] || { echo "missing $ENV_FILE" >&2; exit 1; }

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

mkdir -p "$DEST/spaces" "$DEST/svn"
touch "$LOG"

log() { printf '%s %s\n' "$(date -u +%H:%M:%SZ)" "$*" | tee -a "$LOG"; }
warn() { log "WARN: $*"; }

api_get() { # <path> <output file>
  curl -fsS -H "X-Api-Key: $ASSEMBLA_KEY" -H "X-Api-Secret: $ASSEMBLA_KEY_SECRET" "$API_BASE$1" -o "$2"
}

log "Assembla backup started (same folder each run: $DEST)"
log "Destination: $DEST"

api_get "/spaces.json" "$DEST/spaces.json" || { log "cannot list spaces"; exit 1; }
mapfile -t rows < <(jq -r '.[] | [.id, .wiki_name, .name] | @tsv' "$DEST/spaces.json")
log "Found ${#rows[@]} spaces"

for row in "${rows[@]}"; do
  IFS=$'\t' read -r id wiki name <<<"$row"
  dir="$DEST/spaces/$wiki"
  mkdir -p "$dir"
  log "Space: $name ($wiki)"

  api_get "/spaces/$id.json" "$dir/space.json" || warn "space metadata failed for $wiki"

  if api_get "/spaces/$id/space_tools/repo.json" "$dir/repo_tools.json"; then
    jq -r '.[] | "  repo: \(.type) \(.url)"' "$dir/repo_tools.json" | tee -a "$LOG"
  else
    echo '[]' > "$dir/repo_tools.json"
  fi

  # Tickets, page by page (tool may not exist -> stays empty).
  echo '[]' > "$dir/tickets.json"
  page=1
  while :; do
    tmp="$dir/.tickets.$page.json"
    if ! api_get "/spaces/$id/tickets.json?per_page=100&page=$page" "$tmp"; then
      rm -f "$tmp"
      break
    fi
    count=$(jq 'length' "$tmp")
    jq -s '.[0] + .[1]' "$dir/tickets.json" "$tmp" > "$dir/.tickets.all"
    mv "$dir/.tickets.all" "$dir/tickets.json"
    rm -f "$tmp"
    if (( count < 100 )); then break; fi
    page=$((page + 1))
  done

  # File metadata only; binaries stay on Assembla.
  api_get "/spaces/$id/documents.json" "$dir/documents.json" 2>/dev/null || echo '[]' > "$dir/documents.json"
done

if (( API_ONLY )); then
  log "Skipping SVN dumps (--api-only)"
elif ! command -v svnrdump >/dev/null; then
  warn "svnrdump not found - install subversion to dump repositories"
else
  auth=(--non-interactive)
  if [[ -n "${SVN_USER:-}" && -n "${SVN_PASSWORD:-}" ]]; then
    auth+=(--username "$SVN_USER" --password "$SVN_PASSWORD")
  else
    warn "SVN_USER/SVN_PASSWORD not set - trying anonymous/cached credentials"
  fi

  for tools in "$DEST"/spaces/*/repo_tools.json; do
    space=$(basename "$(dirname "$tools")")
    while IFS=$'\t' read -r type url; do
      [[ -z "${url:-}" ]] && continue
      case "$type" in
        SubversionTool) ext=dump ;;
        Trac11Tool|TracTool)
          # Trac spaces usually pair with an SVN repo at the default path.
          ext=dump
          url="https://subversion.assembla.com/svn/$space"
          ;;
        GitTool) ext=git ;;
        *) ext=repo ;;
      esac
      out="$DEST/svn/$space.$ext"
      if [[ -s "$out" ]]; then
        log "skip $space (already dumped)"
        continue
      fi
      if [[ "$ext" == dump ]]; then
        if svnrdump dump "$url" "${auth[@]}" > "$out"; then
          log "dumped SVN $space ($(du -h "$out" | cut -f1))"
        else
          rm -f "$out"
          warn "SVN dump failed for $space ($url) - trying Git over SSH"
          if git clone --mirror "git@git.assembla.com:$space.git" "$DEST/svn/$space.git" 2>>"$LOG"; then
            log "cloned Git over SSH $space"
          else
            warn "SSH clone failed for $space too"
            rm -rf "$DEST/svn/$space.git"
          fi
        fi
      else
        if git clone --mirror "$url" "$DEST/svn/$space.git" 2>>"$LOG"; then
          log "cloned $type $space"
        else
          warn "clone failed for $space ($url)"
          rm -rf "$DEST/svn/$space.git"
        fi
      fi
    done < <(jq -r '.[] | [.type, .url] | @tsv' "$tools")
  done
fi

( cd "$DEST" && find svn -type f -size +0c -exec sha256sum {} + > SHA256SUMS )

log "Backup finished: $DEST"
