// Wingsuit for Chrome: a WebSocket to Wingsuit on this Mac, and a handful of page operations Wingsuit can
// ask for. Nothing here talks to any server other than 127.0.0.1.

const APP = "ws://127.0.0.1:47841/wingsuit";
let ws = null;
let backoff = 1000;
let status = "disconnected";
let pinger = null;

function setStatus(s) {
  status = s;
  chrome.storage.session.set({ status: s, at: Date.now() }).catch(() => {});
}

function connect() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
  try {
    ws = new WebSocket(APP);
  } catch (e) {
    scheduleReconnect();
    return;
  }
  ws.onopen = () => {
    backoff = 1000;
    setStatus("connected");
    send({ type: "hello", version: chrome.runtime.getManifest().version });
    clearInterval(pinger);
    pinger = setInterval(() => send({ type: "ping" }), 20000);
  };
  ws.onmessage = (ev) => {
    let msg;
    try { msg = JSON.parse(ev.data); } catch { return; }
    if (msg && msg.id !== undefined && msg.method) handle(msg);
  };
  ws.onclose = () => {
    clearInterval(pinger);
    setStatus("disconnected");
    scheduleReconnect();
  };
  ws.onerror = () => {};
}

function scheduleReconnect() {
  setTimeout(connect, backoff);
  backoff = Math.min(backoff * 2, 15000);
}

function send(obj) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
}

