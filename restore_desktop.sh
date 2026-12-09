#!/bin/bash
# Recreate the Desktop shortcuts after a VM reset.
set -euo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

if [ ! -x "$BASE/Roblox.app/Contents/MacOS/RobloxPlayer" ]; then
  echo "ERROR: RobloxPlayer executable not found in $BASE/Roblox.app" >&2
  exit 1
fi

mkdir -p "$HOME/Desktop/RobloxPatched"
link_item() {
  local source="$1" target="$2"
  if [ -e "$target" ] && [ ! -L "$target" ]; then
    echo "ERROR: Refusing to replace existing path: $target" >&2
    exit 1
  fi
  ln -sfn "$source" "$target"
}
link_item "$BASE/Roblox.app" "$HOME/Desktop/RobloxPatched/Roblox.app"
if [ -d "$BASE/data" ]; then
  link_item "$BASE/data" "$HOME/Desktop/RobloxPatched/data"
fi
if [ -f "$BASE/ROBLOX_PATCH.md" ]; then
  cp "$BASE/ROBLOX_PATCH.md" "$HOME/Desktop/RobloxPatched/ROBLOX_PATCH.md"
fi

printf '%s\n' '#!/bin/bash' > "$HOME/Desktop/Launch Patched Roblox.command"
printf 'exec /bin/bash %q "$@"\n' "$BASE/launch_patched.sh" >> "$HOME/Desktop/Launch Patched Roblox.command"
cp "$HOME/Desktop/Launch Patched Roblox.command" "$HOME/Desktop/RobloxPatched/Launch Patched Roblox.command"
chmod +x "$HOME/Desktop/Launch Patched Roblox.command" "$HOME/Desktop/RobloxPatched/Launch Patched Roblox.command"

echo "Desktop shortcuts restored:"
ls -l "$HOME/Desktop/Launch Patched Roblox.command"
ls -la "$HOME/Desktop/RobloxPatched"
