"""BL-020-T01: note drawer tabs hide an empty Cleaned tab and own Action items.

Run: python test_bl020_note_tabs.py
"""
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HTML = (ROOT / "dashboard" / "index.html").read_text(encoding="utf-8")


def check(cond, msg):
    print(("PASS" if cond else "FAIL"), "-", msg)
    return cond


def show_note_source(html):
    start = html.find("function showNote(")
    end = html.find("function reopenDrawer(", start)
    return html[start:end] if start >= 0 and end > start else ""


def dashboard_script(html):
    start = html.find("<script>")
    end = html.rfind("</script>")
    if start < 0 or end < start:
        return ""
    return html[start + len("<script>") : end]


def test_static(show):
    ok = True
    ok &= check("const todos = n.todos || []" in show, "BL-020-T01 guards n.todos")
    ok &= check(
        "['summary','cleaned','transcript','todos']" in show
        and "['cleaned','transcript','summary','todos']" in show,
        "BL-020-T01 meeting and quick-note tab order includes todos",
    )
    ok &= check(
        re.search(r"if\(\(n\.cleaned_text\|\|''\)\.trim\(\)\)\s*sections\.cleaned\s*=", show) is not None,
        "BL-020-T01 a meeting gets Cleaned only when cleaned_text has text",
    )
    else_branch = show.split("} else {", 1)[-1].split("const tabKeys", 1)[0]
    ok &= check(
        "sections.cleaned = cleaned" in else_branch,
        "BL-020-T01 quick notes always have Cleaned",
    )
    ok &= check(
        "n.summary || n.can_restore_original_summary" in else_branch,
        "BL-020-T01 quick-note Summary stays conditional",
    )
    ok &= check(
        "todos.length ? 'Action items ' + todos.length : 'Action items'" in show,
        "BL-020-T01 Action items label counts only when there are items",
    )
    ok &= check("todosHtml" not in show, "BL-020-T01 action items are not a second block under the tabs")
    template = show.split('id="secBody"', 1)[-1].split("const paintSection", 1)[0]
    ok &= check(
        "drawer-todos" not in template and "manageTodos" not in template,
        "BL-020-T01 the drawer template does not render action items under #secBody",
    )
    paint = show.split("const paintSection", 1)[-1].split("paintSection(tabKeys[0])", 1)[0]
    after = show.split("paintSection(tabKeys[0])", 1)[-1]
    ok &= check(
        "const manage = $('#manageTodos')" in paint
        and "switchView('todos')" in paint
        and "manageTodos" not in after,
        "BL-020-T01 paintSection binds #manageTodos and nothing else does",
    )
    ok &= check(
        "No action items for this note." in show and 'id="manageTodos"' in show,
        "BL-020-T01 empty Action items tab keeps the manage link",
    )
    return ok


STUB = r"""
const elCache = new Map();
let manageEl = null;

function stubClassList(initial) {
  const set = new Set((initial || '').split(/\s+/).filter(Boolean));
  return {
    add() {
      for (const c of arguments) String(c).split(/\s+/).forEach(x => { if (x) set.add(x); });
    },
    remove(c) { set.delete(c); },
    toggle(c, force) {
      const on = force === undefined ? !set.has(c) : !!force;
      if (on) set.add(c); else set.delete(c);
      return on;
    },
    contains(c) { return set.has(c); },
  };
}

function parseTabButtons(html) {
  const re = /<button data-sec="([^"]+)" class="([^"]*)">([^<]*)<\/button>/g;
  const out = [];
  let m;
  while ((m = re.exec(html))) {
    out.push({
      dataset: { sec: m[1] },
      text: m[3],
      classList: stubClassList(m[2]),
      _listeners: {},
      addEventListener(type, fn) { (this._listeners[type] ||= []).push(fn); },
    });
  }
  return out;
}

function makeEl(sel) {
  const el = {
    sel,
    _html: '',
    value: '',
    textContent: '',
    className: '',
    style: {},
    dataset: {},
    hidden: false,
    disabled: false,
    classList: stubClassList(''),
    _listeners: {},
    _buttons: [],
    addEventListener(type, fn) { (this._listeners[type] ||= []).push(fn); },
    removeEventListener() {},
    setAttribute() {},
    getAttribute() { return ''; },
    appendChild(c) { return c; },
    remove() {},
    replaceWith() {},
    closest() { return null; },
    focus() {},
    select() {},
    contains() { return false; },
    querySelector() { return null; },
    querySelectorAll(q) {
      if (this.sel === '#drawer' && q === '.dtabs button') return this._buttons;
      return [];
    },
    childNodes: [{ textContent: '' }],
  };
  Object.defineProperty(el, 'innerHTML', {
    get() { return this._html; },
    set(v) {
      this._html = String(v);
      if (this.sel === '#drawer') this._buttons = parseTabButtons(this._html);
      if (this.sel === '#secBody') {
        manageEl = this._html.includes('id="manageTodos"') ? makeEl('#manageTodos') : null;
      }
    },
  });
  return el;
}

function cached(sel) {
  if (!elCache.has(sel)) elCache.set(sel, makeEl(sel));
  return elCache.get(sel);
}

const document = {
  querySelector(sel) {
    if (sel === '#manageTodos') return manageEl;
    return cached(sel);
  },
  querySelectorAll() { return []; },
  getElementById(id) { return cached('#' + id); },
  createElement() { return makeEl(''); },
  addEventListener() {},
  removeEventListener() {},
  body: makeEl('body'),
};

function alert() {}
function fetch(path) {
  const p = String(path);
  let body = {};
  if (p.includes('/api/session')) {
    body = { authenticated: false, registration_open: false, user: null };
  } else if (p.includes('/api/todo') || p.includes('/api/notes') || p.includes('/api/tags')) {
    body = [];
  }
  return Promise.resolve({
    status: 200,
    ok: true,
    headers: { get() { return 'application/json'; } },
    json: async () => body,
  });
}
"""

