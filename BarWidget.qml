import QtQuick
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Resource monitor: CPU and memory in the bar, a Task Manager style card.
//
//   left click   - open the card
//   right click  - open btop
//
// Setting (inline in this widget's shell.json layout entry):
//   interval     - seconds between samples (default 2)
//   width/height - the card's size, written when it is resized
BarWidget {
  id: root
  moduleName: "himanshu.resource-monitor"
  fixedEdge: "end"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool popupOpen: false
  property bool detailed: popupOpen
  property var latest: null       // the collector's last sample
  property var procs: []
  property var history: ({})      // section key -> last minute of readings
  property string endError: ""
  property var detail: null       // more on the selected process
  readonly property int capacity: 60
  readonly property real interval: Math.max(1, Math.min(60, Number(setting("interval", 2)) || 2))

  // open, close and opened let the shell's panel hotkeys and IPC reach the card.
  readonly property bool opened: popupOpen
  function open() { popupOpen = true }
  function close() { popupOpen = false }

  // --- card size ---------------------------------------------------------

  // In unscaled units, so a size keeps its look when the UI scale changes.
  readonly property var defaultSize: ({ width: 860, height: 540 })
  readonly property var minimumSize: ({ width: 560, height: 360 })
  property var liveSize: null     // while resizing, until it is saved
  readonly property var cardSize: liveSize || Model.clampSize(
    { width: setting("width", defaultSize.width), height: setting("height", defaultSize.height) },
    minimumSize, null, defaultSize)
  readonly property var card: popup
  readonly property real unit: Style.spaceReal(1) || 1

  function setSize(size) {
    popup.heightLive = false      // follow the pointer rather than ease after it
    liveSize = Model.clampSize(size, minimumSize, {
      width: popup.availableCardWidth / unit,
      height: (popup.availableCardHeight - popup.verticalContentInset) / unit
    }, defaultSize)
  }
  // The card's outer size, in pixels.
  function resizeTo(width, height) {
    setSize({ width: width / unit, height: (height - popup.verticalContentInset) / unit })
  }
  function resizeBy(dx, dy) {
    setSize({ width: popup.contentWidth / unit + dx,
      height: (popup.contentHeight - popup.verticalContentInset) / unit + dy })
    saveSoon.restart()
  }
  function resetSize() { setSize(defaultSize); saveSize() }
  function saveSize() {
    saveSoon.stop()
    if (!liveSize) return
    var entry = Object.assign({}, settings, { id: moduleName,
      width: Math.round(liveSize.width), height: Math.round(liveSize.height) })
    if (entry.width === defaultSize.width && entry.height === defaultSize.height) {
      delete entry.width
      delete entry.height
    }
    settings = entry
    liveSize = null
    if (bar && bar.shell && typeof bar.shell.updateEntryInline === "function")
      bar.shell.updateEntryInline(moduleName, entry)
  }
  onPopupOpenChanged: if (!popupOpen) saveSize()
  // Held keys resize many times a second; write the settings file once.
  Timer { id: saveSoon; interval: 600; onTriggered: root.saveSize() }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // --- text --------------------------------------------------------------

  function str(key) { return strings.t(key) }
  function strn(key, count) { return strings.tn(key, count) }
  function number(v, decimals) { return Commons.I18n.formatNumber(v, decimals || 0) }
  function known(v) { return v !== null && v !== undefined }
  function percentText(v, decimals) {
    return known(v) ? str("percent").arg(number(v, decimals)) : str("unavailable")
  }
  function wholePercent(v) { return percentText(v, 0) }
  function bytes(v) {
    if (!known(v)) return str("unavailable")
    if (v >= 1099511627776) return str("tb").arg(number(v / 1099511627776, 1))
    if (v >= 1073741824) return str("gb").arg(number(v / 1073741824, 1))
    if (v >= 1048576) return str("mb").arg(number(v / 1048576, v < 10485760 ? 1 : 0))
    return str("kb").arg(number(v / 1024, 0))
  }
  function speed(v) { return str("perSecond").arg(bytes(v)) }
  function ageText(samples) {
    var s = Math.round(samples * interval)
    return s === 0 ? str("now") : strn("ago", s).arg(number(s))
  }
  function degrees(v) { return known(v) ? str("degrees").arg(number(v)) : str("unavailable") }
  function uptimeText(s) {
    if (!known(s)) return str("unavailable")
    var d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60)
    return d > 0 ? strn("uptimeDays", d).arg(number(d)).arg(number(h)) : str("uptimeHours").arg(number(h)).arg(number(m))
  }
  function clockText(mhz) { return known(mhz) && mhz > 0 ? str("ghz").arg(number(mhz / 1000, 2)) : str("unavailable") }
  function bytesOf(a, b) { return str("ofTotal").arg(bytes(a)).arg(bytes(b)) }
  function linkText(mbit) { return known(mbit) ? str("mbit").arg(number(mbit)) : str("unavailable") }
  function duration(s) {
    if (!known(s)) return str("unavailable")
    if (s < 60) return str("seconds").arg(number(s, s < 10 ? 1 : 0))
    if (s < 3600) return str("minutes").arg(number(Math.floor(s / 60))).arg(number(Math.floor(s % 60)))
    return uptimeText(s)
  }
  function orDash(v) { return known(v) && v !== "" ? String(v) : str("unavailable") }
  function gpuTitle(i) { return str("gpu").arg(number(i + 1)) }

  // --- sections ----------------------------------------------------------

  readonly property int gpuCount: latest && latest.gpus ? latest.gpus.length : 0
  readonly property real memoryTotal: latest ? latest.mem.total : 0

  function section(key, title, subtitle, reading, extra) {
    return Object.assign({ key: key, title: title, subtitle: subtitle, reading: reading,
      metric: str("utilization"), values: history[key] || [], maximum: 100, format: wholePercent,
      hint: "", cores: [], meters: [], figures: [] }, extra)
  }
  function figure(label, text) { return { label: str(label), text: text } }
  function meter(label, used, total) {
    return { label: str(label), text: str("ofTotal").arg(bytes(used)).arg(bytes(total)), share: total > 0 ? used / total : 0 }
  }

  readonly property var sections: {
    var s = latest
    if (!s || !detailed) return []
    var out = []
    var c = s.cpu, m = s.mem
    out.push(section("cpu", str("cpu"), c.name, wholePercent(c.util) + (known(c.temp) ? "  " + degrees(c.temp) : ""), {
      cores: c.cores || [],
      figures: [
        figure("utilization", wholePercent(c.util)),
        figure("speed", clockText(c.mhz)),
        figure("maxSpeed", clockText(c.maxMhz)),
        figure("temperature", degrees(c.temp)),
        figure("physicalCores", known(c.physical) ? number(c.physical) : str("unavailable")),
        figure("cores", number(c.count)),
        figure("cache", bytes(c.cache)),
        figure("governor", orDash(c.governor)),
        figure("processes", number(procs.length)),
        figure("threads", known(s.threads) ? number(s.threads) : str("unavailable")),
        figure("openFiles", known(c.files) ? number(c.files) : str("unavailable")),
        figure("switches", known(c.switches) ? str("perSecond").arg(number(c.switches)) : str("unavailable")),
        figure("load", c.load.map(function(v) { return number(v, 2) }).join("  ")),
        figure("uptime", uptimeText(c.uptime))
      ] }))
    out.push(section("mem", str("memory"), bytes(m.total), str("ofTotal").arg(bytes(m.used)).arg(bytes(m.total)), {
      meters: [meter("inUse", m.used, m.total)].concat(m.swapTotal > 0 ? [meter("swap", m.swapUsed, m.swapTotal)] : []),
      figures: [figure("utilization", wholePercent(m.util)), figure("inUse", bytes(m.used)),
        figure("available", bytes(m.available)), figure("cached", bytes(m.cached)),
        figure("committed", bytesOf(m.committed, m.commitLimit)), figure("sharedMemory", bytes(m.shared)),
        figure("kernelMemory", bytes(m.kernel)), figure("dirty", bytes(m.dirty))]
        .concat(known(m.zramData) ? [figure("zram", bytes(m.zramData)), figure("zramUsed", bytes(m.zramUsed))] : []) }))
    var gpus = s.gpus || []
    gpus.forEach(function(g, i) {
      var figures = [figure("utilization", wholePercent(g.util)),
        figure("clock", known(g.clock) ? str("mhz").arg(number(g.clock)) : str("unavailable"))]
      if (known(g.temp)) figures.push(figure("temperature", degrees(g.temp)))
      if (known(g.maxClock)) figures.push(figure("maxClock", str("mhz").arg(number(g.maxClock))))
      if (known(g.memClock)) figures.push(figure("memClock", str("mhz").arg(number(g.memClock))))
      if (known(g.power)) figures.push(figure("power", known(g.powerLimit)
        ? str("ofTotal").arg(str("watts").arg(number(g.power, 1))).arg(str("watts").arg(number(g.powerLimit)))
        : str("watts").arg(number(g.power, 1))))
      var engines = g.engines || {}
      ;["render", "copy", "video", "video-enhance", "compute"].forEach(function(e) {
        if (known(engines[e])) figures.push(figure("engine-" + e, wholePercent(engines[e])))
      })
      if (known(g.encoder)) figures.push(figure("encoder", wholePercent(g.encoder)))
      if (known(g.decoder)) figures.push(figure("decoder", wholePercent(g.decoder)))
      if (known(g.state)) figures.push(figure("performanceState", "P" + g.state))
      if (known(g.pcieGen) && known(g.pcieWidth)) figures.push(figure("pcie", "Gen " + g.pcieGen + " x" + g.pcieWidth))
      if (g.driver) figures.push(figure("driver", g.driver))
      if (known(g.shared)) figures.push(figure("gpuShared", bytes(g.shared)))
      out.push(section("gpu:" + g.id, gpuTitle(i), g.name,
        g.asleep ? str("asleep") : wholePercent(g.util) + (known(g.temp) ? "  " + degrees(g.temp) : ""), {
          hint: g.asleep ? str("asleepHint") : "",
          meters: known(g.memTotal) ? [meter("gpuMemory", g.memUsed, g.memTotal)] : [],
          figures: figures }))
    })
    s.disks.forEach(function(d, i) {
      out.push(section("disk:" + d.id, str("disk").arg(number(i + 1)), (d.name || "") + "  " + d.id, wholePercent(d.util), {
        metric: str("activeTime"),
        meters: d.mounted > 0 ? [meter("used", d.used, d.mounted)] : [],
        figures: [figure("activeTime", wholePercent(d.util)), figure("read", speed(d.read)),
          figure("write", speed(d.write)), figure("capacity", bytes(d.size)),
          figure("temperature", degrees(d.temp)),
          figure("latency", known(d.latency) ? str("milliseconds").arg(number(d.latency, 1)) : str("unavailable")),
          figure("operations", known(d.iops) ? str("perSecond").arg(number(d.iops)) : str("unavailable")),
          figure("filesystem", orDash((d.types || []).join(", "))),
          figure("readTotal", bytes(d.readTotal)), figure("writeTotal", bytes(d.writeTotal))]
          .concat(d.mounted === 0 ? [figure("used", str("notMounted"))] : []) }))
    })
    s.nets.forEach(function(n) {
      var values = history["net:" + n.id] || []
      out.push(section("net:" + n.id, str(n.wifi ? "wifi" : "ethernet"), n.id, "↓ " + speed(n.rx), {
        metric: str("throughput"), format: speed, maximum: Model.niceMax(values, 102400),
        figures: [figure("receive", speed(n.rx)), figure("send", speed(n.tx)),
          figure("receivedTotal", bytes(n.rxTotal)), figure("sentTotal", bytes(n.txTotal)),
          figure("address", orDash(n.ip)), figure("linkSpeed", linkText(n.mbit))]
          .concat(n.wifi ? [figure("network", orDash(n.ssid)),
            figure("signal", known(n.signal) ? str("dbm").arg(number(n.signal)) : str("unavailable")),
            figure("band", known(n.mhz) ? str("ghz").arg(number(n.mhz / 1000, 1)) : str("unavailable"))] : [])
          .concat([figure("interface", n.id)]) }))
    })
    return out
  }

  // --- collector ---------------------------------------------------------

  function ingest(line) {
    var s
    try { s = JSON.parse(line) } catch (e) { return }
    if (s.ended !== undefined) {
      endError = s.ok ? "" : str("endFailed").arg(String(s.ended))
      return
    }
    if (s.detail !== undefined) detail = s.detail
    if (!s.cpu || !s.mem || s.full !== detailed) return
    var next = {}
    function add(key, v) {
      if (!known(v) || s.brief) { next[key] = history[key] || []; return }
      next[key] = (history[key] || []).concat([v]).slice(-capacity)
    }
    add("cpu", s.cpu.util)
    add("mem", s.mem.util)
    s.disks.forEach(function(d) { add("disk:" + d.id, d.util) })
    s.nets.forEach(function(n) { add("net:" + n.id, n.rx + n.tx) })
    ;(s.gpus || []).forEach(function(g) { add("gpu:" + g.id, g.asleep ? 0 : g.util) })
    history = next
    procs = s.procs || []
    latest = s
  }

  function endProcess(pid, start) { collector.write("end " + Number(pid) + " " + Number(start) + "\n") }

  // null stops watching.
  function watch(row) {
    if (!row) detail = null
    collector.write(row ? "watch " + Number(row.pid) + " " + Number(row.start) + "\n" : "watch\n")
  }

  function sendMode() { if (collector.running) collector.write(detailed ? "full\n" : "lite\n") }
  onDetailedChanged: { endError = ""; sendMode() }
  onIntervalChanged: { collector.running = false; revive.start() }

  Process {
    id: collector
    // Nothing is read while the bar is hidden and the card closed.
    readonly property bool wanted: root.detailed || !(root.bar && root.bar.barHidden)
    onWantedChanged: running = wanted
    Component.onCompleted: running = wanted
    command: ["/usr/bin/python3", "-I", "-B", decodeURIComponent(Qt.resolvedUrl("monitor.py").toString().replace(/^file:\/\//, "")), String(root.interval)]
    stdinEnabled: true
    stdout: SplitParser { onRead: function(line) { root.ingest(line) } }
    onStarted: root.sendMode()
    onExited: if (wanted) revive.start()
  }
  Timer { id: revive; interval: 5000; onTriggered: collector.running = collector.wanted }

  // --- bar and card ------------------------------------------------------

  readonly property string cpuText: wholePercent(latest ? latest.cpu.util : null)
  readonly property string memText: wholePercent(latest ? latest.mem.util : null)

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical ? "󰓅" : "󰻠 " + root.cpuText + "  󰍛 " + root.memText
    active: root.latest !== null && (root.latest.cpu.util >= 90 || root.latest.mem.util >= 90)
    tooltipText: root.str("tooltip").arg(root.cpuText).arg(root.memText)
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.popupOpen = false
        if (root.bar) root.bar.run("omarchy-launch-or-focus-tui btop")
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  // A KeyboardPanel rather than a PopupCard, which cannot take typing.
  KeyboardPanel {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    focusTarget: popup.loadedContent ? popup.loadedContent.focusItem : null
    contentWidth: popup.fittedContentWidth(Style.space(root.cardSize.width))
    contentHeight: popup.fittedContentHeight(Style.space(root.cardSize.height))
    content: Monitor { anchors.fill: parent; source: root }
    ResizeFrame { z: 1; source: root; popup: root.card }
  }
}
