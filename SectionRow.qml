import QtQuick
import qs.Commons
import qs.Commons as Commons

// One entry of the sidebar: a small graph (or a glyph), a name and a reading.
Rectangle {
  id: row
  property string title: ""
  property string reading: ""
  property string glyph: ""
  property var values: []
  property real maximum: 100
  property bool current: false
  property bool compact: false       // text only
  signal picked()

  height: Style.space(48)
  radius: Style.cornerRadius
  color: current ? Style.selectedFill : area.containsMouse ? Style.hoverFill : "transparent"

  Item {
    id: thumb
    visible: !row.compact
    anchors { left: parent.left; leftMargin: Style.space(8); verticalCenter: parent.verticalCenter }
    width: Style.space(50)
    height: Style.space(32)
    Graph {
      anchors.fill: parent
      visible: row.glyph === ""
      values: row.values
      maximum: row.maximum
    }
    Label {
      anchors.centerIn: parent
      text: row.glyph
      font.pixelSize: Style.space(20)
    }
  }
  Column {
    anchors { left: row.compact ? parent.left : thumb.right; leftMargin: Style.space(row.compact ? 8 : 10); right: parent.right; rightMargin: Style.space(6); verticalCenter: parent.verticalCenter }
    spacing: Style.space(1)
    Label { width: parent.width; text: row.title; font.pixelSize: Style.font.body; horizontalAlignment: Text.AlignLeft }
    Label { width: parent.width; text: row.reading; dim: true; horizontalAlignment: Text.AlignLeft }
  }
  MouseArea {
    id: area
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: row.picked()
  }
}
