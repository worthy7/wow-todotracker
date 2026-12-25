# Taxi and flight-path API findings

This folder is the handoff point for future taxi/flight-path work. The notes
below combine API documentation with commands run in the live WoW client on
2026-11-15. Treat the empirical results as specific to that client/build, not
as universal guarantees for every WoW flavor.

## API surfaces

- [`C_TaxiMap.GetTaxiNodesForMap`](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.GetTaxiNodesForMap)
  returns `MapTaxiNodeInfo` rows for a `uiMapID`, without considering the
  current flight master. Rows include a node ID, name, position, faction, and
  discovery information. There is no general taxi-node `type` field and these
  rows do not describe from/to edges.
- [`C_TaxiMap.GetAllTaxiNodes`](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.GetAllTaxiNodes)
  returns rows associated with a flight master. `state` is a
  `FlightPathState`: `0 = Current`, `1 = Reachable`, `2 = Unreachable`.
  Reachability is relative to that flight master.
- [`C_TaxiMap.ShouldMapShowTaxiNodes`](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.ShouldMapShowTaxiNodes)
  returned `false` for every tested map below, even though
  `GetTaxiNodesForMap` returned rows. Do not use that `false` as evidence that
  the taxi API has no data.
- [`C_Map.GetMapInfo`](https://warcraft.wiki.gg/wiki/API:C_Map.GetMapInfo)
  identifies UI maps and their `Enum.UIMapType`. Values observed/documented:
  `0 Cosmic`, `1 World`, `2 Continent`, `3 Zone`, `4 Dungeon`, `5 Micro`,
  `6 Orphan`.
- [`C_Map.GetMapInfoAtPosition`](https://warcraft.wiki.gg/wiki/API:C_Map.GetMapInfoAtPosition)
  can resolve a map area at a position in the queried map's coordinate space.

The `faction` enum is `0 = Neutral`, `1 = Horde`, `2 = Alliance`.
Do not use `isUndiscovered` (`true` or `false`) as the task classification:
the live client returned `false` for unvisited nodes. Use saved
`GetAllTaxiNodes` snapshots for character status instead.

## Live-client observations

The following queries returned these counts:

| UI map ID | Map | Type | `GetTaxiNodesForMap` rows |
|---:|---|---:|---:|
| 1458 | Undercity | Zone (3) | 36 |
| 1415 | Eastern Kingdoms | Continent (2) | 36 |
| 947 | Azeroth | World (1) | 74 |
| 2548 | Riverglades | Zone (3) | 36 |

Both tested zone IDs returned the same 36-row set as Eastern Kingdoms. This
shows that, in this client, the zone query is not a zone-local list. The map ID
printed beside a row is the query context, not an edge endpoint and not proof
that the node is physically in that zone.

The returned `position` also depends on the map queried. For node 71 (Morgan's
Vigil) and node 2 (Stormwind), the positions were:

| Query map | Node 71 | Node 2 |
|---|---|---|
| 1458 Undercity | `(3.76447, 16.00140)` | `(0.41128, 16.73278)` |
| 2548 Riverglades | `(0.17457, 0.58699)` | `(-0.48872, 0.73178)` |
| 1415 Eastern Kingdoms | `(0.53234, 0.67463)` | `(0.44095, 0.69458)` |

Resolving the Eastern Kingdoms positions with
`C_Map.GetMapInfoAtPosition(1415, x, y)` returned **Burning Steppes** for
Morgan's Vigil and **Stormwind City** for Stormwind. Use a verified
continent/parent-map coordinate context for location resolution; do not assume
arbitrary zone-query positions are directly usable as zone coordinates.

For example, the following was run successfully for Eastern Kingdoms and
printed each node with the area resolved from its position:

```text
/run for _,n in ipairs(C_TaxiMap.GetTaxiNodesForMap(1415) or {}) do local x,y=n.position:GetXY(); local i=C_Map.GetMapInfoAtPosition(1415,x,y); print(i and i.name or "NO MAP",n.nodeID,n.name,n.faction,n.isUndiscovered) end
```

The output included multiple IDs for some named destinations with different
factions, such as Booty Bay (IDs 18 and 19), Light's Hope Chapel (67 and 68),
and Thorium Point (74 and 75). Keep those as separate taxi nodes unless other
evidence proves they are duplicates.

`C_TaxiMap.GetAllTaxiNodes` needs `Vector2DMixin` to be present in the
calling file's own (raw) environment table. Observed in saved
`flightPathLog` entries: after a refactor dropped
`FlightPathKnowledge.EnsureSharedMapVectors` from the capture path, every map
with rows failed with `unable to find mixin or metatable (Vector2DMixin)`,
while maps with zero rows succeeded, so no new snapshots were saved.
`CaptureTaxiMapSnapshot` now ensures the mixin before scanning. A live
re-check after the fix is still pending.

## Legacy and current-flight-master evidence

The map list included suspicious records:

- Node 3206, `zzOLDBolder'ok, Riverglades`, resolved to Searing Gorge using the
  Eastern Kingdoms map positions.
- Node 3207, `zzOLDRiverglades, Farholde Keep`, resolved to Hillsbrad Foothills.
- Node 3276, `Farholde Keep, Riverglades`, resolved to Riverglades.

At the Riverglades flight master, `GetAllTaxiNodes` reported node 3276 as
`Current` (state 0) and node 3207 as `Unreachable` (state 2). Node 3206 was not
in that particular flight-master result. The `zzOLD` names and mismatched map
areas make 3206/3207 strong legacy-record suspects, but one `Unreachable`
result only describes reachability from the queried flight master; it does not
prove global obsolescence.

The map-node result for node 3207 also reported `isUndiscovered = false`.
Together with its `Unreachable` state, this shows the map record and
master-relative state are separate fields; the later node-43 probe shows that
the `false` value must not be interpreted as learned.

On an Alliance character at a Redridge flight master, node 43 (Aerie Peak)
reported `Unreachable` in `GetAllTaxiNodes` and `isUndiscovered = false` in
`GetTaxiNodesForMap(947)`. The user confirmed the character had never visited
Aerie Peak.

At Auberdine, the live snapshot returned 19 Kalimdor taxi nodes. The user
confirmed Rut'theran Village (node 27) and Thalanaar (node 31) were not
unlocked; both reported `Unreachable`. The same snapshot contained one
`Current`, four `Reachable`, and fourteen `Unreachable` rows. The user also
confirmed that a destination on the continent can be selected directly from a
flight master, without selecting each intermediate route node; long-distance
flights can pass through undiscovered intermediate stops. This matches the
documented [Patch 6.1 flight-path improvement](https://warcraft.wiki.gg/wiki/Flight_path#Patch_changes).
The travel-time model reflects this by treating connected same-continent
MapWise flight segments as one direct flight between known endpoints. It sums
the segment ride times and charges one boarding wait; intermediate nodes do
not need to be discovered. This is an estimate based on MapWise durations, not
a live direct-flight ETA.

For the tested WoW Forever client/build, classify captured `Current` or
`Reachable` rows as discovered and `Unreachable` rows as undiscovered.
Unknown states remain visible in the Flight state tab but are not route tasks;
nodes absent from all captured snapshots are not listed. Opening one flight
master exposed the regional rows in these live tests; validate that on each
distinct taxi network. The addon stores snapshots under the per-character
`FlowUpPlannerDB.flightPathKnowledge` saved-variable profile so status survives
`/reload`.

With the Farholde Keep taxi map open, querying `GetAllTaxiNodes` using map IDs
2548 (Riverglades), 1415 (Eastern Kingdoms), and 947 (Azeroth) returned 18 rows
and node 3276 as the `Current` node for each query. This supports treating the
result as a snapshot of the open flight master, not as a way to enumerate
different flight masters by passing different map IDs. That probe compared row
counts and current IDs, not every row/state; compare full results before
depending on their equality.

To inspect the live destination states, open a flight master and run:

```text
/run for _,n in ipairs(C_TaxiMap.GetAllTaxiNodes(C_Map.GetBestMapForUnit("player")) or {}) do print(n.nodeID,n.name,n.state) end
```

## Design and refactor guidance

Keep these concepts separate:

1. **Captured node set:** node IDs, names, faction, positions, and states
   recorded in saved per-character flight-master snapshots.
2. **Character knowledge:** `Current`/`Reachable` and `Unreachable` states are
   interpreted from those snapshots; unknown captured states are not routed.
3. **Geographic location:** use a captured position in its saved map context;
   MapWise may enrich identity or provide a fallback location for captured
   nodes, but must not add candidates.
4. **Transit edges:** connections between taxi nodes; a map-to-node listing is
   not itself an edge list.

Flight-path ownership now lives in `FlightPathKnowledge.lua`. It receives the
character-key, settings-database, enabled-source, and unmapped-task helpers
from `FlowUpPlanner.lua`; it owns per-character profile persistence, captured
master snapshots, status reconciliation, location validation, and discovery
task creation. `FlowUpPlanner.lua` still owns the event policy that decides
when a flight-master snapshot is captured.

Other related code remains outside this folder:

- [`../MasterDataCatalog.lua`](../MasterDataCatalog.lua) snapshots MapWise and
  book-provider data; it does not enumerate world maps for taxi nodes.
- [`../FlowUpPlanner.lua`](../FlowUpPlanner.lua) coordinates source refreshes,
  route builds, and taxi-capture events.
- [`../TaskExplorer.lua`](../TaskExplorer.lua) contains the Flight API probe.
- [`../WoW/FakeWoWClient.lua`](../WoW/FakeWoWClient.lua) supplies fake taxi-map
  API rows for tests.
- [`../ToDoTracker.toc`](../ToDoTracker.toc) defines addon load order.

Flight-path candidates and status now come only from the user's saved
flight-master snapshots. The Flight state tab lists captured nodes, including
unknown states; routing includes only captured `Unreachable` nodes. Snapshots
also retain serializable names, faction, and map positions. MapWise may enrich
a captured node's name or supply a fallback location, but MapWise flight nodes
do not create state rows or route tasks. `GetTaxiNodesForMap` and map
exploration are not used as flight-path evidence.
The in-game Flight tab reads the captured snapshot directly, filters out
opposing-faction nodes for the current character, and does not use MapWise to
create or locate its displayed markers. MapWise remains available to route
collection where a captured node needs enrichment or a location fallback.
When an older snapshot has no saved faction metadata, the tab may query
`GetTaxiNodesForMap` for the IDs already captured in that snapshot. This is
metadata enrichment only: it never adds nodes, changes captured positions, or
uses the map query as flight-path evidence.

This is not yet a complete MapWise removal: the travel-time model still uses
MapWise flight edges and durations. Same-continent connected segments are
aggregated between known endpoints, with their ride times summed and one
boarding wait; intermediate nodes do not have to be discovered. This remains
a model estimate, not a native direct-flight ETA. Native route-segment APIs
have been captured by FakeWoW tests, but production route capture and
integration into that model are still needed before flight selection can be
fully native.

## References

- [C_TaxiMap.GetTaxiNodesForMap](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.GetTaxiNodesForMap)
- [C_TaxiMap.GetAllTaxiNodes](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.GetAllTaxiNodes)
- [C_TaxiMap.ShouldMapShowTaxiNodes](https://warcraft.wiki.gg/wiki/API:C_TaxiMap.ShouldMapShowTaxiNodes)
- [C_Map.GetMapInfo](https://warcraft.wiki.gg/wiki/API:C_Map.GetMapInfo)
- [C_Map.GetMapInfoAtPosition](https://warcraft.wiki.gg/wiki/API:C_Map.GetMapInfoAtPosition)