async function handle({ id, method, params = {} }) {
  try {
    const fn = methods[method];
    if (!fn) throw new Error(`Unknown method ${method}`);
    const result = await fn(params);
    send({ id, result: result === undefined ? {} : result });
  } catch (e) {
    send({ id, error: String(e && e.message ? e.message : e) });
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function activeTab() {
  const [t] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (t) return t;
  const [any] = await chrome.tabs.query({ active: true });
  if (!any) throw new Error("No Chrome tab is open.");
  return any;
}

async function target(params) {
  const t = params.tabId ? await chrome.tabs.get(params.tabId) : await activeTab();
  if (!t.url || /^(chrome|chrome-extension|devtools|edge|about):/.test(t.url) || t.url.startsWith("https://chromewebstore.google.com")) {
    throw new Error("Wingsuit can't read this kind of page (a Chrome settings or store page).");
  }
  return t;
}

// Waits for a navigation the last action may have started, then a short settle.
async function settle(tabId, quiet = 600, max = 10000) {
  const t0 = Date.now();
  let sawLoading = false;
  while (Date.now() - t0 < max) {
    let t;
    try { t = await chrome.tabs.get(tabId); } catch { break; }
    if (t.status === "loading") sawLoading = true;
    else if (sawLoading || Date.now() - t0 > 700) break;
    await sleep(120);
  }
  await sleep(quiet);
}

async function exec(tabId, func, args = []) {
  let res;
  try {
    res = await chrome.scripting.executeScript({ target: { tabId }, func, args });
  } catch (e) {
    throw new Error(`Couldn't reach the page: ${e.message}`);
  }
  const r = res && res[0] ? res[0].result : undefined;
  if (r && r.__error) throw new Error(r.__error);
  return r;
}

const methods = {
  // Picks up a newer copy of these files.
  async reload() {
    setTimeout(() => chrome.runtime.reload(), 200);
    return {};
  },

  async tabs() {
    const tabs = await chrome.tabs.query({});
    const win = await chrome.windows.getLastFocused().catch(() => null);
    return {
      tabs: tabs.map((t) => ({ id: t.id, windowId: t.windowId, active: t.active, front: !!win && t.windowId === win.id && t.active, title: t.title || "", url: t.url || "" })),
    };
  },

  async activate({ tabId }) {
    const t = await chrome.tabs.update(tabId, { active: true });
    await chrome.windows.update(t.windowId, { focused: true });
    return { title: t.title, url: t.url };
  },

  async navigate({ url, newTab = false, tabId }) {
    let t;
    if (newTab) t = await chrome.tabs.create({ url, active: true });
    else {
      const cur = tabId ? await chrome.tabs.get(tabId) : await activeTab();
      t = await chrome.tabs.update(cur.id, { url, active: true });
    }
    await chrome.windows.update(t.windowId, { focused: true }).catch(() => {});
    await sleep(300);
    await settle(t.id, 500, 15000);
    const after = await chrome.tabs.get(t.id);
    return { tabId: t.id, title: after.title, url: after.url };
  },

  async back() {
    const t = await target({});
    await chrome.tabs.goBack(t.id);
    await settle(t.id);
    const after = await chrome.tabs.get(t.id);
    return { title: after.title, url: after.url };
  },

  async snapshot(params) {
    const t = await target(params);
    const r = await exec(t.id, snapshotPage, [params.focus || "", params.maxItems || 120, params.maxText || 6000]);
    return { tabId: t.id, ...r };
  },

  async describe(params) {
    const t = await target(params);
    return exec(t.id, describeRef, [String(params.ref)]);
  },

  async click(params) {
    const t = await target(params);
    const r = await exec(t.id, clickRef, [String(params.ref)]);
    await settle(t.id);
    const after = await chrome.tabs.get(t.id);
    return { ...r, url: after.url, title: after.title };
  },

  async type(params) {
    const t = await target(params);
    const r = await exec(t.id, typeInto, [String(params.ref), String(params.text ?? ""), params.clear !== false, !!params.submit]);
    if (params.submit) await settle(t.id);
    else await sleep(250);
    return r;
  },

  async select(params) {
    const t = await target(params);
    const r = await exec(t.id, selectOption, [String(params.ref), String(params.value ?? "")]);
    await sleep(300);
    return r;
  },

  async press(params) {
    const t = await target(params);
    const r = await exec(t.id, pressKey, [String(params.key || "Enter")]);
    await settle(t.id);
    return r;
  },

  async scroll(params) {
    const t = await target(params);
    const r = await exec(t.id, scrollPage, [params.direction || "down", Number(params.amount || 1), params.ref === undefined ? "" : String(params.ref)]);
    await sleep(400);
    return r;
  },

  async wait(params) {
    const t = await target(params);
    const until = Date.now() + Math.min(30, Number(params.seconds || 5)) * 1000;
    if (!params.text) {
      await sleep(until - Date.now());
      return { waited: true };
    }
    const needle = String(params.text).toLowerCase();
    while (Date.now() < until) {
      const found = await exec(t.id, (n) => (document.body ? document.body.innerText.toLowerCase().includes(n) : false), [needle]).catch(() => false);
      if (found) return { found: true };
      await sleep(400);
    }
    return { found: false };
  },
};

// ---- Functions below run inside the page (serialised by executeScript: no outer references). ----

function snapshotPage(focus, maxItems, maxText) {
  try {
    const txt = (s) => (s || "").replace(/\s+/g, " ").trim();
    const vis = (e) => {
      const r = e.getBoundingClientRect();
      if (r.width < 2 || r.height < 2) return false;
      const s = getComputedStyle(e);
      return s.visibility !== "hidden" && s.display !== "none" && s.opacity !== "0";
    };
    const inView = (r) => r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
    const labelOf = (e) => {
      const al = e.getAttribute("aria-label");
      if (al) return txt(al);
      const lb = e.getAttribute("aria-labelledby");
      if (lb) {
        const t = lb.split(/\s+/).map((id) => (document.getElementById(id) || {}).innerText).filter(Boolean).join(" ");
        if (t) return txt(t);
      }
      if (e.labels && e.labels.length) return txt([...e.labels].map((l) => l.innerText).join(" "));
      if (e.id) {
        const l = document.querySelector(`label[for="${CSS.escape(e.id)}"]`);
        if (l) return txt(l.innerText);
      }
      const img = e.querySelector && e.querySelector("img[alt]");
      return txt(e.innerText || e.placeholder || e.title || (img && img.alt) || e.getAttribute("name") || e.value || "");
    };
    const sel = 'a[href], button, input:not([type=hidden]), select, textarea, [role=button], [role=link], [role=textbox], [role=combobox], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=menuitemradio], [role=option], [role=switch], [contenteditable=true], summary, [onclick]';
    document.querySelectorAll("[data-wingsuit-ref]").forEach((e) => e.removeAttribute("data-wingsuit-ref"));
    const all = [...document.querySelectorAll(sel)].filter(vis);
    const set = new Set(all);
    // When controls nest, keep the inner one (a link wrapping a button), unless it's only a small
    // extra in the corner of the outer one (a tab with an info icon): then both count.
    const area = (e) => { const r = e.getBoundingClientRect(); return r.width * r.height; };
    const cands = all.filter((e) => {
      const inner = [...e.querySelectorAll(sel)].filter((c) => set.has(c));
      if (!inner.length) return true;
      const own = /^(tab|option|menuitem|menuitemradio|button|radio|checkbox)$/.test(e.getAttribute("role") || "") || e.tagName === "BUTTON";
      return own && inner.reduce((n, c) => n + area(c), 0) < area(e) * 0.35;
    });
    const q = (focus || "").toLowerCase().split(/\s+/).filter(Boolean);
    const withRect = cands.map((e) => ({ e, r: e.getBoundingClientRect() }));
    withRect.sort((a, b) => Number(inView(b.r)) - Number(inView(a.r)));
    const items = [];
    let ref = 0;
    for (const { e, r } of withRect) {
      const tag = e.tagName;
      const type = tag === "INPUT" ? (e.type || "text") : "";
      const role = e.getAttribute("role") || (tag === "A" ? "link" : tag === "INPUT" ? type : tag === "TEXTAREA" ? "textarea" : tag === "SELECT" ? "select" : tag === "BUTTON" ? "button" : e.isContentEditable ? "textbox" : tag.toLowerCase());
      let label = labelOf(e).slice(0, 100);
      const field = ["text", "search", "email", "tel", "number", "password", "url", "date", "textarea", "combobox", "textbox", "select"].includes(role);
      if (!label && !field) continue;
      const item = { ref, role, label };
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") {
        item.value = type === "password" ? (e.value ? "••••" : "") : txt(e.value).slice(0, 60);
        if (e.autocomplete) item.autocomplete = e.autocomplete;
        if (e.required) item.required = true;
      }
      if (tag === "SELECT") item.options = [...e.options].slice(0, 40).map((o) => txt(o.textContent).slice(0, 40));
      if (type === "checkbox" || type === "radio" || e.hasAttribute("aria-checked")) item.checked = e.checked !== undefined && type ? e.checked : e.getAttribute("aria-checked") === "true";
      if (e.disabled || e.getAttribute("aria-disabled") === "true") item.disabled = true;
      if (tag === "A" && e.href && !e.href.startsWith("javascript")) item.href = e.href.slice(0, 100);
      if (!inView(r)) item.offscreen = r.top >= innerHeight ? "below" : r.bottom <= 0 ? "above" : "side";
      // "Select", "Book", "Add": say what the button belongs to, from the smallest container with more text.
      if (label.length <= 14 && (role === "button" || role === "link")) {
        let p = e.parentElement;
        let hops = 0;
        while (p && p !== document.body && hops < 6) {
          const t = txt(p.innerText);
          if (t.length > label.length + 8 && t.length <= 400) { item.in = t.replace(label, "").replace(/\s+/g, " ").trim().slice(0, 110); break; }
          if (t.length > 400) break;
          p = p.parentElement;
          hops++;
        }
      }
      if (q.length && !q.some((w) => (label + " " + (item.value || "") + " " + (item.in || "")).toLowerCase().includes(w))) continue;
      e.setAttribute("data-wingsuit-ref", String(ref));
      items.push(item);
      ref++;
      if (items.length >= maxItems) break;
    }
    let text = document.body ? document.body.innerText : "";
    if (q.length) {
      const parts = text.split(/\n+/).map(txt).filter(Boolean);
      const keep = [];
      parts.forEach((p, i) => {
        if (q.some((w) => p.toLowerCase().includes(w))) keep.push(...parts.slice(Math.max(0, i - 1), i + 2));
      });
      text = [...new Set(keep)].join("\n");
    } else {
      text = text.replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim();
    }
    if (text.length > maxText) text = text.slice(0, maxText) + " …";
    return {
      url: location.href,
      title: document.title,
      scrollY: Math.round(scrollY),
      pageHeight: Math.round(document.documentElement.scrollHeight),
      viewport: Math.round(innerHeight),
      items,
      text,
      more: Math.max(0, cands.length - items.length),
    };
  } catch (e) {
    return { __error: "Couldn't read the page: " + e.message };
  }
}

function findRef(ref) {
  return document.querySelector(`[data-wingsuit-ref="${ref}"]`);
}

function describeRef(ref) {
  const e = document.querySelector(`[data-wingsuit-ref="${ref}"]`);
  if (!e) return { __error: `No item ${ref} on this page any more; read the page again.` };
  const txt = (s) => (s || "").replace(/\s+/g, " ").trim();
  const fromLabel = e.labels && e.labels.length ? e.labels[0].innerText : (e.id ? (document.querySelector(`label[for="${CSS.escape(e.id)}"]`) || {}).innerText : "");
  const label = txt(e.getAttribute("aria-label") || fromLabel || e.innerText || e.placeholder || e.value || e.title || e.getAttribute("name") || "");
  // Where it is on the screen, so the character can go there.
  let r = e.getBoundingClientRect();
  if (r.top < 0 || r.bottom > innerHeight) { e.scrollIntoView({ block: "center" }); r = e.getBoundingClientRect(); }
  const zoom = outerWidth / innerWidth || 1;
  const top = screenY + outerHeight - innerHeight * zoom;
  const near = txt((e.closest("form, section, article, li, tr, [role=dialog], div") || e.parentElement || {}).innerText || "").slice(0, 300);
  return {
    label: label.slice(0, 120),
    role: e.getAttribute("role") || e.tagName.toLowerCase(),
    type: e.type || "",
    autocomplete: e.autocomplete || "",
    name: e.getAttribute("name") || "",
    href: e.href || "",
    near,
    url: location.href,
    title: document.title,
    sx: screenX + r.left * zoom, sy: top + r.top * zoom, sw: r.width * zoom, sh: r.height * zoom,
  };
}

function clickRef(ref) {
  const e = document.querySelector(`[data-wingsuit-ref="${ref}"]`);
  if (!e) return { __error: `No item ${ref} on this page any more; read the page again.` };
  const label = ((e.getAttribute("aria-label") || e.innerText || e.value || e.title || "") + "").replace(/\s+/g, " ").trim().slice(0, 100);
  e.scrollIntoView({ block: "center", inline: "nearest" });
  const r = e.getBoundingClientRect();
  const x = r.left + r.width / 2, y = r.top + r.height / 2;
  // Land on what's really under that point, as a mouse would: many sites listen on an inner part.
  const hit = document.elementFromPoint(x, y);
  const to = hit && e.contains(hit) ? hit : e;
  const at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y, screenX: screenX + x, screenY: screenY + y, button: 0 };
  const fire = (type, more) => to.dispatchEvent(type.startsWith("pointer")
    ? new PointerEvent(type, { ...at, pointerId: 1, pointerType: "mouse", isPrimary: true, width: 1, height: 1, ...more })
    : new MouseEvent(type, { ...at, ...more }));
  for (const type of ["pointerover", "mouseover", "pointermove", "mousemove"]) fire(type, { buttons: 0 });
  fire("pointerdown", { buttons: 1, pressure: 0.5 });
  fire("mousedown", { buttons: 1, detail: 1 });
  try { e.focus({ preventScroll: true }); } catch {}
  fire("pointerup", { buttons: 0 });
  fire("mouseup", { buttons: 0, detail: 1 });
  // detail 1 is a mouse click; a bare click() counts as the keyboard, which some menus ignore.
  fire("click", { buttons: 0, detail: 1 });
  return { label };
}

