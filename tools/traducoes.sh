#!/usr/bin/env bash
# Atualiza as traduções do widget: extrai os textos do QML (po/template.pot), mescla em cada
# po/<língua>.po e compila para plasmoid/contents/locale/, que vai junto no pacote.
# Uso: tools/traducoes.sh   (precisa do gettext: xgettext, msgmerge, msgfmt)
set -euo pipefail
cd "$(dirname "$0")/.."
ID=$(python3 -c 'import json; print(json.load(open("plasmoid/metadata.json"))["KPlugin"]["Id"])')
DOMAIN=plasma_applet_$ID

GIT_DIR=/dev/null xgettext --from-code=UTF-8 -L JavaScript -C --no-location --package-name="$ID" \
  -ki18n:1 -ki18nc:1c,2 -ki18np:1,2 -ki18ncp:1c,2,3 \
  -o po/template.pot plasmoid/contents/ui/*.qml

rm -rf plasmoid/contents/locale
for po in po/*.po; do
  [ -e "$po" ] || continue
  lang=$(basename "$po" .po)
  msgmerge -q --update --backup=none --no-location "$po" po/template.pot
  mkdir -p "plasmoid/contents/locale/$lang/LC_MESSAGES"
  msgfmt --check -o "plasmoid/contents/locale/$lang/LC_MESSAGES/$DOMAIN.mo" "$po"
  echo "$lang: $(msgfmt --statistics -o /dev/null "$po" 2>&1)"
done
