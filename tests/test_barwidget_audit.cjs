// Regression suite for all verified BarWidget.qml audit fixes (BAR-1..BAR-18,
// SVC-6 BarWidget half, PNL-10 focus hardening, and Service.qml settingsSynced
// contract). Extracts functions and QML bindings directly from BarWidget.qml
// and executes them in plain Node.js without a live Qt renderer.
const { test } = require('node:test');
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');

const qml = fs.readFileSync('BarWidget.qml', 'utf8');

function extractFn(name) {
  const start = qml.indexOf('function ' + name + '(');
  assert.ok(start >= 0, 'expected to find function ' + name);
  let depth = 0, i = qml.indexOf('{', start);
  assert.ok(i > 0, 'no body for ' + name);
  for (let j = i; j < qml.length; j++) {
    if (qml[j] === '{') depth++;
    else if (qml[j] === '}') {
      depth--;
      if (depth === 0) return qml.slice(start, j + 1);
    }
  }
  throw new Error('unbalanced braces in ' + name);
}

function extractPropBlock(name) {
  const re = new RegExp('readonly property (?:var|real|int|bool|string) ' + name + ':\\s*\\{');
  const m = re.exec(qml);
  assert.ok(m, 'expected to find property block ' + name);
  let depth = 0, i = qml.indexOf('{', m.index);
  for (let j = i; j < qml.length; j++) {
    if (qml[j] === '{') depth++;
    else if (qml[j] === '}') {
      depth--;
      if (depth === 0) return qml.slice(i, j + 1);
    }
  }
  throw new Error('unbalanced braces in property ' + name);
}

function extractPropExpr(name) {
  const re = new RegExp('readonly property (?:var|real|int|bool|string) ' + name + ': ([\\s\\S]*?)(?=\\n\\s*(?:readonly property|property |function |on[A-Z]|\\/\\/|Timer|Item|Rectangle|Repeater|Connections|FileView|Component|QuotaGauge|ThermalLane|\\})|$)');
  const m = re.exec(qml);
  assert.ok(m, 'expected to find property expr ' + name);
  return m[1].trim();
}

function evalBindings(source, ctx) {
  for (const match of source.matchAll(/readonly property (?:real|int|bool|string) (\w+): ([\s\S]*?)(?=\n\s*(?:readonly property|function |\/\/)|$)/g)) {
    ctx[match[1]] = vm.runInNewContext(match[2], ctx);
  }
}

const HOUR = 3600e3, DAY = 24 * HOUR, WEEK = 7 * DAY;
const NOW = 1_800_000_000_000;

// ── Cross-file contract & BAR-16 ────────────────────────────────────────────

test('Service.qml contract: syncServiceSettings sets settings and settingsSynced, onSvcChanged calls pushBuckets', () => {
  const ctx = { svc: { settings: null, settingsSynced: false }, settings: { bars: 24, width: 180 } };
  vm.createContext(ctx);
  vm.runInContext(extractFn('syncServiceSettings'), ctx);
  ctx.syncServiceSettings();
  assert.deepEqual(ctx.svc.settings, { bars: 24, width: 180 });
  assert.equal(ctx.svc.settingsSynced, true);

  // Null settings still produces an object and marks synced.
  ctx.svc = { settings: null, settingsSynced: false };
  ctx.settings = null;
  ctx.syncServiceSettings();
  assert.deepEqual(Object.assign({}, ctx.svc.settings), {});
  assert.equal(ctx.svc.settingsSynced, true);

  // Null svc is a safe no-op.
  ctx.svc = null;
  ctx.syncServiceSettings();

  // BAR-16: onSvcChanged syncs settings AND pushes requested bucket count.
  assert.match(qml, /onSvcChanged:\s*\{\s*syncServiceSettings\(\);\s*pushBuckets\(\)\s*\}/);

  // Required invariants checked by tests/test.sh and Qt 6.12 hygiene.
  assert.ok(qml.includes('boundedInt("bars", 12, 6, 240)'));
  assert.ok(qml.includes('boundedInt("localCells", 9, 4, 20)'));
  assert.ok(qml.includes('sameBoxAsHex'));
  assert.ok(qml.includes('accountLine'));
  assert.doesNotMatch(qml, /(?<!Commons\.)\bColor\./);
});

// ── BAR-1 & BAR-2: measureStretch & slotMinWidth ────────────────────────────

function makeStretchCtx(opts = {}) {
  const scale = opts.scale || 1;
  const rootObj = { id: 'root' };
  const slots = (opts.slots || []).map(s => {
    const activeItem = s.isRoot ? rootObj : (s.activeItem || { visible: true });
    return {
      region: s.region,
      moduleName: s.moduleName || '',
      implicitWidth: s.implicitWidth || 0,
      activeItem,
      mapToItem: () => ({ x: s.x, y: 0 }),
    };
  });
  const ctx = {
    root: rootObj,
    stretch: opts.stretch !== undefined ? opts.stretch : true,
    vertical: opts.vertical || false,
    bar: {
      width: opts.barWidth || 1600,
      moduleSlots: slots,
      mapToItem: () => ({ x: 0, y: 0 }),
    },
    Style: { spaceReal: n => n * scale, space: n => Math.round(n * scale) },
    maxWidth: opts.maxWidth || 2400,
    minWidthForCells: opts.minWidthForCells || 110,
    comfortWidth: opts.comfortWidth || 140,
    configuredWidth: opts.configuredWidth || 150,
    laneCount: opts.laneCount || 3,
    maxPerLaneTenths: opts.maxPerLaneTenths || 40,
    stretchGap: opts.stretchGap !== undefined ? opts.stretchGap : 14,
    stretchedWidth: opts.stretchedWidth !== undefined ? opts.stretchedWidth : 150 * scale,
    mapToItem: () => ({ x: opts.originX !== undefined ? opts.originX : 200, y: 0 }),
    pixelsPerInch: () => opts.dpi || 96,
  };
  vm.createContext(ctx);
  for (const fn of ['slotStretches', 'slotCap', 'slotMinWidth', 'laneCapPx', 'measureStretch']) {
    vm.runInContext(extractFn(fn), ctx);
  }
  return ctx;
}

test('BAR-1: center and right regions hold fixed Style.spaceReal(configuredWidth) without feedback loops', () => {
  for (const region of ['center', 'right']) {
    const ctx = makeStretchCtx({
      scale: 1.5,
      configuredWidth: 160,
      stretchedWidth: 420,
      originX: 900,
      slots: [
        { region, isRoot: true, x: 900 },
        { region: 'center', x: 950, implicitWidth: 100 },
        { region: 'right', x: 1400, implicitWidth: 80 },
      ],
    });
    ctx.measureStretch();
    assert.equal(ctx.stretchedWidth, 240, `${region} should reset to 160 * 1.5`);
  }
});

