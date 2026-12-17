import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import Quickshell

/** Click turns the VPN on and off, right click opens the card with the servers, subscriptions and speed tests. */
BarButton {
    id: root
    visible: Vpn.available || Vpn.brbInstalled
    glyph: Vpn.blocked ? "gpp_maybe" : Vpn.connected ? "vpn_lock" : "vpn_key_off"
    on: Vpn.connected
    alarm: Vpn.blocked
    busy: Vpn.working
    // with nothing to connect to yet, a click opens the card to paste a subscription into
    onClicked: {
        if (Vpn.working) return
        if (Vpn.available) {
            Audio.playEvent(Vpn.connected ? "toggleOff" : "toggleOn")
            Vpn.toggle()
        } else {
            panel.toggle()
        }
    }
    altAction: () => panel.toggle()

    StyledToolTip {
        extraVisibleCondition: !panel.open
        text: Vpn.errorText || (Vpn.blocked ? Translation.tr("VPN could not connect: %1").arg(Vpn.brb?.error ?? "")
            : Vpn.working ? Translation.tr("Connecting…")
            : Vpn.connected ? Vpn.activeName : Translation.tr("VPN is off · right click for servers"))
    }
    VpnPanel {
        id: panel
        anchorItem: root
    }
}
