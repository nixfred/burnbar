// Regression and Law 17 layout-budget suite for BurnPanel.qml, README.md, and
// SECURITY.md. Extracts pure helpers from BurnPanel.qml into node:vm where
// behaviour is tested, and checks the QML structure and exact pixel math for
// single-row card layouts across 1600x1000 logical and 1920x1080 screens.
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const assert = require("node:assert/strict");
const test = require("node:test");

const repo = path.join(__dirname, "..");
const qml = fs.readFileSync(path.join(repo, "BurnPanel.qml"), "utf8");
const readme = fs.readFileSync(path.join(repo, "README.md"), "utf8");
const security = fs.readFileSync(path.join(repo, "SECURITY.md"), "utf8");

function extractFunction(src, name) {
  const start = src.indexOf("function " + name + "(");
  assert.ok(start >= 0, "expected function " + name + " in BurnPanel.qml");
  let depth = 0;
  const open = src.indexOf("{", start);
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") {
      depth--;
      if (depth === 0) return src.slice(start, i + 1);
    }
  }
  throw new Error("unbalanced braces in " + name);
}

function extractBlock(src, anchor) {
  const idx = src.indexOf(anchor);
  assert.ok(idx >= 0, "expected anchor: " + anchor);
  // If `{` sits on the same line after the anchor (e.g. `component Foo: Item {`),
  // open there; otherwise walk back to the enclosing `{` (e.g. `id: foo`).
  const nl = src.indexOf("\n", idx);
  const sameLineOpen = src.indexOf("{", idx);
  const open = (sameLineOpen >= 0 && (nl < 0 || sameLineOpen < nl))
    ? sameLineOpen
    : src.lastIndexOf("{", idx);
  assert.ok(open >= 0, "expected opening brace for " + anchor);
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}") {
      depth--;
      if (depth === 0) return src.slice(open, i + 1);
    }
  }
  throw new Error("unbalanced block at " + anchor);
}

// ── PNL-1 & PNL-2: Law 17 density, fitCheck, single row, and pixel height math ─

test("PNL-1: localCard responds to panel.tight() across margins, spacing, tiles, traces, and resident list", () => {
  const statTile = extractBlock(qml, "component StatTile:");
  assert.match(statTile, /implicitHeight:\s*Style\.space\(panel\.compactCards\s*\?\s*44\s*:\s*panel\.tight\(66,\s*56,\s*48\)\)/);
  assert.match(statTile, /anchors\.margins:\s*Style\.space\(panel\.tight\(8,\s*6,\s*4\)\)/);

  const trace = extractBlock(qml, "component Trace:");
  assert.match(trace, /implicitHeight:\s*Style\.space\(panel\.tight\(26,\s*20,\s*16\)\)/);

  assert.match(qml, /readonly property int maxRows:\s*panel\.tight\(6,\s*3,\s*2\)/);

  const cardBody = extractBlock(qml, "component CardBody:");
  assert.match(cardBody, /readonly property int inset:.*panel\.tight\(13, 11, 10\)/);
  assert.match(cardBody, /spacing:\s*Style\.space\(panel\.compactCards\s*\?\s*3\s*:\s*panel\.tight\(8,\s*6,\s*4\)\)/);
  assert.match(cardBody, /clip:\s*true/);
  const localBody = extractBlock(qml, "id: localBody");
  assert.match(localBody, /id:\s*residentScroll/);
  assert.match(localBody, /flickableDirection:\s*Flickable\.VerticalFlick/);
  assert.match(localBody, /boundsBehavior:\s*Flickable\.StopAtBounds/);
});

test("PNL-1: fitCheck clamps room to Style.space(960) and advances squeeze directly past density", () => {
  const fitCheck = extractBlock(qml, "id: fitCheck");
  assert.match(fitCheck, /Math\.min\(kpanel\.availableCardHeight - kpanel\.verticalContentInset,\s*Style\.space\(960\)\)/);
  assert.match(fitCheck, /panel\.squeeze = Math\.min\(2,\s*panel\.density \+ 1\)/);
  assert.match(fitCheck, /panel\.density >= 2/);

  // Behavioral simulation of the exact fitCheck transition.
  function runFitCheck({ availableCardHeight, verticalContentInset, contentHeight, squeeze = 0 }) {
    const roomUnits = availableCardHeight > 0 ? (availableCardHeight - verticalContentInset) : 9999;
    let density = Math.max(roomUnits >= 960 ? 0 : roomUnits >= 830 ? 1 : 2, squeeze);
    if (density >= 2) return { squeeze, density, stepped: false };
    const room = Math.min(availableCardHeight - verticalContentInset, 960);
    if (room > 0 && contentHeight > room) {
      squeeze = Math.min(2, density + 1);
      density = Math.max(roomUnits >= 960 ? 0 : roomUnits >= 830 ? 1 : 2, squeeze);
      return { squeeze, density, stepped: true };
    }
    return { squeeze, density, stepped: false };
  }

  // On a tall 1440p monitor (available 1300px), content at 1010px still exceeds
  // the 960px kpanel cap and MUST trigger tightening in a single step.
  const tall = runFitCheck({ availableCardHeight: 1360, verticalContentInset: 60, contentHeight: 1010 });
  assert.equal(tall.stepped, true);
  assert.equal(tall.squeeze, 1);
  assert.equal(tall.density, 1);

  // On a 1600x1000 screen starting at density=1 (squeeze=0), a single tick must
  // jump squeeze directly to 2 (no wasted 0->1 no-op cycle).
  const mid = runFitCheck({ availableCardHeight: 960, verticalContentInset: 60, contentHeight: 930 });
  assert.equal(mid.stepped, true);
  assert.equal(mid.squeeze, 2);
  assert.equal(mid.density, 2);
});

