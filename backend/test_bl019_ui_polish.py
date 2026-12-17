"""BL-019-T01: dashboard optimistic add, button state, source label, title edit.

Run: python test_bl019_ui_polish.py
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HTML = (ROOT / "dashboard" / "index.html").read_text(encoding="utf-8")


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    return cond


def main():
    ok = True
    ok &= check("let addingTodo = false" in HTML, "BL-019-T01 tracks addingTodo")
    ok &= check(
        "if(addingTodo) return" in HTML,
        "BL-019-T01 submit guard refuses a second submit while addingTodo",
    )
    ok &= check(
        "data-pending-todo" in HTML,
        "BL-019-T01 optimistic row is marked data-pending-todo",
    )
    ok &= check("Adding…" in HTML, "BL-019-T01 pending state says Adding…")
    ok &= check('id="quickTodoSubmit"' in HTML, "BL-019-T01 names #quickTodoSubmit")
    updater = HTML.split("function updateQuickTodoSubmit", 1)[-1].split(
        "function ", 1
    )[0]
    ok &= check(
        "#FF5A1F" in updater and "#14110D" in updater and "disabled" in updater,
        "BL-019-T01 updateQuickTodoSubmit sets #FF5A1F / #14110D when enabled and disables when empty",
    )
    ok &= check(
        "Manually added tasks" in HTML,
        "BL-019-T01 labels standalone tasks Manually added tasks",
    )
    ok &= check("General Tasks" not in HTML, "BL-019-T01 zero General Tasks")
    ok &= check("General tasks" not in HTML, "BL-019-T01 zero General tasks")
    ok &= check("General Task" not in HTML, "BL-019-T01 zero General Task")
    ok &= check(
        "let committed = false" in HTML,
        "BL-019-T01 title commit is guarded against Enter then blur",
    )
    ok &= check(
        "#drawerHead h2.editing" in HTML
        and "#dTitle.editing" in HTML
        and "width: 100%" in HTML
        and "box-sizing: border-box" in HTML
        and "font: inherit" in HTML
        and "padding: 4px 8px" in HTML
        and "-webkit-line-clamp: unset" in HTML
        and "overflow: visible" in HTML,
        "BL-019-T01 #dTitle editing input spans the headline",
    )
    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    main()
