"""BL-021-T01: the + tag menu is a fixed body portal, not clipped by the card.

Run: python test_bl021_tag_popover.py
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


def dashboard_script(html):
    start = html.find("<script>")
    end = html.rfind("</script>")
    if start < 0 or end < start:
        return ""
    return html[start + len("<script>") : end]


def test_static(html, script):
    ok = True
    rule = re.search(r"\.cat-pop\{([^}]+)\}", html, re.S)
    css = re.sub(r"\s+", "", rule.group(1)) if rule else ""
    ok &= check(bool(rule), "BL-021-T01 found the .cat-pop rule")
    ok &= check("position:fixed" in css and "position:absolute" not in css,
                "BL-021-T01 .cat-pop is position:fixed")
    z = re.search(r"z-index:(\d+)", css)
    zi = int(z.group(1)) if z else -1
    ok &= check(z is not None and 30 <= zi < 40, "BL-021-T01 .cat-pop z-index is %s (want 30..39)" % zi)
    ok &= check(
        "max-height:min(260px,calc(100vh-16px))" in css and "overflow-y:auto" in css,
        "BL-021-T01 .cat-pop scrolls inside a capped height",
    )
    pickers = script.split("function bindCategoryPickers", 1)[-1].split("function todoRowHtml", 1)[0]
    ok &= check("document.body.appendChild(pop)" in pickers, "BL-021-T01 the menu is appended to document.body")
    ok &= check("side.appendChild(pop)" not in pickers, "BL-021-T01 the menu is not appended inside .todo-side")
    ok &= check("esc(c.name)" in pickers and "catColor(c.color_key)" in pickers,
                "BL-021-T01 category names stay escaped and colors stay allowlisted")
    refresh = script.split("async function refreshTodos()", 1)[-1].split("function renderTodoGroups", 1)[0]
    helper = script.split("function dismissCatPopForRefresh()", 1)[-1].split("async function refreshTodos()", 1)[0]
    ok &= check(
        "dismissCatPopForRefresh();" in refresh and refresh.find("dismissCatPopForRefresh") < refresh.find("await api"),
        "BL-021-T01 refreshTodos closes a stale menu before it fetches",
    )
    ok &= check("_closeCatPop()" in helper and "_closingCatPopForRefresh = true" in helper,
                "BL-021-T01 a refresh dismisses the menu without starting another refresh")
    ok &= check(
        "window.addEventListener('scroll', onScroll, true)" in pickers
        and "pop.contains(t)" in pickers
        and "removeEventListener('scroll', onScroll, true)" in pickers,
        "BL-021-T01 scroll is captured on window and ignored when the target is inside the menu",
    )
    return ok


STUB = r"""
const elCache = new Map();
const docListeners = [];
const winListeners = [];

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

function trackAdd(list, type, fn, opts) {
  const capture = opts === true || !!(opts && opts.capture);
  list.push({type, fn, capture});
}
function trackRemove(list, type, fn, opts) {
  const capture = opts === true || !!(opts && opts.capture);
  const i = list.findIndex(l => l.type === type && l.fn === fn && l.capture === capture);
  if (i >= 0) list.splice(i, 1);
}

function matches(el, sel) {
  const classes = String(el.className || '').split(/\s+/);
  if (sel === '[data-pick-cats]') return !!(el.dataset && Object.prototype.hasOwnProperty.call(el.dataset, 'pickCats'));
  if (sel === 'input') return el.tagName === 'INPUT';
  if (sel === 'input:checked') return el.tagName === 'INPUT' && !!el.checked;
  if (sel === '.todo-cat, .tag-add') return classes.includes('todo-cat') || classes.includes('tag-add');
  if (sel === '.heard-label') return classes.includes('heard-label');
  if (sel === '[data-del-todo]') return !!(el.dataset && Object.prototype.hasOwnProperty.call(el.dataset, 'delTodo'));
  if (sel.startsWith('.')) return classes.includes(sel.slice(1));
  return false;
}

