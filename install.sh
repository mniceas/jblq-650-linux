#!/usr/bin/env bash
# Instala (ou atualiza) o suporte ao JBL Quantum 650 no KDE Plasma 6:
#   regra udev (precisa de sudo, só quando falta ou mudou), daemon + serviço de usuário,
#   plasmoid e, opcionalmente, o widget nos painéis.
# Uso: ./install.sh [--painel | --sem-painel]
#   --painel      adiciona o widget aos painéis que têm bandeja, sem perguntar
#   --sem-painel  não mexe nos painéis
set -euo pipefail
cd "$(dirname "$0")"

PLUGIN=local.jblquantum650
RULE=70-jbl-quantum650.rules
LIBDIR=~/.local/lib/jbl-quantum650
PLASMOID_DIR=~/.local/share/plasma/plasmoids/$PLUGIN

painel=perguntar
for a in "$@"; do
  case $a in
    --painel) painel=sim ;;
    --sem-painel) painel=nao ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "opção desconhecida: $a" >&2; exit 2 ;;
  esac
done

ok()    { printf '  \e[32m✓\e[0m %s\n' "$*"; }
aviso() { printf '  \e[33m!\e[0m %s\n' "$*"; }
erro()  { printf '  \e[31m✗\e[0m %s\n' "$*" >&2; exit 1; }
tem()   { command -v "$1" >/dev/null 2>&1; }
qdbus_cmd() { for q in qdbus6 qdbus-qt6 qdbus; do tem $q && { echo $q; return; }; done; }

[ "$(id -u)" -ne 0 ] || erro "rode como seu usuário, não como root (o sudo é pedido só para a regra udev)"

echo "Verificando o sistema"
tem python3 || erro "python3 não encontrado"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' || erro "precisa de Python 3.8 ou mais novo"
ok "$(python3 --version)"
tem systemctl && systemctl --user show-environment >/dev/null 2>&1 \
  || erro "precisa de systemd com sessão de usuário (systemctl --user)"
ok "systemd (sessão de usuário)"
tem kpackagetool6 || erro "kpackagetool6 não encontrado: este plasmoid é para o KDE Plasma 6"
if tem plasmashell; then
  v=$(plasmashell --version 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)
  [ "${v:-0}" -ge 6 ] || erro "KDE Plasma 6 necessário (encontrado: $(plasmashell --version 2>/dev/null))"
  ok "$(plasmashell --version 2>/dev/null)"
fi
tem pactl       && ok "pactl (mute do fone → PipeWire)" || aviso "pactl ausente: o mute do fone não será refletido no sistema"
tem notify-send && ok "notify-send (avisos de bateria)" || aviso "notify-send ausente (pacote libnotify): sem avisos de bateria"

echo "Regra udev (acesso ao fone sem root)"
if cmp -s "udev/$RULE" "/etc/udev/rules.d/$RULE"; then
  ok "já instalada"
else
  echo "  instalando /etc/udev/rules.d/$RULE (pede a senha do sudo)"
  if sudo install -m644 "udev/$RULE" /etc/udev/rules.d/ \
     && sudo udevadm control --reload-rules \
     && sudo udevadm trigger --subsystem-match=hidraw; then
    ok "instalada (se o fone já estava conectado, pode levar alguns segundos)"
  else
    aviso "não deu para instalar a regra. Rode depois:"
    aviso "  sudo install -m644 $PWD/udev/$RULE /etc/udev/rules.d/ && sudo udevadm control --reload-rules && sudo udevadm trigger --subsystem-match=hidraw"
  fi
fi

echo "Daemon"
mkdir -p "$LIBDIR" ~/.config/systemd/user
install -m755 daemon/jblq650d.py "$LIBDIR/"
install -m644 systemd/jbl-quantum650d.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable jbl-quantum650d.service >/dev/null 2>&1
systemctl --user restart jbl-quantum650d.service
ok "serviço jbl-quantum650d ativo e habilitado"

echo "Plasmoid"
recarregar=nao
if [ -d "$PLASMOID_DIR" ]; then
  # `kpackagetool6 -u` remove e reinstala: a bandeja/o painel em execução pode "esquecer" o widget.
  # Por isso a atualização só copia os arquivos por cima; vale depois de recarregar o Plasma.
  cp -r plasmoid/. "$PLASMOID_DIR/"
  ok "atualizado"
  recarregar=sim
else
  kpackagetool6 -t Plasma/Applet -i plasmoid >/dev/null
  ok "instalado ($PLUGIN)"
fi
# Logo local (fora do git, ex.: o do JBL Quantum, sem licença livre): substitui o da JBL no popup.
if [ -f logos/logo.svg ]; then
  cp logos/logo.svg "$PLASMOID_DIR/contents/images/logo.svg"
  ok "logo local: logos/logo.svg"
fi

echo "Painel"
Q=$(qdbus_cmd || true)
if [ "$painel" = nao ]; then
  ok "não alterado (--sem-painel)"
elif [ -z "$Q" ] || ! pgrep -x plasmashell >/dev/null; then
  aviso "Plasma não está rodando (ou falta o qdbus): adicione o widget pelo menu 'Adicionar widgets'"
else
  ja=$($Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
    var n = 0; panels().forEach(function (p) { n += p.widgets('$PLUGIN').length; }); print(n);" 2>/dev/null || echo 0)
  if [ "${ja:-0}" -gt 0 ]; then
    ok "o widget já está em $ja painel(is)"
  else
    if [ "$painel" = perguntar ]; then
      read -r -p "  Adicionar o widget aos painéis que têm bandeja? [S/n] " r </dev/tty || r=n
      case ${r:-s} in [sS]*) painel=sim ;; *) painel=nao ;; esac
    fi
    if [ "$painel" = sim ]; then
      $Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
        panels().forEach(function (p) {
          if (p.widgets('org.kde.plasma.systemtray').length > 0) p.addWidget('$PLUGIN');
        });" >/dev/null
      ok "adicionado (fica no fim do painel; para mover: botão direito no painel > Mostrar alternativas/Editar)"
    else
      ok "não adicionado: use 'Adicionar widgets' e procure por JBL Quantum 650"
    fi
  fi
fi

echo
if [ "$recarregar" = sim ]; then
  echo "Pronto. Para o Plasma carregar a versão nova do widget:"
  echo "  systemctl --user restart plasma-plasmashell"
else
  echo "Pronto."
fi
echo "Estado atual: $(cat "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/jbl-quantum650/state.json" 2>/dev/null || echo 'daemon ainda iniciando')"
