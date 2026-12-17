pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

/**
 * Ambient Answer Peek card: anchored under the bar's afk moon whenever a background
 * afk turn finishes while the sidebar is closed. Pauses auto-dismiss while hovered.
 */
LazyLoader {
    id: root
    active: Afk.peekData !== null && !GlobalStates.sidebarLeftOpen && !GlobalStates.afkSpotlightOpen && !GlobalStates.afkTransformOpen

    component: PanelWindow {
        id: win
        screen: GlobalStates.focusedScreen
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; left: true }
        margins { top: Appearance.sizes.barHeight + 8; left: 16 }
        implicitWidth: card.width + 16
        implicitHeight: card.height + 16
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:brb-afk-peek"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        property bool copied: false

        Timer {
            id: autoHide
            interval: 7000
            running: !hoverArea.containsMouse
            onTriggered: Afk.dismissPeek()
        }
        Timer {
            id: copiedReset
            interval: 1200
            onTriggered: win.copied = false
        }

        StyledRectangularShadow { target: card; radius: card.radius }

        Rectangle {
            id: card
            x: 8
            y: 4
            width: 376
            height: col.implicitHeight + 24
            radius: Appearance.rounding.large
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border ?? "transparent"

            opacity: 0
            scale: 0.95
            transformOrigin: Item.TopLeft
            Component.onCompleted: { opacity = 1; scale = 1 }
            Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }
            Behavior on scale { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve } }

            MouseArea {
                id: hoverArea
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
            }

            ColumnLayout {
                id: col
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    AfkLogo {
                        cell: 2
                        alive: false
                        color: Appearance.colors.colPrimary
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: Afk.peekData?.title ?? "afk"
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnLayer0
                    }
                    StyledText {
                        visible: (Afk.peekData?.secs ?? 0) > 0
                        text: Afk.span(Afk.peekData?.secs ?? 0)
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        color: Appearance.colors.colSubtext
                    }
                    IconToolbarButton {
                        text: "close"
                        iconSize: 16
                        implicitWidth: 24
                        implicitHeight: 24
                        onClicked: Afk.dismissPeek()
                    }
                }

                StyledText {
                    visible: (Afk.peekData?.preview ?? "").length > 0
                    Layout.fillWidth: true
                    text: Afk.peekData?.preview ?? ""
                    textFormat: Text.PlainText
                    wrapMode: Text.WordWrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: Appearance.colors.colOnLayer1
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    Item { Layout.fillWidth: true }
                    RippleButtonWithIcon {
                        visible: (Afk.peekData?.fullText ?? "").length > 0
                        materialIcon: win.copied ? "check" : "content_copy"
                        mainText: win.copied ? Translation.tr("Copied") : Translation.tr("Copy")
                        onClicked: {
                            Quickshell.clipboardText = Afk.peekData.fullText
                            win.copied = true
                            copiedReset.restart()
                            Audio.playEvent("select")
                        }
                    }
                    RippleButtonWithIcon {
                        materialIcon: "open_in_new"
                        mainText: Translation.tr("Open")
                        onClicked: {
                            const sid = Afk.peekData?.sid ?? ""
                            Afk.dismissPeek()
                            if (sid && sid !== Afk.sid) Afk.openSession(sid)
                            Afk.reveal()
                        }
                    }
                }
            }
        }
    }
}
