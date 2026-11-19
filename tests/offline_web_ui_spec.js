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
  const document = {
    createElement: () => new Element(),
    querySelectorAll: () => [],
    getElementById(id) {
      if (!elements.has(id)) elements.set(id, new Element());
      return elements.get(id);
    },
  };
  const context = vm.createContext({
    document,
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
  return { elements, context, run: (source) => vm.runInContext(source, context) };
}

const { elements, context, run } = openPage();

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
  routeStates = [
    { state: { level: 1, worldPosition: { c: 0, x: -8903.125, y: -154.25 } } },
    { state: { level: 1, worldPosition: candidate.point } }
  ];
  routeSteps = [{ source: "manual", task: candidatePresentation(candidate) }];
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /Destination: Eagan Peltskin.*UI map #1429: 48\.00, 42\.00/);
assert.match(elements.get("route-nodes").textContent, /travel ~10s \| 5 yd straight-line/);
const transitionIcon = () => elements.get("route-nodes").children[1].children[0].children[0];
assert.equal(transitionIcon().textContent, "!");
assert.equal(transitionIcon()["aria-hidden"], "true");
run(`
  routeSteps = [{ source: "optimized", task: {
    questTitle: "Wolves Across the Border", kind: "turnin",
    point: candidate.point, estimatedTravelSeconds: 0
  } }];
  routeStates[1].state.worldPosition = routeStates[0].state.worldPosition;
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /World \(continent 0\): -8900\.125, -150\.250/);
assert.equal(transitionIcon().textContent, "?");
assert.match(elements.get("route-nodes").textContent, /Optimized action \| Quest turn-in/);
assert.match(elements.get("route-nodes").textContent, /travel ~0s \| 0 yd straight-line/);
run(`
  routeSteps[0].task.estimatedTravelSeconds = 120;
  routeSteps[0].task.hearthstoneBefore = true;
  routeStates[1].state.worldPosition = { ...candidate.point, c: 1 };
  renderRoute();
`);
assert.match(elements.get("route-nodes").textContent,
  /travel ~120s \| straight-line distance unavailable \| via Hearthstone/);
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
  objectives: [{ id: 1, text: "Tough Wolf Meat: 0/8", current: 3, required: 8 },
               { id: 2, text: "Speak to the scout", complete: true }]
}] } })`);
assert.equal(elements.get("quest-log-section").querySelector("summary").textContent, "Quest log (1/40)");
assert.match(elements.get("quest-log").textContent, /Wolves Across the Border \(#33\)/);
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

run(`renderCandidates({ candidates: [], unmapped: [{ title: "Available quests", items: [{
  title: "Missing starter", reason: "No usable starter coordinates were found.",
  task: { kind: "availableQuest", questID: 34 },
  diagnostics: { sources: ["direct NPC #123"], reasons: ["direct NPC #123: no coordinates"] }
}] }] })`);
const unmapped = elements.get("unmapped-options").textContent;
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
          constraints: { questLevelGap: 2, planningHorizonLevels: 4 }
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
  await run("buildPlan()");
  await run("applyCandidate(sourceNPC)");
  for (const endpoint of ["/api/candidates", "/api/goals", "/api/plan", "/api/candidate/apply"]) {
    const request = requests.find((entry) => entry.endpoint === endpoint);
    assert.ok(request, `Expected ${endpoint} request`);
    assert.equal(request.body.settings.goalFilters.availableQuestMobDrops, false, endpoint);
    assert.equal(request.body.settings.includeDungeons, false, endpoint);
  }
  const goalRequest = requests.find(({ endpoint }) => endpoint === "/api/goals");
  assert.equal(goalRequest.body.goalFilters.availableQuestMobDrops, false);
  assert.equal(run("activePlannerSettings.goalFilters.availableQuestMobDrops"), true,
    "building requests must not mutate captured settings or history");
  assert.equal(run("currentFilters.availableQuestMobDrops"), false,
    "discovery, optimization and actions must preserve the checkbox selection");
  console.log("PASS shared source filters control discovery, actions, and optimization");
}

async function inputReloadRegression() {
  const storage = new Map();
  const page = openPage(storage);
  for (const [id, value] of Object.entries({
    "state-export-input": "TTFW2:paste-draft",
    "quest-level-gap": "0",
    "planning-horizon-levels": "6",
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
      constraints: { questLevelGap: 2, planningHorizonLevels: 4 }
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
    "quest-level-gap": "0", "planning-horizon-levels": "6",
    "goal-search": "scout", "objective-search": "meat", "task-search": "wolf",
  })) assert.equal(reloaded.elements.get(id).value, value, id);
  assert.equal(reloaded.run("currentFilters.availableQuestMobDrops"), false);
  assert.deepEqual(requests.map(({ endpoint }) => endpoint), ["/api/state"]);
  assert.equal(reloaded.elements.get("apply-path-constraints").disabled, false);
  assert.equal(reloaded.elements.get("get-tasks").disabled, true);
  await reloaded.run("applyPathConstraints()");
  const settings = requests.find(({ endpoint }) => endpoint === "/api/candidates").body.settings;
  assert.equal(settings.constraints.questLevelGap, 0);
  assert.equal(settings.constraints.planningHorizonLevels, 6);
  assert.equal(settings.goalFilters.availableQuestMobDrops, false);
  console.log("PASS same-tab reload restores inputs without replaying route history");
}

Promise.resolve().then(sourceFilterRegression).then(inputReloadRegression).catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
