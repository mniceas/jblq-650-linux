#!/usr/bin/env bash
# Remove tudo o que o install.sh instalou.
# Uso: ./uninstall.sh [--apagar-dados]
#   --apagar-dados  também apaga o histórico da bateria (~/.local/state/jbl-quantum650)
set -euo pipefail

PLUGIN=local.jblquantum650
RULE=70-jbl-quantum650.rules
apagar=nao
for a in "$@"; do
  case $a in
    --apagar-dados) apagar=sim ;;
    -h|--help) sed -n '2,4p' "$0"; exit 0 ;;
    *) echo "opção desconhecida: $a" >&2; exit 2 ;;
  esac
done

ok()    { printf '  \e[32m✓\e[0m %s\n' "$*"; }
aviso() { printf '  \e[33m!\e[0m %s\n' "$*"; }
tem()   { command -v "$1" >/dev/null 2>&1; }

[ "$(id -u)" -ne 0 ] || { echo "rode como seu usuário, não como root" >&2; exit 1; }

STATE=${XDG_STATE_HOME:-$HOME/.local/state}/jbl-quantum650

echo "Painel"
Q=""; for q in qdbus6 qdbus-qt6 qdbus; do tem $q && { Q=$q; break; }; done
if [ -n "$Q" ] && pgrep -x plasmashell >/dev/null; then
  # Guarda a ordem dos widgets de cada painel, com @ no lugar do nosso, para o install.sh devolver
  # o widget ao mesmo lugar (uma linha por painel: "id plugin,plugin,@,plugin…").
  pos=$($Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
    panels().forEach(function (p) {
      var tipo = {}; p.widgets().forEach(function (w) { tipo[w.id] = w.type; });
      p.currentConfigGroup = ['General'];
      var ordem = String(p.readConfig('AppletOrder') || '').split(';')
        .map(function (id) { return tipo[id] === '$PLUGIN' ? '@' : tipo[id]; })
        .filter(function (t) { return t; });
      if (ordem.indexOf('@') >= 0) print(p.id + ' ' + ordem.join(',') + '\n');
    });" 2>/dev/null || true)
  if [ "$apagar" = nao ] && [ -n "$pos" ]; then
    mkdir -p "$STATE"
    printf '%s\n' "$pos" | grep '@' > "$STATE/painel.txt" || true
  fi
  n=$($Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
    var n = 0;
    panels().forEach(function (p) {
      p.widgets('$PLUGIN').forEach(function (w) { w.remove(); n++; });
    });
    print(n);" 2>/dev/null || echo 0)
  ok "widget removido de ${n:-0} painel(is)"
else
  aviso "Plasma não está rodando: remova o widget do painel manualmente, se estiver lá"
fi

echo "Plasmoid"
if kpackagetool6 -t Plasma/Applet -l 2>/dev/null | grep -qx "$PLUGIN"; then
  kpackagetool6 -t Plasma/Applet -r "$PLUGIN" >/dev/null && ok "removido"
else
  ok "não estava instalado"
fi

echo "Daemon"
systemctl --user disable --now jbl-quantum650d.service >/dev/null 2>&1 || true
rm -f ~/.config/systemd/user/jbl-quantum650d.service
rm -rf ~/.local/lib/jbl-quantum650 "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/jbl-quantum650"
systemctl --user daemon-reload
ok "serviço parado e removido"

if [ "$apagar" = sim ]; then
  rm -rf "$STATE"
  ok "histórico da bateria apagado"
else
  ok "histórico da bateria e posição no painel mantidos em $STATE (--apagar-dados para apagar)"
fi

echo "Regra udev"
if [ -e "/etc/udev/rules.d/$RULE" ]; then
  echo "  removendo /etc/udev/rules.d/$RULE (pede a senha do sudo)"
  if sudo rm -f "/etc/udev/rules.d/$RULE" && sudo udevadm control --reload-rules; then
    ok "removida"
  else
    aviso "não deu para remover. Rode depois: sudo rm /etc/udev/rules.d/$RULE"
  fi
else
  ok "não estava instalada"
fi
echo
echo "Pronto."