function typeInto(ref, text, clear, submit) {
  const e = document.querySelector(`[data-wingsuit-ref="${ref}"]`);
  if (!e) return { __error: `No item ${ref} on this page any more; read the page again.` };
  const fromLabel = e.labels && e.labels.length ? e.labels[0].innerText : "";
  const label = ((e.getAttribute("aria-label") || fromLabel || e.placeholder || e.getAttribute("name") || e.innerText || "") + "").replace(/\s+/g, " ").trim().slice(0, 80);
  e.scrollIntoView({ block: "center" });
  e.focus();
  if (e.isContentEditable) {
    if (clear) {
      document.execCommand("selectAll", false, null);
      document.execCommand("delete", false, null);
    }
    document.execCommand("insertText", false, text);
  } else if (e.tagName === "INPUT" || e.tagName === "TEXTAREA") {
    const proto = e.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, "value").set;
    setter.call(e, clear ? text : e.value + text);
    e.dispatchEvent(new Event("input", { bubbles: true }));
    e.dispatchEvent(new Event("change", { bubbles: true }));
  } else {
    return { __error: `Item ${ref} (${label}) isn't a text field.` };
  }
  if (submit) {
    const key = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true };
    const notCancelled = e.dispatchEvent(new KeyboardEvent("keydown", key));
    e.dispatchEvent(new KeyboardEvent("keypress", key));
    e.dispatchEvent(new KeyboardEvent("keyup", key));
    if (notCancelled && e.form) {
      if (e.form.requestSubmit) e.form.requestSubmit();
      else e.form.submit();
    }
  }
  return { label, value: e.isContentEditable ? e.innerText.slice(0, 60) : (e.value || "").slice(0, 60) };
}

