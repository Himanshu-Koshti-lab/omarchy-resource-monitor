import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons

// A minute of one reading, newest at the right. Always drawn left to right,
// like any time axis. `readout` turns a value into text for the hover label.
Item {
  id: graph
  property var values: []
  property real maximum: 100
  property int capacity: 60
  property bool detailed: false      // grid, axis labels and hover readout
  property color line: Commons.Color.accent
  property color foreground: Commons.Color.popups.text
  property var readout: null
  property var age: null

  LayoutMirroring.enabled: false
  LayoutMirroring.childrenInherit: true

  readonly property real step: width / Math.max(1, capacity - 1)
  function px(index) { return width - (values.length - 1 - index) * step }
  function py(v) { return height - Math.max(0, Math.min(1, v / Math.max(1e-9, maximum))) * height }

  readonly property var points: {
    var out = []
    for (var i = 0; i < values.length; i++) out.push(Qt.point(px(i), py(values[i])))
    return out
  }
  readonly property var area: points.length < 2 ? []
    : [Qt.point(points[0].x, height)].concat(points, [Qt.point(width, height), Qt.point(points[0].x, height)])

  Rectangle {
    anchors.fill: parent
    color: Util.alpha(graph.foreground, 0.04)
    border.width: 1
    border.color: Util.alpha(graph.foreground, graph.detailed ? 0.16 : 0.12)
    radius: Math.min(Style.cornerRadius, Style.space(4))
  }

  Repeater {
    model: graph.detailed ? 3 : 0
    Rectangle {
      required property int index
      y: Math.round(graph.height * (index + 1) / 4)
      width: graph.width
      height: 1
      color: Util.alpha(graph.foreground, 0.07)
    }
  }

  Item {
    anchors.fill: parent
    clip: true
    Shape {
      anchors.fill: parent
      visible: graph.points.length > 1
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: -1
        fillColor: Util.alpha(graph.line, 0.18)
        PathPolyline { path: graph.area }
      }
      ShapePath {
        strokeColor: graph.line
        strokeWidth: graph.detailed ? 2 : 1.5
        fillColor: "transparent"
        joinStyle: ShapePath.RoundJoin
        PathPolyline { path: graph.points }
      }
    }
  }

  HoverHandler { id: hover; enabled: graph.detailed }

  readonly property int hoverIndex: {
    if (!hover.hovered || values.length === 0) return -1
    var i = values.length - 1 - Math.round((width - hover.point.position.x) / step)
    return i >= 0 && i < values.length ? i : -1
  }

  Item {
    visible: graph.hoverIndex >= 0
    readonly property real at: visible ? graph.px(graph.hoverIndex) : 0
    Rectangle {
      x: Math.round(parent.at)
      width: 1
      height: graph.height
      color: Util.alpha(graph.foreground, 0.35)
    }
    Rectangle {
      width: Style.space(8); height: width; radius: width / 2
      x: parent.at - width / 2
      y: (graph.hoverIndex >= 0 ? graph.py(graph.values[graph.hoverIndex]) : 0) - height / 2
      color: graph.line
      border.width: 2
      border.color: Commons.Color.popups.background
    }
    Rectangle {
      width: label.implicitWidth + Style.space(12)
      height: label.implicitHeight + Style.space(8)
      x: parent.at > graph.width / 2 ? parent.at - width - Style.space(8) : parent.at + Style.space(8)
      y: Style.space(8)
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Util.alpha(Commons.Color.tooltip.border, 0.4)
      radius: Math.min(Style.cornerRadius, Style.space(4))
      Text {
        id: label
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: graph.hoverIndex < 0 || !graph.readout ? ""
          : graph.readout(graph.values[graph.hoverIndex]) + "  ·  " + graph.age(graph.values.length - 1 - graph.hoverIndex)
        color: Commons.Color.tooltip.text
        font.family: Style.font.family
        font.pixelSize: Style.font.bodySmall
      }
    }
  }
}
