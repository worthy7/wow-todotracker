const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class Element {
  constructor(id) {
    this.id = id;
    this.value = "";
    this.textContent = "";
    this.listeners = new Map();
    this.clientWidth = id === "graph" ? 900 : 0;
    this.clientHeight = id === "graph" ? 600 : 0;
    this.width = 0;
    this.height = 0;
  }
  addEventListener(name, callback) { this.listeners.set(name, callback); }
  setPointerCapture() {}
  click() { this.clicked = true; }
  getContext() { return canvasContext; }
}

let drawCount = 0;
const scaleCalls = [];
const translateCalls = [];
const strokeCalls = [];
const canvasContext = new Proxy({}, {
  get(target, key) {
    if (key in target) return target[key];
    if (key === "scale") {
      return (x) => { scaleCalls.push(x); };
    }
    if (key === "translate") {
      return (x, y) => { translateCalls.push([x, y]); };
    }
    if (key === "stroke") {
      return () => {
        drawCount += 1;
        strokeCalls.push({
          color: target.strokeStyle,
          width: target.lineWidth,
        });
      };
    }
    if (["fill", "fillText"].includes(key)) {
      return () => { drawCount += 1; };
    }
    return () => {};
  },
  set(target, key, value) { target[key] = value; return true; },
});

const page = fs.readFileSync(
  path.join(__dirname, "..", "offline", "optimizer_visualizer.html"), "utf8"
);
const script = page.match(/<script>([\s\S]*?)<\/script>/)[1];
const elements = new Map();
const speed = new Element("speed");
speed.value = "4";
elements.set("speed", speed);
const created = [];
const blobs = [];
let animationFrame;
const events = [
  { sequence: 1, type: "started" },
  {
    sequence: 2, type: "progress", expandedStates: 10,
    currentBranchDepth: 1, memoizedStates: 8,
    path: [{ routeKey: "accept:33", task: "Accept Wolf Quest" }]
  },
  {
    sequence: 3, type: "incumbent", expandedStates: 12,
    bestEstimatedSeconds: 100,
    path: [
      { routeKey: "accept:33", task: "Accept Wolf Quest" },
      { routeKey: "objective:33:1", task: "Defeat Wolves" },
      ...Array.from({ length: 7 }, (_, index) => ({
        routeKey: `step:${index}`, task: `Step ${index}`
      }))
    ]
  },
  {
    sequence: 4, type: "incumbent", expandedStates: 20,
    bestEstimatedSeconds: 90,
    path: [
      { routeKey: "accept:44", task: "Accept Near Quest" },
      { routeKey: "objective:44:1", task: "Defeat Nearby Wolves" },
    ]
  },
  { sequence: 5, type: "finished", status: "done" },
];
const document = {
  getElementById(id) {
    if (!elements.has(id)) elements.set(id, new Element(id));
    return elements.get(id);
  },
  createElement(tagName) {
    const element = new Element(tagName);
    element.tagName = tagName;
    created.push(element);
    return element;
  }
};
const context = vm.createContext({
  document,
  window: { devicePixelRatio: 1 },
  performance: { now: () => 100 },
  requestAnimationFrame: (callback) => { animationFrame = callback; },
  setTimeout: () => 1,
  fetch: async (url) => {
    assert.equal(url, "/api/plan/events?after=0");
    return {
      ok: true,
      json: async () => ({
        jobID: 7,
        status: "done",
        events,
        latestSequence: 4,
        droppedThroughSequence: 0
      })
    };
  },
  Blob: class {
    constructor(parts, options) { this.parts = parts; this.type = options.type; blobs.push(this); }
  },
  URL: {
    createObjectURL: () => "blob:test",
    revokeObjectURL() {}
  },
  console,
});

vm.runInContext(script, context);

async function main() {
  await new Promise((resolve) => setImmediate(resolve));
  assert.match(elements.get("status").textContent, /Job 7: done/);
  assert.equal(elements.get("timeline").max, "4");
  assert.ok(typeof animationFrame === "function");
  animationFrame(250);
  animationFrame(500);
  animationFrame(750);
  assert.match(elements.get("metrics").textContent, /Expanded 12/);
  assert.ok(drawCount > 0, "the trace is rendered on canvas");
  assert.ok(Math.abs(translateCalls.at(-1)[0] + 1440) < 1,
    "live follow centers a newly created active branch");

  animationFrame(1000);
  animationFrame(1250);
  assert.match(elements.get("metrics").textContent, /Expanded 20/);
  strokeCalls.length = 0;
  elements.get("fit").listeners.get("click")();
  const bestRouteColor = "#45ff96";
  const bestRouteEdges = strokeCalls.filter((stroke) =>
    stroke.color === bestRouteColor);
  assert.equal(bestRouteEdges.length, 2, "only the latest incumbent path is highlighted");
  assert.ok(bestRouteEdges.every((stroke) => stroke.width * scaleCalls.at(-1) >= 2.9),
    "best-route edges are drawn brighter and thicker than explored edges");
  assert.ok(scaleCalls.at(-1) < 1, "fit graph zooms out to show a wide search");
  const wheel = elements.get("graph").listeners.get("wheel");
  for (let index = 0; index < 40; index += 1) {
    wheel({ preventDefault() {}, deltaY: 1 });
  }
  assert.ok(scaleCalls.at(-1) <= 0.051, "wheel zoom can reach the lower zoom limit");
  elements.get("follow").listeners.get("click")();
  assert.ok(Math.abs(translateCalls.at(-1)[0] - 429) < 1,
    "follow search centers the currently active branch after layout");

  elements.get("export").listeners.get("click")();
  assert.equal(blobs.length, 1);
  assert.equal(blobs[0].type, "application/json");
  const savedTrace = JSON.parse(blobs[0].parts[0]);
  assert.equal(savedTrace.events.length, 5);
  assert.equal(savedTrace.events[2].path[1].task, "Defeat Wolves");

  console.log("PASS live event playback, route progression, and trace export");
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
