import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// The card: sections down the side, the chosen one beside them.
Item {
  id: monitor
  required property var source
  property string page: "processes"
  property bool helpShown: false
  readonly property bool narrow: width < Style.space(640)
  readonly property Item focusItem: onProcesses ? processes.filterField : monitor
  onFocusItemChanged: if (source.popupOpen) focusItem.forceActiveFocus()
  Connections {
    target: monitor.source
    function onPopupOpenChanged() { if (!monitor.source.popupOpen) monitor.helpShown = false }
  }

  readonly property var section: {
    for (var i = 0; i < source.sections.length; i++)
      if (source.sections[i].key === page) return source.sections[i]
    return null
  }
  // A section can go away, like Wi-Fi being switched off.
  readonly property bool onProcesses: section === null

  // --- keyboard ----------------------------------------------------------

  function goTo(index) {
    var count = source.sections.length + 1
    if (index < 0 || index >= count) return
    page = index === 0 ? "processes" : source.sections[index - 1].key
    var top = index * (Style.space(48) + side.spacing), bottom = top + Style.space(48)
    if (top < sideFlick.contentY) sideFlick.contentY = top
    else if (bottom > sideFlick.contentY + sideFlick.height) sideFlick.contentY = bottom - sideFlick.height
  }
  function step(by) {
    var count = source.sections.length + 1, at = 0
    for (var i = 1; i < count; i++) if (source.sections[i - 1].key === page) at = i
    goTo((at + by + count) % count)
  }

  // Every key comes here first, also those typed in the filter.
  function handleKey(event) { event.accepted = takeKey(event) }
  function takeKey(event) {
    var key = event.key
    var mods = event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.ShiftModifier | Qt.MetaModifier)
    if (key === Qt.Key_F1) { helpShown = !helpShown; return true }
    if (helpShown) {
      if (key === Qt.Key_Escape) { helpShown = false; return true }
      // Nothing is acted on while the list covers it, bar a resize.
      if (mods !== Qt.ControlModifier) return true
    }
    if ((mods & Qt.ControlModifier) && !(mods & (Qt.AltModifier | Qt.MetaModifier))) {
      if (key === Qt.Key_Plus || key === Qt.Key_Equal) { source.resizeBy(60, 40); return true }
      if (mods === Qt.ControlModifier) switch (key) {
        case Qt.Key_Left: source.resizeBy(-40, 0); return true
        case Qt.Key_Right: source.resizeBy(40, 0); return true
        case Qt.Key_Up: source.resizeBy(0, -40); return true
        case Qt.Key_Down: source.resizeBy(0, 40); return true
        case Qt.Key_Minus: source.resizeBy(-60, -40); return true
        case Qt.Key_0: source.resetSize(); return true
        case Qt.Key_F:
          helpShown = false
          page = "processes"
          processes.filterField.forceActiveFocus()
          processes.filterField.selectAll()
          return true
      }
    }
    if (mods === Qt.AltModifier && key >= Qt.Key_1 && key <= Qt.Key_9) { goTo(key - Qt.Key_1); return true }
    if (key === Qt.Key_Backtab || (key === Qt.Key_Tab && mods === Qt.ShiftModifier)) { step(-1); return true }
    if (key === Qt.Key_Tab && mods === 0) { step(1); return true }
    if (onProcesses) return processes.takeKey(event, mods)
    if (key === Qt.Key_Escape) { source.close(); return true }
    if (mods !== 0) return false
    if (key === Qt.Key_Up || key === Qt.Key_K) { step(-1); return true }
    if (key === Qt.Key_Down || key === Qt.Key_J) { step(1); return true }
    if (key === Qt.Key_Home) { goTo(0); return true }
    if (key === Qt.Key_End) { goTo(source.sections.length); return true }
    if (key === Qt.Key_PageUp || key === Qt.Key_PageDown) {
      if (resource.item) resource.item.scrollPage(key === Qt.Key_PageUp ? -1 : 1)
      return true
    }
    return false
  }
  Keys.onPressed: function(event) { monitor.handleKey(event) }

  // --- layout ------------------------------------------------------------

  Flickable {
    id: sideFlick
    anchors { left: parent.left; top: parent.top; bottom: helpButton.top; bottomMargin: Style.space(6) }
    width: Style.space(monitor.narrow ? 120 : 190)
    contentHeight: side.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: contentHeight > height
    // A taller card must not leave the list scrolled past its end.
    onHeightChanged: contentY = Math.max(0, Math.min(contentY, contentHeight - height))
    WheelScroll { flickable: sideFlick; stepHeight: Style.space(26) }

    Column {
      id: side
      width: sideFlick.width
      spacing: Style.space(2)
      SectionRow {
        width: side.width
        compact: monitor.narrow
        glyph: "󰉹"
        title: monitor.source.str("processes")
        reading: monitor.source.procs.length === 0 ? ""
          : monitor.source.strn("running", monitor.source.procs.length).arg(monitor.source.number(monitor.source.procs.length))
        current: monitor.onProcesses
        onPicked: monitor.page = "processes"
      }
      Repeater {
        model: monitor.source.sections.length
        SectionRow {
          required property int index
          readonly property var entry: monitor.source.sections[index] || null
          width: side.width
          compact: monitor.narrow
          title: entry ? entry.title : ""
          reading: entry ? entry.reading : ""
          values: entry ? entry.values : []
          maximum: entry ? entry.maximum : 100
          current: entry !== null && monitor.section !== null && monitor.section.key === entry.key
          onPicked: if (entry) monitor.page = entry.key
        }
      }
    }
  }

  Button {
    id: helpButton
    anchors { left: parent.left; bottom: parent.bottom }
    text: monitor.source.str("shortcutsHint")
    selected: monitor.helpShown
    foreground: Commons.Color.popups.text
    fontSize: Style.font.bodySmall
    onClicked: monitor.helpShown = !monitor.helpShown
  }

  Rectangle {
    id: divider
    anchors { left: sideFlick.right; leftMargin: Style.space(10); top: parent.top; bottom: parent.bottom }
    width: 1
    color: Util.alpha(Commons.Color.popups.text, 0.12)
  }

  Item {
    anchors { left: divider.right; leftMargin: Style.space(14); right: parent.right; top: parent.top; bottom: parent.bottom }
    ProcessTable {
      id: processes
      anchors.fill: parent
      visible: monitor.onProcesses
      source: monitor.source
      onKeyPressed: function(event) { monitor.handleKey(event) }
    }
    Loader {
      id: resource
      anchors.fill: parent
      active: !monitor.onProcesses
      sourceComponent: ResourcePage { source: monitor.source; section: monitor.section || monitor.source.sections[0] }
    }
    Shortcuts {
      anchors.fill: parent
      visible: monitor.helpShown
      source: monitor.source
      onDismissed: monitor.helpShown = false
    }
  }
}