test('BAR-1: left region accounts for visible non-stretching siblings between partnerX and origin.x', () => {
  const ctx = makeStretchCtx({
    scale: 1,
    originX: 300,
    stretchGap: 14,
    minWidthForCells: 110,
    comfortWidth: 140,
    maxPerLaneTenths: 40,
    slots: [
      { region: 'left', x: 10, implicitWidth: 40, activeItem: { visible: true } },   // before partner: NOT subtracted
      { region: 'left', x: 60, moduleName: 'beatdeck', activeItem: { visible: true, stretch: true, stretchMinWidth: 96 } },
      { region: 'left', x: 220, implicitWidth: 50, activeItem: { visible: true } },  // between partner & root: subtracted!
      { region: 'left', x: 260, implicitWidth: 30, activeItem: { visible: false } }, // hidden: NOT subtracted
      { region: 'left', isRoot: true, x: 300 },
      { region: 'left', x: 460, implicitWidth: 20, activeItem: { visible: true } },  // trailing: subtracted!
      { region: 'center', x: 700, implicitWidth: 100 },
    ],
  });
  ctx.measureStretch();
  // hole = 700 - 60 - 50 (between) - 20 (trailing) - 14 (gap) = 556
  // extra = 556 - 110 - 96 = 350 -> next = 110 + 350 / 2 = 285
  assert.equal(ctx.stretchedWidth, 285);
});

test('BAR-2: slotMinWidth scales all branches via Style.spaceReal', () => {
  const ctx = makeStretchCtx({ scale: 1.5 });
  assert.equal(ctx.slotMinWidth({ stretchMinWidth: 100 }), 150);
  assert.equal(ctx.slotMinWidth({ configuredWidth: 120 }), 180);
  assert.equal(ctx.slotMinWidth({}), 144);
});

test('BAR-2: extra < 0 proportional share is not clobbered to hole - partnerMin or zero', () => {
  // Scale 1.5: ourMin = 165, partnerMin = 144 (sum 309). hole = 214 (extra = -95 < 0).
  const ctx = makeStretchCtx({
    scale: 1.5,
    originX: 250,
    stretchGap: 10,
    minWidthForCells: 110,
    comfortWidth: 140,
    stretchedWidth: 220,
    slots: [
      { region: 'left', x: 100, moduleName: 'beatdeck', activeItem: { visible: true, stretch: true, stretchMinWidth: 96 } },
      { region: 'left', isRoot: true, x: 250 },
      { region: 'center', x: 329, implicitWidth: 100 }, // hole = 329 - 100 - 15 (10*1.5) = 214
    ],
  });
  ctx.measureStretch();
  const expected = Math.round(214 * 165 / (165 + 144)); // 114, NOT 214 - 144 = 70!
  assert.equal(ctx.stretchedWidth, expected);

  // Extreme squeeze where hole < partnerMin: previously produced 0 and froze at old stretchedWidth!
  const squeezed = makeStretchCtx({
    scale: 1,
    originX: 160,
    stretchGap: 0,
    minWidthForCells: 110,
    comfortWidth: 140,
    stretchedWidth: 300,
    slots: [
      { region: 'left', x: 100, moduleName: 'beatdeck', activeItem: { visible: true, stretch: true, stretchMinWidth: 120 } },
      { region: 'left', isRoot: true, x: 160 },
      { region: 'center', x: 210, implicitWidth: 80 }, // hole = 110 < partnerMin (120)
    ],
  });
  squeezed.measureStretch();
  assert.equal(squeezed.stretchedWidth, Math.round(110 * 110 / 230)); // 53, not frozen at 300
});

// ── BAR-3 & BAR-12: mirroring, energy, laneBurn, waves, pulse gating ────────

test('BAR-3 & BAR-12: codex/grok mirroring, energy, and laneBurn agree for every layout', () => {
  const buckets = [
    { t: NOW - 3 * 1800e3, claude: 1000, codex: 1000, grok: 1000, kimi: 0, zcode: 0, agy: 0 },
    { t: NOW - 2 * 1800e3, claude: 2000, codex: 2000, grok: 2000, kimi: 0, zcode: 0, agy: 0 },
    { t: NOW - 1 * 1800e3, claude: 3000, codex: 3000, grok: 3000, kimi: 0, zcode: 0, agy: 0 },
    { t: NOW,              claude: 150000, codex: 150000, grok: 150000, kimi: 0, zcode: 0, agy: 0 },
  ];

  function evalState(flags) {
    const root = Object.assign({
      broken: false,
      buckets,
      cellCount: 4,
      claudeRef: 150000, codexRef: 150000, grokRef: 150000, kimiRef: 150000, zcodeRef: 150000, agyRef: 150000,
      showClaude: false, showCodex: false, showGrok: false, showKimi: false, showZcode: false, showAgy: false,
      showLocal: false, localOnline: false,
      svc: { bucketMinutes: 30 },
    }, flags);
    root.cloudAgents = (root.showClaude ? 1 : 0) + (root.showCodex ? 1 : 0) + (root.showGrok ? 1 : 0)
      + (root.showKimi ? 1 : 0) + (root.showZcode ? 1 : 0) + (root.showAgy ? 1 : 0);
    root.codexMirrored = root.showClaude && root.showCodex;
    root.grokAsRight = false;
    const ctx = { root, svc: root.svc };
    vm.createContext(ctx);
    for (const fn of ['norm', 'claudeLevel', 'codexLevel', 'grokLevel', 'kimiLevel', 'zcodeLevel', 'agyLevel', 'localLevel', 'burnNow', 'laneBurn']) {
      vm.runInContext(extractFn(fn), ctx);
      root[fn] = ctx[fn];
    }
    const energy = vm.runInContext(extractPropExpr('energy'), ctx);
    return { ctx, root, energy };
  }

  // Codex alone (BAR-3): not mirrored, newest at cellCount - 1 = 3.
  const solo = evalState({ showCodex: true });
  assert.equal(solo.root.codexMirrored, false);
  assert.equal(solo.ctx.codexLevel(3), 1);
  assert.ok(solo.ctx.codexLevel(0) < 0.2);
  assert.equal(solo.energy, 1, 'energy must read newest cell when Codex is alone');
  assert.equal(solo.ctx.laneBurn('codex', NOW + 1800e3), 1);

  // Codex + Grok without Claude (BAR-12): Codex NOT mirrored!
  const cxGrok = evalState({ showCodex: true, showGrok: true });
  assert.equal(cxGrok.root.codexMirrored, false);
  assert.equal(cxGrok.root.grokAsRight, false);
  assert.equal(cxGrok.ctx.codexLevel(3), 1);
  assert.equal(cxGrok.ctx.grokLevel(3), 1);
  assert.equal(cxGrok.energy, 1);
  assert.equal(cxGrok.ctx.laneBurn('codex', NOW + 1800e3), 1);

  // Claude + Codex: Codex IS mirrored (newest at 0).
  const pair = evalState({ showClaude: true, showCodex: true });
  assert.equal(pair.root.codexMirrored, true);
  assert.equal(pair.ctx.codexLevel(0), 1);
  assert.ok(pair.ctx.codexLevel(3) < 0.2);
  assert.equal(pair.energy, 1);
  assert.equal(pair.ctx.laneBurn('codex', NOW + 1800e3), 1);

  // Claude + Grok without Codex: Grok sits left of Claude (not mirrored), newest at cellCount - 1 = 3.
  const clGrok = evalState({ showClaude: true, showGrok: true });
  assert.equal(clGrok.root.grokAsRight, false);
  assert.equal(clGrok.ctx.grokLevel(3), 1);
  assert.ok(clGrok.ctx.grokLevel(0) < 0.2);
  assert.equal(clGrok.energy, 1);
  assert.equal(clGrok.ctx.laneBurn('grok', NOW + 1800e3), 1);

  // Unused grokAsLeft removed, pulse handlers/waves gated, under-glow includes all flashes.
  assert.doesNotMatch(qml, /\bgrokAsLeft\b/);
  assert.match(qml, /enabled:\s*!root\.flames\s*&&\s*root\.visible/);
  for (const [sig, show] of [
    ['onClaudePulseChanged', 'showClaude'], ['onCodexPulseChanged', 'showCodex'],
    ['onGrokPulseChanged', 'showGrok'], ['onKimiPulseChanged', 'showKimi'],
    ['onZcodePulseChanged', 'showZcode'], ['onAgyPulseChanged', 'showAgy'],
    ['onOpencodePulseChanged', 'showOpencode'], ['onLocalPulseChanged', 'showLocal'],
  ]) {
    assert.match(qml, new RegExp(sig + '\\(\\)\\s*\\{\\s*if\\s*\\(root\\.visible\\s*&&\\s*root\\.' + show + '\\)'));
  }
  assert.match(qml, /Math\.max\(root\.claudeFlash,\s*root\.codexFlash,\s*root\.grokFlash,\s*root\.kimiFlash,\s*root\.zcodeFlash,\s*root\.agyFlash,\s*root\.opencodeFlash,\s*root\.localFlash\)/);
  assert.match(qml, /id:\s*codexWave[\s\S]*?visible:\s*root\.visible\s*&&\s*root\.showCodex\s*&&\s*root\.codexFlash\s*>\s*0\.01/);
  assert.match(qml, /id:\s*codexWave[\s\S]*?codexLane\.newestLast\s*\?\s*\(1\s*-\s*root\.codexWave\)\s*:\s*root\.codexWave/);
  assert.match(qml, /id:\s*grokWave[\s\S]*?visible:\s*root\.visible\s*&&\s*root\.showGrok\s*&&\s*root\.grokFlash\s*>\s*0\.01/);
  assert.match(qml, /id:\s*grokWave[\s\S]*?grokLane\.newestLast\s*\?\s*\(1\s*-\s*root\.grokWave\)\s*:\s*root\.grokWave/);
});