test("PNL-2: one row shares the fitted width across all visible cards", () => {
  assert.match(qml, /RowLayout \{\s*id: cards\s+Layout\.fillWidth: true/);
  assert.doesNotMatch(qml, /cardsWrapped|cardColumns|targetColumns/);
  const row = extractBlock(qml, "id: cards");
  assert.match(row, /Layout\.fillHeight: true\s+Layout\.minimumHeight: 0/);
  assert.match(extractBlock(qml, "id: content"), /height: Math\.min\(implicitHeight, parent\.height\)/);
  assert.match(row, /model: panel\.widget\.laneOrder\.concat\(\["hex"\]\)/);
  assert.match(row, /id: localCard\s+visible: panel\.showLocal/);
  for (const anchor of ["component SubCard:", "id: localCard"]) {
    const card = extractBlock(qml, anchor);
    assert.match(card, /Layout\.fillWidth: visible/);
    assert.match(card, /Layout\.preferredWidth: visible \? 1 : 0/);
    assert.match(card, /Layout\.minimumWidth: 0/);
    assert.match(card, /CardBody \{/);
  }
  assert.match(qml, /ColumnLayout \{\s*id: budgetGrid/);
  assert.match(qml, /ColumnLayout \{\s*id: burnGrid/);
  assert.match(qml, /readonly property int density:\s*compactCards \? 2 :/);

  // Evaluate the actual width and fit expressions. A column count derived
  // from the fitted width would create a binding loop on open.
  const body = extractBlock(qml, "component CardBody:");
  function binding(src, name) {
    const found = src.match(new RegExp("\\b" + name + ": ([^\\n]+)"));
    assert.ok(found, "missing binding " + name);
    return new vm.Script(found[1]);
  }
  const panelWidth = binding(qml, "panelWidth");
  const gap = binding(row, "spacing");
  const inset = binding(body, "inset");
  const innerWidth = binding(body, "innerWidth");
  const width = binding(body, "width");
  const scale = binding(body, "scale");
  for (const [screen, font, edge] of [[1600,16,54], [1920,19,60], [3840,12,44]]) {
    const ctx = vm.createContext({Style: {space: n => Math.round(n * font / 12)},
      panel: {tight: (a,b,c) => c}, parent: {}, innerHeight: 700, implicitHeight: 540});
    for (let n = 1; n <= 9; n++) {
      ctx.cardCount = n;
      const requested = panelWidth.runInContext(ctx);
      assert.ok(requested >= ctx.Style.space(396 * n), "each lane gets a full share before fitting");
      const room = Math.min(screen, requested) - edge;
      const gaps = (n - 1) * gap.runInContext(ctx);
      ctx.parent.width = Math.floor((room - gaps) / n);
      ctx.inset = inset.runInContext(ctx);
      ctx.innerWidth = innerWidth.runInContext(ctx);
      ctx.width = width.runInContext(ctx);
      const factor = scale.runInContext(ctx);
      assert.ok(factor > 0 && factor <= 1);
      if (n <= 5) assert.equal(factor, 1, "five cards need no scaling");
      assert.ok(Math.abs(ctx.width * factor + 2 * ctx.inset - ctx.parent.width) < 0.01);
    }
  }

  // Responsive BY MODEL / BY CLIENT label width.
  const responsiveMatches = qml.match(/Layout\.preferredWidth:\s*Math\.min\(Style\.space\(92\),\s*Math\.max\(Style\.space\(56\),\s*card\.width \* 0\.32\)\)/g) || [];
  assert.equal(responsiveMatches.length, 2, "both BY MODEL and BY CLIENT should use responsive label width");

  // standing headline Text has elide + Layout.minimumWidth: 0.
  const standingBlock = extractBlock(qml, "id: standing");
  assert.match(standingBlock, /elide:\s*Text\.ElideRight/);
  assert.match(standingBlock, /Layout\.minimumWidth:\s*0/);

  // localCard buttons have Layout.minimumWidth: 0 and clip: true.
  const localCardBlock = extractBlock(qml, "id: localCard");
  assert.match(localCardBlock, /Load & keep warm[\s\S]*Layout\.minimumWidth:\s*0/);
  assert.match(localCardBlock, /text:\s*"Unload"[\s\S]*Layout\.minimumWidth:\s*0/);

  // clip: true lives on body and localBody, NOT on outer SubCard / localCard (preserves CardGlow at z: -1).
  const subCardOuter = qml.slice(qml.indexOf("component SubCard:"), qml.indexOf("id: body"));
  assert.ok(!/\bclip:\s*true\b/.test(subCardOuter), "SubCard outer Rectangle must not clip CardGlow");
  const localCardOuter = qml.slice(qml.indexOf("id: localCard"), qml.indexOf("id: localBody"));
  assert.ok(!/\bclip:\s*true\b/.test(localCardOuter), "localCard outer Rectangle must not clip CardGlow");
  assert.match(body, /\bclip:\s*true\b/);
});

test("Law 17 pixel-height budget: regular and compact rows fit inside 1600x1000 logical and 1920x1080 without clipping", () => {
  // Parse the exact height parameters declared in BurnPanel.qml so any future
  // drift in QML sizes fails this test automatically.
  const tight = (d, a, b, c) => (d === 0 ? a : d === 1 ? b : c);

  const burndownM = qml.match(/component Burndown:[\s\S]*?implicitHeight:\s*Style\.space\(panel\.compactCards \? (\d+) : panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\)/);
  const burnBarsM = qml.match(/component BurnBars:[\s\S]*?implicitHeight:\s*Style\.space\(panel\.compactCards \? (\d+) : panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\)/);
  const statTileM = qml.match(/component StatTile:[\s\S]*?implicitHeight:\s*Style\.space\(panel\.compactCards \? (\d+) : panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\)/);
  const traceM = qml.match(/component Trace:[\s\S]*?implicitHeight:\s*Style\.space\(panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\)/);
  const standingM = qml.match(/id: standing[\s\S]*?implicitHeight:\s*Style\.space\(panel\.compactCards \? (\d+) : panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\)/);
  const guideM = qml.match(/id: guideBar[\s\S]*?implicitHeight:\s*visible \? Style\.space\(panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)\) : 0/);
  const maxRowsM = qml.match(/readonly property int maxRows:\s*panel\.tight\((\d+),\s*(\d+),\s*(\d+)\)/);
  const windowsCapM = qml.match(/id: windowsScroll[\s\S]*?Style\.space\((\d+)\)/);
  const modelsCapM = qml.match(/id: modelsScroll[\s\S]*?Style\.space\((\d+)\)/);
  const residentCapM = qml.match(/id: residentScroll[\s\S]*?panel\.compactCards \? (\d+) : panel\.maxRows \* (\d+)/);

  assert.ok(burndownM && burnBarsM && statTileM && traceM && standingM && guideM && maxRowsM && windowsCapM && modelsCapM && residentCapM);

  const num = (m, i) => Number(m[i]);

  function chromeHeight(density) {
    const contentSpacing = tight(density, 10, 7, 5);
    const hero = 56;
    const guide = tight(density, num(guideM, 1), num(guideM, 2), num(guideM, 3));
    const sep = 2;
    const footer = 16;
    const about = density === 0 ? 16 : 0;
    const gaps = (density === 0 ? 5 : 4) * contentSpacing;
    return hero + guide + sep + footer + about + gaps;
  }

  function localCardHeight(density, compact) {
    const marginY = 2 * tight(density, 13, 11, 10);
    const sp = compact ? 3 : tight(density, 8, 6, 4);
    const header = 28;
    const tokensBlock = 18 + 5 + (compact ? 26 : 30) + 2 * sp;
    const tileH = compact ? num(statTileM, 1) : tight(density, num(statTileM, 2), num(statTileM, 3), num(statTileM, 4));
    const tileRows = 3;
    const tileGap = tight(density, 6, 5, 4);
    const tilesH = tileRows * tileH + (tileRows - 1) * tileGap;
    const traceH = 14 + (density >= 2 ? 2 : 3) + tight(density, num(traceM, 1), num(traceM, 2), num(traceM, 3));
    const tracesH = 2 * traceH + sp;
    const maxR = tight(density, num(maxRowsM, 1), num(maxRowsM, 2), num(maxRowsM, 3));
    // Bounded resident list box (even with 12 loaded models, never exceeds cap).
    const residentCap = compact ? num(residentCapM, 1) : maxR * num(residentCapM, 2);
    const residentBlock = 18 + sp + residentCap;
    const controlBlock = 18 + sp + (compact ? 30 : 44) + sp + 32;
    const note = 15;
    const topLevelGaps = 7 * sp;
    return marginY + header + tokensBlock + tilesH + tracesH + residentBlock + controlBlock + note + topLevelGaps;
  }

  function worstSubCardHeight(density, compact, { hot5h = true, windows = 3 } = {}) {
    const marginY = 2 * tight(density, 13, 11, 10);
    const sp = compact ? 3 : tight(density, 8, 6, 4);
    const header = 20;
    const accountLine = 15 + sp;
    const standing = compact ? num(standingM, 1) : tight(density, num(standingM, 2), num(standingM, 3), num(standingM, 4));
    const shortWin = hot5h ? standing + sp : 0;
    const hero = compact ? 28 : 34;

    const bdH = compact ? num(burndownM, 1) : tight(density, num(burndownM, 2), num(burndownM, 3), num(burndownM, 4));
    const burndownCol = 14 + 2 + bdH + 2 + (compact ? 28 : 32);
    const winRaw = windows * 25 + Math.max(0, windows - 1) * (compact ? 3 : tight(density, 6, 4, 3));
    const winBox = compact ? Math.min(winRaw, num(windowsCapM, 1)) : winRaw;
    const windowsCol = winBox;
    const budgetGrid = burndownCol + sp + windowsCol;

    const bbH = compact ? num(burnBarsM, 1) : tight(density, num(burnBarsM, 2), num(burnBarsM, 3), num(burnBarsM, 4));
    const burnCol = 14 + 2 + 26 + 2 + bbH;
    const mixCol = 14 + 2 + (compact ? 6 : 8) + 2 + 14;
    const burnGrid = burnCol + sp + mixCol;

    const modelsBox = compact ? num(modelsCapM, 1) : 4 * 18 + 3 * tight(density, 4, 3, 2);
    const modelsBlock = 14 + sp + modelsBox;
    const footer = compact ? 28 : 14;
    const today = 16 + sp;
    const topLevelGaps = 6 * sp + today;
    return marginY + header + accountLine + standing + shortWin + hero + budgetGrid + burnGrid + modelsBlock + footer + topLevelGaps;
  }

  const USABLE_1600x1000 = 900; // 2560x1600 @ 1.6x = 1600x1000 logical minus bar & inset
  const USABLE_1080P_CAP = 960; // Style.space(960) kpanel cap

  // 1-row mode on 1600x1000 (density 1 & 2) with 12 loaded models in localCard.
  assert.ok(
    chromeHeight(1) + localCardHeight(1, false) <= USABLE_1600x1000,
    "1-row localCard at density=1 must fit 1600x1000: got " + (chromeHeight(1) + localCardHeight(1, false))
  );
  assert.ok(
    chromeHeight(2) + localCardHeight(2, false) <= USABLE_1600x1000,
    "1-row localCard at density=2 must fit 1600x1000: got " + (chromeHeight(2) + localCardHeight(2, false))
  );
  assert.ok(
    chromeHeight(2) + worstSubCardHeight(2, false) <= USABLE_1600x1000,
    "1-row worst SubCard at density=2 must fit 1600x1000: got " + (chromeHeight(2) + worstSubCardHeight(2, false))
  );

  // One row only needs the tallest card, even with all eight enabled.
  const compactRow = Math.max(worstSubCardHeight(2, true, { windows: 4 }), localCardHeight(2, true));
  const fit = extractBlock(qml, "component CardBody:").match(/\bscale: ([^\n]+)/)[1];
  for (const [height, font] of [[USABLE_1600x1000, 16], [USABLE_1080P_CAP, 19]]) {
    const fixed = Math.ceil((chromeHeight(2) + 20) * font / 12);
    const innerHeight = height - fixed;
    // Include a two-line status message in addition to the 5h warning.
    for (const extra of [0, 28]) {
      const implicitHeight = Math.ceil((compactRow - 20 + extra) * font / 12);
      const factor = vm.runInNewContext(fit, {innerHeight, implicitHeight, innerWidth: 330, width: 330});
      assert.ok(factor >= 0.9 && factor <= 1, "height alone must keep at least 90% of text size");
      assert.ok(fixed + implicitHeight * factor <= height + 0.01, "footer must fit at font " + font);
    }
  }
});

// ── PNL-3: card.primary null guard ──────────────────────────────────────────

test("PNL-3: budget hero guards missing limits and shows remaining share without counting up", () => {
  const hero = extractBlock(qml, "id: heroRow");
  assert.match(hero, /\(card\.budgetHero && card\.primary\)\s*\? panel\.widget\.quotaShare\(card\.primary\.percent, true\)/);
  assert.match(hero, /"left this " \+ panel\.widget\.windowWord\(card\.primary\)/);
  assert.match(hero, /panel\.allowanceText\(card\.live\)/);
});

// ── PNL-7: viewOptions decoupled from panel.tick ────────────────────────────

test("PNL-7: viewOptions() does not depend on panel.tick and SetupRow reads paceNote() per row", () => {
  const viewFn = extractFunction(qml, "viewOptions");
  assert.ok(!viewFn.includes("panel.tick"), "viewOptions() must not read panel.tick");
  assert.ok(!viewFn.includes("paceNote("), "viewOptions() must not call paceNote()");

  const paceFn = extractFunction(qml, "paceNote");
  assert.match(paceFn, /void panel\.tick/);

  const setupCol = extractBlock(qml, "model: panel.viewOptions()");
  assert.match(setupCol, /modelData\.id === "" \|\| modelData\.id === "local" \? "" : panel\.paceNote\(modelData\.id\)/);
});

test("PNL-8: verdict, daily allowance and pace text use the live clock together", () => {
  const now = 1800000000000, hour = 3600000, week = 168 * hour;
  const ctx = {
    Date: class extends Date { static now() { return now; } },
    panel: { tick: 0, dim: "#888", foreground: "#fff", caution: "#fa0",
             widget: { gaugeColor: () => "#0f0", clockSpan: ms => (ms / hour).toFixed(1) + "h" } },
    Commons: { Color: { urgent: "#f00" } },
    Qt: { formatDateTime: () => "Thu 5:00 PM", formatTime: () => "5:00 PM" },
  };
  vm.createContext(ctx);
  const widget = fs.readFileSync(path.join(repo, "BarWidget.qml"), "utf8");
  for (const fn of ["paceLive", "resetTime", "calendarTime", "spanWords", "quotaShare", "targetText", "usageAdvice"]) {
    vm.runInContext(extractFunction(widget, fn), ctx);
    ctx.panel.widget[fn] = ctx[fn];
  }
  for (const fn of ["windowLive","paceVerdict","paceText","clockText","shareText","allowanceText"])
    vm.runInContext(extractFunction(qml, fn), ctx);
  function row(percent, elapsedHours, span = week) {
    return { percent, pace: { ratio: 9, resetsMs: now + span - elapsedHours * hour, windowMs: span } };
  }
  const early = row(0.15, 4), day = row(0.15, 24);
  assert.equal(ctx.paceVerdict(early,false).word, "SLOW DOWN");
  assert.equal(ctx.allowanceText(ctx.windowLive(early,false)), "Target 12.4%/day");
  assert.match(ctx.paceText(early,false).text, /Use up to 12.4% per day\.\nOr pause for 21h 12m to catch up\./);
  for (const lim of [day, row(0.5, 0.48 * 168), row(0.004, 0.001 * 168)]) {
    assert.equal(ctx.paceVerdict(lim,false).word, "ON TRACK");
    assert.equal(ctx.paceText(lim,false).urgent, false);
    assert.doesNotMatch(ctx.paceText(lim,false).text, /pause|wait|empty/);
  }
  assert.equal(ctx.paceVerdict(row(1, 5),false).word, "LIMIT HIT");
  assert.equal(ctx.paceVerdict(row(0.996, 5),false).word, "ALMOST OUT");
  assert.equal(ctx.paceText(row(1, 5), false).text, "Switch plans or wait for the reset.");
  assert.equal(ctx.allowanceText(ctx.windowLive(row(0.4, 2, 5*hour),false)), "Target 20%/hour");
  const fast = row(0.50, 84);
  fast.pace.dryAt = now + 2 * hour;
  fast.pace.ratePerHour = 0.25;
  assert.equal(ctx.paceVerdict(fast, false).word, "SLOW DOWN");
  assert.equal(ctx.paceText(fast, false).urgent, true);
  assert.match(ctx.paceText(fast, false).text, /Slow to 14.2% per day.*\nAt this rate, out by Thu 5:00 PM/);
  const last = row(0.80, 4.5, 5 * hour);
  assert.equal(ctx.allowanceText(ctx.windowLive(last,false)), "");
  assert.match(ctx.paceText(last, false).text, /30m/);
  assert.equal(ctx.paceText(early,true).text, "");
  assert.equal(ctx.paceVerdict(row(0.2, 169),false).word, "");
  assert.equal(ctx.shareText(0.00001), "<0.1%");
});

// ── PNL-9: All 5 HEX card fixes ─────────────────────────────────────────────

test("PNL-9: HEX card fixes (plugin settings text, no duplicate footer, warmMode fallback, pinned WARM NOW, BY CLIENT & no-burn gates)", () => {
  const hexStateFn = extractFunction(qml, "hexState");
  assert.match(hexStateFn, /Set the Ollama URL in plugin settings/);
  assert.ok(!hexStateFn.includes("in SETUP"), "hexState must not point to SETUP");

  // warmMode requires non-empty WarmMs so ledger-only/offline hex falls back to ByModel.
  assert.match(qml, /readonly property bool warmMode:\s*agent === "hex" && !panel\.hexAllOn && Object\.keys\(panel\.sv\("hex", "WarmMs", \(\{\}\)\)\)\.length > 0/);

  // WARM NOW checks pinned threshold (> 315360000000 ms) and guards exp > 0.
  assert.match(qml, /exp - Date\.now\(\) > 315360000000 \? "pinned" : panel\.untilText\(new Date\(exp\)\.toISOString\(\)\)/);

  // BY CLIENT header gates on non-empty byClient.
  assert.match(qml, /visible:\s*card\.hexAll && Object\.keys\(panel\.hexAllTable\("byClient"\)\)\.length > 0[\s\S]*BY CLIENT/);

  // "no burn in the last ..." hidden when hex box is configured.
  assert.match(qml, /visible:\s*!card\.active && !\(card\.agent === "hex" && panel\.svc && panel\.svc\.hexBoxConfigured\)/);

  // Card footer must not echo panel.hexState() verbatim (already shown in headline subtitle).
  const footerStart = qml.indexOf('return panel.sv("hex", "Turns", 0) + " requests from this machine');
  assert.ok(footerStart > 0, "hex footer uses distinct local request summary instead of repeating hexState()");
});

// ── PNL-11: local model control watchdog & state ────────────────────────────

test("PNL-11: local model control watchdogs preserve timeout message, release busy with SIGKILL fallback, clear stale errors, refresh on showLocal, and pass --", () => {
  assert.match(qml, /onShowLocalChanged:\s*if \(showLocal && opened\) refreshLocalModels\(\)/);
  assert.match(qml, /actionProc\.command = \["python3", svc\.localControlPath, "--runtime", rt,\s*"--url", svc\.ollamaUrl, "--strata-url", svc\.strataUrl, "--host", svc\.localHost, "--", action, target\]/);

  const listProc = extractBlock(qml, "id: listProc");
  assert.match(listProc, /property bool timedOut:\s*false/);
  assert.match(listProc, /property bool exited:\s*false/);
  assert.match(listProc, /property bool streamDone:\s*false/);
  const listWd = extractBlock(qml, "id: listWatchdog");
  assert.match(listWd, /listProc\.timedOut = true/);

  const actionProc = extractBlock(qml, "id: actionProc");
  assert.match(actionProc, /property bool timedOut:\s*false/);
  assert.match(actionProc, /property bool exited:\s*false/);
  assert.match(actionProc, /property bool streamDone:\s*false/);
  assert.match(actionProc, /panel\.localNote = panel\.localRuntimeLabel \+ " action failed"/);
  const actionWd = extractBlock(qml, "id: actionWatchdog");
  assert.match(actionWd, /actionProc\.timedOut = true/);
  assert.match(actionWd, /panel\.localBusy = false/);
  assert.match(actionWd, /actionKillTimer\.restart\(\)/);
  const actionKill = extractBlock(qml, "id: actionKillTimer");
  assert.match(actionKill, /interval:\s*3000/);
  assert.match(actionKill, /actionProc\.signal\(9\)/);

  // Strata capability guards: no "pinned" lie without eviction TTL and no "models 0.0 GB" lie without modelVram.
  assert.match(qml, /if \(!panel\.localHasEviction\)\s*return panel\.localActive \? "inferencing" : "loaded"/);
  assert.match(qml, /panel\.localHasModelVram \? "models " \+ panel\.gb\(panel\.svc\.localVramModelsMb\) \+ " GB · " : ""/);
  assert.match(qml, /id: modelPicker[\s\S]*?visible: panel\.localHasCatalog/);

  // Execute parseLocalModels in node:vm to verify stale list-error clearing & timedOut preservation.
  const ctx = {
    panel: {
      localOptions: [],
      localNote: "Model list timed out",
      selectedModel: "",
      plainText: s => String(s || ""),
    },
    listProc: { timedOut: false },
  };
  vm.createContext(ctx);
  vm.runInContext(extractFunction(qml, "parseLocalModels"), ctx);

  // Successful parse clears stale list-error message.
  ctx.parseLocalModels(JSON.stringify({ models: [{ name: "qwen3:8b", loaded: true, size: 5e9 }] }));
  assert.equal(ctx.panel.localNote, "");
  assert.equal(ctx.panel.selectedModel, "qwen3:8b");

  // Successful parse preserves a non-list action message (e.g. from settleTimer after load).
  ctx.panel.localNote = "qwen3:8b loaded";
  ctx.parseLocalModels(JSON.stringify({ models: [{ name: "qwen3:8b", loaded: true, size: 5e9 }] }));
  assert.equal(ctx.panel.localNote, "qwen3:8b loaded");

  // When listWatchdog timed out, empty stdout must NOT overwrite timeout message.
  ctx.listProc.timedOut = true;
  ctx.panel.localNote = "Model list timed out";
  ctx.parseLocalModels("");
  assert.equal(ctx.panel.localNote, "Model list timed out");

  // When not timed out, malformed stdout reports read failure.
  ctx.listProc.timedOut = false;
  ctx.parseLocalModels("not json");
  assert.equal(ctx.panel.localNote, "Could not read installed models");
});

// ── PNL-12: SECURITY.md & README.md accuracy and public repo hygiene ────────

test("PNL-12: SECURITY.md and README.md accurately disclose current architecture and remain public-repo clean", () => {
  // SECURITY.md disclosures
  for (const needle of [
    "antigravity-cli",
    "agy.json",
    "Grok Bot/sand-client-persistence",
    "hexUrl",
    "/_meter/usage",
    "kimi-usage.json",
    "kimi-plan.tried",
    "kimi-usage.tried",
    "limit-samples.jsonl",
    "pace-ack.json",
    "hex-probe.json",
    "hex-samples.jsonl",
    "75 seconds",
  ]) {
    assert.ok(security.includes(needle), "SECURITY.md must disclose " + needle);
  }
  assert.ok(!security.includes("4. Nothing else."), "SECURITY.md must not contain false 'Nothing else' claim");
  assert.ok(!security.includes("takes no input from the network"), "SECURITY.md must not claim burnbar-collect takes no network input");

  // README.md disclosures
  for (const needle of ["Antigravity", "Zcode", "hexUrl", "maxPerLane", "themeColors", "75-second watchdog"]) {
    assert.ok(readme.includes(needle), "README.md must document " + needle);
  }
  assert.match(readme, /\|\s*`width`\s*\|\s*150\s*\|/);
  assert.match(readme, /\|\s*`stretch`\s*\|\s*false\s*\|/);
  assert.ok(!readme.includes("LOCAL tile"), "README.md must remove obsolete 1.x 'LOCAL tile' copy");
  assert.ok(!readme.includes("Claude-by-model"), "README.md must remove obsolete 1.x 'Claude-by-model' copy");

  // Public repo hygiene: no private hostnames or personal emails.
  for (const [name, text] of [["README.md", readme], ["SECURITY.md", security], ["BurnPanel.qml", qml]]) {
    assert.ok(!/\b(gus|vic|whi|fnix)\b/i.test(text), name + " must not mention private hostnames");
    assert.ok(!/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/.test(text), name + " must not contain email addresses");
  }
});

// ── PNL-13, PNL-14/SVC-13, SVC-14, PNL-15/SVC-15 ───────────────────────────

test("PNL-13: BURNDOWN header visibility tracks card.pace !== null", () => {
  const burndownCol = extractBlock(qml, "id: burndownCol");
  assert.match(burndownCol, /RowLayout \{\s*Layout\.fillWidth:\s*true\s*visible:\s*card\.pace !== null[\s\S]*BURNDOWN/);
});

test("PNL-14 / SVC-13: Connections handles Kimi, Zcode, and OpenCode pulses alongside Claude, Codex, Grok, and Agy", () => {
  const conn = extractBlock(qml, "target: panel.svc");
  for (const handler of [
    "onClaudePulseChanged",
    "onCodexPulseChanged",
    "onGrokPulseChanged",
    "onKimiPulseChanged",
    "onZcodePulseChanged",
    "onAgyPulseChanged",
    "onOpencodePulseChanged",
  ]) {
    assert.match(conn, new RegExp("function " + handler + "\\(\\)\\s*\\{\\s*if \\(panel\\.opened\\) chartImpact\\.restart\\(\\)\\s*\\}"));
  }
});

test("SVC-14: limitNote() excludes Kimi from omarchy-agent-usage-update unavailable warning", () => {
  const now = 1_800_000_000_000;
  const ctx = {
    panel: { tick: 0 },
    svc: {
      limitsRefreshUnavailable: true,
      limitsStale: (updatedAt, live) => live && (now - updatedAt > 900_000),
      limitsSnapshotAged: () => false,
    },
    Qt: { formatDateTime: () => "Thu 5:00 PM" },
  };
  vm.createContext(ctx);
  vm.runInContext(extractFunction(qml, "limitNote"), ctx);

  // Kimi and OpenCode Go are refreshed via direct HTTPS in burnbar-collect, never omarchy-agent-usage-update.
  for (const agent of ["kimi", "opencode"]) {
    const fresh = ctx.limitNote(now - 60_000, "", "", true, true, agent);
    assert.equal(fresh.text, "");
    assert.equal(fresh.urgent, false);

    const stale = ctx.limitNote(now - 3_600_000, "", "", true, true, agent);
    assert.ok(!stale.text.includes("omarchy-agent-usage-update"), agent + " must never show omarchy-agent-usage-update error");
  }

  // Claude, Codex, and Agy DO depend on omarchy-agent-usage-update.
  for (const agent of ["claude", "codex", "agy"]) {
    const note = ctx.limitNote(now - 60_000, "", "", true, false, agent);
    assert.ok(note.text.includes("omarchy-agent-usage-update not found, cannot refresh"), agent + " should show updater warning");
  }
});

test("PNL-15 / SVC-15: decodeURIComponent manifest path, free VRAM clamp, scaled card height, Commons.Color qualification, card.account preserved", () => {
  assert.match(qml, /path:\s*decodeURIComponent\(String\(Qt\.resolvedUrl\("manifest\.json"\)\)\.replace\(\/\^file:\\\/\\\/\/,\s*""\)\)/);
  assert.match(qml, /panel\.gb\(Math\.max\(0,\s*panel\.svc\.localVramTotalMb - panel\.svc\.localVramUsedMb\)\)/);
  assert.match(qml, /implicitHeight:\s*visible \? body\.fullHeight : 0/);
  assert.match(qml, /implicitHeight:\s*visible \? localBody\.fullHeight : 0/);
  assert.match(qml, /fullHeight: Math\.ceil\(implicitHeight \* innerWidth \/ width\) \+ 2 \* inset/);
  assert.ok(qml.includes("card.account"), "card.account binding must be preserved");

  // Qt 6.12: every Color.* reference must be qualified as Commons.Color.*.
  for (const [idx, line] of qml.split("\n").entries()) {
    const code = line.replace(/\/\/.*/, "");
    assert.ok(!/(?<![A-Za-z0-9_.])Color\./.test(code), `unqualified Color. at BurnPanel.qml:${idx + 1}`);
  }
});

test("HEX remote GPU telemetry wiring in Service.qml, BurnPanel.qml, and BarWidget.qml", () => {
  const svcQml = fs.readFileSync(path.join(repo, "Service.qml"), "utf8");
  const barQml = fs.readFileSync(path.join(repo, "BarWidget.qml"), "utf8");

  assert.match(svcQml, /property var hexGpu:\s*\(\{\}\)/);
  assert.match(svcQml, /property real hexGpuAvgPct:\s*-1/);
  assert.match(svcQml, /root\.hexGpu = root\.hexAll && root\.hexAll\.gpu/);

  assert.match(qml, /readonly property bool hasHexGpu:\s*hexTelemetry\.busyPct !== undefined/);
  assert.match(qml, /readonly property var hexTelemetry: sv\("hex", "Gpu", \(\{\}\)\)/);
  assert.match(qml, /readonly property var hexUsage: sv\("hex", "All", \(\{\}\)\)/);
  assert.doesNotMatch(qml, /panel\.svc\.hex(?:Gpu|All|LastSwapAt)\b/);
  const ctx = { panel: { svc: null } };
  vm.createContext(ctx);
  vm.runInContext(extractFunction(qml, "sv"), ctx);
  for (const [suffix, key] of [["Gpu", "busyPct"], ["All", "requests"]]) {
    const field = "hex" + suffix;
    ctx.panel.svc = { [field]: { [key]: 45 } };
    assert.equal(ctx.sv("hex", suffix, {})[key], 45);
    ctx.panel.svc = null;
    assert.equal(ctx.sv("hex", suffix, {})[key], undefined);
  }
  assert.match(qml, /BOX GPU  ·  MEMORY & COMPUTE  ·  ALL CLIENTS/);
  assert.match(qml, /label:\s*panel\.hasHexGpu \? "GPU %" : "PEAK GB"/);
  assert.match(qml, /label:\s*panel\.hasHexGpu \? "1M AVG %" : "SWAPS"/);
  assert.match(barQml, /svc\.hexGpu && svc\.hexGpu\.busyPct !== undefined/);
});

test("HISTORY WINDOW uses 5h (300m) instead of 6h (360m) to match 5-hour provider windows", () => {
  const manifest = JSON.parse(fs.readFileSync(path.join(repo, "manifest.json"), "utf8"));
  const svcQml = fs.readFileSync(path.join(repo, "Service.qml"), "utf8");
  assert.match(qml, /model:\s*\[180,\s*300,\s*720,\s*1440\]/);
  assert.equal(manifest.barWidget.defaults.windowMinutes, 300);
  const wmSchema = manifest.barWidget.schema.find((s) => s.key === "windowMinutes");
  assert.equal(wmSchema.defaultValue, 300);
  assert.match(svcQml, /boundedInt\("windowMinutes",\s*300,\s*30,\s*1440\)/);
});

test("Setup, ribbon and cards follow the same persisted order without changing visibility", () => {
  const bar = fs.readFileSync(path.join(repo, "BarWidget.qml"), "utf8");
  const ctx = { svc: { claudePresent:true, codexPresent:true, grokPresent:true, localEnabled:true, hasComputeGpu:true },
    settings: { lanes:"codex,claude", hero:"tokens" }, moduleName:"nixfred.burnbar", bar:null };
  vm.createContext(ctx);
  for (const fn of ["setting","persist","normalizedOrder","moveLane","knownLanes","focusOk","subName","subColor"])
    vm.runInContext(extractFunction(bar,fn),ctx);
  assert.equal(ctx.normalizedOrder("").join(","), "agy,grok,claude,codex,kimi,zcode,opencode");
  assert.equal(ctx.normalizedOrder(" CODEX,wrong,agy,CoDeX,local,").join(","), "codex,agy,grok,claude,kimi,zcode,opencode");
  function reload() {
    for (const key of ["laneOrder","presentSubs","visibleSubs"]) {
      const expr = bar.match(new RegExp("readonly property var " + key + ": ([^\\n]+)"))[1];
      ctx[key] = vm.runInContext(expr,ctx);
    }
  }
  ctx.root=ctx;
  ctx.focusLanes=ctx.settings.lanes.split(",");
  reload();
  ctx.moveLane("grok",-1);
  ctx.moveLane("codex",1);
  ctx.moveLane("local",-1);
  assert.equal(ctx.settings.laneOrder,undefined);
  ctx.moveLane("codex",-1);
  reload();
  assert.equal(ctx.settings.laneOrder,"agy,grok,codex,claude,kimi,zcode,opencode");
  assert.equal(ctx.settings.lanes,"codex,claude");
  assert.equal(ctx.settings.hero,"tokens");
  assert.equal(ctx.knownLanes().join(","),"grok,codex,claude,local");
  assert.equal(ctx.visibleSubs.join(","),"codex,claude");
  ctx.svc.grokPresent=false;
  ctx.svc.kimiPresent=true;
  reload();
  ctx.moveLane("kimi",-1);
  reload();
  assert.equal(ctx.settings.laneOrder,"agy,grok,codex,kimi,claude,zcode,opencode");
  ctx.svc.grokPresent=true;
  ctx.svc.sameBoxAsHex=true;
  ctx.focusLanes=["gone"];
  reload();
  Object.assign(ctx,{panel:{widget:ctx},grokHot:1,codexHot:2,kimiHot:3,claudeHot:4});
  vm.runInContext(extractFunction(qml,"viewOptions"),ctx);
  assert.equal(ctx.viewOptions().map(r=>r.id).join(","),",grok,codex,kimi,claude");
  assert.ok(ctx.viewOptions().every(r=>r.current));
  assert.match(qml,/model: panel\.widget\.laneOrder\.concat\(\["hex"\]\)/);
  assert.match(qml,/panel\.widget\.visibleSubs\.map/);
  assert.match(qml,/MoveButton .*step: -1/);
  assert.match(qml,/MoveButton .*step: 1/);
  assert.match(qml,/persist\(\{ laneOrder: "" \}\)/);
});

test("listWatchdog escalates to listKillTimer SIGKILL after 3s like actionWatchdog", () => {
  const listWd = extractBlock(qml, "id: listWatchdog");
  assert.match(listWd, /listKillTimer\.restart\(\)/);
  const listKill = extractBlock(qml, "id: listKillTimer");
  assert.match(listKill, /interval:\s*3000/);
  assert.match(listKill, /listProc\.signal\(9\)/);
  const listProc = extractBlock(qml, "id: listProc");
  assert.match(listProc, /onExited:\s*\{[\s\S]*listKillTimer\.stop\(\)/);
});

test("Multi-plan shortWindow, HEX swap-thrash guard, and offload guideAside wiring in BurnPanel.qml", () => {
  assert.match(qml, /panel\.widget\.sessionHeatFor\(card\.agent,\s*Date\.now\(\)\)/);
  assert.match(qml, /!panel\.isSessionWindow\(card\.primary \? card\.primary\.label : ""\)/);
  assert.match(qml, /visible: alertLabel !== ""/);
  assert.match(qml, /var alert = shortWindow\.alertLabel[\s\S]*row\.label !== main && row\.label !== alert/);
  assert.match(qml, /panel\.widget\.hexOffload\.ready[\s\S]*hex idle/);
  assert.match(qml, /panel\.widget\.hexThrash[\s\S]*new model evicts it/);
});

test("Hero reserves the second line for the reset clock before optional details", () => {
  const heroBlock = extractBlock(qml, "id: heroRow");
  assert.match(heroBlock, /return panel\.widget\.resetText\(panel\.widget\.resetTime\(primary\), Date\.now\(\), false\)/);
  assert.match(heroBlock, /resetMetrics\.advanceWidth\(full\) <= width/);
  assert.doesNotMatch(heroBlock, /window untouched|resets in rolled over/);
  assert.match(heroBlock, /panel\.allowanceText\(card\.live\)/);
});

test('history preserves gaps and only flags light use with enough coverage', () => {
  const ctx = {panel:{}};
  vm.createContext(ctx);
  for (const f of ['shareText', 'periodSummary', 'utilization']) {
    vm.runInContext(extractFunction(qml, f),ctx);
    ctx.panel[f] = ctx[f];
  }
  const full = [{used:1.5,hours:720},{used:2,hours:720}];
  assert.equal(ctx.periodSummary(full,30).comparison, '-50.0 pts');
  assert.equal(ctx.utilization(full,7*86400000).note, 'Light use');
  full[0].hours = 300;
  assert.equal(ctx.utilization(full,7*86400000).ratio, -1);
  assert.equal(ctx.periodSummary(full,30).comparison, 'Partial history');
  assert.equal(ctx.periodSummary(null,30).value, 'No data');
  assert.equal(ctx.periodSummary([{used:0,hours:24}],1).value, '0.0%');
});

test('secondary quota rows bind Repeater by length so tick/reload arrays do not re-wipe gauges', () => {
  const listBlock = extractBlock(qml, 'id: windowsList');
  assert.match(listBlock, /Repeater\s*\{[\s\S]*?model:\s*card\.windows\.length\b/);
  assert.doesNotMatch(listBlock, /Repeater\s*\{[\s\S]*?model:\s*card\.windows\s*\n/);
  assert.match(listBlock, /required property int index/);
  assert.match(listBlock, /readonly property var limitRow:\s*index >= 0 && index < card\.windows\.length \? card\.windows\[index\] : null/);
});

test('truncated BY MODEL labels show full model ID in a plain-text PanelToolTip with stable delegates', () => {
  const listBlock = extractBlock(qml, 'id: modelsList');
  assert.match(listBlock, /Repeater\s*\{[\s\S]*?model:\s*card\.active \|\| card\.agent === "hex" \? card\.models\.length : 0/);
  assert.match(listBlock, /HoverHandler\s*\{\s*id:\s*modelHover\s*\}/);
  assert.match(listBlock, /PanelToolTip\s*\{[\s\S]*?visible:\s*modelHover\.hovered && modelLabel\.truncated && text !== ""/);
  assert.match(listBlock, /text:\s*modelRow\.modelEntry \? panel\.plainText\(modelRow\.modelEntry\.id, 64\) : ""/);
});
