import QtQuick
import qs.modules.common

/**
 * The afk moon, pixel by pixel. Every pixel breathes on its own while a turn
 * runs, like the one on the project page; at rest it is still and costs nothing.
 */
Item {
    id: root

    property bool alive: false
    property color color: Appearance.colors.colPrimary
    property int cell: 2

    readonly property var pixels: [[4,1,2.18],[3,2,1.09],[4,2,0.22],[2,3,0.00],[3,3,1.53],[1,4,1.31],[2,4,0.44],[3,4,1.96],[1,5,1.75],[2,5,0.87],[3,5,0.00],[4,5,1.53],[1,6,2.18],[2,6,1.31],[3,6,0.44],[4,6,1.96],[1,7,0.22],[2,7,1.75],[3,7,0.87],[4,7,0.00],[5,7,1.53],[2,8,2.18],[3,8,1.31],[4,8,0.44],[5,8,1.96],[6,8,1.09],[7,8,0.22],[8,8,1.75],[9,8,0.87],[3,9,1.75],[4,9,0.87],[5,9,0.00],[6,9,1.53],[7,9,0.65],[8,9,2.18],[4,10,1.31],[5,10,0.44],[6,10,1.96],[7,10,1.09]]

    implicitWidth: cell * 9
    implicitHeight: cell * 10

    property real clock: 0
    Timer {
        interval: 100
        repeat: true
        running: root.alive && root.visible && Appearance.animationsEnabled
        onTriggered: root.clock = (root.clock + 0.1) % 2.4
        onRunningChanged: if (!running) root.clock = 0
    }

    Repeater {
        model: root.pixels
        Rectangle {
            required property var modelData
            x: (modelData[0] - 1) * root.cell
            y: (modelData[1] - 1) * root.cell
            width: root.cell
            height: root.cell
            antialiasing: false
            color: root.color
            opacity: root.alive ? 0.62 + 0.38 * Math.cos(2 * Math.PI * (root.clock + modelData[2]) / 2.4) : 1
        }
    }
}
