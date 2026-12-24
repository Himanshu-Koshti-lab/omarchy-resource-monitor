import QtQuick
import qs.Commons
import qs.Commons as Commons

// The list of keys, over the card's content.
Rectangle {
  id: sheet
  required property var source
  signal dismissed()
  color: Commons.Color.popups.background

  readonly property var entries: [
    ["Tab  /  Shift+Tab", "key.section"],
    ["Alt+1 … 9", "key.jump"],
    ["↑ ↓  PgUp PgDn", "key.select"],
    ["← →  /  Enter", "key.expand"],
    ["Delete, Enter", "key.end"],
    ["Alt+← →", "key.sort"],
    ["Alt+↑ ↓", "key.order"],
    ["Ctrl+G", "key.group"],
    ["Ctrl+F", "key.filter"],
    ["Ctrl+← → ↑ ↓", "key.resize"],
    ["Ctrl++  /  Ctrl+−", "key.zoom"],
    ["Ctrl+0", "key.reset"],
    ["Esc", "key.close"]
  ]

  MouseArea { anchors.fill: parent; onClicked: sheet.dismissed() }
  Flickable {
    id: flick
    anchors.fill: parent
    contentHeight: list.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: contentHeight > height
    Column {
      id: list
      width: flick.width
      spacing: Style.space(7)
      Label { text: sheet.source.str("shortcuts"); font.pixelSize: Style.font.title; font.bold: true }
      Repeater {
        model: sheet.entries
        Item {
          required property var modelData
          width: list.width
          height: keys.implicitHeight
          Label { id: keys; anchors.left: parent.left; width: Style.space(150); text: parent.modelData[0]; horizontalAlignment: Text.AlignLeft }
          Label {
            anchors { left: keys.right; right: parent.right }
            horizontalAlignment: Text.AlignLeft
            text: sheet.source.str(parent.modelData[1])
            dim: true
          }
        }
      }
    }
  }
}
