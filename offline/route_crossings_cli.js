"use strict";

const fs = require("node:fs");
const { findCircleTransitions } = require("./route_crossings.js");

const usage = "Usage: node offline/route_crossings_cli.js <catalog.json|-> <world> <x> <y> <radius-yards>\n"
  + "x/y are normalized coordinates (0-1) on the selected world map; use the map UI's reported center.";

function escapeCell(value) {
  return String(value).replaceAll("|", "\\|").replaceAll("\n", " ");
}

function stageText(stage) {
  const location = stage.mapID != null && Number.isFinite(stage.mapX) && Number.isFinite(stage.mapY)
    ? ` (map ${stage.mapID} ${stage.mapX.toFixed(2)},${stage.mapY.toFixed(2)})`
    : "";
  const role = { pickup: "Pickup", objective: "Objective", turnin: "Hand-in" }[stage.kind] || stage.kind;
  return `${role}: ${stage.name}${location}`;
}

function main(args) {
  if (args.length === 1 && (args[0] === "--help" || args[0] === "-h")) {
    process.stdout.write(`${usage}\n`);
    return;
  }
  if (args.length !== 5) throw new Error(usage);
  const [catalogPath, world, xText, yText, radiusText] = args;
  const x = Number(xText), y = Number(yText), radius = Number(radiusText);
  const contents = catalogPath === "-" ? fs.readFileSync(0, "utf8") : fs.readFileSync(catalogPath, "utf8");
  const data = JSON.parse(contents);
  const results = findCircleTransitions(data, { mapID: world, x, y }, radius);
  const lines = [
    "| Direction | Quest ID | Level | From | To |",
    "|---|---:|---:|---|---|",
  ];
  for (const result of results) {
    const direction = result.direction === "in" ? "Into circle" : "Out of circle";
    lines.push(`| ${direction} | ${escapeCell(result.questID)} | ${escapeCell(result.questLevel ?? "Unknown")} | ${escapeCell(stageText(result.from))} | ${escapeCell(stageText(result.to))} |`);
  }
  if (!results.length) lines.push("| — | — | No quest route crosses the circle boundary. | — | — |");
  process.stdout.write(`${lines.join("\n")}\n`);
}

try {
  main(process.argv.slice(2));
} catch (error) {
  process.stderr.write(`${error.message}\n`);
  process.exitCode = 1;
}
