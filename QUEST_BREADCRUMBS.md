# Breadcrumb quest behavior

Status: investigation note; no planner behavior change is implied by this
document.

## Question to revisit

The player suspects a breadcrumb quest can disappear when they talk to the NPC
for its follow-up, before completing the breadcrumb. This needs to be checked
in the live WoW Forever client with a concrete breadcrumb/follow-up pair. It is
not yet clear whether the NPC interaction alone changes availability, whether
the follow-up must be accepted, or whether the behavior differs by quest or
client build.

## What the installed Questie code says

QuestieDB represents the relation with `breadcrumbForQuestId` on the breadcrumb
quest and a `breadcrumbs` list on its follow-up. Its availability checks treat
these as special availability rules, not ordinary prerequisites:

- A follow-up is unavailable while one of its breadcrumb quests is active.
- A breadcrumb is unavailable when its follow-up is active or completed.
- An incomplete, inactive breadcrumb does not by itself block the follow-up.
- When the follow-up is accepted with an eligible breadcrumb still incomplete,
  Questie announces that it was accepted without completing the breadcrumb.
  Questie can optionally abandon the follow-up; that option is off by default.

Relevant local sources: QuestieDB's availability checks in
`Questie/Database/QuestieDB.lua`, the acceptance handling in
`Questie/Modules/Quest/BreadcrumbQuests.lua`, and the relation fields in
`QuestieDB/Types/Quest.t.lua`.

## Current ToDoTracker behavior

`QuestAvailability` does not currently load or evaluate the breadcrumb
relation fields. As a result, its projected availability can disagree with
Questie's special breadcrumb rules. Active follow-up quests are still tracked
as active work; they should not be treated as new pickup candidates.

## Revisit checklist

With a known breadcrumb/follow-up pair, compare the state before and after
talking to the follow-up NPC, then after accepting the follow-up:

- Does the breadcrumb disappear from Questie's available quest list on NPC
  interaction alone?
- Does the follow-up become available while the breadcrumb is active?
- What happens if the follow-up is accepted without the breadcrumb?
- Does the behavior vary across quests or client builds?

Record the quest IDs, interaction, and observed Questie available-list changes
before changing planner rules. Do not model talking to an NPC as completing or
permanently invalidating the breadcrumb without that evidence.
