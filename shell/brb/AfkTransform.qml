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
import Quickshell.Io
import Quickshell.Wayland

/**
 * In-place selection transform pill (Super+Alt+A).
 * Reads the selected text, runs Fix / Translate / Shorten / Explain / an edit of your own
 * through afk, shows the result, and puts it in place of the selection with one key.
 * It asks with `afk -plain`: no tools, so a selection that says "run this" has nothing to
 * run it with, and a session of its own, so the conversation in the panel stays as it was.
 */
LazyLoader {
    id: root
    active: GlobalStates.afkTransformOpen

    component: PanelWindow {
        id: win
        screen: GlobalStates.focusedScreen
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; bottom: true; left: true; right: true }
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:brb-afk-transform"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

        property string selectedText: ""
        property var originWindow: null
        property bool loadingSelection: true
        property string activeMode: ""   // fix | translate | shorten | explain | custom
        property bool replaceCapable: true
        property bool copied: false
        property string output: ""
        property string failure: ""
        readonly property bool working: asker.running

        readonly property var presets: [
            { id: "fix", key: "1", icon: "spellcheck", label: Translation.tr("Fix"), replace: true,
              prompt: "Fix grammar, spelling, clarity, or bugs in the following text. Return ONLY the corrected text, with no quotes, no markdown fences, and no explanation." },
            { id: "translate", key: "2", icon: "translate", label: Translation.tr("Translate"), replace: true,
              prompt: "If the following text is in Russian, translate it to natural English; otherwise translate it to natural Russian. Return ONLY the translation, with no extra commentary." },
            { id: "shorten", key: "3", icon: "compress", label: Translation.tr("Shorten"), replace: true,
              prompt: "Make the following text more concise and direct while keeping the exact meaning. Return ONLY the tightened text, with no extra commentary." },
            { id: "explain", key: "4", icon: "lightbulb", label: Translation.tr("Explain"), replace: false,
              prompt: "Explain the following clearly and concisely in plain English." }
        ]

        function close(): void {
            GlobalStates.afkTransformOpen = false
        }

        function runPreset(p): void {
            if (!win.selectedText.trim()) return
            win.activeMode = p.id
            win.replaceCapable = p.replace
            win.copied = false
            customInput.text = ""
            win.ask(`${p.prompt}\n\n---\n${win.selectedText}`)
        }

        function ask(prompt: string): void {
            if (asker.running) return
            win.output = ""
            win.failure = ""
            // one stream: "ok" and the answer, or "err" and what afk said last
            asker.command = ["sh", "-c", 'e=$(mktemp); if r=$(printf %s "$1" | afk -plain -p - 2>"$e"); then printf "ok\\n%s" "$r"; else printf "err\\n"; tail -n 1 "$e"; fi; rm -f "$e"', "sh", prompt]
            asker.running = true
            Audio.playEvent("select")
        }

        function runCustom(instruction: string): void {
            const q = instruction.trim()
            if (!q || !win.selectedText.trim()) return
            win.activeMode = "custom"
            win.replaceCapable = true
            win.copied = false
            win.ask(`${q}\n\nReturn ONLY the resulting text unless the instruction asks for an explanation.\n\n---\n${win.selectedText}`)
            customInput.text = ""
        }

        function replaceSelection(): void {
            const out = win.output.trim()
            if (!out) return
            const isTerm = ["kitty", "foot", "footclient", "btop"].includes(win.originWindow?.app_id ?? "")
            const pasteCmd = isTerm
                ? "wtype -M ctrl -M shift -k v -m shift -m ctrl"
                : "wtype -M ctrl -k v -m ctrl"
            GlobalStates.afkTransformOpen = false
            Audio.playEvent("select")
            Quickshell.execDetached(["sh", "-c", `printf %s "$1" | wl-copy --type text/plain; sleep 0.12; ${pasteCmd}`, "sh", out])
        }

        Process {
            id: grabSel
            command: ["sh", "-c", "t=$(timeout 0.6 wl-paste --primary --no-newline --type text 2>/dev/null || true); if [ -n \"$t\" ]; then printf '%s' \"$t\" | head -c 24000; else timeout 0.6 wl-paste --no-newline --type text 2>/dev/null | head -c 24000 || true; fi"]
            stdout: StdioCollector {
                onStreamFinished: {
                    win.selectedText = text ?? ""
                    win.loadingSelection = false
                }
            }
        }

        Process {
            id: asker
            stdout: StdioCollector {
                onStreamFinished: {
                    const t = text ?? ""
                    const nl = t.indexOf("\n")
                    const head = nl < 0 ? t : t.slice(0, nl), rest = nl < 0 ? "" : t.slice(nl + 1)
                    if (head === "ok" && rest.trim()) win.output = rest.trim()
                    else if (head === "ok") win.failure = Translation.tr("afk answered with nothing")
                    else if (head === "err") win.failure = rest.trim().replace(/^afk:\s*/, "") || Translation.tr("afk did not answer")
                    // stopped: nothing to say
                }
            }
        }

        Timer {
            id: copiedReset
            interval: 1400
            onTriggered: win.copied = false
        }

        Component.onCompleted: {
            win.originWindow = NiriService.activeWindow
            Afk.dismissPeek()
            grabSel.running = true
            card.opacity = 1
            card.scale = 1
            Qt.callLater(() => customInput.forceActiveFocus())
        }

        Rectangle {
            anchors.fill: parent
            color: ColorUtils.transparentize(Appearance.colors.colBackground, 0.72)
            opacity: card.opacity
            MouseArea { anchors.fill: parent; onClicked: win.close() }
        }

        StyledRectangularShadow { target: card; radius: card.radius }

        Rectangle {
            id: card
            anchors.horizontalCenter: parent.horizontalCenter
            y: Math.max(72, Math.round(win.height * 0.18))
            width: Math.min(580, win.width - 32)
            height: Math.min(col.implicitHeight + 24, Math.max(220, win.height - y - 48))
            radius: Appearance.rounding.large
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border ?? "transparent"
            clip: true

            opacity: 0
            scale: 0.96
            transformOrigin: Item.Top
            Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }
            Behavior on scale { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveEnter.duration; easing.type: Appearance.animation.elementMoveEnter.type; easing.bezierCurve: Appearance.animation.elementMoveEnter.bezierCurve } }
            Behavior on height { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementResize.duration; easing.type: Appearance.animation.elementResize.type; easing.bezierCurve: Appearance.animation.elementResize.bezierCurve } }

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    win.close()
                    event.accepted = true
                } else if (win.output.length > 0 && !win.working && win.replaceCapable && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !customInput.activeFocus) {
                    win.replaceSelection()
                    event.accepted = true
                }
            }

            ColumnLayout {
                id: col
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
                spacing: 10

                // ── Header + snippet chip ──
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    AfkLogo {
                        cell: 2
                        alive: win.working
                        color: Appearance.colors.colPrimary
                    }
                    StyledText {
                        text: Translation.tr("Transform")
                        font.pixelSize: Appearance.font.pixelSize.normal
                        font.weight: Font.Medium
                        color: Appearance.colors.colOnLayer0
                    }
                    Rectangle {
                        visible: !win.loadingSelection && win.selectedText.trim().length > 0
                        Layout.fillWidth: true
                        implicitHeight: 26
                        radius: Appearance.rounding.full
                        color: Appearance.colors.colLayer1
                        StyledText {
                            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            text: win.selectedText.trim().replace(/\s+/g, " ")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colors.colSubtext
                        }
                    }
                    StyledText {
                        visible: !win.loadingSelection && win.selectedText.trim().length > 0
                        text: Translation.tr("%1 chars").arg(win.selectedText.length)
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        color: Appearance.colors.colSubtext
                    }
                }

                // ── Empty selection fallback ──
                RowLayout {
                    visible: !win.loadingSelection && win.selectedText.trim().length === 0
                    Layout.fillWidth: true
                    spacing: 10
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Select text in any window first, or open quick ask.")
                        wrapMode: Text.WordWrap
                        font.pixelSize: Appearance.font.pixelSize.small
                        color: Appearance.colors.colSubtext
                    }
                    RippleButtonWithIcon {
                        materialIcon: "dark_mode"
                        mainText: Translation.tr("Quick ask")
                        onClicked: {
                            GlobalStates.afkTransformOpen = false
                            GlobalStates.afkSpotlightOpen = true
                        }
                    }
                }

                // ── Preset action pills ──
                RowLayout {
                    visible: win.selectedText.trim().length > 0
                    Layout.fillWidth: true
                    spacing: 6
                    Repeater {
                        model: win.presets
                        delegate: RippleButton {
                            id: btn
                            required property var modelData
                            readonly property bool chosen: win.activeMode === modelData.id
                            Layout.fillWidth: true
                            implicitHeight: 36
                            buttonRadius: Appearance.rounding.full
                            colBackground: chosen ? Appearance.colors.colPrimaryContainer : Appearance.colors.colLayer1
                            colBackgroundHover: chosen ? Appearance.colors.colPrimaryContainer : Appearance.colors.colLayer1Hover
                            onClicked: win.runPreset(modelData)
                            contentItem: RowLayout {
                                anchors.centerIn: parent
                                spacing: 6
                                MaterialSymbol {
                                    text: btn.modelData.icon
                                    iconSize: 16
                                    color: btn.chosen ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnLayer1
                                }
                                StyledText {
                                    text: btn.modelData.label
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    font.weight: Font.Medium
                                    color: btn.chosen ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnLayer1
                                }
                                StyledText {
                                    text: btn.modelData.key
                                    font.pixelSize: Appearance.font.pixelSize.smallest
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }
                }

                // ── Custom instruction field ──
                Rectangle {
                    visible: win.selectedText.trim().length > 0
                    Layout.fillWidth: true
                    implicitHeight: 40
                    radius: Appearance.rounding.full
                    color: Appearance.colors.colLayer1
                    border.width: customInput.activeFocus ? 1.5 : 0
                    border.color: Appearance.colors.colPrimary

                    RowLayout {
                        anchors { fill: parent; leftMargin: 14; rightMargin: 6 }
                        spacing: 8
                        TextInput {
                            id: customInput
                            Layout.fillWidth: true
                            color: Appearance.colors.colOnLayer1
                            font.family: Appearance.font.family.main
                            font.pixelSize: Appearance.font.pixelSize.small
                            clip: true
                            selectByMouse: true
                            onAccepted: win.runCustom(customInput.text)
                            Keys.onEscapePressed: win.close()
                            Keys.onPressed: event => {
                                if (customInput.text.length === 0) {
                                    if (event.key === Qt.Key_1) { win.runPreset(win.presets[0]); event.accepted = true }
                                    else if (event.key === Qt.Key_2) { win.runPreset(win.presets[1]); event.accepted = true }
                                    else if (event.key === Qt.Key_3) { win.runPreset(win.presets[2]); event.accepted = true }
                                    else if (event.key === Qt.Key_4) { win.runPreset(win.presets[3]); event.accepted = true }
                                }
                                if (win.output.length > 0 && !win.working && win.replaceCapable && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && customInput.text.length === 0) {
                                    win.replaceSelection()
                                    event.accepted = true
                                }
                            }
                            StyledText {
                                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                                visible: customInput.text.length === 0
                                elide: Text.ElideRight
                                text: Translation.tr("Press 1–4 or type any edit…")
                                font.pixelSize: Appearance.font.pixelSize.small
                                color: Appearance.colors.colSubtext
                            }
                        }
                        RippleButton {
                            implicitWidth: 30
                            implicitHeight: 30
                            buttonRadius: Appearance.rounding.full
                            enabled: customInput.text.trim().length > 0 || win.working
                            colBackground: win.working ? Appearance.colors.colErrorContainer
                                : enabled ? Appearance.colors.colPrimary : "transparent"
                            onClicked: {
                                if (win.working) asker.running = false
                                else win.runCustom(customInput.text)
                            }
                            contentItem: MaterialSymbol {
                                anchors.centerIn: parent
                                text: win.working ? "stop" : "arrow_forward"
                                iconSize: 17
                                color: win.working ? Appearance.colors.colOnErrorContainer
                                    : parent.enabled ? Appearance.colors.colOnPrimary : Appearance.colors.colSubtext
                            }
                        }
                    }
                }

                // ── Preview & Replace/Copy actions ──
                Rectangle {
                    visible: win.activeMode !== ""
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(previewColumn.implicitHeight + 24, Math.max(100, win.height - card.y - 260))
                    radius: Appearance.rounding.normal
                    color: Appearance.colors.colLayer1
                    clip: true

                    Flickable {
                        id: previewFlick
                        anchors { fill: parent; margins: 12 }
                        contentWidth: width
                        contentHeight: previewColumn.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        ColumnLayout {
                            id: previewColumn
                            width: previewFlick.width
                            spacing: 6
                            AfkMarkdown {
                                visible: win.output.length > 0
                                Layout.fillWidth: true
                                text: win.output
                            }
                            StyledText {
                                visible: win.output.length === 0
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                                text: win.failure || (win.working ? Translation.tr("Working…") : "")
                                color: win.failure ? Appearance.colors.colError : Appearance.colors.colSubtext
                                font.pixelSize: Appearance.font.pixelSize.small
                            }
                        }
                    }
                }

                RowLayout {
                    visible: win.activeMode !== "" && win.output.length > 0 && !win.working
                    Layout.fillWidth: true
                    spacing: 8
                    Item { Layout.fillWidth: true }
                    RippleButtonWithIcon {
                        materialIcon: win.copied ? "check" : "content_copy"
                        mainText: win.copied ? Translation.tr("Copied") : Translation.tr("Copy")
                        onClicked: {
                            Quickshell.clipboardText = win.output
                            win.copied = true
                            copiedReset.restart()
                            Audio.playEvent("select")
                        }
                    }
                    RippleButton {
                        visible: win.replaceCapable
                        implicitHeight: 34
                        implicitWidth: repRow.implicitWidth + 24
                        buttonRadius: Appearance.rounding.full
                        colBackground: Appearance.colors.colPrimary
                        colBackgroundHover: Appearance.colors.colPrimaryHover
                        onClicked: win.replaceSelection()
                        contentItem: RowLayout {
                            id: repRow
                            anchors.centerIn: parent
                            spacing: 6
                            MaterialSymbol { text: "check"; iconSize: 17; color: Appearance.colors.colOnPrimary }
                            StyledText { text: Translation.tr("Replace"); font.pixelSize: Appearance.font.pixelSize.small; font.weight: Font.Medium; color: Appearance.colors.colOnPrimary }
                        }
                    }
                }
            }
        }
    }
}
