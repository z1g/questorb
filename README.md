# QuestOrb

A small quest-item orb for **WoW Forever** (Interface 16001), same family as ShardOrb / VitalOrb. The **center** is the usable item for the quest you are on. The **ring** is usable items for your other quests.

MIT-style. Do what you like with it.

## Install

Copy the `QuestOrb` folder to:

`World of Warcraft/_forever_/Interface/AddOns/QuestOrb`

You should have:

```
QuestOrb/
  QuestOrb.toc
  QuestOrb.lua
  README.md
```

A **new** addon or a new `.toc` needs a full client quit. Lua-only edits are `/reload`.

Download the attached **QuestOrb.zip** from a GitHub release, not Source code (zip).

## The orb

- Black disc with a thin **black** rim. The **center** shows the current quest item (click to use). Empty if that quest has no use-item.
- Up to **eight** orbit buttons for other quests' use-items.
- Drag the orb to move. `/qo lock` to freeze it (and keep clicks using items), `/qo unlock` to drag again, `/qo reset` to recenter.
- **Autohide needs `/qo lock`.** It is on by default, but the orb only hides when it is **locked** and you have no usable quest items. Unlocked it stays visible so you can place it. It comes back when a quest item shows up. `/qo autohide` turns the feature off.

Forever will not change a secure button in a fight. If a new quest item appears during combat, the ring waits until you leave combat.

## What counts as "the quest I am on"

Two modes (`/qo mode`):

| Mode | Center |
| --- | --- |
| `auto` (default) | Super-tracked quest if it has a use-item, else the quest you last got credit on, else the closest / on-map quest that has one |
| `super` | **Only** the super-tracked quest (the one you clicked in the tracker). Empty until you pin one that has a use-item |

Click a quest in the Ellesmere / default tracker to super-track it. **Alt-click** a ring button to pin that quest without using the item.

Primary source is the quest log special-item API (same list the tracker draws buttons for). `/qo bags` also puts usable Quest-class bag items on the **ring** (not the center).

## Slash

`/questorb` and `/qo`:

- `lock` / `unlock` / `reset` — **lock is required for autohide**
- `scale 1.2` (0.6–2.0)
- `mode auto` / `mode super`
- `bags` — toggle bag fallback on the ring
- `autohide` — when **on** (default) **and locked**, hide the orb if there is no usable quest item
- `status` — dump mode, super-track, center, ring

## Notes

- Same Forever rules as ShardOrb: no `COMBAT_LOG_EVENT`, skip `issecretvalue` numbers, set secure `macrotext` at button creation (buttons are rebuilt when the item list changes, out of combat only).
- `/use item:<id>` only — no `[@target]`.
- Do not Unix-symlink this folder into `_forever_`. Copy it.