// ── BAR-4: CPU leak and hidden Repeater gating ──────────────────────────────

test('BAR-4: idle CPU leaks and hidden Repeater churn are gated', () => {
  // flameRows returns [] immediately when !root.flames.
  const ctx = { root: { flames: false }, svc: { limitsTick: 1 }, showClaude: true };
  vm.createContext(ctx);
  const rows = vm.runInContext('(() => ' + extractPropBlock('flameRows') + ')()', ctx);
  assert.deepEqual(Array.from(rows), []);

  assert.match(qml, /id:\s*flameView[\s\S]*?Repeater\s*\{\s*model:\s*root\.flames\s*\?\s*root\.flameItems\s*:\s*\[\]/);
  assert.match(qml, /PaceFlame[\s\S]*?PulseTicket\s*\{\s*active:\s*pf\.pulsing\s*&&\s*root\.visible\s*&&\s*root\.flames\s*\}/);
  assert.match(qml, /id:\s*coreDot[\s\S]*?readonly property bool throbbing:[^\n]*!root\.flames[\s\S]*?localZone\.visible/);
  assert.match(qml, /id:\s*coreDot[\s\S]*?readonly property bool strobing:[^\n]*!root\.flames[\s\S]*?localZone\.visible/);
  assert.match(qml, /component ThermalLane[\s\S]*?Repeater\s*\{\s*model:\s*lane\.visible\s*\?\s*lane\.count\s*:\s*0/);
});

// ── BAR-5: worstPace ranking, broken guard, live agreement ──────────────────

function evalWorstPace(opts) {
  const svc = Object.assign({
    limitsTick: 1,
    claudeWeekly: 0.5, claudeWeeklyPace: null,
    codexWeekly: 0.5, codexWeeklyPace: null,
    grokWeekly: 0.5, grokWeeklyPace: null,
    kimiMonthly: 0.5, kimiMonthlyPace: null,
    agyQuota: 0.5, agyQuotaPace: null,
    opencodeWeekly: 0.5, opencodeWeeklyPace: null,
  }, opts.svc || {});
  const ctx = {
    svc,
    root: { broken: !!opts.broken, paceAck: opts.paceAck || {} },
    urgent: '#ff0000',
    gaugeWarn: '#f5a623',
    Qt: { lighter: c => c + ':light', formatDateTime: () => '4:40 PM' },
    focusOk: opts.focusOk || (() => true),
    liveFor: opts.liveFor || (() => null),
    snapshotOutrun: opts.snapshotOutrun || (() => false),
    claudeSessionHeat: opts.heat || { hot: false, stage: 0, resetsMs: 0 },
    worstSessionHeat: opts.heat || { hot: false, stage: 0, resetsMs: 0, agent: '' },
  };
  vm.createContext(ctx);
  for (const fn of ['subName', 'paceStage', 'quotaShare', 'spanShort', 'spanWords', 'sessionOutranks', 'sessionChipWords', 'stopClockChip']) {
    vm.runInContext(extractFn(fn), ctx);
  }
  return vm.runInContext('(() => ' + extractPropBlock('worstPace') + ')()', ctx);
}

test('BAR-5: worstPace returns none on collector fault, ranks stage before ratio, skips ahead/on-pace subs', () => {
  // Collector broken: returns none immediately even with SPENT + hot session.
  const fault = evalWorstPace({
    broken: true,
    svc: { claudeWeekly: 1.0, claudeWeeklyPace: { ratio: 3.0, resetsMs: NOW + DAY } },
    heat: { hot: true, reason: 'spent', stage: 4, used: 1, resetsMs: NOW + HOUR, dryAt: 0, spent: true },
  });
  assert.equal(fault.text, '');
  assert.equal(fault.stage, 0);

  // Stage-4 SPENT (1.15x) MUST beat stage-3 (3.0x) regardless of order.
  const spentWins = evalWorstPace({
    svc: {
      claudeWeekly: 0.40, claudeWeeklyPace: { ratio: 3.0, resetsMs: NOW + 5 * DAY },
      codexWeekly: 1.0, codexWeeklyPace: { ratio: 1.15, resetsMs: NOW + DAY },
      grokWeekly: 0.30, grokWeeklyPace: { ratio: 4.5, resetsMs: NOW + 6 * DAY },
    },
    liveFor: (id) => id === 'codex'
      ? { spent: true, over: true, comeBackMs: DAY }
      : { spent: false, over: true, comeBackMs: 4 * HOUR },
  });
  assert.equal(spentWins.key, 'codex|weekly');
  assert.equal(spentWins.stage, 4);
  assert.equal(spentWins.text, 'CODEX  LIMIT HIT');

  const first = evalWorstPace({
    svc: { codexWeekly: 0.15, codexWeeklyPace: { ratio: -1, resetsMs: NOW + 7 * DAY } },
    liveFor: () => ({ spent: false, over: true, ratio: -1 }),
  });
  assert.equal(first.text, 'CODEX  SLOW DOWN');
  assert.equal(first.stage, 1);
  assert.equal(first.mult, 'SLOW');

  const forecast = evalWorstPace({
    svc: { codexWeekly: 0.2, codexWeeklyPace: { ratio: 0.4, resetsMs: NOW + 84 * HOUR } },
    liveFor: () => ({ spent: false, over: false, ratio: 0.4, dryAt: NOW + 4 * HOUR }),
  });
  assert.equal(forecast.text, 'CODEX  SLOW DOWN');
  assert.equal(forecast.mult, 'SLOW');
  assert.equal(evalWorstPace({svc: {codexWeeklyPace: {ratio: 1.9}}}).text, '');

  // Ahead/on-pace live reading skips candidate (no false "REST 1M").
  const skipped = evalWorstPace({
    svc: {
      grokWeekly: 0.40, grokWeeklyPace: { ratio: 1.8, resetsMs: NOW + 3 * DAY },
    },
    liveFor: () => ({ spent: false, over: false, comeBackMs: 0, banked: 0.1 }),
  });
  assert.equal(skipped.text, '');
  assert.equal(skipped.stage, 0);
});

// ── SVC-6 (BarWidget half): broken checked before !ready ────────────────────

test('SVC-6: startup collector fault surfaces before collecting/waiting state', () => {
  const tooltipCtx = {
    svc: { ready: false, lastError: 'python3 not found' },
    broken: true,
    zoneLocal: 3,
    zoneClaude: 0,
  };
  vm.createContext(tooltipCtx);
  vm.runInContext(extractFn('zoneTooltip'), tooltipCtx);
  assert.equal(tooltipCtx.zoneTooltip(0), 'CLOUD FAULT: python3 not found');

  const flameCtx = {
    svc: { ready: false },
    ready: false,
    broken: true,
    flameRows: [],
    sessionClaimsPulse: false,
  };
  vm.createContext(flameCtx);
  vm.runInContext(extractFn('flameGroups'), flameCtx);
  const items = vm.runInContext('(() => ' + extractPropBlock('flameItems') + ')()', flameCtx);
  assert.equal(items.length, 1);
  assert.equal(items[0].state, 'fault');
});

// ── BAR-6: burnNow NaN/undefined handling ───────────────────────────────────

test('BAR-6: burnNow treats non-finite/empty intoBucket as end-of-bucket (1), 0 as start', () => {
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(extractFn('burnNow'), ctx);
  for (const bad of [NaN, undefined, null, '', Infinity, -Infinity]) {
    assert.equal(ctx.burnNow(0.2, 0.8, bad), 0.2, 'intoBucket=' + String(bad));
  }
  assert.equal(ctx.burnNow(0.2, 0.8, 0), 0.8);
});

// ── BAR-7: past comeBackAt dates when standingAt rewinds ────────────────────

test('BAR-7: old samples never restart a past deadline or earn unsupported credit', () => {
  // Grok snapshot taken 10h ago when 6h behind -> raw catch-up was 4h ago (in the past).
  const reset = NOW + 5 * DAY;
  const measuredAt = NOW - 10 * HOUR;
  const elapsedAtMeasured = 1 - (reset - measuredAt) / WEEK;
  const used = elapsedAtMeasured + 6 * HOUR / WEEK; // 6h behind at measuredAt (>5% over)

  const ctx = {
    Qt: { formatDateTime: (d) => 'T+' + Math.round((d.getTime() - NOW) / 60000) + 'm' },
    svc: {
      grokPresent: true, grokLimitsLive: false, grokLimitsMeasuredAt: measuredAt,
      grokLastAt: NOW - HOUR, grokLastWriteAt: NOW - HOUR, grokTrailing5: 0,
      grokLimits: [{ label: 'Weekly (7-day)', percent: used, resetsAt: new Date(reset).toISOString(), pace: { resetsMs: reset, windowMs: WEEK } }],
      claudePresent: true, claudeLimitsLive: true, claudeLimitsMeasuredAt: NOW,
      claudeLastAt: NOW - 2 * HOUR, claudeTrailing5: 0,
      claudeLimits: [{ label: 'Weekly (7-day)', percent: 1 - (reset - NOW) / WEEK + 3 * HOUR / WEEK, resetsAt: new Date(reset).toISOString(), pace: { resetsMs: reset, windowMs: WEEK } }],
      limitsStale: () => false,
      limitExpired: (l) => Date.parse(l.resetsAt) <= NOW,
    },
    guidance: null,
  };
  vm.createContext(ctx);
  for (const fn of ['paceLive', 'guidePick', 'spanWords', 'subName', 'subLimits', 'subMeta',
    'isSessionLabel', 'primaryLimit', 'limitUsable', 'isSnapshot', 'snapshotOutrun',
    'asOfText', 'subBurning', 'standingAt', 'liveFor', 'standingText', 'guideReason', 'windowWord',
    'quotaShare', 'targetText', 'usageAdvice', 'calendarTime', 'resetTime', 'resetText']) {
    vm.runInContext(extractFn(fn), ctx);
  }

  const grokLive = ctx.liveFor('grok', NOW);
  assert.ok(grokLive && !grokLive.over);
  assert.equal(grokLive.comeBackAt, 0);
  assert.equal(grokLive.comeBackMs, 0);
  assert.equal(grokLive.banked, 0);
  assert.match(ctx.standingText('grok', NOW, false), /Usage changed.*as of .*, used since/);

  // Only Claude still has a deficit on the current clock.
  const claudeLive = ctx.liveFor('claude', NOW);
  assert.ok(claudeLive && claudeLive.over);
  const g = ctx.guidePick([
    { id: 'grok', live: grokLive, fresh: true, blocked: false },
    { id: 'claude', live: claudeLive, fresh: true, blocked: false },
  ], '');
  assert.deepEqual(Array.from(g.rest, r => r.id), ['claude']);

  // The measured deficit expired six minutes ago, despite ongoing activity.
  const agyReset = NOW + 4 * HOUR;
  const agyMeasured = NOW - 15 * 60e3;
  const agyEl = 1 - (agyReset - agyMeasured) / (5 * HOUR);
  const agyLive = ctx.paceLive(agyEl + 9 * 60e3 / (5 * HOUR), agyReset, 5 * HOUR, agyMeasured, NOW);
  assert.equal(agyLive.over, false);
  assert.equal(agyLive.comeBackMs, 0);

  // Wall-clock already past reset returns null even if standingAt was before reset.
  assert.equal(ctx.paceLive(0.5, NOW - 1000, WEEK, NOW - HOUR, NOW), null);

  // Spent sub with rewound standingAt counts down from wallNow, not measuredAt.
  const spentLive = ctx.paceLive(1.0, NOW + 2 * HOUR, WEEK, NOW - 5 * HOUR, NOW);
  assert.equal(spentLive.comeBackAt, NOW + 2 * HOUR);
  assert.equal(spentLive.comeBackMs, 2 * HOUR);

  // guideReason with stale past rest entry never shows a past time or "(in under a minute)".
  ctx.guidance = { count: 2, pick: '', next: '', urgent: false, room: 0, ahead: 0,
    rest: [{ id: 'claude', comeBackAt: NOW - 30 * 60e3, spent: false, behind: 0.05 }] };
  ctx.svc.claudeLimits[0].percent = 0.01; // already back on pace now
  const reason = ctx.guideReason(NOW);
  assert.doesNotMatch(reason, /under a minute/);
  assert.doesNotMatch(reason, /T-/);
});

// ── BAR-8 & BAR-15: local-only strip and exact zone spans ───────────────────

test('BAR-8 & BAR-15: local-only strip takes full width without rule; all 512 zone subsets tile cleanly', () => {
  const agents = ['Claude', 'Codex', 'Grok', 'Kimi', 'Zcode', 'Agy', 'Opencode'];
  const zoneIds = { agy: 6, claude: 0, codex: 1, grok: 2, kimi: 4, zcode: 5, opencode: 8, local: 3 };
  const layoutSrc = qml.slice(
    qml.indexOf('      readonly property int gaugeWidth:'),
    qml.indexOf('      function zoneAt(x)')
  );
  const ctx = { Style: { space: n => n } };
  ctx.graph = ctx;
  vm.createContext(ctx);
  for (const fn of ['normalizedOrder', 'laneGeometry', 'laneX', 'zoneAt']) vm.runInContext(extractFn(fn), ctx);
  function evalGraph(mask, width, local, gauges, order = '') {
    const root = {
      showLocal: local, showGauges: gauges,
      zoneNone: -1, zoneClaude: 0, zoneCodex: 1, zoneGrok: 2, zoneLocal: 3, zoneKimi: 4, zoneZcode: 5, zoneAgy: 6, zoneOpencode: 8,
    };
    agents.forEach((a, i) => root['show' + a] = Boolean(mask & (1 << i)));
    root.visibleSubs = ctx.normalizedOrder(order).filter(id => mask & (1 << agents.findIndex(a => a.toLowerCase() === id)));
    for (const name of ['cloudAgents', 'codexMirrored', 'grokExtra', 'grokAsRight', 'kimiExtra', 'zcodeExtra', 'agyExtra', 'opencodeExtra'])
      root[name] = vm.runInNewContext(extractPropExpr(name), root);
    Object.assign(ctx, { root, width });
    evalBindings(layoutSrc, ctx);
    ctx.zones = ctx.laneGeometry(root.visibleSubs, ctx);
    ctx.plates = vm.runInContext('(() => ' + extractPropBlock('plates') + ')()', ctx);
    return ctx;
  }

  // BAR-8: local-only strip (mask=0, local=true)
  const localOnly = evalGraph(0, 150, true, true);
  assert.equal(localOnly.ruleWidth, 0);
  assert.equal(localOnly.localWidth, 150);
  assert.equal(localOnly.zones.local.from, 0);
  assert.equal(localOnly.zones.local.span, 150);
  assert.equal(localOnly.zoneAt(0), 3);
  assert.equal(localOnly.zoneAt(75), 3);
  assert.equal(localOnly.zoneAt(149), 3);
  assert.match(qml, /id:\s*localRule\s*\n\s*visible:\s*root\.showLocal\s*&&\s*root\.cloudAgents\s*>\s*0/);

  // Negative width clamps localWidth to 0 (BAR-11).
  assert.equal(evalGraph(0, -10, true, false).localWidth, 0);

  function check(c) {
    const ids = Array.from(c.root.visibleSubs);
    if (c.root.showLocal) ids.push('local');
    assert.equal(ids.length, c.plates.length);
    let edge = 0;
    for (const id of ids) {
      const { from, span, x } = c.zones[id];
      assert.ok(span > 0 && Math.abs(from - edge) < 1e-8);
      assert.equal(c.zoneAt(from + span / 2), zoneIds[id], id);
      assert.ok(x >= from - 1e-8);
      const gauge = id === 'zcode' || id === 'local' ? 0 : c.gaugeGap + c.gaugeWidth;
      const end = x + gauge + (id === 'local' ? c.localWidth : c[id + 'LaneWidth']);
      assert.ok(end <= from + span + 1e-8);
      assert.equal(c.zoneAt(x + 0.01), zoneIds[id]);
      assert.equal(c.zoneAt(end - 0.01), zoneIds[id]);
      edge += span;
    }
    assert.ok(Math.abs(edge - (ids.length ? c.width : 0)) < 1e-8);
  }
  for (let mask = 0; mask < 128; mask++)
    for (const local of [false, true])
      for (const gauges of [false, true]) check(evalGraph(mask, 300, local, gauges));

  // Every 6-lane permutation plus opencode placed at every slot runs against the real sizing bindings.
  let count = 0;
  function walk(ids, remaining) {
    if (remaining.length) {
      for (const id of remaining) walk(ids.concat(id), remaining.filter(other => other !== id));
      return;
    }
    const c = evalGraph(63, 600, true, true, ids.join(','));
    assert.equal(c.showDivider, ids.indexOf('codex') === ids.indexOf('claude') + 1);
    check(c);
    count++;
  }
  const defaults = Array.from(ctx.normalizedOrder(''));
  walk([], defaults.filter(id => id !== 'opencode'));
  assert.equal(count, 720);
  const baseSix = defaults.filter(id => id !== 'opencode');
  for (let pos = 0; pos <= baseSix.length; pos++) {
    const order = baseSix.slice(0, pos).concat(['opencode'], baseSix.slice(pos));
    const c = evalGraph(127, 600, true, true, order.join(','));
    assert.equal(c.showDivider, order.indexOf('codex') === order.indexOf('claude') + 1);
    check(c);
  }
});

test('the panel and both bar tooltips share the installed version and registry fallback', () => {
  const panelQml = fs.readFileSync('BurnPanel.qml', 'utf8');
  const installed = JSON.parse(fs.readFileSync('manifest.json', 'utf8')).version;
  const binding = name => panelQml.match(new RegExp('readonly property string ' + name + ': (.+)'))[1];
  const context = { manifestFromDisk: {version: installed}, pluginManifest: {version: '1.2.3'} };
  const title = () => {
    context.pluginVersion = vm.runInNewContext(binding('pluginVersion'), context);
    return vm.runInNewContext(binding('pluginTitle'), context);
  };
  assert.match(panelQml, /PanelHero\s*\{\s*Layout\.fillWidth: true\s*title: panel\.pluginTitle/);
  assert.equal(title(), 'Burn Bar v' + installed);
  const hover = (zone, detail) => vm.runInNewContext('(() => ' + extractPropBlock('hoverText') + ')()', {
    panel: {pluginTitle: title(), pluginVersion: context.pluginVersion},
    hoverZone: zone, zoneNone: -1, zoneTooltip: () => detail,
  });
  for (const zone of [0, 7]) {
    assert.equal(hover(zone, 'Quota\nDetails'), 'Burn Bar v' + installed + '\nQuota\nDetails');
    assert.equal(hover(zone, 'Burn Bar: collecting…'), 'Burn Bar v' + installed + '\ncollecting…');
  }
  assert.equal(hover(-1, 'hidden'), '');
  assert.equal(hover(3, ''), '');
  context.manifestFromDisk = {};
  assert.equal(title(), 'Burn Bar v1.2.3');
  context.pluginManifest = {};
  assert.equal(title(), 'Burn Bar');
  assert.equal(hover(7, 'Quota'), 'Quota');
});

// ── BAR-9: zoneAgy asOfText & flamesTooltip explanations ────────────────────

test('BAR-9: tooltips distinguish stale, expired, missing reset and snapshot readings', () => {
  const freshMs = NOW - 60e3;
  const oldMs = NOW - 5 * HOUR;
  const futureReset = NOW + 3 * DAY;
  const pastReset = NOW - HOUR;

  const svc = {
    ready: true, windowMinutes: 360,
    agyTotal: 1000, agyLatest: 200, agySessions: 1, agyPlanTier: 'Ultra', agyWeekly: -1, agyQuota: 0.25,
    agyLimitsMeasuredAt: freshMs, agyLimitsLive: false, agyLimitsStatus: '', agyLastAt: 0, agyTrailing5: 0, agyPresent: true,
    agyLimits: [{ label: 'Session (5-hour)', percent: 0.25, resetsAt: new Date(futureReset).toISOString(), pace: { resetsMs: futureReset, windowMs: 5 * HOUR } }],
    claudeLimitsMeasuredAt: oldMs, claudeLimitsLive: true, claudeLastAt: 0, claudeTrailing5: 0, claudePresent: true,
    claudeLimits: [{ label: 'Weekly (7-day)', percent: 0.4, resetsAt: new Date(futureReset).toISOString(), pace: { resetsMs: futureReset, windowMs: WEEK } }],
    codexLimitsMeasuredAt: freshMs, codexLimitsLive: true, codexLastAt: 0, codexTrailing5: 0, codexPresent: true,
    codexLimits: [{ label: 'Weekly (7-day)', percent: 0.4, resetsAt: new Date(pastReset).toISOString(), pace: { resetsMs: pastReset, windowMs: WEEK } }],
    kimiLimitsMeasuredAt: freshMs, kimiLimitsLive: true, kimiLastAt: 0, kimiTrailing5: 0, kimiPresent: true,
    kimiLimits: [{ label: 'Monthly (total)', percent: 0.0, resetsAt: '', pace: null }],
    grokLimitsMeasuredAt: freshMs, grokLimitsLive: false, grokLastAt: 0, grokLastWriteAt: 0, grokTrailing5: 0, grokPresent: true,
    grokLimits: [{ label: 'Weekly (7-day)', percent: 0.20, resetsAt: new Date(futureReset).toISOString(), pace: { resetsMs: futureReset, windowMs: WEEK } }],
    limitsStale: (at, live) => live !== false && (NOW - at > 900e3),
    limitExpired: (l) => { const t = Date.parse(String((l && l.resetsAt) || '')); return isFinite(t) && t <= NOW; },
  };
  const ctx = {
    svc, broken: false, showAccounts: false,
    zoneClaude: 0, zoneCodex: 1, zoneGrok: 2, zoneLocal: 3, zoneKimi: 4, zoneZcode: 5, zoneAgy: 6, zoneFlames: 7,
    claudeSessionHeat: { hot: false },
    hexOffload: { ready: false, model: '', vramGb: 0 },
    hexThrash: { thrashing: false, swaps: 0, threshold: 6, anchorId: '', anchorMs: 0 },
    guidance: { count: 1, pick: '', urgent: false },
    flameRows: [
      { id: 'claude', state: 'unknown' },
      { id: 'codex', state: 'unknown' },
      { id: 'kimi', state: 'unknown' },
      { id: 'grok', state: 'cold' },
    ],
    Qt: {
      formatTime: () => '1:00 PM',
      formatDateTime: () => 'Thu 1:00 PM',
    },
    Date: class extends Date { static now() { return NOW; } },
  };
  vm.createContext(ctx);
  for (const fn of ['compact', 'windowLabel', 'accountLine', 'quotaText', 'adviceLines', 'sessionTipLine', 'standingText',
    'liveFor', 'standingAt', 'subBurning', 'subName', 'subLimits', 'subMeta', 'isSessionLabel', 'sessionLimit',
    'sessionHeat', 'sessionHeatFor', 'primaryLimit', 'limitUsable', 'isSnapshot', 'snapshotOutrun', 'asOfText',
    'paceLive', 'windowWord', 'spanWords', 'zoneTooltip', 'flamesTooltip',
    'quotaShare', 'targetText', 'usageAdvice', 'calendarTime', 'resetTime', 'resetText']) {
    vm.runInContext(extractFn(fn), ctx);
  }

  const agyTip = ctx.zoneTooltip(6);
  assert.match(agyTip, /5-hour quota 25% used  ·  as of Thu 1:00 PM/);
  assert.match(agyTip, /Resets Thu 1:00 PM \(in 3d\)/);

  const ft = ctx.flamesTooltip();
  assert.match(ft, /CLAUDE  ·  not measured\nlast limit reading 1:00 PM, too old to judge by/);
  assert.match(ft, /CODEX  ·  not measured\nWaiting for usage after reset/);
  assert.match(ft, /KIMI  ·  not measured\n0% used  ·  Reset time unknown/);
  svc.kimiLimits[0].percent = 0.31;
  assert.match(ctx.flamesTooltip(), /31% used  ·  Reset time unknown/);
  assert.doesNotMatch(ctx.zoneTooltip(4), /untouched|1970/);
  assert.match(ft, /GROK  ·  gone cold\n.*·  as of Thu 1:00 PM/);
});

// ── BAR-11: clamped widths & overChip non-starvation ────────────────────────

test('BAR-11: widths clamp at 0 and overChip never starves graph below minimum furniture', () => {
  assert.match(qml, /id:\s*graph[\s\S]*?width:\s*Math\.max\(0,\s*parent\.width\s*-\s*Style\.space\(6\)/);
  assert.match(qml, /width:\s*Math\.max\(0,\s*parent\.width\s*-\s*Style\.spaceReal\(3\)\)/);

  const chipSrc = qml.slice(qml.indexOf('id: overChip'), qml.indexOf('clip: true', qml.indexOf('id: overChip')));
  function evalChip(parentWidth, cloudAgents, showLocal, furniture) {
    const ctx = {
      parent: { width: parentWidth },
      root: { stripWidth: parentWidth, cloudAgents, showLocal, flames: false,
        stripChip: { text: 'CLAUDE  REST 2H', short: 'REST 2H', third: '2H', mult: '2.0x' } },
      graph: { ruleWidth: furniture, gaugesSpace: 0, dividerSpace: 0, grokSepSpace: 0, kimiSepSpace: 0, zcodeSepSpace: 0, agySepSpace: 0, opencodeSepSpace: 0 },
      measureFull: { implicitWidth: 90 },
      measureShort: { implicitWidth: 44 },
      measureThird: { implicitWidth: 16 },
      Style: { space: n => n, spaceReal: n => n },
    };
    evalBindings(chipSrc, ctx);
    return ctx;
  }

  // Normal 150px 2-agent + local strip: chip fits comfortably.
  const normal = evalChip(150, 2, true, 19);
  assert.equal(normal.showing, true);
  assert.equal(normal.maxWidth, 63);

  // Crowded 6-agent + local 150px strip: chip capped so graph retains >= minGraphWidth (92px).
  const crowded = evalChip(150, 6, true, 45);
  assert.equal(crowded.showing, true);
  assert.equal(crowded.maxWidth, 48);
  assert.ok(150 - 6 - (crowded.maxWidth + 4) >= crowded.minGraphWidth);

  // Vertical 36px bar: chip hides instead of making graph negative.
  const vert = evalChip(36, 2, true, 19);
  assert.equal(vert.availForChip, 0);
  assert.equal(vert.showing, false);
});

// ── BAR-13: ThermalLane per-lane idle and localLane fault/idle ──────────────

test('BAR-13: ThermalLane uses lane.idle and localLane overrides idle and faulted from localOnline/localActive', () => {
  assert.match(qml, /component ThermalLane[\s\S]*?property bool idle:\s*root\.idle/);
  assert.match(qml, /readonly property real idleSwell:\s*lane\.idle\s*&&\s*!lane\.faulted/);
  assert.match(qml, /id:\s*liveRing\s*\n\s*visible:\s*cell\.live\s*&&\s*!lane\.idle\s*&&\s*!lane\.faulted\s*&&\s*root\.visible/);
  assert.match(qml, /id:\s*localLane[\s\S]*?idle:\s*!root\.localOnline\s*\|\|\s*!root\.localActive[\s\S]*?faulted:\s*!root\.localOnline/);
});

// ── BAR-14 / PNL-10: toggleLane & focusOk stale-lane resilience ─────────────

test('BAR-14 / PNL-10: stale focusLanes never blank strip and toggleLane filters against knownLanes', () => {
  function makeFocus(focusLanes, svc) {
    let saved = null;
    const ctx = {
      focusLanes,
      presentSubs: ['agy','grok','claude','codex','kimi','zcode','opencode'].filter(id => svc[id + 'Present']),
      svc,
      persist: (v) => { saved = v; },
    };
    vm.createContext(ctx);
    for (const fn of ['knownLanes', 'focusOk', 'toggleLane']) vm.runInContext(extractFn(fn), ctx);
    return { ctx, getSaved: () => (saved ? Object.assign({}, saved) : null) };
  }

  // Only ["local"] was focused, then showLocal was disabled -> zero intersection with ["claude","codex"].
  const f1 = makeFocus(['local'], { claudePresent: true, codexPresent: true, localEnabled: false, hasComputeGpu: true });
  assert.equal(f1.ctx.focusOk('claude'), true);
  assert.equal(f1.ctx.focusOk('codex'), true);
  // Unticking claude from effective "all" leaves only codex.
  f1.ctx.toggleLane('claude');
  assert.deepEqual(f1.getSaved(), { lanes: 'codex', focus: '' });

  // ["claude", "gone"] with known ["claude", "codex"]: unticking claude must NOT leave ["gone"]!
  const f2 = makeFocus(['claude', 'gone'], { claudePresent: true, codexPresent: true });
  assert.equal(f2.ctx.focusOk('claude'), true);
  assert.equal(f2.ctx.focusOk('codex'), false);
  f2.ctx.toggleLane('claude');
  assert.deepEqual(f2.getSaved(), { lanes: '', focus: '' });

  // Ticking codex with ["claude", "gone"] normalizes to all (""), not "claude,gone,codex".
  const f3 = makeFocus(['claude', 'gone'], { claudePresent: true, codexPresent: true });
  f3.ctx.toggleLane('codex');
  assert.deepEqual(f3.getSaved(), { lanes: '', focus: '' });
});

// ── BAR-17: adviceChip uses AGY / USE AGY for Antigravity ───────────────────

test('BAR-17: adviceChip uses USE AGY and AGY for agy instead of falling back to "A"', () => {
  function evalAdvice(pick) {
    const ctx = {
      showAdvice: true,
      guidance: { count: 2, pick },
      urgent: '#f00',
      agyHot: '#60A5FA', claudeHot: '#FF8A4B', codexHot: '#2BE8B0', grokHot: '#FF6BB4', kimiHot: '#4FD6FF', zcodeHot: '#B8E356',
      pickBurning: () => false,
    };
    vm.createContext(ctx);
    vm.runInContext(extractFn('subName'), ctx);
    vm.runInContext(extractFn('subColor'), ctx);
    return vm.runInContext('(() => ' + extractPropBlock('adviceChip') + ')()', ctx);
  }
  const agy = evalAdvice('agy');
  assert.equal(agy.text, 'USE ANTIGRAVITY');
  assert.equal(agy.short, 'USE AGY');
  assert.equal(agy.third, 'AGY');
  assert.equal(agy.mult, 'A');

  const claude = evalAdvice('claude');
  assert.equal(claude.text, 'USE CLAUDE');
  assert.equal(claude.short, 'CLAUDE');
  assert.equal(claude.third, 'CLAUDE');
  assert.equal(claude.mult, 'C');
});

// ── BAR-18: emberClock.resting, vertical implicitHeight, button.fixedWidth ──

test('BAR-18: emberClock.resting gates localActive on showLocal; vertical geometry uses flames height and barSize fixedWidth', () => {
  assert.match(qml, /readonly property bool resting:\s*root\.idle\s*&&\s*!\(root\.showLocal\s*&&\s*root\.localActive\)/);
  assert.match(qml, /implicitHeight:\s*vertical\s*\?\s*\(flames\s*\?\s*flameSlotWidth\s*:\s*Style\.spaceReal\(configuredWidth\)\)\s*:\s*barSize/);
  assert.match(qml, /id:\s*button[\s\S]*?fixedWidth:\s*root\.vertical\s*\?\s*root\.barSize\s*:\s*root\.stripWidth/);
});

// ── Pace flames contrast floor on muted dark themes ─────────────────────────

test('Pace flames stay legible (>= 3.0:1) on dark muted themes and keep fire > cold > steady ordering', () => {
  function hexColor(h) {
    const clean = String(h).replace(/^#/, '');
    return {
      r: parseInt(clean.slice(0, 2), 16) / 255,
      g: parseInt(clean.slice(2, 4), 16) / 255,
      b: parseInt(clean.slice(4, 6), 16) / 255,
    };
  }
  const ctx = {
    themeColors: true,
    themePalette: {
      background: '#0b1b2b',
      foreground: '#b9b6a7',
      red: '#b9968f',
      blue: '#2b5e8f',
      bright_blue: '#4d6a94',
      cyan: '#638f92',
      green: '#708c8b',
      bright_green: '#84a6a5',
    },
    Qt: {
      color: hexColor,
      rgba: (r, g, b) => ({ r, g, b }),
    },
  };
  vm.createContext(ctx);
  for (const fn of ['mix', 'relLum', 'contrastOn', 'fadeTo', 'pickReadable']) {
    vm.runInContext(extractFn(fn), ctx);
  }
  const ground = hexColor('#0b1b2b');
  const fire = ctx.pickReadable(['red', 'bright_red'], '#ff5a4a', ground, 3.5);
  const blueBase = ctx.pickReadable(['blue', 'bright_blue', 'cyan', 'bright_cyan'], '#4aa8ff', ground, 3.5);
  const greenBase = ctx.pickReadable(['green', 'bright_green'], '#47d16c', ground, 3.5);
  const cold = ctx.fadeTo(blueBase, ground, Math.max(3.6, ctx.contrastOn(fire, ground) * 0.8));
  const steady = ctx.fadeTo(ctx.mix(greenBase, ground, 0.15), ground, Math.max(3.2, ctx.contrastOn(cold, ground) * 0.72));

  const cFire = ctx.contrastOn(fire, ground);
  const cCold = ctx.contrastOn(cold, ground);
  const cSteady = ctx.contrastOn(steady, ground);
  assert.ok(cFire > cCold && cCold > cSteady, `expected fire > cold > steady contrast, got ${cFire} / ${cCold} / ${cSteady}`);
  assert.ok(cSteady >= 3.0, `steady flame contrast must stay >= 3.0:1 on dark muted themes, got ${cSteady.toFixed(2)}`);
  assert.match(qml, /fillColor:\s*Util\.alpha\(pf\.tint,\s*0\.22\)/);
  assert.match(qml, /strokeWidth:\s*1\.25/);
});

test('Stop-clock chip, HEX offload autopilot, and swap-thrash guard pure helpers behave accurately', () => {
  const ctx = {};
  vm.createContext(ctx);
  for (const fn of ['stopClockChip', 'hexOffloadInfo', 'hexThrashInfo', 'guideBlocked']) {
    vm.runInContext(extractFn(fn), ctx);
  }
  const clock = (ms) => 'T+' + Math.round((ms - NOW) / 60e3) + 'm';

  // Stop-clock picks soonest actionable (<12h) non-over, non-acked stopAtMs.
  const chip = ctx.stopClockChip([
    { id: 'claude', label: 'CLAUDE', pace: { stopAtMs: NOW + 3 * HOUR, resetsMs: NOW + 2 * DAY }, live: { spent: false, over: false }, ack: false },
    { id: 'codex', label: 'CODEX', pace: { stopAtMs: NOW + 45 * 60e3, resetsMs: NOW + 2 * DAY }, live: { spent: false, over: false }, ack: false },
    { id: 'grok', label: 'GROK', pace: { stopAtMs: NOW + 20 * 60e3, resetsMs: NOW + 2 * DAY }, live: { spent: false, over: true }, ack: false },
    { id: 'kimi', label: 'KIMI', pace: { stopAtMs: NOW + 15 * HOUR, resetsMs: NOW + 5 * DAY }, live: { spent: false, over: false }, ack: false },
  ], NOW, clock, '#f5a623');
  assert.equal(chip.text, 'CODEX PAUSE BY T+45m');
  assert.equal(chip.short, 'PAUSE T+45m');
  assert.equal(chip.key, 'codex|stop');
  assert.equal(chip.advice, false, '<1h stop clock pulses');

  // >1h away stop clock stays calm (advice: true)
  const calmStop = ctx.stopClockChip([
    { id: 'claude', label: 'CLAUDE', pace: { stopAtMs: NOW + 3 * HOUR, resetsMs: NOW + 2 * DAY }, live: { spent: false, over: false }, ack: false },
  ], NOW, clock, '#f5a623');
  assert.equal(calmStop.advice, true);

  // Acked stop clock stays hidden
  assert.equal(ctx.stopClockChip([
    { id: 'claude', label: 'CLAUDE', pace: { stopAtMs: NOW + 3 * HOUR, resetsMs: NOW + 2 * DAY }, live: { spent: false, over: false }, ack: true },
  ], NOW, clock, '#f5a623'), null);

  // hexOffloadInfo: ready only when online, warm model loaded, inflight==0, GPU<60%
  assert.deepEqual(Object.assign({}, ctx.hexOffloadInfo(true, [{ name: 'qwen3-coder:30b', vramGb: 18 }], { inflight: 0 }, { busyPct: 20 })),
    { ready: true, model: 'qwen3-coder:30b', vramGb: 18 });
  assert.equal(ctx.hexOffloadInfo(true, [{ name: 'qwen3-coder:30b' }], { inflight: 1 }, { busyPct: 10 }).ready, false);
  assert.equal(ctx.hexOffloadInfo(true, [{ name: 'qwen3-coder:30b' }], { inflight: 0 }, { busyPct: 85 }).ready, false);
  assert.equal(ctx.hexOffloadInfo(false, [{ name: 'qwen3-coder:30b' }], { inflight: 0 }, {}).ready, false);
  assert.equal(ctx.hexOffloadInfo(true, [], { inflight: 0 }, {}).ready, false);

  // hexThrashInfo: detects thrash at >= max(6, windowHours) and names longest-warm anchor model
  const thr = ctx.hexThrashInfo(18, { 'model-a': 3_600_000, 'model-b': 18_000_000 }, 720);
  assert.equal(thr.thrashing, true);
  assert.equal(thr.threshold, 12);
  assert.equal(thr.anchorId, 'model-b');
  assert.equal(thr.anchorMs, 18_000_000);
  assert.equal(ctx.hexThrashInfo(5, { 'model-a': 3_600_000 }, 300).thrashing, false);

  // guideBlocked blocks any provider tagged on hot session heat, and defaults untagged heat to claude
  assert.equal(ctx.guideBlocked('codex', false, { hot: true, agent: 'codex' }), true);
  assert.equal(ctx.guideBlocked('claude', false, { hot: true, agent: 'codex' }), false);
  assert.equal(ctx.guideBlocked('claude', false, { hot: true }), true);
  assert.equal(ctx.guideBlocked('codex', false, { hot: true }), false);
});
