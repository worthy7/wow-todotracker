(function (global) {
  "use strict";

  function taskStyle(task) {
    switch (task?.kind) {
      case "availableQuest": return { label: "Pickup", color: "#ffd166" };
      case "objective": return { label: "Objective", color: "#e8a1ff" };
      case "turnin": return { label: "Hand-in", color: "#ff9955" };
      case "dungeonEntry": return { label: "Dungeon entry", color: "#b7c8dc" };
      case "flightPath": return { label: "Flight path", color: "#b7c8dc" };
      case "classSkill": return { label: "Class skill", color: "#b7c8dc" };
      default: return { label: task?.kind || "Other task", color: "#b7c8dc" };
    }
  }

  function mapLabel(map) {
    if (String(map?.id) === "Azeroth") return "Eastern Kingdoms";
    if (String(map?.id) === "2991") return "Zephras Isle";
    return String(map?.id || "Unknown map");
  }

  function normalized(point, candidateMap) {
    if (!point || point.c !== candidateMap.continent
      || !Number.isFinite(point.x) || !Number.isFinite(point.y)) return null;
    const bounds = candidateMap.worldBounds;
    if (!Array.isArray(bounds) || bounds.length < 4) return null;
    const westSpan = bounds[1] - bounds[0];
    const northSpan = bounds[3] - bounds[2];
    if (!Number.isFinite(westSpan) || !Number.isFinite(northSpan)
      || westSpan === 0 || northSpan === 0) return null;
    const west = (point.y - bounds[0]) / westSpan;
    const north = (point.x - bounds[2]) / northSpan;
    if (!Number.isFinite(west) || !Number.isFinite(north)
      || west < 0 || west > 1 || north < 0 || north > 1) return null;
    return { west, north };
  }

  function createView(maps, selected, width, height, zoom = 1, panX = 0, panY = 0) {
    const visibleMaps = selected === "all" ? maps
      : maps.filter(map => String(map.continent) === selected);
    if (!visibleMaps.length) return null;
    const displayZoom = zoom;
    let panels;
    if (selected === "all" && visibleMaps.some(map => String(map.id) === "2991")
      && visibleMaps.some(map => String(map.id) === "Azeroth")
      && visibleMaps.some(map => map.id === "Kalimdor")) {
      const byId = new Map(visibleMaps.map(map => [String(map.id), map]));
      const mainHeight = height * 0.62;
      const panelFor = (map, left, top, availableWidth, availableHeight) => {
        const mapWidth = Math.max(1,
          Math.min(availableWidth - 20, (availableHeight - 20) * map.aspect)) * displayZoom;
        const mapHeight = mapWidth / map.aspect;
        const center = left + availableWidth / 2;
        return { map, width: mapWidth, height: mapHeight,
          left: center - mapWidth / 2 + panX,
          top: top + (availableHeight - mapHeight) / 2 + panY };
      };
      panels = [
        panelFor(byId.get("Kalimdor"), 0, 0, width / 2, mainHeight),
        panelFor(byId.get("Azeroth"), width / 2, 0, width / 2, mainHeight),
        panelFor(byId.get("2991"), width / 4, mainHeight, width / 2, height - mainHeight),
      ];
    } else {
      const panelWidth = width / visibleMaps.length;
      panels = visibleMaps.map((map, index) => {
        const mapWidth = Math.max(1,
          Math.min(panelWidth - 20, (height - 20) * map.aspect)) * displayZoom;
        const mapHeight = mapWidth / map.aspect;
        const center = width / 2 + ((index + 0.5) * panelWidth - width / 2) * zoom + panX;
        return { map, width: mapWidth, height: mapHeight,
          left: center - mapWidth / 2, top: (height - mapHeight) / 2 + panY };
      });
    }

    function position(point) {
      for (const panel of panels) {
        const pointOnMap = normalized(point, panel.map);
        if (pointOnMap) return { x: panel.left + pointOnMap.west * panel.width,
          y: panel.top + pointOnMap.north * panel.height };
      }
      return null;
    }

    function drawBackground(context) {
      for (const panel of panels) {
        const { map, left, top, width: mapWidth, height: mapHeight } = panel;
        context.fillStyle = "#1d3841";
        context.fillRect(left, top, mapWidth, mapHeight);
        for (const boundary of map.boundaries || []) {
          context.beginPath();
          (boundary.points || []).forEach((point, index) => {
            const x = left + point[0] * mapWidth, y = top + point[1] * mapHeight;
            if (index === 0) context.moveTo(x, y); else context.lineTo(x, y);
          });
          context.closePath();
          context.fillStyle = "#375040";
          context.fill();
          context.strokeStyle = "#63806a";
          context.lineWidth = 1;
          context.stroke();
        }
        context.fillStyle = "#e6edf5";
        context.font = "12px system-ui, sans-serif";
        context.fillText(mapLabel(map), left + 6, top + 16);
      }
    }

    function drawPath(context, path, options = {}) {
      const color = options.color || "#45ff96";
      const lineWidth = options.lineWidth ?? 3;
      const radius = options.radius ?? 4;
      let previous = options.connectOrigin === false ? null : options.origin || null;
      let missing = 0;
      const markers = [];
      const line = (from, to, teleport) => {
        const a = position(from), b = position(to);
        if (!a || !b) return;
        context.setLineDash(teleport ? [6, 4] : from.c !== to.c ? [2, 5] : []);
        context.beginPath();
        context.moveTo(a.x, a.y);
        context.lineTo(b.x, b.y);
        context.strokeStyle = color;
        context.lineWidth = lineWidth;
        context.stroke();
        const dx = b.x - a.x, dy = b.y - a.y, length = Math.hypot(dx, dy);
        if (length > 12) {
          const x = a.x + dx * 0.6, y = a.y + dy * 0.6;
          const ux = dx / length, uy = dy / length;
          context.setLineDash([]);
          context.beginPath();
          context.moveTo(x - ux * 6 - uy * 3, y - uy * 6 + ux * 3);
          context.lineTo(x, y);
          context.lineTo(x - ux * 6 + uy * 3, y - uy * 6 - ux * 3);
          context.stroke();
        }
      };
      for (let index = 0; index < path.length; index += 1) {
        const step = path[index];
        if (step.noLocation) continue;
        if (!step.point || !Number.isFinite(step.point.c)
          || !Number.isFinite(step.point.x) || !Number.isFinite(step.point.y)) {
          previous = null;
          missing += 1;
          continue;
        }
        if (step.hearthstone) {
          line(previous, options.hearthstone, true);
          previous = options.hearthstone;
        }
        line(previous, step.point, false);
        const point = position(step.point);
        if (point) {
          context.beginPath();
          context.arc(point.x, point.y, radius, 0, Math.PI * 2);
          context.fillStyle = typeof options.markerColor === "function"
            ? options.markerColor(step) : options.markerColor || color;
          context.fill();
          markers.push({
            ...point,
            step,
            index: Number.isInteger(step.routeIndex)
              ? step.routeIndex : (options.indexOffset || 0) + index,
          });
        }
        previous = step.point;
      }
      return { missing, markers };
    }

    return { visibleMaps, panels, position, drawBackground, drawPath };
  }

  global.ToDoRouteMap = { createView, mapLabel, normalized, taskStyle };
})(window);
