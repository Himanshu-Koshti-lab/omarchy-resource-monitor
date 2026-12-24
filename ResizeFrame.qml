import QtQuick
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Drag handles around the card. The card hangs from the bar, so only the
// edges that can follow the pointer are offered: the one away from the bar,
// and along the bar whichever side is not held by the edge of the screen.
Item {
  id: frame
  required property var source   // BarWidget: resizeTo, saveSize, resetSize
  required property var popup    // the KeyboardPanel

  LayoutMirroring.enabled: false
  LayoutMirroring.childrenInherit: true

  // Cover the whole card, out over the padding around its content.
  x: -(popup.padding + Border.left(popup.borderSpec))
  y: -(popup.padding + Border.top(popup.borderSpec))
  width: popup.contentWidth
  height: popup.contentHeight

  readonly property bool sideways: popup.barPos === "left" || popup.barPos === "right"
  readonly property int farSide: popup.barPos === "right" || popup.barPos === "bottom" ? -1 : 1
  readonly property real barGap: popup.barThickness + popup.gap
  readonly property real centerX: popup.anchorScreenPos.x + popup.anchorW / 2
  readonly property real centerY: popup.anchorScreenPos.y + popup.anchorH / 2

  function edgeX(side) { return popup.cardOrigin.x + (side > 0 ? popup.contentWidth : 0) }
  function edgeY(side) { return popup.cardOrigin.y + (side > 0 ? popup.contentHeight : 0) }
  function widthFor(side, x) {
    return sideways ? Model.awaySize(x, side, barGap, popup.screenW)
      : Model.alongSize(centerX, x, side, popup.screenW, popup.margin)
  }
  function heightFor(side, y) {
    return sideways ? Model.alongSize(centerY, y, side, popup.screenH, popup.margin)
      : Model.awaySize(y, side, barGap, popup.screenH)
  }
  function movableX(side) {
    return side === 0 || (sideways ? side === farSide : Math.abs(widthFor(side, edgeX(side)) - popup.contentWidth) <= 3)
  }
  function movableY(side) {
    return side === 0 || (sideways ? Math.abs(heightFor(side, edgeY(side)) - popup.contentHeight) <= 3 : side === farSide)
  }

  component Handle: MouseArea {
    id: handle
    property int sx: 0
    property int sy: 0
    readonly property bool corner: sx !== 0 && sy !== 0
    readonly property real thick: Style.space(8)
    readonly property real reach: Style.space(4)      // how far it extends past the card
    readonly property real arm: Style.space(18)       // length of a corner
    readonly property bool lit: containsMouse || pressed
    property point grip: Qt.point(0, 0)

    visible: pressed || (frame.movableX(sx) && frame.movableY(sy))
    x: sx < 0 ? -reach : sx > 0 ? frame.width - width + reach : arm
    y: sy < 0 ? -reach : sy > 0 ? frame.height - height + reach : arm
    width: corner ? arm + reach : sx !== 0 ? thick + reach : frame.width - 2 * arm
    height: corner ? arm + reach : sy !== 0 ? thick + reach : frame.height - 2 * arm
    hoverEnabled: true
    preventStealing: true
    cursorShape: corner ? (sx === sy ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
      : sx !== 0 ? Qt.SizeHorCursor : Qt.SizeVerCursor

    onPressed: function(mouse) {
      var p = mapToItem(null, mouse.x, mouse.y)
      grip = Qt.point(p.x - frame.edgeX(sx), p.y - frame.edgeY(sy))
    }
    onPositionChanged: function(mouse) {
      if (!pressed) return
      var p = mapToItem(null, mouse.x, mouse.y)
      frame.source.resizeTo(
        sx !== 0 ? frame.widthFor(sx, p.x - grip.x) : frame.popup.contentWidth,
        sy !== 0 ? frame.heightFor(sy, p.y - grip.y) : frame.popup.contentHeight)
    }
    onReleased: frame.source.saveSize()
    onCanceled: frame.source.saveSize()
    onDoubleClicked: frame.source.resetSize()

    readonly property color ink: lit ? Commons.Color.accent : Util.alpha(Commons.Color.popups.text, 0.35)
    readonly property real inset: reach + Style.space(4)
    readonly property real mark: Style.space(9)

    // A corner always shows its grip; an edge shows one under the pointer.
    Rectangle {
      visible: handle.corner
      width: handle.mark; height: 2; color: handle.ink
      x: handle.sx < 0 ? handle.inset : handle.width - handle.inset - width
      y: handle.sy < 0 ? handle.inset : handle.height - handle.inset - height
    }
    Rectangle {
      visible: handle.corner
      width: 2; height: handle.mark; color: handle.ink
      x: handle.sx < 0 ? handle.inset : handle.width - handle.inset - width
      y: handle.sy < 0 ? handle.inset : handle.height - handle.inset - height
    }
    Rectangle {
      visible: !handle.corner && handle.lit
      anchors.centerIn: parent
      width: handle.sx !== 0 ? 3 : Style.space(36)
      height: handle.sx !== 0 ? Style.space(36) : 3
      radius: 1.5
      color: Commons.Color.accent
    }
  }

  Handle { sx: -1 }
  Handle { sx: 1 }
  Handle { sy: -1 }
  Handle { sy: 1 }
  Handle { sx: -1; sy: -1 }
  Handle { sx: 1; sy: -1 }
  Handle { sx: -1; sy: 1 }
  Handle { sx: 1; sy: 1 }
}
