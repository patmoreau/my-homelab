---
name: diagram-switch
description: >
  Switch the shared Excalidraw canvas (excalidraw.moreaulab.ca) to another diagram from
  docs/diagrams, saving the current canvas back to its file first, or start a new blank
  diagram. Use when the user asks to "open / switch to / load the <name> diagram", "start a
  new diagram", or "put <name> on the canvas".
---

# Switch diagram

The canvas holds one scene; the `.excalidraw` files in `docs/diagrams/` are the source of
truth. Switching = save what is on the canvas to its file, then load the target.

Arguments: the diagram name (file stem, e.g. `homelab`, `homelab-tailscale-proposal`; a
unique part of the name works). No name → run `/diagram-list` and ask which one.

## Steps

1. Switch:

   ```bash
   python3 .claude/scripts/diagrams.py switch <name>
   ```

   The script finds which file the canvas holds by comparing element ids, then:
   - canvas matches its file → nothing to save;
   - canvas has edits → exports them to that file and refreshes its `.png` (if it has one);
   - canvas is empty → nothing to save;
   - always saves server snapshot `before-switch` first (one-level undo);
   - imports the target with `--replace` and checks the canvas now matches it.

2. Handle its refusals — **ask the user, never pick for them**:
   - `no diagram '<name>'` → offer the closest names from `/diagram-list`, or a new blank
     diagram: rerun with `--new` (the file is written on the next switch or export).
   - `ambiguous name` → ask which of the listed matches.
   - `canvas holds N elements that match no diagram file` → someone drew something not yet
     saved. Ask: keep it (rerun with `--save-as <name>`) or drop it (`--discard`; still
     recoverable from snapshot `before-switch`).

3. Report from the JSON: what was saved (files now modified in git — do **not** commit
   unless asked), what was loaded, and `verified`. The browser tab updates live over
   WebSocket; if it does not, reload `https://excalidraw.moreaulab.ca`.
   If `verified` is false, say so and show `current` output
   (`python3 .claude/scripts/diagrams.py current`).

## Notes

- Saved edits to `homelab.excalidraw` fall under the **Diagram Update Rule** in `AGENTS.md`:
  the README LXC table must match before committing.
- Undo a switch: `npx -y mcp-excalidraw-server snapshot restore before-switch`.
- Exit code 3 / "canvas unreachable": the canvas is down or the Mac cannot reach the LAN
  (check Tailscale accept-routes first).
