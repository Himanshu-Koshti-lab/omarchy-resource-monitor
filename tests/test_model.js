// Run: node tests/test_model.js
const fs = require("fs"), path = require("path"), assert = require("assert")
const dir = path.join(__dirname, "..")
const source = fs.readFileSync(path.join(dir, "Model.js"), "utf8").replace(".pragma library", "")
const Model = new Function(source + "; return { rows, niceMax, droppedColumns, alongSize, awaySize, clampSize }")()
const p = (pid, name, cpu, mem, gpu) => ({ pid, start: 1, name, cpu, mem, disk: 0, gpu, own: true })
const procs = [p(1, "b", 5, 10, [0, 9]), p(2, "a", 1, 30, [7, 0]), p(3, "b", 2, 5, [1, 0]), p(4, "<img src=x>", 0, 1, [0, 0])]
const names = o => Model.rows(procs, Object.assign({ sort: "cpu", descending: true, filter: "", grouped: false, expanded: {} }, o)).map(r => r.pid)
assert.deepEqual(names({}), [1, 3, 2, 4])
assert.deepEqual(names({ descending: false }), [4, 2, 3, 1])
assert.deepEqual(names({ sort: "mem" }), [2, 1, 3, 4])
assert.deepEqual(names({ sort: "gpu0" }), [2, 3, 1, 4])
assert.deepEqual(names({ sort: "gpu1" }), [1, 2, 3, 4])
assert.deepEqual(names({ filter: "B" }), [1, 3])
const grouped = Model.rows(procs, { sort: "cpu", descending: true, filter: "", grouped: true, expanded: { b: true } })
assert.deepEqual(grouped.map(r => [r.name, r.count, r.cpu, r.depth]), [["b", 2, 7, 0], ["b", 1, 5, 1], ["b", 1, 2, 1], ["a", 1, 1, 0], ["<img src=x>", 1, 0, 0]])
assert.equal(Model.niceMax([], 102400), 102400)
assert.equal(Model.niceMax([3e6], 102400), 5 * 1048576)
// Narrow tables lose GPU columns first and never the sorted one.
const cols = [["name", 0], ["pid", 72], ["cpu", 64], ["mem", 84], ["gpu0", 64], ["gpu1", 64], ["disk", 84]].map(([key, width]) => ({ key, width }))
assert.equal(Model.droppedColumns(cols, 620, 140, "cpu"), "")
assert.equal(Model.droppedColumns(cols, 500, 140, "cpu"), "gpu1,gpu0")
assert.equal(Model.droppedColumns(cols, 500, 140, "gpu1"), "gpu0,pid")
// Centered: both sides move. Held by the screen's end: only the near side does.
assert.equal(Model.alongSize(500, 400, -1, 1000, 10), 200)
assert.equal(Model.alongSize(500, 600, 1, 1000, 10), 200)
assert.equal(Model.alongSize(900, 400, -1, 1000, 10), 590)
assert.equal(Model.awaySize(500, 1, 40, 1000), 460)
assert.equal(Model.awaySize(500, -1, 40, 1000), 460)
const min = { width: 560, height: 360 }, def = { width: 860, height: 540 }
assert.deepEqual(Model.clampSize({ width: 10, height: 9999 }, min, { width: 1500, height: 800 }, def), { width: 560, height: 800 })
assert.deepEqual(Model.clampSize({ width: "x", height: null }, min, null, def), def)
// Names come from outside: no Text may fall back to rich text.
for (const f of fs.readdirSync(dir).filter(f => f.endsWith(".qml"))) {
  const qml = fs.readFileSync(path.join(dir, f), "utf8")
  assert.equal((qml.match(/^\s*Text \{/gm) || []).length, f === "Label.qml" ? (qml.match(/^Text \{/gm) || []).length : (qml.match(/textFormat: Text\.PlainText/g) || []).length, f)
}
assert(!/toolTip|tooltipText: .*name/i.test(fs.readFileSync(path.join(dir, "ProcessTable.qml"), "utf8")))
console.log("model ok")
