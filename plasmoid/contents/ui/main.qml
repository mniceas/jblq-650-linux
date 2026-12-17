import QtQuick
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

    readonly property bool dongle: daemonAlive && st.dongle === true
    readonly property bool connected: dongle && st.connected === true
    readonly property bool muted: connected && st.mic_muted === true
    // Sem fone conectado o widget some do painel (largura zero) e o popup fecha. Com problema
    // (daemon parado, sem permissão…) ele continua visível, senão o erro passaria despercebido.
    readonly property bool problem: !daemonAlive || !!st.error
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

    readonly property string cmd: 'cat "$XDG_RUNTIME_DIR/jbl-quantum650/state.json" 2>/dev/null'

    P5Support.DataSource {
        id: exec
        engine: "executable"
        connectedSources: []
        onNewData: (source, data) => {
            disconnectSource(source)
            root.parse(data["stdout"])
        }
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
            daemonAlive = (Date.now() / 1000 - st.updated) < 15
        } catch (e) {
            st = ({})
            daemonAlive = false
        }
    }

    function micText() {
        if (!connected) return "—"
        if (st.mic_muted === true) return "Mutado"
        if (st.mic_muted === false) return "Ativo"
        return "Desconhecido"
    }

    function connText() {
        if (!daemonAlive) return "Daemon parado"
        if (st.error) return st.error
        if (!st.dongle) return "Dongle não encontrado"
        if (st.link === "cabo") return "Conectado (cabo USB)"
        if (st.connected === true) return "Conectado"
        if (st.connected === false) return "Fone desligado"
        return "Aguardando o fone"
    }

    // O fone só manda a bateria quando o nível muda: mostra a idade da leitura se for antiga.
    function batteryAge() {
        if (typeof st.battery_updated !== "number") return ""
        const min = Math.floor((Date.now() / 1000 - st.battery_updated) / 60)
        if (min < 15) return ""
        if (min < 120) return " (há " + min + " min)"
        return " (há " + Math.floor(min / 60) + " h)"
    }

    function batteryText() {
        if (battery === null) return "Desconhecida"
        if (charging) return "~" + battery + "% · carregando"
        if (fullOnCable) return battery + "% · carregada"
        if (settling) return "~" + battery + "% · estabilizando"
        return battery + "%" + batteryAge()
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
    toolTipSubText: connText() + (connected ? " · Mic: " + micText() : "")
                    + (battery !== null ? " · Bateria: " + batteryText() : "")

    // Bandeja: headset + selo do microfone no canto inferior direito (vermelho quando mutado).
    compactRepresentation: MouseArea {
        id: compact
        onClicked: root.expanded = !root.expanded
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
        Layout.preferredWidth: Kirigami.Units.gridUnit * 13
        Layout.minimumWidth: Layout.preferredWidth
        Layout.maximumWidth: Layout.preferredWidth
        Layout.preferredHeight: heading.implicitHeight + grid.implicitHeight + pad * 2
        Layout.minimumHeight: Layout.preferredHeight
        Layout.maximumHeight: Layout.preferredHeight

        header: PlasmaExtras.PlasmoidHeading {
            id: heading
            RowLayout {
                anchors.fill: parent
                spacing: Kirigami.Units.smallSpacing
                // Logo na cor do tema: o da JBL (Simple Icons, CC0) ou um local (logos/logo.svg, ver
                // install.sh). A largura segue a proporção do SVG, para um logo largo não encolher.
                Image {
                    id: logoProbe
                    visible: false
                    source: Qt.resolvedUrl("../images/logo.svg")
                }
                Kirigami.Icon {
                    id: logo
                    readonly property real aspect: logoProbe.implicitHeight > 0
                                                   ? Math.min(10, logoProbe.implicitWidth / logoProbe.implicitHeight) : 1
                    // Logo largo (wordmark, ex.: "JBL QUANTUM"): mais baixo, e o título vira só o modelo.
                    readonly property bool wordmark: aspect > 2
                    source: logoProbe.source
                    fallback: "audio-headset-symbolic"
                    roundToIconSize: false
                    isMask: true
                    color: Kirigami.Theme.textColor
                    Layout.preferredHeight: wordmark ? Kirigami.Units.iconSizes.small : Kirigami.Units.iconSizes.smallMedium
                    Layout.preferredWidth: Math.round(Layout.preferredHeight * aspect)
                }
                Kirigami.Heading {
                    level: 4
                    // O logo já diz "JBL" (ou "JBL QUANTUM"): não repetir no título. Sem logo, nome completo.
                    text: logoProbe.status !== Image.Ready ? "JBL Quantum 650"
                        : logo.wordmark ? "650" : "Quantum 650"
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                }
            }
        }

        GridLayout {
            id: grid
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: full.pad
            columns: 3
            columnSpacing: Kirigami.Units.smallSpacing * 2
            rowSpacing: Kirigami.Units.smallSpacing * 2

            Kirigami.Icon { source: root.link === "cabo" ? "network-wired" : "network-wireless"; implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth }
            PlasmaComponents3.Label { text: "Fone" }
            PlasmaComponents3.Label { text: root.connText(); Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight }

            Kirigami.Icon {
                source: root.muted ? "microphone-sensitivity-muted" : "audio-input-microphone"
                implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label { text: "Microfone" }
            PlasmaComponents3.Label {
                text: root.micText()
                color: root.muted ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                font.bold: root.connected
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight
            }

            Kirigami.Icon { source: root.batteryIcon(); implicitWidth: Kirigami.Units.iconSizes.small; implicitHeight: implicitWidth }
            PlasmaComponents3.Label { text: "Bateria" }
            PlasmaComponents3.Label {
                text: root.batteryText()
                color: root.battery !== null && root.battery <= 15 && !root.charging ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                Layout.fillWidth: true; horizontalAlignment: Text.AlignRight; elide: Text.ElideRight
            }
        }
    }
}
