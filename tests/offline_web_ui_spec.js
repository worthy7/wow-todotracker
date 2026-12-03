const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class Element {
  constructor() {
    this.children = [];
    this.value = "";
    this.classList = { toggle() {} };
    this.textContent = "";
  }
  set textContent(value) {
    this.text = String(value);
    this.children = [];
  }
  get textContent() {
    return this.text + this.children.map((child) => child.textContent).join("\n");
  }
  append(...children) {
    this.children.push(...children.map((child) =>
      typeof child === "string" ? { textContent: child } : child));
  }
  replaceChildren(...children) {
    this.text = "";
    this.children = children;
  }
  addEventListener(name, callback) {
    this.listeners ||= new Map();
    this.listeners.set(name, callback);
  }
  setAttribute(name, value) { this[name] = value; }
  click() { this.clicked = true; }
  querySelector(selector) {
    this.queries ||= new Map();
    if (!this.queries.has(selector)) this.queries.set(selector, new Element());
    return this.queries.get(selector);
  }
}

const html = fs.readFileSync(
  path.join(__dirname, "..", "offline", "fakewow_web.html"), "utf8"
);
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

function openPage(storage = new Map(), scenarioFetch) {
  const elements = new Map();
  const createdElements = [];
  const objectURLs = new Map();
  const revokedURLs = [];
  const scheduledTimeouts = [];
  const openedWindows = [];
  const document = {
    createElement(tag) {
      const element = new Element();
      element.tagName = tag;
      createdElements.push(element);
      return element;
    },
    querySelectorAll: () => [],
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, new Element());
      return elements.get(id);
    },
  };
  let nextObjectURL = 1;
  const context = vm.createContext({
    document,
    window: {
      open: (...args) => {
        openedWindows.push(args);
        return null;
      },
    },
    Blob: class {
      constructor(parts, options) {
        this.parts = parts;
        this.type = options.type;
      }
    },
    URL: {
      createObjectURL(blob) {
        const url = `blob:test/${nextObjectURL++}`;
        objectURLs.set(url, blob);
        return url;
      },
      revokeObjectURL(url) { revokedURLs.push(url); },
    },
    setTimeout(callback, delay) {
      scheduledTimeouts.push({ callback, delay });
      return scheduledTimeouts.length;
    },
    sessionStorage: {
      getItem: (key) => storage.get(key) ?? null,
      setItem: (key, value) => storage.set(key, String(value)),
    },
    TextEncoder,
    btoa,
    fetch: async (endpoint, options) => endpoint === "/api/states"
      ? { ok: true, json: async () => ({ states: [] }) }
      : scenarioFetch(endpoint, options),
  });
  vm.runInContext(script, context);
  return {
    elements, context, createdElements, objectURLs, revokedURLs,
    scheduledTimeouts, openedWindows,
    run: (source) => vm.runInContext(source, context)
  };
}

const {
  elements, context, run, createdElements, objectURLs, scheduledTimeouts,
  openedWindows
} = openPage();

const savedStates = JSON.parse(fs.readFileSync(
  path.join(__dirname, "..", "offline", "states.json"), "utf8"
));
const savedHuman = JSON.parse(
  Buffer.from(savedStates.lvl1human.slice(6), "base64").toString("utf8")
).state;
const template = JSON.parse(Buffer.from(
  run("levelOneTemplate()").slice(6), "base64"
).toString("utf8")).state;
assert.deepEqual(template.worldPosition, savedHuman.worldPosition);
assert.equal(template.mapPosition, undefined);
assert.equal(template.class, "PALADIN");

