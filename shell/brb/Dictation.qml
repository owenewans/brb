pragma Singleton
pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Speech to text on this machine: the `dictate` program listens and reads, this decides where the words go.
 * They land in the window that was in front when the person started talking, or in whoever asked (`start(handler)`).
 */
Singleton {
    id: root

    property string phase: "idle"       // idle | listening | reading | done | failed
    property string message: ""
    property var levels: []
    readonly property int bars: 36
    readonly property bool active: phase === "listening" || phase === "reading"
    property int seconds: 0
    property string to: ""              // who the words are for, when not the window in front
    property var _handler: null
    property var _window: null

    function toggle(handler, to): void { root.phase === "listening" ? root.stop() : root.start(handler, to) }
    function start(handler, to): void {
        if (root.active) return
        if (Audio.micMuted) {
            root._fail(Translation.tr("The microphone is off"))
            return
        }
        hide.stop()
        root._handler = typeof handler === "function" ? handler : null
        root.to = root._handler ? (to ?? "") : ""
        root._window = NiriService.activeWindow
        root.levels = Array(root.bars).fill(0)
        root.seconds = 0
        root.message = ""
        root.phase = "listening"
        Audio.playEvent("toggleOn")
        root._say("start")
    }
    function stop(): void {
        if (root.phase !== "listening") return
        root.phase = "reading"
        root._say("stop")
    }
    function cancel(): void {
        if (root.phase === "listening") root._say("cancel")
        root._handler = null
        root.phase = "idle"
    }

    function _say(command: string): void {
        if (!engine.running) engine.running = true
        engine.write(command + "\n")
    }
    function _fail(text: string): void {
        root.message = text
        root.phase = "failed"
        Audio.playEvent("error")
        hide.interval = 3000
        hide.restart()
    }
    function _heard(text: string): void {
        if (root.phase !== "reading" && root.phase !== "listening") return  // cancelled
        if (!text) {
            root._fail(Translation.tr("Heard nothing"))
            return
        }
        Audio.playEvent("select")
        if (root._handler) {
            root._handler(text)
            root._handler = null
            root.phase = "idle"
            return
        }
        const now = NiriService.activeWindow
        // No window has the keyboard when a panel of the shell has it. afk's own takes the words as they are;
        // any other field of the shell (the search, the quick ask) gets them the way a window does, by its paste key.
        // This used to count as "another window", so words said into afk only ever reached the clipboard.
        if (!now && !root._window && GlobalStates.sidebarLeftOpen && Afk.watching) {
            Afk.heard(text)
            root.message = ""
            hide.interval = 700
            root.phase = "done"
            hide.restart()
            return
        }
        const panel = !now && (GlobalStates.sidebarLeftOpen || GlobalStates.sidebarRightOpen || GlobalStates.overviewOpen
            || GlobalStates.afkSpotlightOpen || GlobalStates.afkTransformOpen || GlobalStates.clipboardOpen)
        const there = now ? now.id === root._window?.id : !root._window && panel
        const keys = !there ? "" : now && ["kitty", "foot", "footclient", "btop"].includes(now.app_id)
            ? "wtype -M ctrl -M shift -k v -m shift -m ctrl" : "wtype -M ctrl -k v -m ctrl"
        Quickshell.execDetached(["sh", "-c", `printf %s "$1" | wl-copy --type text/plain; sleep .05; ${keys}`, "sh", text])
        root.message = there ? "" : now || root._window ? Translation.tr("Another window is in front, so it is in the clipboard")
            : Translation.tr("Nothing to type into, so it is in the clipboard")
        hide.interval = there ? 700 : 3500
        root.phase = "done"
        hide.restart()
    }

    Timer { id: hide; onTriggered: root.phase = "idle" }
    Timer {     // the model is big: have it in the disk cache before the first word of the day
        running: true
        interval: 30000
        onTriggered: Quickshell.execDetached(["sh", "-c", "for d in ~/.local/share/brb/speech /usr/share/brb/speech; do [ -f $d/encoder.onnx ] && exec ionice -c3 nice cat $d/encoder.onnx >/dev/null; done"])
    }
    Timer {
        interval: 1000
        repeat: true
        running: root.phase === "listening"
        onTriggered: root.seconds++
    }

    Process {
        id: engine
        command: ["dictate"]
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => {
                let got
                try { got = JSON.parse(line) } catch (e) { return }
                if (got.level !== undefined) {
                    if (root.phase === "listening") root.levels = root.levels.slice(1).concat(got.level)
                } else if (got.text !== undefined) root._heard(got.text)
                else if (got.error !== undefined && root.active) root._fail(got.error)
            }
        }
        onExited: code => { if (root.active) root._fail(code === 127 ? Translation.tr("dictate is not installed") : Translation.tr("Dictation stopped by itself")) }
    }

    IpcHandler {
        target: "dictation"
        function toggle(): void { root.toggle() }
        function start(): void { root.start() }
        function stop(): void { root.stop() }
        function cancel(): void { root.cancel() }
        // Put this text where dictated words would go: into the window in front
        function paste(text: string): void {
            if (root.active) return
            root._handler = null
            root._window = NiriService.activeWindow
            root.phase = "reading"
            root._heard(text)
        }
        function status(): string { return JSON.stringify({ phase: root.phase, message: root.message }) }
    }
}
