pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland

/**
 * The quick ask card (Super+Shift+Space, Super+Ctrl+O to say it, or a question in
 * the search): the answer comes right here, over everything. Ctrl+Enter takes the
 * conversation to the panel; Escape hides the card and afk keeps working.
 */
LazyLoader {
    id: root
    active: GlobalStates.afkSpotlightOpen

    component: PanelWindow {
        id: win
        screen: GlobalStates.focusedScreen
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; bottom: true; left: true; right: true }
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:brb-afk-spotlight"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

        property bool startedTurn: false
        property bool copied: false
        property string submittedText: ""
        readonly property bool listening: Dictation.active
        readonly property bool hasResponse: Afk.signedOut || startedTurn && (Afk.running || Afk.lastAnswerText.length > 0 || Afk.lastErrorText.length > 0 || Afk.notice.length > 0)

        function close(): void {
            if (Dictation.active) Dictation.cancel()
            GlobalStates.afkSpotlightOpen = false
        }

        function submit(raw): void {
            const q = String(raw ?? input.text).trim()
            if (!q) return
            if (Afk.signedOut) return win.promoteToSidebar()
            win.copied = false
            win.submittedText = q
            // the first question in an open card starts afresh, the next ones go on with it
            if (!win.startedTurn) Afk.newSession()
            win.startedTurn = true
            Afk.send(q)
            input.text = ""
            Audio.playEvent("select")
        }

        function promoteToSidebar(): void {
            GlobalStates.afkSpotlightOpen = false
            Afk.reveal()
        }

        function startVoice(): void {
            if (Dictation.active) {
                Dictation.stop()
                return
            }
            Dictation.start(text => {
                if (!GlobalStates.afkSpotlightOpen) return
                win.submit(text)
            }, Translation.tr("To afk"))
        }

        Component.onCompleted: {
            Afk.open()
            Afk.dismissPeek()
            card.opacity = 1
            card.scale = 1
            Qt.callLater(() => input.forceActiveFocus())
            if (Afk.quickPrompt.length > 0) {
                const q = Afk.quickPrompt
                Afk.quickPrompt = ""
                Qt.callLater(() => win.submit(q))
            } else if (Afk.quickListen) {
                Afk.quickListen = false
                Qt.callLater(() => win.startVoice())
            }
        }

        Timer {
            id: copiedReset
            interval: 1400
            onTriggered: win.copied = false
        }

        // subtle backdrop scrim
        Rectangle {
            anchors.fill: parent
            color: ColorUtils.transparentize(Appearance.colors.colBackground, 0.72)
            opacity: card.opacity
            MouseArea {
                anchors.fill: parent
                onClicked: win.close()
            }
        }

        StyledRectangularShadow {
            target: card
            radius: card.radius
        }

        Rectangle {
            id: card
            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max(64, Math.round(win.height * 0.14))
            width: Math.min(640, win.width - 32)
            height: Math.min(contentCol.implicitHeight + 24, Math.max(240, win.height - y - 48))
            radius: Appearance.rounding.large
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border ?? "transparent"
            clip: true
            focus: true

            opacity: 0
            scale: 0.96
            transformOrigin: Item.Top
            Behavior on opacity {
                enabled: Appearance.animationsEnabled
                NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve }
            }
            Behavior on scale {
                enabled: Appearance.animationsEnabled
                NumberAnimation { duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve }
            }
            Behavior on height {
                enabled: Appearance.animationsEnabled
                NumberAnimation { duration: Appearance.animation.elementResize.duration; easing.type: Appearance.animation.elementResize.type; easing.bezierCurve: Appearance.animation.elementResize.bezierCurve }
            }

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    win.close()
                    event.accepted = true
                } else if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                    win.promoteToSidebar()
                    event.accepted = true
                } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_O) {
                    win.startVoice()
                    event.accepted = true
                } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_C && !input.activeFocus && Afk.lastAnswerText.length > 0) {
                    Quickshell.clipboardText = Afk.lastAnswerText
                    win.copied = true
                    copiedReset.restart()
                    Audio.playEvent("select")
                    event.accepted = true
                }
            }

            ColumnLayout {
                id: contentCol
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
                spacing: 10

                // ── Input bar ──
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10

                    Item {
                        implicitWidth: 32
                        implicitHeight: 32
                        AfkLogo {
                            anchors.centerIn: parent
                            cell: 2
                            alive: Afk.running || win.listening
                            color: win.listening ? Appearance.colors.colError : Appearance.colors.colPrimary
                        }
                    }

                    TextInput {
                        id: input
                        Layout.fillWidth: true
                        color: Appearance.colors.colOnLayer0
                        selectionColor: Appearance.colors.colPrimaryContainer
                        selectedTextColor: Appearance.colors.colOnPrimaryContainer
                        font.family: Appearance.font.family.main
                        font.pixelSize: Appearance.font.pixelSize.normal
                        clip: true
                        selectByMouse: true
                        onAccepted: win.submit(input.text)
                        Keys.onEscapePressed: win.close()
                        Keys.onPressed: event => {
                            if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                                win.promoteToSidebar()
                                event.accepted = true
                            } else if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_O) {
                                win.startVoice()
                                event.accepted = true
                            }
                        }

                        StyledText {
                            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                            visible: input.text.length === 0
                            elide: Text.ElideRight
                            text: win.listening
                                ? (Dictation.phase === "reading" ? Translation.tr("Transcribing…") : Translation.tr("Listening… press Ctrl+O or click mic to send"))
                                : Translation.tr("Ask afk anything…")
                            color: win.listening ? Appearance.colors.colError : Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.normal
                        }
                    }

                    RippleButton {
                        implicitWidth: 34
                        implicitHeight: 34
                        buttonRadius: Appearance.rounding.full
                        colBackground: win.listening ? Appearance.colors.colErrorContainer : "transparent"
                        colBackgroundHover: win.listening ? Appearance.colors.colErrorContainer : Appearance.colors.colLayer1Hover
                        onClicked: win.startVoice()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            text: win.listening ? "stop" : "mic"
                            fill: win.listening ? 1 : 0
                            iconSize: 20
                            color: win.listening ? Appearance.colors.colOnErrorContainer : Appearance.colors.colSubtext
                        }
                        StyledToolTip { text: win.listening ? Translation.tr("Stop listening (Ctrl+O)") : Translation.tr("Speak to afk (Ctrl+O)") }
                    }

                    RippleButton {
                        implicitWidth: 34
                        implicitHeight: 34
                        buttonRadius: Appearance.rounding.full
                        enabled: Afk.running || input.text.trim().length > 0
                        colBackground: Afk.running ? Appearance.colors.colErrorContainer
                            : enabled ? Appearance.colors.colPrimary : Appearance.colors.colLayer1
                        colBackgroundHover: Afk.running ? Appearance.colors.colErrorContainer
                            : enabled ? Appearance.colors.colPrimaryHover : Appearance.colors.colLayer1
                        onClicked: {
                            if (Afk.running) Afk.stop()
                            else win.submit(input.text)
                        }
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            text: Afk.running ? "stop" : "arrow_upward"
                            iconSize: 19
                            color: Afk.running ? Appearance.colors.colOnErrorContainer
                                : parent.enabled ? Appearance.colors.colOnPrimary : Appearance.colors.colSubtext
                        }
                        StyledToolTip { text: Afk.running ? Translation.tr("Stop") : Translation.tr("Ask") }
                    }
                }

                // ── Live response area ──
                Rectangle {
                    visible: win.hasResponse
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(respCol.implicitHeight + 20, Math.max(120, win.height - card.y - 180))
                    radius: Appearance.rounding.normal
                    color: Appearance.colors.colLayer1
                    clip: true

                    Flickable {
                        id: respFlick
                        anchors { fill: parent; margins: 12 }
                        contentWidth: width
                        contentHeight: respCol.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        onContentHeightChanged: if (Afk.running) contentY = Math.max(0, contentHeight - height)

                        ColumnLayout {
                            id: respCol
                            width: respFlick.width
                            spacing: 8

                            StyledText {
                                visible: win.submittedText.length > 0
                                Layout.fillWidth: true
                                text: win.submittedText
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.Medium
                                color: Appearance.colors.colSubtext
                            }

                            RowLayout {
                                visible: Afk.running && Afk.activity.length > 0
                                Layout.fillWidth: true
                                spacing: 6
                                MaterialSymbol {
                                    text: "terminal"
                                    iconSize: 15
                                    color: Appearance.colors.colPrimary
                                }
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Afk.activity
                                    elide: Text.ElideRight
                                    font.family: Appearance.font.family.monospace
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colPrimary
                                }
                            }

                            AfkMarkdown {
                                visible: Afk.lastAnswerText.length > 0
                                Layout.fillWidth: true
                                text: Afk.lastAnswerText
                                done: !Afk.running
                                entry: Afk.lastAnswer
                            }

                            // nothing to ask with yet: signing in happens in the panel
                            RowLayout {
                                visible: Afk.signedOut
                                Layout.fillWidth: true
                                spacing: 10
                                StyledText {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: Translation.tr("Sign in first: afk works with the subscription you already pay for, or with an API key")
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    color: Appearance.colors.colOnLayer1
                                }
                                RippleButtonWithIcon {
                                    materialIcon: "login"
                                    mainText: Translation.tr("Sign in")
                                    onClicked: win.promoteToSidebar()
                                }
                            }

                            StyledText {
                                visible: !Afk.signedOut && Afk.running && Afk.lastAnswerText.length === 0 && Afk.activity.length === 0
                                Layout.fillWidth: true
                                text: Translation.tr("Thinking…")
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: Appearance.colors.colSubtext
                            }

                            StyledText {
                                visible: (Afk.lastErrorText.length > 0 || Afk.notice.length > 0) && Afk.lastAnswerText.length === 0
                                Layout.fillWidth: true
                                text: Afk.lastErrorText || Afk.notice
                                wrapMode: Text.WordWrap
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: Appearance.colors.colError
                            }
                        }
                    }
                }

                // ── Footer controls ──
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    StyledText {
                        text: Afk.modelName || Translation.tr("No model configured")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colSubtext
                        elide: Text.ElideRight
                        Layout.maximumWidth: 220
                    }

                    Item { Layout.fillWidth: true }

                    RippleButtonWithIcon {
                        visible: Afk.lastAnswerText.length > 0
                        materialIcon: win.copied ? "check" : "content_copy"
                        mainText: win.copied ? Translation.tr("Copied") : Translation.tr("Copy")
                        onClicked: {
                            Quickshell.clipboardText = Afk.lastAnswerText
                            win.copied = true
                            copiedReset.restart()
                            Audio.playEvent("select")
                        }
                    }

                    RippleButtonWithIcon {
                        materialIcon: "dock_to_right"
                        mainText: Translation.tr("Sidebar")
                        onClicked: win.promoteToSidebar()
                    }
                }
            }
        }
    }
}
