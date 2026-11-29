"use strict";

const assert = require("node:assert/strict");
const { execFileSync, spawnSync } = require("node:child_process");
const path = require("node:path");
const { buildQuestZoneGraph, findCircleTransitions, findOutsideToInsideTransitions }
  = require("../offline/route_crossings.js");

const maps = [
  { id: "Azeroth", worldBounds: [0, 1000, 0, 1000] },
  { id: "Kalimdor", worldBounds: [0, 1000, 0, 1000] },
];

function task(questID, kind, point, questLevel = 4) {
  return {
    questID, kind, title: `Quest ${questID}`, questLevel,
    points: [["Azeroth", point[0], point[1], 1429, point[0] * 100, point[1] * 100, point[2]]],
  };
}

const data = {
  maps,
  tasks: [
    task(7, "pickup", [0.3, 0.5, "Outside pickup"]),
    task(7, "objective", [0.5, 0.55, "Inside objective"]),
    task(7, "objective", [0.7, 0.5, "Outside objective"]),
    task(7, "turnin", [0.5, 0.5, "Inside hand-in"]),
    task(8, "pickup", [0.5, 0.5, "Inside pickup"]),
    task(8, "objective", [0.3, 0.5, "Outside objective"]),
    task(8, "turnin", [0.5, 0.5, "Inside hand-in"]),
    task(9, "pickup", [0.2, 0.5, "Outside pickup"]),
    task(9, "turnin", [0.3, 0.5, "Outside hand-in"]),
    task(10, "pickup", [0.1, 0.1, "Other continent"], 12),
    {
      questID: 10, kind: "turnin", title: "Quest 10", questLevel: 12,
      points: [["Azeroth", 0.5, 0.5, 1429, 50, 50, "Inside from other continent"]],
    },
    task(11, "pickup", [0.7, 0.5, "Outside pickup"]),
    task(11, "turnin", [0.6, 0.5, "Boundary hand-in"]),
  ],
  travelPaths: {
    "7": [["Azeroth", 0.3, 0.5], ["Azeroth", 0.5, 0.55],
      ["Azeroth", 0.7, 0.5], ["Azeroth", 0.5, 0.5]],
    "8": [["Azeroth", 0.5, 0.5], ["Azeroth", 0.3, 0.5], ["Azeroth", 0.5, 0.5]],
    "9": [["Azeroth", 0.2, 0.5], ["Azeroth", 0.3, 0.5]],
    "10": [["Kalimdor", 0.1, 0.1], ["Azeroth", 0.5, 0.5]],
    "11": [["Azeroth", 0.7, 0.5], ["Azeroth", 0.6, 0.5]],
  },
};

const center = { mapID: "Azeroth", x: 0.5, y: 0.5 };
const results = findOutsideToInsideTransitions(data, center, 100);
assert.deepEqual(results.map(result => result.questID), [7, 7, 10, 11],
  "only routes starting outside are included, with every later entry");
assert.deepEqual(results.slice(0, 2).map(result => [
  result.questLevel, result.outside.kind, result.outside.name, result.inside.kind, result.inside.name,
]), [
  [4, "pickup", "Outside pickup", "objective", "Inside objective"],
  [4, "objective", "Outside objective", "turnin", "Inside hand-in"],
]);
assert.equal(results[2].inside.name, "Inside from other continent",
  "a route arriving from another map is outside before entering the selected circle");
assert.equal(results[3].inside.name, "Boundary hand-in",
  "points exactly on the radius count as inside");
assert.throws(() => findOutsideToInsideTransitions(data, center, 0), /positive number/);
assert.throws(() => findOutsideToInsideTransitions(data, { ...center, x: 2 }, 100), /normalized x\/y/);

const circleTransitions = findCircleTransitions(data, center, 100);
assert.deepEqual(circleTransitions.filter(result => result.questID === 7)
  .map(result => result.direction), ["in", "out", "in"],
"circle analysis includes each entry and exit, while staying-inside paths are omitted");
assert.deepEqual(circleTransitions.filter(result => result.questID === 8)
  .map(result => result.direction), ["out", "in"],
"quests that start inside the circle can still show their exit");
assert.ok(circleTransitions.every(result => result.from && result.to));
assert.ok(!circleTransitions.some(result => result.questID === 9),
  "quests whose route stays outside have no circle crossing");

