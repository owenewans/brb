pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

/**
 * The vpn card under its bar button: on and off, the fastest server or one you pick, subscriptions with what is left on
 * them, and a field to paste a subscription address or server links into. Esc or a click outside closes it.
 */
LazyLoader {
    id: root
    property Item anchorItem
    // one switch for the button, the keys and inir: writing to open here would cut it loose
    readonly property bool open: GlobalStates.vpnPanelOpen
    active: open

    function toggle(): void { GlobalStates.vpnPanelOpen = !GlobalStates.vpnPanelOpen }
    function close(): void { GlobalStates.vpnPanelOpen = false }

    readonly property var brb: Vpn.brb
    readonly property var nodes: root.brb?.nodes ?? []
    readonly property var subs: root.brb?.subs ?? []
    // the servers in the order they come, one group per subscription and one for the ones added by hand
    readonly property var groups: {
        const out = []
        for (const node of root.nodes) {
            let group = out.find(g => g.name === node.group)
            if (!group) {
                group = { name: node.group, sub: root.subs.find(s => s.id === node.sub) ?? null, nodes: [] }
                out.push(group)
            }
            group.nodes.push(node)
        }
        return out
    }

    function kindLabel(kind: string): string {
        return ({ hysteria2: "HY2", juicity: "JUICITY", vless: "VLESS", vmess: "VMESS", trojan: "TROJAN", shadowsocks: "SS", tuic: "TUIC" })[kind] ?? "?"
    }
    function delayColor(ms: int): color {
        if (ms < 0) return Appearance.colors.colError
        if (ms <= 180) return Appearance.colors.colSuccess ?? Appearance.colors.colPrimary
        if (ms <= 400) return Appearance.colors.colWarning ?? Appearance.colors.colTertiary
        return Appearance.colors.colError
    }
    function size(bytes: real): string {
        if (bytes >= 1e12) return (bytes / 1e12).toFixed(1) + " TB"
        if (bytes >= 1e9) return (bytes / 1e9).toFixed(1) + " GB"
        return Math.round(bytes / 1e6) + " MB"
    }
    function subLine(sub: var): string {
        if (!sub) return ""
        const parts = []
        if (sub.total > 0) parts.push(root.size(sub.used) + " of " + root.size(sub.total))
        else if (sub.used > 0) parts.push(root.size(sub.used) + " used")
        if (sub.expire > 0) {
            const days = Math.floor((sub.expire * 1000 - Date.now()) / 86400000)
            parts.push(days < 0 ? Translation.tr("expired")
                : days === 0 ? Translation.tr("ends today")
                : days <= 14 ? Translation.tr("%1 days left").arg(days)
                : Translation.tr("until %1").arg(new Date(sub.expire * 1000).toLocaleDateString(Qt.locale(), "d MMM")))
        }
        if (sub.error) parts.push(Translation.tr("update failed"))
        return parts.join(" · ")
    }
    readonly property string statusText: {
        if (!Vpn.brbInstalled) return Translation.tr("brb-vpn is not installed")
        if (root.brb.service === false) return Translation.tr("The vpn service is not running")
        if (root.brb.busy) return Translation.tr("Connecting…")
        if (root.brb.running) return Vpn.brbCurrent ? Vpn.brbCurrent.name : Translation.tr("Connected")
        if (Vpn.blocked) return Translation.tr("Could not connect, trying again")
        return Translation.tr("Off")
    }

    component: PanelWindow {
        id: win
        screen: root.anchorItem?.QsWindow?.window?.screen ?? null
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; bottom: true; left: true; right: true }
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:brb-vpn"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        // what the last time said is old news now
        Component.onCompleted: { Vpn.lastError = ""; Vpn.brbMessage = "" }

        // under the button on a top bar, over it on a bottom one
        readonly property bool above: Config.options?.material?.bar?.bottom ?? false
        readonly property point at: {
            const a = root.anchorItem
            if (!a) return Qt.point(width - card.width - 12, 48)
            const p = a.mapToItem(null, a.width / 2, 0)
            const bar = a.QsWindow?.window?.height ?? 0
            const x = Math.max(12, Math.min(p.x - card.width / 2, width - card.width - 12))
            return win.above ? Qt.point(x, height - bar + p.y - card.height - 8) : Qt.point(x, p.y + a.height + 8)
        }

        MouseArea {
            anchors.fill: parent
            onClicked: root.close()
        }

        // the window holds the keyboard, so Esc must not depend on which item has focus:
        // a button that was clicked and then went away takes the focus with it
        Shortcut { sequence: "Escape"; onActivated: root.close() }

        StyledRectangularShadow { target: card }

        Rectangle {
            id: card
            // one grid for the whole card: plates start at pad, what is written on them at pad + inset
            readonly property int pad: 16
            readonly property int inset: 12
            // every protocol badge is as wide as the widest one in the list, so the names line up
            readonly property real kindWidth: Math.max(40, Math.ceil(kindProbe.implicitWidth) + 16)
            x: win.at.x
            y: win.at.y
            width: Math.min(420, win.width - 24)
            height: column.implicitHeight + card.pad * 2
            radius: Appearance.rounding.large
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border ?? "transparent"
            focus: true
            property int navIndex: -1
            readonly property var flatIds: ["auto"].concat(root.nodes.filter(n => !n.error).map(n => n.id))
            Keys.onPressed: event => {
                if (field.activeFocus) return
                if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
                    if (flatIds.length > 0) navIndex = (navIndex + 1) % flatIds.length
                    event.accepted = true
                } else if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
                    if (flatIds.length > 0) navIndex = navIndex <= 0 ? flatIds.length - 1 : navIndex - 1
                    event.accepted = true
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                    if (navIndex >= 0 && navIndex < flatIds.length && Vpn.brbHasServers) {
                        Vpn.brbRun(["select", flatIds[navIndex]])
                        Audio.playEvent("select")
                    } else if (Vpn.brbHasServers) {
                        const on = root.brb?.on !== true
                        Audio.playEvent(on ? "toggleOn" : "toggleOff")
                        Vpn.brbRun([on ? "on" : "off"])
                    }
                    event.accepted = true
                } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V) {
                    const clip = (Quickshell.clipboardText ?? "").trim()
                    if (clip.length > 0 && !Vpn.adding) Vpn.brbAdd(clip)
                    event.accepted = true
                }
            }

            opacity: 0
            scale: 0.94
            transformOrigin: win.above ? Item.Bottom : Item.Top
            Component.onCompleted: { opacity = 1; scale = 1 }
            Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve } }
            Behavior on scale { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve } }

            MouseArea { anchors.fill: parent; onWheel: event => event.accepted = false }

            StyledText {
                id: kindProbe
                visible: false
                font.pixelSize: Appearance.font.pixelSize.smallest
                font.weight: Font.Bold
                text: root.nodes.map(n => root.kindLabel(n.kind)).reduce((a, b) => b.length > a.length ? b : a, "")
            }

            ColumnLayout {
                id: column
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: card.pad }
                spacing: 12

                // ------------------------------------------------ on, off and what it is doing
                RowLayout {
                    Layout.fillWidth: true
                    Layout.rightMargin: 4
                    spacing: 12
                    Rectangle {
                        implicitWidth: 44
                        implicitHeight: 44
                        radius: Appearance.rounding.full
                        color: root.brb?.running ? Appearance.colors.colPrimary
                            : Vpn.blocked ? Appearance.colors.colErrorContainer : Appearance.colors.colSecondaryContainer
                        Behavior on color { ColorAnimation { duration: 200 } }
                        MaterialLoadingIndicator {
                            anchors.centerIn: parent
                            visible: root.brb?.busy === true
                            loading: visible
                            implicitSize: 30
                        }
                        MaterialSymbol {
                            anchors.centerIn: parent
                            visible: root.brb?.busy !== true
                            text: Vpn.blocked ? "gpp_maybe" : root.brb?.running ? "vpn_lock" : "vpn_key_off"
                            fill: root.brb?.running ? 1 : 0
                            iconSize: 24
                            color: root.brb?.running ? Appearance.colors.colOnPrimary
                                : Vpn.blocked ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnSecondaryContainer
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        StyledText {
                            text: "VPN"
                            font.pixelSize: Appearance.font.pixelSize.larger
                            font.weight: Font.Medium
                            color: Appearance.colors.colOnLayer0
                        }
                        StyledText {
                            Layout.fillWidth: true
                            text: root.statusText
                            elide: Text.ElideRight
                            font.pixelSize: Appearance.font.pixelSize.small
                            color: Vpn.blocked ? Appearance.colors.colError : Appearance.colors.colSubtext
                        }
                    }
                    StyledSwitch {
                        enabled: Vpn.brbHasServers && root.brb?.service !== false
                        checked: root.brb?.on === true
                        onClicked: {
                            Audio.playEvent(checked ? "toggleOn" : "toggleOff")
                            Vpn.brbRun([checked ? "on" : "off"])
                        }
                    }
                }

                // ------------------------------------------------ the fastest, chosen by itself
                RippleButton {
                    id: fastest
                    Layout.fillWidth: true
                    visible: Vpn.brbHasServers
                    implicitHeight: 56
                    buttonRadius: Appearance.rounding.normal
                    readonly property bool chosen: (root.brb?.selected ?? "auto") === "auto"
                    readonly property bool navFocused: card.navIndex === 0
                    colBackground: chosen ? Appearance.colors.colSecondaryContainer
                        : navFocused ? Appearance.colors.colLayer1Hover : Appearance.colors.colLayer1
                    colBackgroundHover: chosen ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer1Hover
                    onClicked: Vpn.brbRun(["select", "auto"])
                    contentItem: RowLayout {
                        anchors { fill: parent; leftMargin: card.inset; rightMargin: card.inset }
                        spacing: 12
                        MaterialSymbol {
                            text: "bolt"
                            fill: fastest.chosen ? 1 : 0
                            iconSize: Appearance.font.pixelSize.huge
                            color: fastest.chosen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            StyledText {
                                text: Translation.tr("Fastest")
                                font.weight: Font.Medium
                                color: fastest.chosen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                            }
                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                                text: (root.brb?.selected ?? "auto") === "auto" && Vpn.brbCurrent
                                    ? Translation.tr("Now %1").arg(Vpn.brbCurrent.name)
                                    : Translation.tr("Picks the quickest server by itself")
                            }
                        }
                        MaterialSymbol {
                            visible: fastest.chosen
                            text: "check_circle"
                            fill: 1
                            iconSize: Appearance.font.pixelSize.larger
                            color: Appearance.colors.colOnSecondaryContainer
                        }
                    }
                }

                // ------------------------------------------------ the servers, by subscription
                StyledFlickable {
                    id: list
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(contentHeight, Math.max(180, win.height - 320))
                    visible: Vpn.brbHasServers
                    clip: true
                    contentHeight: groups.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: groups
                        width: list.width
                        spacing: 12
                        Repeater {
                            model: root.groups
                            delegate: ColumnLayout {
                                id: group
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 2

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: card.inset
                                    Layout.rightMargin: 4
                                    Layout.bottomMargin: 4
                                    spacing: 2
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.rightMargin: 6
                                        spacing: 0
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: group.modelData.name
                                            elide: Text.ElideRight
                                            font.pixelSize: Appearance.font.pixelSize.small
                                            font.weight: Font.Medium
                                            color: Appearance.colors.colPrimary
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            visible: text.length > 0
                                            text: root.subLine(group.modelData.sub)
                                            elide: Text.ElideRight
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: group.modelData.sub?.error ? Appearance.colors.colError : Appearance.colors.colSubtext
                                        }
                                    }
                                    IconToolbarButton {
                                        visible: group.modelData.sub !== null
                                        text: "sync"
                                        iconSize: 18
                                        implicitWidth: 32
                                        implicitHeight: 32
                                        onClicked: Vpn.brbRun(["update", group.modelData.sub.id])
                                        StyledToolTip { text: Translation.tr("Update this subscription") }
                                    }
                                    IconToolbarButton {
                                        visible: group.modelData.sub !== null
                                        text: "delete"
                                        iconSize: 18
                                        implicitWidth: 32
                                        implicitHeight: 32
                                        onClicked: { card.forceActiveFocus(); Vpn.brbRun(["remove", group.modelData.sub.id]) }
                                        StyledToolTip { text: Translation.tr("Remove the subscription and its servers") }
                                    }
                                }

                                Repeater {
                                    model: group.modelData.nodes
                                    delegate: RippleButton {
                                        id: row
                                        required property var modelData
                                        readonly property bool chosen: root.brb?.selected === row.modelData.id
                                        readonly property bool inUse: root.brb?.running === true && root.brb?.current === row.modelData.id
                                        readonly property bool usable: !row.modelData.error
                                        readonly property bool removable: row.modelData.sub === "" && row.buttonHovered
                                        readonly property bool navFocused: card.navIndex > 0 && card.flatIds[card.navIndex] === row.modelData.id
                                        Layout.fillWidth: true
                                        implicitHeight: 40
                                        opacity: row.usable ? 1 : 0.5
                                        buttonRadius: Appearance.rounding.small
                                        colBackground: row.chosen ? Appearance.colors.colSecondaryContainer
                                            : row.navFocused ? Appearance.colors.colLayer1Hover : "transparent"
                                        colBackgroundHover: row.chosen ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colLayer1Hover
                                        onClicked: if (row.usable) Vpn.brbRun(["select", row.modelData.id])
                                        StyledToolTip { text: row.modelData.error ?? "" }
                                        contentItem: RowLayout {
                                            anchors { fill: parent; leftMargin: card.inset; rightMargin: row.removable ? 6 : card.inset }
                                            spacing: 12
                                            Rectangle {
                                                implicitWidth: card.kindWidth
                                                implicitHeight: 20
                                                radius: Appearance.rounding.full
                                                color: row.modelData.kind === "hysteria2" ? Appearance.colors.colPrimaryContainer : Appearance.colors.colLayer2
                                                StyledText {
                                                    anchors.centerIn: parent
                                                    text: root.kindLabel(row.modelData.kind)
                                                    font.pixelSize: Appearance.font.pixelSize.smallest
                                                    font.weight: Font.Bold
                                                    color: row.modelData.kind === "hysteria2" ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnLayer2
                                                }
                                            }
                                            StyledText {
                                                Layout.fillWidth: true
                                                text: row.modelData.name
                                                elide: Text.ElideRight
                                                color: row.chosen ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer0
                                            }
                                            Rectangle {
                                                visible: row.inUse
                                                implicitWidth: 8
                                                implicitHeight: 8
                                                radius: 4
                                                color: Appearance.colors.colPrimary
                                            }
                                            StyledText {
                                                visible: row.usable && row.modelData.delay !== 0 && !row.removable
                                                text: row.modelData.delay < 0 ? Translation.tr("no answer") : row.modelData.delay + " ms"
                                                font.pixelSize: Appearance.font.pixelSize.smaller
                                                font.features: ({ "tnum": 1 })
                                                color: root.delayColor(row.modelData.delay)
                                            }
                                            IconToolbarButton {
                                                visible: row.removable
                                                text: "close"
                                                iconSize: 18
                                                implicitWidth: 28
                                                implicitHeight: 28
                                                onClicked: { card.forceActiveFocus(); Vpn.brbRun(["remove", row.modelData.id]) }
                                                StyledToolTip { text: Translation.tr("Remove this server") }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // ------------------------------------------------ nothing yet
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 8
                    Layout.bottomMargin: 4
                    visible: !Vpn.brbHasServers
                    spacing: 8
                    MaterialSymbol {
                        Layout.alignment: Qt.AlignHCenter
                        text: "travel_explore"
                        iconSize: 40
                        color: Appearance.colors.colSubtext
                    }
                    StyledText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: Translation.tr("Paste a subscription address or server links below")
                        color: Appearance.colors.colSubtext
                    }
                    RippleButtonWithIcon {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: 4
                        materialIcon: "content_paste"
                        mainText: Translation.tr("Paste from clipboard")
                        enabled: !Vpn.adding
                        onClicked: {
                            card.forceActiveFocus()
                            const clip = (Quickshell.clipboardText ?? "").trim()
                            if (clip.length > 0) Vpn.brbAdd(clip)
                            else Vpn.lastError = Translation.tr("Clipboard is empty")
                        }
                    }
                }

                // ------------------------------------------------ paste, add and measure, on one line
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 44
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colLayer2
                        border.width: field.activeFocus ? 2 : 0
                        border.color: Appearance.colors.colPrimary
                        RowLayout {
                            anchors { fill: parent; leftMargin: card.inset; rightMargin: 16 }
                            spacing: 10
                            MaterialSymbol {
                                text: "link"
                                iconSize: Appearance.font.pixelSize.larger
                                color: Appearance.colors.colSubtext
                            }
                            StyledTextInput {
                                id: field
                                Layout.fillWidth: true
                                clip: true
                                color: Appearance.colors.colOnLayer2
                                font.pixelSize: Appearance.font.pixelSize.small
                                onAccepted: add.clicked()
                                StyledText {
                                    anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                                    visible: field.text.length === 0
                                    elide: Text.ElideRight
                                    text: Translation.tr("Subscription or server links")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }
                    RippleButton {
                        id: add
                        implicitWidth: 44
                        implicitHeight: 44
                        buttonRadius: Appearance.rounding.full
                        enabled: field.text.trim().length > 0 && !Vpn.adding
                        colBackground: enabled ? Appearance.colors.colPrimary : Appearance.colors.colLayer2
                        colBackgroundHover: enabled ? Appearance.colors.colPrimaryHover : Appearance.colors.colLayer2
                        onClicked: { if (!enabled) return; Vpn.brbAdd(field.text); field.text = "" }
                        contentItem: Item {
                            MaterialLoadingIndicator {
                                anchors.centerIn: parent
                                visible: Vpn.adding
                                loading: visible
                                implicitSize: 24
                            }
                            MaterialSymbol {
                                anchors.centerIn: parent
                                visible: !Vpn.adding
                                text: "add"
                                iconSize: Appearance.font.pixelSize.huge
                                color: add.enabled ? Appearance.colors.colOnPrimary : Appearance.colors.colSubtext
                            }
                        }
                        StyledToolTip { text: Translation.tr("Add") }
                    }
                    RippleButton {
                        id: ping
                        readonly property bool testing: root.brb?.testing === true
                        visible: Vpn.brbHasServers
                        implicitWidth: 44
                        implicitHeight: 44
                        buttonRadius: Appearance.rounding.full
                        enabled: !testing && root.brb?.service !== false
                        colBackground: Appearance.colors.colSecondaryContainer
                        colBackgroundHover: Appearance.colors.colSecondaryContainerHover
                        onClicked: { if (enabled) Vpn.brbTest() }
                        contentItem: Item {
                            MaterialLoadingIndicator {
                                anchors.centerIn: parent
                                visible: ping.testing
                                loading: visible
                                implicitSize: 24
                            }
                            MaterialSymbol {
                                anchors.centerIn: parent
                                visible: !ping.testing
                                text: "speed"
                                iconSize: Appearance.font.pixelSize.huge
                                color: Appearance.colors.colOnSecondaryContainer
                            }
                        }
                        StyledToolTip { text: ping.testing ? Translation.tr("Testing…") : Translation.tr("Test speed") }
                    }
                }

                // ------------------------------------------------ what happened
                StyledText {
                    id: message
                    Layout.fillWidth: true
                    Layout.leftMargin: card.inset
                    Layout.rightMargin: card.inset
                    visible: text.length > 0
                    text: Vpn.lastError || (Vpn.blocked ? root.brb.error : Vpn.brbMessage)
                    wrapMode: Text.WordWrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Vpn.lastError || Vpn.blocked ? Appearance.colors.colError : Appearance.colors.colSubtext
                }
            }
        }
    }
}
