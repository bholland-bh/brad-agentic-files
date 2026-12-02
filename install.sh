#!/usr/bin/env bash
# Symlink steering/*.md, agents/*.json, and agents/prompts/*.md into the Kiro global directories.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

shopt -s nullglob

# link_dir <source dir> <glob suffix> <target dir> <label>
link_dir() {
  local source_dir="$1" suffix="$2" target_dir="$3" label="$4"
  local files src name dest old backup link target

  mkdir -p "$target_dir"

  files=("$source_dir"/*"$suffix")
  if [ "${#files[@]}" -eq 0 ]; then
    echo "error: no $label files found in $source_dir" >&2
    exit 1
  fi

  for src in "${files[@]}"; do
    name="$(basename "$src")"
    dest="$target_dir/$name"

    if [ -L "$dest" ]; then
      old="$(readlink "$dest")"
      if [ "$old" = "$src" ]; then
        echo "ok: $name"
      else
        ln -sfn "$src" "$dest"
        echo "relinked: $name (was $old)"
      fi
    elif [ -e "$dest" ]; then
      if cmp -s "$src" "$dest"; then
        rm "$dest"
        ln -s "$src" "$dest"
        echo "linked: $name (replaced identical copy)"
      else
        backup="$dest.bak"
        # Never overwrite an existing backup.
        if [ -e "$backup" ] || [ -L "$backup" ]; then
          backup="$dest.bak.$(date +%Y%m%d%H%M%S)"
        fi
        mv "$dest" "$backup"
        ln -s "$src" "$dest"
        echo "linked: $name (backed up to $backup)"
      fi
    else
      ln -s "$src" "$dest"
      echo "linked: $name"
    fi
  done

  # Remove links this script created whose source file was deleted or renamed.
  for link in "$target_dir"/*; do
    [ -L "$link" ] || continue
    target="$(readlink "$link")"
    case "$target" in
      "$source_dir"/*)
        if [ ! -e "$link" ]; then
          rm "$link"
          echo "removed stale link: $(basename "$link")"
        fi
        ;;
    esac
  done
}

link_dir "$SCRIPT_DIR/steering" .md "${KIRO_STEERING_DIR:-$HOME/.kiro/steering}" steering
link_dir "$SCRIPT_DIR/agents" .json "${KIRO_AGENTS_DIR:-$HOME/.kiro/agents}" agent
link_dir "$SCRIPT_DIR/agents/prompts" .md "${KIRO_PROMPTS_DIR:-$HOME/.kiro/prompts}" prompt

echo
echo "note: 'kiro-cli chat --v3' skips symlinked steering files" \
  "(https://github.com/kirodotdev/Kiro/issues/9787); the default v2 engine loads them."
