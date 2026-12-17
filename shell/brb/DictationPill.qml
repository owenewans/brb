pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

/** The plate at the bottom of the screen while somebody dictates: the voice as it comes in, then the wait, then gone. */
Scope {
    id: root
    readonly property bool open: Dictation.phase !== "idle"
    property bool alive: false
    onOpenChanged: {
        if (root.open) {
            linger.stop()
            root.alive = true
        } else linger.restart()
    }
    Timer { id: linger; interval: 320; onTriggered: root.alive = false }

    LazyLoader {
        active: root.alive
        PanelWindow {
            id: window
            screen: Quickshell.screens.find(s => s.name === NiriService.currentOutput) ?? Quickshell.screens[0]
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "quickshell:dictation"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            anchors.bottom: true
            implicitWidth: 560
            implicitHeight: 150
            mask: Region { item: plate }

            property bool shown: false
            Component.onCompleted: Qt.callLater(() => window.shown = Qt.binding(() => root.open))

            StyledRectangularShadow { target: plate; opacity: plate.opacity }
            Rectangle {
                id: plate
                readonly property bool listening: Dictation.phase === "listening"
                anchors.horizontalCenter: parent.horizontalCenter
                y: window.shown ? parent.height - height - 48 : parent.height - height - 12
                width: row.implicitWidth + 20
                height: 60
                radius: height / 2
                color: Appearance.colors.colLayer0
                border.width: 1
                border.color: Appearance.colors.colLayer0Border
                opacity: window.shown ? 1 : 0
                scale: window.shown ? 1 : 0.86
                clip: true

                Behavior on y { NumberAnimation { duration: 320; easing.type: Easing.OutBack; easing.overshoot: 1.2 } }
                Behavior on scale { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                Behavior on opacity { NumberAnimation { duration: 160 } }
                Behavior on width { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: plate.listening ? Dictation.stop() : Dictation.cancel()
                }

                RowLayout {
                    id: row
                    anchors.centerIn: parent
                    height: 40
                    spacing: 14

                    // The face breathes with the voice.
                    Item {
                        implicitWidth: 40
                        implicitHeight: 40
                        MaterialShape {
                            id: face
                            readonly property real voice: plate.listening ? (Dictation.levels[Dictation.bars - 1] ?? 0) : 0
                            anchors.centerIn: parent
                            implicitSize: 40
                            shape: Dictation.phase === "failed" ? MaterialShape.Shape.Circle
                                : Dictation.phase === "done" ? MaterialShape.Shape.Clover4Leaf
                                : plate.listening ? MaterialShape.Shape.Cookie9Sided : MaterialShape.Shape.SoftBurst
                            color: Dictation.phase === "failed" ? Appearance.colors.colErrorContainer : Appearance.colors.colPrimary
                            scale: 0.84 + 0.2 * voice
                            Behavior on scale { NumberAnimation { duration: 90 } }
                            RotationAnimation on rotation {
                                running: Dictation.active && Appearance.animationsEnabled
                                from: 0; to: 360
                                duration: plate.listening ? 12000 : 2200
                                loops: Animation.Infinite
                            }
                        }
                        MaterialSymbol {
                            anchors.centerIn: parent
                            iconSize: 22
                            fill: 1
                            text: Dictation.phase === "failed" ? "mic_off" : Dictation.phase === "done" ? "check" : plate.listening ? "mic" : "graphic_eq"
                            color: Dictation.phase === "failed" ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnPrimary
                        }
                    }

                    Row {
                        id: wave
                        visible: plate.listening || Dictation.phase === "reading"
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 3
                        Repeater {
                            model: Dictation.bars
                            Rectangle {
                                id: bar
                                required property int index
                                readonly property real level: Dictation.levels[index] ?? 0
                                property real sweep: 0
                                anchors.verticalCenter: parent?.verticalCenter
                                width: 3
                                radius: 1.5
                                height: Math.max(3, plate.listening ? 34 * bar.level : 4 + 14 * bar.sweep)
                                color: Appearance.colors.colOnLayer0
                                opacity: plate.listening ? 0.35 + 0.65 * (bar.index + 1) / Dictation.bars : 0.35 + 0.65 * bar.sweep
                                Behavior on height { enabled: plate.listening; NumberAnimation { duration: 70 } }
                                SequentialAnimation on sweep {
                                    running: Dictation.phase === "reading"
                                    loops: Animation.Infinite
                                    PauseAnimation { duration: bar.index * 22 }
                                    NumberAnimation { to: 1; duration: 260; easing.type: Easing.OutCubic }
                                    NumberAnimation { to: 0; duration: 420; easing.type: Easing.InOutCubic }
                                    PauseAnimation { duration: (Dictation.bars - bar.index) * 22 }
                                }
                            }
                        }
                    }

                    StyledText {
                        Layout.rightMargin: plate.listening ? 0 : 12
                        Layout.maximumWidth: 420
                        visible: text.length > 0
                        elide: Text.ElideRight
                        font.pixelSize: Appearance.font.pixelSize.normal
                        font.features: ({ "tnum": 1 })
                        color: Appearance.colors.colOnLayer0
                        text: plate.listening ? (Dictation.to ? Dictation.to + "  " : "") + Math.floor(Dictation.seconds / 60) + ":" + String(Dictation.seconds % 60).padStart(2, "0")
                            : Dictation.phase === "reading" ? Translation.tr("Writing it down")
                            : Dictation.phase === "done" && !Dictation.message ? Translation.tr("Done") : Dictation.message
                    }

                    RippleButton {
                        visible: plate.listening
                        implicitWidth: 36
                        implicitHeight: 36
                        buttonRadius: 18
                        colBackgroundHover: Appearance.colors.colLayer1Hover
                        onClicked: Dictation.cancel()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            iconSize: 20
                            text: "close"
                            color: Appearance.colors.colSubtext
                        }
                    }
                }
            }
        }
    }
}