function makeEl(tag) {
  const el = {
    tagName: String(tag || '').toUpperCase(),
    className: '',
    value: '',
    textContent: '',
    style: {},
    dataset: {},
    hidden: false,
    disabled: false,
    checked: false,
    children: [],
    parentElement: null,
    offsetWidth: 180,
    offsetHeight: 80,
    _rect: {top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0},
    _listeners: {},
    classList: stubClassList(''),
    addEventListener(type, fn) { (this._listeners[type] ||= []).push(fn); },
    removeEventListener(type, fn) {
      const list = this._listeners[type] || [];
      const i = list.indexOf(fn);
      if (i >= 0) list.splice(i, 1);
    },
    setAttribute() {},
    getAttribute() { return ''; },
    appendChild(child) {
      child.parentElement = this;
      this.children.push(child);
      return child;
    },
    insertBefore(child, before) {
      child.parentElement = this;
      const i = this.children.indexOf(before);
      if (i < 0) this.children.push(child);
      else this.children.splice(i, 0, child);
      return child;
    },
    remove() {
      const p = this.parentElement;
      if (!p) return;
      p.children = p.children.filter(c => c !== this);
      this.parentElement = null;
    },
    contains(other) {
      if (!other) return false;
      if (other === this) return true;
      return this.children.some(c => c === other || c.contains(other));
    },
    getBoundingClientRect() { return this._rect; },
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; },
    querySelectorAll(sel) {
      const out = [];
      const walk = (n) => {
        for (const c of n.children) {
          if (matches(c, sel)) out.push(c);
          walk(c);
        }
      };
      walk(this);
      return out;
    },
    focus() {},
    select() {},
    closest() { return null; },
  };
  let html = '';
  Object.defineProperty(el, 'innerHTML', {
    get() { return html; },
    set(v) { html = String(v); },
  });
  return el;
}

function cached(sel) {
  if (!elCache.has(sel)) elCache.set(sel, makeEl(sel));
  return elCache.get(sel);
}

const body = makeEl('body');
const document = {
  body,
  querySelector(sel) { return cached(sel); },
  querySelectorAll() { return []; },
  getElementById(id) { return cached('#' + id); },
  createElement(tag) { return makeEl(tag); },
  addEventListener(type, fn, opts) { trackAdd(docListeners, type, fn, opts); },
  removeEventListener(type, fn, opts) { trackRemove(docListeners, type, fn, opts); },
};
const window = {
  innerWidth: 1024,
  innerHeight: 768,
  addEventListener(type, fn, opts) { trackAdd(winListeners, type, fn, opts); },
  removeEventListener(type, fn, opts) { trackRemove(winListeners, type, fn, opts); },
};

function alert() {}
function fetch(path) {
  const p = String(path);
  let payload = {};
  if (p.includes('/api/session')) {
    payload = { authenticated: false, registration_open: false, user: null };
  } else if (p.includes('/api/todo') || p.includes('/api/notes') || p.includes('/api/tags')) {
    payload = [];
  }
  return Promise.resolve({
    status: 200,
    ok: true,
    headers: { get() { return 'application/json'; } },
    json: async () => payload,
  });
}
"""

CASES = r"""
let failed = false;
function fail(msg) { failed = true; console.log('FAIL - BL-021-T01 ' + msg); }
function pass(msg) { console.log('PASS - BL-021-T01 ' + msg); }
function snap() {
  const n = (list, type) => list.filter(l => l.type === type).length;
  return [n(docListeners, 'click'), n(docListeners, 'keydown'), n(winListeners, 'resize'), n(winListeners, 'scroll')].join(',');
}
function fire(list, type, ev) {
  for (const l of list.filter(x => x.type === type)) l.fn(ev);
}
function menus() {
  return document.body.children.filter(el => el.className === 'cat-pop');
}
const tick = () => new Promise(r => setTimeout(r, 0));

const group = makeEl('div');
group.className = 'todo-group';
const side = makeEl('div');
side.className = 'todo-side';
const btn = makeEl('button');
btn.className = 'tag-add';
btn.dataset.pickCats = '7';
btn.dataset.ids = '';
group.appendChild(side);
side.appendChild(btn);
todoCategories = [{id: 1, name: 'A & B <C>', color_key: 'crimson'}];
bindCategoryPickers(group);
function open() {
  for (const fn of (btn._listeners.click || [])) fn({stopPropagation(){}});
}

