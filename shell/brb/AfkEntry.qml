pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.sidebarLeft.aiChat
import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import Quickshell

/** One thing in the conversation: a question, the work, the answer, a note. */
Item {
    id: root
    required property var entry
    readonly property string kind: root.entry?.kind ?? ""

    width: ListView.view?.width ?? 0
    implicitHeight: body.item?.implicitHeight ?? 0
    height: implicitHeight

    Loader {
        id: body
        anchors { left: parent.left; right: parent.right }
        sourceComponent: root.kind === "user" ? userComponent
            : root.kind === "work" ? workComponent
            : root.kind === "assistant" ? answerComponent
            : root.kind === "error" ? errorComponent : noteComponent
    }

    // A fresh entry rises into place, once.
    property real rise: 0
    transform: Translate { y: root.rise }
    Component.onCompleted: if (Appearance.animationsEnabled && Date.now() - (root.entry?.at || root.entry?.start || 0) < 600) riseIn.start()
    ParallelAnimation {
        id: riseIn
        NumberAnimation { target: root; property: "rise"; from: 16; to: 0; duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve }
        NumberAnimation { target: root; property: "opacity"; from: 0; to: 1; duration: Appearance.animation.elementMoveFast.duration }
    }

    Component {
        id: workComponent
        Item {
            readonly property bool empty: root.entry.done && root.entry.kids.length === 0
            implicitHeight: empty ? 0 : work.implicitHeight
            visible: !empty
            AfkWork {
                id: work
                anchors { left: parent.left; right: parent.right }
                entry: root.entry
            }
        }
    }

    Component {
        id: userComponent
        ColumnLayout {
            id: user
            readonly property var parsed: Afk.splitContext(root.entry.text)
            property bool unfolded: false
            spacing: 4

            Repeater {
                model: root.entry.files ?? []
                delegate: Loader {
                    id: fileLoader
                    required property string modelData
                    readonly property bool image: /\.(png|jpe?g|webp|gif|avif)$/i.test(modelData)
                    Layout.alignment: Qt.AlignRight
                    Layout.maximumWidth: root.width * 0.85
                    sourceComponent: image ? pictureComponent : fileComponent
                    Component {
                        id: pictureComponent
                        Item {
                            implicitWidth: picture.width
                            implicitHeight: picture.height
                        Image {
                            id: picture
                            source: "file://" + fileLoader.modelData.split("/").map(encodeURIComponent).join("/")
                            asynchronous: true
                            fillMode: Image.PreserveAspectFit
                            sourceSize.width: 640
                            readonly property real ratio: implicitWidth > 0 ? implicitHeight / implicitWidth : 0.6
                            width: Math.min(root.width * 0.85, implicitWidth || 200, 200 / ratio)
                            height: width * ratio
                            layer.enabled: true
                            layer.effect: OpacityMask {
                                maskSource: Rectangle { width: picture.width; height: picture.height; radius: Appearance.rounding.normal }
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: Qt.openUrlExternally(picture.source)
                            }
                        }
                        }
                    }
                    Component {
                        id: fileComponent
                        Tag { icon: "draft"; label: fileLoader.modelData.split("/").pop() }
                    }
                }
            }

            Rectangle {
                visible: user.parsed.text.length > 0
                Layout.alignment: Qt.AlignRight
                Layout.preferredWidth: Math.min(root.width * 0.85, question.implicitWidth + 28)
                implicitHeight: question.implicitHeight + 18
                radius: Appearance.rounding.normal
                bottomRightRadius: Appearance.rounding.unsharpenmore
                color: Appearance.colors.colPrimaryContainer
                TextEdit {
                    id: question
                    anchors { fill: parent; leftMargin: 14; rightMargin: 14; topMargin: 9; bottomMargin: 9 }
                    readOnly: true
                    selectByMouse: true
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    renderType: Text.NativeRendering
                    font.family: Appearance.font.family.reading
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: Appearance.colors.colOnPrimaryContainer
                    selectionColor: Appearance.colors.colPrimary
                    selectedTextColor: Appearance.colors.colOnPrimary
                    text: user.parsed.text
                }
            }

            MouseArea {
                visible: user.parsed.from.length > 0
                Layout.alignment: Qt.AlignRight
                Layout.maximumWidth: root.width * 0.85
                implicitWidth: source.implicitWidth
                implicitHeight: source.implicitHeight
                enabled: user.parsed.selection.length > 0
                cursorShape: Qt.PointingHandCursor
                onClicked: user.unfolded = !user.unfolded
                Tag {
                    id: source
                    width: parent.width
                    icon: user.parsed.selection ? "format_quote" : "web_asset"
                    label: user.parsed.from
                }
            }
            Rectangle {
                visible: user.unfolded
                Layout.fillWidth: true
                implicitHeight: Math.min(260, quote.implicitHeight + 20)
                radius: Appearance.rounding.small
                color: Appearance.colors.colLayer2
                clip: true
                StyledText {
                    id: quote
                    anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    font.family: Appearance.font.family.monospace
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colMetadataText
                    text: user.parsed.selection.slice(0, 4000)
                }
            }
        }
    }

    Component {
        id: answerComponent
        MouseArea {
            id: answer
            // A fence that is still being written would show its language as code.
            readonly property var blocks: StringUtils.splitMarkdownBlocks(root.entry.done ? root.entry.text
                : root.entry.text.replace(/\n`{1,3}[\w+-]*$/, ""))
            implicitHeight: answerColumn.implicitHeight
            hoverEnabled: true
            acceptedButtons: Qt.NoButton

            ColumnLayout {
                id: answerColumn
                anchors { left: parent.left; right: parent.right; leftMargin: 4; rightMargin: 4 }
                spacing: 4

                Repeater {
                    model: answer.blocks.length
                    delegate: Loader {
                        id: block
                        required property int index
                        readonly property var part: answer.blocks[index] ?? ({})
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        sourceComponent: part.type === "code" ? codeComponent : textComponent
                        Component {
                            id: codeComponent
                            MessageCodeBlock {
                                enableMouseSelection: true
                                segmentContent: (block.part.content ?? "").replace(/\n+$/, "")
                                segmentLang: block.part.lang || "txt"
                                messageData: root.entry
                            }
                        }
                        Component {
                            id: textComponent
                            MessageTextBlock {
                                enableMouseSelection: true
                                segmentContent: block.part.content ?? ""
                                messageData: root.entry
                                done: root.entry.done
                                forceDisableChunkSplitting: true
                            }
                        }
                    }
                }

                RowLayout {
                    visible: root.entry.done
                    opacity: answer.containsMouse ? 1 : 0.55
                    spacing: 2
                    Behavior on opacity { NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }
                    AiMessageControlButton {
                        id: copyButton
                        buttonIcon: activated ? "check" : "content_copy"
                        onClicked: {
                            Quickshell.clipboardText = root.entry.text
                            copyButton.activated = true
                            copyTimer.restart()
                        }
                        Timer { id: copyTimer; interval: 1500; onTriggered: copyButton.activated = false }
                        StyledToolTip { text: Translation.tr("Copy") }
                    }
                    StyledText {
                        Layout.leftMargin: 4
                        visible: root.entry.at > 0
                        text: Qt.formatDateTime(new Date(root.entry.at), Date.now() - root.entry.at < 86400000 ? "hh:mm" : "d MMM, hh:mm")
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        color: Appearance.colMetadataText
                    }
                }
            }
        }
    }

    Component {
        id: errorComponent
        Rectangle {
            implicitHeight: errorRow.implicitHeight + 18
            radius: Appearance.rounding.normal
            color: Appearance.colors.colErrorContainer
            RowLayout {
                id: errorRow
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 12; rightMargin: 12 }
                spacing: 8
                MaterialSymbol {
                    Layout.alignment: Qt.AlignTop
                    text: "error"
                    iconSize: Appearance.font.pixelSize.larger
                    color: Appearance.colors.colOnErrorContainer
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    textFormat: Text.PlainText
                    font.pixelSize: Appearance.font.pixelSize.smallie
                    color: Appearance.colors.colOnErrorContainer
                    text: root.entry.text
                }
            }
        }
    }

    Component {
        id: noteComponent
        StyledText {
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colMetadataText
            text: root.entry?.text ?? ""
        }
    }

    component Tag: Rectangle {
        property string icon
        property string label
        implicitWidth: tagRow.implicitWidth + 20
        implicitHeight: 28
        radius: Appearance.rounding.full
        color: Appearance.colors.colSecondaryContainer
        RowLayout {
            id: tagRow
            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
            spacing: 6
            MaterialSymbol {
                text: parent.parent.icon
                iconSize: Appearance.font.pixelSize.normal
                color: Appearance.colors.colOnSecondaryContainer
            }
            StyledText {
                Layout.fillWidth: true
                elide: Text.ElideMiddle
                textFormat: Text.PlainText
                text: parent.parent.label
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: Appearance.colors.colOnSecondaryContainer
            }
        }
    }
}
