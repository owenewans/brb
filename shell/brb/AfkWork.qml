pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Layouts

/**
 * What afk did between the question and the answer. Running, it shows the last
 * steps live; finished, it folds into one line that opens on click.
 */
Rectangle {
    id: root
    required property var entry

    readonly property var kids: root.entry?.kids ?? []
    readonly property bool live: !(root.entry?.done ?? true)
    readonly property int commands: root.kids.filter(k => k.kind === "bash").length
    property bool open: false
    readonly property int firstShown: root.open ? 0 : root.live ? Math.max(0, root.kids.length - 4) : root.kids.length
    property real clock: 0

    implicitHeight: column.implicitHeight
    radius: Appearance.rounding.normal
    color: Appearance.angelEverywhere ? Appearance.angel.colGlassCard
        : Appearance.auroraEverywhere ? Appearance.aurora.colSubSurface : Appearance.colors.colLayer2
    clip: true

    Behavior on implicitHeight {
        enabled: Appearance.animationsEnabled
        NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve }
    }

    Timer {
        interval: 1000
        repeat: true
        triggeredOnStart: true
        running: root.live && root.visible
        onTriggered: root.clock = (Date.now() - root.entry.start) / 1000
    }

    ColumnLayout {
        id: column
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: 0

        MouseArea {
            id: header
            Layout.fillWidth: true
            implicitHeight: 38
            hoverEnabled: true
            enabled: root.kids.length > 0
            cursorShape: Qt.PointingHandCursor
            onClicked: root.open = !root.open

            Rectangle {
                anchors.fill: parent
                radius: root.radius
                color: header.containsMouse ? Appearance.colLayer2Hover : ColorUtils.transparentize(Appearance.colLayer2Hover, 1)
                Behavior on color { ColorAnimation { duration: Appearance.animation.elementMoveFast.duration } }
            }
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 12
                spacing: 8

                Item {
                    implicitWidth: 22
                    implicitHeight: 22
                    MaterialLoadingIndicator {
                        anchors.centerIn: parent
                        visible: root.live
                        loading: root.live
                        implicitSize: 22
                    }
                    MaterialSymbol {
                        anchors.centerIn: parent
                        visible: !root.live
                        text: root.commands > 0 ? "bolt" : "neurology"
                        iconSize: Appearance.font.pixelSize.larger
                        color: Appearance.colSecondaryActionIcon
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: root.live ? Appearance.colors.colOnLayer2 : Appearance.colMetadataText
                    text: {
                        const last = root.kids[root.kids.length - 1]
                        if (root.live) {
                            if (last?.kind === "bash" && last.out === null) return Translation.tr("Running")
                            return Afk.answering ? Translation.tr("Answering") : Translation.tr("Thinking")
                        }
                        const time = Afk.span(root.entry?.secs ?? 0)
                        const worked = root.commands > 0 ? Translation.tr("Worked for %1") : Translation.tr("Thought for %1")
                        return worked.arg(time)
                    }
                }
                StyledText {
                    visible: text.length > 0
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    font.features: ({ "tnum": 1 })
                    color: Appearance.colMetadataText
                    text: root.live ? Afk.span(root.clock)
                        : root.commands === 1 ? Translation.tr("1 command")
                        : root.commands > 1 ? Translation.tr("%1 commands").arg(root.commands) : ""
                }
                MaterialSymbol {
                    visible: root.kids.length > 0
                    text: "keyboard_arrow_down"
                    iconSize: Appearance.font.pixelSize.normal
                    color: Appearance.colMetadataText
                    rotation: root.open ? 180 : 0
                    Behavior on rotation {
                        enabled: Appearance.animationsEnabled
                        NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve }
                    }
                }
            }
        }

        ColumnLayout {
            visible: rows.count > 0
            Layout.fillWidth: true
            Layout.leftMargin: 8
            Layout.rightMargin: 8
            Layout.bottomMargin: 8
            spacing: 2

            Repeater {
                id: rows
                model: root.kids.length - root.firstShown
                delegate: Step {}
            }
        }
    }

    component Step: Rectangle {
        id: step
        required property int index
        readonly property var kid: root.kids[root.firstShown + index] ?? ({})
        readonly property bool bash: kid.kind === "bash"
        readonly property bool waiting: bash && kid.out === null && root.live
        property bool unfolded: false

        Layout.fillWidth: true
        implicitHeight: stepColumn.implicitHeight + 10
        topLeftRadius: index === 0 ? Appearance.rounding.small : Appearance.rounding.unsharpenmore
        topRightRadius: topLeftRadius
        bottomLeftRadius: index === rows.count - 1 ? Appearance.rounding.small : Appearance.rounding.unsharpenmore
        bottomRightRadius: bottomLeftRadius
        color: !step.bash ? "transparent"
            : stepMouse.containsMouse ? Appearance.colors.colLayer3Hover : Appearance.colors.colLayer3
        Behavior on color { ColorAnimation { duration: Appearance.animation.elementMoveFast.duration } }

        MouseArea {
            id: stepMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: step.unfolded = !step.unfolded
        }

        ColumnLayout {
            id: stepColumn
            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 8; rightMargin: 8 }
            spacing: 6

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                MaterialSymbol {
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: 1
                    text: step.kid.kind === "think" ? "neurology" : step.kid.kind === "narr" ? "notes" : "terminal"
                    iconSize: Appearance.font.pixelSize.normal
                    color: step.waiting ? Appearance.colors.colPrimary : Appearance.colSecondaryActionIcon
                    SequentialAnimation on opacity {
                        running: step.waiting && step.visible && Appearance.animationsEnabled
                        loops: Animation.Infinite
                        onRunningChanged: if (!running) parent.opacity = 1
                        NumberAnimation { to: 0.35; duration: 700; easing.type: Easing.InOutSine }
                        NumberAnimation { to: 1; duration: 700; easing.type: Easing.InOutSine }
                    }
                }
                StyledText {
                    // unfolded, what the model wrote reads as markdown, below
                    visible: step.bash || !step.unfolded
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    textFormat: Text.PlainText
                    font.family: step.bash ? Appearance.font.family.monospace : Appearance.font.family.main
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    font.italic: step.kid.kind === "think"
                    color: step.bash ? Appearance.colors.colOnLayer2 : Appearance.colMetadataText
                    wrapMode: step.unfolded ? Text.Wrap : Text.NoWrap
                    elide: step.unfolded ? Text.ElideNone : Text.ElideRight
                    text: {
                        const t = (step.kid.text ?? "").trim()
                        if (step.unfolded) return t
                        if (step.bash) return Afk.brief(t)
                        // Live thinking reads from its newest line.
                        const lines = Afk.plain(t).split("\n").filter(l => l.trim())
                        return (root.live ? lines[lines.length - 1] : lines[0]) ?? ""
                    }
                }
                AfkMarkdown {
                    visible: !step.bash && step.unfolded
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    text: visible ? (step.kid.text ?? "").trim() : ""
                    done: !root.live
                    thinking: step.kid.kind === "think"
                }
            }

            Loader {
                Layout.fillWidth: true
                active: step.unfolded && step.bash && (step.kid.out ?? "") !== ""
                visible: active
                sourceComponent: Rectangle {
                    implicitHeight: Math.min(220, output.implicitHeight + 16)
                    radius: Appearance.rounding.verysmall
                    color: Appearance.colors.colLayer1
                    clip: true
                    StyledFlickable {
                        id: outputFlick
                        anchors.fill: parent
                        anchors.margins: 8
                        contentHeight: output.implicitHeight
                        contentWidth: width
                        Component.onCompleted: contentY = Math.max(0, output.implicitHeight - 204)
                        StyledText {
                            id: output
                            width: outputFlick.width
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAnywhere
                            font.family: Appearance.font.family.monospace
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colMetadataText
                            text: {
                                const out = step.kid.out ?? ""
                                return out.length > 12000 ? "…" + out.slice(-12000) : out
                            }
                        }
                    }
                }
            }
        }
    }
}