function selectOption(ref, value) {
  const e = document.querySelector(`[data-wingsuit-ref="${ref}"]`);
  if (!e) return { __error: `No item ${ref} on this page any more; read the page again.` };
  if (e.tagName !== "SELECT") return { __error: `Item ${ref} isn't a drop-down list; click it and then click the option instead.` };
  const want = value.toLowerCase();
  const opt = [...e.options].find((o) => o.value.toLowerCase() === want || o.textContent.trim().toLowerCase() === want)
    || [...e.options].find((o) => o.textContent.toLowerCase().includes(want));
  if (!opt) return { __error: `No option like “${value}”. Options: ${[...e.options].slice(0, 30).map((o) => o.textContent.trim()).join(", ")}` };
  e.value = opt.value;
  e.dispatchEvent(new Event("input", { bubbles: true }));
  e.dispatchEvent(new Event("change", { bubbles: true }));
  return { selected: opt.textContent.trim() };
}

function pressKey(key) {
  const e = document.activeElement || document.body;
  const codes = { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38, ArrowLeft: 37, ArrowRight: 39, Backspace: 8, " ": 32 };
  const init = { key, code: key === " " ? "Space" : key, keyCode: codes[key] || 0, which: codes[key] || 0, bubbles: true, cancelable: true };
  const notCancelled = e.dispatchEvent(new KeyboardEvent("keydown", init));
  e.dispatchEvent(new KeyboardEvent("keypress", init));
  e.dispatchEvent(new KeyboardEvent("keyup", init));
  if (key === "Enter" && notCancelled && e.form) {
    if (e.form.requestSubmit) e.form.requestSubmit();
    else e.form.submit();
  }
  return { pressed: key, on: (e.getAttribute && (e.getAttribute("aria-label") || e.placeholder || e.name)) || e.tagName };
}

