"use strict";

const strings = JSON.parse(document.getElementById("english-strings").textContent);

function copy(key, values = {}) {
  if (!Object.hasOwn(strings, key)) throw new Error(`Missing English string: ${key}`);
  return strings[key].replace(/\{(\w+)\}/g, (_, name) => {
    if (!Object.hasOwn(values, name)) throw new Error(`Missing ${name} for English string ${key}`);
    return String(values[name]);
  });
}

function t(key, values) {
  return esc(copy(key, values));
}

const parts = {
  bearing: { name: "608-2RS sealed bearing", code: "608-2RS", type: t("run.part.bearing"), kind: "mechanical", icon: "bearing", required: 4, spec: "8 × 22 × 7 mm · 2RS seal", shop: 0 },
  bolt: { name: "M5 × 25 socket head bolt", code: "M5 × 25", type: t("run.part.bolt"), kind: "mechanical", icon: "bolt", required: 8, spec: "M5 thread · 25 mm length", shop: 0 },
  connector: { name: "XT60 connector", code: "XT60", type: t("run.part.connector"), kind: "electronics", icon: "connector", required: 4, spec: "2 pin · solder cup", shop: 1 }
};
const stops = [
  { name: "Karaköy Bearings", area: "Karaköy · Bearings and fasteners" },
  { name: "Perşembe Pazarı Electronics", area: "Karaköy · Connectors and wire" }
];
const scenes = [
  ["run", "run", t("prototype.scene.run")],
  ["purchase", "receipt", t("prototype.scene.purchase")],
  ["chat", "agent", t("prototype.scene.agent")],
  ["review", "review", t("prototype.scene.review")],
  ["expedition", "map", t("prototype.scene.expedition")]
];
const tabs = [["run", "run", t("run.title")], ["projects", "project", t("projects.title")], ["chat", "agent", t("agent.title")], ["settings", "settings", t("settings.title")]];
const number = new Intl.NumberFormat("en", { maximumFractionDigits: 2 });
const tryPrice = new Intl.NumberFormat("tr-TR", { style: "currency", currency: "TRY" });
const byId = id => document.getElementById(id);
const screen = byId("screen");
const scrollPanel = byId("phone-scroll");
const toast = byId("toast");
const themePicker = byId("theme-picker");
const systemTheme = matchMedia("(prefers-color-scheme: dark)");
const initial = () => ({
  view: "run", offline: false, revision: "proposed", filter: "all", selected: "bearing",
  stop: 0, reminder: false, receipts: [], nextReceipt: 1, project: "Robot V2",
  context: "bearing", attached: false, messageDraft: "", messages: [], fieldAnswer: "",
  purchaseReturn: "run", quantity: 4, price: "", shop: "0", proposalReturn: "chat"
});
let state = initial();
let toastTimer;

function applyTheme() {
  document.documentElement.dataset.theme = themePicker.value === "system"
    ? (systemTheme.matches ? "dark" : "light")
    : themePicker.value;
}

try {
  const theme = localStorage.getItem("partrun-prototype-appearance");
  if (["light", "dark", "system"].includes(theme)) themePicker.value = theme;
} catch {
  // The selector is still usable when the browser disallows file storage.
}
applyTheme();
systemTheme.addEventListener("change", applyTheme);
themePicker.addEventListener("change", () => {
  applyTheme();
  try {
    localStorage.setItem("partrun-prototype-appearance", themePicker.value);
  } catch {
    // Keep the chosen appearance for the current page.
  }
});