CASES = r"""
let failed = false;
function fail(msg) { failed = true; console.log('FAIL - BL-020-T01 ' + msg); }
function pass(msg) { console.log('PASS - BL-020-T01 ' + msg); }
function tabLabels() {
  return document.querySelector('#drawer').querySelectorAll('.dtabs button').map(b => b.text);
}
function clickTab(key) {
  const buttons = document.querySelector('#drawer').querySelectorAll('.dtabs button');
  const b = buttons.find(x => x.dataset.sec === key);
  if (!b) throw new Error('no tab ' + key + ' among ' + buttons.map(x => x.text).join('|'));
  for (const fn of (b._listeners.click || [])) fn();
}
function base(over) {
  return Object.assign({
    id: 1, uid: 'u1', title: 'Standup', category: 'Work', tags: [],
    date: '2026-12-16T15:33:00', language: 'en', duration_s: 60,
    mode: 'meeting', summary: 'We agreed.', cleaned_text: '',
    raw_transcript: 'hello there', topics: [{headline:'Roadmap', discussion:'Tabs', decisions:[]}],
    open: [], todos: [{text:'Ship the tab', status:'open'}],
    enrich_status: 'ok', has_audio: false, edited: false,
    can_restore_original_summary: false, can_restore_original_transcript: false,
  }, over || {});
}

showNote(base({}));
let labels = tabLabels();
if (labels.join('|') !== 'Summary|Transcript|Action items 1') fail('v5 meeting tabs: ' + labels.join('|'));
else pass('v5 meeting is Summary | Transcript | Action items 1');
if (document.querySelector('#drawer').innerHTML.includes('drawer-todos')) fail('action items sit under the tab strip');
else pass('the drawer template does not repeat the action-item list');
let body = document.querySelector('#secBody').innerHTML;
if (body.includes('drawer-todos') || body.includes('Ship the tab')) fail('action items under Summary');
else pass('Summary does not render action items');
clickTab('transcript');
body = document.querySelector('#secBody').innerHTML;
if (body.includes('drawer-todos') || body.includes('Ship the tab')) fail('action items under Transcript');
else pass('Transcript does not render action items');
clickTab('todos');
body = document.querySelector('#secBody').innerHTML;
if (!body.includes('class="drawer-todos"') || !body.includes('Ship the tab') || !body.includes('id="manageTodos"')) fail('todos body: ' + body);
else pass('Action items tab renders the list and Manage in To-dos');
const manage = document.querySelector('#manageTodos');
const fns = (manage && manage._listeners.click) || [];
if (fns.length !== 1) fail('manage listener count ' + fns.length);
else pass('paintSection binds one #manageTodos listener');
let prevented = false;
fns[0]({ preventDefault() { prevented = true; } });
if (!prevented || view !== 'todos') fail('manage click prevented=' + prevented + ' view=' + view);
else pass('Manage in To-dos closes the drawer and opens To-dos');

showNote(base({ cleaned_text: ' \n\t ' }));
if (tabLabels().some(l => l === 'Cleaned')) fail('whitespace cleaned_text still shows Cleaned: ' + tabLabels().join('|'));
else pass('whitespace cleaned_text omits Cleaned on a meeting');

showNote(base({
  cleaned_text: 'Legacy writeup',
  todos: [{text:'A', status:'done'}, {text:'B', status:'open'}],
}));
labels = tabLabels();
if (labels.join('|') !== 'Summary|Cleaned|Transcript|Action items 2') fail('legacy tabs: ' + labels.join('|'));
else pass('a meeting with cleaned text keeps Cleaned and counts action items');
clickTab('cleaned');
body = document.querySelector('#secBody').innerHTML;
if (!body.includes('Legacy writeup') || body.includes('drawer-todos')) fail('cleaned body: ' + body);
else pass('Cleaned shows the cleaned text and not the action items');

showNote(base({ mode:'quicknote', summary:'', cleaned_text:'Buy milk', topics:[], todos:[] }));
labels = tabLabels();
if (labels.join('|') !== 'Cleaned|Transcript|Action items') fail('quick note tabs: ' + labels.join('|'));
else pass('quick note without a summary is Cleaned | Transcript | Action items');
if (!document.querySelector('#secBody').innerHTML.includes('Buy milk')) fail('quick note did not open on Cleaned');
else pass('quick note opens on Cleaned');
clickTab('todos');
body = document.querySelector('#secBody').innerHTML;
if (!body.includes('No action items for this note.') || !body.includes('id="manageTodos"') || body.includes('drawer-todos')) fail('empty action items: ' + body);
else pass('empty Action items tab shows the muted empty state and the manage link');

showNote(base({ mode:'quicknote', summary:'A short note', cleaned_text:'Buy milk', topics:[], todos:[{text:'Call', status:'open'}] }));
labels = tabLabels();
if (labels.join('|') !== 'Cleaned|Transcript|Summary|Action items 1') fail('quick note with summary: ' + labels.join('|'));
else pass('quick note with a summary includes Summary before Action items');

try {
  showNote(base({ todos: null }));
  showNote(base({ todos: undefined }));
  labels = tabLabels();
  if (labels.join('|') !== 'Summary|Transcript|Action items') fail('missing todos: ' + labels.join('|'));
  else pass('null or missing todos does not throw and omits the count');
} catch (err) {
  fail('missing todos threw ' + err);
}

showNote(base({ todos: [{text:'A & B <C>', status:'open'}] }));
clickTab('todos');
body = document.querySelector('#secBody').innerHTML;
if (!body.includes('A &amp; B &lt;C&gt;')) fail('escaped action item: ' + body);
else pass('action item text is escaped');

showNote(base({ todos: [{text:'Once', status:'open'}] }));
clickTab('todos');
clickTab('summary');
clickTab('todos');
const again = document.querySelector('#manageTodos');
if (!again || (again._listeners.click || []).length !== 1) fail('rebind count ' + (again && again._listeners.click.length));
else pass('returning to Action items binds #manageTodos once');

if (failed) process.exit(1);
"""


def test_node(script):
    node = shutil.which("node")
    if not node:
        print("SKIP - BL-020-T01 node is not installed; syntax and tab execution not run")
        return True
    ok = True
    with tempfile.TemporaryDirectory(prefix="bl020-") as tmp:
        raw = Path(tmp) / "dashboard.js"
        raw.write_text(script, encoding="utf-8")
        syntax = subprocess.run([node, "--check", str(raw)], capture_output=True, text=True)
        ok &= check(syntax.returncode == 0, "BL-020-T01 inline script passes node --check")
        if syntax.returncode != 0:
            sys.stderr.write(syntax.stderr)
            return False
        harness = Path(tmp) / "harness.js"
        harness.write_text(STUB + script + CASES, encoding="utf-8")
        ran = subprocess.run([node, str(harness)], capture_output=True, text=True, timeout=30)
        sys.stdout.write(ran.stdout)
        if ran.returncode != 0:
            sys.stderr.write(ran.stderr)
            ok = False
    return ok


def main():
    show = show_note_source(HTML)
    script = dashboard_script(HTML)
    ok = check(bool(show) and bool(script), "BL-020-T01 found showNote and the dashboard script")
    ok &= test_static(show)
    ok &= test_node(script)
    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    main()
