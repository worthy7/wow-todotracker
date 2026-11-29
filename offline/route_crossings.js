(function (root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.RouteCrossings = api;
})(globalThis, function () {
  "use strict";

  function finite(value) {
    return typeof value === "number" && Number.isFinite(value);
  }

  function worldPoint(mapsByID, mapID, x, y) {
    const map = mapsByID.get(String(mapID));
    const bounds = map && map.worldBounds;
    if (!Array.isArray(bounds) || bounds.length < 4
      || !bounds.slice(0, 4).every(finite) || !finite(x) || !finite(y)) {
      throw new Error(`Missing world bounds or coordinates for map ${mapID}.`);
    }
    return {
      x: bounds[2] + y * (bounds[3] - bounds[2]),
      y: bounds[0] + x * (bounds[1] - bounds[0]),
    };
  }

  function pointKey(point) {
    return `${String(point[0])}:${Number(point[1]).toFixed(8)}:${Number(point[2]).toFixed(8)}`;
  }

  function indexQuestTasks(tasks) {
    const questTasks = new Map();
    const pointIndexes = new Map();
    for (const task of tasks) {
      const questID = String(task.questID);
      if (!questTasks.has(questID)) questTasks.set(questID, []);
      questTasks.get(questID).push(task);
      for (const point of task.points || []) {
        const key = `${questID}:${pointKey(point)}`;
        if (!pointIndexes.has(key)) pointIndexes.set(key, []);
        pointIndexes.get(key).push({ kind: task.kind, point });
      }
    }
    return { questTasks, pointIndexes };
  }

  function buildStage(questID, point, index, path, pointIndexes) {
    const kind = index === 0 ? "pickup" : index === path.length - 1 ? "turnin" : "objective";
    const matches = pointIndexes.get(`${questID}:${pointKey(point)}`) || [];
    const task = matches.find(match => match.kind === kind) || matches[0];
    const raw = task && task.point;
    const name = raw && typeof raw[6] === "string" && raw[6].trim()
      ? raw[6].trim()
      : { pickup: "Quest pickup", objective: "Objective", turnin: "Quest hand-in" }[kind];
    return {
      kind,
      name,
      mapID: raw && raw[3] != null ? raw[3] : null,
      mapX: raw && finite(raw[4]) ? raw[4] : null,
      mapY: raw && finite(raw[5]) ? raw[5] : null,
    };
  }

  function validCatalog(data) {
    if (!data || !Array.isArray(data.maps) || !Array.isArray(data.tasks)
      || !data.travelPaths || typeof data.travelPaths !== "object") {
      return false;
    }
    return true;
  }

  function findCircleTransitions(data, center, radiusYards) {
    if (!validCatalog(data)) {
      throw new Error("Catalog must contain maps, tasks, and travelPaths.");
    }
    if (!center || typeof center.mapID !== "string"
      || !finite(center.x) || !finite(center.y)
      || center.x < 0 || center.x > 1 || center.y < 0 || center.y > 1) {
      throw new Error("Center must have a map ID and normalized x/y coordinates from 0 to 1.");
    }
    if (!finite(radiusYards) || radiusYards <= 0) {
      throw new Error("Radius must be a positive number of yards.");
    }

    const mapsByID = new Map(data.maps.map(map => [String(map.id), map]));
    const centerWorld = worldPoint(mapsByID, center.mapID, center.x, center.y);
    const radiusSquared = radiusYards * radiusYards;
    const isInside = point => {
      if (String(point[0]) !== center.mapID) return false;
      const world = worldPoint(mapsByID, point[0], point[1], point[2]);
      return (world.x - centerWorld.x) ** 2 + (world.y - centerWorld.y) ** 2 <= radiusSquared;
    };
    const { questTasks, pointIndexes } = indexQuestTasks(data.tasks);
    const results = [];
    for (const [questID, path] of Object.entries(data.travelPaths)) {
      if (!Array.isArray(path) || path.length < 2) continue;
      const questIDTasks = questTasks.get(String(questID)) || [];
      if (!questIDTasks.length) continue;
      let previousInside = isInside(path[0]);
      let previousStage = buildStage(questID, path[0], 0, path, pointIndexes);
      for (let index = 1; index < path.length; index++) {
        const currentInside = isInside(path[index]);
        const currentStage = buildStage(questID, path[index], index, path, pointIndexes);
        if (previousInside !== currentInside) {
          const firstTask = questIDTasks.find(task => finite(task.questLevel) && task.questLevel > 0);
          results.push({
            questID: Number.isFinite(Number(questID)) ? Number(questID) : questID,
            title: questIDTasks.find(task => task.title)?.title || "Quest",
            questLevel: firstTask ? firstTask.questLevel : null,
            direction: currentInside ? "in" : "out",
            from: previousStage,
            to: currentStage,
            transitionIndex: index,
          });
        }
        previousInside = currentInside;
        previousStage = currentStage;
      }
    }
    results.sort((left, right) => Number(left.questID) - Number(right.questID)
      || left.transitionIndex - right.transitionIndex);
    return results;
  }

  function findOutsideToInsideTransitions(data, center, radiusYards) {
    const transitions = findCircleTransitions(data, center, radiusYards);
    const mapsByID = new Map(data.maps.map(map => [String(map.id), map]));
    const centerWorld = worldPoint(mapsByID, center.mapID, center.x, center.y);
    const radiusSquared = radiusYards * radiusYards;
    const startsOutside = questID => {
      const path = data.travelPaths[String(questID)];
      if (!Array.isArray(path) || path.length === 0) return false;
      if (String(path[0][0]) !== center.mapID) return true;
      const world = worldPoint(mapsByID, path[0][0], path[0][1], path[0][2]);
      return (world.x - centerWorld.x) ** 2 + (world.y - centerWorld.y) ** 2
        > radiusSquared;
    };
    return transitions.filter(result => result.direction === "in" && startsOutside(result.questID))
      .map(result => ({
        ...result,
        outside: result.from,
        inside: result.to,
      }));
  }

  function buildQuestZoneGraph(data, options = {}) {
    if (!validCatalog(data)) {
      throw new Error("Catalog must contain maps, tasks, and travelPaths.");
    }
    const mapNames = new Map();
    for (const [mapID, name] of Object.entries(
      data.zoneNames && typeof data.zoneNames === "object" ? data.zoneNames : {})) {
      if (typeof name === "string" && name.trim()) mapNames.set(String(mapID), name.trim());
    }
    for (const map of data.maps) {
      for (const boundary of map.boundaries || []) {
        if (boundary.name && !mapNames.has(String(boundary.mapID))) {
          mapNames.set(String(boundary.mapID), boundary.name);
        }
      }
    }
    const fallbackMapNames = {
      "1453": "Stormwind City",
      "1454": "Orgrimmar",
      "1455": "Ironforge",
      "1456": "Thunder Bluff",
      "1457": "Darnassus",
      "1458": "Undercity",
    };
    for (const [mapID, name] of Object.entries(fallbackMapNames)) {
      if (!mapNames.has(mapID)) mapNames.set(mapID, name);
    }

    const { questTasks, pointIndexes } = indexQuestTasks(data.tasks);
    const nodeByKey = new Map();
    const edges = [];
    const quests = [];
    let unmappedStageCount = 0;
    for (const [questKey, path] of Object.entries(data.travelPaths)) {
      if (!Array.isArray(path) || path.length < 2) continue;
      const questRows = questTasks.get(String(questKey)) || [];
      if (!questRows.length) continue;
      const routeZones = [];
      let previousKey = null;
      for (let index = 0; index < path.length; index++) {
        const stage = buildStage(questKey, path[index], index, path, pointIndexes);
        if (stage.mapID == null) {
          unmappedStageCount++;
          previousKey = null;
          continue;
        }
        const mapID = String(stage.mapID);
        const name = mapNames.get(mapID) || `Map ${mapID}`;
        const key = name.trim().toLocaleLowerCase("en-US");
        let node = nodeByKey.get(key);
        if (!node) {
          node = { key, name, mapIDs: new Set(), start: false };
          nodeByKey.set(key, node);
        }
        node.mapIDs.add(mapID);
        if (key !== previousKey) routeZones.push({ key, name, mapID, kind: stage.kind });
        previousKey = key;
      }
      if (routeZones.length < 2) continue;
      const questID = Number.isFinite(Number(questKey)) ? Number(questKey) : questKey;
      const title = questRows.find(task => typeof task.title === "string" && task.title.trim())?.title
        || "Quest";
      const levelTask = questRows.find(task => finite(task.questLevel) && task.questLevel > 0);
      const quest = {
        key: String(questKey),
        questID,
        title,
        questLevel: levelTask ? levelTask.questLevel : null,
        zones: routeZones.map(zone => zone.name),
      };
      quests.push(quest);
      for (let index = 1; index < routeZones.length; index++) {
        const from = routeZones[index - 1];
        const to = routeZones[index];
        edges.push({
          key: `${quest.key}:${index}`,
          questKey: quest.key,
          questID,
          title,
          questLevel: quest.questLevel,
          fromKey: from.key,
          from: from.name,
          toKey: to.key,
          to: to.name,
          fromStage: from.kind,
          toStage: to.kind,
        });
      }
    }

    const questOrder = (left, right) =>
      (left.questLevel ?? Number.POSITIVE_INFINITY)
        - (right.questLevel ?? Number.POSITIVE_INFINITY)
      || String(left.questID).localeCompare(String(right.questID), undefined, { numeric: true });
    quests.sort(questOrder);
    edges.sort(questOrder);

    const startMapID = String(options.startMapID ?? 1429);
    const startName = typeof options.startZoneName === "string" && options.startZoneName.trim()
      ? options.startZoneName.trim()
      : mapNames.get(startMapID) || "Elwynn Forest";
    const startKey = startName.toLocaleLowerCase("en-US");
    let startNode = nodeByKey.get(startKey);
    if (!startNode) {
      startNode = { key: startKey, name: startName, mapIDs: new Set(), start: false };
      nodeByKey.set(startKey, startNode);
    }
    startNode.mapIDs.add(startMapID);
    startNode.start = true;
    const nodes = [...nodeByKey.values()]
      .map(node => ({ ...node, mapIDs: [...node.mapIDs].sort((a, b) =>
        Number(a) - Number(b)) }))
      .sort((left, right) => left.name.localeCompare(right.name));
    return { nodes, edges, quests, startKey, startName, unmappedStageCount };
  }

  return { buildQuestZoneGraph, findCircleTransitions, findOutsideToInsideTransitions, worldPoint };
});
