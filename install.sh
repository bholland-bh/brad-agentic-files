#!/usr/bin/env bash
# Copy steering/*.md, agents/*.json, agents/prompts/*.md, and crons/*.py into the Kiro global directories.
#
# These are copies, not symlinks. KiroCrew refuses a symlinked agent spec ("a link stands at the
# spec's name"), so `kirocrew doctor` reports the default agent as having no installed spec, and
# `kiro-cli chat --v3` skips symlinked steering files (kirodotdev/Kiro#9787). Because the targets
# are copies, re-run this script after every change in this repo.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MANIFEST_NAME=".brad-agentic-files.manifest"

shopt -s nullglob

# backup_path <path>: print a backup path that does not exist yet.
backup_path() {
  local backup="$1.bak"
  # Never overwrite an existing backup.
  if [ -e "$backup" ] || [ -L "$backup" ]; then
    backup="$1.bak.$(date +%Y%m%d%H%M%S)"
  fi
  echo "$backup"
}

# install_dir <source dir> <glob suffix> <target dir> <label>
install_dir() {
  local source_dir="$1" suffix="$2" target_dir="$3" label="$4"
  local files src name dest backup link target manifest old_name
  local -a names=()

  mkdir -p "$target_dir"
  manifest="$target_dir/$MANIFEST_NAME"

  files=("$source_dir"/*"$suffix")
  if [ "${#files[@]}" -eq 0 ]; then
    echo "error: no $label files found in $source_dir" >&2
    exit 1
  fi

  for src in "${files[@]}"; do
    name="$(basename "$src")"
    dest="$target_dir/$name"
    names+=("$name")

    if [ -L "$dest" ]; then
      # A link from an earlier version of this script, or from something else. Replace it with a copy.
      rm "$dest"
      cp "$src" "$dest"
      echo "copied: $name (replaced link)"
    elif [ -e "$dest" ]; then
      if cmp -s "$src" "$dest"; then
        echo "ok: $name"
      else
        backup="$(backup_path "$dest")"
        mv "$dest" "$backup"
        cp "$src" "$dest"
        echo "copied: $name (backed up to $backup)"
      fi
    else
      cp "$src" "$dest"
      echo "copied: $name"
    fi
  done

  # Remove copies this script installed earlier whose source file was deleted or renamed.
  if [ -f "$manifest" ]; then
    while IFS= read -r old_name; do
      [ -n "$old_name" ] || continue
      case " ${names[*]} " in
        *" $old_name "*) continue ;;
      esac
      if [ -f "$target_dir/$old_name" ] && [ ! -L "$target_dir/$old_name" ]; then
        rm "$target_dir/$old_name"
        echo "removed stale copy: $old_name"
      fi
    done <"$manifest"
  fi

  # Remove links from earlier versions of this script whose source file was deleted or renamed.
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

  printf '%s\n' "${names[@]}" >"$manifest"
}

install_dir "$SCRIPT_DIR/steering" .md "${KIRO_STEERING_DIR:-$HOME/.kiro/steering}" steering
install_dir "$SCRIPT_DIR/agents" .json "${KIRO_AGENTS_DIR:-$HOME/.kiro/agents}" agent
install_dir "$SCRIPT_DIR/agents/prompts" .md "${KIRO_PROMPTS_DIR:-$HOME/.kiro/prompts}" prompt
install_dir "$SCRIPT_DIR/crons" .py "${KIROCREW_CRONS_DIR:-$HOME/.kiro/crew/crons}" cron

echo
echo "note: these are copies. Re-run ./install.sh after changing files in this repo."
