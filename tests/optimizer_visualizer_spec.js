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
    this.clientWidth = id === "graph" || id === "route-map" ? 900 : 0;
    this.clientHeight = id === "graph" || id === "route-map" ? 600 : 0;
    this.width = 0;
    this.height = 0;
    this.children = [];
  }
  addEventListener(name, callback) { this.listeners.set(name, callback); }
  setPointerCapture() {}
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.children = children; }
  click() { this.clicked = true; }
  getContext() { return this.id === "route-map" ? mapContext : canvasContext; }
}

let drawCount = 0;
const scaleCalls = [];
const translateCalls = [];
const strokeCalls = [];
const mapFills = [], mapStrokes = [];
let mapPath = [], mapDash = [];
const mapContext = new Proxy({}, {
  get(target, key) {
    if (key in target) return target[key];
    if (key === "clearRect") return () => { mapFills.length = 0; mapStrokes.length = 0; };
    if (key === "fillRect") return (x, y, width, height) =>
      mapFills.push({ x, y, width, height, color: target.fillStyle });
    if (key === "beginPath") return () => { mapPath = []; };
    if (key === "moveTo" || key === "lineTo") return (x, y) => { mapPath.push([x, y]); };
    if (key === "setLineDash") return value => { mapDash = [...value]; };
    if (key === "stroke") return () => {
      mapStrokes.push({ color: target.strokeStyle, path: mapPath.slice(), dash: mapDash.slice() });
    };
    return () => {};
  },
  set(target, key, value) { target[key] = value; return true; },
});
let currentPath = [], dash = [];
const canvasContext = new Proxy({}, {
  get(target, key) {
    if (key in target) return target[key];
    if (key === "scale") {
      return (x) => { scaleCalls.push(x); };
    }
    if (key === "translate") {
      return (x, y) => { translateCalls.push([x, y]); };
    }
    if (key === "beginPath") return () => { currentPath = []; };
    if (key === "moveTo" || key === "lineTo") {
      return (x, y) => { currentPath.push([x, y]); };
    }
    if (key === "setLineDash") return (value) => { dash = [...value]; };
    if (key === "stroke") {
      return () => {
        drawCount += 1;
        strokeCalls.push({
          color: target.strokeStyle,
          width: target.lineWidth,
          path: currentPath.slice(),
          dash: dash.slice(),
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
const routeMapScript = fs.readFileSync(
  path.join(__dirname, "..", "offline", "route_map.js"), "utf8"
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
const liveMap = { jobID: 7, status: "ready", revision: 1,
  maps: [{ id: "Azeroth", continent: 0, aspect: 1, worldBounds: [100, 0, 100, 0], boundaries: [] }],
  origin: { c: 0, x: 90, y: 90 },
  hearthstone: { c: 0, x: 70, y: 70 },
  tasks: [
    { routeKey: "a", task: "First task", kind: "availableQuest", questID: 235,
      targetName: "Farmer", points: [{ c: 0, x: 80, y: 80 }] },
    { routeKey: "b", task: "Second task", kind: "objective", questID: 235,
      objectiveText: "Collect livers", targetName: "Goretusk", progressText: "1/8",
      points: [{ c: 0, x: 20, y: 20 }] },
    { routeKey: "c", task: "Third task", kind: "turnin", points: [{ c: 0, x: 50, y: 50 }] },
  ],
};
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
    if (url === "/api/plan/map") return { ok: true, json: async () => liveMap };
    assert.equal(url, "/api/plan/events?after=0");
    return {
      ok: true,
      json: async () => ({
        jobID: 7,
        status: "done",
        events,
        latestSequence: 4,
        droppedThroughSequence: 0,
        mapRevision: 1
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

vm.runInContext(routeMapScript, context);
context.ToDoRouteMap = context.window.ToDoRouteMap;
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

  const wheel = elements.get("graph").listeners.get("wheel");
  wheel({ preventDefault() {}, deltaY: 1 });
  assert.ok(Math.abs(translateCalls.at(-1)[0] - (450 - 1890 * scaleCalls.at(-1))) < 1e-8,
    "wheel zoom stays centered on the current search while following");
  animationFrame(1000);
  assert.ok(Math.abs(translateCalls.at(-1)[0] - (450 - 420 * scaleCalls.at(-1))) < 1e-8,
    "following remains active after zooming and centers the next search branch");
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
  for (let index = 0; index < 40; index += 1) {
    wheel({ preventDefault() {}, deltaY: 1 });
  }
  assert.ok(scaleCalls.at(-1) <= 0.051, "wheel zoom can reach the lower zoom limit");
  elements.get("follow").listeners.get("click")();
  assert.ok(Math.abs(translateCalls.at(-1)[0] - (450 - 420 * scaleCalls.at(-1))) < 1e-8,
    "follow search centers the currently active branch after layout");

  await elements.get("export").listeners.get("click")();
  assert.equal(blobs.length, 1);
  assert.equal(blobs[0].type, "application/json");
  const savedTrace = JSON.parse(blobs[0].parts[0]);
  assert.equal(savedTrace.events.length, 5);
  assert.equal(savedTrace.events[2].path[1].task, "Defeat Wolves");
  assert.equal(savedTrace.map.tasks.length, 3, "saving a live trace includes its candidate map");

  const largeTrace = { events: [
    { type: "progress", path: Array.from({ length: 1000 }, (_, index) =>
      ({ routeKey: `deep:${index}`, task: `Deep ${index}` })) },
    { type: "progress", path: [{ routeKey: "other" }, { routeKey: "other:2" }] },
    { type: "progress", path: [{ routeKey: "new" }, { routeKey: "new:2" }, { routeKey: "new:3" }] },
  ] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "large.json", text: async () => JSON.stringify(largeTrace) }] },
  });
  elements.get("step").listeners.get("click")();
  elements.get("fit").listeners.get("click")();
  const fitScale = scaleCalls.at(-1);
  const fitX = translateCalls.at(-1)[0];
  assert.ok(fitScale < 0.005, "fit graph can zoom below the old fixed limit");
  assert.ok(fitX >= 0 && fitX + 1000 * 210 * fitScale <= 900,
    "the whole deep graph fits within the canvas");
  for (let index = 0; index < 30; index += 1) wheel({ preventDefault() {}, deltaY: 1 });
  assert.ok(scaleCalls.at(-1) < fitScale, "wheel can zoom out beyond the fitted graph");
  const manualPanX = (450 - translateCalls.at(-1)[0]) / scaleCalls.at(-1);
  elements.get("step").listeners.get("click")();
  animationFrame(1500);
  assert.ok(Math.abs((450 - translateCalls.at(-1)[0]) / scaleCalls.at(-1) - manualPanX) < 1e-7,
    "zooming in manual fit mode does not re-enable follow");
  elements.get("follow").listeners.get("click")();
  wheel({ preventDefault() {}, deltaY: 1 });
  elements.get("step").listeners.get("click")();
  animationFrame(1750);
  assert.ok(Math.abs(translateCalls.at(-1)[0] - (450 - 630 * scaleCalls.at(-1))) < 1e-8,
    "follow continues to track new branches at very small zoom levels");
  assert.ok(Math.abs(translateCalls.at(-1)[1] - (300 - 60 * scaleCalls.at(-1))) < 1e-8,
    "follow also tracks the active branch vertically as the graph expands");

  const broadTrace = { events: Array.from({ length: 1200 }, (_, index) =>
    ({ type: "progress", path: [{ routeKey: `branch:${index}` }] })) };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "broad.json", text: async () => JSON.stringify(broadTrace) }] },
  });
  elements.get("timeline").listeners.get("change")({ target: { value: "1199" } });
  elements.get("fit").listeners.get("click")();
  const broadScale = scaleCalls.at(-1);
  const broadY = translateCalls.at(-1)[1];
  assert.ok(broadScale < 0.05, "fit graph can zoom out for many branches");
  assert.ok(broadY >= 0 && broadY + 1199 * 30 * broadScale <= 600,
    "all branches fit vertically within the canvas");

  const timedTrace = { events: [
    { type: "progress", path: [
      { routeKey: "a", task: "First", estimatedTravelSeconds: 40, estimatedTaskSeconds: 20 },
      { routeKey: "b", task: "Second", estimatedTravelSeconds: 100, estimatedTaskSeconds: 20 },
      { routeKey: "zero", task: "Instant", estimatedTravelSeconds: 0, estimatedTaskSeconds: 0 },
      { routeKey: "missing", task: "Unknown", estimatedTaskSeconds: 10 },
    ] },
    { type: "progress", path: [
      { routeKey: "a", task: "First", estimatedTravelSeconds: 40, estimatedTaskSeconds: 20 },
      { routeKey: "b", task: "Hearthstone", hearthstone: true,
        estimatedTravelSeconds: 160, estimatedTaskSeconds: 20 },
    ] },
  ] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "timed.json", text: async () => JSON.stringify(timedTrace) }] },
  });
  strokeCalls.length = 0;
  elements.get("timeline").listeners.get("change")({ target: { value: "1" } });
  const horizontal = strokeCalls.filter(({ path }) => path.length === 2 && path[0][1] === path[1][1]);
  assert.deepEqual(horizontal.map(({ path }) => path[1][0] - path[0][0]).sort((a, b) => a - b),
    [12, 30, 60, 90, 210],
    "edge length uses travel plus task time, with distinct travel choices and a zero-time minimum");
  assert.equal(horizontal.filter(({ dash }) => dash.length).length, 1,
    "missing timing is visibly marked rather than treated as zero");
  elements.get("fit").listeners.get("click")();
  function selectAt(x, y) {
    const [tx, ty] = translateCalls.at(-1), scale = scaleCalls.at(-1);
    const clientX = tx + x * scale, clientY = ty + y * scale;
    const graph = elements.get("graph");
    graph.listeners.get("pointerdown")({ clientX, clientY, pointerId: 1 });
    graph.listeners.get("pointerup")({ clientX, clientY, offsetX: clientX, offsetY: clientY });
  }
  selectAt(90, 0);
  assert.match(elements.get("selection").textContent, /travel 100\.0s · task 20\.0s · total 120\.0s/);
  selectAt(312, 0);
  assert.match(elements.get("selection").textContent, /travel unknown · task 10\.0s · total unknown/);

  const mapTrace = { map: liveMap, events: [
    { type: "incumbent", path: [
      { routeKey: "a", point: { c: 0, x: 80, y: 80 } },
      { routeKey: "instant", noLocation: true },
      { routeKey: "b", point: { c: 0, x: 20, y: 20 } },
    ] },
    { type: "progress", path: [
      { routeKey: "a", point: { c: 0, x: 80, y: 80 } },
      { routeKey: "missing" },
      { routeKey: "c", point: { c: 0, x: 50, y: 50 } },
    ] },
    { type: "progress", path: [
      { routeKey: "a", point: { c: 0, x: 80, y: 80 } },
      { routeKey: "c", hearthstone: true, point: { c: 0, x: 50, y: 50 } },
    ] },
  ] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "map.json", text: async () => JSON.stringify(mapTrace) }] },
  });
  elements.get("map-toggle").listeners.get("click")();
  assert.equal(elements.get("graph").hidden, true);
  assert.equal(elements.get("route-map").hidden, false);
  assert.equal(elements.get("fit").disabled, true);
  elements.get("timeline").listeners.get("change")({ target: { value: "0" } });
  const markerColors = ["#ffd166", "#e8a1ff", "#ff9955", "#b7c8dc"];
  const candidateMarkers = () => mapFills.filter(fill => markerColors.includes(fill.color))
    .map(({ x, y, width, height }) => [x + width / 2, y + height / 2]);
  const firstMarkers = candidateMarkers();
  assert.equal(firstMarkers.length, 3, "all loaded candidate locations are visible");
  assert.ok(firstMarkers.some(([x, y]) => Math.abs(x - 276) < 1e-8 && Math.abs(y - 126) < 1e-8),
    "world north/west coordinates project onto the correct map location");
  assert.deepEqual(mapFills.filter(fill => markerColors.includes(fill.color)).map(fill => fill.color),
    markerColors.slice(0, 3), "candidate points use their task-type colors");
  elements.get("timeline").listeners.get("change")({ target: { value: "1" } });
  assert.deepEqual(candidateMarkers(), firstMarkers, "candidate locations persist as the considered route changes");
  assert.ok(mapStrokes.some(stroke => stroke.color === "#45ff96"), "best route is drawn in green");
  assert.ok(mapStrokes.some(stroke => stroke.color === "#63d8ff"), "considered route is drawn in cyan");
  assert.equal(mapStrokes.filter(stroke => stroke.color === "#45ff96" && stroke.path.length === 2).length, 2,
    "location-free tasks do not break a route");
  assert.equal(mapStrokes.filter(stroke => stroke.color === "#63d8ff" && stroke.path.length === 2).length, 1,
    "missing coordinates do not create an invented connection");
  assert.match(elements.get("map-status").textContent, /3 candidate location/);
  elements.get("route-map").listeners.get("pointermove")({
    offsetX: firstMarkers[0][0], offsetY: firstMarkers[0][1],
  });
  assert.match(elements.get("map-hover").textContent, /First task/);
  assert.match(elements.get("map-hover").textContent, /Pickup: First task \(quest #235\)/);
  assert.match(elements.get("map-hover").textContent, /Target: Farmer/);
  assert.match(elements.get("map-hover").textContent, /Best route: step 1/);
  assert.match(elements.get("map-hover").textContent, /Under consideration: step 1/);
  assert.equal(elements.get("map-hover").hidden, false);
  elements.get("timeline").listeners.get("change")({ target: { value: "2" } });
  assert.ok(mapStrokes.some(stroke => stroke.color === "#63d8ff" && stroke.dash.length),
    "Hearthstone travel is distinguished from a walking connection");

  const sharedMap = { ...liveMap, tasks: [liveMap.tasks[0],
    { ...liveMap.tasks[1], points: [{ ...liveMap.tasks[0].points[0], targetName: "Young Goretusk" }] }] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "shared.json", text: async () => JSON.stringify({
      map: sharedMap, events: [{ type: "progress", path: [{
        routeKey: "b", point: liveMap.tasks[0].points[0],
        estimatedTravelSeconds: 12, estimatedTaskSeconds: 45,
      }] }],
    }) }] },
  });
  elements.get("timeline").listeners.get("change")({ target: { value: "0" } });
  const sharedMarkers = mapFills.filter(fill => markerColors.includes(fill.color));
  assert.deepEqual(sharedMarkers.map(fill => fill.color), ["#ffd166", "#e8a1ff"],
    "overlapping task types are both visible");
  elements.get("route-map").listeners.get("pointermove")({ offsetX: 276, offsetY: 126 });
  const sharedDetails = elements.get("map-hover").textContent;
  assert.match(sharedDetails, /Pickup: First task/);
  assert.match(sharedDetails, /Objective: Second task \(quest #235\)/);
  assert.match(sharedDetails, /Objective: Collect livers/);
  assert.match(sharedDetails, /Target: Young Goretusk/);
  assert.match(sharedDetails, /Progress: 1\/8/);
  assert.match(sharedDetails, /Under consideration: step 1 · travel 12\.0s · task 45\.0s/);
  elements.get("route-map").listeners.get("pointerleave")();
  assert.equal(elements.get("map-hover").hidden, true);

  const acrossMap = { ...liveMap, maps: [
    liveMap.maps[0],
    { id: "Kalimdor", continent: 1, aspect: 1, worldBounds: [100, 0, 100, 0], boundaries: [] },
  ], tasks: [liveMap.tasks[0], { ...liveMap.tasks[1],
    points: [{ c: 1, x: 70, y: 70 }] }] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "continents.json", text: async () => JSON.stringify({
      map: acrossMap, events: [{ type: "progress", path: [
        { routeKey: "a", point: liveMap.tasks[0].points[0] },
        { routeKey: "b", point: { c: 1, x: 70, y: 70 } },
      ] }],
    }) }] },
  });
  elements.get("timeline").listeners.get("change")({ target: { value: "0" } });
  assert.equal(elements.get("map-continent").value, "all", "both continent maps are displayed by default");
  assert.equal(candidateMarkers().length, 2, "candidate markers from both continents remain visible");
  const routeSegments = mapStrokes.filter(stroke => stroke.color === "#63d8ff" && stroke.path.length === 2);
  assert.equal(routeSegments.length, 2);
  assert.deepEqual(routeSegments[0].dash, [], "same-continent connector remains solid");
  assert.deepEqual(routeSegments[1].dash, [2, 5], "cross-map connector is explicitly schematic");
  elements.get("route-map").listeners.get("pointermove")({ offsetX: 589, offsetY: 214 });
  assert.match(elements.get("map-hover").textContent, /Objective: Second task/,
    "hover works on the second continent");
  elements.get("map-continent").value = "0";
  elements.get("map-continent").listeners.get("change")();
  assert.equal(candidateMarkers().length, 1, "an individual continent can still be selected");
  assert.equal(mapStrokes.filter(stroke => stroke.color === "#63d8ff" && stroke.path.length === 2).length, 1,
    "single-continent view does not invent a cross-map line");
  elements.get("map-toggle").listeners.get("click")();
  assert.equal(elements.get("fit").disabled, false);

  let resolveMap;
  context.fetch = async (url) => {
    if (url === "/api/plan/map") return new Promise(resolve => { resolveMap = resolve; });
    return { ok: true, json: async () => ({ jobID: 7, status: "done", events,
      latestSequence: 5, droppedThroughSequence: 0, mapRevision: 1 }) };
  };
  vm.runInContext(script, context);
  await new Promise(resolve => setImmediate(resolve));
  elements.get("map-toggle").listeners.get("click")();
  assert.ok(resolveMap, "opening the live map starts a request");
  const replayMap = { ...liveMap, tasks: [liveMap.tasks[0]] };
  await elements.get("trace-file").listeners.get("change")({
    target: { files: [{ name: "replay.json", text: async () =>
      JSON.stringify({ map: replayMap, events: [] }) }] },
  });
  resolveMap({ ok: true, json: async () => liveMap });
  await new Promise(resolve => setImmediate(resolve));
  animationFrame(2000);
  assert.match(elements.get("map-status").textContent, /1 candidate location/,
    "an old in-flight map request cannot replace a newly loaded replay");

  let nextPoll, eventRequests = 0, mapRequests = 0, resolvePreviousMap;
  context.setTimeout = (callback) => { nextPoll = callback; return 1; };
  context.fetch = async (url) => {
    if (url === "/api/plan/map") {
      mapRequests++;
      if (mapRequests === 1) return new Promise(resolve => { resolvePreviousMap = resolve; });
      return { ok: true, json: async () => ({ ...liveMap, jobID: 8, revision: 2,
        tasks: liveMap.tasks.slice(0, 2) }) };
    }
    eventRequests++;
    return { ok: true, json: async () => ({ jobID: eventRequests === 1 ? 7 : 8,
      status: eventRequests === 1 ? "running" : "done", events: [],
      latestSequence: 0, droppedThroughSequence: 0, mapRevision: eventRequests }) };
  };
  vm.runInContext(script, context);
  await new Promise(resolve => setImmediate(resolve));
  elements.get("map-toggle").listeners.get("click")();
  await nextPoll();
  resolvePreviousMap({ ok: true, json: async () => liveMap });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(mapRequests, 2, "a completed new job retries after an older map request finishes");
  assert.match(elements.get("map-status").textContent, /2 candidate location/);

  let pollError, revision = 1;
  context.setTimeout = (callback) => { pollError = callback; return 1; };
  context.fetch = async (url) => {
    if (url === "/api/plan/map") {
      if (revision > 1) throw new Error("network unavailable");
      return { ok: true, json: async () => liveMap };
    }
    return { ok: true, json: async () => ({ jobID: 7, status: "running", events: [],
      latestSequence: 0, droppedThroughSequence: 0, mapRevision: revision }) };
  };
  vm.runInContext(script, context);
  await new Promise(resolve => setImmediate(resolve));
  elements.get("map-toggle").listeners.get("click")();
  await new Promise(resolve => setImmediate(resolve));
  revision = 2;
  await pollError();
  await new Promise(resolve => setImmediate(resolve));
  animationFrame(2500);
  assert.match(elements.get("map-status").textContent, /network unavailable.*last loaded map/,
    "map refresh failures remain visible even after redraw");

  let livePoll, status = "running", jobID = 20, exact;
  const liveEvents = [
    { sequence: 1, type: "started" },
    { sequence: 2, type: "progress", expandedStates: 10,
      path: [{ routeKey: "a", task: "First" }] },
    { sequence: 3, type: "incumbent", expandedStates: 11,
      bestEstimatedSeconds: 30, path: [{ routeKey: "a", task: "First" }] },
  ];
  context.setTimeout = (callback) => { livePoll = callback; return 1; };
  context.fetch = async (url, options) => {
    if (options?.method === "POST") {
      if (url.endsWith("/pause")) status = "paused";
      else if (url.endsWith("/resume")) status = "running";
      else if (url.endsWith("/cancel")) {
        status = "cancelled";
        liveEvents.push({ sequence: liveEvents.length + 1, type: "finished", status });
      } else throw new Error(`Unexpected control: ${url}`);
      return { ok: true, json: async () => ({ job: { status } }) };
    }
    const after = Number(url.split("after=")[1]);
    return { ok: true, json: async () => ({
      jobID, status, exact, events: liveEvents.filter(event => event.sequence > after),
      latestSequence: liveEvents.length, droppedThroughSequence: 0, mapRevision: 0,
    }) };
  };
  vm.runInContext(script, context);
  await new Promise(resolve => setImmediate(resolve));
  animationFrame(3000);
  assert.match(elements.get("metrics").textContent, /Expanded 11/,
    "live playback catches up without waiting for the replay speed");
  await elements.get("pause-search").listeners.get("click")();
  await livePoll();
  assert.equal(elements.get("pause-search").textContent, "Resume search");
  assert.match(elements.get("metrics").textContent, /Expanded 11/,
    "pausing the search preserves the displayed route");
  await elements.get("pause-search").listeners.get("click")();
  liveEvents.push({ sequence: 4, type: "progress", expandedStates: 20,
    path: [{ routeKey: "b", task: "Next" }] });
  await livePoll();
  animationFrame(3250);
  assert.match(elements.get("metrics").textContent, /Expanded 20/,
    "resuming continues the same search");
  await elements.get("stop-search").listeners.get("click")();
  await livePoll();
  assert.match(elements.get("status").textContent, /cancelled.*not proven optimal.*trace retained/);
  assert.match(elements.get("metrics").textContent, /Expanded 20/,
    "stopping keeps the last displayed search state");
  strokeCalls.length = 0;
  elements.get("fit").listeners.get("click")();
  assert.ok(strokeCalls.some(stroke => stroke.color === "#45ff96"),
    "the best route remains visible after stopping");
  assert.equal(elements.get("stop-search").disabled, true);
  assert.equal(elements.get("timeline").max, "4", "the stopped trace remains available");
  jobID = 21;
  status = "running";
  liveEvents.splice(0, liveEvents.length,
    { sequence: 1, type: "progress", expandedStates: 10,
      path: [{ routeKey: "new", task: "New job" }] });
  await livePoll();
  assert.match(elements.get("status").textContent, /Job 21: running/,
    "the viewer detects a new search after a stopped job");
  await livePoll();
  animationFrame(3500);
  assert.match(elements.get("metrics").textContent, /Expanded 10/,
    "the new search is fetched from its first event");
  status = "done";
  exact = true;
  liveEvents.push({ sequence: 2, type: "finished", status: "done" });
  await livePoll();
  assert.match(elements.get("status").textContent, /optimal within modeled candidates/,
    "a proved result is distinguished from a stopped search");

  console.log("PASS live event playback, route progression, and trace export");
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
