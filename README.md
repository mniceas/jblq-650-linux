# JBL Quantum 650 no KDE Plasma 6

Widget para o painel do KDE Plasma 6 que mostra o estado do headset **JBL Quantum 650 Wireless**
(dongle 2.4 GHz ou cabo USB-C), sem precisar do QuantumENGINE:

- **Microfone** mutado ou ativo, seguindo o botão de mute do fone. O mute também é aplicado ao
  microfone do fone no PipeWire, para o sistema e os programas verem.
- **Mutar pelo PC:** clique no ícone do microfone no popup ou use o clique do meio no ícone do
  painel. Muta o próprio fone (com o aviso sonoro), o mesmo estado do botão físico, então os dois
  nunca ficam fora de sincronia.
- **Bateria**, com indicação de carregando e aviso quando a leitura é aproximada.
- **Fone ligado ou desligado.**
- **Retorno da voz (sidetone):** liga ou desliga e escolhe o nível (baixo, médio ou alto), direto
  no fone, como no QuantumENGINE. Ao religar, volta no último nível usado.
- **Ganho do mic:** o ganho de hardware do microfone (o mesmo do QuantumENGINE). Fica no máximo
  por padrão: o daemon põe em 100% sempre que o fone conecta.
- **Redução de ruído** (opcional): filtra o ruído de fundo do microfone no PC.

O retorno da voz, o ganho e a redução de ruído ficam no botão de configurações do cabeçalho do
popup.
- **Avisos** de bateria baixa (20% e 10%) e de carga completa no cabo.

O ícone é um headset com um selo de microfone (vermelho quando mutado) e, quando está no cabo,
um selo de plugue (verde enquanto carrega). Clicar nele abre um popup com conexão, microfone e
bateria. **Com o fone desligado ou sem o dongle, o widget some do painel** e volta sozinho quando o
fone conecta (se houver algum problema, como o daemon parado, ele continua visível para mostrar o
erro).

> Projeto **não oficial**, sem ligação com a JBL ou a Harman. JBL e Quantum são marcas dos seus
> donos e aparecem aqui só para identificar o aparelho.

## Requisitos

- **KDE Plasma 6** (não funciona no Plasma 5)
- **systemd** com sessão de usuário (Fedora, Arch, openSUSE, Ubuntu, Debian…)
- **Python 3.8+** (só a biblioteca padrão)
- Opcionais: `pactl` (PipeWire ou PulseAudio) para o mute no sistema e `notify-send`
  (pacote `libnotify`) para os avisos

Funciona em Wayland e X11.

## Instalar

```sh
git clone https://github.com/mniceas/jblq-650-linux.git
cd jblq-650-linux
./install.sh
```

O instalador verifica o sistema e instala a regra udev em `/etc/udev/rules.d/` (pede a senha do
sudo uma vez, para o seu usuário poder ler o fone sem root). Depois instala o daemon como serviço
de usuário e o widget, e pergunta se pode adicionar o widget aos painéis que têm bandeja. Use
`--painel` ou `--sem-painel` para não perguntar.

O widget entra logo antes da bandeja. Se você desinstalou e está reinstalando, ele volta ao lugar
onde estava (a menos que tenha usado `--apagar-dados`). Para mudar de lugar, entre no modo de edição
do painel com o fone ligado: com o fone desligado o widget fica invisível também no modo de edição.

Para **atualizar**, rode `./install.sh` de novo e depois recarregue o Plasma:
`systemctl --user restart plasma-plasmashell`.

<img width="240" height="123" alt="image" src="https://github.com/user-attachments/assets/d1834846-f80e-4def-8996-7d734e40cfac" />

### Pela KDE Store

O widget também está na [KDE Store](https://store.kde.org/p/2384617/) (em *Adicionar widgets >
Obter novos widgets*, procure por "JBL Quantum 650"), mas **a loja só instala o widget**: o daemon e a regra udev precisam do `install.sh` acima. Sem eles, o widget
mostra "Daemon não instalado" e um botão que abre esta página. Se você instalou pela loja, rode o
`install.sh` normalmente: ele atualiza o widget que já está lá.

Até a versão 0.1 o widget se chamava `local.jblquantum650`. O `install.sh` troca a versão antiga
pela nova sozinho, no mesmo lugar do painel.

## Desinstalar

```sh
./uninstall.sh                 # mantém o histórico da bateria e a posição no painel
./uninstall.sh --apagar-dados  # apaga também o histórico e a posição
```

## Configuração

Variáveis de ambiente do serviço. Para mudar, rode `systemctl --user edit jbl-quantum650d` e
adicione `Environment=...` na seção `[Service]`:

| Variável | Padrão | Efeito |
|---|---|---|
| `JBL_LOW_LEVELS` | `20,10` | Níveis do aviso de bateria baixa; o menor é crítico (fica na tela) |
| `JBL_SYNC_PIPEWIRE` | `1` | `0` desliga a cópia do mute do fone para o PipeWire |
| `JBL_MIC_MAX` | `1` | `0` não põe o ganho do mic em 100% ao conectar o fone |

