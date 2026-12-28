#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Register the extracted applications for the current desktop user.
set -euo pipefail

cd -P -- "$(dirname -- "$0")"
bindir=$PWD
if [[ -d bin ]]; then bindir+=/bin; fi
if [[ $bindir == *$'\n'* || $bindir == *$'\r'* ]]; then
    echo "The installation path cannot contain line breaks." >&2
    exit 1
fi

data=${XDG_DATA_HOME:-"$HOME/.local/share"}
desktop=$HOME/Desktop
config=${XDG_CONFIG_HOME:-"$HOME/.config"}
if command -v xdg-user-dir >/dev/null; then
    # Some versions of xdg-user-dir split the configuration path at spaces.
    if [[ $config == *' '* && -d $config ]]; then
        desktop=$(cd -- "$config" && XDG_CONFIG_HOME=. xdg-user-dir DESKTOP)
    else
        desktop=$(xdg-user-dir DESKTOP)
    fi
fi

# Exec arguments are quoted twice, first for the command, then for the
# desktop entry. A literal percent must also survive field code expansion.
prefix=$(printf '%s' "$bindir" | sed 's/\\/\\\\\\\\/g; s/["$`]/\\\\&/g; s/%/%%/g')
temp=$(mktemp)
trap 'rm -f "$temp"' EXIT
for entry in share/applications/*.desktop; do
    id=${entry##*/}
    id=${id%.desktop}
    icon=icons/hicolor/256x256/apps/$id.png
    launcher=$data/applications/$id.desktop
    if [[ -f share/$icon ]]; then
        install -Dm644 "share/$icon" "$data/$icon"
        touch "$data/icons/hicolor"
    fi
    while IFS= read -r line; do
        case $line in
            Exec=\"*)
                command="$prefix/${line#Exec=\"}"
                # GLib checks the first word for existence before expanding %%.
                if [[ $command == *%%* ]]; then
                    printf 'Exec=/usr/bin/env -- "%s\n' "$command"
                else
                    printf 'Exec="%s\n' "$command"
                fi
                ;;
            *) printf '%s\n' "$line" ;;
        esac
    done < "$entry" > "$temp"
    install -Dm644 "$temp" "$launcher"
    if [[ -d $desktop && $desktop != "$HOME" ]] && ! grep -qx 'NoDisplay=true' "$entry"; then
        install -m755 "$launcher" "$desktop/$id.desktop"
    fi
    printf 'Registered %s\n' "$launcher"
done

if command -v update-desktop-database >/dev/null; then
    update-desktop-database "$data/applications"
fi
