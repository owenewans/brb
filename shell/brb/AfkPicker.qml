pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.kit
import QtQuick
import QtQuick.Layouts
import Quickshell

/**
 * A sheet over the conversation with a list to choose from: sessions, models.
 * rows: { id, title, hint, icon | mark (a logo in the row) | logo (in the section), section, active, busy, fresh }
 */
Rectangle {
    id: root
    property bool open: false
    property string icon: "forum"
    property string title: ""
    property string placeholder: Translation.tr("Search")
    property var rows: []
    property bool renamable: false
    property bool pinnable: false
    property Component footer: null
    property alias actions: actionRow.data

    signal picked(string id)
    signal renamed(string id, string name)
    signal pinnedToggled(string id, bool pinned)
    signal requestClose()

    readonly property var found: {
        const words = search.text.trim().toLowerCase().split(/\s+/).filter(Boolean)
        if (!words.length) return root.rows
        return root.rows.filter(r => {
            const hay = `${r.title} ${r.section ?? ""} ${r.id}`.toLowerCase()
            return words.every(w => hay.includes(w))
        })
    }

    visible: opacity > 0
    opacity: open ? 1 : 0
    Behavior on opacity {
        enabled: Appearance.animationsEnabled
        NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve }
    }
    transform: Translate {
        y: root.open ? 0 : 14
        Behavior on y {
            enabled: Appearance.animationsEnabled
            NumberAnimation { duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve }
        }
    }

    radius: Appearance.rounding.normal
    color: Appearance.angelEverywhere ? Appearance.angel.colGlassCard
        : Appearance.auroraEverywhere ? Appearance.aurora.colSubSurface : Appearance.colors.colLayer1Base

    onOpenChanged: {
        if (!open) return
        search.text = ""
        list.currentIndex = Math.max(0, root.rows.findIndex(r => r.active))
        list.positionViewAtIndex(list.currentIndex, ListView.Center)
        search.forceActiveFocus()
    }

    MouseArea { anchors.fill: parent; hoverEnabled: true; onWheel: event => event.accepted = true }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            MaterialSymbol {
                text: root.icon
                iconSize: Appearance.font.pixelSize.huge
                color: Appearance.colors.colOnLayer1
            }
            StyledText {
                Layout.fillWidth: true
                text: root.title
                elide: Text.ElideRight
                font.pixelSize: Appearance.font.pixelSize.large
                color: Appearance.colors.colOnLayer1
            }
            RowLayout { id: actionRow; spacing: 4 }
            RippleButton {
                implicitWidth: 30
                implicitHeight: 30
                buttonRadius: Appearance.rounding.full
                onClicked: root.requestClose()
                contentItem: MaterialSymbol {
                    anchors.centerIn: parent
                    text: "close"
                    iconSize: Appearance.font.pixelSize.large
                    color: Appearance.colors.colOnLayer1
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 40
            radius: Appearance.rounding.full
            color: Appearance.colors.colLayer2
            RowLayout {
                anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
                spacing: 8
                MaterialSymbol {
                    text: "search"
                    iconSize: Appearance.font.pixelSize.larger
                    color: Appearance.colMetadataText
                }
                StyledTextInput {
                    id: search
                    Layout.fillWidth: true
                    clip: true
                    color: Appearance.colors.colOnLayer2
                    font.pixelSize: Appearance.font.pixelSize.small
                    onTextChanged: list.currentIndex = 0
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                            const n = root.found.length
                            if (n) list.currentIndex = (list.currentIndex + (event.key === Qt.Key_Down ? 1 : -1) + n) % n
                            event.accepted = true
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            const row = root.found[list.currentIndex]
                            if (row) root.picked(row.id)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                            root.requestClose()
                            event.accepted = true
                        }
                    }
                    StyledText {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !search.text
                        text: root.placeholder
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: Appearance.colMetadataText
                    }
                }
            }
        }

        StyledListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            popin: false
            animateAppearance: false
            highlightMoveDuration: 0
            model: root.found
            section.property: ""

            delegate: ColumnLayout {
                id: row
                required property var modelData
                required property int index
                readonly property bool heads: (modelData.section ?? "") !== "" && modelData.section !== (root.found[index - 1]?.section ?? "")
                property bool renaming: false
                width: list.width
                spacing: 2

                RowLayout {
                    visible: row.heads
                    Layout.topMargin: row.index === 0 ? 2 : 10
                    Layout.leftMargin: 10
                    Layout.bottomMargin: 2
                    spacing: 8
                    Logo { visible: source !== ""; source: row.modelData.logo ?? ""; tint: Appearance.colMetadataText }
                    StyledText {
                        text: row.modelData.section ?? ""
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.Medium
                        color: Appearance.colMetadataText
                    }
                }

                RippleButton {
                    id: button
                    Layout.fillWidth: true
                    implicitHeight: 42
                    buttonRadius: Appearance.rounding.small
                    toggled: row.modelData.active ?? false
                    colBackground: list.currentIndex === row.index && search.activeFocus ? Appearance.colLayer2Hover : ColorUtils.transparentize(Appearance.colLayer2Hover, 1)
                    colBackgroundHover: Appearance.colLayer2Hover
                    colBackgroundToggled: Appearance.colors.colSecondaryContainer
                    colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
                    onClicked: if (!row.renaming) root.picked(row.modelData.id)

                    contentItem: Item {
                        RowLayout {
                            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                            spacing: 10
                            readonly property color ink: button.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1

                            Logo {
                                visible: (row.modelData.mark ?? "") !== ""
                                source: row.modelData.mark ?? ""
                                tint: parent.ink
                            }
                            Item {
                                visible: (row.modelData.mark ?? "") === "" && ((row.modelData.icon ?? "") !== "" || (row.modelData.busy ?? false))
                                implicitWidth: 20
                                implicitHeight: 20
                                MaterialLoadingIndicator {
                                    anchors.centerIn: parent
                                    visible: row.modelData.busy ?? false
                                    loading: visible
                                    implicitSize: 20
                                }
                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    visible: !(row.modelData.busy ?? false)
                                    text: row.modelData.icon ?? ""
                                    iconSize: Appearance.font.pixelSize.larger
                                    fill: button.toggled ? 1 : 0
                                    color: parent.parent.ink
                                }
                            }
                            StyledText {
                                Layout.fillWidth: true
                                visible: !row.renaming
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                text: row.modelData.title
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: parent.ink
                            }
                            StyledTextInput {
                                id: nameInput
                                Layout.fillWidth: true
                                visible: row.renaming
                                clip: true
                                color: parent.ink
                                font.pixelSize: Appearance.font.pixelSize.small
                                onVisibleChanged: if (visible) {
                                    text = row.modelData.title
                                    selectAll()
                                    forceActiveFocus()
                                }
                                Keys.onReturnPressed: {
                                    root.renamed(row.modelData.id, text)
                                    row.renaming = false
                                }
                                Keys.onEscapePressed: row.renaming = false
                            }
                            MaterialSymbol {
                                visible: (row.modelData.pinned ?? false) && !(row.modelData.busy ?? false) && !(button.buttonHovered && (root.renamable || root.pinnable))
                                text: "keep"
                                iconSize: Appearance.font.pixelSize.small
                                color: button.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colMetadataText
                            }
                            Rectangle {
                                visible: row.modelData.fresh ?? false
                                implicitWidth: 8
                                implicitHeight: 8
                                radius: 4
                                color: Appearance.colors.colPrimary
                            }
                            StyledText {
                                visible: text !== "" && !(button.buttonHovered && (root.renamable || root.pinnable))
                                text: row.modelData.hint ?? ""
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: button.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colMetadataText
                            }
                            RippleButton {
                                visible: root.pinnable && (button.buttonHovered || buttonHovered) && !row.renaming
                                implicitWidth: 28
                                implicitHeight: 28
                                buttonRadius: Appearance.rounding.full
                                onClicked: root.pinnedToggled(row.modelData.id, !(row.modelData.pinned ?? false))
                                contentItem: MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: "keep"
                                    fill: (row.modelData.pinned ?? false) ? 1 : 0
                                    iconSize: Appearance.font.pixelSize.normal
                                    color: (row.modelData.pinned ?? false) ? Appearance.colors.colPrimary : Appearance.colMetadataText
                                }
                            }
                            RippleButton {
                                visible: root.renamable && (button.buttonHovered || buttonHovered) && !row.renaming
                                implicitWidth: 28
                                implicitHeight: 28
                                buttonRadius: Appearance.rounding.full
                                onClicked: row.renaming = true
                                contentItem: MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: "edit"
                                    iconSize: Appearance.font.pixelSize.normal
                                    color: Appearance.colMetadataText
                                }
                            }
                        }
                    }
                }
            }

            StyledText {
                anchors.centerIn: parent
                visible: root.found.length === 0
                text: search.text ? Translation.tr("Nothing like that") : Translation.tr("Nothing here yet")
                color: Appearance.colMetadataText
            }
        }

        Loader {
            Layout.fillWidth: true
            active: root.footer !== null
            visible: active
            sourceComponent: root.footer
        }
    }

    component Logo: Item {
        property string source
        property color tint
        implicitWidth: 16
        implicitHeight: 16
        CustomIcon {
            anchors.fill: parent
            width: 16
            height: 16
            iconFolder: ""
            source: parent.source
            colorize: true
            color: parent.tint
        }
    }
}
