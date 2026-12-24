#!/bin/bash
# The library of "half-a-million", and a small Terminal window beside the app that counts its row views (row-views.py).
# The window has its own look: large letters, and a title without a user, a folder or a command.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); music=$1
"$here/half-a-million.sh" "$music"
rm -rf "$music-rows"; mkdir -p "$music-rows"
sudo=""; if [ -n "${CI:-}" ] && sudo -n true 2>/dev/null; then sudo=sudo; else DevToolsSecurity -status || true; fi   # heap must be allowed to look into the app
printf '#!/bin/bash\nclear\nexec %q %q %q %q %s\n' "$(command -v python3)" "$here/row-views.py" "$music-library/library.sqlite" "$music-rows/log.txt" "$sudo" > "$music-rows/count.command"
chmod +x "$music-rows/count.command"
python3 - "$music-rows/rows.terminal" "$music-rows/count.command" <<'P'
import plistlib, shlex, sys
U = plistlib.UID
font = {"$version": 100000, "$archiver": "NSKeyedArchiver", "$top": {"root": U(1)}, "$objects": ["$null",
        {"NSSize": 22.0, "NSfFlags": 16, "NSName": U(2), "$class": U(3)}, "Menlo-Regular", {"$classname": "NSFont", "$classes": ["NSFont", "NSObject"]}]}
look = {"name": "rows", "type": "Window Settings", "ProfileCurrentVersion": 2.07, "Font": plistlib.dumps(font, fmt=plistlib.FMT_BINARY), "FontAntialias": True,
        "columnCount": 24, "rowCount": 24, "CommandString": shlex.quote(sys.argv[2]), "RunCommandAsShell": False, "shellExitAction": 0, "warnOnShellCloseAction": 0, "WindowTitle": "row views"}
for off in ("ActiveProcessInTitle", "ActiveProcessArgumentsInTitle", "DimensionsInTitle", "RepresentedURLInTitle", "RepresentedURLPathInTitle", "ShellCommandInTitle", "TTYNameInTitle",
            "WindowSettingsNameInTitle", "CommandKeyInTitle", "ActiveProcessInTabTitle", "RepresentedURLInTabTitle", "RepresentedURLPathInTabTitle", "ComponentsWhenTabHasCustomTitle"):
    look["Show" + off] = False
plistlib.dump(look, open(sys.argv[1], "wb"))
P
if [ -z "${CI:-}" ]; then printf '\033[2t' 2>/dev/null > /dev/tty || true; fi    # the window this runs in goes to the Dock, its title names the user
open "$music-rows/rows.terminal"