(async () => {
  try {
    const base = snap();
    if (base !== '1,1,0,0') fail('baseline listeners ' + base);
    else pass('document starts with the drawer click and Escape listeners only');

    window.innerWidth = 1024;
    window.innerHeight = 768;
    btn._rect = {top: 40, bottom: 64, left: 960, right: 1020, width: 60, height: 24};
    open();
    let pop = menus()[0];
    if (!pop) fail('menu was not created');
    else if (pop.parentElement !== document.body) fail('menu parent is not document.body');
    else if (side.contains(pop) || group.contains(pop)) fail('menu is inside the card');
    else pass('menu is a body portal outside .todo-side and .todo-group');
    if (!pop) throw new Error('no menu');
    const html = pop.innerHTML;
    if (!html.includes('A &amp; B &lt;C&gt;') || !html.includes('#5C554B') || html.includes('crimson')) {
      fail('escaped menu html: ' + html);
    } else pass('category name is escaped and an unknown color is not written through');
    if (parseFloat(pop.style.top) !== 70) fail('near-top top ' + pop.style.top + ' want 70');
    else pass('a button near the top opens the menu below it (rect.bottom + 6)');
    if (parseFloat(pop.style.left) !== 836) fail('clamped left ' + pop.style.left + ' want 836');
    else pass('the menu right edge stays inside the viewport');

    fire(winListeners, 'resize', {});
    if (menus().length) fail('resize left the menu open');
    else pass('resize closes the menu');
    await tick();
    if (snap() !== base) fail('resize-before-timeout leaked listeners ' + snap());
    else pass('closing before the outside-click timer does not leave listeners behind');

    btn._rect = {top: 700, bottom: 724, left: 400, right: 460, width: 60, height: 24};
    open();
    pop = menus()[0];
    if (!pop) fail('second menu missing');
    else if (!(parseFloat(pop.style.top) < 700)) fail('bottom menu did not flip, top=' + pop.style.top);
    else if (parseFloat(pop.style.top) !== 614) fail('flipped top ' + pop.style.top + ' want 614');
    else pass('a button near the bottom flips the menu upward');
    await tick();
    const scroll = winListeners.filter(l => l.type === 'scroll');
    if (scroll.length !== 1 || !scroll[0].capture) fail('scroll listener ' + scroll.length + ' capture=' + (scroll[0] && scroll[0].capture));
    else pass('the scroll listener is on window in the capture phase');
    const opened = snap();
    if (opened !== '2,2,1,1') fail('open listeners ' + opened);
    else pass('open menu listens for outside click, Escape, resize, and scroll');

    const inner = makeEl('div');
    pop.appendChild(inner);
    fire(winListeners, 'scroll', {target: inner});
    fire(winListeners, 'scroll', {target: pop});
    if (menus().length !== 1 || snap() !== opened) fail('scrolling inside the menu closed it');
    else pass('scrolling inside the menu leaves it open');
    fire(docListeners, 'click', {target: inner});
    if (menus().length !== 1) fail('a click inside the menu closed it');
    else pass('a click inside the menu leaves it open');

    fire(winListeners, 'scroll', {target: document.body});
    if (menus().length) fail('outside scroll left the menu open');
    else pass('scrolling outside the menu closes it');
    if (snap() !== base) fail('outside scroll left listeners ' + snap());
    else pass('close removes the click, Escape, resize, and scroll listeners');

    open();
    await tick();
    fire(docListeners, 'click', {target: document.body});
    if (menus().length || snap() !== base) fail('outside click did not fully close');
    else pass('an outside click closes the menu and removes its listeners');

    open();
    await tick();
    fire(docListeners, 'keydown', {key: 'Escape'});
    if (menus().length || snap() !== base) fail('Escape did not fully close');
    else pass('Escape closes the menu and removes its listeners');

    open();
    await refreshTodos();
    await tick();
    if (menus().length || snap() !== base) fail('refreshTodos left a menu or listeners ' + snap() + ' menus=' + menus().length);
    else pass('refreshTodos closes a stale menu and does not leave its listeners behind');
  } catch (err) {
    fail(err && err.stack ? err.stack : String(err));
  }
  if (failed) process.exit(1);
})();
"""


def test_node(script):
    node = shutil.which("node")
    if not node:
        print("SKIP - BL-021-T01 node is not installed; syntax and portal behaviour not run")
        return True
    ok = True
    with tempfile.TemporaryDirectory(prefix="bl021-") as tmp:
        raw = Path(tmp) / "dashboard.js"
        raw.write_text(script, encoding="utf-8")
        syntax = subprocess.run([node, "--check", str(raw)], capture_output=True, text=True, timeout=30)
        ok &= check(syntax.returncode == 0, "BL-021-T01 inline script passes node --check")
        if syntax.returncode != 0:
            sys.stderr.write(syntax.stderr)
            return False
        harness = Path(tmp) / "harness.js"
        harness.write_text(STUB + script + "\n" + CASES, encoding="utf-8")
        ran = subprocess.run([node, str(harness)], capture_output=True, text=True, timeout=30)
        sys.stdout.write(ran.stdout)
        if ran.returncode != 0:
            sys.stderr.write(ran.stderr)
            ok = False
    return ok


def main():
    script = dashboard_script(HTML)
    ok = check(bool(script), "BL-021-T01 found the dashboard script")
    ok &= test_static(HTML, script)
    ok &= test_node(script)
    if not ok:
        sys.exit(1)


if __name__ == "__main__":
    main()
