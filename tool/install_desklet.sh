#!/usr/bin/env bash
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
target="$data/cinnamon/desklets/today@todoapp"
shopt -s nullglob
bundles=("$root"/build/linux/*/release/bundle)
if [[ ${#bundles[@]} != 1 || ! -x "${bundles[0]}/todo_app" ]]; then
  echo "Build one Linux release bundle for this machine before installing the desklet." >&2
  exit 1
fi
mkdir -p "$target" "$data/todo_app/bundle"
cp -a --remove-destination "${bundles[0]}/." "$data/todo_app/bundle/"
cp "$root/cinnamon/today@todoapp/"{metadata.json,settings-schema.json,desklet.js,store.py} "$target/"
install -Dm644 "$root/assets/today.png" "$data/icons/hicolor/512x512/apps/dev.aditya.todo_app.png"
cp "$root/assets/today.png" "$target/icon.png"
mkdir -p "$data/applications"
cat > "$data/applications/dev.aditya.todo_app.desktop" <<ENTRY
[Desktop Entry]
Type=Application
Name=Today
Exec="$data/todo_app/bundle/todo_app" %u
MimeType=x-scheme-handler/dev.aditya.today;
Icon=dev.aditya.todo_app
Categories=Utility;
Terminal=false
ENTRY
xdg-mime default dev.aditya.todo_app.desktop x-scheme-handler/dev.aditya.today
echo "In Cinnamon, open System Settings → Desklets, add Today, then click Open task list."
