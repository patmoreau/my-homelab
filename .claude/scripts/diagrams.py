#!/usr/bin/env python3
"""List the Excalidraw diagrams in docs/diagrams and switch the shared canvas between them.

The canvas at excalidraw.moreaulab.ca holds one scene. The .excalidraw files in the repo
are the source of truth; this script tells which file is on the canvas (by comparing
elements) and swaps files in and out without losing canvas edits.

  diagrams.py list                       table of diagrams, marks the one on the canvas
  diagrams.py current                    JSON: which file is on the canvas, and its state
  diagrams.py switch <name> [--new]      save the canvas to its file, then load <name>
                         [--save-as <name> | --discard]
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DIAGRAMS = ROOT / "docs" / "diagrams"
CLI = ["npx", "-y", "mcp-excalidraw-server@2.2.0"]
os.environ.setdefault("EXPRESS_SERVER_URL", "https://excalidraw.moreaulab.ca")
os.environ.setdefault("EXCALIDRAW_NO_AUTOSTART", "1")
# Fields the canvas bumps on every touch; they say nothing about what the drawing shows.
VOLATILE = {"version", "versionNonce", "updated", "seed"}


def cli(*args):
    r = subprocess.run(CLI + list(args), capture_output=True, text=True)
    if r.returncode != 0:
        msg = (r.stderr or r.stdout).strip().splitlines()
        hint = " (canvas unreachable)" if r.returncode == 3 else ""
        sys.exit(f"excalidraw {args[0]} failed{hint}: {msg[-1] if msg else r.returncode}")
    return r.stdout


def elements(path):
    data = json.loads(Path(path).read_text())
    return {
        e["id"]: {k: v for k, v in e.items() if k not in VOLATILE}
        for e in data.get("elements", [])
        if not e.get("isDeleted")
    }


def diagram_files():
    return sorted(DIAGRAMS.glob("*.excalidraw"))


def export_canvas():
    fd, tmp = tempfile.mkstemp(suffix=".excalidraw")
    os.close(fd)
    cli("export", "--out", tmp)
    els = elements(tmp)
    os.unlink(tmp)
    return els


def current():
    """Return {file, state, elements}. state: empty | saved | modified | unknown."""
    canvas = export_canvas()
    if not canvas:
        return {"file": None, "state": "empty", "elements": 0}
    best, best_score = None, 0.0
    for f in diagram_files():
        ids = set(elements(f))
        score = len(ids & set(canvas)) / len(ids | set(canvas)) if ids else 0
        if score > best_score:
            best, best_score = f, score
    # Below half the ids shared, the canvas holds a different drawing, not an edit of best.
    if best is None or best_score < 0.5:
        return {"file": None, "state": "unknown", "elements": len(canvas)}
    state = "saved" if elements(best) == canvas else "modified"
    return {"file": str(best.relative_to(ROOT)), "state": state, "elements": len(canvas)}


def git(*args):
    r = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True)
    return r.stdout.strip()


def cmd_list(_):
    try:
        cur = current()
    except SystemExit as e:
        cur = {"file": None, "state": f"unavailable: {e}", "elements": 0}
    rows = []
    for f in diagram_files():
        rel = str(f.relative_to(ROOT))
        mark = ""
        if cur["file"] == rel:
            mark = "on canvas" + (" (unsaved edits)" if cur["state"] == "modified" else "")
        rows.append((
            f.stem,
            str(len(elements(f))),
            "yes" if f.with_suffix(".png").exists() else "no",
            git("log", "-1", "--format=%cs", "--", rel) or "uncommitted",
            "yes" if git("status", "--porcelain", "--", rel) else "",
            mark,
        ))
    head = ("name", "elements", "png", "last commit", "dirty", "canvas")
    widths = [max(len(r[i]) for r in rows + [head]) for i in range(len(head))]
    for r in [head] + rows:
        print("  ".join(c.ljust(w) for c, w in zip(r, widths)).rstrip())
    if cur["state"] == "unknown":
        print(f"\ncanvas: {cur['elements']} elements not saved to any file")
    elif cur["state"] == "empty":
        print("\ncanvas: empty")
    elif cur["state"].startswith("unavailable"):
        print(f"\ncanvas: {cur['state']}")


def resolve(name):
    stem = Path(name).name.removesuffix(".excalidraw")
    files = diagram_files()
    exact = [f for f in files if f.stem == stem]
    if exact:
        return exact[0], []
    partial = [f for f in files if stem in f.stem]
    return (partial[0], []) if len(partial) == 1 else (None, partial)


def save(file):
    """Write the canvas to file, and refresh its PNG when the diagram has one."""
    cli("export", "--out", str(file))
    png = file.with_suffix(".png")
    if png.exists():
        cli("screenshot", "--scale", "2", "--out", str(png))
        return [file, png]
    return [file]


def cmd_switch(a):
    target, candidates = resolve(a.name)
    if target is None and not a.new:
        if candidates:
            sys.exit("ambiguous name, matches: " + ", ".join(f.stem for f in candidates))
        sys.exit(f"no diagram '{a.name}' in docs/diagrams (use --new to start a blank one)")
    if target is None:
        target = DIAGRAMS / f"{Path(a.name).name.removesuffix('.excalidraw')}.excalidraw"

    cur = current()
    if cur["state"] == "unknown" and not (a.save_as or a.discard):
        sys.exit(
            f"canvas holds {cur['elements']} elements that match no diagram file; "
            "rerun with --save-as <name> or --discard"
        )

    # One-level undo on the server, whatever happens next.
    if cur["state"] != "empty":
        cli("snapshot", "save", "before-switch")

    written = []
    if cur["state"] == "modified":
        written = save(ROOT / cur["file"])
    elif cur["state"] == "unknown" and a.save_as:
        written = save(DIAGRAMS / f"{Path(a.save_as).name.removesuffix('.excalidraw')}.excalidraw")

    if target.exists():
        cli("import", str(target), "--replace")
    else:
        cli("clear", "--yes")

    after = current()
    loaded_ok = (after["state"] == "empty") if not target.exists() else (
        after["file"] == str(target.relative_to(ROOT)) and after["state"] == "saved"
    )
    print(json.dumps({
        "previous": cur,
        "saved": [str(p.relative_to(ROOT)) for p in written],
        "loaded": str(target.relative_to(ROOT)) + ("" if target.exists() else " (new, blank)"),
        "verified": loaded_ok,
        "undo": "npx -y mcp-excalidraw-server snapshot restore before-switch"
        if cur["state"] != "empty" else None,
        "at": datetime.now().isoformat(timespec="seconds"),
    }, indent=2))
    if not loaded_ok:
        sys.exit(1)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list").set_defaults(fn=cmd_list)
    sub.add_parser("current").set_defaults(fn=lambda _: print(json.dumps(current(), indent=2)))
    s = sub.add_parser("switch")
    s.add_argument("name")
    s.add_argument("--new", action="store_true", help="start a blank diagram if <name> does not exist")
    g = s.add_mutually_exclusive_group()
    g.add_argument("--save-as", help="file name for canvas content that matches no diagram")
    g.add_argument("--discard", action="store_true", help="drop canvas content that matches no diagram")
    s.set_defaults(fn=cmd_switch)
    a = p.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
