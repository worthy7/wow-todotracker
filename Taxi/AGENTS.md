# Taxi and flight-path agent notes

Before changing taxi or flight-path code in this folder, read [README.md](README.md).
It records live-client observations and separates verified behavior from assumptions.

## Important constraints

- Do not treat the `uiMapID` passed to
  `C_TaxiMap.GetTaxiNodesForMap` as the geographic owner of every returned node.
  In the tested client, querying zone maps returned a broader continent-level set.
- Keep the map used for an API query distinct from the map coordinate system used
  to interpret a node's `position`. Validate coordinates with
  `C_Map.GetMapInfoAtPosition` on the appropriate parent/continent map; being
  within 0..1 alone does not establish that a position is correct.
- Do not enumerate `GetTaxiNodesForMap` globally as a source of flight-path
  candidates, character state, or locations. It does not represent what this
  character has observed at a flight master.
- Persist `GetAllTaxiNodes` rows and simple node metadata when a flight master
  is opened. Only captured node IDs appear in the Flight state list; unknown
  captured states are displayed but never routed.
- For the tested WoW Forever client, saved `Current`/`Reachable` states mean
  discovered and `Unreachable` means undiscovered. Preserve each queried
  master and raw state; revalidate this interpretation on other clients/builds.
- Preserve node ID, faction, query map, coordinate map, position, API source,
  and discovery/reachability evidence independently. Do not infer taxi edges
  from a map-to-node listing.
- The observations are from one WoW client/build and need revalidation on other
  game flavors or builds.

Flight code has not yet been moved into this folder. Current implementation
locations and refactor cautions are listed in the README.