function esc(value) {
  return String(value).replace(/[&<>"']/g, character => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  }[character]));
}

function icon(name) {
  return `<svg class="icon" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><use href="#i-${name}"></use></svg>`;
}

function button(label, action, style = "secondary", value = "", extra = "") {
  return `<button type="button" class="btn ${style}" data-action="${action}" data-value="${esc(value)}" ${extra}>${label}</button>`;
}

function back(target, label) {
  return `<button type="button" class="back" data-action="view" data-value="${target}">${icon("arrow")}${label}</button>`;
}

function title(name, subtitle = "", action = "") {
  return `<header class="titlebar"><div><h2 tabindex="-1">${name}</h2>${subtitle ? `<p class="sub">${subtitle}</p>` : ""}</div>${action}</header>`;
}

function badge(label, glyph, style = "") {
  return `<div class="note ${style}">${icon(glyph)}<span>${label}</span></div>`;
}

function toggle(label, action, enabled) {
  return `<button type="button" class="toggle" role="switch" aria-checked="${enabled}" data-action="${action}">${label}<span class="switch" aria-hidden="true"></span></button>`;
}

function purchased(key) {
  return state.receipts.filter(receipt => receipt.key === key).reduce((sum, receipt) => sum + receipt.quantity, 0);
}

function required(key) {
  return parts[key].required + (key === "bearing" && state.revision === "applied" ? 2 : 0);
}

function bearingDemand() {
  return state.receipts.reduce((demand, receipt) => {
    if (receipt.allocation) {
      demand.robot -= receipt.allocation.robot;
      demand.cnc -= receipt.allocation.cnc;
    }
    return demand;
  }, { robot: required("bearing") - 1, cnc: 1 });
}

function bearingAllocation(quantity) {
  const demand = bearingDemand();
  const robot = Math.min(quantity, demand.robot);
  const cnc = Math.min(quantity - robot, demand.cnc);
  return { robot, cnc, free: quantity - robot - cnc };
}

function allocationCopy(quantity) {
  const { robot, cnc, free } = bearingAllocation(Math.max(0, quantity || 0));
  return [robot && `${robot} Robot V2`, cnc && `${cnc} CNC Prototype`, free && copy("allocation.free", { count: free })].filter(Boolean).join(" · ");
}

function remaining(key) {
  if (key === "bearing") {
    const demand = bearingDemand();
    return demand.robot + demand.cnc;
  }
  return Math.max(0, required(key) - purchased(key));
}

function pendingCount() {
  return state.receipts.filter(receipt => receipt.pending).length + state.messages.filter(message => message.pending).length;
}

function currentStopName() {
  return stops[state.stop]?.name ?? copy("run.complete");
}

function demandBreakdown(key) {
  if (key !== "bearing") return key === "connector" ? "CNC Prototype" : "Robot V2";
  const demand = bearingDemand();
  return `Robot V2 · ${demand.robot} / CNC Prototype · ${demand.cnc}`;
}

function syncNote() {
  if (!state.offline) return badge(t("sync.current"), "check");
  const pending = pendingCount();
  const message = pending ? (pending === 1 ? t("sync.pending.one", { count: pending }) : t("sync.pending.other", { count: pending })) : t("sync.last");
  return badge(message, "offline", "warn");
}

function partList(keys) {
  if (!keys.length) return `<div class="part-list"><p class="empty">${t("run.empty")}</p></div>`;
  return `<div class="part-list">${keys.map(key => {
    const part = parts[key];
    return `<div class="part">
      <button type="button" class="part-info" data-action="part" data-value="${key}">
        <span class="part-copy"><strong>${part.code}</strong><small>${part.type}</small></span>
      </button>
      <div class="part-side"><b aria-hidden="true">${remaining(key)}</b><span class="sr-only">${t("run.remaining", { count: remaining(key) })}</span>
        <button type="button" class="icon-button" data-action="record" data-value="${key}" aria-label="${t("run.recordA11y", { part: part.name })}" title="${t("purchase.record")}">${icon("receipt")}</button>
      </div></div>`;
  }).join("")}</div>`;
}

function runView() {
  const all = Object.keys(parts).filter(key => remaining(key) > 0);
  const filtered = all.filter(key => {
    if (state.filter === "all") return true;
    if (state.filter === "stop") return parts[key].shop === state.stop;
    return parts[key].kind === state.filter;
  });
  const activity = `<button type="button" class="icon-button" aria-label="${t("activity.recent")}" data-action="view" data-value="activity">${icon("activity")}</button>`;
  const option = (value, label) => `<option value="${value}" ${state.filter === value ? "selected" : ""}>${label}</option>`;
  return `${title(t("run.title"), t("run.projects"), activity)}
    ${state.offline ? `<div class="run-status">${syncNote()}</div>` : ""}
    <button type="button" class="run-card" data-action="view" data-value="expedition">
      <span><span class="eyebrow">${state.stop < stops.length ? t("run.nextStop") : t("expedition.title")}</span><strong>${esc(currentStopName())}</strong></span>
      ${icon("arrow")}
    </button>
    <div class="section-heading"><h3>${t("run.buy")}</h3>
      <select class="list-scope" id="list-scope" aria-label="${t("run.filter.label")}">
        ${option("all", t("run.filter.all"))}${option("stop", t("run.filter.stop"))}
        <optgroup label="${t("run.categories")}">${option("mechanical", t("run.filter.mechanical"))}${option("electronics", t("run.filter.electronics"))}</optgroup>
      </select>
    </div>
    ${partList(filtered)}`;
}

function partView() {
  const key = state.selected;
  const part = parts[key];
  return `${back("run", t("run.title"))}${title(part.name, part.spec)}
    <div class="detail-serial">${icon(part.icon)}</div>
    <div class="panel">
      <div class="labelled"><span>${t("part.required")}</span><strong>${t("units.each", { quantity: required(key) })}</strong></div>
      <div class="labelled"><span>${t("part.recorded")}</span><strong>${t("units.each", { quantity: purchased(key) })}</strong></div>
      <div class="labelled"><span>${t("run.buy")}</span><strong>${t("units.each", { quantity: remaining(key) })}</strong></div>
      <div class="labelled"><span>${t("part.demand")}</span><strong>${demandBreakdown(key)}</strong></div>
    </div>
    <div class="panel action-row">${button(t("purchase.record"), "record", "primary", key)}${button(t("agent.ask"), "ask", "secondary", key)}</div>`;
}

function purchaseView() {
  const key = state.selected;
  return `${back(state.purchaseReturn, t("common.cancel"))}${title(t("purchase.record"), parts[key].name)}
    <form id="purchase-form" class="panel">
      <div class="field"><label for="quantity">${t("purchase.quantity")}</label>
        <div class="stepper">
          ${button("−", "step", "secondary", "-1", `aria-label="${t("purchase.decrease")}"`)}
          <input id="quantity" name="quantity" type="number" min="1" max="999" step="1" value="${esc(state.quantity)}" required>
          ${button("+", "step", "secondary", "1", `aria-label="${t("purchase.increase")}"`)}
        </div>
      </div>
      <label class="field">${t("purchase.shop")}
        <select id="purchase-shop" name="shop">${stops.map((stop, index) => `<option value="${index}" ${String(index) === state.shop ? "selected" : ""}>${stop.name}</option>`).join("")}</select>
      </label>
      <label class="field">${t("purchase.price")}
        <input id="price" name="price" type="number" min="0" max="999999" step=".01" inputmode="decimal" value="${esc(state.price)}" placeholder="${t("purchase.amount")}">
      </label>
      ${key === "bearing" ? `<div class="labelled"><span>${t("purchase.allocate")}</span><strong id="purchase-allocation">${esc(allocationCopy(state.quantity))}</strong></div>` : ""}
      <p>${t("purchase.before", { count: remaining(key) })}</p>
      <button type="submit" class="btn primary full">${icon("check")}${t("purchase.save")}</button>
      ${state.offline ? badge(t("purchase.queued"), "offline", "warn") : ""}
    </form>`;
}

const sampleAttachment = `<span class="attachment">
  <svg class="sample-photo" viewBox="0 0 80 58" role="img" aria-label="${t("agent.sampleAttachment")}">
    <rect width="80" height="58" fill="#dcd1bf"/>
    <path d="M0 49 80 24v34H0z" fill="#c4b6a2"/>
    <g transform="rotate(-18 39 29)">
      <ellipse cx="42" cy="34" rx="27" ry="18" fill="#292823" opacity=".28"/>
      <ellipse cx="39" cy="30" rx="24" ry="18" fill="#5c605e"/>
      <ellipse cx="39" cy="26" rx="24" ry="17" fill="#a5a69e" stroke="#e3e4df" stroke-width="1.4"/>
      <ellipse cx="39" cy="26" rx="18" ry="13" fill="#737872" stroke="#454a46"/>
      <ellipse cx="39" cy="26" rx="10" ry="7.5" fill="#454a46" stroke="#cfd0c9" stroke-width="2.5"/>
      <text x="39" y="21" text-anchor="middle" font-family="monospace" font-size="4.5" fill="#f3f2e7">608-ZZ</text>
    </g>
  </svg>sample-bearing.jpg</span>`;

function chatView() {
  const isBearing = state.context === "bearing";
  const currentMessages = state.messages.filter(message => message.project === state.project && message.context === state.context);
  const delivered = currentMessages.some(message => !message.pending);
  const showQuestion = isBearing && delivered && !state.fieldAnswer;
  const pending = currentMessages.length - currentMessages.filter(message => !message.pending).length;
  const proposalStatus = { proposed: t("review.summary"), applied: t("review.applied"), declined: t("review.kept"), remote: t("review.waiting") };
  return `${title(t("agent.title"), t("agent.subtitle"))}
    ${state.offline ? badge(t("agent.offline"), "offline", "warn") : badge(t("agent.connected"), "signal")}
    <div class="panel">
      <label class="field">${t("agent.projectThread")}
        <select id="chat-project"><option ${state.project === "Robot V2" ? "selected" : ""}>Robot V2</option><option ${state.project === "CNC Prototype" ? "selected" : ""}>CNC Prototype</option></select>
      </label>
      <p>${t("agent.context", { part: parts[state.context].name })}</p>
    </div>
    <div class="conversation" aria-label="${t("agent.conversation")}">
      ${currentMessages.map(message => `<div class="bubble you"><strong>${t("agent.you")}</strong><span>${esc(message.text)}</span>
        ${message.photo ? sampleAttachment : ""}
        ${message.pending ? `<span class="queue">${t("agent.queued")}</span>` : ""}
      </div>`).join("")}
      ${delivered ? `<div class="bubble codex"><strong>${t("agent.sender", { project: state.project })}</strong><span>${isBearing
        ? t("agent.sampleQuestion")
        : t("agent.sampleAskForData")}</span></div>` : ""}
      ${showQuestion ? `<div class="choices">${button(t("agent.answer.indoor"), "answer", "secondary", t("agent.answer.indoor"))}${button(t("agent.answer.outdoor"), "answer", "secondary", t("agent.answer.outdoor"))}</div>` : ""}
      ${isBearing && delivered && state.fieldAnswer ? `<div class="bubble codex"><strong>${t("agent.sender", { project: state.project })}</strong><span>${t("agent.sampleChecked")}</span></div>` : ""}
    </div>
    <form id="chat-form" class="composer">
      <button type="button" class="icon-button" data-action="attach" aria-pressed="${state.attached}" aria-label="${state.attached ? t("agent.removePhoto") : t("agent.attachPhoto")}">${icon("photo")}</button>
      <textarea id="message" name="message" placeholder="${t("agent.placeholder", { project: state.project })}" aria-label="${t("agent.message")}">${esc(state.messageDraft)}</textarea>
      <button type="submit" class="btn primary">${state.offline ? t("agent.queue") : t("agent.send")}</button>
    </form>
    ${state.attached ? sampleAttachment : ""}
    ${pending ? `<p class="queue">${t("agent.pending", { count: pending })}</p>` : ""}
    <div class="panel">
      <h3>${t("agent.proposal")}</h3>
      <p>Robot V2 · ${proposalStatus[state.revision]}</p>
      ${button(t("review.preview"), "review-from-chat", "secondary")}
    </div>`;
}

function reviewView() {
  let action = "";
  if (state.revision === "proposed") {
    action = `<div class="action-row">${button(t("review.apply"), "apply", "primary", "", state.offline ? "disabled" : "")}
      ${button(t("review.decline"), "decline", "secondary", "", state.offline ? "disabled" : "")}</div>`;
  } else if (state.revision === "declined") {
    action = badge(t("review.kept"), "check");
  } else if (state.revision === "remote") {
    action = badge(t("review.refresh"), "offline", "warn");
  } else {
    action = badge(t("review.appliedRobot"), "check");
  }
  return `${back(state.proposalReturn, state.proposalReturn === "activity" ? t("activity.title") : t("agent.title"))}
    ${title(t("review.title"), "Robot V2 · Drivetrain")}
    <div class="panel">
      <h3>608-2RS sealed bearing</h3>
      <div class="diff"><div><span class="eyebrow">${t("review.current")}</span><b>3</b><span>${t("common.each")}</span></div>
        <div><span class="eyebrow">${t("review.proposed")}</span><b>5</b><span>${t("common.each")}</span></div></div>
      <p>${t("review.reason")}</p>
      <p>${t("review.source")}</p>
      ${state.revision === "proposed" && state.offline ? badge(t("review.reconnect"), "offline", "warn") : ""}
      ${action}
    </div>`;
}

const route = `<figure class="map">
  <svg viewBox="0 0 360 126" role="img" aria-label="${t("expedition.routeA11y")}">
    <rect width="360" height="126" fill="var(--map-land)"/>
    <path d="M240 0h120v126H155c16-10 28-19 37-34 11-20 25-44 48-92z" fill="var(--map-water)"/>
    <path d="M-8 83 89 52l64 5 53-11M21-8l28 42 9 37 22 59M110-8 103 27l11 29-17 79M0 108l62-11 64 5 49 5m-31-112-4 48 23 26 22 15M0 29l49 4 51-8 41 19 73-17" fill="none" stroke="var(--map-road)" stroke-width="6"/>
    <path d="M47 78 82 65l37 8 43-32 31 10" fill="none" stroke="var(--accent)" stroke-width="3.4" stroke-linecap="round" stroke-linejoin="round" stroke-dasharray="5 5"/>
    <circle cx="47" cy="78" r="11" fill="var(--accent)" stroke="var(--map-road)" stroke-width="2"/>
    <circle cx="193" cy="51" r="11" fill="var(--accent)" stroke="var(--map-road)" stroke-width="2"/>
    <g fill="var(--on-accent)" text-anchor="middle" font-family="system-ui,sans-serif" font-weight="750" font-size="11"><text x="47" y="82">1</text><text x="193" y="55">2</text></g>
    <text x="241" y="84" fill="var(--map-label)" font-family="system-ui,sans-serif" font-size="13" font-weight="650">Golden Horn</text>
  </svg><figcaption>${t("expedition.caption")}</figcaption></figure>`;

function expeditionView() {
  return `${back("run", t("run.title"))}${title(t("expedition.title"), "Karaköy hardware run")}${route}
    <div class="panel">
      ${stops.map((stop, index) => {
        const count = Object.keys(parts).filter(key => parts[key].shop === index && remaining(key) > 0).length;
        return `<div class="stop"><span class="stop-num">${index < state.stop ? icon("check") : index + 1}</span>
          <div><h3>${stop.name}</h3><p>${index < state.stop ? t("expedition.visited") : (count === 1 ? t("expedition.parts.one", { area: stop.area, count }) : t("expedition.parts.other", { area: stop.area, count }))}</p></div></div>`;
      }).join("")}
    </div>
    ${state.stop < stops.length ? `<div class="panel">
      <h3>${t("expedition.navigate", { number: state.stop + 1 })}</h3><p>${esc(currentStopName())}</p>
      <div class="action-row">${button("Apple Maps", "navigate", "primary", "Apple Maps")}${button("Google Maps", "navigate", "secondary", "Google Maps")}</div>
      ${button(t("expedition.markVisited"), "visit", "secondary")}
    </div>` : ""}
    <div class="panel">${toggle(t("expedition.reminder"), "reminder", state.reminder)}
      <p>${t("expedition.reminderDescription")}</p></div>`;
}

function projectsView() {
  return `${title(t("projects.title"), t("projects.subtitle"))}
    <div class="panel"><h3>Robot V2</h3><p>${t("projects.drivetrain", { count: state.revision === "applied" ? 5 : 3 })}</p>
      ${button(t("projects.bearings"), "part", "secondary", "bearing")}
      ${button(t("projects.robotAgent"), "project-chat", "secondary", "Robot V2")}</div>
    <div class="panel"><h3>CNC Prototype</h3><p>${t("projects.spindle")}</p>
      ${button(t("projects.cncAgent"), "project-chat", "secondary", "CNC Prototype")}</div>`;
}

function settingsView() {
  return `${title(t("settings.title"), t("settings.subtitle"))}
    <div class="panel"><h3>${t("settings.sync")}</h3>${syncNote()}<p>${t("settings.paired")}</p>
      ${toggle(t("lab.offline"), "offline", state.offline)}</div>
    <div class="panel"><h3>${t("settings.reminders")}</h3>${toggle(t("expedition.reminder"), "reminder", state.reminder)}
      <p>${t("settings.reminderDescription")}</p></div>`;
}

function activityView() {
  const receipts = [...state.receipts].reverse();
  return `${back("run", t("run.title"))}${title(t("activity.title"), t("activity.subtitle"))}
    ${state.revision === "applied" ? `<div class="panel"><h3>${t("activity.added")}</h3><p>${t("activity.applied")}</p>${button(t("activity.viewChange"), "review-from-activity")}</div>` : ""}
    ${receipts.map(receipt => `<div class="panel"><h3>${number.format(receipt.quantity)} × ${parts[receipt.key].name}</h3>
      <p>${stops[receipt.shop].name}${receipt.price === "" ? "" : ` · ${tryPrice.format(receipt.price)}`}</p>
      ${receipt.pending ? badge(t("activity.pending"), "offline", "warn") : badge(t("activity.synced"), "check")}
      ${receipt.pending ? button(t("activity.undo"), "undo", "secondary", receipt.id) : ""}</div>`).join("")}
    ${receipts.length === 0 && state.revision !== "applied" ? `<p class="empty">${t("activity.empty")}</p>` : ""}`;
}

const views = {
  run: runView, part: partView, purchase: purchaseView, chat: chatView, review: reviewView,
  expedition: expeditionView, projects: projectsView, settings: settingsView, activity: activityView
};

function render(focus = false) {
  const control = document.activeElement;
  const action = control?.dataset.action;
  const value = control?.dataset.value ?? "";
  const activeTab = ["projects", "settings", "chat"].includes(state.view) ? state.view :
    state.view === "review" && state.proposalReturn === "chat" ? "chat" : "run";
  const scene = state.view === "part" || state.view === "activity" ? "run" : state.view;
  byId("scenes").innerHTML = scenes.map(([name, glyph, label]) =>
    `<button type="button" class="scene" data-action="scene" data-value="${name}" aria-pressed="${scene === name}">${icon(glyph)}${label}${icon("arrow")}</button>`
  ).join("");
  byId("tabs").innerHTML = tabs.map(([name, glyph, label]) =>
    `<button type="button" class="tab" data-action="view" data-value="${name}" ${activeTab === name ? 'aria-current="page"' : ""}>${icon(glyph)}${label}</button>`
  ).join("");
  byId("phone-signal").innerHTML = `${icon(state.offline ? "offline" : "signal")}<span>${state.offline ? t("sync.offline") : "5G"}</span>`;
  screen.innerHTML = views[state.view]();
  const count = purchased("bearing");
  byId("lab").innerHTML = `${toggle(t("lab.offline"), "offline", state.offline)}
    ${button(state.revision === "remote" ? t("lab.changePending") : t("lab.simulate"), "simulate", "secondary full", "", state.revision === "proposed" ? "" : "disabled")}
    <div class="result" role="status"><b>${t("lab.totals", { required: required("bearing"), bought: count, remaining: remaining("bearing") })}</b>
      <span>${state.revision === "remote" ? t("lab.cached") : t("lab.legend")}</span></div>`;
  if (focus) {
    scrollPanel.scrollTop = 0;
    screen.querySelector("h2").focus({ preventScroll: true });
  } else if (control?.id && document.getElementById(control.id)) {
    document.getElementById(control.id).focus({ preventScroll: true });
  } else if (action) {
    const parentId = control.closest("#scenes, #tabs, #lab, #screen")?.id;
    const root = parentId ? byId(parentId) : document;
    const replacement = [...root.querySelectorAll("[data-action]")].find(candidate =>
      candidate.dataset.action === action && (candidate.dataset.value ?? "") === value && !candidate.disabled);
    replacement?.focus({ preventScroll: true });
  }
}

function notify(message, receiptId) {
  clearTimeout(toastTimer);
  toast.innerHTML = `<span>${esc(message)}</span>${receiptId ? `<button type="button" data-action="undo" data-value="${receiptId}">${t("common.undo")}</button>` :
    `<button type="button" data-action="dismiss">${t("common.dismiss")}</button>`}`;
  toast.hidden = false;
  toastTimer = setTimeout(() => {
    if (!toast.contains(document.activeElement)) toast.hidden = true;
  }, 5500);
}

function go(view) {
  state.view = view;
  toast.hidden = true;
  render(true);
}

function startPurchase(key, origin) {
  state.selected = key;
  state.purchaseReturn = origin;
  state.quantity = Math.max(1, remaining(key));
  state.price = "";
  state.shop = String(parts[key].shop);
  go("purchase");
}

function openAgent(key, project) {
  state.context = key;
  state.project = project;
  state.fieldAnswer = "";
  state.messageDraft = "";
  state.attached = false;
  go("chat");
}

function changeNetwork() {
  state.offline = !state.offline;
  if (!state.offline) {
    state.receipts.forEach(receipt => { receipt.pending = false; });
    state.messages.forEach(message => { message.pending = false; });
    if (state.revision === "remote") state.revision = "applied";
  }
  render();
  notify(state.offline ? copy("lab.phoneOffline") : copy("sync.reconnected"));
}

function recordPurchase(form) {
  const data = new FormData(form);
  const quantity = Number(data.get("quantity"));
  const price = data.get("price");
  const receipt = {
    id: state.nextReceipt++, key: state.selected, quantity, shop: Number(data.get("shop")),
    price, pending: state.offline,
    allocation: state.selected === "bearing" ? bearingAllocation(quantity) : null
  };
  state.receipts.push(receipt);
  go("run");
  notify(state.offline ? copy("purchase.savedLocally") : copy("purchase.saved"), state.offline ? receipt.id : undefined);
}

function sendMessage(form) {
  const text = new FormData(form).get("message").trim();
  if (!text && !state.attached) {
    byId("message").focus();
    return;
  }
  state.messages.push({ text: text || copy("agent.samplePhotoQuestion"), photo: state.attached,
    pending: state.offline, project: state.project, context: state.context });
  state.attached = false;
  state.messageDraft = "";
  render();
  scrollPanel.scrollTop = scrollPanel.scrollHeight;
  byId("message").focus({ preventScroll: true });
}

const actions = {
  reset() { state = initial(); go("run"); },
  view: go,
  scene(view) {
    if (view === "purchase") {
      startPurchase("bearing", "run");
    } else if (view === "chat") {
      openAgent("bearing", state.project);
      state.messageDraft = copy("agent.sampleDraft");
      state.attached = true;
      render();
    } else if (view === "review") {
      state.proposalReturn = "chat";
      go("review");
    } else {
      go(view);
    }
  },
  part(key) { state.selected = key; go("part"); },
  record(key) { startPurchase(key, state.view); },
  step(delta) {
    const input = byId("quantity");
    const quantity = Math.min(999, Math.max(1, (input.valueAsNumber || 0) + Number(delta)));
    input.value = quantity;
    input.dispatchEvent(new Event("input", { bubbles: true }));
  },
  ask(key) { openAgent(key, key === "connector" ? "CNC Prototype" : "Robot V2"); },
  "project-chat"(project) { openAgent("bearing", project); },
  attach() { state.attached = !state.attached; render(); },
  answer(value) {
    state.fieldAnswer = value;
    state.messages.push({ text: value, photo: false, pending: state.offline, project: state.project, context: state.context });
    render();
  },
  "review-from-chat"() { state.proposalReturn = "chat"; go("review"); },
  "review-from-activity"() { state.proposalReturn = "activity"; go("review"); },
  apply() { state.revision = "applied"; go("run"); notify(copy("review.addedRobot")); },
  decline() { state.revision = "declined"; render(); },
  offline: changeNetwork,
  simulate() {
    state.revision = state.offline ? "remote" : "applied";
    render();
    notify(state.offline ? copy("lab.changedOffline") : copy("lab.changedOnline"));
  },
  undo(id) {
    state.receipts = state.receipts.filter(receipt => receipt.id !== Number(id) || !receipt.pending);
    render();
    notify(copy("purchase.undone"));
  },
  navigate(provider) { notify(copy("expedition.handoffPreview", { provider, stop: currentStopName() })); },
  visit() { state.stop += 1; render(); },
  reminder() {
    state.reminder = !state.reminder;
    render();
    notify(state.reminder ? copy("expedition.reminderEnabled") : copy("expedition.reminderDisabled"));
  },
  dismiss() { toast.hidden = true; screen.querySelector("h2").focus({ preventScroll: true }); }
};

document.addEventListener("click", event => {
  const target = event.target.closest("button[data-action]");
  if (target) actions[target.dataset.action](target.dataset.value);
});
document.addEventListener("submit", event => {
  event.preventDefault();
  if (event.target.id === "purchase-form") recordPurchase(event.target);
  if (event.target.id === "chat-form") sendMessage(event.target);
});
document.addEventListener("input", event => {
  const { id, value } = event.target;
  if (id === "message") state.messageDraft = value;
  if (id === "quantity") {
    state.quantity = value;
    const allocation = byId("purchase-allocation");
    if (allocation) allocation.textContent = allocationCopy(event.target.valueAsNumber);
  }
  if (id === "price") state.price = value;
  if (id === "purchase-shop") state.shop = value;
});
document.addEventListener("change", event => {
  if (event.target.id === "list-scope") {
    state.filter = event.target.value;
    render();
  }
  if (event.target.id === "chat-project") {
    state.project = event.target.value;
    state.fieldAnswer = "";
    render();
  }
});

render();
