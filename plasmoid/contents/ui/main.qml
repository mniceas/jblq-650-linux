import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    property var st: ({})
    property bool daemonAlive: false
    // O widget pode vir da KDE Store sem o daemon: nesse caso mostra como instalar.
    property bool daemonMissing: false
    readonly property string setupUrl: "https://github.com/mniceas/jblq-650-linux#instalar"

    readonly property bool dongle: daemonAlive && st.dongle === true
    readonly property bool connected: dongle && st.connected === true
    readonly property bool muted: connected && st.mic_muted === true
    // Sem fone conectado o widget some do painel (largura zero) e o popup fecha. Com problema
    // (daemon parado, sem permissão…) ele continua visível, senão o erro passaria despercebido.
    readonly property bool problem: !daemonAlive || !!st.error
    readonly property bool needsSetup: daemonMissing || (daemonAlive && st.error_code === "permission")
    readonly property bool shown: connected || problem
    onShownChanged: if (!shown) expanded = false
    readonly property string link: dongle && st.link ? st.link : ""
    readonly property var battery: daemonAlive && typeof st.battery === "number" ? st.battery : null
    readonly property bool charging: battery !== null && st.charging === true
    // Estimativa por tensão: no cabo fica acima do real; depois de tirar o cabo leva ~3 min para voltar.
    readonly property int settleSeconds: 300
    readonly property bool fullOnCable: battery !== null && !charging && link === "cabo"
    readonly property bool settling: battery !== null && !charging && link !== "cabo" && typeof st.charge_ended === "number"
                                     && (Date.now() / 1000 - st.charge_ended) < settleSeconds
    readonly property bool batteryApprox: charging || settling
    // Controles do fone (só com o daemon que os suporta: versões antigas não mandam esses campos).
    readonly property var sidetoneOn: connected && typeof st.sidetone_on === "boolean" ? st.sidetone_on : null
    readonly property int sidetoneLevel: typeof st.sidetone_level === "number" ? st.sidetone_level : 1
    readonly property var micGain: dongle && typeof st.mic_gain === "number" ? st.mic_gain : null
    readonly property var noiseOn: daemonAlive && typeof st.noise_suppression === "boolean" ? st.noise_suppression : null
    readonly property bool hasSettings: sidetoneOn !== null || micGain !== null || noiseOn !== null
    // Engrenagem do cabeçalho: mostra as configurações do fone abaixo do estado.
    property bool showSettings: false

    // Sem state.json, diz se o serviço existe (parado) ou não (daemon não instalado).
    readonly property string cmd: 'cat "$XDG_RUNTIME_DIR/jbl-quantum650/state.json" 2>/dev/null || '
        + '{ systemctl --user cat jbl-quantum650d.service >/dev/null 2>&1 '
        + '&& echo \'{"_daemon":"stopped"}\' || echo \'{"_daemon":"missing"}\'; }'

    P5Support.DataSource {
        id: exec
        engine: "executable"
        connectedSources: []
        onNewData: (source, data) => {
            disconnectSource(source)
            root.parse(data["stdout"])
        }
    }

    // Comandos para o daemon: uma linha no FIFO dele. O timeout evita ficar preso se o daemon sumiu.
    P5Support.DataSource {
        id: ctl
        engine: "executable"
        connectedSources: []
        onNewData: (source, data) => disconnectSource(source)
    }

    function send(line) {
        ctl.connectSource('f="$XDG_RUNTIME_DIR/jbl-quantum650/ctl"; [ -p "$f" ] && echo "' + line
                          + '" | timeout 2 tee "$f" >/dev/null')
        refresh.restart()  // lê o estado logo depois, sem esperar o próximo segundo
    }

    Timer {
        id: refresh
        interval: 300
        onTriggered: exec.connectSource(root.cmd)
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: exec.connectSource(root.cmd)
    }

    function parse(text) {
        try {
            st = JSON.parse(text)
            daemonMissing = st._daemon === "missing"
            daemonAlive = typeof st.updated === "number" && (Date.now() / 1000 - st.updated) < 15
        } catch (e) {
            st = ({})
            daemonAlive = false
        }
    }

    function micText() {
        if (!connected) return "—"
        if (st.mic_muted === true) return i18nc("microphone state", "Muted")
        if (st.mic_muted === false) return i18nc("microphone state", "Active")
        return i18nc("microphone state", "Unknown")
    }

    function connText() {
        if (daemonMissing) return i18n("Daemon not installed")
        if (!daemonAlive) return i18n("Daemon not running")
        if (st.error_code === "permission") return i18n("No permission")
        if (st.error) return st.error
        if (!st.dongle) return i18n("Dongle not found")
        if (st.link === "cabo") return i18n("Connected (USB cable)")
        if (st.connected === true) return i18n("Connected")
        if (st.connected === false) return i18n("Headset off")
        return i18n("Waiting for the headset")
    }

    // O fone só manda a bateria quando o nível muda: mostra a idade da leitura se for antiga.
    function batteryAge() {
        if (typeof st.battery_updated !== "number") return ""
        const min = Math.floor((Date.now() / 1000 - st.battery_updated) / 60)
        if (min < 15) return ""
        if (min < 120) return " " + i18nc("age of the battery reading", "(%1 min ago)", min)
        return " " + i18nc("age of the battery reading", "(%1 h ago)", Math.floor(min / 60))
    }

    function batteryText() {
        if (battery === null) return i18nc("battery level", "Unknown")
        if (charging) return i18nc("approximate battery level", "~%1% · charging", battery)
        if (fullOnCable) return i18n("%1% · charged", battery)
        if (settling) return i18nc("approximate battery level, right after unplugging", "~%1% · settling", battery)
        return i18nc("battery level", "%1%", battery) + batteryAge()
    }

    function batteryIcon() {
        if (battery === null) return "battery-missing"
        const level = Math.min(100, Math.round(battery / 10) * 10)
        const name = "battery-" + String(level).padStart(3, "0")
        return charging ? name + "-charging" : name
    }

    readonly property string micIcon: muted ? "microphone-sensitivity-muted-symbolic"
                                            : "audio-input-microphone-symbolic"

    Plasmoid.icon: "audio-headset"
    Plasmoid.status: shown ? PlasmaCore.Types.ActiveStatus : PlasmaCore.Types.HiddenStatus
    toolTipMainText: "JBL Quantum 650"
    toolTipSubText: [connText()]
        .concat(connected ? [i18n("Mic: %1", micText())] : [])
        .concat(battery !== null ? [i18n("Battery: %1", batteryText())] : [])
        .join(" · ")
        + (connected ? "\n" + i18n("Middle-click to mute or unmute") : "")

    // Bandeja: headset + selo do microfone no canto inferior direito (vermelho quando mutado).
    compactRepresentation: MouseArea {
        id: compact
        // Clique do meio muta/desmuta o fone (como o controle de volume do Plasma); o normal abre o popup.
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        onClicked: (mouse) => {
            if (mouse.button === Qt.MiddleButton) {
                if (root.connected) root.send("mic toggle")
            } else {
                root.expanded = !root.expanded
            }
        }
        hoverEnabled: true
        visible: root.shown
        // Como widget no painel (fora da bandeja): mesmo tamanho dos ícones da bandeja.
        readonly property int iconSize: Kirigami.Units.iconSizes.smallMedium
        Layout.minimumWidth: root.shown ? iconSize + Kirigami.Units.smallSpacing * 2 : 0
        Layout.preferredWidth: Layout.minimumWidth
        Layout.maximumWidth: Layout.minimumWidth

        // Quadrado centralizado: o selo fica preso ao desenho do headset, não à área da bandeja.
        Item {
            id: box
            anchors.centerIn: parent
            width: Math.min(parent.width, parent.height, compact.iconSize)
            height: width

            Kirigami.Icon {
                anchors.fill: parent
                roundToIconSize: false
                source: "audio-headset-symbolic"
                isMask: true
                color: Kirigami.Theme.textColor
                active: compact.containsMouse
                opacity: root.connected ? 1.0 : 0.5
            }

            // Selo do cabo (canto superior esquerdo) quando o fone está no cabo USB-C: um plugue.
            Rectangle {
                id: plugBadge
                visible: root.connected && root.link === "cabo"
                width: Math.round(box.width * 0.5)
                height: width
                radius: width / 2
                anchors.left: parent.left
                anchors.top: parent.top
                color: Kirigami.Theme.backgroundColor
                border.width: 1
                border.color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.35)
                readonly property real u: width / 12   // grade de 12x12
                readonly property color ink: root.charging ? Kirigami.Theme.positiveTextColor : Kirigami.Theme.textColor

                // pinos
                Rectangle { x: Math.round(plugBadge.u * 4);   y: Math.round(plugBadge.u * 2); width: Math.max(1, Math.round(plugBadge.u)); height: Math.round(plugBadge.u * 2.5); color: plugBadge.ink }
                Rectangle { x: Math.round(plugBadge.u * 7);   y: Math.round(plugBadge.u * 2); width: Math.max(1, Math.round(plugBadge.u)); height: Math.round(plugBadge.u * 2.5); color: plugBadge.ink }
                // corpo
                Rectangle { x: Math.round(plugBadge.u * 3);   y: Math.round(plugBadge.u * 4.5); width: Math.round(plugBadge.u * 6); height: Math.round(plugBadge.u * 3.5); radius: Math.round(plugBadge.u); color: plugBadge.ink }
                // fio
                Rectangle { x: Math.round(plugBadge.u * 5.5); y: Math.round(plugBadge.u * 8);   width: Math.max(1, Math.round(plugBadge.u)); height: Math.round(plugBadge.u * 2.5); color: plugBadge.ink }
            }

            Rectangle {
                visible: root.connected
                width: Math.round(box.width * 0.55)
                height: width
                radius: width / 2
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                color: root.muted ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.backgroundColor
                border.width: root.muted ? 0 : 1
                border.color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g, Kirigami.Theme.textColor.b, 0.35)

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: Math.round(parent.width * 0.8)
                    height: width
                    roundToIconSize: false
                    source: root.micIcon
                    isMask: true
                    color: root.muted ? "white" : Kirigami.Theme.textColor
                }
            }
        }
    }

    fullRepresentation: PlasmaExtras.Representation {
        id: full
        readonly property int pad: Kirigami.Units.largeSpacing
        // Largura fixa: sem máximo o Plasma reaplica o popupWidth salvo, que pode ser maior.
        Layout.preferredWidth: Kirigami.Units.gridUnit * 17
        Layout.minimumWidth: Layout.preferredWidth
        Layout.maximumWidth: Layout.preferredWidth
        Layout.preferredHeight: heading.implicitHeight + content.implicitHeight + pad * 2
        Layout.minimumHeight: Layout.preferredHeight
        Layout.maximumHeight: Layout.preferredHeight

        header: PlasmaExtras.PlasmoidHeading {
            id: heading
            RowLayout {
                anchors.fill: parent
                spacing: Kirigami.Units.smallSpacing
                // Ícone de headset ou, se existir, um logo local (logos/logo.svg, copiado pelo
                // install.sh; não vai no repo nem na KDE Store). A largura segue a proporção do SVG.
                Image {
                    id: logoProbe
                    visible: false
                    source: Qt.resolvedUrl("../images/logo.svg")
                }
                Kirigami.Icon {
                    id: logo
                    readonly property bool custom: logoProbe.status === Image.Ready
                    readonly property real aspect: custom && logoProbe.implicitHeight > 0
                                                   ? Math.min(10, logoProbe.implicitWidth / logoProbe.implicitHeight) : 1
                    // Logo largo (wordmark, ex.: "JBL QUANTUM"): mais baixo, e o título vira só o modelo.
                    readonly property bool wordmark: aspect > 2
                    source: custom ? logoProbe.source : "audio-headset-symbolic"
                    roundToIconSize: false
                    isMask: true
                    color: Kirigami.Theme.textColor
                    Layout.preferredHeight: wordmark ? Kirigami.Units.iconSizes.small : Kirigami.Units.iconSizes.smallMedium
                    Layout.preferredWidth: Math.round(Layout.preferredHeight * aspect)
                }
                Kirigami.Heading {
                    level: 4
                    // Um logo largo já diz "JBL QUANTUM": o título vira só o modelo.
                    text: logo.wordmark ? "650" : "JBL Quantum 650"
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
                PlasmaComponents3.ToolButton {
                    visible: root.hasSettings
                    icon.name: "configure"
                    checkable: true
                    checked: root.showSettings
                    onToggled: root.showSettings = checked
                    display: QQC2.AbstractButton.IconOnly
                    text: i18n("Headset settings")
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
            }
        }

        ColumnLayout {
            id: content
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: full.pad
            spacing: Kirigami.Units.largeSpacing

        GridLayout {
            id: grid
            Layout.fillWidth: true
            columns: 3
            columnSpacing: Kirigami.Units.smallSpacing * 2
            rowSpacing: Kirigami.Units.smallSpacing * 2

            Kirigami.Icon { source: root.link === "cabo" ? "network-wired" : "network-wireless"; implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth }
            PlasmaComponents3.Label { text: i18n("Headset") }
            // Daemon ausente: a explicação vem logo abaixo, então aqui basta o curto (o longo não cabe).
            PlasmaComponents3.Label {
                text: root.daemonMissing ? i18nc("daemon state, short", "Not installed") : root.connText()
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight
            }

            // O ícone do microfone é o botão de mute: muta o próprio fone, o mesmo estado do botão
            // físico (o fone toca o aviso e avisa o daemon), então os dois nunca ficam fora de sincronia.
            Kirigami.Icon {
                id: micIconButton
                readonly property bool usable: root.connected && typeof st.mic_muted === "boolean"
                source: root.muted ? "microphone-sensitivity-muted" : "audio-input-microphone"
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
                active: micMouse.containsMouse && usable
                MouseArea {
                    id: micMouse
                    anchors.fill: parent
                    anchors.margins: -Kirigami.Units.smallSpacing  // área de clique um pouco maior
                    enabled: micIconButton.usable
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.send(root.muted ? "mic unmute" : "mic mute")
                }
                PlasmaComponents3.ToolTip {
                    visible: micMouse.containsMouse && micIconButton.usable
                    text: root.muted ? i18n("Unmute microphone") : i18n("Mute microphone")
                }
            }
            PlasmaComponents3.Label { text: i18n("Microphone") }
            PlasmaComponents3.Label {
                // Com a redução de ruído rodando, o estado avisa que o microfone está filtrado.
                text: root.connected && !root.muted && st.noise_active === true
                      ? i18nc("microphone state", "%1 · noise reduction", root.micText()) : root.micText()
                color: root.muted ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                font.bold: root.connected
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight
            }

            Kirigami.Icon { source: root.batteryIcon(); implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth }
            PlasmaComponents3.Label { text: i18n("Battery") }
            PlasmaComponents3.Label {
                text: root.batteryText()
                color: root.battery !== null && root.battery <= 15 && !root.charging ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight
            }

            // Controles do fone: retorno da voz (sidetone) e ganho do mic (hardware, 0 dB = 100%).
            // Na mesma grade das linhas de cima, para as colunas ficarem alinhadas.
            Kirigami.Separator {
                visible: root.showSettings && root.hasSettings
                Layout.columnSpan: 3
                Layout.fillWidth: true
            }

            Kirigami.Icon {
                visible: root.showSettings && root.sidetoneOn !== null
                source: "audio-headphones"
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label {
                visible: root.showSettings && root.sidetoneOn !== null
                text: i18n("Sidetone")
                QQC2.ToolTip.text: i18n("Hear your own voice in the headset")
                QQC2.ToolTip.visible: sideHover.hovered
                HoverHandler { id: sideHover }
            }
            PlasmaComponents3.Switch {
                id: sideSwitch
                visible: root.showSettings && root.sidetoneOn !== null
                Layout.alignment: Qt.AlignRight
                onToggled: root.send(checked ? "sidetone on" : "sidetone off")
                Binding on checked { value: root.sidetoneOn === true }
            }

            // Nível: só dá para escolher com o retorno ligado.
            Kirigami.Icon {
                visible: root.showSettings && root.sidetoneOn !== null
                source: "view-statistics"  // barras crescentes = escala de níveis
                opacity: root.sidetoneOn === true ? 1.0 : 0.4
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label {
                visible: root.showSettings && root.sidetoneOn !== null
                enabled: root.sidetoneOn === true
                text: i18n("Sidetone level")
            }
            PlasmaComponents3.ComboBox {
                id: sideCombo
                visible: root.showSettings && root.sidetoneOn !== null
                enabled: root.sidetoneOn === true
                Layout.fillWidth: true
                // Largura base fixa (o ComboBox do Plasma avisa "binding loop" no log de qualquer jeito;
                // o próprio painel do Plasma também: é do componente, sem efeito visível).
                implicitWidth: Kirigami.Units.gridUnit * 6
                model: [i18nc("sidetone level", "Low"), i18nc("sidetone level", "Medium"),
                        i18nc("sidetone level", "High")]
                onActivated: (index) => root.send("sidetone " + (index + 1))
                Binding on currentIndex { value: Math.max(0, Math.min(2, root.sidetoneLevel - 1)) }
            }

            Kirigami.Icon {
                visible: root.showSettings && root.micGain !== null
                source: "microphone-sensitivity-high"
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label {
                visible: root.showSettings && root.micGain !== null
                text: i18n("Mic gain")
            }
            RowLayout {
                visible: root.showSettings && root.micGain !== null
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing
                PlasmaComponents3.Slider {
                    id: gainSlider
                    Layout.fillWidth: true
                    from: 0; to: 100; stepSize: 1
                    // Enquanto arrasta, o valor é do usuário; solto, segue o do daemon.
                    Binding on value { when: !gainSlider.pressed; value: root.micGain === null ? 100 : root.micGain }
                    onMoved: gainSend.restart()
                    onPressedChanged: if (!pressed) { gainSend.stop(); root.send("mic-gain " + Math.round(value)) }
                    Timer {
                        id: gainSend
                        interval: 150
                        onTriggered: root.send("mic-gain " + Math.round(gainSlider.value))
                    }
                }
                PlasmaComponents3.Label {
                    text: i18nc("mic gain percent", "%1%", Math.round(gainSlider.value))
                    Layout.minimumWidth: Kirigami.Units.gridUnit * 2
                    horizontalAlignment: Text.AlignRight
                }
            }

            // Redução de ruído no PC (WebRTC no PipeWire): o fone não tem; a do QuantumENGINE também
            // é processamento no Windows. Ligada, a fonte filtrada vira o microfone padrão.
            Kirigami.Icon {
                visible: root.showSettings && root.noiseOn !== null
                source: "noisereduction"
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label {
                visible: root.showSettings && root.noiseOn !== null
                text: i18n("Noise reduction")
                QQC2.ToolTip.text: i18n("Filters background noise from the microphone on the PC and makes the filtered microphone the default one")
                QQC2.ToolTip.visible: noiseHover.hovered
                HoverHandler { id: noiseHover }
            }
            PlasmaComponents3.Switch {
                visible: root.showSettings && root.noiseOn !== null
                Layout.alignment: Qt.AlignRight
                onToggled: root.send(checked ? "noise on" : "noise off")
                Binding on checked { value: root.noiseOn === true }
            }
        }

        // Daemon ausente (widget instalado pela KDE Store) ou sem a regra udev: explica e leva às instruções.
        PlasmaComponents3.Label {
            visible: root.needsSetup
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            opacity: 0.8
            text: root.daemonMissing
                ? i18n("This widget needs the jbl-quantum650d daemon, which reads the headset over USB. Install it with the script from the project page.")
                : i18n("The headset can't be read without the udev rule. Run the project's install script to add it.")
        }
        PlasmaComponents3.Button {
            visible: root.needsSetup
            Layout.alignment: Qt.AlignHCenter
            icon.name: "help-about"
            text: i18n("Installation instructions")
            onClicked: Qt.openUrlExternally(root.setupUrl)
        }
        }
    }
}
