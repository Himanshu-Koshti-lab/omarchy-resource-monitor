import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Sortable, filterable process list with an End task button.
Item {
  id: table
  required property var source
  readonly property alias filterField: filter

  property string sortKey: "cpu"
  property bool descending: true
  property bool grouped: true
  property var expanded: ({})
  property string selectedKey: ""
  property bool confirming: false

  readonly property var rows: Model.rows(source.procs, {
    sort: sortKey, descending: descending, filter: filter.text, grouped: grouped, expanded: expanded })
  readonly property var selected: {
    for (var i = 0; i < rows.length; i++) if (rows[i].key === selectedKey) return rows[i]
    return null
  }
  onSelectedChanged: if (!selected) confirming = false

  // The one process whose details are shown; an app group has none.
  readonly property string watchKey: selected && selected.count === 1 ? selected.key : ""
  function watchSelected() { source.watch(watchKey !== "" ? selected : null) }
  onWatchKeyChanged: watchSelected()
  // The collector forgets what it watched when the card closes.
  Connections {
    target: table.source
    function onDetailedChanged() { if (table.source.detailed && table.watchKey !== "") table.watchSelected() }
  }
  readonly property var container: detail && detail.container ? detail.container : null
  readonly property var detail: {
    var d = source.detail
    return d && watchKey === "p" + d.pid + ":" + d.start ? d : null
  }

  readonly property var allColumns: {
    var out = [
      { key: "name", title: source.str("name"), width: 0 },
      { key: "pid", title: source.str("pid"), width: 72 },
      { key: "cpu", title: source.str("cpu"), width: 64 },
      { key: "mem", title: source.str("memory"), width: 84 }
    ]
    for (var i = 0; i < source.gpuCount; i++)
      out.push({ key: "gpu" + i, title: source.gpuTitle(i), width: 64 })
    out.push({ key: "disk", title: source.str("diskColumn"), width: 84 })
    return out
  }
  // A string, so the cells are only rebuilt when the set really changes.
  readonly property string dropped: Model.droppedColumns(allColumns, width / source.unit, 140, sortKey)
  readonly property var columns: {
    var gone = dropped.split(",")
    return allColumns.filter(function(c) { return gone.indexOf(c.key) < 0 })
  }
  readonly property real fixedWidth: {
    var sum = 0
    for (var i = 0; i < columns.length; i++) sum += columns[i].width ? Style.space(columns[i].width) : 0
    return sum
  }
  function columnWidth(c) { return c.width ? Style.space(c.width) : list.width - fixedWidth }

  function sortBy(key) {
    if (sortKey === key) { descending = !descending; return }
    sortKey = key
    descending = key !== "name" && key !== "pid"
  }
  function setExpanded(row, open) {
    var next = Object.assign({}, expanded)
    next[row.name] = open
    expanded = next
  }
  function press(row) {
    confirming = false
    keyboard = false
    selectedKey = row.key
    if (row.count > 1) setExpanded(row, !row.expanded)
  }

  // --- keyboard ----------------------------------------------------------

  signal keyPressed(var event)
  property bool keyboard: false   // the selection was last moved with the keys
  readonly property bool endable: selected !== null && selected.own && selected.count === 1

  function selectedIndex() {
    for (var i = 0; i < rows.length; i++) if (rows[i].key === selectedKey) return i
    return -1
  }
  function reveal() {
    var i = selectedIndex()
    if (keyboard && i >= 0 && i < list.count) list.positionViewAtIndex(i, ListView.Contain)
  }
  function selectAt(index) {
    if (rows.length === 0) return
    confirming = false
    keyboard = true
    selectedKey = rows[Math.max(0, Math.min(rows.length - 1, index))].key
    Qt.callLater(reveal)
  }
  function moveBy(by) {
    var i = selectedIndex()
    selectAt(i < 0 ? 0 : i + by)
  }
  function sortStep(by) {
    var at = 0
    for (var i = 0; i < columns.length; i++) if (columns[i].key === sortKey) at = i
    var key = columns[(at + by + columns.length) % columns.length].key
    if (key !== sortKey) sortBy(key)
  }
  function askEnd() {
    if (!endable) return
    source.endError = ""
    confirming = true
  }
  function confirmEnd() {
    if (!confirming || !endable) return
    source.endProcess(selected.pid, selected.start)
    confirming = false
  }

  // True when the key was used; anything else goes on to the filter.
  function takeKey(event, mods) {
    var key = Util.readingKey(event)
    var page = Math.max(1, Math.floor(list.height / Style.space(26)) - 1)
    if (mods === Qt.AltModifier) switch (key) {
      case Qt.Key_Left: sortStep(-1); return true
      case Qt.Key_Right: sortStep(1); return true
      case Qt.Key_Up: descending = false; return true
      case Qt.Key_Down: descending = true; return true
    }
    if (mods === Qt.ControlModifier) switch (key) {
      case Qt.Key_G: grouped = !grouped; return true
      case Qt.Key_Home: selectAt(0); return true
      case Qt.Key_End: selectAt(rows.length - 1); return true
    }
    if (mods !== 0) return false
    switch (key) {
      case Qt.Key_Escape:
        if (confirming) confirming = false
        else if (filter.text !== "") filter.text = ""
        else source.close()
        return true
      case Qt.Key_Up: moveBy(-1); return true
      case Qt.Key_Down: moveBy(1); return true
      case Qt.Key_PageUp: moveBy(-page); return true
      case Qt.Key_PageDown: moveBy(page); return true
      case Qt.Key_Return:
      case Qt.Key_Enter:
        if (event.isAutoRepeat) return true
        if (confirming) confirmEnd()
        else if (selected && selected.count > 1) setExpanded(selected, !selected.expanded)
        return true
      case Qt.Key_Delete:
        // Before the end of the filter's text it still deletes a letter.
        if (filter.cursorPosition < filter.length || filter.selectedText !== "") return false
        if (!event.isAutoRepeat) askEnd()
        return true
    }
    // In a filter with text, left and right move its cursor.
    if (filter.text !== "" || !selected) return false
    if (key === Qt.Key_Right && selected.count > 1) {
      if (selected.expanded) moveBy(1); else setExpanded(selected, true)
      return true
    }
    if (key === Qt.Key_Left) {
      if (selected.count > 1 && selected.expanded) setExpanded(selected, false)
      else if (selected.depth > 0) {
        var i = selectedIndex()
        while (i > 0 && rows[i].depth > 0) i--
        selectAt(i)
      }
      return true
    }
    return false
  }
  function cellText(row, key) {
    if (key === "pid") return row.count > 1 ? "" : String(row.pid)
    if (key === "mem") return source.bytes(row.mem)
    if (key === "disk") return row.disk > 0 ? source.speed(row.disk) : "0"
    var v = key === "cpu" ? row.cpu : row.gpu[Number(key.slice(3))] || 0
    return source.percentText(v, 1)
  }
  // How strongly a cell is tinted, as Windows shades its busy cells.
  function heat(row, key) {
    if (key === "cpu") return Math.min(1, row.cpu / 50)
    if (key === "mem") return Math.min(1, row.mem / Math.max(1, source.memoryTotal) * 4)
    if (key === "disk") return Math.min(1, row.disk / 50e6)
    if (key.indexOf("gpu") === 0) return Math.min(1, (row.gpu[Number(key.slice(3))] || 0) / 50)
    return 0
  }

  Item {
    id: tools
    width: parent.width
    height: filter.implicitHeight
    TextField {
      id: filter
      anchors.left: parent.left
      width: Math.min(Style.space(260), parent.width - groupButton.width - Style.space(12))
      placeholderText: table.source.str("filter")
      foreground: Commons.Color.popups.text
      maximumLength: 64
      Keys.onPressed: function(event) { table.keyPressed(event) }
    }
    Button {
      id: groupButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: table.source.str("group")
      bordered: true
      selected: table.grouped
      foreground: Commons.Color.popups.text
      fontSize: Style.font.bodySmall
      onClicked: table.grouped = !table.grouped
    }
  }

  Row {
    id: header
    anchors { top: tools.bottom; topMargin: Style.space(8) }
    width: parent.width
    Repeater {
      model: table.columns
      Rectangle {
        id: head
        required property var modelData
        readonly property bool sorted: table.sortKey === modelData.key
        width: table.columnWidth(modelData)
        height: Style.space(28)
        color: headArea.containsMouse ? Style.hoverFill : "transparent"
        Label {
          anchors { fill: parent; leftMargin: Style.space(6); rightMargin: Style.space(6) }
          verticalAlignment: Text.AlignVCenter
          horizontalAlignment: head.modelData.key === "name" ? Text.AlignLeft : Text.AlignRight
          text: head.sorted ? (table.descending ? "↓ " : "↑ ") + head.modelData.title : head.modelData.title
          dim: !head.sorted
          font.bold: head.sorted
        }
        MouseArea {
          id: headArea
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: table.sortBy(head.modelData.key)
        }
      }
    }
  }
  PanelSeparator { id: rule; anchors.top: header.bottom; foreground: Commons.Color.popups.text }

  // The model only counts rows; each delegate reads its row by index. A new
  // sample therefore repaints rows in place and leaves the scrolling alone.
  ListModel { id: slots }
  function fitSlots() {
    if (slots.count > rows.length) slots.remove(rows.length, slots.count - rows.length)
    while (slots.count < rows.length) slots.append({})
  }
  onRowsChanged: fitSlots()
  Component.onCompleted: fitSlots()

  ListView {
    id: list
    anchors { top: rule.bottom; bottom: details.top; bottomMargin: Style.space(8) }
    width: parent.width
    clip: true
    model: slots
    boundsBehavior: Flickable.StopAtBounds
    onHeightChanged: Qt.callLater(table.reveal)
    WheelScroll { flickable: list; stepHeight: Style.space(26) }

    delegate: Rectangle {
      id: line
      required property int index
      readonly property var row: table.rows[index] || null
      width: list.width
      height: Style.space(26)
      color: row && row.key === table.selectedKey ? Style.selectedFill
        : lineArea.containsMouse ? Style.hoverFill : "transparent"
      MouseArea {
        id: lineArea
        anchors.fill: parent
        hoverEnabled: true
        onClicked: if (line.row) table.press(line.row)
      }
      Row {
        visible: line.row !== null
        Repeater {
          model: table.columns
          Item {
            id: cell
            required property var modelData
            readonly property bool isName: modelData.key === "name"
            width: table.columnWidth(modelData)
            height: line.height
            Rectangle {
              anchors { fill: parent; margins: 1 }
              visible: !cell.isName && line.row !== null
              color: Util.alpha(Commons.Color.accent, line.row ? 0.45 * table.heat(line.row, cell.modelData.key) : 0)
            }
            Label {
              id: chevron
              visible: cell.isName && line.row !== null && line.row.count > 1
              anchors { left: parent.left; leftMargin: Style.space(6); verticalCenter: parent.verticalCenter }
              text: line.row && line.row.expanded ? "▾" : (Commons.I18n.rightToLeft ? "◂" : "▸")
              dim: true
            }
            Label {
              anchors {
                fill: parent
                rightMargin: Style.space(6)
                leftMargin: cell.isName ? Style.space(22 + (line.row ? line.row.depth * 16 : 0)) : Style.space(6)
              }
              verticalAlignment: Text.AlignVCenter
              horizontalAlignment: cell.isName ? Text.AlignLeft : Text.AlignRight
              dim: cell.modelData.key === "pid"
              text: !line.row ? "" : cell.isName
                ? (line.row.count > 1 ? line.row.name + " (" + table.source.number(line.row.count) + ")" : line.row.name)
                : table.cellText(line.row, cell.modelData.key)
            }
          }
        }
      }
    }

    Label {
      anchors.centerIn: parent
      visible: table.rows.length === 0
      text: table.source.str(table.source.procs.length === 0 ? "loading" : "noMatch")
      dim: true
    }
  }

  Column {
    id: details
    anchors { bottom: footer.top; bottomMargin: table.watchKey !== "" ? Style.space(10) : 0 }
    width: parent.width
    height: table.watchKey !== "" ? implicitHeight : 0
    visible: table.watchKey !== ""
    spacing: Style.space(8)
    PanelSeparator { foreground: Commons.Color.popups.text }
    Grid {
      id: facts
      width: parent.width
      columns: Math.max(2, Math.min(10, Math.floor(width / Style.space(118))))
      rowSpacing: Style.space(6)
      Repeater {
        model: {
          var d = table.detail, s = table.source
          function n(v) { return s.known(v) ? s.number(v) : s.str("unavailable") }
          return [
            ["user", d ? s.orDash(d.user) : ""],
            ["status", d ? s.str("state-" + ("RSDZTtI".indexOf(d.state) >= 0 ? d.state : "other")) : ""],
            ["parent", d ? (d.ppid > 0 ? d.parent + " (" + d.ppid + ")" : s.str("unavailable")) : ""],
            ["runningFor", d ? s.duration(d.age) : ""],
            ["cpuTime", d ? s.duration(d.cpuSeconds) : ""],
            ["threads", d ? n(d.threads) : ""],
            ["openFiles", d ? n(d.files) : ""],
            ["resident", d ? s.bytes(d.resident) : ""],
            ["swap", d ? s.bytes(d.swap) : ""],
            ["pid", d ? String(d.pid) : ""]
          ]
        }
        Column {
          required property var modelData
          width: facts.width / facts.columns
          Label { width: parent.width - Style.space(8); text: table.source.str(modelData[0]); dim: true; horizontalAlignment: Text.AlignLeft }
          Label { width: parent.width - Style.space(8); text: modelData[1]; horizontalAlignment: Text.AlignLeft }
        }
      }
    }
    Column {
      width: parent.width
      visible: table.container !== null
      Label { text: table.source.str(table.container && table.container.pod ? "pod" : "container"); dim: true }
      Label {
        width: parent.width
        horizontalAlignment: Text.AlignLeft
        text: {
          var c = table.container
          if (!c) return ""
          if (c.pod) return [c.pod, c.name, c.node].join("  ·  ")
          if (c.name) return c.name
          return c.pending ? table.source.str("lookingUp") : c.id
        }
      }
    }
    Column {
      width: parent.width
      Label { text: table.source.str("command"); dim: true }
      Label {
        width: parent.width
        height: Style.space(34)
        horizontalAlignment: Text.AlignLeft
        wrapMode: Text.WrapAnywhere
        maximumLineCount: 2
        text: table.detail ? table.source.orDash(table.detail.command) : ""
      }
    }
  }

  Item {
    id: footer
    anchors.bottom: parent.bottom
    width: parent.width
    height: endButton.implicitHeight
    Label {
      anchors { left: parent.left; right: actions.left; rightMargin: Style.space(12); verticalCenter: parent.verticalCenter }
      horizontalAlignment: Text.AlignLeft
      dim: !table.confirming
      text: {
        var s = table.selected
        if (table.source.endError !== "") return table.source.endError
        if (!s) return table.source.str("selectHint")
        if (s.count > 1) return table.source.str("selectGroup")
        // Names go in last, so a "%2" in one is never taken for a placeholder.
        if (!s.own) return table.source.str("notOwned").arg(s.name)
        return table.source.str(table.confirming ? "confirm" : "selected")
          .replace("%2", String(s.pid)).replace("%1", function() { return s.name })
      }
    }
    Row {
      id: actions
      anchors.right: parent.right
      spacing: Style.space(8)
      Button {
        visible: table.confirming
        text: table.source.str("cancel")
        bordered: true
        foreground: Commons.Color.popups.text
        onClicked: table.confirming = false
      }
      Button {
        id: endButton
        enabled: table.endable
        opacity: table.endable ? 1 : 0.45
        text: table.source.str("endTask")
        bordered: true
        foreground: table.confirming ? Commons.Color.urgent : Commons.Color.popups.text
        onClicked: if (table.confirming) table.confirmEnd(); else table.askEnd()
      }
    }
  }
}
