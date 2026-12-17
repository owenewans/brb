import qs.services
import qs.services.deferred
import qs.modules.common
import qs.modules.common.widgets
import QtQuick

/** Click mutes the microphone, right click opens EasyEffects, the wheel sets how loud it is. */
BarButton {
    id: root
    readonly property bool inUse: Privacy.micActive || (Audio?.micBeingAccessed ?? false)
    glyph: Audio.micMuted ? "mic_off" : "mic"
    on: root.inUse && !Audio.micMuted
    alarm: root.inUse && !Audio.micMuted
    onClicked: Audio.toggleMicMute()
    altAction: () => EasyEffects.openWindow()
    middleClickAction: () => EasyEffects.toggle()
    Component.onCompleted: EasyEffects.fetchAvailability?.()

    StyledToolTip {
        text: [Audio.micMuted ? Translation.tr("Microphone is off") : root.inUse ? Translation.tr("Someone is listening") : Translation.tr("Microphone is on"),
            EasyEffects.active ? "EasyEffects" : ""].filter(Boolean).join(" · ")
    }
}
