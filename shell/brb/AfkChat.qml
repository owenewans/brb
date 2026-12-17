pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import qs.modules.ii.kit
import qs.modules.ii.sidebarLeft
import qs.modules.ii.sidebarLeft.aiChat
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Io

/**
 * The afk tab. Same bones as the shell's own chat (pill on top, conversation,
 * input plate below) with a live afkd session inside.
 */
Item {
    id: root
    clip: true

    property bool detached: false
    property real padding: 4
    property string sheet: ""           // sessions | models | folders | limits
    readonly property bool compactLayout: width < 520
    readonly property bool dictating: Dictation.active
    readonly property bool empty: Afk.items.length === 0
    readonly property bool onScreen: root.visible && (root.detached || GlobalStates.sidebarLeftOpen) && (root.detached || (root.parent?.SwipeView.isCurrentItem ?? true))

    onOnScreenChanged: root._screen()
    Component.onCompleted: root._screen()
    Component.onDestruction: Afk.watching = false
    function _screen(): void {
        Afk.watching = root.onScreen
        if (root.onScreen) {
            Afk.open()
            Qt.callLater(() => input.forceActiveFocus())
        } else root.sheet = ""
    }
    function focusInput(): void { if (!root.sheet) input.forceActiveFocus() }
    onFocusChanged: focus => { if (focus) root.focusInput() }

    Connections {
        target: Afk
        function onFocusRequested() {
            root.sheet = ""
            input.forceActiveFocus()
        }
        function onScrollRequested() { Qt.callLater(list.toEnd) }
        function onRefused(text) { if (!input.text) input.text = Afk.splitContext(text).text }
    }
    function hear(text): void {
        input.insert(input.length, (input.text && !input.text.endsWith(" ") ? " " : "") + text)
        input.forceActiveFocus()
    }

    Keys.onPressed: event => { if (root.shortcut(event)) event.accepted = true }
    // Also asked by the input first: a text field has its own idea of Ctrl+K.
    function shortcut(event): bool {
        if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) list.page(event.key === Qt.Key_PageUp ? -1 : 1)
        else if (event.key === Qt.Key_Escape && root.sheet) root.closeSheet()
        else if (event.modifiers !== Qt.ControlModifier) return false
        else if (event.key === Qt.Key_N) Afk.newSession()
        else if (event.key === Qt.Key_K) root.sheet = "sessions"
        else if (event.key === Qt.Key_M) root.sheet = Afk.signedOut ? "signin" : "models"
        else if (event.key === Qt.Key_C && Afk.running && !input.selectedText) Afk.stop()
        else return false
        return true
    }
    function closeSheet(): void {
        root.sheet = ""
        input.forceActiveFocus()
    }

    readonly property var commands: [
        { name: "new", description: Translation.tr("Start a new session"), run: () => Afk.newSession() },
        { name: "sessions", description: Translation.tr("Switch to another session"), run: () => root.sheet = "sessions" },
        { name: "login", description: Translation.tr("Sign in to a subscription or add an API key"), run: () => root.sheet = "signin" },
        { name: "model", description: Translation.tr("Choose the model and how hard it thinks"), run: () => root.sheet = "models" },
        { name: "folder", description: Translation.tr("Choose the folder of a new session"), run: () => root.sheet = "folders" },
        { name: "limits", description: Translation.tr("What is left of every plan"), run: () => root.sheet = "limits" },
        { name: "compact", description: Translation.tr("Fold the conversation into a summary"), run: () => Afk.compact() },
    ]
    readonly property var suggestions: input.text.startsWith("/") && !/\s/.test(input.text)
        ? root.commands.filter(c => c.name.startsWith(input.text.slice(1))) : []
    property int suggested: 0
    onSuggestionsChanged: root.suggested = 0

    function submit(): void {
        const text = input.text
        if (root.suggestions.length) {
            const command = root.suggestions[root.suggested]
            input.clear()
            command.run()
            return
        }
        // nothing to answer with yet: signing in comes first, the words stay
        if (Afk.signedOut && text.trim()) {
            root.sheet = "signin"
            return
        }
        if (Afk.send(text)) input.clear()
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: root.padding
        spacing: root.padding

        Item {
            id: stage
            Layout.fillWidth: true
            Layout.fillHeight: true
            layer.enabled: true
            layer.effect: OpacityMask {
                maskSource: Rectangle { width: stage.width; height: stage.height; radius: Appearance.rounding.small }
            }

            StyledRectangularShadow {
                z: 1
                target: pill
                opacity: list.atYBeginning ? 0 : 1
                visible: opacity > 0
                Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }
            }
            Rectangle {
                id: pill
                z: 4
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 4 }
                implicitHeight: 42
                radius: Appearance.rounding.normal - root.padding
                color: Appearance.angelEverywhere ? Appearance.angel.colGlassCard
                    : Appearance.auroraEverywhere ? Appearance.aurora.colElevatedSurface : Appearance.colors.colLayer2

                RowLayout {
                    anchors { fill: parent; leftMargin: 4; rightMargin: 4 }
                    spacing: 2

                    RippleButton {
                        Layout.fillWidth: true
                        implicitHeight: 34
                        buttonRadius: Appearance.rounding.small
                        colBackgroundHover: Appearance.colLayer2Hover
                        onClicked: root.sheet = "sessions"
                        contentItem: RowLayout {
                            anchors { fill: parent; leftMargin: 10; rightMargin: 8 }
                            spacing: 8
                            AfkLogo { cell: 2; alive: Afk.running }
                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                animateChange: true
                                font.pixelSize: Appearance.font.pixelSize.small
                                font.weight: Font.Medium
                                color: Appearance.colors.colOnLayer2
                                text: Afk.info ? Afk.nameFor(Afk.info) : Translation.tr("New session")
                            }
                            MaterialSymbol {
                                text: "expand_more"
                                iconSize: Appearance.font.pixelSize.normal
                                color: Appearance.colSecondaryActionIcon
                            }
                        }
                        StyledToolTip { text: Translation.tr("Sessions · Ctrl+K") }
                    }

                    RippleButton {
                        visible: Afk.contextPct > 0
                        implicitWidth: 34
                        implicitHeight: 34
                        buttonRadius: Appearance.rounding.full
                        colBackgroundHover: Appearance.colLayer2Hover
                        onClicked: root.sheet = "limits"
                        contentItem: Item {
                            CircularProgress {
                                anchors.centerIn: parent
                                implicitSize: 20
                                lineWidth: 3
                                value: Afk.contextPct / 100
                                colPrimary: Afk.contextPct >= 80 ? Appearance.colors.colError : Appearance.colors.colPrimary
                                colSecondary: Appearance.colors.colSecondaryContainer
                            }
                        }
                        StyledToolTip {
                            text: {
                                const m = Afk.meter
                                if (!m) return ""
                                const parts = [Translation.tr("Context %1%").arg(Afk.contextPct)]
                                if (m.cost > 0) parts.push(`$${m.cost.toFixed(2)}`)
                                if (m.cache_pct > 0) parts.push(Translation.tr("cache %1%").arg(m.cache_pct))
                                return parts.join(" · ")
                            }
                        }
                    }
                    RippleButton {
                        implicitWidth: 34
                        implicitHeight: 34
                        buttonRadius: Appearance.rounding.full
                        colBackgroundHover: Appearance.colLayer2Hover
                        enabled: Afk.sid !== "" || !root.empty
                        onClicked: Afk.newSession()
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            text: "add"
                            iconSize: Appearance.font.pixelSize.larger
                            color: parent.enabled ? Appearance.colors.colOnLayer2 : Appearance.colors.colOnLayer2Disabled
                        }
                        StyledToolTip { text: Translation.tr("New session · Ctrl+N") }
                    }
                }
            }

            ScrollEdgeFade { z: 1; target: list; vertical: true }
            // Nothing shows beside the pill while the conversation slides under it.
            Rectangle {
                z: 2
                anchors { left: parent.left; right: parent.right; top: parent.top }
                height: pill.height / 2 + 4
                visible: !list.atYBeginning && !Appearance.angelEverywhere && !Appearance.auroraEverywhere
                color: Appearance.colors.colLayer1Base
            }

            StyledListView {
                id: list
                anchors.fill: parent
                spacing: 10
                popin: false
                animateAppearance: false
                add: null
                topMargin: pill.implicitHeight + 14
                footer: Item { implicitHeight: 10; implicitWidth: 1 }
                leftMargin: 0
                cacheBuffer: 1200
                touchpadScrollFactor: (Config.options?.interactions?.scrolling?.touchpadScrollFactor ?? 0.5) * 1.4
                mouseScrollFactor: (Config.options?.interactions?.scrolling?.mouseScrollFactor ?? 1.0) * 1.4

                // Stay with the newest words until the reader scrolls away.
                property bool follow: true
                function toEnd(): void {
                    follow = true
                    positionViewAtEnd()
                }
                function page(way: int): void {
                    follow = false
                    contentY = Math.max(originY - topMargin, Math.min(originY + contentHeight - height, contentY + way * height * 0.6))
                    if (atYEnd) follow = true
                }
                onMovementEnded: follow = atYEnd
                onAtYEndChanged: if (atYEnd) follow = true
                WheelHandler {
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    blocking: false
                    onWheel: event => { if (event.angleDelta.y > 0) list.follow = false }
                }
                onContentHeightChanged: if (follow) Qt.callLater(positionViewAtEnd)
                onHeightChanged: if (follow) Qt.callLater(positionViewAtEnd)

                header: Item {
                    width: list.width
                    implicitHeight: earlier.visible ? 40 : 0
                    RippleButton {
                        id: earlier
                        visible: Afk.items.length > Afk.shownLimit
                        anchors.horizontalCenter: parent.horizontalCenter
                        implicitWidth: earlierText.implicitWidth + 28
                        implicitHeight: 30
                        buttonRadius: Appearance.rounding.full
                        colBackground: Appearance.colors.colLayer2
                        colBackgroundHover: Appearance.colLayer2Hover
                        onClicked: {
                            list.follow = false
                            Afk.shownLimit += 120
                        }
                        contentItem: StyledText {
                            id: earlierText
                            anchors.centerIn: parent
                            text: Translation.tr("Show earlier")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colMetadataText
                        }
                    }
                }

                model: ScriptModel { values: Afk.shown }
                delegate: AfkEntry {
                    required property var modelData
                    entry: modelData
                }
            }

            ScrollToBottomButton { z: 3; target: list }

            // ── Nothing said yet ────────────────────────────────────────
            ColumnLayout {
                id: blank
                z: 2
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; verticalCenterOffset: 12; leftMargin: 12; rightMargin: 12 }
                visible: opacity > 0
                opacity: root.empty ? 1 : 0
                spacing: 6
                Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }

                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.bottomMargin: 8
                    implicitWidth: 112
                    implicitHeight: 112
                    MaterialShape {
                        anchors.centerIn: parent
                        implicitSize: 112
                        shape: MaterialShape.Shape.Cookie9Sided
                        color: Appearance.colors.colPrimaryContainer
                        RotationAnimation on rotation {
                            running: blank.visible && root.onScreen && Appearance.animationsEnabled
                            from: 0; to: 360; duration: 60000; loops: Animation.Infinite
                        }
                    }
                    AfkLogo {
                        anchors.centerIn: parent
                        cell: 6
                        alive: blank.visible && root.onScreen
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                }
                StyledText {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnLayer1
                    text: Afk.missing ? Translation.tr("afk is not installed")
                        : !Afk.online ? (Afk.starting ? Translation.tr("Waking afk up…") : Translation.tr("afk is asleep"))
                        : Afk.signedOut ? Translation.tr("Sign in to start")
                        : Afk.context ? Translation.tr("What about it?") : Translation.tr("What are we doing?")
                }
                StyledText {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 320
                    Layout.alignment: Qt.AlignHCenter
                    visible: Afk.signedOut
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    font.pixelSize: Appearance.font.pixelSize.small
                    color: Appearance.colMetadataText
                    text: Translation.tr("afk works with the subscription you already pay for, or with an API key")
                }
                RippleButton {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 8
                    visible: Afk.signedOut
                    implicitWidth: signInRow.implicitWidth + 32
                    implicitHeight: 40
                    buttonRadius: Appearance.rounding.full
                    colBackground: Appearance.colors.colPrimary
                    colBackgroundHover: Appearance.colors.colPrimaryHover
                    colRipple: Appearance.colors.colPrimaryActive
                    onClicked: root.sheet = "signin"
                    contentItem: Item {
                        RowLayout {
                            id: signInRow
                            anchors.centerIn: parent
                            spacing: 8
                            MaterialSymbol { text: "login"; iconSize: Appearance.font.pixelSize.larger; color: Appearance.colors.colOnPrimary }
                            StyledText { text: Translation.tr("Sign in"); font.weight: Font.Medium; color: Appearance.colors.colOnPrimary }
                        }
                    }
                }

                // Asked about something on the screen: one click is often enough.
                Flow {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.maximumWidth: parent.width
                    Layout.preferredWidth: Math.min(parent.width, quick.width)
                    Layout.topMargin: 6
                    visible: Afk.context !== null
                    spacing: 6
                    Row {
                        id: quick
                        spacing: 6
                        Repeater {
                            // what one usually wants from a command's output, a picture, a piece of text
                            model: Afk.context?.kind === "term" ? [["lightbulb", Translation.tr("Explain")], ["build", Translation.tr("Fix it")], ["east", Translation.tr("What next?")]]
                                : Afk.context?.kind === "shot" ? [["lightbulb", Translation.tr("Explain")], ["text_fields", Translation.tr("Write out the text")], ["translate", Translation.tr("Translate")]]
                                : [["lightbulb", Translation.tr("Explain")], ["build", Translation.tr("Fix it")], ["translate", Translation.tr("Translate")], ["short_text", Translation.tr("Shorten")]]
                            RippleButton {
                                id: quickButton
                                required property var modelData
                                implicitWidth: quickRow.implicitWidth + 22
                                implicitHeight: 34
                                buttonRadius: Appearance.rounding.full
                                colBackground: Appearance.colors.colSecondaryContainer
                                colBackgroundHover: Appearance.colors.colSecondaryContainerHover
                                onClicked: Afk.send(modelData[1])
                                contentItem: Item {
                                    RowLayout {
                                        id: quickRow
                                        anchors.centerIn: parent
                                        spacing: 5
                                        MaterialSymbol { text: quickButton.modelData[0]; iconSize: Appearance.font.pixelSize.normal; color: Appearance.colors.colOnSecondaryContainer }
                                        StyledText { text: quickButton.modelData[1]; font.pixelSize: Appearance.font.pixelSize.smaller; color: Appearance.colors.colOnSecondaryContainer }
                                    }
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    visible: !Afk.context && !Afk.signedOut && recent.count > 0
                    Layout.fillWidth: true
                    Layout.maximumWidth: 420
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 14
                    spacing: 2
                    Repeater {
                        id: recent
                        model: Afk.sessions.slice(0, 4)
                        RippleButton {
                            id: recentRow
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            implicitHeight: 44
                            buttonRadiusTop: index === 0 ? Appearance.rounding.normal : Appearance.rounding.unsharpenmore
                            buttonRadiusBottom: index === recent.count - 1 ? Appearance.rounding.normal : Appearance.rounding.unsharpenmore
                            colBackground: Appearance.colors.colLayer2
                            colBackgroundHover: Appearance.colLayer2Hover
                            onClicked: Afk.openSession(modelData.id)
                            contentItem: RowLayout {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 14 }
                                spacing: 10
                                MaterialSymbol {
                                    visible: !recentRow.modelData.running
                                    text: Afk.iconFor(recentRow.modelData)
                                    iconSize: Appearance.font.pixelSize.larger
                                    color: Appearance.colSecondaryActionIcon
                                }
                                MaterialLoadingIndicator { visible: recentRow.modelData.running; loading: visible; implicitSize: 20 }
                                StyledText {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: Afk.nameFor(recentRow.modelData)
                                    font.pixelSize: Appearance.font.pixelSize.small
                                    color: Appearance.colors.colOnLayer2
                                }
                                Rectangle {
                                    visible: Afk.unseen[recentRow.modelData.id] ?? false
                                    implicitWidth: 8; implicitHeight: 8; radius: 4
                                    color: Appearance.colors.colPrimary
                                }
                                StyledText {
                                    text: Afk.ago(recentRow.modelData.updated)
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colMetadataText
                                }
                            }
                        }
                    }
                }
            }

            // ── Sheets ──────────────────────────────────────────────────
            AfkPicker {
                z: 5
                anchors.fill: parent
                open: root.sheet === "sessions"
                icon: "forum"
                title: Translation.tr("Sessions")
                placeholder: Translation.tr("Search sessions")
                renamable: true
                rows: open || visible ? Afk.sessions.map(s => ({
                    id: s.id, title: Afk.nameFor(s), icon: Afk.iconFor(s), busy: s.running,
                    hint: s.running ? "" : Afk.ago(s.updated), active: s.id === Afk.sid, fresh: Afk.unseen[s.id] ?? false
                })) : []
                onPicked: id => {
                    Afk.openSession(id)
                    root.closeSheet()
                }
                onRenamed: (id, name) => Afk.rename(id, name)
                onRequestClose: root.closeSheet()
            }

            AfkPicker {
                z: 5
                anchors.fill: parent
                open: root.sheet === "models"
                icon: "neurology"
                title: Translation.tr("Model")
                placeholder: Translation.tr("Search models")
                rows: {
                    if (!open && !visible) return []
                    const out = []
                    for (const p of Afk.providers) for (const m of p.models) out.push({
                        id: `${p.id}/${m.id}`, title: m.name || m.id, section: p.name, logo: root.logoFor(p.id),
                        hint: m.window >= 1000000 ? `${Math.round(m.window / 100000) / 10}M` : m.window > 0 ? `${Math.round(m.window / 1000)}k` : "",
                        active: `${p.id}/${m.id}` === Afk.modelKey
                    })
                    return out
                }
                onPicked: id => {
                    Afk.setModel(id)
                    root.closeSheet()
                }
                actions: RippleButton {
                    implicitWidth: accountsRow.implicitWidth + 20
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    onClicked: root.sheet = "signin"
                    contentItem: Item {
                        RowLayout {
                            id: accountsRow
                            anchors.centerIn: parent
                            spacing: 6
                            MaterialSymbol { text: "key"; iconSize: Appearance.font.pixelSize.normal; color: Appearance.colors.colOnLayer1 }
                            StyledText { text: Translation.tr("Accounts"); font.pixelSize: Appearance.font.pixelSize.smaller; color: Appearance.colors.colOnLayer1 }
                        }
                    }
                }
                onRequestClose: root.closeSheet()
                footer: Component {
                    ColumnLayout {
                        spacing: 6
                        StyledText {
                            Layout.leftMargin: 4
                            text: Translation.tr("Reasoning")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colMetadataText
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: 2
                            Repeater {
                                id: levels
                                model: Afk.levels
                                SelectionGroupButton {
                                    required property string modelData
                                    required property int index
                                    leftmost: index === 0
                                    rightmost: index === levels.count - 1
                                    buttonText: Afk.levelName(modelData)
                                    toggled: modelData === Afk.thinking
                                    onClicked: Afk.setThinking(modelData)
                                }
                            }
                        }
                    }
                }
            }

            AfkPicker {
                z: 5
                anchors.fill: parent
                open: root.sheet === "folders"
                icon: "folder_open"
                title: Translation.tr("Where to work")
                placeholder: Translation.tr("Search folders")
                rows: [{ id: Quickshell.env("HOME"), title: "~", icon: "home", active: Afk.workdir === Quickshell.env("HOME") }].concat(folders.found.map(path => ({
                    id: path, title: Afk.tilde(path), icon: "folder", active: Afk.workdir === path
                })))
                onOpenChanged: if (open) folders.running = true
                onPicked: id => {
                    if (Afk.sid) Afk.newSession(id)
                    else Afk.workdir = id
                    root.closeSheet()
                }
                onRequestClose: root.closeSheet()
            }
            Process {
                id: folders
                property var found: []
                command: ["sh", "-c", 'cd || exit; { ls -1dt Projects/*/ projects/*/ src/*/; ls -1dt */; } 2>/dev/null | sed "s|^|$HOME/|; s|/$||"']
                stdout: StdioCollector { onStreamFinished: folders.found = text.split("\n").filter(Boolean) }
            }

            Limits { z: 5; anchors.fill: parent }

            // Subscriptions sign in through the browser; the rest take an API key.
            AfkPicker {
                id: signin
                z: 5
                anchors.fill: parent
                open: root.sheet === "signin"
                icon: "key"
                title: Translation.tr("Sign in")
                placeholder: Translation.tr("Search providers")
                property string keyFor: ""
                property string keyName: ""
                property string keyError: ""
                onOpenChanged: {
                    if (open) Afk.refreshAccounts()
                    else {
                        keyFor = ""
                        keyError = ""
                        if (Afk.signing) Afk.cancelSignIn()
                    }
                }
                rows: {
                    if (!open && !visible) return []
                    const subs = Afk.accounts.filter(a => a.account), keys = Afk.accounts.filter(a => !a.account)
                    return subs.map(a => ({
                        id: "account:" + a.id, title: a.name, section: Translation.tr("Your subscription, in the browser"),
                        icon: "open_in_new", mark: root.logoFor(a.id), hint: a.has ? Translation.tr("Signed in") : "",
                        active: Afk.signing?.provider === a.id
                    })).concat(keys.map(a => ({
                        id: "key:" + a.id, title: a.name, section: Translation.tr("An API key"),
                        icon: "key", mark: root.logoFor(a.id), hint: a.has ? (a.stored ? Translation.tr("Key saved") : Translation.tr("From %1").arg(a.env?.[0] ?? "")) : "",
                        active: signin.keyFor === a.id
                    })))
                }
                onPicked: id => {
                    const cut = id.indexOf(":"), kind = id.slice(0, cut), provider = id.slice(cut + 1)
                    const a = Afk.accounts.find(x => x.id === provider && x.account === (kind === "account"))
                    if (kind === "account") {
                        signin.keyFor = ""
                        Afk.signIn(provider, a?.name ?? provider)
                    } else {
                        if (Afk.signing) Afk.cancelSignIn()
                        signin.keyError = ""
                        signin.keyName = a?.name ?? provider
                        signin.keyFor = provider
                    }
                }
                onRequestClose: root.closeSheet()
                Connections {
                    target: Afk
                    function onSignedIn() { if (root.sheet === "signin") root.closeSheet() }
                }
                footer: Component {
                    ColumnLayout {
                        spacing: 8
                        // waiting for the browser
                        Rectangle {
                            Layout.fillWidth: true
                            visible: Afk.signing !== null
                            implicitHeight: waitColumn.implicitHeight + 24
                            radius: Appearance.rounding.normal
                            color: Afk.signing?.error ? Appearance.colors.colErrorContainer : Appearance.colors.colSecondaryContainer
                            ColumnLayout {
                                id: waitColumn
                                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; margins: 12 }
                                spacing: 8
                                RowLayout {
                                    spacing: 10
                                    MaterialLoadingIndicator {
                                        visible: !Afk.signing?.error
                                        loading: visible
                                        implicitSize: 22
                                    }
                                    MaterialSymbol {
                                        visible: !!Afk.signing?.error
                                        text: "error"
                                        iconSize: Appearance.font.pixelSize.larger
                                        color: Appearance.colors.colOnErrorContainer
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        wrapMode: Text.Wrap
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        color: Afk.signing?.error ? Appearance.colors.colOnErrorContainer : Appearance.colors.colOnSecondaryContainer
                                        text: Afk.signing?.error ? Afk.signing.error
                                            : !Afk.signing?.url ? Translation.tr("Opening %1…").arg(Afk.signing?.name ?? "")
                                            : Afk.signing?.code ? Translation.tr("Enter this code on the %1 page in the browser").arg(Afk.signing?.name ?? "")
                                            : Translation.tr("Finish signing in to %1 in the browser").arg(Afk.signing?.name ?? "")
                                    }
                                }
                                RowLayout {
                                    visible: !!Afk.signing?.code
                                    spacing: 8
                                    StyledText {
                                        text: Afk.signing?.code ?? ""
                                        font.family: Appearance.font.family.monospace
                                        font.pixelSize: Appearance.font.pixelSize.huge
                                        font.letterSpacing: 2
                                        color: Appearance.colors.colOnSecondaryContainer
                                    }
                                    RippleButton {
                                        implicitWidth: 30
                                        implicitHeight: 30
                                        buttonRadius: Appearance.rounding.full
                                        onClicked: Quickshell.clipboardText = Afk.signing?.code ?? ""
                                        contentItem: MaterialSymbol { anchors.centerIn: parent; text: "content_copy"; iconSize: Appearance.font.pixelSize.normal; color: Appearance.colors.colOnSecondaryContainer }
                                    }
                                }
                                RowLayout {
                                    spacing: 6
                                    DialogButton {
                                        visible: !!Afk.signing?.url && !Afk.signing?.error
                                        buttonText: Translation.tr("Open the page again")
                                        onClicked: Qt.openUrlExternally(Afk.signing.url)
                                    }
                                    Item { Layout.fillWidth: true }
                                    DialogButton {
                                        buttonText: Afk.signing?.error ? Translation.tr("Close") : Translation.tr("Cancel")
                                        onClicked: Afk.cancelSignIn()
                                    }
                                }
                            }
                        }
                        // an API key
                        ColumnLayout {
                            Layout.fillWidth: true
                            visible: signin.keyFor !== ""
                            spacing: 6
                            StyledText {
                                Layout.leftMargin: 4
                                text: signin.keyError || Translation.tr("The %1 key, kept in ~/.afk/auth.json").arg(signin.keyName)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: signin.keyError ? Appearance.colors.colError : Appearance.colMetadataText
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 40
                                radius: Appearance.rounding.full
                                color: Appearance.colors.colLayer2
                                RowLayout {
                                    anchors { fill: parent; leftMargin: 12; rightMargin: 4 }
                                    spacing: 8
                                    MaterialSymbol { text: "key"; iconSize: Appearance.font.pixelSize.larger; color: Appearance.colMetadataText }
                                    StyledTextInput {
                                        id: keyInput
                                        Layout.fillWidth: true
                                        clip: true
                                        echoMode: TextInput.Password
                                        color: Appearance.colors.colOnLayer2
                                        font.pixelSize: Appearance.font.pixelSize.small
                                        onVisibleChanged: if (visible) { text = ""; forceActiveFocus() }
                                        Keys.onReturnPressed: keyButton.clicked()
                                        Keys.onEscapePressed: signin.keyFor = ""
                                        StyledText {
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: !keyInput.text
                                            text: Translation.tr("Paste the key")
                                            font.pixelSize: Appearance.font.pixelSize.small
                                            color: Appearance.colMetadataText
                                        }
                                    }
                                    RippleButton {
                                        id: keyButton
                                        implicitWidth: 32
                                        implicitHeight: 32
                                        buttonRadius: Appearance.rounding.full
                                        enabled: keyInput.text.trim() !== ""
                                        colBackground: enabled ? Appearance.colors.colPrimary : "transparent"
                                        colBackgroundHover: Appearance.colors.colPrimaryHover
                                        onClicked: Afk.setKey(signin.keyFor, keyInput.text, err => {
                                            if (err) signin.keyError = err
                                            else {
                                                signin.keyFor = ""
                                                root.closeSheet()
                                            }
                                        })
                                        contentItem: MaterialSymbol {
                                            anchors.centerIn: parent
                                            text: "arrow_upward"
                                            iconSize: Appearance.font.pixelSize.larger
                                            color: keyButton.enabled ? Appearance.colors.colOnPrimary : Appearance.colMetadataText
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ── What would go wrong silently ────────────────────────────────
        Rectangle {
            Layout.fillWidth: true
            visible: Afk.notice !== ""
            implicitHeight: noticeText.implicitHeight + 14
            radius: Appearance.rounding.small
            color: Appearance.colors.colErrorContainer
            StyledText {
                id: noticeText
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 12; rightMargin: 12 }
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: Afk.notice
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: Appearance.colors.colOnErrorContainer
            }
        }

        FlowButtonGroup {
            Layout.fillWidth: true
            visible: root.suggestions.length > 0
            spacing: 4
            Repeater {
                model: root.suggestions
                ApiCommandButton {
                    id: suggestion
                    required property var modelData
                    required property int index
                    bounce: false
                    colBackground: index === root.suggested ? Appearance.colors.colSecondaryContainerHover : Appearance.colors.colSecondaryContainer
                    buttonText: `/${modelData.name}`
                    onHoveredChanged: if (hovered) root.suggested = index
                    onClicked: { root.suggested = index; root.submit() }
                    StyledToolTip { text: suggestion.modelData.description }
                }
            }
        }

        // ── Input ───────────────────────────────────────────────────────
        Rectangle {
            id: plate
            Layout.fillWidth: true
            radius: Appearance.rounding.normal - root.padding
            color: Appearance.angelEverywhere ? Appearance.angel.colGlassCard
                : Appearance.auroraEverywhere ? Appearance.aurora.colElevatedSurface : Appearance.colors.colLayer2
            implicitHeight: plateColumn.implicitHeight + 10
            clip: true
            Behavior on implicitHeight {
                enabled: Appearance.animationsEnabled
                NumberAnimation { duration: Appearance.animation.elementMoveFast.duration; easing.type: Appearance.animation.elementMoveFast.type; easing.bezierCurve: Appearance.animation.elementMoveFast.bezierCurve }
            }
            DropArea {
                anchors.fill: parent
                onDropped: drop => {
                    for (const url of drop.urls) Afk.attach(url.toString())
                    drop.accept()
                }
            }

            ColumnLayout {
                id: plateColumn
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 5 }
                spacing: 4

                Flow {
                    Layout.fillWidth: true
                    Layout.leftMargin: 3
                    Layout.topMargin: 3
                    visible: Afk.context !== null || Afk.files.length > 0 || Afk.queued !== null
                    spacing: 4
                    Chip {
                        visible: Afk.queued !== null
                        icon: "schedule_send"
                        label: Translation.tr("Next: %1").arg((Afk.queued?.text ?? "").split("\n")[0])
                        onRemoved: {
                            if (!input.text) input.text = Afk.splitContext(Afk.queued.text).text
                            Afk.queued = null
                        }
                    }
                    Chip {
                        visible: Afk.context !== null
                        // a command's output is named by the command
                        readonly property string command: Afk.context?.kind === "term" && Afk.context.text?.startsWith("$ ") ? Afk.context.text.slice(2, Afk.context.text.indexOf("\n")) : ""
                        icon: command ? "terminal" : Afk.context?.text ? "format_quote" : "web_asset"
                        label: {
                            const c = Afk.context
                            if (!c) return ""
                            const from = c.app || Translation.tr("the screen")
                            if (command) return command
                            return c.text ? Translation.tr("%1 characters from %2").arg(c.text.length).arg(from) : from
                        }
                        onRemoved: Afk.context = null
                    }
                    Repeater {
                        model: Afk.files
                        Chip {
                            required property string modelData
                            readonly property bool picture: /\.(png|jpe?g|webp|gif|avif)$/i.test(modelData)
                            icon: picture ? "image" : "draft"
                            preview: picture ? "file://" + modelData.split("/").map(encodeURIComponent).join("/") : ""
                            label: modelData.split("/").pop()
                            onRemoved: Afk.detach(modelData)
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    ScrollView {
                        Layout.fillWidth: true
                        Layout.minimumHeight: 40
                        Layout.maximumHeight: 170
                        ScrollBar.vertical.policy: ScrollBar.AsNeeded
                        StyledTextArea {
                            id: input
                            wrapMode: TextArea.Wrap
                            padding: 10
                            background: null
                            color: Appearance.colors.colOnLayer2
                            placeholderText: Afk.running ? Translation.tr("Say what to do next…")
                                : Afk.sid ? Translation.tr("Go on…") : Translation.tr("Ask afk for anything")

                            Keys.onPressed: event => {
                                if (root.shortcut(event)) {
                                    event.accepted = true
                                    return
                                }
                                const enter = event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                                if (enter && (event.modifiers & Qt.ShiftModifier)) {
                                    input.insert(input.cursorPosition, "\n")
                                    event.accepted = true
                                } else if (enter) {
                                    root.submit()
                                    event.accepted = true
                                } else if (root.suggestions.length && (event.key === Qt.Key_Tab || event.key === Qt.Key_Down || event.key === Qt.Key_Right)) {
                                    root.suggested = (root.suggested + 1) % root.suggestions.length
                                    event.accepted = true
                                } else if (root.suggestions.length && (event.key === Qt.Key_Up || event.key === Qt.Key_Left)) {
                                    root.suggested = (root.suggested + root.suggestions.length - 1) % root.suggestions.length
                                    event.accepted = true
                                } else if (event.matches(StandardKey.Paste) || (event.modifiers === Qt.ControlModifier && event.key === Qt.Key_V)) {
                                    paste.running = true
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Up && !input.text && Afk.items.length) {
                                    const mine = Afk.items.filter(i => i.kind === "user")
                                    if (mine.length) input.text = Afk.splitContext(mine[mine.length - 1].text).text
                                    input.cursorPosition = input.length
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Escape && (Afk.context || Afk.files.length)) {
                                    Afk.context = null
                                    Afk.files = []
                                    event.accepted = true
                                }
                            }
                        }
                    }
                    RippleButton {
                        Layout.alignment: Qt.AlignBottom
                        implicitWidth: 40
                        implicitHeight: 40
                        buttonRadius: Appearance.rounding.small
                        toggled: root.dictating
                        colBackgroundHover: Appearance.colLayer2Hover
                        colBackgroundToggled: Appearance.colors.colError
                        onClicked: Dictation.toggle(root.hear)
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            iconSize: 22
                            color: root.dictating ? Appearance.colors.colOnError : Appearance.colors.colOnLayer2
                            text: root.dictating ? (Dictation.phase === "reading" ? "graphic_eq" : "stop") : "mic"
                        }
                        StyledToolTip { text: root.dictating ? Translation.tr("Stop recording") : Translation.tr("Speak") }
                    }
                    RippleButton {
                        id: sendButton
                        readonly property bool stops: Afk.running && !input.text
                        Layout.alignment: Qt.AlignBottom
                        implicitWidth: 40
                        implicitHeight: 40
                        buttonRadius: stops ? Appearance.rounding.full : Appearance.rounding.small
                        enabled: stops || input.text.trim().length > 0 || Afk.files.length > 0
                        toggled: enabled
                        colBackgroundToggled: Appearance.colors.colPrimary
                        colBackgroundToggledHover: Appearance.colors.colPrimaryHover
                        onClicked: stops ? Afk.stop() : root.submit()
                        Behavior on buttonRadius { enabled: Appearance.animationsEnabled; NumberAnimation { duration: 200 } }
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            iconSize: 22
                            fill: sendButton.stops ? 1 : 0
                            color: sendButton.enabled ? Appearance.colors.colOnPrimary : Appearance.colors.colOnLayer2Disabled
                            text: sendButton.stops ? "stop" : Afk.running ? "schedule_send" : "arrow_upward"
                        }
                        StyledToolTip { text: sendButton.stops ? Translation.tr("Stop · Ctrl+C") : Afk.running ? Translation.tr("Send after this turn") : Translation.tr("Send") }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 2

                    MouseArea {
                        id: modelChip
                        Layout.maximumWidth: root.width * 0.62
                        implicitWidth: modelRow.implicitWidth + 14
                        implicitHeight: 28
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.sheet = Afk.signedOut ? "signin" : "models"
                        Rectangle {
                            anchors.fill: parent
                            radius: Appearance.rounding.small
                            color: modelChip.containsMouse ? Appearance.colLayer2Hover : "transparent"
                        }
                        RowLayout {
                            id: modelRow
                            anchors { fill: parent; leftMargin: 7; rightMargin: 7 }
                            spacing: 6
                            CustomIcon {
                                readonly property string key: root.logoFor(Afk.modelKey.split("/")[0])
                                visible: key !== ""
                                implicitWidth: 14
                                implicitHeight: 14
                                width: 14
                                height: 14
                                iconFolder: ""
                                source: key
                                colorize: true
                                color: Appearance.colSecondaryActionIcon
                            }
                            StyledText {
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: Afk.signedOut ? Translation.tr("Sign in") : Afk.modelName || Translation.tr("Choose a model")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colOnLayer2
                            }
                            StyledText {
                                visible: Afk.modelName !== ""
                                text: Afk.levelName(Afk.thinking)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colMetadataText
                            }
                        }
                        StyledToolTip {
                            extraVisibleCondition: false
                            alternativeVisibleCondition: modelChip.containsMouse
                            text: Translation.tr("Model and reasoning · Ctrl+M")
                        }
                    }
                    ApiInputBoxIndicator {
                        visible: Afk.sid === ""
                        icon: "folder_open"
                        text: Afk.tilde(Afk.workdir).split("/").pop()
                        maximumTextWidth: 110
                        showDisclosure: false
                        tooltipText: Translation.tr("Works in %1").arg(Afk.tilde(Afk.workdir))
                        clickAction: () => root.sheet = "folders"
                    }
                    Item { Layout.fillWidth: true }
                    ApiInputBoxIndicator {
                        icon: "screenshot_region"
                        showDisclosure: false
                        tooltipText: Translation.tr("Show a piece of the screen")
                        clickAction: () => Afk.shoot()
                    }
                    ApiInputBoxIndicator {
                        icon: "attach_file"
                        showDisclosure: false
                        tooltipText: Translation.tr("Attach files")
                        clickAction: () => Afk.browse()
                    }
                }
            }
        }
    }

    // A picture goes in as a file, files as files, the rest as text.
    Process {
        id: paste
        command: ["sh", "-c", `
            types=$(wl-paste --list-types 2>/dev/null)
            if printf '%s\n' "$types" | grep -qx 'text/uri-list'; then
                uris=$(wl-paste --no-newline --type text/uri-list 2>/dev/null | grep '^file://' || true)
                if [ -n "$uris" ]; then echo files; printf '%s\n' "$uris"; exit; fi
            fi
            mime=
            for m in image/png image/jpeg image/webp image/gif image/avif; do
                if printf '%s\n' "$types" | grep -qx "$m"; then mime=$m; break; fi
            done
            if [ -n "$mime" ]; then
                ext=${mime#image/}; [ "$ext" = jpeg ] && ext=jpg
                mkdir -p "$1/files"; dir=$(mktemp -d "$1/files/XXXXXX")
                if wl-paste --type "$mime" > "$dir/pasted.$ext" 2>/dev/null && [ -s "$dir/pasted.$ext" ]; then
                    echo files; echo "$dir/pasted.$ext"; exit
                fi
                rm -rf "$dir"
            fi
            echo text; wl-paste --no-newline --type text 2>/dev/null`, "paste", Afk.home]
        stdout: StdioCollector {
            onStreamFinished: {
                const cut = text.indexOf("\n"), what = text.slice(0, cut), rest = text.slice(cut + 1)
                if (what === "files") {
                    for (const line of rest.split(/\r?\n/)) if (line && !line.startsWith("#")) Afk.attach(line)
                } else if (rest) {
                    if (input.selectedText) input.remove(input.selectionStart, input.selectionEnd)
                    input.insert(input.cursorPosition, rest)
                }
            }
        }
    }

    readonly property var logos: ({
        anthropic: "claude", antigravity: "antigravity", cerebras: "cerebras", copilot: "githubcopilot", deepseek: "deepseek",
        "fireworks-ai": "fireworks", "github-copilot": "githubcopilot", google: "gemini", "google-vertex": "gemini", groq: "groq",
        mistral: "mistral", moonshotai: "moonshot", nvidia: "nvidia", openai: "openai", "openai-codex": "openai", openrouter: "openrouter",
        togetherai: "together", xai: "grok", zai: "zai"
    })
    function logoFor(provider: string): string {
        const name = root.logos[provider]
        return name ? Qt.resolvedUrl(`assets/logo-${name}.svg`).toString() : ""
    }

    component Chip: Rectangle {
        id: chip
        property string icon
        property string label
        property string preview: ""
        signal removed()
        implicitWidth: Math.min(plate.width - 20, chipRow.implicitWidth + (preview ? 10 : 16))
        implicitHeight: preview ? 44 : 30
        radius: Appearance.rounding.small
        color: Appearance.colors.colSecondaryContainer
        RowLayout {
            id: chipRow
            anchors { fill: parent; leftMargin: chip.preview ? 4 : 10; rightMargin: 6 }
            spacing: 6
            Image {
                id: thumb
                visible: chip.preview !== ""
                source: chip.preview
                asynchronous: true
                sourceSize.height: 72
                fillMode: Image.PreserveAspectCrop
                Layout.preferredWidth: 52
                Layout.preferredHeight: 36
                layer.enabled: true
                layer.effect: OpacityMask { maskSource: Rectangle { width: thumb.width; height: thumb.height; radius: Appearance.rounding.verysmall } }
            }
            MaterialSymbol {
                visible: chip.preview === ""
                text: chip.icon
                iconSize: Appearance.font.pixelSize.normal
                color: Appearance.colors.colOnSecondaryContainer
            }
            StyledText {
                Layout.fillWidth: true
                Layout.maximumWidth: 260
                elide: Text.ElideMiddle
                textFormat: Text.PlainText
                text: chip.label
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: Appearance.colors.colOnSecondaryContainer
            }
            RippleButton {
                implicitWidth: 22
                implicitHeight: 22
                buttonRadius: Appearance.rounding.full
                colBackgroundHover: Appearance.colors.colSecondaryContainerActive
                onClicked: chip.removed()
                contentItem: MaterialSymbol {
                    anchors.centerIn: parent
                    text: "close"
                    iconSize: Appearance.font.pixelSize.small
                    color: Appearance.colors.colOnSecondaryContainer
                }
            }
        }
    }

    component Limits: Rectangle {
        id: limits
        readonly property bool open: root.sheet === "limits"
        visible: opacity > 0
        opacity: open ? 1 : 0
        Behavior on opacity { enabled: Appearance.animationsEnabled; NumberAnimation { duration: Appearance.animation.elementMoveFast.duration } }
        radius: Appearance.rounding.normal
        color: Appearance.colors.colLayer1Base
        onOpenChanged: if (open) Afk.refreshLimits()
        MouseArea { anchors.fill: parent; hoverEnabled: true; onWheel: event => event.accepted = true }

        ColumnLayout {
            anchors { fill: parent; margins: 10 }
            spacing: 10
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                MaterialSymbol { text: "speed"; iconSize: Appearance.font.pixelSize.huge; color: Appearance.colors.colOnLayer1 }
                StyledText { Layout.fillWidth: true; text: Translation.tr("What is left"); font.pixelSize: Appearance.font.pixelSize.large; color: Appearance.colors.colOnLayer1 }
                MaterialLoadingIndicator { visible: Afk.limitsLoading; loading: visible; implicitSize: 26 }
                RippleButton {
                    implicitWidth: 30; implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    onClicked: root.closeSheet()
                    contentItem: MaterialSymbol { anchors.centerIn: parent; text: "close"; iconSize: Appearance.font.pixelSize.large; color: Appearance.colors.colOnLayer1 }
                }
            }
            StyledFlickable {
                id: limitsFlick
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentHeight: limitsColumn.implicitHeight
                ColumnLayout {
                    id: limitsColumn
                    width: limitsFlick.width
                    spacing: 8
                    Bar {
                        visible: Afk.meter?.window > 0
                        name: Translation.tr("This session")
                        windows: [{ label: Translation.tr("context"), used_pct: Afk.contextPct, resets: 0 }]
                    }
                    Repeater {
                        model: Afk.limits
                        Bar {
                            required property var modelData
                            name: modelData.name + (modelData.plan ? ` · ${modelData.plan}` : "")
                            windows: modelData.windows ?? []
                            error: modelData.error ?? ""
                        }
                    }
                    StyledText {
                        visible: !Afk.limitsLoading && Afk.limits.length === 0
                        Layout.fillWidth: true
                        Layout.topMargin: 20
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                        text: Translation.tr("No provider here reports limits")
                        color: Appearance.colMetadataText
                    }
                }
            }
        }
    }

    component Bar: Rectangle {
        id: bar
        property string name
        property var windows: []
        property string error: ""
        Layout.fillWidth: true
        implicitHeight: barColumn.implicitHeight + 24
        radius: Appearance.rounding.normal
        color: Appearance.colors.colLayer2
        ColumnLayout {
            id: barColumn
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
            spacing: 8
            StyledText { text: bar.name; font.pixelSize: Appearance.font.pixelSize.small; font.weight: Font.Medium; color: Appearance.colors.colOnLayer2 }
            StyledText {
                visible: bar.error !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                text: bar.error
                font.pixelSize: Appearance.font.pixelSize.smaller
                color: Appearance.colMetadataText
            }
            Repeater {
                model: bar.windows
                ColumnLayout {
                    id: line
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 4
                    RowLayout {
                        Layout.fillWidth: true
                        StyledText { Layout.fillWidth: true; text: line.modelData.label; font.pixelSize: Appearance.font.pixelSize.smaller; color: Appearance.colMetadataText }
                        StyledText {
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colMetadataText
                            text: {
                                const w = line.modelData
                                const used = w.used_pct >= 0 ? `${Math.round(w.used_pct)}%` : `${w.used ?? 0}${w.unit ? " " + w.unit : ""}`
                                if (!w.resets) return used
                                return `${used} · ${Translation.tr("resets in %1").arg(Afk.span(Math.max(0, w.resets - Date.now() / 1000)))}`
                            }
                        }
                    }
                    StyledProgressBar {
                        visible: line.modelData.used_pct >= 0
                        Layout.fillWidth: true
                        value: Math.min(1, Math.max(0, line.modelData.used_pct / 100))
                        highlightColor: line.modelData.used_pct >= 85 ? Appearance.colors.colError : Appearance.colors.colPrimary
                    }
                }
            }
        }
    }
}