function scrollPage(direction, amount, ref) {
  if (ref !== "") {
    const e = document.querySelector(`[data-wingsuit-ref="${ref}"]`);
    if (!e) return { __error: `No item ${ref}; read the page again.` };
    e.scrollIntoView({ block: "center", behavior: "instant" });
    return { scrolledTo: ref };
  }
  const dy = innerHeight * 0.8 * amount * (direction === "up" ? -1 : 1);
  const dx = innerWidth * 0.8 * amount * (direction === "left" ? -1 : direction === "right" ? 1 : 0);
  window.scrollBy({ top: direction === "left" || direction === "right" ? 0 : dy, left: dx, behavior: "instant" });
  return { scrollY: Math.round(scrollY), pageHeight: Math.round(document.documentElement.scrollHeight), atBottom: Math.ceil(scrollY + innerHeight) >= document.documentElement.scrollHeight - 2 };
}

// ---- Lifecycle ----

chrome.runtime.onInstalled.addListener(() => connect());
chrome.runtime.onStartup.addListener(() => connect());
chrome.alarms.create("alive-keepalive", { periodInMinutes: 0.5 });
chrome.alarms.onAlarm.addListener(() => connect());
chrome.runtime.onMessage.addListener((msg, _sender, reply) => {
  if (msg && msg.type === "status") reply({ status });
  if (msg && msg.type === "reconnect") { try { ws && ws.close(); } catch {} connect(); reply({ ok: true }); }
  return false;
});
connect();
