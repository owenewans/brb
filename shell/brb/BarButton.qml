import qs.modules.common
import qs.modules.common.widgets
import QtQuick

/** A round button of the bar with one glyph, filled while it is on. */
RippleButton {
    id: root
    property string glyph
    property bool on: false
    property bool alarm: false
    property bool busy: false
    property bool vertical: false
    property color ink: Appearance.colors.colOnLayer1

    implicitWidth: 28
    implicitHeight: 28
    buttonRadius: Appearance.rounding.full
    colBackground: "transparent"
    colBackgroundHover: Appearance.colors.colLayer1Hover

    contentItem: Item {
        MaterialLoadingIndicator {
            anchors.centerIn: parent
            visible: root.busy
            loading: visible
            implicitSize: 22
        }
        MaterialSymbol {
            anchors.centerIn: parent
            visible: !root.busy
            text: root.glyph
            fill: root.on ? 1 : 0
            animateFill: true
            iconSize: Appearance.font.pixelSize.larger
            color: root.alarm ? Appearance.colors.colError : root.ink
        }
    }
}
