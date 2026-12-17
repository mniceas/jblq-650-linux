#!/usr/bin/env python3
"""Daemon do JBL Quantum 650 (dongle 0ecb:2125 ou fone no cabo USB-C, 0ecb:2126).

Lê o hidraw do dongle (ou do fone, quando está no cabo), decodifica os reports 0x86 e grava o estado em
$XDG_RUNTIME_DIR/jbl-quantum650/state.json (lido pelo plasmoid).
Reports desconhecidos vão para ~/.local/state/jbl-quantum650/unknown.log.

Formato 0x86: `86 00 dd TT 00 01 00 LL 00 00 00 KK KK NN NN <valor>`, TT=03 evento espontâneo,
TT=01 resposta a uma consulta; chave KK KK, tamanho NN NN (little-endian).
Consulta (a mesma do QuantumENGINE, capturada numa VM): SET_REPORT feature 0x88
`88 00 dd 01 00 01 00 02 00 KK KK`. Chaves usadas:
  35 00  fone ligado: ff / desligado: 7f   (consultado a cada POLL_STATUS s)
  0d 00  bateria: & 0x7F = %, bit 7 = carregando (consultado a cada POLL_BATTERY s)
  03 0c  mic: ff mutado / 7f ativo (escrita: 80 muta, 00 desmuta; o fone toca o aviso e manda o
         evento, como no botão físico, então os dois ficam sempre em sincronia)
  23 00  sidetone (retorno da voz): bit 7 = ligado, bits 0-6 = nível 1..3 (o nível fica guardado
         quando desliga: 01/02/03 = desligado, 81/82/83 = ligado)
Escrita (igual ao QuantumENGINE): `88 00 dd 02 00 01 00 LL 00 KK KK NN NN <valor>`, LL = 4 + NN; o fone
confirma com um evento 0x86 da mesma chave.
O último valor da bateria fica em battery.json (lido ao iniciar) e cada leitura vai para battery.log.

Mute → PipeWire: quando o mic do fone muda (botão), aplica o mesmo mute na fonte de captura do
fone no PipeWire (pactl), para o sistema e os programas verem o mute. Só nesse sentido: mutar pelo
sistema não muta o fone. Desligar com JBL_SYNC_PIPEWIRE=0 no ambiente do serviço.

Ganho do mic: é o controle de hardware do próprio fone (UAC, −74..0 dB), o mesmo volume da fonte no
PipeWire. O daemon põe em 100% (0 dB, o máximo) ao achar o dongle e ao ligar o fone; desligar com
JBL_MIC_MAX=0. O valor atual vai para o state.json (mic_gain).

Redução de ruído (opcional, padrão desligada): o fone não tem (a do QuantumENGINE é processamento no
Windows). Ligada, o daemon roda um `pipewire -c` próprio com o módulo echo-cancel/WebRTC (redução de
ruído + filtro de graves, sem ganho automático) sobre o mic do fone, cria a fonte "JBL Quantum 650
(redução de ruído)" e a põe como microfone padrão; desligada, volta o padrão para o mic do fone. A
escolha fica em ~/.config/jbl-quantum650/settings.json.

Comandos do widget: uma linha por comando no FIFO $XDG_RUNTIME_DIR/jbl-quantum650/ctl:
  sidetone off|on     desliga ou liga o retorno da voz (no último nível usado)
  sidetone 1|2|3      liga o retorno da voz nesse nível
  mic-gain 0..100     ganho do mic em %
  noise on|off        redução de ruído
  mic mute|unmute|toggle  muta o próprio fone (o mesmo estado do botão físico)
"""
import fcntl
import json
import os
import select
import signal
import subprocess
import sys
import time

VID = 0x0ECB
# Ordem = preferência. Com o cabo plugado o dongle re-enumera sem a interface 0x86,
# então na prática só um dos dois tem o 0x86 de cada vez.
LINKS = {0x2126: "cabo", 0x2125: "dongle"}

