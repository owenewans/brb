pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts
import Quickshell

/**
 * afk in the bar: the moon. Still when there is nothing to say, breathing with
 * "Working" next to it while a turn goes on, and a lit chip when an
 * answer waits. Hovering while sessions are busy/unseen shows a live session
 * popover; click opens the panel, right click opens Quick Ask, middle click stops.
 */
MouseArea {
    id: root

    property real maximumTextWidth: 220
    property real chipHeight: 28
    property color restColor: Appearance.colors.colPrimary
    property color restFill: ColorUtils.transparentize(Appearance.colors.colLayer1Hover, 1)
    property color restFillHover: Appearance.colors.colLayer1Hover
    readonly property bool working: Afk.phase === "working"
    readonly property bool done: Afk.phase === "done"
    readonly property var notableSessions: {
        const list = []
        const seen = new Set()
        for (const s of Afk.busySessions) { seen.add(s.id); list.push({ session: s, state: "working" }) }
        for (const s of Afk.unseenSessions) { if (!seen.has(s.id)) list.push({ session: s, state: "done" }) }
        return list
    }
    // what afk is doing, in a word: the commands themselves are in the panel
    readonly property string label: {
        const count = n => n > 1 ? ` · ${n}` : ""
        if (root.done) return Translation.tr("Ready") + count(Afk.unseenSessions.length)
        if (root.working) return Translation.tr("Working") + count(Afk.busySessions.length)
        return ""
    }

    property bool popoverOpen: false
    onContainsMouseChanged: {
        if (containsMouse && root.notableSessions.length > 0 && !GlobalStates.sidebarLeftOpen) {
            popoverCloseTimer.stop()
            root.popoverOpen = true
        } else {
            popoverCloseTimer.restart()
        }
    }
    Timer {
        id: popoverCloseTimer
        interval: 260
        onTriggered: if (!root.containsMouse) root.popoverOpen = false
    }

    implicitWidth: chip.width
    implicitHeight: 32
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: mouse => {
        root.popoverOpen = false
        Afk.dismissPeek()
        if (mouse.button === Qt.MiddleButton) return Afk.stop()
        if (mouse.button === Qt.RightButton) {
            return Afk.quick()
        }
        if (GlobalStates.sidebarLeftOpen && Afk.watching) {
            GlobalStates.sidebarLeftOpen = false
            return
        }
        const waiting = Afk.unseenSessions[0]
        if (waiting && waiting.id !== Afk.sid) Afk.openSession(waiting.id)
        Afk.reveal()
    }

    Rectangle {
        id: chip
        anchors.centerIn: parent
        width: Math.max(height, row.implicitWidth + (root.label ? 20 : 14))
        height: root.chipHeight
        radius: height / 2
        scale: root.pressed ? 0.95 : 1
        color: root.done ? Appearance.colors.colPrimary
            : root.working ? Appearance.colors.colSecondaryContainer
            : root.containsMouse ? root.restFillHover : root.restFill
        Behavior on color { enabled: Appearance.animationsEnabled; ColorAnimation { duration: Appearance.animation.elementMoveFast.duration } }
        Behavior on scale { enabled: Appearance.animationsEnabled; NumberAnimation { duration: 120 } }
        Behavior on width {
            enabled: Appearance.animationsEnabled
            NumberAnimation { duration: Appearance.animation.elementResize.duration; easing.type: Appearance.animation.elementResize.type; easing.bezierCurve: Appearance.animation.elementResize.bezierCurve }
        }
        clip: true

        RowLayout {
            id: row
            anchors.verticalCenter: parent.verticalCenter
            x: root.label ? 10 : (chip.width - implicitWidth) / 2
            spacing: 8
            readonly property color ink: root.done ? Appearance.colors.colOnPrimary
                : root.working ? Appearance.colors.colOnSecondaryContainer : root.restColor
            AfkLogo {
                cell: 2
                alive: root.working
                color: root.working ? Appearance.colors.colPrimary : row.ink
            }
            StyledText {
                visible: root.label !== ""
                Layout.maximumWidth: root.maximumTextWidth
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: root.label
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: row.ink
            }
            MaterialSymbol {
                visible: root.done
                text: "check"
                iconSize: Appearance.font.pixelSize.normal
                color: row.ink
            }
        }
    }

    Loader {
        active: root.popoverOpen && root.notableSessions.length > 0
        sourceComponent: PopupWindow {
            visible: true
            color: "transparent"
            anchor {
                window: root.QsWindow.window
                item: root
                edges: (Config.options?.material?.bar?.bottom ?? false) ? Edges.Top : Edges.Bottom
                gravity: (Config.options?.material?.bar?.bottom ?? false) ? Edges.Top : Edges.Bottom
            }
            implicitWidth: popCard.width + 16
            implicitHeight: popCard.height + 16

            Rectangle {
                id: popCard
                anchors.centerIn: parent
                width: 300
                height: popCol.implicitHeight + 16
                radius: Appearance.rounding.normal
                color: Appearance.colors.colLayer0
                border.width: 1
                border.color: Appearance.colors.colLayer0Border ?? "transparent"

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                    onContainsMouseChanged: {
                        if (containsMouse) popoverCloseTimer.stop()
                        else popoverCloseTimer.restart()
                    }
                }

                ColumnLayout {
                    id: popCol
                    anchors { left: parent.left; right: parent.right; top: parent.top; margins: 8 }
                    spacing: 4

                    Repeater {
                        model: root.notableSessions
                        delegate: RippleButton {
                            id: sRow
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 38
                            buttonRadius: Appearance.rounding.small
                            colBackground: "transparent"
                            colBackgroundHover: Appearance.colors.colLayer1Hover
                            onClicked: {
                                root.popoverOpen = false
                                Afk.dismissPeek()
                                Afk.openSession(sRow.modelData.session.id)
                                Afk.reveal()
                            }
                            contentItem: RowLayout {
                                anchors { fill: parent; leftMargin: 8; rightMargin: 6 }
                                spacing: 8
                                Rectangle {
                                    implicitWidth: 8
                                    implicitHeight: 8
                                    radius: 4
                                    color: sRow.modelData.state === "working" ? Appearance.colors.colTertiary : Appearance.colors.colPrimary
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    text: Afk.nameFor(sRow.modelData.session)
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    color: Appearance.colors.colOnLayer0
                                }
                                StyledText {
                                    text: sRow.modelData.state === "working" ? Translation.tr("running") : Translation.tr("ready")
                                    font.pixelSize: Appearance.font.pixelSize.smallest
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    StyledToolTip {
        extraVisibleCondition: false
        alternativeVisibleCondition: root.containsMouse && !root.popoverOpen
        text: root.done ? Translation.tr("An answer is waiting")
            : root.working ? Translation.tr("Working · middle click stops")
            : Translation.tr("Ask afk · right click for quick ask")
    }
}
