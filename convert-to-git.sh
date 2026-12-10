#!/usr/bin/env bash
# Convert the SVN dumps produced by backup-assembla.sh into Git repositories.
#
# For every backups/assembla/svn/<name>.dump:
#   1. Load the dump into a temporary local SVN repository.
#   2. Detect the layout (trunk/branches/tags or flat).
#   3. `git svn clone` it into backups/assembla/git/<name> (full history).
#   4. Turn SVN tag branches into real Git tags.
#
# The original SVN dumps are kept untouched.
#
# Usage: ./convert-to-git.sh [name ...]   (no names = every dump)

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DUMPS=$ROOT/backups/assembla/svn
GITDIR=$ROOT/backups/assembla/git
TMPROOT=${TMPROOT:-/var/tmp/assembla-git/svn}
BUILDROOT=${BUILDROOT:-/var/tmp/assembla-git/git}

export PATH="/home/linuxbrew/.linuxbrew/bin:$PATH"
SVN_PERL=$(dirname "$(dirname "$(find /home/linuxbrew/.linuxbrew -name 'Core.pm' -path '*SVN*' | head -1)")")
export PERL5LIB="${SVN_PERL}:${PERL5LIB:-}"

command -v svnadmin >/dev/null || { echo "svnadmin is required (brew install subversion)" >&2; exit 1; }
command -v git >/dev/null || { echo "git is required" >&2; exit 1; }
git svn --version >/dev/null || { echo "git svn is required" >&2; exit 1; }

mkdir -p "$GITDIR" "$TMPROOT" "$BUILDROOT"

names=("$@")
if (( ${#names[@]} == 0 )); then
  mapfile -t names < <(find "$DUMPS" -maxdepth 1 -name '*.dump' -printf '%f\n' | sed 's/\.dump$//' | sort)
fi

for name in "${names[@]}"; do
  dump="$DUMPS/$name.dump"
  target="$BUILDROOT/$name"
  [[ -s "$dump" ]] || { echo "skip $name (no dump)"; continue; }
  if [[ -d "$GITDIR/$name/.git" ]]; then
    echo "skip $name (already converted)"
    continue
  fi

  echo "== $name"
  work="$TMPROOT/$name"
  rm -rf "$work"
  mkdir -p "$work"
  svnadmin create "$work/repo"
  svnadmin load -q "$work/repo" < "$dump"

  layout=(-T /)
  if svn ls "file://$work/repo/trunk" >/dev/null 2>&1; then
    layout=(-T trunk)
    svn ls "file://$work/repo/branches" >/dev/null 2>&1 && layout+=(-b branches)
    svn ls "file://$work/repo/tags" >/dev/null 2>&1 && layout+=(-t tags)
  fi

  git svn clone "file://$work/repo" "$target" "${layout[@]}" --no-metadata

  # SVN tags arrive as branches named tags/<tag>@<rev>; turn them into real tags.
  while IFS= read -r ref; do
    tag=${ref#refs/remotes/origin/tags/}
    tag=${tag%@*}
    if ! git -C "$target" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
      git -C "$target" tag "$tag" "$ref"
    fi
    git -C "$target" update-ref -d "$ref"
  done < <(git -C "$target" for-each-ref --format='%(refname)' refs/remotes/origin/tags/ 2>/dev/null || true)

  rm -rf "$work"
  echo "   copying to $GITDIR/$name"
  cp -r "$target" "$GITDIR/$name"
  rm -rf "$target"
done