const state = run(`stateSummary({
  level: 1,
  mapPosition: { mapID: 1429, x: 0.4834, y: 0.4156, zone: "Elwynn Forest" },
  worldPosition: { c: 0, x: -8949.95, y: -132.49, zone: "Elwynn Forest" }
})`);
assert.match(state, /Elwynn Forest/);
assert.match(state, /UI map #1429: 48\.34, 41\.56 \(%\)/);
assert.match(state, /World \(continent 0\): -8949\.950, -132\.490/);
assert.doesNotMatch(run("stateSummary({})"), /NaN|undefined/);
assert.match(run("stateSummary({})"), /coordinates unavailable/);
assert.doesNotMatch(
  run("locationText({ c: 0, x: 0.2, y: 0.3 })"), /UI map|20\.00|30\.00/
);
assert.equal(run('taskLocationText({ locationName: "Unmapped NPC" })'),
  "Unmapped NPC | coordinates unavailable");

run(`
  const candidate = {
    routeKey: "quest-accept:33",
    stop: {
      kind: "availableQuest", questID: 33, questTitle: "Wolves Across the Border",
      point: { c: 0, x: 100, y: 200 }
    },
    point: {
      c: 0, x: -8900.125, y: -150.25, zone: "1429",
      mx: 0.48, my: 0.42, name: "Eagan Peltskin"
    },
    actions: [], estimatedTravelSeconds: 10
  };
  currentCandidatePreview = { candidates: [candidate] };
  renderCandidateList();
`);
const action = elements.get("task-options").textContent;
assert.match(action, /Destination: Eagan Peltskin/);
assert.match(action, /UI map #1429: 48\.00, 42\.00 \(%\)/);
assert.match(action, /World \(continent 0\): -8900\.125, -150\.250/);
assert.doesNotMatch(action, /100\.000, 200\.000/);
assert.match(run("actionTooltip(candidatePresentation(candidate))"),
  /World \(continent 0\): -8900\.125, -150\.250/);

run(`
  currentCandidatePreview = { candidates: [
    { routeKey: "far", stop: { kind: "objective", questTitle: "Far task" },
      estimatedTravelSeconds: 100 },
    { routeKey: "near", stop: { kind: "objective", questTitle: "Near task" },
      estimatedTravelSeconds: 0 }
  ] };
  renderCandidateList();
`);
const candidateOrder = elements.get("task-options").textContent;
assert.ok(candidateOrder.indexOf("Far task") < candidateOrder.indexOf("Near task"),
  "manual candidates should preserve optimizer-provided branch order");

run(`
  routeStates = [
    { stateExport: "TTFW2:root" },
    { stateExport: "TTFW2:after-first" }
  ];
  routeSteps = [{
    source: "optimized",
    task: { routeKey: "quest-accept:33", hearthstoneBefore: true }
  }];
  candidateTraversalRootIndex = 0;
  selectedRouteStateIndex = 1;
`);
const traversalRequest = JSON.parse(
  run("JSON.stringify(candidateTraversalRequest())")
);
assert.equal(traversalRequest.state, "TTFW2:root");
assert.deepEqual(traversalRequest.prefix, [
  { routeKey: "quest-accept:33", hearthstone: true }
]);
run(`
  routeStates = [];
  routeSteps = [];
  selectedRouteStateIndex = 0;
  candidateTraversalRootIndex = 0;
`);

run(`
  routeStates = [
    { state: { level: 1, worldPosition: { c: 0, x: -8903.125, y: -154.25 } } },
    { state: { level: 1, worldPosition: candidate.point } }
  ];
  routeSteps = [{ source: "manual", task: candidatePresentation(candidate) }];
  Object.assign(routeSteps[0].task, { requiredPlayerLevel: 1, questLevel: 2 });
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /Destination: Eagan Peltskin.*UI map #1429: 48\.00, 42\.00/);
assert.match(elements.get("route-nodes").textContent, /travel ~10s \| 5 yd straight-line/);
assert.match(elements.get("route-nodes").textContent, /Quest pickup \| Required level: 1 \| Quest level: 2/);
const pickupRouteAction = elements.get("route-nodes").children[1];
assert.match(pickupRouteAction.children[0].textContent,
  /Pick up Wolves Across the Border \(Eagan Peltskin\)/);
assert.equal(pickupRouteAction.children[2].tagName, "details");
assert.equal(pickupRouteAction.children[2].open, false,
  "verbose route details are collapsed by default");
const transitionIcon = () => elements.get("route-nodes").children[1].children[0].children[0];
assert.equal(transitionIcon().textContent, "!");
assert.equal(transitionIcon()["aria-hidden"], "true");
run(`
  routeSteps = [{ source: "optimized", task: {
    questTitle: "Wolves Across the Border", kind: "turnin",
    point: candidate.point, estimatedTravelSeconds: 0, requiredPlayerLevel: 1, questLevel: 2
  } }];
  routeStates[1].state.worldPosition = routeStates[0].state.worldPosition;
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /World \(continent 0\): -8900\.125, -150\.250/);
assert.equal(transitionIcon().textContent, "?");
assert.match(elements.get("route-nodes").textContent,
  /Optimized action \| Quest turn-in \| Required level: 1 \| Quest level: 2/);
assert.match(elements.get("route-nodes").textContent, /travel ~0s \| 0 yd straight-line/);
run(`
  routeSteps[0].task.estimatedTravelSeconds = 120;
  routeSteps[0].task.hearthstoneBefore = true;
  routeStates[1].state.worldPosition = { ...candidate.point, c: 1 };
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /travel ~120s \| straight-line distance unavailable \| via Hearthstone/);
run(`routeSteps[0].task.kind = "objective"; renderRoute();`);
assert.match(elements.get("route-nodes").textContent,
  /Quest progress task \| Required level: 1 \| Quest level: 2/);
run(`
  routeSteps = [{ source: "manual", task: candidatePresentation({
    stop: { kind: "objective", objectiveTaskType: "collect" }
  }) }];
  renderRoute();
`);
const collectIcon = transitionIcon().textContent;
run(`
  routeSteps = [{ source: "optimized", task: { kind: "objective", objectiveTaskType: "kill" } }];
  renderRoute();
`);
assert.notEqual(transitionIcon().textContent, collectIcon);

run(`
  currentCandidatePreview = { candidates: [{
    routeKey: "no-location", stop: { noLocation: true, name: "No destination" },
    point: candidate.point
  }] };
  renderCandidateList();
`);
assert.match(elements.get("task-options").textContent, /No mapped destination/);
assert.doesNotMatch(elements.get("task-options").textContent, /Destination:|World \(/);
console.log("PASS state, candidate, tooltip, and route location coordinates");

run(`renderState({ state: {}, questLog: { capacity: 40, entries: [{
  questID: 33, title: "Wolves Across the Border", readyToTurnIn: false,
  requiredPlayerLevel: 1, questLevel: 2,
  objectives: [{ id: 1, text: "Tough Wolf Meat: 0/8", current: 3, required: 8 },
               { id: 2, text: "Speak to the scout", complete: true }]
}] } })`);
assert.equal(elements.get("quest-log-section").querySelector("summary").textContent, "Quest log (1/40)");
assert.match(elements.get("quest-log").textContent, /Wolves Across the Border \(#33\)/);
assert.match(elements.get("quest-log").textContent, /Required level: 1 \| Quest level: 2/);
assert.match(elements.get("quest-log").textContent, /Tough Wolf Meat: 3\/8/);
assert.match(elements.get("quest-log").textContent, /Speak to the scout — Complete/);
assert.doesNotMatch(elements.get("quest-log").textContent, /0\/8|Ready to turn in/);
run(`renderState({ state: {}, questLog: { capacity: 40, entries: [{
  questID: 33, readyToTurnIn: true, objectives: []
}] } })`);
assert.match(elements.get("quest-log").textContent, /Quest #33/);
assert.match(elements.get("quest-log").textContent, /Ready to turn in/);
run("renderState({ state: {}, questLog: { capacity: 40, entries: [] } })");
assert.match(elements.get("quest-log").textContent, /No active quests/);
assert.doesNotMatch(elements.get("quest-log").textContent, /Quest #33/);
console.log("PASS quest log names, objective counts, status, and state changes");

run(`renderState({ state: {}, questLog: { capacity: 40, entries: [], completedEntries: [
  { questID: 33, title: "Wolves Across the Border", requiredPlayerLevel: 1, questLevel: 2 },
  { questID: 9999999 }
] } })`);
const completedQuests = elements.get("completed-quests");
const completedSection = elements.get("completed-quests-section");
assert.equal(completedSection.querySelector("summary").textContent, "Completed quests (2)");
assert.deepEqual(completedQuests.children.map((row) => row.textContent), [
  "Wolves Across the Border (#33)\nRequired level: 1 | Quest level: 2",
  "Quest #9999999\nRequired level: unknown | Quest level: unknown"
]);
assert.equal(elements.get("quest-log-section").querySelector("summary").textContent, "Quest log (0/40)");
completedSection.open = true;
run("renderState({ state: {}, questLog: { entries: [], completedEntries: [] } })");
assert.equal(completedSection.open, true);
assert.equal(completedSection.querySelector("summary").textContent, "Completed quests (0)");
assert.equal(completedQuests.textContent, "None");
run("renderState({ state: { completedQuests: { 33: true, 179: false } } })");
// Route-step snapshots omit titled entries; titles seen earlier are reused.
assert.match(completedQuests.textContent, /^Wolves Across the Border \(#33\)/);
console.log("PASS completed quests track selected states separately from the active quest log");

run(`renderState({
  state: { bags: { 750: 8, 159: 2, 9999999: 1 }, bank: { 6948: 1 } },
  itemNames: { 750: "Tough Wolf Meat", 159: "Refreshing Spring Water", 6948: "Hearthstone" }
})`);
assert.deepEqual(elements.get("inventory").children.map((row) => row.textContent), [
  "Refreshing Spring Water\nItem #159\n× 2",
  "Tough Wolf Meat\nItem #750\n× 8",
  "Item #9999999\n× 1",
]);
assert.match(elements.get("bank").textContent, /Hearthstone\nItem #6948\n× 1/);
run(`renderState({ state: { bags: { 750: { name: "Captured name", quantity: 3 } } } })`);
assert.match(elements.get("inventory").textContent, /Captured name\nItem #750\n× 3/);
assert.equal(elements.get("bank").textContent, "None");
console.log("PASS selected inventory and bank show names, IDs, and snapshot quantities");

run(`renderCandidates({ candidates: [], searchInfo: {
  discoveryWarning: "Book-giver status was unavailable for 210 available quests.",
  unestimatedCandidateWarning: "Some travel costs are unavailable."
} })`);
const actionStatus = elements.get("task-status");
assert.equal(actionStatus.className, "status");
assert.equal(actionStatus.text, "0 available action(s) at this state.");
const [diagnostics] = actionStatus.children;
assert.ok(!diagnostics.open);
assert.equal(diagnostics.children[0].textContent, "Diagnostics");
assert.match(diagnostics.children[1].textContent, /Book-giver status was unavailable/);
run('renderCandidates({ error: "Could not load available actions." })');
assert.equal(actionStatus.className, "status error");
assert.equal(actionStatus.textContent, "Could not load available actions.");
assert.equal(actionStatus.children.length, 0);
console.log("PASS non-blocking action warnings are collapsed but errors stay visible");

run(`renderPlan({ status: "rebuilt", message: "Plan built.", route: [],
  stateSnapshots: [{ state: { level: 1 }, stateExport: "TTFW2:test" }],
  summary: { goalSearch: { discoveryWarning:
    "Quest levels unavailable for planning horizon (quest IDs: 12, 14)." } }
})`);
const planStatus = elements.get("plan-status");
assert.match(planStatus.text, /Plan built/);
assert.doesNotMatch(planStatus.text, /quest IDs/);
assert.equal(planStatus.children.length, 1);
assert.ok(!planStatus.children[0].open);
assert.match(planStatus.children[0].textContent, /quest IDs: 12, 14/);

const expandedSteps = run(`expandRouteStateSnapshots([
  { state: { level: 1, quests: { 7: { title: "A" } }, completedQuests: [true], xpState: { xp: 5 } },
    stateExport: "TTFW2:root", questLog: { entries: [{ questID: 7 }] }, itemNames: {} },
  { deltaFrom: 0, delta: { set: { xpState: { xp: 9 } },
    entryChanges: { quests: { unset: ["7"] }, completedQuests: { set: { "7": true } } } },
    questLog: { entries: [] } },
  { deltaFrom: 1 }
], 2)`);
assert.equal(expandedSteps[0].stateExport, "TTFW2:root");
assert.deepEqual(JSON.parse(JSON.stringify(expandedSteps[1].state)), {
  level: 1, quests: {}, completedQuests: { 1: true, 7: true }, xpState: { xp: 9 }
});
assert.deepEqual(JSON.parse(JSON.stringify(expandedSteps[2].questLog)), { entries: [] });
const stepExport = JSON.parse(Buffer.from(expandedSteps[2].stateExport.slice(6), "base64")
  .toString("utf8"));
assert.equal(stepExport.state.xpState.xp, 9);
assert.throws(() => run("expandRouteStateSnapshots([{ state: {}, stateExport: 'x' }, {}], 1)"),
  /invalid state delta/);
console.log("PASS delta-encoded route steps rebuild full states and lazy exports");
run(`renderSearchTree({
  status: "bestFound",
  terminationReason: "maxExpansions",
  terminationMessage: "Goal search reached its 10000-expansion diagnostic limit.",
  expandedStates: 10000,
  memoizedStatePrunes: 12,
  lowerBoundPrunes: 34,
  incumbentBranchPrunes: 56,
  maxExpansions: 10000,
  exact: false,
  bestEstimatedSeconds: 123,
  activeBranch: {
    depth: 1,
    phase: "beforeExpansion",
    costSeconds: 20,
    actions: [{
      routeKey: "quest-accept:33",
      stop: { kind: "availableQuest", questTitle: "Wolves Across the Border" }
    }],
    choiceCursor: {
      remainingCandidates: [{ routeKey: "quest-accept:34" }],
      remainingTravelChoices: [{ hearthstone: false }]
    }
  },
  searchTree: [{
    id: 1, depth: 0, status: "interrupted",
    interruptionReason: "maxExpansions", task: "Start", costSeconds: 0
  }],
  searchTreeLimit: 1000,
  searchTreeOmittedNodes: 9582
}, {
  route: [{
    routeKey: "quest-accept:33", kind: "availableQuest",
    questTitle: "Wolves Across the Border",
    estimatedTravelSeconds: 3, estimatedTaskSeconds: 4
  }],
  summary: { estimatedTotalSeconds: 123 }
})`);
const searchTreeExport = JSON.parse(run("JSON.stringify(activeSearchTree)"));
assert.equal(searchTreeExport.run.terminationReason, "maxExpansions");
assert.equal(searchTreeExport.run.expandedStates, 10000);
assert.equal(searchTreeExport.run.memoizedStatePrunes, 12);
assert.equal(searchTreeExport.run.lowerBoundPrunes, 34);
assert.equal(searchTreeExport.run.incumbentBranchPrunes, 56);
assert.equal(searchTreeExport.run.activeBranch.actions[0].routeKey, "quest-accept:33");
assert.equal(searchTreeExport.run.activeBranch.choiceCursor.remainingCandidates.length, 1);
assert.equal(searchTreeExport.bestRoute.actions[0].task, "Wolves Across the Border");
assert.match(elements.get("search-tree-summary").textContent, /10000 states expanded/);
assert.match(elements.get("search-tree-summary").textContent, /Pruned: memoized 12, lower bound 34, incumbent 56/);
assert.match(elements.get("search-tree-summary").textContent, /next state: Wolves Across the Border/);
assert.match(elements.get("search-tree-summary").textContent, /1 candidate\(s\) and 1 travel choice\(s\)/);
elements.get("open-search-tree").listeners.get("click")();
const openedTreeTab = createdElements.find((element) =>
  element.tagName === "a" && element.clicked);
assert.ok(openedTreeTab, "captured JSON opens through a new-tab link");
assert.equal(openedTreeTab.target, "_blank");
assert.equal(openedTreeTab.rel, "noopener");
assert.equal(openedTreeTab.download, undefined);
assert.equal(JSON.parse(objectURLs.get(openedTreeTab.href).parts[0]).run.expandedStates, 10000);
assert.equal(scheduledTimeouts[0].delay, 60000,
  "the object URL stays valid long enough for the new tab to load");
console.log("PASS captured search tree opens as JSON in a new tab");

run(`renderCandidates({ candidates: [], unmapped: [{ title: "Available quests", items: [{
  title: "Missing starter", reason: "No usable starter coordinates were found.",
  task: { kind: "availableQuest", questID: 34 },
  diagnostics: { sources: ["direct NPC #123"], reasons: ["direct NPC #123: no coordinates"] }
}] }] })`);
const unmapped = elements.get("unmapped-options").textContent;
assert.equal(elements.get("unmapped-options").children[0].children[0].textContent,
  "Missing starter");
assert.match(unmapped, /Quest #34/);
assert.match(unmapped, /Starters checked\s+direct NPC #123/);
assert.match(unmapped, /Lookup details\s+direct NPC #123: no coordinates/);

async function sourceFilterRegression() {
  run(`
    const sourceNPC = {
      routeKey: "quest-accept:33",
      stop: { kind: "availableQuest", questID: 33, questTitle: "Wolves Across the Border" },
      point: candidate.point, actions: [], estimatedTravelSeconds: 10
    };
    const sourceDrop = {
      routeKey: "quest-accept:91741",
      stop: { kind: "availableQuest", questID: 91741, questTitle: "Nibbled-On Book" },
      point: candidate.point, actions: [], estimatedTravelSeconds: 5
    };
    const sourceSnapshot = {
      state: {
        level: 1,
        plannerSettings: {
          goalFilters: { availableQuestMobDrops: true, bookQuests: false },
          includeDungeons: false,
          constraints: { planningHorizonLevels: 4 }
        }
      },
      stateExport: "TTFW2:source-filter-fixture"
    };
    currentStateSnapshot = sourceSnapshot;
    rootStateExport = sourceSnapshot.stateExport;
    routeStates = [sourceSnapshot];
    routeSteps = [];
    selectedRouteStateIndex = 0;
    renderGoalFilters(DEFAULT_GOAL_FILTERS);
    syncPathConstraints(sourceSnapshot);
  `);
  assert.equal(run("currentFilters.bookQuests"), false);
  assert.equal(run("currentFilters.includeDungeons"), false);
  assert.equal(run("currentFilters.classSkills"), false);
  assert.equal(run("currentFilters.flightPathsUndiscovered"), false);
  assert.equal(elements.get("planning-horizon-levels").value, 4);
  run(`
    renderCandidates({ candidates: [sourceNPC, sourceDrop] });
    const mobDropCheckbox = $("goal-filters").children[
      FILTER_OPTIONS.findIndex(({ id }) => id === "availableQuestMobDrops")
    ].children[0];
    mobDropCheckbox.checked = false;
    mobDropCheckbox.listeners.get("change")();
  `);
  assert.equal(run("currentCandidatePreview"), null);
  assert.doesNotMatch(elements.get("task-options").textContent, /Nibbled-On Book/);

  const requests = [];
  context.fetch = async (endpoint, options) => {
    const body = JSON.parse(options.body);
    requests.push({ endpoint, body });
    const snapshot = JSON.parse(run("JSON.stringify(sourceSnapshot)"));
    let response;
    if (endpoint === "/api/candidates") {
      const candidates = JSON.parse(run("JSON.stringify([sourceNPC, sourceDrop])"));
      response = {
        stateSnapshot: snapshot,
        candidatePreview: {
          candidates: body.settings?.goalFilters?.availableQuestMobDrops === false
            ? candidates.slice(0, 1) : candidates
        }
      };
    } else if (endpoint === "/api/goals") {
      response = {
        stateSnapshot: snapshot,
        goalSnapshot: { goals: [], filters: body.goalFilters }
      };
    } else if (endpoint === "/api/plan") {
      response = { job: { status: "done", planSnapshot: {
        route: [], stateSnapshots: [snapshot], summary: {}
      } } };
    } else if (endpoint === "/api/candidate/apply") {
      response = { stateSnapshot: { ...snapshot, stateExport: "TTFW2:applied-fixture" } };
    } else {
      throw new Error(`Unexpected request: ${endpoint}`);
    }
    return { ok: true, json: async () => response };
  };
  await run("getTasks()");
  assert.match(elements.get("task-options").textContent, /Wolves Across the Border/);
  assert.doesNotMatch(elements.get("task-options").textContent, /Nibbled-On Book/);
  await run("getGoals()");
  elements.get("capture-search-events").checked = true;
  elements.get("capture-search-tree").checked = false;
  run(`
    $("search-algorithm").value = "dijkstra";
    $("search-order").value = "input";
    $("seed-with-greedy").checked = false;
    $("ready-quest-delay-penalty").value = "0.25";
    $("minimum-improvement").value = "0";
  `);
  assert.equal(elements.get("build-plan").disabled, false,
    "changing route-search options does not require reloading target tasks");
  await run("buildPlan()");
  const planRequest = requests.find(({ endpoint }) => endpoint === "/api/plan");
  assert.equal(planRequest.body.captureSearchEvents, true);
  assert.equal(planRequest.body.captureSearchTree, false);
  assert.equal(planRequest.body.searchAlgorithm, "dijkstra");
  assert.equal(planRequest.body.searchOrder, "input");
  assert.equal(planRequest.body.seedWithGreedy, false);
  assert.equal(planRequest.body.readyQuestDelayPenaltyWeight, 0.25);
  assert.equal(planRequest.body.minimumImprovementSeconds, 0);
  assert.equal(planRequest.body.maxExpansions, undefined,
    "normal builds do not apply the diagnostic expansion limit");
  await run("applyCandidate(sourceNPC)");
  for (const endpoint of ["/api/candidates", "/api/goals", "/api/plan", "/api/candidate/apply"]) {
    const request = requests.find((entry) => entry.endpoint === endpoint);
    assert.ok(request, `Expected ${endpoint} request`);
    assert.equal(request.body.settings.goalFilters.availableQuestMobDrops, false, endpoint);
    assert.equal(request.body.settings.goalFilters.flightPathsUndiscovered, undefined, endpoint);
    assert.equal(request.body.settings.includeDungeons, false, endpoint);
  }
  const goalRequest = requests.find(({ endpoint }) => endpoint === "/api/goals");
  assert.equal(goalRequest.body.goalFilters.availableQuestMobDrops, false);
  assert.equal(goalRequest.body.goalFilters.flightPathsUndiscovered, undefined);
  assert.equal(run("activePlannerSettings.goalFilters.availableQuestMobDrops"), true,
    "building requests must not mutate captured settings or history");
  assert.equal(run("currentFilters.availableQuestMobDrops"), false,
    "discovery, optimization and actions must preserve the checkbox selection");
  console.log("PASS shared source filters control discovery, actions, and optimization");
}

function targetModeRegression() {
  const page = openPage();
  page.run(`
    currentFilters = Object.fromEntries(
      FILTER_OPTIONS.map(({ id }) => [id, false])
    );
    currentFilters.includeDungeons = false;
    renderGoalFilters(currentFilters);
    $("target-reach-level").checked = true;
    $("target-level").value = "42";
    updateTargetModeVisibility();
  `);
  assert.equal(page.elements.get("goal-filter-section").hidden, true);
  assert.equal(page.elements.get("planning-window-control").hidden, true);
  assert.equal(page.elements.get("planning-window-auto").hidden, false);
  assert.match(page.elements.get("planning-window-auto").textContent, /through level 42/);
  assert.match(page.elements.get("target-description").textContent, /optional/);
  const levelSettings = JSON.parse(page.run(
    "JSON.stringify(settingsWithSourceFilters())"
  ));
  assert.deepEqual(levelSettings.planTarget, { mode: "reachLevel", level: 42 });
  assert.equal(levelSettings.includeDungeons, true);
  assert.ok(Object.values(levelSettings.goalFilters).every(Boolean),
    "reach-level settings include all sources despite hidden saved filters");

  page.run(`
    $("target-reach-level").checked = false;
    $("target-all-tasks").checked = true;
    updateTargetModeVisibility();
  `);
  assert.equal(page.elements.get("goal-filter-section").hidden, false);
  assert.equal(page.elements.get("planning-window-control").hidden, false);
  const allTaskSettings = JSON.parse(page.run(
    "JSON.stringify(settingsWithSourceFilters())"
  ));
  assert.deepEqual(allTaskSettings.planTarget, { mode: "allTasks", level: 60 });
  assert.equal(allTaskSettings.includeDungeons, false);
  assert.ok(Object.values(allTaskSettings.goalFilters).every((enabled) => !enabled),
    "returning to all-tasks mode restores the user's source selections");
  console.log("PASS target modes switch optional tasks, filters, and quest data scope");
}

function openVisualizerRegression() {
  elements.get("open-optimizer-visualizer").listeners.get("click")();
  assert.deepEqual(openedWindows[0], [
    "/optimizer_visualizer.html", "_blank", "noopener"
  ]);
  console.log("PASS live optimizer visualizer opens in a separate tab");
}

async function inputReloadRegression() {
  const storage = new Map();
  const page = openPage(storage);
  for (const [id, value] of Object.entries({
    "state-export-input": "TTFW2:paste-draft",
    "planning-horizon-levels": "5",
    "search-expansion-limit": "4000",
    "goal-search": "scout",
    "objective-search": "meat",
    "task-search": "wolf",
  })) {
    const input = page.elements.get(id);
    input.value = value;
    input.listeners.get("input")();
  }
  const trace = page.elements.get("capture-search-tree");
  trace.checked = false;
  trace.listeners.get("change")();
  page.run(`renderGoalFilters(DEFAULT_GOAL_FILTERS);
    const mobDrops = $("goal-filters").children[
      FILTER_OPTIONS.findIndex(({ id }) => id === "availableQuestMobDrops")
    ].children[0];
    mobDrops.checked = false;
    mobDrops.listeners.get("change")();
    routeSteps = [{ source: "manual" }];`);

  const requests = [];
  const reloaded = openPage(storage, async (endpoint, options) => {
    const body = JSON.parse(options.body);
    requests.push({ endpoint, body });
    const stateSnapshot = { state: { plannerSettings: body.settings || {
      constraints: { planningHorizonLevels: 4 }
    } }, stateExport: "TTFW2:fixture" };
    return { ok: true, json: async () => ({
      stateSnapshot, candidatePreview: { candidates: [] }
    }) };
  });
  assert.equal(reloaded.run("routeSteps.length"), 0);
  assert.equal(reloaded.elements.get("state-export-input").value, "TTFW2:paste-draft");
  assert.equal(reloaded.elements.get("capture-search-tree").checked, false);
  assert.equal(reloaded.elements.get("search-expansion-limit").value, "4000");
  await reloaded.run('selectTemplate("level1", "TTFW2:fixture")');
  for (const [id, value] of Object.entries({
    "planning-horizon-levels": "5",
    "goal-search": "scout", "objective-search": "meat", "task-search": "wolf",
  })) assert.equal(reloaded.elements.get(id).value, value, id);
  assert.equal(reloaded.elements.has("quest-level-gap"), false);
  assert.equal(reloaded.run("currentFilters.availableQuestMobDrops"), false);
  assert.deepEqual(requests.map(({ endpoint }) => endpoint), ["/api/state"]);
  assert.equal(reloaded.elements.get("build-plan").disabled, true,
    "a route cannot be built before target tasks are loaded");
  assert.equal(reloaded.elements.get("get-goals").disabled, false);
  assert.equal(reloaded.elements.get("get-tasks").disabled, true);
  await reloaded.run("getGoals()");
  const settings = requests.find(({ endpoint, body }) =>
    endpoint === "/api/state" && body.settings).body.settings;
  assert.deepEqual(settings.constraints, {
    planningHorizonLevels: 5, minimumQuestXPPercent: 0,
  });
  assert.equal(requests.some(({ endpoint }) => endpoint === "/api/goals"), true);
  assert.equal(reloaded.elements.get("build-plan").disabled, false,
    "loading tasks for the current state and options enables route building");
  assert.match(reloaded.elements.get("goal-filter-status").textContent, /Target tasks are loaded/);
  reloaded.run(`{
    const mobDrops = $("goal-filters").children[
      FILTER_OPTIONS.findIndex(({ id }) => id === "availableQuestMobDrops")
    ].children[0];
    mobDrops.checked = true;
    mobDrops.listeners.get("change")();
  }`);
  assert.equal(reloaded.elements.get("build-plan").disabled, true,
    "changing a loaded option requires loading target tasks again");
  console.log("PASS same-tab reload restores inputs without replaying route history");
}

async function planPauseRegression() {
  const requests = [];
  const page = openPage(new Map(), async (endpoint) => {
    requests.push(endpoint);
    return {
      ok: true,
      json: async () => ({ job: { status: endpoint.endsWith("/pause") ? "paused" : "running" } })
    };
  });
  page.run(`
    routeSteps = [{ source: "existing route" }];
    activePlannerSettings = {
      planTarget: { mode: "allTasks" },
      constraints: { planningHorizonLevels: 4 }
    };
    currentStateSnapshot = {
      state: { plannerSettings: activePlannerSettings },
      stateExport: "TTFW2:pause-controls"
    };
    currentFilters = { ...DEFAULT_GOAL_FILTERS };
    renderGoalFilters(currentFilters);
    $("planning-horizon-levels").value = "4";
    $("target-all-tasks").checked = true;
    $("target-reach-level").checked = false;
    activePlanJobStatus = "running";
    loadedTargetGoalsKey = targetGoalsInputKey();
    planBuildInputSnapshot = planBuildInputKey();
    updatePathConstraintStatus();`);
  page.run(`
    $("target-all-tasks").disabled = true;
    $("target-reach-level").disabled = true;
    $("planning-horizon-levels").disabled = true;
    goalFilterInputs.forEach((input) => { input.disabled = true; });
  `);
  assert.equal(page.elements.get("build-plan").textContent, "Pause");
  await page.run("togglePlanPause()");
  assert.deepEqual(requests, ["/api/plan/pause"]);
  assert.equal(page.elements.get("build-plan").textContent, "Resume");
  assert.equal(page.elements.get("planning-horizon-levels").disabled, false,
    "planning settings are editable after pausing a running search");
  assert.equal(page.run("goalFilterInputs.every((input) => !input.disabled)"), true,
    "target goal filters are editable after pausing a running search");
  assert.notEqual(page.run('$("target-all-tasks").disabled'), true,
    "target mode is editable after pausing a running search");
  assert.equal(page.elements.get("capture-search-events").disabled, false,
    "search settings are editable after pausing a running search");
  assert.equal(page.run("routeSteps[0].source"), "existing route",
    "pausing preserves the current route");
  await page.run("togglePlanPause()");
  assert.deepEqual(requests, ["/api/plan/pause", "/api/plan/resume"]);
  assert.equal(page.elements.get("build-plan").textContent, "Pause");
  assert.equal(page.run("routeSteps[0].source"), "existing route",
    "resuming continues without clearing the current route");
  await page.run("stopActivePlan()");
  assert.deepEqual(requests, ["/api/plan/pause", "/api/plan/resume", "/api/plan/cancel"]);
  assert.equal(page.run("routeSteps[0].source"), "existing route",
    "stopping does not clear the previously applied route");
  assert.match(page.elements.get("plan-status").textContent, /visualizer will retain its trace/);
  assert.equal(page.elements.get("stop-plan").disabled, true,
    "the stop button is disabled while cancellation is pending");
  console.log("PASS plan pause and resume preserve the route");
}

async function pausedPlanSettingsRegression() {
  const requests = [];
  const page = openPage(new Map(), async (endpoint) => {
    requests.push(endpoint);
    return {
      ok: true,
      json: async () => ({ job: { status: "running" } })
    };
  });
  page.run(`
    activePlannerSettings = {
      planTarget: { mode: "allTasks" },
      constraints: { planningHorizonLevels: 4 }
    };
    currentStateSnapshot = {
      state: { plannerSettings: activePlannerSettings },
      stateExport: "TTFW2:paused-settings"
    };
    currentFilters = { ...DEFAULT_GOAL_FILTERS };
    renderGoalFilters(currentFilters);
    $("planning-horizon-levels").value = "4";
    $("target-all-tasks").checked = true;
    $("target-reach-level").checked = false;
    activePlanJobStatus = "paused";
    loadedTargetGoalsKey = targetGoalsInputKey();
    planBuildInputSnapshot = planBuildInputKey();
    updatePathConstraintStatus();
  `);
  page.run('$("state-export-input"); $("load-state");');
  assert.equal(page.elements.get("planning-horizon-levels").disabled, false,
    "planning settings are editable while paused");
  assert.equal(page.elements.get("build-plan").textContent, "Resume");
  assert.equal(page.elements.get("build-plan").disabled, false,
    "the paused search remains resumable until a setting changes");
  assert.equal(page.run("goalFilterInputs.every((input) => !input.disabled)"), true,
    "source filters are editable while paused");
  assert.equal(page.elements.get("get-goals").disabled, false,
    "target tasks can be reloaded while paused");
  assert.equal(page.elements.get("get-tasks").disabled, false,
    "available actions can be refreshed while paused");

  page.run(`
    $("target-reach-level").checked = true;
    $("target-level").value = "40";
    updatePathConstraintStatus();
  `);
  assert.deepEqual(requests, ["/api/plan/cancel"]);
  assert.equal(page.run("planInvalidated"), true);
  assert.equal(page.elements.get("build-plan").textContent, "Stopping...");
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(page.run("activePlanJobStatus"), "running",
    "the server processes cancellation before another plan can be built");
  assert.equal(requests.includes("/api/plan/resume"), false,
    "changed settings never resume the old search");

  page.run(`
    activePlanJobStatus = null;
    planCancelRequestPending = false;
    planInvalidated = false;
    planBuildInputSnapshot = null;
    updatePathConstraintStatus();
  `);
  assert.equal(page.elements.get("get-goals").disabled, false,
    "target tasks can be reloaded after cancellation");
  assert.equal(page.elements.get("build-plan").disabled, true,
    "the changed target settings require loading tasks before rebuilding");
  console.log("PASS changing settings while paused cancels and invalidates the search");
}

async function pausedPlanReloadRegression() {
  const requests = [];
  const page = openPage(new Map(), async (endpoint) => {
    requests.push(endpoint);
    return {
      ok: true,
      json: async () => endpoint === "/api/plan/cancel"
        ? { job: { status: "running" } }
        : { goalSnapshot: { goals: [] } }
    };
  });
  page.run(`
    activePlannerSettings = {
      planTarget: { mode: "allTasks" },
      constraints: { planningHorizonLevels: -2 }
    };
    currentStateSnapshot = {
      state: { plannerSettings: activePlannerSettings },
      stateExport: "TTFW2:paused-reload"
    };
    currentFilters = { ...DEFAULT_GOAL_FILTERS };
    renderGoalFilters(currentFilters);
    $("planning-horizon-levels").value = "-2";
    $("target-all-tasks").checked = true;
    $("target-reach-level").checked = false;
    activePlanJobStatus = "paused";
    planBuildInputSnapshot = planBuildInputKey();
    updatePathConstraintStatus();
  `);
  assert.equal(page.run("pathConstraintValues().planningHorizonLevels"), -2,
    "a negative quest data window is accepted");
  await page.run("getGoals()");
  assert.equal(requests[0], "/api/plan/cancel",
    "loading tasks first stops the paused search built from the old tasks");
  assert.equal(requests.includes("/api/goals"), true,
    "target tasks load while the paused search is stopping");
  assert.equal(requests.includes("/api/plan/resume"), false);
  assert.equal(page.run("planInvalidated"), true);
  console.log("PASS loading tasks while paused stops the paused search");
}

async function runningPlanControlsRegression() {
  const requests = [];
  const page = openPage(new Map(), async (endpoint) => {
    requests.push(endpoint);
    return {
      ok: true,
      json: async () => ({ job: { status: "running" } })
    };
  });
  page.run(`
    activePlannerSettings = {
      planTarget: { mode: "allTasks" },
      constraints: { planningHorizonLevels: 4 }
    };
    currentStateSnapshot = {
      state: { plannerSettings: activePlannerSettings },
      stateExport: "TTFW2:running-settings"
    };
    currentFilters = { ...DEFAULT_GOAL_FILTERS };
    renderGoalFilters(currentFilters);
    $("planning-horizon-levels").value = "4";
    $("target-all-tasks").checked = true;
    $("target-reach-level").checked = false;
    activePlanJobStatus = "running";
    loadedTargetGoalsKey = targetGoalsInputKey();
    planBuildInputSnapshot = planBuildInputKey();
    updatePathConstraintStatus();
  `);
  assert.equal(page.elements.get("planning-horizon-levels").disabled, false,
    "planning settings stay editable while a search runs");
  assert.equal(page.run("goalFilterInputs.every((input) => !input.disabled)"), true,
    "task source settings stay editable while a search runs");
  assert.notEqual(page.elements.get("state-export-input").disabled, true,
    "state exports remain available while a search runs");
  assert.notEqual(page.elements.get("load-state").disabled, true,
    "starting states remain selectable while a search runs");
  assert.equal(page.elements.get("get-goals").disabled, true,
    "target tasks cannot be replaced until the running search stops");
  assert.equal(page.elements.get("build-plan").textContent, "Pause");

  page.run(`
    $("planning-horizon-levels").value = "5";
    updatePathConstraintStatus();
  `);
  assert.deepEqual(requests, ["/api/plan/cancel"]);
  assert.equal(page.run("planInvalidated"), true,
    "changed planner inputs cancel the search built from the old options");
  console.log("PASS running plans leave independent controls available and cancel on setting changes");
}

function zoneGuideRegression() {
  const world = {
    zoneNames: { "1": "Zone One", "2": "Zone Two" },
    eligibleQuestIDs: [10, 11, 12, 13, 14],
    tasks: [
      { kind: "pickup", questID: 10, title: "Future Hunt", questLevel: 8,
        points: [["Kalimdor", 0.4, 0.4, 2, 0.4, 0.4, "Remote Guide", "Quest giver"]] },
      { kind: "objective", questID: 10, title: "Future Hunt", questLevel: 8,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Forest Wolf", "Drops: Wolf Pelt"]] },
      { kind: "pickup", questID: 11, title: "Another Zone", questLevel: 9,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Local Guide", "Quest giver"]] },
      { kind: "objective", questID: 11, title: "Another Zone", questLevel: 9,
        points: [["Kalimdor", 0.4, 0.4, 2, 0.4, 0.4, "Far Wolf", "NPC"]] },
      { kind: "pickup", questID: 12, title: "Already Done", questLevel: 10,
        points: [["Kalimdor", 0.4, 0.4, 2, 0.4, 0.4, "Old Guide", "Quest giver"]] },
      { kind: "objective", questID: 12, title: "Already Done", questLevel: 10,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Old Wolf", "NPC"]] },
      { kind: "objective", questID: 13, title: "Active Hunt", questLevel: 11,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Current Wolf", "NPC"]] },
      { kind: "turnin", questID: 13, title: "Active Hunt", questLevel: 11,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Local Questgiver", "NPC"]] },
      { kind: "pickup", questID: 14, title: "Available Here", questLevel: 12,
        points: [["Kalimdor", 0.5, 0.5, 1, 0.5, 0.5, "Available Guide", "NPC"]] }
    ]
  };
  const taskSnapshot = {
    state: {
      quests: { 13: { active: true } },
      completedQuests: { 12: true }
    },
    tasks: [
      { kind: "availableQuest", questID: 14, questTitle: "Available Here",
        locationName: "Available Guide", status: "available" },
      { kind: "objective", questID: 13, locationName: "Current Wolf" },
      { kind: "turnin", questID: 13, locationName: "Local Questgiver" }
    ]
  };
  const sections = JSON.parse(run(
    `JSON.stringify(buildZoneGuideSections(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}, "1"))`
  ));
  assert.deepEqual(sections.availableHere.map((entry) => entry.task.questID), [14]);
  assert.deepEqual(sections.activeHere.map((entry) => entry.task.questID), [13]);
  assert.deepEqual(sections.turnInsHere.map((entry) => entry.task.questID), [13]);
  assert.deepEqual(sections.pickupsForOtherZones.map((entry) => entry.task.questID), [11]);
  assert.deepEqual(sections.pickUpBeforeArriving.map((entry) => entry.task.questID), [10]);
  assert.deepEqual(sections.gatherForLater.map((entry) => entry.task.questID), [10]);
  assert.match(sections.gatherForLater[0].context, /Remote Guide in Zone Two/);
  assert.ok(Object.values(sections).flat().every((entry) => entry.task.questID !== 12),
    "completed quests are excluded from future-zone preparation hints");
  console.log("PASS zone guide separates current tasks from cross-zone catalog hints");
}

function zoneGuideZoneStatusRegression() {
  const world = {
    zoneNames: {
      "1": "Easy Zone",
      "2": "Pending Zone",
      "3": "Empty Zone",
      "4": "Harder Zone"
    },
    eligibleQuestIDs: [10, 20, 30],
    tasks: [
      { kind: "pickup", questID: 10, questLevel: 5, title: "Easy Quest",
        points: [["Kalimdor", 0.1, 0.1, 1, 0.1, 0.1, "Easy Guide", "Quest giver"]] },
      { kind: "objective", questID: 10, questLevel: 5, title: "Easy Quest",
        points: [["Kalimdor", 0.1, 0.1, 1, 0.1, 0.1, "Easy Mob", "NPC"]] },
      { kind: "pickup", questID: 20, questLevel: 20, title: "Hard Quest",
        points: [["Kalimdor", 0.2, 0.2, 4, 0.2, 0.2, "Hard Guide", "Quest giver"]] },
      { kind: "objective", questID: 20, questLevel: 20, title: "Hard Quest",
        points: [["Kalimdor", 0.2, 0.2, 4, 0.2, 0.2, "Hard Mob", "NPC"]] },
      { kind: "pickup", questID: 30, questLevel: 10, title: "Future Quest",
        points: [["Kalimdor", 0.3, 0.3, 4, 0.3, 0.3, "Remote Guide", "Quest giver"]] },
      { kind: "objective", questID: 30, questLevel: 10, title: "Future Quest",
        points: [["Kalimdor", 0.4, 0.4, 2, 0.4, 0.4, "Pending Mob", "NPC"]] }
    ]
  };
  const taskSnapshot = {
    state: { quests: { 10: { active: true }, 20: { active: true } } },
    tasks: [
      { kind: "objective", questID: 10, locationName: "Easy Mob" },
      { kind: "objective", questID: 20, locationName: "Hard Mob" },
      { kind: "availableQuest", questID: 10, locationName: "Easy Guide" },
      { kind: "availableQuest", questID: 20, locationName: "Hard Guide" }
    ]
  };
  const zones = JSON.parse(run(
    `JSON.stringify(zoneGuideZoneOptions(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}))`
  ));
  assert.deepEqual(zones.map((zone) => zone.id), ["1", "4", "2", "3"],
    "ready zones sort by average quest level, then not-ready zones, then complete zones");
  assert.deepEqual(zones.map((zone) => zone.status),
    ["ready", "ready", "notReady", "complete"]);
  assert.ok(zones[0].greenStrength > zones[1].greenStrength,
    "lower-level ready zones receive a stronger green");
  assert.equal(zones.find((zone) => zone.id === "1").averageQuestLevel, 5,
    "difficulty uses only quests represented in the planner snapshot");
  assert.equal(zones.find((zone) => zone.id === "4").averageQuestLevel, 20);
  assert.equal(zones.find((zone) => zone.id === "2").averageQuestLevel, 1,
    "a catalog-only future quest does not raise the zone level");
  assert.deepEqual(zones.find((zone) => zone.id === "2").pendingPickups, [{
    questTitle: "Future Quest",
    pickupLocation: "Remote Guide",
    pickupZone: "Harder Zone",
    objectiveLocation: "Pending Mob"
  }], "not-ready zones retain friendly pickup and objective details");
  assert.equal(zones.find((zone) => zone.id === "3").averageQuestLevel, 1,
    "zones without a usable planner quest level default to level 1");
  const objectiveOnlySnapshot = {
    ...taskSnapshot,
    tasks: taskSnapshot.tasks.filter((task) => task.kind === "objective")
  };
  const objectiveOnlyZones = JSON.parse(run(
    `JSON.stringify(zoneGuideZoneOptions(${JSON.stringify(world)}, `
    + `${JSON.stringify(objectiveOnlySnapshot)}))`
  ));
  assert.equal(objectiveOnlyZones.find((zone) => zone.id === "1").averageQuestLevel, 1,
    "objective levels do not contribute when no pickup is currently available");
  const unknownLevelWorld = {
    ...world,
    tasks: world.tasks.map((task) => task.questID === 30
      ? { ...task, questLevel: null }
      : task)
  };
  const unknownLevelSnapshot = {
    ...taskSnapshot,
    tasks: [...taskSnapshot.tasks, { kind: "availableQuest", questID: 30 }]
  };
  const unknownLevelZones = JSON.parse(run(
    `JSON.stringify(zoneGuideZoneOptions(${JSON.stringify(unknownLevelWorld)}, `
    + `${JSON.stringify(unknownLevelSnapshot)}))`
  ));
  assert.equal(unknownLevelZones.find((zone) => zone.id === "4").averageQuestLevel, 10.5,
    "an available quest with no usable level contributes the level-1 fallback");
  assert.equal(zones[2].pendingCount, 1,
    "a pending pickup before arrival makes a zone not ready");
  assert.match(run(`zoneGuideOptionLabel(${JSON.stringify(zones[3])})`), /^✓ Empty Zone/);
  const sectionComparisons = JSON.parse(run(`JSON.stringify((() => {
    const allRows = zoneGuideCatalogRows(${JSON.stringify(world)},
      ${JSON.stringify(taskSnapshot.state)});
    const itemSourceZones = zoneGuideSharedItemSourceZones(allRows);
    const index = zoneGuideCatalogIndex(allRows);
    return [...index.rowsByZone].map(([zoneID, rows]) => ({
      scanned: buildZoneGuideSections(${JSON.stringify(world)},
        ${JSON.stringify(taskSnapshot)}, zoneID, allRows, rows, itemSourceZones),
      indexed: buildZoneGuideSections(${JSON.stringify(world)},
        ${JSON.stringify(taskSnapshot)}, zoneID, allRows, rows, itemSourceZones, index)
    }));
  })())`));
  sectionComparisons.forEach(({ scanned, indexed }) =>
    assert.deepEqual(indexed, scanned,
      "the shared zone index preserves the full section projection"));
  console.log("PASS zone guide readiness, difficulty ordering, and completion status");
}

function zoneGuideEligibilityFilterRegression() {
  const world = {
    zoneNames: {
      "1": "Eligible Zone One",
      "2": "Alliance Zone",
      "3": "Ineligible Zone"
    },
    eligibleQuestIDs: [60, 61],
    tasks: [
      { kind: "objective", questID: 60, title: "Unrestricted",
        points: [["Azeroth", 0.1, 0.1, 1, 0.1, 0.1, "Neutral Mob", "NPC"]] },
      { kind: "objective", questID: 61, title: "Eligible",
        points: [["Azeroth", 0.2, 0.2, 2, 0.2, 0.2, "Alliance Mob", "NPC"]] },
      { kind: "objective", questID: 62, title: "Filtered by shared evaluator",
        points: [["Kalimdor", 0.3, 0.3, 3, 0.3, 0.3, "Horde Mob", "NPC"]] },
    ]
  };
  const state = { faction: "Alliance" };
  const rows = JSON.parse(run(
    `JSON.stringify(zoneGuideCatalogRows(${JSON.stringify(world)}, `
    + `${JSON.stringify(state)}))`
  ));
  assert.deepEqual(rows.map((row) => row.task.questID), [60, 61],
    "the server's shared eligibility projection filters all-level catalog hints");
  const taskSnapshot = { state, tasks: [] };
  const zones = JSON.parse(run(
    `JSON.stringify(zoneGuideZoneOptions(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}, "3"))`
  ));
  assert.deepEqual(zones.map((zone) => zone.id).sort(), ["1", "2", "3"],
    "zones remain selectable even when their catalog hints are ineligible");
  assert.equal(zones.find((zone) => zone.id === "3").status, "complete",
    "a zone with no character-eligible guide entries is treated as empty");
  const withoutProjection = { ...world };
  delete withoutProjection.eligibleQuestIDs;
  assert.throws(() => run(
    `JSON.stringify(zoneGuideCatalogRows(${JSON.stringify(withoutProjection)}, {}))`
  ), /character-specific quest eligibility/,
  "missing eligibility data must fail clearly instead of exposing every catalog hint");
  console.log("PASS zone guide uses shared quest-availability projection");
}

function zoneGuideStarterFactionRegression() {
  const giverSource = "QuestieDB: NPC (#5810)";
  const itemSource = "QuestieDB: item Singed Scale (#6486) from NPC drop (#3130)";
  const world = {
    zoneNames: { "10": "The Barrens", "20": "Objective Zone" },
    eligibleQuestIDs: [1498],
    tasks: [
      { kind: "pickup", questID: 1498, title: "Path of Defense",
        points: [["Kalimdor", 0.1, 0.1, 10, 0.1, 0.1, "Uzzek", giverSource]] },
      { kind: "objective", questID: 1498, title: "Path of Defense",
        points: [["Kalimdor", 0.2, 0.2, 20, 0.2, 0.2, "Thunder Lizard", itemSource]] }
    ],
    sourceInfo: {
      [giverSource]: {
        entityKind: "npc", entityID: 5810, relation: "NPC",
        friendlyToFaction: "H"
      },
      [itemSource]: {
        entityKind: "npc", entityID: 3130, relation: "NPC drop",
        items: [{ id: 6486, name: "Singed Scale" }]
      }
    }
  };
  const alliance = { faction: "Alliance" };
  const allianceSections = JSON.parse(run(
    `JSON.stringify(buildZoneGuideSections(${JSON.stringify(world)}, `
    + `${JSON.stringify({ state: alliance, tasks: [] })}, "20"))`
  ));
  assert.deepEqual(allianceSections.pickUpBeforeArriving, [],
    "Horde-friendly direct quest givers cannot create Alliance preparation hints");
  assert.deepEqual(allianceSections.gatherForLater, [],
    "objectives without a faction-eligible pickup are not shown as future gathering");
  const hordeSections = JSON.parse(run(
    `JSON.stringify(buildZoneGuideSections(${JSON.stringify(world)}, `
    + `${JSON.stringify({ state: { faction: "Horde" }, tasks: [] })}, "20"))`
  ));
  assert.deepEqual(hordeSections.pickUpBeforeArriving
    .map((entry) => entry.task.questID), [1498]);
  console.log("PASS zone guide excludes opposing-faction direct quest givers");
}

function zoneGuideSharedItemSourceRegression() {
  const world = {
    zoneNames: {
      "1": "Quest Starter",
      "2": "Shared Vendor One",
      "3": "Shared Vendor Two",
      "4": "Single Vendor"
    },
    eligibleQuestIDs: [50, 51, 52, 54, 55, 56],
    tasks: [
      { kind: "pickup", questID: 50, title: "Shared Item Quest",
        points: [["Azeroth", 0.1, 0.1, 1, 0.1, 0.1, "Starter", "QuestieDB: NPC (#1)"]] },
      { kind: "objective", questID: 50, title: "Shared Item Quest",
        points: [["Azeroth", 0.2, 0.2, 2, 0.2, 0.2, "Vendor One",
          "QuestieDB: item Coarse Thread (#2320) from vendor (#2)"]] },
      { kind: "objective", questID: 51, title: "Another Shared Item Quest",
        points: [["Azeroth", 0.3, 0.3, 3, 0.3, 0.3, "Vendor Two",
          "QuestieDB: item Coarse Thread (#2320) from vendor (#3)"]] },
      { kind: "pickup", questID: 52, title: "Single Vendor Quest",
        points: [["Azeroth", 0.1, 0.1, 1, 0.1, 0.1, "Starter", "QuestieDB: NPC (#1)"]] },
      { kind: "objective", questID: 52, title: "Single Vendor Quest",
        points: [["Azeroth", 0.4, 0.4, 4, 0.4, 0.4, "Only Vendor",
          "QuestieDB: item Rare Part (#999) from vendor (#4)"]] },
      { kind: "pickup", questID: 54, title: "Shared Potion Quest",
        points: [["Azeroth", 0.1, 0.1, 1, 0.1, 0.1, "Starter", "QuestieDB: NPC (#1)"]] },
      { kind: "objective", questID: 54, title: "Shared Potion Quest",
        points: [["Azeroth", 0.5, 0.5, 2, 0.5, 0.5, "Potion Dropper One",
          "QuestieDB: item Minor Mana Potion (#2455) from NPC drop (#5)"]] },
      { kind: "objective", questID: 55, title: "Another Potion Quest",
        points: [["Azeroth", 0.6, 0.6, 3, 0.6, 0.6, "Potion Dropper Two",
          "QuestieDB: item Minor Mana Potion (#2455) from NPC drop (#6)"]] },
      { kind: "pickup", questID: 56, title: "Single Mob Drop Quest",
        points: [["Azeroth", 0.1, 0.1, 1, 0.1, 0.1, "Starter", "QuestieDB: NPC (#1)"]] },
      { kind: "objective", questID: 56, title: "Single Mob Drop Quest",
        points: [["Azeroth", 0.7, 0.7, 4, 0.7, 0.7, "Only Dropper",
          "QuestieDB: item Rare Claw (#1000) from NPC drop (#7)"]] }
    ],
    sourceInfo: {
      "QuestieDB: item Coarse Thread (#2320) from vendor (#2)": {
        relation: "vendor", items: [{ id: 2320, name: "Coarse Thread" }]
      },
      "QuestieDB: item Coarse Thread (#2320) from vendor (#3)": {
        relation: "vendor", items: [{ id: 2320, name: "Coarse Thread" }]
      },
      "QuestieDB: item Rare Part (#999) from vendor (#4)": {
        relation: "vendor", items: [{ id: 999, name: "Rare Part" }]
      },
      "QuestieDB: item Minor Mana Potion (#2455) from NPC drop (#5)": {
        relation: "NPC drop", items: [{ id: 2455, name: "Minor Mana Potion" }]
      },
      "QuestieDB: item Minor Mana Potion (#2455) from NPC drop (#6)": {
        relation: "NPC drop", items: [{ id: 2455, name: "Minor Mana Potion" }]
      },
      "QuestieDB: item Rare Claw (#1000) from NPC drop (#7)": {
        relation: "NPC drop", items: [{ id: 1000, name: "Rare Claw" }]
      }
    }
  };
  const taskSnapshot = { state: {}, tasks: [] };
  const result = JSON.parse(run(
    `JSON.stringify(["2", "3", "4"].map(zoneID => `
    + `buildZoneGuideSections(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}, zoneID)))`
  ));
  assert.deepEqual(result[0].pickUpBeforeArriving, [],
    "an item sold in multiple zones must not imply a required trip to one seller's zone");
  assert.deepEqual(result[0].gatherForLater, []);
  assert.deepEqual(result[1].pickUpBeforeArriving, []);
  assert.deepEqual(result[2].pickUpBeforeArriving
    .map((entry) => entry.task.questID).sort((left, right) => left - right), [52, 56],
  "item sources found in only one catalogued zone remain zone-specific hints");
  console.log("PASS zone guide ignores shared item sources as zone-exclusive objectives");
}

function zoneGuideDungeonZoneRegression() {
  const world = {
    zoneNames: { "10": "Parent Zone", "20": "Quest Starter Zone" },
    eligibleQuestIDs: [77],
    tasks: [
      { kind: "pickup", questID: 77, title: "Dungeon Quest", questLevel: 20,
        points: [["Azeroth", 0.1, 0.1, 20, 0.1, 0.1, "Starter", "QuestieDB: NPC (#1)"]] },
      { kind: "objective", questID: 77, title: "Dungeon Quest", questLevel: 20,
        points: [["Azeroth", 0.2, 0.2, 10, 0.2, 0.2, "Uldaman Mob",
          "QuestieDB: NPC (#16)", 1337, "Uldaman"]] }
    ]
  };
  const taskSnapshot = { state: {}, tasks: [] };
  const rows = JSON.parse(run(
    `JSON.stringify(zoneGuideCatalogRows(${JSON.stringify(world)}))`
  ));
  assert.equal(rows[1].zoneID, "dungeon:1337");
  assert.equal(rows[1].zoneName, "Uldaman (Dungeon)");
  const sections = JSON.parse(run(
    `JSON.stringify(buildZoneGuideSections(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}, "dungeon:1337"))`
  ));
  assert.deepEqual(sections.pickUpBeforeArriving
    .map((entry) => entry.task.questID), [77]);
  const zones = JSON.parse(run(
    `JSON.stringify(zoneGuideZoneOptions(${JSON.stringify(world)}, `
    + `${JSON.stringify(taskSnapshot)}))`
  ));
  assert.ok(zones.some((zone) =>
    zone.id === "dungeon:1337" && zone.name === "Uldaman (Dungeon)"));
  assert.ok(zones.some((zone) => zone.id === "10" && zone.status === "complete"),
    "the objective is not attributed to the dungeon entrance's parent zone");
  console.log("PASS zone guide separates dungeon objectives from parent zones");
}

assert.equal(html.includes('id="quest-level-gap"'), false);
assert.match(html, /<input id="capture-search-tree" type="checkbox">/,
  "detailed diagnostic capture is off by default");
assert.equal(html.includes('id="near-term-focus-hours"'), false,
  "stale controls must not break page initialization");
assert.ok(html.indexOf('id="target-all-tasks"') < html.indexOf('id="get-goals"'));
assert.ok(html.indexOf('id="planning-horizon-levels"') < html.indexOf('id="get-goals"'));
assert.ok(html.indexOf('id="get-goals"') < html.indexOf('id="goal-data-section"'));
assert.ok(html.indexOf('id="goal-data-section"') < html.indexOf('id="build-plan"'));
Promise.resolve().then(targetModeRegression).then(sourceFilterRegression).then(inputReloadRegression)
  .then(zoneGuideRegression)
  .then(zoneGuideZoneStatusRegression)
  .then(zoneGuideEligibilityFilterRegression)
  .then(zoneGuideStarterFactionRegression)
  .then(zoneGuideSharedItemSourceRegression)
  .then(zoneGuideDungeonZoneRegression)
  .then(planPauseRegression).then(pausedPlanSettingsRegression)
  .then(pausedPlanReloadRegression)
  .then(runningPlanControlsRegression)
  .then(openVisualizerRegression).catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
