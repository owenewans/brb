import qs.services
import qs.services.deferred
import qs.modules.common
import qs.modules.common.widgets
import QtQuick

/** Click mutes the microphone, right click opens EasyEffects, the wheel sets how loud it is. */
BarButton {
    id: root
    readonly property bool inUse: Privacy.micActive || (Audio?.micBeingAccessed ?? false)
    readonly property int pct: Math.round((Audio.micVolume ?? 0) * 100)
    glyph: Audio.micMuted ? "mic_off" : "mic"
    on: root.inUse && !Audio.micMuted
    alarm: root.inUse && !Audio.micMuted
    onClicked: Audio.toggleMicMute()
    altAction: () => EasyEffects.openWindow()
    middleClickAction: () => EasyEffects.toggle()
    Component.onCompleted: EasyEffects.fetchAvailability?.()

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const delta = event.angleDelta.y > 0 ? 0.05 : -0.05
            const next = Math.max(0, Math.min(1.0, (Audio.micVolume ?? 0) + delta))
            Audio.setSourceVolume(next)
            event.accepted = true
        }
    }

    StyledToolTip {
        text: [
            Audio.micMuted
                ? Translation.tr("Microphone is off")
                : root.inUse
                    ? Translation.tr("Microphone in use · %1%").arg(root.pct)
                    : Translation.tr("Microphone · %1%").arg(root.pct),
            EasyEffects.active ? "EasyEffects" : ""
        ].filter(Boolean).join(" · ")
    }
}