## Bom saber

- **A redução de ruído é feita no PC, não no fone.** O Quantum 650 não tem redução de ruído no
  hardware: a "redução de ruído" e a "porta de ruído" do QuantumENGINE também são processamento no
  Windows. Ligada, o daemon cria a fonte **"JBL Quantum 650 (redução de ruído)"** com o WebRTC do
  PipeWire (o mesmo processamento de voz do Chrome) e a põe como microfone padrão; desligada, o
  padrão volta para o microfone do fone. Nos apps de voz, use o microfone **padrão** (ou escolha a
  fonte com "redução de ruído"). Se o app já tem a própria redução de ruído (como o Krisp do
  Discord), use só uma das duas. A escolha fica em `~/.config/jbl-quantum650/settings.json`.

- **A bateria é estimada pelo próprio fone a partir da tensão.** No cabo ela aparece acima do
  real e sobe rápido, por isso o widget mostra `~N% · carregando`. Ao tirar o cabo, a leitura
  leva uns 3 minutos para voltar ao valor real, e o widget mostra `~N% · estabilizando`. Fora
  disso, o número é o mesmo do QuantumENGINE.
- **Mutar pelo sistema (configurações de som, outros apps) não muta o fone.** Para mutar o fone
  pelo PC, use o widget.
- **Voz baixa no Discord ou em outro app de voz?** O 100% do ganho do mic já é o máximo do
  hardware (0 dB). O que costuma baixar a voz é o "controle automático de ganho" desses apps, que
  reduz o volume do microfone no sistema. Desligue-o nas configurações de voz do app ou impeça o
  app de mexer no volume com uma regra do PipeWire, em
  `~/.config/pipewire/pipewire-pulse.conf.d/90-bloquear-volume-mic.conf`:
  ```
  pulse.rules = [
      {
          matches = [ { application.process.binary = "~^([Dd]iscord|[Ff]luxer).*" } ]
          actions = { quirks = [ block-source-volume ] }
      }
  ]
  ```
  Depois, `systemctl --user restart pipewire-pulse`. O app continua podendo mutar.
- **Com o cabo USB-C plugado, o dongle (que continua no PC) enche o log do kernel** com
  `input irq status -75`. É um problema do dongle e do kernel, não deste projeto. Se for carregar
  por muito tempo, tire o dongle do USB.
- **Só o Quantum 650 foi testado** (dongle `0ecb:2125`, cabo `0ecb:2126`). Outros modelos da linha
  Quantum talvez usem o mesmo protocolo, mas têm outros IDs USB e não são reconhecidos.

## Problemas

- **Widget mostra "Daemon não instalado":** o widget veio da KDE Store; rode o `install.sh`.
- **Widget mostra "Sem permissão":** a regra udev não foi instalada. Rode `./install.sh` de novo
  ou siga o comando que ele mostra. Depois, tire e recoloque o dongle.
- **Widget mostra "Daemon parado":** veja `journalctl --user -u jbl-quantum650d`.
- **Estado bruto:** `cat $XDG_RUNTIME_DIR/jbl-quantum650/state.json`.
- **Histórico da bateria:** `~/.local/state/jbl-quantum650/battery.log`.

## Como funciona

O daemon (`daemon/jblq650d.py`) abre o `hidraw` do dongle ou do fone no cabo e conversa com o
fone pelo protocolo HID da JBL: consulta pelo feature report `0x88`, respostas e eventos pelo
input report `0x86`. As consultas são as mesmas que o QuantumENGINE faz, obtidas capturando o
tráfego USB dele numa máquina virtual Windows. As únicas escritas no fone são as do retorno da
voz e do mute, com os mesmos comandos do QuantumENGINE. O estado vai para
`$XDG_RUNTIME_DIR/jbl-quantum650/state.json`, que o widget lê a cada segundo. Para mudar o
retorno da voz e o ganho do mic, o widget manda comandos ao daemon pelo FIFO
`$XDG_RUNTIME_DIR/jbl-quantum650/ctl` (`sidetone on|off|1|2|3`, `mic-gain 0..100`, `noise on|off`, `mic mute|unmute|toggle`; ex.: `echo "sidetone on" > …/ctl`).

Detalhes do protocolo estão no começo do `daemon/jblq650d.py`. O `tools/probe.py` serve para
explorar o fone: `listen` mostra os reports e `query` faz consultas.

Os textos do widget são em inglês, traduzidos pelo gettext (`po/`). Depois de mudar um texto no
QML ou uma tradução, rode `tools/traducoes.sh`. O `tools/empacotar.sh` gera o arquivo `.plasmoid`
para a KDE Store em `dist/`.

## Licença

MIT (ver `LICENSE`).

O widget não traz logos de marca: o cabeçalho do popup usa o ícone de headset do tema. Para pôr
um logo seu, salve um SVG de uma cor com fundo transparente em `logos/logo.svg` (a pasta fica
fora do git) e rode `./install.sh` de novo. Um logo largo (como "JBL QUANTUM") faz o título virar
só "650".