const graphData = {
  ...data,
  zoneNames: {
    "1429": "Elwynn Forest",
    "1436": "Westfall",
    "1453": "Stormwind City",
  },
  tasks: [...data.tasks,
    {
      questID: 12, title: "Long route", questLevel: 9, kind: "pickup",
      points: [["Azeroth", 0.1, 0.1, 1429, 10, 10, "Northshire"]],
    },
    {
      questID: 12, title: "Long route", questLevel: 9, kind: "objective",
      points: [["Azeroth", 0.2, 0.1, 1436, 20, 10, "Westfall"]],
    },
    {
      questID: 12, title: "Long route", questLevel: 9, kind: "turnin",
      points: [["Azeroth", 0.3, 0.1, 1453, 30, 10, "Stormwind"]],
    },
    {
      questID: 13, title: "Return letter", questLevel: 4, kind: "pickup",
      points: [["Azeroth", 0.4, 0.1, 1436, 40, 10, "Westfall"]],
    },
    {
      questID: 13, title: "Return letter", questLevel: 4, kind: "turnin",
      points: [["Azeroth", 0.5, 0.1, 1429, 50, 10, "Northshire"]],
    },
    {
      questID: 14, title: "Local task", questLevel: 2, kind: "pickup",
      points: [["Azeroth", 0.7, 0.1, 1429, 70, 10, "Northshire"]],
    },
    {
      questID: 14, title: "Local task", questLevel: 2, kind: "turnin",
      points: [["Azeroth", 0.8, 0.1, 1429, 80, 10, "Northshire"]],
    },
  ],
  travelPaths: {
    ...data.travelPaths,
    "12": [["Azeroth", 0.1, 0.1], ["Azeroth", 0.2, 0.1], ["Azeroth", 0.3, 0.1]],
    "13": [["Azeroth", 0.4, 0.1], ["Azeroth", 0.5, 0.1]],
    "14": [["Azeroth", 0.7, 0.1], ["Azeroth", 0.8, 0.1]],
  },
};
const zoneGraph = buildQuestZoneGraph(graphData);
assert.equal(zoneGraph.startName, "Elwynn Forest");
assert.equal(zoneGraph.nodes.find(node => node.start)?.name, "Elwynn Forest");
assert.deepEqual(zoneGraph.quests.map(quest => [quest.questID, quest.questLevel, quest.zones]), [
  [13, 4, ["Westfall", "Elwynn Forest"]],
  [12, 9, ["Elwynn Forest", "Westfall", "Stormwind City"]],
]);
assert.deepEqual(zoneGraph.edges.map(edge => [edge.questID, edge.from, edge.to]), [
  [13, "Westfall", "Elwynn Forest"],
  [12, "Elwynn Forest", "Westfall"],
  [12, "Westfall", "Stormwind City"],
]);
assert.ok(!zoneGraph.quests.some(quest => quest.questID === 14),
  "the graph lists only quests that change zones");

const cli = path.join(__dirname, "..", "offline", "route_crossings_cli.js");
const output = execFileSync(process.execPath,
  [cli, "-", center.mapID, String(center.x), String(center.y), "100"],
  { input: JSON.stringify(data), encoding: "utf8" });
assert.match(output, /^\| Direction \| Quest ID \| Level \| From \| To \|/);
assert.match(output, /\| Into circle \| 7 \| 4 \| Pickup: Outside pickup \(map 1429 30\.00,50\.00\) \| Objective: Inside objective/);
assert.match(output, /\| Out of circle \| 7 \| 4 \| Objective: Inside objective \(map 1429 50\.00,55\.00\) \| Objective: Outside objective \(map 1429 70\.00,50\.00\)/);
const invalid = spawnSync(process.execPath,
  [cli, "-", center.mapID, String(center.x), String(center.y), "0"],
  { input: JSON.stringify(data), encoding: "utf8" });
assert.equal(invalid.status, 1);
assert.match(invalid.stderr, /Radius must be a positive number/);

console.log("PASS route crossing analysis and CLI");
