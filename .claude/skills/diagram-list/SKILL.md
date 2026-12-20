---
name: diagram-list
description: >
  List the Excalidraw diagrams saved in docs/diagrams and show which one is on the shared
  canvas at excalidraw.moreaulab.ca (and whether it has unsaved edits). Use when the user
  asks "what diagrams do I have", "list my diagrams", "which diagram is on the canvas".
---

# List diagrams

Run from the repo root:

```bash
python3 .claude/scripts/diagrams.py list
```

It prints one row per `docs/diagrams/*.excalidraw` file: name, element count, whether a PNG
sits next to it, last commit date, uncommitted changes, and which one is on the canvas.
"On canvas (unsaved edits)" means someone changed the diagram on the canvas since it was
last exported. A footer reports a canvas holding a drawing that matches no file, an empty
canvas, or an unreachable canvas (exit code 3 from the CLI).

Show the table to the user as is. If the canvas has unsaved edits or an unknown drawing,
say so and point to `/diagram-switch`, which saves it before loading another diagram.
Read-only: never export, import or clear here.
