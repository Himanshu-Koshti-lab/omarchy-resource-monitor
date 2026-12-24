.pragma library

// Pure shaping of the collector's process list into table rows.

function value(p, key) {
  if (key === "name") return p.name.toLowerCase()
  if (key.indexOf("gpu") === 0) return p.gpu[Number(key.slice(3))] || 0
  return p[key]
}

function compare(a, b, key, descending) {
  var x = value(a, key), y = value(b, key)
  if (x !== y) return (x < y ? -1 : 1) * (descending ? -1 : 1)
  // Equal readings (mostly zeros) keep a steady order between samples.
  if (key !== "mem" && a.mem !== b.mem) return b.mem - a.mem
  return a.pid - b.pid
}

function row(p, depth) {
  return {
    key: "p" + p.pid + ":" + p.start, pid: p.pid, start: p.start, name: p.name, own: p.own,
    cpu: p.cpu, mem: p.mem, disk: p.disk, gpu: p.gpu, count: 1, depth: depth, expanded: false
  }
}

function groupRow(name, members, expanded) {
  var g = { key: "g" + name, pid: members[0].pid, start: 0, name: name, own: false,
    cpu: 0, mem: 0, disk: 0, gpu: members[0].gpu.map(function() { return 0 }),
    count: members.length, depth: 0, expanded: expanded }
  members.forEach(function(p) {
    g.cpu += p.cpu; g.mem += p.mem; g.disk += p.disk
    p.gpu.forEach(function(v, i) { g.gpu[i] = Math.min(100, g.gpu[i] + v) })
  })
  g.cpu = Math.min(100, g.cpu)
  return g
}

// options: { sort, descending, filter, grouped, expanded: { name: true } }
function rows(procs, options) {
  var needle = String(options.filter || "").trim().toLowerCase()
  var kept = procs.filter(function(p) {
    return needle === "" || p.name.toLowerCase().indexOf(needle) !== -1 || String(p.pid).indexOf(needle) === 0
  })
  var order = function(a, b) { return compare(a, b, options.sort, options.descending) }
  if (!options.grouped) return kept.sort(order).map(function(p) { return row(p, 0) })

  var groups = new Map()
  kept.forEach(function(p) {
    if (!groups.has(p.name)) groups.set(p.name, [])
    groups.get(p.name).push(p)
  })
  var top = []
  groups.forEach(function(members, name) {
    top.push(members.length === 1 ? row(members[0], 0) : groupRow(name, members, options.expanded[name] === true))
  })
  var out = []
  top.sort(order).forEach(function(g) {
    out.push(g)
    if (g.expanded) groups.get(g.name).sort(order).forEach(function(p) { out.push(row(p, 1)) })
  })
  return out
}

// The columns to leave out, joined by commas, so the name keeps `nameMin`.
// GPUs go first, then the PID and the disk; the sorted column always stays.
function droppedColumns(columns, room, nameMin, sortKey) {
  var free = columns.reduce(function(left, c) { return left - c.width }, room)
  var order = columns.map(function(c) { return c.key })
    .filter(function(k) { return k.indexOf("gpu") === 0 }).reverse().concat(["pid", "disk"])
  var out = []
  order.forEach(function(key) {
    if (free >= nameMin || key === sortKey) return
    columns.forEach(function(c) { if (c.key === key) { free += c.width; out.push(key) } })
  })
  return out.join(",")
}

// The card's size along the bar when the edge on `side` (-1 start, 1 end) is
// at `edge`. It is centered on its icon until the screen's edge stops it.
function alongSize(center, edge, side, total, margin) {
  return side < 0 ? Math.min(2 * (center - edge), total - margin - edge)
    : Math.min(2 * (edge - center), edge - margin)
}

// The card's size away from the bar, which it hangs `gap` from.
function awaySize(edge, side, gap, total) {
  return side > 0 ? edge - gap : total - gap - edge
}

function clampSize(size, min, max, fallback) {
  function fit(key) {
    var v = Number(size[key])
    if (!isFinite(v) || v <= 0) v = fallback[key]
    v = Math.max(min[key], v)
    return max && max[key] > 0 ? Math.min(v, max[key]) : v
  }
  return { width: fit("width"), height: fit("height") }
}

// A round axis maximum at or above the largest reading.
function niceMax(values, floor) {
  var max = Math.max.apply(null, [floor].concat(values))
  var step = Math.pow(1024, Math.floor(Math.log(max) / Math.log(1024)))
  var scaled = max / step
  var stops = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1024]
  for (var i = 0; i < stops.length; i++) if (scaled <= stops[i]) return stops[i] * step
  return max
}
