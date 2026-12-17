#!/usr/bin/env bash
# Instala (ou atualiza) o suporte ao JBL Quantum 650 no KDE Plasma 6:
#   regra udev (precisa de sudo, só quando falta ou mudou), daemon + serviço de usuário,
#   plasmoid e, opcionalmente, o widget nos painéis.
# Uso: ./install.sh [--painel | --sem-painel]
#   --painel      adiciona o widget aos painéis que têm bandeja, sem perguntar
#   --sem-painel  não mexe nos painéis
set -euo pipefail
cd "$(dirname "$0")"

PLUGIN=io.github.mniceas.jblquantum650
OLD_PLUGIN=local.jblquantum650   # id do widget até a versão 0.1
RULE=70-jbl-quantum650.rules
LIBDIR=~/.local/lib/jbl-quantum650
PLASMOID_DIR=~/.local/share/plasma/plasmoids/$PLUGIN
POSFILE=${XDG_STATE_HOME:-$HOME/.local/state}/jbl-quantum650/painel.txt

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
Q=$(qdbus_cmd || true)
plasma() { $Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$1" 2>/dev/null; }
plasma_ok() { [ -n "$Q" ] && pgrep -x plasmashell >/dev/null; }
# Grava a ordem dos widgets de cada painel com @ no lugar do widget $1 (mesmo formato do uninstall.sh).
salvar_posicao() {
  local pos
  pos=$(plasma "
    panels().forEach(function (p) {
      var tipo = {}; p.widgets().forEach(function (w) { tipo[w.id] = w.type; });
      p.currentConfigGroup = ['General'];
      var ordem = String(p.readConfig('AppletOrder') || '').split(';')
        .map(function (id) { return tipo[id] === '$1' ? '@' : tipo[id]; })
        .filter(function (t) { return t; });
      if (ordem.indexOf('@') >= 0) print(p.id + ' ' + ordem.join(',') + '\\n');
    });" || true)
  [ -n "$pos" ] || return 0
  mkdir -p "$(dirname "$POSFILE")"
  printf '%s\n' "$pos" | grep '@' > "$POSFILE" || true
}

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
# Até a 0.1 o id era $OLD_PLUGIN: troca pelo novo, guardando o lugar nos painéis.
if kpackagetool6 -t Plasma/Applet -l 2>/dev/null | grep -qx "$OLD_PLUGIN"; then
  if plasma_ok; then
    salvar_posicao "$OLD_PLUGIN"
    n=$(plasma "var n = 0; panels().forEach(function (p) {
      p.widgets('$OLD_PLUGIN').forEach(function (w) { w.remove(); n++; }); }); print(n);" || echo 0)
    [ "${n:-0}" -gt 0 ] && painel=sim   # o widget estava no painel: o novo entra no mesmo lugar
  fi
  kpackagetool6 -t Plasma/Applet -r "$OLD_PLUGIN" >/dev/null 2>&1 || true
  ok "versão antiga ($OLD_PLUGIN) removida"
fi
if [ -d "$PLASMOID_DIR" ]; then
  # `kpackagetool6 -u` remove e reinstala: a bandeja/o painel em execução pode "esquecer" o widget.
  # Por isso a atualização troca só os arquivos; vale depois de recarregar o Plasma.
  rm -rf "$PLASMOID_DIR/contents"
  cp -r plasmoid/. "$PLASMOID_DIR/"
  ok "atualizado"
  recarregar=sim
else
  kpackagetool6 -t Plasma/Applet -i plasmoid >/dev/null
  ok "instalado ($PLUGIN)"
fi
# Logo local (fora do git e da KDE Store, ex.: o do JBL Quantum): aparece no cabeçalho do popup.
if [ -f logos/logo.svg ]; then
  mkdir -p "$PLASMOID_DIR/contents/images"
  cp logos/logo.svg "$PLASMOID_DIR/contents/images/logo.svg"
  ok "logo local: logos/logo.svg"
fi

echo "Painel"
if [ "$painel" = nao ]; then
  ok "não alterado (--sem-painel)"
elif ! plasma_ok; then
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
      # Posição salva pelo uninstall.sh ("id plugin,plugin,@,…" por painel) vira {id: [plugins]}.
      salvo=$(awk 'NF == 2 { gsub(/,/, "\",\"", $2); printf "%s\"%s\":[\"%s\"]", (n++ ? "," : ""), $1, $2 }' \
              "$POSFILE" 2>/dev/null || true)
      # O painel insere o widget no lugar do ponto dado: na metade direita de um widget, logo depois
      # dele; na metade esquerda, logo antes. Widgets escondidos (largura 0) não servem de referência.
      onde=$($Q org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
        var salvo = {$salvo}, temSalvo = Object.keys(salvo).length > 0, usados = 0, total = 0;
        panels().forEach(function (p) {
          var lista = salvo[p.id], bandeja = p.widgets('org.kde.plasma.systemtray')[0];
          // Com posição salva, só os painéis onde o widget estava; sem, os que têm bandeja.
          if (temSalvo ? !lista : !bandeja) return;
          var vert = p.formFactor === 'vertical';
          function visivel(w) { var g = w.geometry; return (vert ? g.height : g.width) > 0; }
          function ponto(w, f) {
            var g = w.geometry;
            return vert ? [g.x + 1, g.y + g.height * f] : [g.x + g.width * f, g.y + 1];
          }
          function achar(tipo) { return p.widgets(tipo).filter(visivel)[0]; }
          var at = null, k = lista ? lista.indexOf('@') : -1, i, w;
          for (i = k - 1; k >= 0 && i >= 0 && !at; i--) if ((w = achar(lista[i]))) at = ponto(w, 0.75);
          for (i = k + 1; k >= 0 && i < lista.length && !at; i++) if ((w = achar(lista[i]))) at = ponto(w, 0.25);
          if (at) usados++;
          else if (bandeja && visivel(bandeja)) at = ponto(bandeja, 0.25);
          if (at) p.addWidget('$PLUGIN', at[0], at[1], 30, 30); else p.addWidget('$PLUGIN');
          total++;
        });
        print(usados + ' ' + total);" 2>/dev/null || echo "0 0")
      rm -f "$POSFILE"
      read -r usados total <<<"$onde"
      if [ "${usados:-0}" -gt 0 ]; then
        ok "adicionado a ${total:-0} painel(is), na posição de antes da desinstalação"
      else
        ok "adicionado a ${total:-0} painel(is), antes da bandeja (para mover: botão direito no painel > Entrar no modo de edição)"
      fi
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
