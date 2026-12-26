#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
sourceApp="../../../.build/AEGIS Voice.app"
if [[ ! -x "$sourceApp/Contents/MacOS/Voice" ]]; then
    bash build.sh
fi
dest="$HOME/Applications/AEGIS Voice.app"
mkdir -p "$HOME/Applications"
stage=$(mktemp -d "$HOME/Applications/.voice.XXXXXXXX")
next="$stage/AEGIS Voice.app"
mkdir "$next"
ditto --noextattr "$sourceApp/Contents" "$next/Contents"
codesign --verify --strict "$next"
if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -L "$dest" || ! -f "$dest/Contents/MacOS/Voice" ]]; then
        echo "Unexpected destination. Existing app left untouched."
        exit 1
    fi
    if cmp -s "$next/Contents/MacOS/Voice" "$dest/Contents/MacOS/Voice"; then
        codesign --verify --strict "$dest"
        rm -r "$next"
        rmdir "$stage"
        open "$dest"
        exit
    fi
    previous=$(shasum -a 256 "$dest/Contents/MacOS/Voice" | cut -d ' ' -f 1)
    if [[ "$previous" != 2b63007fe0bc27fe6ded2fc602f4c293595001da1fb988b4c5efeec8abc35ae9 ]]; then
        echo "Different build found. Move it aside before installing this version."
        exit 1
    fi
    if pgrep -f "^$dest/Contents/MacOS/Voice" >/dev/null; then
        echo "Quit AEGIS Voice and run this command again."
        exit 1
    fi
    backup="$stage/Previous.app"
    mv "$dest" "$backup"
    echo "Saved previous version in $backup"
fi
if ! mv "$next" "$dest"; then
    if [[ -n "${backup:-}" ]]; then mv "$backup" "$dest"; fi
    exit 1
fi
if [[ -z "${backup:-}" ]]; then rmdir "$stage"; fi
open "$dest"
