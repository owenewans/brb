import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts

/**
 * afk in the bar: the moon. Still when there is nothing to say, breathing with
 * the running command next to it while a turn goes on, and a lit chip when an
 * answer waits. Click opens the panel, right click starts a new session,
 * middle click stops the turn.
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
    readonly property string label: {
        if (root.done) return Afk.nameFor(Afk.unseenSessions[0])
        if (!root.working) return ""
        if (Afk.running && Afk.activity) return Afk.activity
        return Afk.nameFor(Afk.busySessions[0])
    }

    implicitWidth: chip.width
    implicitHeight: 32
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: mouse => {
        if (mouse.button === Qt.MiddleButton) return Afk.stop()
        if (mouse.button === Qt.RightButton) {
            Afk.newSession()
            return Afk.reveal()
        }
        if (GlobalStates.sidebarLeftOpen && Afk.watching) {
            GlobalStates.sidebarLeftOpen = false
            return
        }
        const waiting = Afk.unseenSessions[0] ?? Afk.busySessions[0]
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

    StyledToolTip {
        extraVisibleCondition: false
        alternativeVisibleCondition: root.containsMouse
        text: root.done ? Translation.tr("An answer is waiting")
            : root.working ? Translation.tr("Working · middle click stops") : Translation.tr("Ask afk")
    }
}
