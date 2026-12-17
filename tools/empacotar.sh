#!/usr/bin/env bash
# Gera o pacote do widget para a KDE Store: dist/<id>-<versão>.plasmoid (zip da pasta plasmoid/).
# Só o widget: o daemon e a regra udev continuam vindo do install.sh. O logo local (logos/) não entra.
set -euo pipefail
cd "$(dirname "$0")/.."
tools/traducoes.sh >/dev/null
read -r ID VER < <(python3 -c 'import json; k = json.load(open("plasmoid/metadata.json"))["KPlugin"]; print(k["Id"], k["Version"])')
mkdir -p dist
out=dist/$ID-$VER.plasmoid
rm -f "$out"
(cd plasmoid && zip -qr "../$out" . -x '*.qmlc' -x '*/.*')
echo "$out"
unzip -l "$out" | tail -n +4 | head -n -2 | awk '{print "  " $4}'
