const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class Element {
  constructor(value = "") { this.value = value; this.tagName = value; this.children = []; this.listeners = {}; this.checked = true; this.dataset = {}; this.style = {}; }
  set textContent(value) { this.text = String(value); this.children = []; }
  get textContent() { return (this.text || "") + this.children.map(child => child.textContent).join(" "); }
  setAttribute(name, value) { this.attributes ||= {}; this.attributes[name] = String(value); }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.text = ""; this.children = children; }
  addEventListener(name, fn) { this.listeners[name] = fn; }
  querySelector() { return this.button ||= new Element(); }
}

async function main() {
  const html = fs.readFileSync(path.join(__dirname, "..", "offline", "world_map.html"), "utf8");
  const elements = Object.fromEntries(["map", "filters", "min", "max", "unknown", "world",
    "search", "reset", "status", "details", "hover", "hover-area", "color-mode", "level-legend",
    "walk-network", "network-legend", "time-legend", "cluster-legend", "route-overlay", "include-pvp",
    "route-radius", "route-radius-value", "route-center-pick", "route-center-clear", "route-center-status",
    "radius-overlay", "route-crossing-legend", "route-analysis-status", "route-results-body",
    "zone-graph-search", "zone-quest-export", "zone-graph-status", "zone-graph-legend",
    "zone-level-min", "zone-level-max", "zone-level-bar", "zone-graph", "zone-quest-list-body",
    "zone-graph-tooltip"]
    .map(id => [id, new Element()]));
  elements.min.value = html.match(/id="min"[^>]*value="([^"]+)"/)[1];
  elements.max.value = html.match(/id="max"[^>]*value="([^"]+)"/)[1];
  elements["route-radius"].value = html.match(/id="route-radius"[^>]*value="([^"]+)"/)[1];
  elements["route-radius-value"].textContent = html.match(/id="route-radius-value"[^>]*>([^<]+)</)[1];
  elements.unknown.checked = true;
  elements["walk-network"].checked = false;
  elements["include-pvp"].checked = false;
  elements["color-mode"].value = "type";
  const kinds = ["pickup", "turnin", "objective"].map(kind => new Element(kind));
  const pickupSources = ["npc", "mobItem", "object", "objectItem", "vendorItem", "other"]
    .map(kind => new Element(kind));
  elements.map.getBoundingClientRect = () => ({ width: 1000, height: 600, left: 0, top: 0 });
  elements.map.clientWidth = 998; elements.map.clientHeight = 598;
  elements.map.clientLeft = elements.map.clientTop = 1;
  elements.map.setPointerCapture = () => {};
  const markers = [], networkDots = [], networkLines = [];
  const routeStrokes = [];
  const radiusStrokes = [], radiusLines = [];
  let start, mapBounds;
  elements.map.getContext = () => ({
    clearRect() { markers.length = 0; networkDots.length = 0; networkLines.length = 0; },
    fillRect(x, y, width, height) {
      if (this.fillStyle === "#1d3841") mapBounds = { x, y, width, height };
      if (width === 4 && height === 4) markers.push(this.fillStyle);
      if (width === 3 && height === 3) networkDots.push([x, y]);
    },
    beginPath() {}, moveTo(x, y) { start = [x, y]; },
    lineTo(x, y) { if (this.strokeStyle === "#63806a") networkLines.push([start, [x, y]]); },
    closePath() {}, fill() {}, stroke() {},
  });
  let routePath;
  elements["route-overlay"].getContext = () => ({
    clearRect() { routeStrokes.length = 0; },
    beginPath() { routePath = []; },
    moveTo(x, y) { routePath.push(["move", x, y]); },
    lineTo(x, y) { routePath.push(["line", x, y]); },
    stroke() { routePath.color = this.strokeStyle; routeStrokes.push(routePath); },
  });
  let radiusPath;
  elements["radius-overlay"].getContext = () => ({
    clearRect() { radiusStrokes.length = 0; radiusLines.length = 0; },
    beginPath() { radiusPath = { points: [] }; },
    moveTo(x, y) { radiusPath.points.push(["move", x, y]); },
    lineTo(x, y) { radiusPath.points.push(["line", x, y]); },
    ellipse(x, y, radiusX, radiusY) { Object.assign(radiusPath, { x, y, radiusX, radiusY }); },
    fill() {},
    setLineDash(dash) { this.lineDash = dash; },
    stroke() {
      radiusPath.dash = this.lineDash;
      if (radiusPath.radiusX != null) radiusStrokes.push(radiusPath);
      else radiusLines.push({ ...radiusPath, strokeStyle: this.strokeStyle, lineWidth: this.lineWidth });
    },
  });
  const document = {
    getElementById: id => elements[id],
    createElement: () => new Element(),
    createElementNS: (_, name) => new Element(name),
    querySelectorAll: selector => {
      if (selector === ".kind:checked") return kinds.filter(e => e.checked);
      if (selector === ".kind") return kinds;
      if (selector === ".pickup-source:checked") return pickupSources.filter(e => e.checked);
      if (selector === ".pickup-source") return pickupSources;
      throw new Error(`Unexpected selector ${selector}`);
    },
  };
  const fixture = {
    maps: [{ id: "Azeroth", aspect: 1, worldBounds: [0, 1000, 0, 1000], boundaries: [
      { mapID: 1429, name: "Elwynn Forest", points: [[0.1, 0.1], [0.9, 0.1], [0.9, 0.9], [0.1, 0.9]] },
      { mapID: 1429, name: "Elwynn Forest", points: [[0.15, 0.15], [0.25, 0.15], [0.25, 0.25], [0.15, 0.25]] },
    ], walkNetwork: { nodes: [0.5, 0.5, 0.7, 0.5], edges: [1, 2, 100], baseSpeed: 7 } },
    { id: "Kalimdor", aspect: 1, boundaries: [] }],
    zoneNames: { "1429": "Elwynn Forest" },
    tasks: [
      { questID: 6, title: "Garrick", kind: "pickup", label: "pickup", questLevel: 4, requiredLevel: 2, travelSeconds: 300, activitySeconds: 600, completionSeconds: 900, completionApproximate: true,
        points: [["Azeroth", 0.5, 0.5, 1429, 50, 50, "Marshal", "QuestieDB: NPC (#10)"]] },
      { questID: 6, title: "Garrick", kind: "turnin", label: "turnin", questLevel: 4, requiredLevel: 2, travelSeconds: 300, activitySeconds: 600, completionSeconds: 900, completionApproximate: true,
        points: [["Azeroth", 0.5, 0.5, 1429, 50, 50, "Marshal", "QuestieDB: item Letter (#30) from NPC drop (#11)"]] },
      { questID: 7, title: "Low", kind: "objective", label: "objective", questLevel: 1, travelSeconds: 0, activitySeconds: 0, completionSeconds: 0,
        points: [["Azeroth", 0.7, 0.5, 1429, 70, 50]] },
      { questID: 8, title: "High", kind: "objective", label: "objective", questLevel: 10, travelSeconds: 1800, activitySeconds: 600, completionSeconds: 2400,
        points: [["Azeroth", 0.8, 0.5, 1429, 80, 50]] },
      { questID: 9, title: "Dynamic", kind: "objective", label: "objective", questLevel: -1,
        travelEstimateReason: "Missing mapped pickup, turn-in or objective.",
        points: [["Azeroth", 0.8, 0.6, 1429, 80, 60]] },
      { questID: 10, title: "Highest", kind: "objective", label: "objective", questLevel: 100, travelSeconds: 100,
        points: [["Azeroth", 0.8, 0.7, 1429, 80, 70]] },
      { questID: 11, title: "Maximum data level", kind: "objective", label: "objective", questLevel: 62, travelSeconds: 3600, activitySeconds: 0, completionSeconds: 3600,
        points: [["Azeroth", 0.8, 0.8, 1429, 80, 80]] },
      { questID: 12, title: "PvP", kind: "pickup", label: "pickup", questLevel: 4, pvp: true,
        points: [["Azeroth", 0.6, 0.6, 1429, 60, 60]] },
    ], missing: 1, excluded: { hidden: 2, repeatable: 3, pvp: 4 }, sourceInfo: {
      "QuestieDB: NPC (#10)": { entityKind: "npc", entityID: 10, relation: "NPC" },
      "QuestieDB: item Letter (#30) from NPC drop (#11)": { entityKind: "npc", entityID: 11,
        relation: "NPC drop", items: [{ id: 30, name: "Letter" }], dropRatePercent: 25 },
    }, travelPaths: {
      "6": [["Azeroth", 0.4, 0.4], ["Azeroth", 0.5, 0.6], ["Azeroth", 0.7, 0.5]],
      "7": [["Azeroth", 0.7, 0.5], ["Azeroth", 0.8, 0.5]],
    },
  };
  let request;
  const context = vm.createContext({
    document, window: { addEventListener(name, fn) { this.listeners ||= {}; this.listeners[name] = fn; } },
    fetch: async (url, options) => {
      request = { url, body: JSON.parse(options.body) };
      return { ok: true, json: async () => ({
        ...fixture, tasks: fixture.tasks.filter(task =>
          (!task.pvp || request.body.includePvP) && (task.questLevel > 0
            ? task.questLevel >= request.body.minLevel && task.questLevel <= request.body.maxLevel
            : request.body.includeUnknown)),
      }) };
    },
  });
  const routeCrossings = fs.readFileSync(path.join(__dirname, "..", "offline", "route_crossings.js"), "utf8");
  vm.runInContext(routeCrossings, context);
  assert.match(html, /Level 1<\/span>.*Level 62\+<\/span>/);
  assert.match(html, /<script src="\/route_crossings\.js"><\/script>/);
  assert.match(html, /id="route-radius" type="range"/);
  for (const source of pickupSources) {
    assert.match(html, new RegExp(`class="pickup-source"[^>]*value="${source.value}"[^>]*checked`));
  }
  vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1], context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(elements["route-overlay"].style.left, "1px");
  assert.equal(elements["route-overlay"].style.top, "1px");
  assert.equal(elements["route-overlay"].style.width, "998px");
  assert.equal(elements["route-overlay"].style.height, "598px");
  assert.equal(request.url, "/api/world");
  assert.deepEqual(request.body, { minLevel: 1, maxLevel: 62, includeUnknown: true, includePvP: false });
  assert.match(elements.status.textContent, /6 visible locations/);
  assert.match(elements.status.textContent, /1 source groups/);
  assert.match(elements.status.textContent, /2 Questie-hidden, 3 repeatable, 4 known PvP/);
  assert.deepEqual(markers, ["#ffe078", "#8bd1ff", "#ff9a84", "#ff9a84", "#ff9a84", "#ff9a84"]);
  elements["color-mode"].value = "level"; elements["color-mode"].listeners.change();
  assert.deepEqual(markers, ["hsl(209, 100%, 65%)", "hsl(209, 100%, 65%)",
    "hsl(220, 100%, 65%)", "hsl(188, 100%, 65%)", "#d3d3d3", "hsl(0, 100%, 65%)"]);
  assert.equal(elements["level-legend"].hidden, false);
  elements.min.value = "3"; elements["color-mode"].listeners.change();
  assert.equal(markers[2], "hsl(220, 100%, 65%)");
  elements.min.value = "1";
  elements["color-mode"].value = "type"; elements["color-mode"].listeners.change();
  assert.equal(elements["level-legend"].hidden, true);
  assert.equal(markers[0], "#ffe078");
  elements["color-mode"].value = "time"; elements["color-mode"].listeners.change();
  assert.deepEqual(markers, ["hsl(60, 100%, 65%)", "hsl(60, 100%, 65%)",
    "hsl(120, 100%, 65%)", "hsl(0, 100%, 65%)", "#d3d3d3", "hsl(0, 100%, 65%)"]);
  assert.equal(elements["time-legend"].hidden, false);
  elements.min.value = "3"; elements["color-mode"].listeners.change();
  assert.equal(markers[0], "hsl(60, 100%, 65%)", "time colors do not depend on level filter inputs");
  elements.min.value = "1";
  elements["color-mode"].value = "cluster"; elements["color-mode"].listeners.change();
  assert.equal(elements["cluster-legend"].hidden, false);
  assert.match(html, /within 200 yards/);
  assert.deepEqual(markers.slice(0, 2), ["#ffe078", "#8bd1ff"], "pickup and turn-in retain task-type colors");
  assert.equal(markers[2], markers[3], "nearby objectives share a cluster color");
  assert.equal(markers[3], markers[4], "cluster membership is anchored, not pairwise chaining");
  assert.notEqual(markers[4], markers[5], "objectives outside the cluster radius use a different color");
  elements["color-mode"].value = "time"; elements["color-mode"].listeners.change();
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.match(elements.hover.textContent, /Approx\. quest completion: 15m 0s \(5m 0s walking \+ 10m 0s activity\); some counts, drop rates or level data unavailable/);
  assert.match(elements.hover.textContent, /1 estimated quest itinerary/);
  assert.equal(routeStrokes.length, 2, "duplicate hits from one quest draw its itinerary once");
  assert.equal(routeStrokes[0].color, routeStrokes[1].color, "one quest uses one arrow color");
  assert.equal(elements.hover.children[0].style.color, routeStrokes[0].color);
  const firstQuestColor = routeStrokes[0].color;
  assert.match(elements.hover.children[0].textContent, /Garrick \(#6\)/);
  assert.deepEqual(routeStrokes[0].slice(0, 2), [["move", 442, 242], ["line", 500, 358]]);
  assert.deepEqual(routeStrokes[1].slice(0, 2), [["move", 500, 358], ["line", 616, 300]]);
  assert.equal(routeStrokes[0].length, 5, "each leg has an arrowhead");
  elements.map.listeners.pointermove({ clientX: 674, clientY: 358 });
  assert.match(elements.hover.textContent, /Quest completion estimate unavailable: Missing mapped pickup, turn-in or objective/);
  assert.equal(routeStrokes.length, 0, "unknown quest draws no invented itinerary");
  elements.map.listeners.pointermove({ clientX: 616, clientY: 300 });
  assert.equal(routeStrokes.length, 1, "hovering another quest shows only its itinerary");
  const standaloneQuestColor = routeStrokes[0].color;
  assert.notEqual(standaloneQuestColor, firstQuestColor, "unlinked quests have distinct colors");
  assert.deepEqual(routeStrokes[0].slice(0, 2), [["move", 616, 300], ["line", 674, 300]]);
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(routeStrokes[0].color, firstQuestColor, "quest colors stay stable when the hover target changes");
  elements["color-mode"].value = "type"; elements["color-mode"].listeners.change();
  assert.equal(networkDots.length, 0, "network is off by default");
  elements["walk-network"].checked = true; elements["walk-network"].listeners.change();
  assert.equal(elements["network-legend"].hidden, false);
  assert.deepEqual(networkDots, [[498.5, 298.5], [614.5, 298.5]]);
  assert.deepEqual(networkLines.at(-1), [[500, 300], [616, 300]]);
  assert.match(elements.status.textContent, /2 nodes, 1 connections/);
  elements.map.listeners.pointermove({ clientX: 558, clientY: 304 });
  assert.match(elements.hover.textContent, /Connection #1–#2: 100 yd walking cost \(~14s at 7 yd\/s\)/);
  elements.map.listeners.pointermove({ clientX: 558, clientY: 305 });
  assert.doesNotMatch(elements.hover.textContent, /Connection #1–#2/, "line hit area has a 4px radius");
  elements.map.listeners.pointermove({ clientX: 495, clientY: 300 });
  assert.doesNotMatch(elements.hover.textContent, /Connection #1–#2/, "line hit area does not extend indefinitely past its endpoint");
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.match(elements.hover.textContent, /Walking node #1: 1 connections/);
  elements.map.listeners.pointerdown({ clientX: 500, clientY: 300, pointerId: 1 });
  elements.map.listeners.pointerup({ clientX: 500, clientY: 300 });
  assert.match(elements.details.textContent, /Walking network node #1: 1 walking-cost connection/);
  assert.match(elements.details.textContent, /#2: 100 yd/);
  elements.world.value = "Kalimdor"; elements.world.listeners.change();
  assert.match(elements.status.textContent, /No walking network for this world/);
  assert.equal(networkDots.length, 0);
  elements.world.value = "Azeroth"; elements.world.listeners.change();
  elements["walk-network"].checked = false; elements["walk-network"].listeners.change();
  assert.equal(elements["network-legend"].hidden, true);
  elements.map.listeners.pointermove({ clientX: 558, clientY: 300 });
  assert.doesNotMatch(elements.hover.textContent, /Connection #1–#2/, "hidden network has no line hover");
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(elements["hover-area"].hidden, false);
  assert.equal(elements["hover-area"].style.left, "500px");
  assert.equal(elements["hover-area"].style.top, "300px");
  assert.equal(elements["hover-area"].style.width, "14px");
  assert.equal(elements["hover-area"].style.height, "14px");
  assert.equal(elements.hover.hidden, false);
  assert.match(elements.hover.textContent, /Elwynn Forest/);
  assert.match(elements.hover.textContent, /NPC: Marshal \(#10\)/);
  assert.match(elements.hover.textContent, /Pickup: Garrick \(#6\)/);
  assert.match(elements.hover.textContent, /Drop-source NPC: Marshal \(#11\)/);
  assert.match(elements.hover.textContent, /Item drop: Letter \(#30\) \(25.000% drop rate\)/);
  assert.match(elements.hover.textContent, /Drop-source NPC: Marshal \(#11\)/);
  assert.match(elements.hover.textContent, /Item drop: Letter \(#30\)/);
  elements.map.listeners.pointermove({ clientX: 507, clientY: 307 });
  assert.match(elements.hover.textContent, /Pickup: Garrick/, "marker at the square edge is included");
  elements.map.listeners.pointermove({ clientX: 508, clientY: 300 });
  assert.doesNotMatch(elements.hover.textContent, /Pickup: Garrick/, "marker outside the square is excluded");
  elements.map.listeners.pointermove({ clientX: 326, clientY: 126 });
  assert.equal(elements.hover.hidden, true, "holes in zone boundaries are not labelled");
  elements.map.listeners.pointermove({ clientX: 616, clientY: 416 });
  assert.equal(elements.hover.textContent, "Elwynn Forest");
  elements.map.listeners.pointerleave();
  assert.equal(elements.hover.hidden, true);
  assert.equal(elements["hover-area"].hidden, true);
  assert.equal(routeStrokes.length, 0);
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  elements.map.listeners.pointerdown({ clientX: 500, clientY: 300, pointerId: 1 });
  assert.equal(elements["hover-area"].hidden, true, "square is hidden while dragging");
  assert.equal(routeStrokes.length, 0, "itineraries are hidden while dragging");
  elements.map.listeners.pointerup({ clientX: 500, clientY: 300 });
  assert.match(elements.details.textContent, /Pickup: Garrick/);
  assert.match(elements.details.textContent, /15m 0s \(5m 0s walking \+ 10m 0s activity\)/);
  assert.match(elements.details.textContent, /Turn-in: Garrick/);
  assert.match(elements.details.textContent, /Source: QuestieDB: NPC \(#10\)/);
  assert.match(elements.details.textContent, /Source: QuestieDB: item Letter \(#30\) from NPC drop \(#11\)/);
  assert.match(elements.details.textContent, /minimum player level: 2/);
  assert.match(elements.details.textContent, /Map 1429: 50.0, 50.0/);
  kinds[1].checked = false; kinds[1].listeners.change();
  assert.match(elements.status.textContent, /5 visible locations/);
  elements.search.value = "unmatched"; elements.search.listeners.input();
  assert.match(elements.status.textContent, /0 visible locations/);
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(routeStrokes.length, 0, "filtered-out markers do not show itineraries");
  elements.min.value = "20"; elements.max.value = "10";
  elements.filters.listeners.submit({ preventDefault() {} });
  assert.match(elements.status.textContent, /valid quest level range/);
  elements.min.value = "4"; elements.max.value = "4"; elements.unknown.checked = false;
  elements.search.value = ""; kinds[1].checked = true;
  elements["color-mode"].value = "level";
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(markers, ["hsl(209, 100%, 65%)", "hsl(209, 100%, 65%)"],
    "level 4 stays the same color when the range changes");
  elements.min.value = "1"; elements.max.value = "100"; elements.unknown.checked = true;
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(markers, ["hsl(209, 100%, 65%)", "hsl(209, 100%, 65%)",
    "hsl(220, 100%, 65%)", "hsl(188, 100%, 65%)", "#d3d3d3", "hsl(0, 100%, 65%)",
    "hsl(0, 100%, 65%)"]);
  fixture.maps[0].walkNetwork.edges.push(1, 2, 420, 1, 2, 700, 1, 2, 840);
  elements["walk-network"].checked = true;
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 558, clientY: 300 });
  assert.match(elements.hover.textContent, /100 yd walking cost \(~14s at 7 yd\/s\)/);
  assert.match(elements.hover.textContent, /420 yd walking cost \(~1m 0s at 7 yd\/s\)/);
  assert.match(elements.hover.textContent, /\+ 1 more connections/);
  elements.map.listeners.wheel({ preventDefault() {}, clientX: 500, clientY: 300, deltaY: -1 });
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.deepEqual(routeStrokes[0].slice(0, 2), [["move", 427.5, 227.5], ["line", 500, 372.5]],
    "itinerary follows map zoom");
  elements.map.listeners.pointermove({ clientX: 572.5, clientY: 300 });
  assert.match(elements.hover.textContent, /100 yd walking cost/, "line hover follows zoom");
  fixture.tasks[2].points.push(["Azeroth", 0.5, 0.5, 1429, 50, 50]);
  fixture.travelPaths["7"] = [
    ["Azeroth", 0.5, 0.5], ["Azeroth", 0.5, 0.5],
    ["Kalimdor", 0.3, 0.3], ["Azeroth", 0.7, 0.5],
    ["Azeroth", 0.8, 0.5],
  ];
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.match(elements.hover.textContent, /2 estimated quest itinerary/);
  assert.equal(routeStrokes.length, 3, "multiple hovered quests draw once each; zero-length and different-map legs are skipped");
  assert.equal(routeStrokes[0].color, routeStrokes[1].color);
  assert.notEqual(routeStrokes[0].color, routeStrokes[2].color);
  assert.equal(elements.hover.children[0].style.color, routeStrokes[0].color);
  assert.match(elements.hover.children[0].textContent, /Garrick \(#6\)/);
  assert.equal(elements.hover.children[1].style.color, routeStrokes[2].color);
  assert.match(elements.hover.children[1].textContent, /Low \(#7\)/);
  fixture.tasks[3].points.push(["Azeroth", 0.5, 0.5, 1429, 50, 50]);
  fixture.travelPaths["8"] = [["Azeroth", 0.5, 0.5], ["Azeroth", 0.5, 0.7]];
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(routeStrokes.length, 4);
  assert.equal(new Set(routeStrokes.map(stroke => stroke.color)).size, 3);
  assert.match(elements.hover.textContent, /\+ 1 more entities/);
  assert.match(elements.hover.children[2].textContent, /High \(#8\)/,
    "legend includes quests beyond the first three marker descriptions");
  assert.equal(elements.hover.children[2].style.color, routeStrokes[3].color);
  fixture.questChains = { "6": "6", "7": "6", "60": "6", "61": "6", "8": "8", "62": "8" };
  fixture.chains = { "6": { stages: [6, 7, 60, 61],
    links: [[6, 60], [60, 7], [60, 61]], excluded: 1 },
    "8": { stages: [8, 62], links: [[8, 62]], excluded: 0 } };
  fixture.travelPaths["60"] = [["Azeroth", 0.3, 0.3], ["Azeroth", 0.4, 0.3]];
  fixture.travelPaths["62"] = [["Azeroth", 0.7, 0.7], ["Azeroth", 0.8, 0.7]];
  fixture.tasks.push({ questID: 61, title: "Unmapped stage", kind: "objective",
    label: "objective", questLevel: 4, points: [["Azeroth", 0.5, 0.5, 1429, 50, 50]] });
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(routeStrokes.length, 9, "linked itineraries and directed stage connectors draw once");
  assert.deepEqual(routeStrokes[6][0].slice(1), routeStrokes[1][1].slice(1),
    "connector starts at the preceding quest's turn-in");
  assert.deepEqual(routeStrokes[6][1].slice(1), routeStrokes[3][0].slice(1),
    "connector ends at the next quest's pickup");
  assert.equal(new Set(routeStrokes.map(stroke => stroke.color)).size, 2,
    "hovered quests in one chain and out-of-range stages share a color");
  assert.equal(elements.hover.children.length, 2, "legend has one entry per linked group");
  assert.match(elements.hover.children[0].textContent, /Linked group #6 \(3\/4 mapped\)/);
  assert.match(elements.hover.children[1].textContent, /Linked group #8 \(2\/2 mapped\)/);
  const firstChainColor = elements.hover.children[0].style.color;
  const secondChainColor = elements.hover.children[1].style.color;
  assert.equal(firstChainColor, routeStrokes[0].color, "all stages of a chain share its stable color");
  assert.notEqual(firstChainColor, secondChainColor, "different chains have distinct colors");
  elements.map.listeners.pointermove({
    clientX: mapBounds.x + mapBounds.width * 0.8,
    clientY: mapBounds.y + mapBounds.height * 0.5,
  });
  assert.equal(routeStrokes[0].color, secondChainColor, "a chain keeps its color when hovered elsewhere");
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(elements.hover.children[0].style.color, firstChainColor);
  assert.equal(elements.hover.children[1].style.color, secondChainColor);
  assert.match(elements.hover.textContent, /3\/4 mapped; 1 excluded/);
  assert.match(elements.hover.textContent, /Branches may be alternatives/);
  assert.match(elements.hover.textContent, /1 hovered quest\(s\) have no estimated itinerary/);
  fixture.tasks.pop();
  delete fixture.questChains; delete fixture.chains; delete fixture.travelPaths["60"]; delete fixture.travelPaths["62"];
  for (let id = 20; id < 27; id++) {
    fixture.tasks.push({ questID: id, title: `Quest ${id}`, kind: "objective", label: "objective", questLevel: 4,
      points: [["Azeroth", 0.5, 0.5, 1429, 50, 50]] });
    fixture.travelPaths[String(id)] = [["Azeroth", 0.5, 0.5], ["Azeroth", 0.6, 0.6]];
  }
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.equal(elements.hover.children.length, 10);
  assert.equal(new Set(elements.hover.children.map(entry => entry.style.color)).size, 10,
    "colors remain distinct beyond the fixed palette");
  elements.map.listeners.pointercancel();
  assert.equal(routeStrokes.length, 0, "pointer cancellation clears itineraries");
  const wheel = deltaY => elements.map.listeners.wheel({
    preventDefault() {}, clientX: 600, clientY: 350, deltaY,
  });
  const anchor = [(600 - mapBounds.x) / mapBounds.width, (350 - mapBounds.y) / mapBounds.height];
  for (let i = 0; i < 30; i++) wheel(-1);
  assert.equal(mapBounds.width, 58000, "map can zoom to 100 times the initial scale");
  assert.ok(Math.abs((600 - mapBounds.x) / mapBounds.width - anchor[0]) < 1e-10);
  assert.ok(Math.abs((350 - mapBounds.y) / mapBounds.height - anchor[1]) < 1e-10);
  wheel(1);
  assert.equal(mapBounds.width, 46400, "zooming out works from the higher limit");
  elements["include-pvp"].checked = true;
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(request.body.includePvP, true);
  elements.map.listeners.pointermove({ clientX: 558, clientY: 358 });
  assert.match(elements.hover.textContent, /Pickup: PvP/, "PvP option restores its marker");

  const atCenter = (name, source) => ["Azeroth", 0.5, 0.5, 1429, 50, 50, name, source];
  const npc = "QuestieDB: NPC (#50)", enemy = "QuestieDB: NPC (#44)";
  const liver = "QuestieDB: item Liver (#80) from NPC drop (#44)";
  const tusk = "QuestieDB: item Tusk (#81) from NPC drop (#44)";
  const vendor = "QuestieDB: item Supplies (#82) from vendor (#50)";
  const object = "QuestieDB: object (#60)";
  const nested = "QuestieDB: item Page (#83) from container item Lockbox (#84) from object drop (#60)";
  Object.assign(fixture.sourceInfo, {
    [npc]: { entityKind: "npc", entityID: 50, relation: "NPC", subName: "Innkeeper", minLevel: 15, maxLevel: 15 },
    [enemy]: { entityKind: "npc", entityID: 44, relation: "NPC", minLevel: 8, maxLevel: 9 },
    [liver]: { entityKind: "npc", entityID: 44, relation: "NPC drop", items: [{ id: 80, name: "Liver" }], dropRatePercent: 33.6 },
    [tusk]: { entityKind: "npc", entityID: 44, relation: "NPC drop", items: [{ id: 81, name: "Tusk" }] },
    [vendor]: { entityKind: "npc", entityID: 50, relation: "vendor", items: [{ id: 82, name: "Supplies" }] },
    [object]: { entityKind: "object", entityID: 60, relation: "object" },
    [nested]: { entityKind: "object", entityID: 60, relation: "object drop",
      items: [{ id: 83, name: "Page" }, { id: 84, name: "Lockbox" }] },
  });
  const task = (id, kind, title, name, source) => ({
    questID: id, title: `Grouping ${title}`, kind, label: kind, questLevel: 4,
    points: [atCenter(name, source)],
  });
  fixture.tasks.push(
    task(40, "pickup", "Start", "Salma", npc),
    task(41, "turnin", "Finish", "Salma", npc),
    task(42, "objective", "Kill", "Goretusk", enemy),
    task(43, "objective", "Liver A", "Goretusk", liver),
    task(44, "objective", "Liver B", "Goretusk", liver),
    task(43, "objective", "Liver A", "Goretusk", liver),
    task(45, "objective", "Tusk", "Goretusk", tusk),
    task(46, "objective", "Supplies", "Salma", vendor),
    task(47, "pickup", "Chest", "Chest", object),
    task(48, "objective", "Page", "Chest", nested),
  );
  fixture.tasks.at(-5).points.push(["Azeroth", 0.502, 0.5, 1429, 50.2, 50, "Goretusk", liver]);
  elements.search.value = "Grouping";
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  const hoverText = elements.hover.textContent;
  assert.match(hoverText, /^NPC: Salma \(#50\) — Innkeeper$/m,
    "quest-giver and vendor NPC headings omit level and map coordinates in the tooltip");
  assert.ok(hoverText.indexOf("NPC: Salma (#50) — Innkeeper") < hoverText.indexOf("Pickup: Grouping Start"));
  assert.ok(hoverText.indexOf("Turn-in: Grouping Finish") < hoverText.indexOf("Sold item: Supplies (#82)"));
  assert.ok(hoverText.indexOf("Enemy NPC: Goretusk (#44) | Level 8–9") < hoverText.indexOf("Item drop: Liver (#80) (33.600% drop rate)"));
  assert.ok(hoverText.indexOf("Item drop: Liver (#80)") < hoverText.indexOf("Objective: Grouping Liver A"));
  assert.ok(hoverText.indexOf("Objective: Grouping Liver B") < hoverText.indexOf("Item drop: Tusk (#81)"));
  assert.match(hoverText, /Item drop: Tusk \(#81\) \(drop rate unavailable\)/);
  assert.equal((hoverText.match(/Objective: Grouping Liver A/g) || []).length, 1, "duplicate spawns do not duplicate quests");
  assert.match(hoverText, /\+ 1 nearby location/);
  assert.match(hoverText, /\+ 1 more entities \(click for all\)/);
  assert.doesNotMatch(hoverText, /Object: Chest/, "hover limits are explicit");
  elements.map.listeners.pointerdown({ clientX: 500, clientY: 300, pointerId: 1 });
  elements.map.listeners.pointerup({ clientX: 500, clientY: 300 });
  const detailText = elements.details.textContent;
  assert.match(detailText, /NPC: Salma \(#50\) — Innkeeper \| Level 15 \| Map 1429: 50.0, 50.0/,
    "clicking retains NPC level and coordinates");
  assert.match(detailText, /Object: Chest \(#60\)/);
  assert.match(detailText, /Also Map 1429: 50.2, 50.0/);
  assert.ok(detailText.indexOf("Object: Chest (#60)") < detailText.indexOf("Pickup: Grouping Chest"));
  assert.ok(detailText.indexOf("Object drop: Page (#83) via Lockbox (#84)") < detailText.indexOf("Objective: Grouping Page"));
  assert.match(detailText, /Source: QuestieDB: item Page \(#83\) from container item Lockbox/);

  const mobContainer = "QuestieDB: item Page (#83) from container item Lockbox (#84) from NPC drop (#44)";
  fixture.sourceInfo[mobContainer] = { entityKind: "npc", entityID: 44, relation: "NPC drop",
    items: [{ id: 83, name: "Page" }, { id: 84, name: "Lockbox" }] };
  fixture.tasks.push({
    questID: 60, title: "Filter pickup sources", kind: "pickup", label: "pickup", questLevel: 4,
    points: [
      ["Azeroth", 0.25, 0.5, 1429, 25, 50, "Salma", npc],
      ["Azeroth", 0.5, 0.5, 1429, 50, 50, "Goretusk", liver],
      ["Azeroth", 0.52, 0.5, 1429, 52, 50, "Goretusk", mobContainer],
      ["Azeroth", 0.7, 0.5, 1429, 70, 50, "Chest", object],
      ["Azeroth", 0.8, 0.5, 1429, 80, 50, "Chest", nested],
      ["Azeroth", 0.3, 0.5, 1429, 30, 50, "Salma", vendor],
      ["Azeroth", 0.6, 0.5, 1429, 60, 50, "", "Unknown source"],
    ],
  }, {
    questID: 61, title: "Filter unaffected objective", kind: "objective", label: "objective", questLevel: 4,
    points: [["Azeroth", 0.5, 0.5, 1429, 50, 50, "Goretusk", enemy]],
  }, {
    questID: 62, title: "Filter unaffected turn-in", kind: "turnin", label: "turnin", questLevel: 4,
    points: [["Azeroth", 0.25, 0.5, 1429, 25, 50, "Salma", npc]],
  });
  fixture.travelPaths["60"] = [["Azeroth", 0.5, 0.5], ["Azeroth", 0.7, 0.5]];
  elements.search.value = "Filter";
  elements["walk-network"].checked = false;
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(markers.length, 9, "all pickup sources are visible by default");
  pickupSources.forEach(source => { source.checked = false; });
  pickupSources[0].listeners.change();
  assert.equal(markers.length, 2, "pickup filters leave objectives and turn-ins visible");
  for (const [source, pickupCount] of [["npc", 1], ["mobItem", 2], ["object", 1],
    ["objectItem", 1], ["vendorItem", 1], ["other", 1]]) {
    const option = pickupSources.find(entry => entry.value === source);
    option.checked = true; option.listeners.change();
    assert.equal(markers.length, 2 + pickupCount, `${source} shows only its pickup locations`);
    option.checked = false; option.listeners.change();
  }
  const mobOption = pickupSources.find(entry => entry.value === "mobItem");
  mobOption.checked = true; mobOption.listeners.change();
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.match(elements.hover.textContent, /Pickup: Filter pickup sources/);
  assert.equal(routeStrokes.length, 1, "visible pickup still shows its itinerary");
  elements.map.listeners.pointerdown({ clientX: 500, clientY: 300, pointerId: 1 });
  elements.map.listeners.pointerup({ clientX: 500, clientY: 300 });
  assert.match(elements.details.textContent, /Pickup: Filter pickup sources/);
  mobOption.checked = false; mobOption.listeners.change();
  assert.match(elements.details.textContent, /Click a marker/, "changing source filters clears stale selection");
  elements.map.listeners.pointermove({ clientX: 500, clientY: 300 });
  assert.doesNotMatch(elements.hover.textContent, /Pickup: Filter pickup sources/);
  assert.match(elements.hover.textContent, /Objective: Filter unaffected objective/);
  assert.equal(routeStrokes.length, 0, "hidden pickup no longer draws its itinerary");
  kinds[0].checked = false; kinds[0].listeners.change();
  mobOption.checked = true; mobOption.listeners.change();
  assert.equal(markers.length, 2, "the main pickup toggle overrides source checkboxes");
  kinds[0].checked = true;
  const savedSources = fixture.sourceInfo;
  fixture.sourceInfo = undefined;
  pickupSources.forEach(source => { source.checked = true; });
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(markers.length, 10,
    `older responses retain pickups as unknown sources: ${elements.status.textContent}`);
  assert.match(elements.status.textContent, /Entity details unavailable; restart the server/);
  fixture.sourceInfo = savedSources;
  fixture.maps[0].worldBounds = [2000, 0, 1000, 0];

  fixture.tasks.push(
    { questID: 100, title: "Boundary route", kind: "pickup", label: "pickup", questLevel: 4,
      points: [["Azeroth", 0.3, 0.5, 1429, 30, 50, "Outside pickup"]] },
    { questID: 100, title: "Boundary route", kind: "objective", label: "objective", questLevel: 4,
      points: [["Azeroth", 0.5, 0.55, 1429, 50, 55, "Inside objective"]] },
    { questID: 100, title: "Boundary route", kind: "turnin", label: "turnin", questLevel: 4,
      points: [["Azeroth", 0.2, 0.5, 1429, 20, 50, "Outside hand-in"]] },
  );
  fixture.travelPaths = {
    "100": [["Azeroth", 0.3, 0.5], ["Azeroth", 0.5, 0.55], ["Azeroth", 0.2, 0.5]],
  };
  for (const [questID, questLevel, outsideX] of [[101, 8, 0.25], [102, 9, 0.2]]) {
    fixture.tasks.push(
      { questID, title: `Boundary route ${questID}`, kind: "pickup", label: "pickup", questLevel,
        points: [["Azeroth", outsideX, 0.5, 1429, outsideX * 100, 50, "Outside pickup"]] },
      { questID, title: `Boundary route ${questID}`, kind: "objective", label: "objective", questLevel,
        points: [["Azeroth", 0.5, 0.55, 1429, 50, 55, "Inside objective"]] },
      { questID, title: `Boundary route ${questID}`, kind: "turnin", label: "turnin", questLevel,
        points: [["Azeroth", 0.1, 0.5, 1429, 10, 50, "Outside hand-in"]] },
    );
    fixture.travelPaths[String(questID)] = [
      ["Azeroth", outsideX, 0.5], ["Azeroth", 0.5, 0.55], ["Azeroth", 0.1, 0.5],
    ];
  }
  elements.search.value = "";
  elements.min.value = "1"; elements.max.value = "100"; elements.unknown.checked = true;
  elements.world.value = "Azeroth";
  elements.reset.listeners.click();
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  elements["route-center-pick"].listeners.click();
  assert.equal(elements["route-center-pick"].attributes["aria-pressed"], "true");
  assert.match(elements["route-center-status"].textContent, /Move over the map to preview the radius/);
  const centerX = mapBounds.x + mapBounds.width / 2;
  const centerY = mapBounds.y + mapBounds.height / 2;
  const previewX = mapBounds.x + mapBounds.width * 0.35;
  const previewY = mapBounds.y + mapBounds.height * 0.65;
  elements.map.listeners.pointermove({ clientX: previewX, clientY: previewY });
  assert.equal(radiusStrokes.length, 1, "center cursor previews the radius circle");
  assert.equal(radiusStrokes[0].x, previewX, "preview follows horizontal cursor position");
  assert.equal(radiusStrokes[0].y, previewY, "preview follows vertical cursor position");
  assert.equal(radiusStrokes[0].radiusX, 100 * mapBounds.width / 2000);
  assert.equal(radiusStrokes[0].radiusY, 100 * mapBounds.height / 1000);
  assert.equal(elements.hover.hidden, true, "center cursor hides marker tooltips over the radius preview");
  elements.map.listeners.pointermove({ clientX: centerX, clientY: centerY });
  elements.map.listeners.pointerdown({ clientX: centerX, clientY: centerY, pointerId: 2 });
  elements.map.listeners.pointerup({ clientX: centerX, clientY: centerY });
  assert.equal(elements["route-center-pick"].attributes["aria-pressed"], "true",
    "center cursor remains active to reposition the circle");
  assert.equal(elements["route-results-body"].children.length, 6);
  assert.match(elements["route-results-body"].textContent,
    /→ Into circle 100 4 Pickup: Outside pickup \(Map 1429: 30\.00, 50\.00\) Objective: Inside objective/);
  assert.match(elements["route-results-body"].textContent,
    /→ Out of circle 100 4 Objective: Inside objective \(Map 1429: 50\.00, 55\.00\) Hand-in: Outside hand-in/);
  assert.match(elements["route-analysis-status"].textContent, /3 into and 3 out of the circle/);
  const crossingLegend = elements["route-crossing-legend"];
  assert.equal(crossingLegend.hidden, false);
  assert.equal(crossingLegend.children.length, 2);
  assert.match(crossingLegend.textContent, /Levels 4–8\s+Levels 9–13/);
  const arrowColorForOutside = outsideX => radiusLines.find(line =>
    line.strokeStyle !== "#10212c" && line.points[0]?.[1] === mapBounds.x + outsideX * mapBounds.width
  )?.strokeStyle;
  assert.equal(arrowColorForOutside(0.3), arrowColorForOutside(0.25),
    "levels four and eight share the first five-level color bin");
  assert.notEqual(arrowColorForOutside(0.25), arrowColorForOutside(0.2),
    "level nine uses the next color bin");
  const outsidePixel = [mapBounds.x + 0.3 * mapBounds.width, mapBounds.y + 0.5 * mapBounds.height];
  const insidePixel = [mapBounds.x + 0.5 * mapBounds.width, mapBounds.y + 0.55 * mapBounds.height];
  assert.ok(radiusLines.some(line => line.points.some(([kind, x, y]) =>
    kind === "move" && x === outsidePixel[0] && y === outsidePixel[1])
    && line.points.some(([kind, x, y]) => kind === "line" && x === insidePixel[0] && y === insidePixel[1])),
  "draws a directed connector from the outside step to the inside step");
  elements.map.listeners.pointermove({ clientX: mapBounds.x + mapBounds.width * 0.75, clientY: centerY });
  assert.equal(radiusStrokes.length, 2, "selected and cursor-preview circles are both visible");
  elements["route-radius"].value = "25";
  elements["route-radius"].listeners.input();
  assert.equal(elements["route-radius-value"].textContent, "25 yd");
  assert.equal(radiusStrokes[1].radiusX, 25 * mapBounds.width / 2000);
  assert.equal(radiusLines.length, 0, "removes crossing connectors when the smaller radius has no boundary crossings");
  assert.equal(elements["route-results-body"].children.length, 0);
  assert.match(elements["route-analysis-status"].textContent, /No quest route crosses/);
  assert.equal(crossingLegend.hidden, true, "hides level-bin legend when no crossings remain");
  context.window.listeners.keydown({ key: "Escape", preventDefault() {} });
  assert.equal(elements["route-center-pick"].attributes["aria-pressed"], "false");
  assert.equal(radiusStrokes.length, 1, "Escape exits center cursor mode but keeps the selected circle");
  elements["route-center-clear"].listeners.click();
  assert.equal(elements["route-center-status"].textContent, "No center selected.");
  assert.equal(radiusStrokes.length, 0, "clearing the center removes the circle");

  fixture.zoneNames = {
    "1429": "Elwynn Forest",
    "1436": "Westfall",
    "1453": "Stormwind City",
  };
  fixture.tasks.push(
    { questID: 103, title: "Northshire delivery", kind: "pickup", questLevel: 9,
      points: [["Azeroth", 0.12, 0.15, 1429, 12, 15, "Northshire"]] },
    { questID: 103, title: "Northshire delivery", kind: "turnin", questLevel: 9,
      points: [["Azeroth", 0.2, 0.15, 1436, 20, 15, "Westfall"]] },
    { questID: 104, title: "Westfall return", kind: "pickup", questLevel: 4,
      points: [["Azeroth", 0.25, 0.15, 1436, 25, 15, "Westfall"]] },
    { questID: 104, title: "Westfall return", kind: "turnin", questLevel: 4,
      points: [["Azeroth", 0.3, 0.15, 1453, 30, 15, "Stormwind"]] },
  );
  fixture.travelPaths["103"] = [["Azeroth", 0.12, 0.15], ["Azeroth", 0.2, 0.15]];
  fixture.travelPaths["104"] = [["Azeroth", 0.25, 0.15], ["Azeroth", 0.3, 0.15]];
  elements.filters.listeners.submit({ preventDefault() {} });
  await new Promise(resolve => setImmediate(resolve));
  const graphRows = elements["zone-quest-list-body"].children;
  assert.equal(graphRows.length, 2);
  assert.equal(graphRows[0].children[0].textContent, "4",
    "the complete quest list is sorted by quest level");
  assert.equal(graphRows[0].children[2].textContent, "Westfall return");
  assert.equal(graphRows[1].children[3].textContent, "Elwynn Forest → Westfall");
  assert.equal(elements["zone-graph"].children.filter(child => child.tagName === "path").length, 2,
    "the graph renders one directed edge per cross-zone quest");
  assert.match(elements["zone-graph-status"].textContent, /2 of 2 cross-zone quest/);
  const graphEdge = elements["zone-graph"].children.find(child => child.tagName === "path");
  graphEdge.listeners.pointermove({ clientX: 200, clientY: 100 });
  assert.match(elements["zone-graph-tooltip"].textContent, /Quest 104: Westfall return/);
  assert.match(elements["zone-graph-tooltip"].textContent, /Westfall → Stormwind City/);
  elements["zone-graph-search"].value = "103";
  elements["zone-graph-search"].listeners.input();
  assert.equal(elements["zone-quest-list-body"].children.length, 1);
  assert.equal(elements["zone-graph"].children.filter(child => child.tagName === "path").length, 1);
  console.log("PASS offline world map filters and location details");
}
main().catch(error => { console.error(error); process.exitCode = 1; });