RUNTIME = os.path.join(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"), "jbl-quantum650")
STATE_FILE = os.path.join(RUNTIME, "state.json")
CTL_FIFO = os.path.join(RUNTIME, "ctl")
CONFIG_DIR = os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")), "jbl-quantum650")
SETTINGS_FILE = os.path.join(CONFIG_DIR, "settings.json")
LOG_DIR = os.path.join(os.environ.get("XDG_STATE_HOME", os.path.expanduser("~/.local/state")), "jbl-quantum650")
UNKNOWN_LOG = os.path.join(LOG_DIR, "unknown.log")
BATTERY_FILE = os.path.join(LOG_DIR, "battery.json")
BATTERY_LOG = os.path.join(LOG_DIR, "battery.log")

HEARTBEAT = 5.0       # s: regrava o state.json para o plasmoid saber que o daemon está vivo
POLL_STATUS = 15.0    # s: consulta se o fone está ligado
POLL_BATTERY = 300.0  # s: consulta a bateria (o fone também avisa sozinho quando o nível muda)

# Avisos de bateria baixa (%, do maior para o menor); o último é crítico. Ex.: JBL_LOW_LEVELS=25,10,5
LOW_LEVELS = sorted((int(x) for x in os.environ.get("JBL_LOW_LEVELS", "20,10").split(",") if x.strip()),
                    reverse=True)
LOW_REARM = 5  # o nível volta a valer ao carregar ou ao subir 5% acima dele (a leitura oscila ±1%)
SYNC_PIPEWIRE = os.environ.get("JBL_SYNC_PIPEWIRE", "1") != "0"
MIC_MAX = os.environ.get("JBL_MIC_MAX", "1") != "0"
SOURCE_MATCH = "JBL_Quantum_650"  # o nome da fonte muda (ex.: …-00.mono-fallback, …-00.2.mono-fallback)


def pipewire_sources():
    """Nomes das fontes de captura (não monitor) do fone no PipeWire."""
    out = subprocess.run(["pactl", "list", "sources", "short"], capture_output=True,
                         text=True, timeout=3, check=True).stdout
    names = [l.split("\t")[1] for l in out.splitlines() if "\t" in l]
    return [n for n in names if n.startswith("alsa_input.") and SOURCE_MATCH in n]


def mic_gain():
    """Volume (%) da fonte de captura do fone no PipeWire, ou None."""
    try:
        sources = pipewire_sources()
        if not sources:
            return None
        out = subprocess.run(["pactl", "get-source-volume", sources[0]], capture_output=True,
                             text=True, timeout=3, check=True).stdout
        pct = [int(w[:-1]) for w in out.split() if w.endswith("%") and w[:-1].isdigit()]
        return pct[0] if pct else None
    except (OSError, subprocess.SubprocessError):
        return None


def set_mic_gain(pct, why):
    pct = max(0, min(100, int(pct)))
    try:
        sources = pipewire_sources()
        for name in sources:
            subprocess.run(["pactl", "set-source-volume", name, f"{pct}%"], timeout=3, check=True)
        if sources:
            print(f"ganho do mic: {pct}% ({why})", flush=True)
    except (OSError, subprocess.SubprocessError) as e:
        print(f"ganho do mic: erro: {e}", flush=True)


def load_settings():
    try:
        with open(SETTINGS_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_settings(settings):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    tmp = SETTINGS_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(settings, f, indent=2)
    os.replace(tmp, SETTINGS_FILE)


def pactl_out(*args):
    try:
        return subprocess.run(["pactl", *args], capture_output=True, text=True, timeout=3).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


class NoiseFilter:
    """Processo `pipewire -c` com o echo-cancel (WebRTC) sobre a fonte do fone."""
    NODE = "jbl_quantum650.noise"
    CONF = os.path.join(RUNTIME, "noise.conf")

    def __init__(self):
        self.proc = None
        self.source = None

    @property
    def active(self):
        return self.proc is not None and self.proc.poll() is None

    def _conf(self, source):
        pt = os.environ.get("LANG", "").startswith("pt")
        desc = "JBL Quantum 650 (redução de ruído)" if pt else "JBL Quantum 650 (noise reduction)"
        return f"""context.properties = {{ log.level = 0 }}
context.spa-libs = {{
    audio.convert.* = audioconvert/libspa-audioconvert
    support.*       = support/libspa-support
}}
context.modules = [
    {{ name = libpipewire-module-rt args = {{ }} flags = [ ifexists nofail ] }}
    {{ name = libpipewire-module-protocol-native }}
    {{ name = libpipewire-module-client-node }}
    {{ name = libpipewire-module-adapter }}
    {{ name = libpipewire-module-echo-cancel
        args = {{
            library.name = aec/libspa-aec-webrtc
            # referência = monitor da saída padrão: não cria um alto-falante virtual a mais
            monitor.mode = true
            audio.rate = 48000
            audio.channels = 1
            audio.position = [ MONO ]
            aec.args = {{
                webrtc.noise_suppression = true
                webrtc.high_pass_filter = true
                webrtc.gain_control = false
            }}
            capture.props = {{
                node.name = "{self.NODE}.capture"
                target.object = "{source}"
                node.passive = true
                node.dont-reconnect = true
            }}
            source.props = {{
                node.name = "{self.NODE}"
                node.description = "{desc}"
            }}
        }}
    }}
]
"""

    def start(self, source):
        if self.active and self.source == source:
            return
        self.stop(restore=False)
        os.makedirs(RUNTIME, exist_ok=True)
        with open(self.CONF, "w") as f:
            f.write(self._conf(source))
        try:
            self.proc = subprocess.Popen(["pipewire", "-c", self.CONF], stdin=subprocess.DEVNULL,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError as e:
            print(f"redução de ruído: não deu para iniciar o pipewire: {e}", flush=True)
            self.proc = None
            return
        self.source = source
        for _ in range(30):  # espera a fonte nova aparecer (~0,5 s)
            if self.NODE in pactl_out("list", "sources", "short"):
                break
            if not self.active:
                print("redução de ruído: o pipewire saiu ao iniciar", flush=True)
                return
            time.sleep(0.1)
        pactl_out("set-default-source", self.NODE)
        print("redução de ruído: ligada (microfone padrão = fonte filtrada)", flush=True)

    def stop(self, restore=True):
        was_default = pactl_out("get-default-source") == self.NODE
        if self.proc is not None:
            if self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(2)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
            self.proc = None
            print("redução de ruído: desligada", flush=True)
        if restore and was_default and self.source:
            pactl_out("set-default-source", self.source)
        self.source = None


def sync_noise(st, noise, settings):
    """Liga/desliga o filtro conforme a configuração e a fonte do fone disponível."""
    want = bool(settings.get("noise_suppression")) and st.dongle
    sources = pipewire_sources() if want else []
    if want and sources:
        noise.start(sources[0])  # não faz nada se já está rodando sobre essa fonte
    elif noise.proc is not None:
        # Desligado pelo usuário: devolve o microfone padrão ao do fone. Se foi o dongle que sumiu,
        # não há para onde devolver (o PipeWire escolhe outro sozinho).
        noise.stop(restore=not settings.get("noise_suppression"))
    st.noise_suppression = bool(settings.get("noise_suppression"))
    st.noise_active = noise.active


def notify(title, body, icon, urgency="normal"):
    """Notificação do desktop (popup + histórico do KDE). Não bloqueia o daemon.
    urgency=critical fica na tela até ser fechada."""
    try:
        subprocess.Popen(["notify-send", "-a", "JBL Quantum 650", "-u", urgency, "-i", icon, title, body],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print(f"notificação: {title}: {body}", flush=True)
    except OSError as e:
        print(f"notificação falhou: {e}", flush=True)


def sync_pipewire_mute(muted):
    if not SYNC_PIPEWIRE:
        return
    try:
        sources = pipewire_sources()
        for name in sources:
            subprocess.run(["pactl", "set-source-mute", name, "1" if muted else "0"],
                           timeout=3, check=True)
        if sources:
            print(f"pipewire: {'mutado' if muted else 'ativo'} ({len(sources)} fonte(s))", flush=True)
        else:
            print("pipewire: fonte do fone não encontrada", flush=True)
    except (OSError, subprocess.SubprocessError) as e:
        print(f"pipewire: erro ao sincronizar o mute: {e}", flush=True)


K_STATUS, K_BATTERY, K_MIC, K_VOLUME = b"\x35\x00", b"\x0d\x00", b"\x03\x0c", b"\x14\x00"
K_SIDETONE = b"\x23\x00"
K_IGNORE = {b"\x3f\x00", b"\x00\x0c"}  # 3f = status do dongle; 00 0c chega ao ligar o fone (significado desconhecido)


def HIDIOCSFEATURE(length):
    return (3 << 30) | (length << 16) | (ord("H") << 8) | 0x06


def send_query(fd, key):
    buf = bytearray(64)
    buf[:9] = bytes.fromhex("88 00 dd 01 00 01 00 02 00")
    buf[9:11] = key
    fcntl.ioctl(fd, HIDIOCSFEATURE(64), buf)


def send_set(fd, key, value):
    body = key + len(value).to_bytes(2, "little") + value
    buf = bytearray(64)
    buf[:7] = bytes.fromhex("88 00 dd 02 00 01 00")
    buf[7:9] = len(body).to_bytes(2, "little")
    buf[9:9 + len(body)] = body
    fcntl.ioctl(fd, HIDIOCSFEATURE(64), buf)


def open_ctl():
    """Cria o FIFO de comandos e o abre para leitura sem bloquear (O_RDWR: nunca dá EOF)."""
    os.makedirs(RUNTIME, exist_ok=True)
    try:
        os.unlink(CTL_FIFO)
    except FileNotFoundError:
        pass
    os.mkfifo(CTL_FIFO, 0o600)
    return os.open(CTL_FIFO, os.O_RDWR | os.O_NONBLOCK)


def read_ctl(ctl):
    """Comandos completos (linhas) que chegaram no FIFO."""
    try:
        data = os.read(ctl, 4096)
    except BlockingIOError:
        return []
    return [l.split() for l in data.decode(errors="replace").splitlines() if l.strip()]


def find_hidraw(pids=tuple(LINKS)):
    """Devolve (/dev/hidrawN, pid) da interface com o report 0x86, ou (None, None)."""
    base = "/sys/class/hidraw"
    try:
        names = sorted(os.listdir(base))
    except OSError:
        return None, None
    found = {}
    for name in names:
        dev = os.path.join(base, name, "device")
        try:
            with open(os.path.join(dev, "uevent")) as f:
                uevent = f.read().upper()
            with open(os.path.join(dev, "report_descriptor"), "rb") as f:
                desc = f.read()
        except OSError:
            continue
        if b"\x85\x86" not in desc:  # Report ID 0x86
            continue
        for pid in pids:
            if f"HID_ID=0003:{VID:08X}:{pid:08X}" in uevent:
                found.setdefault(pid, f"/dev/{name}")
    for pid in pids:
        if pid in found:
            return found[pid], pid
    return None, None


class State:
    def __init__(self):
        # A bateria é do fone, não da conexão: sobrevive ao reset e a reinícios do daemon.
        self.battery = None           # %
        self.charging = None
        self.battery_updated = None   # epoch da última leitura (pode ser de antes do daemon iniciar)
        # A bateria é estimada pela tensão: carregando ela aparece acima do real, e depois de tirar
        # o cabo leva ~3 min para voltar. O plasmoid mostra "~" até SETTLE s depois disto.
        self.charge_ended = None
        self.full_notified = False    # já avisou "carregada" nesta sessão no cabo
        self.low_notified = []        # níveis de bateria baixa já avisados nesta descarga
        self.load_battery()
        self.reset(dongle=False)

    def load_battery(self):
        try:
            with open(BATTERY_FILE) as f:
                b = json.load(f)
            self.battery = int(b["battery"])
            self.charging = bool(b["charging"])
            self.battery_updated = float(b["updated"])
            self.charge_ended = b.get("charge_ended")
            self.low_notified = [int(x) for x in b.get("low_notified", [])]
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def set_battery(self, raw):
        pct, charging = raw & 0x7F, bool(raw & 0x80)
        changed = (pct, charging) != (self.battery, self.charging)
        was_charging = self.charging
        if self.charging and not charging:
            self.charge_ended = time.time()
        self.battery, self.charging = pct, charging
        # Carga completa: 100% no cabo, ou o fone parou de carregar sem o cabo sair.
        if self.link == "cabo" and not self.full_notified and (
                pct >= 100 or (was_charging and not charging)):
            self.full_notified = True
            notify("Fone carregado", f"Bateria em {pct}%. Pode tirar o cabo.", "battery-100-charging")
        self.check_low_battery()
        self.battery_updated = time.time()
        os.makedirs(LOG_DIR, exist_ok=True)
        tmp = BATTERY_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"battery": self.battery, "charging": self.charging,
                       "updated": self.battery_updated, "charge_ended": self.charge_ended,
                       "low_notified": self.low_notified}, f)
        os.replace(tmp, BATTERY_FILE)
        if not changed:  # consultas periódicas repetem o valor: só registra mudanças
            return
        line = f"{time.strftime('%Y-%m-%d %H:%M:%S')}  {self.battery}%{' carregando' if self.charging else ''}  (0x{raw:02x})"
        with open(BATTERY_LOG, "a") as f:
            f.write(line + "\n")
        print("bateria:", line, flush=True)

    def check_low_battery(self):
        pct = self.battery
        # rearma: carregando, ou subiu bem acima do nível
        self.low_notified = [lv for lv in self.low_notified
                             if not self.charging and pct < lv + LOW_REARM]
        if self.charging:
            return
        # avisa só o nível mais baixo alcançado (se ligar já em 8%, um aviso só: o crítico)
        reached = [lv for lv in LOW_LEVELS if pct <= lv]
        if not reached:
            return
        lv = min(reached)
        if lv in self.low_notified:
            return
        self.low_notified = sorted(set(self.low_notified) | set(reached), reverse=True)
        critical = lv == LOW_LEVELS[-1]
        notify("Bateria do fone " + ("muito baixa" if critical else "baixa"),
               f"JBL Quantum 650 com {pct}%. Coloque para carregar" + (" agora." if critical else "."),
               "battery-010" if critical else "battery-020",
               "critical" if critical else "normal")

    def reset(self, dongle, link=None):
        if link != "cabo":
            self.full_notified = False  # saiu do cabo: a próxima carga avisa de novo
        self.dongle = dongle       # True = achou um hidraw com o 0x86 (dongle ou cabo)
        self.link = link           # "dongle" | "cabo" | None
        self.just_connected = False  # o fone acabou de ligar: pedir bateria e mic
        self.connected = None      # None = desconhecido
        self.mic_muted = None
        self.sidetone_on = None    # retorno da voz ligado
        self.sidetone_level = None # 1..3; o fone guarda o nível também desligado
        self.mic_gain = None       # % (fonte do fone no PipeWire)
        self.noise_suppression = False  # configuração do usuário
        self.noise_active = False       # filtro rodando
        self.error = None
        self.error_code = None     # para o widget traduzir: "permission"

    def to_dict(self):
        return {
            "updated": time.time(),
            "dongle": self.dongle,
            "link": self.link,
            "connected": self.connected,
            "mic_muted": self.mic_muted,
            "sidetone_on": self.sidetone_on,
            "sidetone_level": self.sidetone_level,
            "mic_gain": self.mic_gain,
            "noise_suppression": self.noise_suppression,
            "noise_active": self.noise_active,
            "battery": self.battery,
            "charging": self.charging,
            "battery_updated": self.battery_updated,
            "charge_ended": self.charge_ended,
            "error": self.error,
            "error_code": self.error_code,
        }


def write_state(st):
    os.makedirs(RUNTIME, exist_ok=True)
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st.to_dict(), f)
    os.replace(tmp, STATE_FILE)


_last_unknown = None


def log_unknown(data):
    global _last_unknown
    h = data.rstrip(b"\x00").hex(" ")
    if h == _last_unknown:
        return
    _last_unknown = h
    os.makedirs(LOG_DIR, exist_ok=True)
    line = f"{time.strftime('%Y-%m-%d %H:%M:%S')}  {h}"
    with open(UNKNOWN_LOG, "a") as f:
        f.write(line + "\n")
    print("desconhecido:", line, flush=True)


def parse(data):
    """(chave, valor) de um report 0x86, ou None se não for desse formato."""
    if len(data) < 15 or data[0] != 0x86 or data[1:3] != b"\x00\xdd" or data[3] not in (1, 3):
        return None
    n = int.from_bytes(data[13:15], "little")
    return bytes(data[11:13]), bytes(data[15:15 + n])


def handle(st, data):
    """Atualiza o estado; devolve True se algo mudou."""
    kv = parse(data)
    if kv is None:
        log_unknown(data)
        return False
    key, v = kv
    if key in K_IGNORE:
        return False
    if len(v) != 1:
        log_unknown(data)
        return False
    val = v[0]
    if key == K_STATUS and val in (0xFF, 0x7F):
        on = val == 0xFF
        if on != st.connected:
            print(f"fone: {'ligado' if on else 'desligado'} ({st.link})", flush=True)
            st.just_connected = on
        st.connected = on
        if not on:
            st.mic_muted = None
    elif key == K_MIC and val in (0xFF, 0x7F):
        muted = val == 0xFF
        if muted != st.mic_muted:
            print(f"mic: {'mutado' if muted else 'ativo'} ({st.link})", flush=True)
            sync_pipewire_mute(muted)  # também na 1ª leitura (None → estado), ao abrir/ligar o fone
        st.mic_muted = muted
        st.connected = True
    elif key == K_SIDETONE:
        on, level = bool(val & 0x80), (val & 0x7F) or None
        if (on, level) != (st.sidetone_on, st.sidetone_level):
            print(f"sidetone: {'ligado' if on else 'desligado'}, nível {level}", flush=True)
        st.sidetone_on, st.sidetone_level = on, level
        st.connected = True
    elif key == K_VOLUME:
        st.connected = True  # volume não é exibido; só confirma que o fone está ligado
    elif key == K_BATTERY:
        # Com o fone desligado o dongle não responde a bateria (e não deve mandar 0d).
        st.set_battery(val)
        st.connected = True
    else:
        log_unknown(data)
        return False
    return True


def handle_command(st, fd, cmd, noise=None, settings=None):
    """Executa um comando do widget. fd = hidraw aberto, ou None sem dispositivo."""
    name, arg = (cmd + [""])[:2]
    if name == "sidetone" and arg in ("off", "on", "1", "2", "3"):
        if fd is None or not st.connected:
            print("sidetone: fone não conectado", flush=True)
            return
        if arg == "off":
            value = 0  # como o QuantumENGINE: o fone guarda o último nível e responde 01..03
        else:
            level = (st.sidetone_level or 1) if arg == "on" else int(arg)
            value = 0x80 | level
        send_set(fd, K_SIDETONE, bytes([value]))
    elif name == "mic" and arg in ("mute", "unmute", "toggle"):
        if fd is None or not st.connected:
            print("mic: fone não conectado", flush=True)
            return
        mute = (not st.mic_muted) if arg == "toggle" else arg == "mute"
        send_set(fd, K_MIC, bytes([0x80 if mute else 0x00]))  # o fone confirma com o evento 03 0c
    elif name == "noise" and arg in ("on", "off") and settings is not None:
        settings["noise_suppression"] = arg == "on"
        save_settings(settings)
        sync_noise(st, noise, settings)
    elif name == "mic-gain" and arg.isdigit() and 0 <= int(arg) <= 100:
        set_mic_gain(int(arg), "widget")
        st.mic_gain = mic_gain()
    else:
        print(f"comando inválido: {' '.join(cmd)}", flush=True)


def run():
    st = State()
    settings = load_settings()
    noise = NoiseFilter()
    ctl = open_ctl()
    try:
        _run(st, settings, noise, ctl)
    finally:
        noise.stop()


def _run(st, settings, noise, ctl):
    write_state(st)
    while True:
        path, pid = find_hidraw()
        if not path:
            if st.dongle or st.error:
                st.reset(dongle=False)
            write_state(st)
            r, _, _ = select.select([ctl], [], [], 2)
            for cmd in read_ctl(ctl) if r else []:
                handle_command(st, None, cmd, noise, settings)
            sync_noise(st, noise, settings)
            continue
        try:
            fd = os.open(path, os.O_RDWR | os.O_NONBLOCK)
        except PermissionError:
            st.reset(dongle=True, link=LINKS[pid])
            st.error = f"sem permissão em {path} (instale a regra udev)"
            st.error_code = "permission"
            write_state(st)
            time.sleep(5)
            continue
        print(f"lendo {path} ({LINKS[pid]})", flush=True)
        st.reset(dongle=True, link=LINKS[pid])
        if pid == 0x2126:
            st.connected = True  # no cabo o fone está, por definição, ligado ao PC
        if MIC_MAX:
            set_mic_gain(100, "dongle encontrado")
        st.mic_gain = mic_gain()
        sync_noise(st, noise, settings)
        write_state(st)
        last_write = 0.0
        next_status = 0.0    # consulta já na abertura
        next_battery = 0.0
        pending = []         # consultas a enviar, uma por volta (o dongle responde em ~60 ms)
        try:
            while True:
                now = time.time()
                if now >= next_status:
                    pending.append(K_STATUS)
                    next_status = now + POLL_STATUS
                if now >= next_battery and st.connected is not False:
                    pending += [K_BATTERY, K_MIC, K_SIDETONE]
                    next_battery = now + POLL_BATTERY
                if st.just_connected:
                    st.just_connected = False
                    pending += [K_BATTERY, K_MIC, K_SIDETONE]
                    next_battery = now + POLL_BATTERY
                    if MIC_MAX:
                        set_mic_gain(100, "fone ligado")
                if pending:
                    send_query(fd, pending.pop(0))
                timeout = 0.1 if pending else max(0.1, min(HEARTBEAT, next_status - time.time()))
                r, _, _ = select.select([fd, ctl], [], [], timeout)
                changed = False
                if ctl in r:
                    for cmd in read_ctl(ctl):
                        handle_command(st, fd, cmd, noise, settings)
                    changed = True
                if fd in r:
                    try:
                        data = os.read(fd, 64)
                    except BlockingIOError:
                        data = b""
                    if data:
                        changed = handle(st, data) or changed
                if changed or time.time() - last_write >= HEARTBEAT:
                    if not changed:
                        st.mic_gain = mic_gain()  # pode mudar por fora (ex.: configurações de som)
                        sync_noise(st, noise, settings)  # religa se o filtro caiu ou a fonte mudou
                    write_state(st)
                    last_write = time.time()
        except OSError as e:  # dongle removido (ENODEV) etc.
            print(f"dispositivo perdido: {e}", flush=True)
        finally:
            os.close(fd)
        st.reset(dongle=False)
        write_state(st)
        time.sleep(1)


if __name__ == "__main__":
    # systemctl stop manda SIGTERM: sair pelo finally para apagar o FIFO (o widget não fica
    # esperando um leitor que não existe mais).
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        run()
    except KeyboardInterrupt:
        pass
    finally:
        try:
            os.unlink(CTL_FIFO)
        except OSError:
            pass
