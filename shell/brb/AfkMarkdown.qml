pragma ComponentBehavior: Bound

import qs.modules.common
import qs.modules.common.functions
import qs.modules.ii.sidebarLeft.aiChat
import QtQuick
import QtQuick.Layouts

/**
 * What a model wrote, the way the panel shows answers: text with its markdown,
 * code in blocks. The same everywhere afk talks: the panel, the quick ask card,
 * Transform, the work it narrates.
 */
ColumnLayout {
    id: root
    property string text: ""
    property bool done: true
    property bool thinking: false
    // the blocks read done and thinking from here: the answer's own entry when
    // there is one, else these
    property var entry: null
    readonly property QtObject own: QtObject {
        property bool done: root.done
        property bool thinking: root.thinking
    }
    // A fence that is still being written would show its language as code.
    readonly property var blocks: StringUtils.splitMarkdownBlocks(root.done ? root.text
        : root.text.replace(/\n`{1,3}[\w+-]*$/, ""))
    spacing: 4

    Repeater {
        model: root.blocks.length
        delegate: Loader {
            id: block
            required property int index
            readonly property var part: root.blocks[index] ?? ({})
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            sourceComponent: part.type === "code" ? codeComponent : textComponent
            Component {
                id: codeComponent
                MessageCodeBlock {
                    enableMouseSelection: true
                    segmentContent: (block.part.content ?? "").replace(/\n+$/, "")
                    segmentLang: block.part.lang || "txt"
                    messageData: root.entry ?? root.own
                }
            }
            Component {
                id: textComponent
                MessageTextBlock {
                    enableMouseSelection: true
                    segmentContent: block.part.content ?? ""
                    messageData: root.entry ?? root.own
                    done: root.done
                    forceDisableChunkSplitting: true
                }
            }
        }
    }
}
