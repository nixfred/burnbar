// Regression and contract tests for Service.qml and manifest.json covering
// SVC-1 through SVC-12 (shell quoting, manifest defaults/schema parity,
// settings sync gating, URL canonicalization, single-clear probe lifecycle,
// stderr isolation + SIGKILL escalation, agyQuotaPace pairing, live reload
// handlers, and bucket/numeric validation).
const { test } = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const { spawnSync, spawn } = require('node:child_process');

const serviceSrc = fs.readFileSync('Service.qml', 'utf8');
const barWidgetSrc = fs.readFileSync('BarWidget.qml', 'utf8');
const manifest = JSON.parse(fs.readFileSync('manifest.json', 'utf8'));

function extractFunc(src, name) {
  const re = new RegExp(`function\\s+${name}\\s*\\(`);
  const m = re.exec(src);
  assert.ok(m, `expected to find function ${name} in Service.qml`);
  const start = m.index;
  const open = src.indexOf('{', start);
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    const ch = src[i];
    if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) return src.slice(start, i + 1);
    }
  }
  throw new Error(`unbalanced braces in function ${name}`);
}

function extractEnclosingBlock(src, anchor) {
  const idx = src.indexOf(anchor);
  assert.ok(idx >= 0, `expected to find block anchor: ${anchor}`);
  const braceStart = src.lastIndexOf('{', idx);
  assert.ok(braceStart >= 0, `expected opening brace before ${anchor}`);
  let depth = 0;
  for (let i = braceStart; i < src.length; i++) {
    if (src[i] === '{') depth++;
    else if (src[i] === '}') {
      depth--;
      if (depth === 0) return src.slice(braceStart, i + 1);
    }
  }
  throw new Error(`unbalanced braces for block ${anchor}`);
}

function extractFollowingBlock(src, anchor) {
  const idx = src.indexOf(anchor);
  assert.ok(idx >= 0, `expected to find block anchor: ${anchor}`);
  const braceStart = src.indexOf('{', idx);
  assert.ok(braceStart >= 0, `expected opening brace after ${anchor}`);
  let depth = 0;
  for (let i = braceStart; i < src.length; i++) {
    if (src[i] === '{') depth++;
    else if (src[i] === '}') {
      depth--;
      if (depth === 0) return src.slice(braceStart, i + 1);
    }
  }
  throw new Error(`unbalanced braces for block ${anchor}`);
}

function makeFakeBinDir(extraScripts = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'burnbar-svc-test-'));
  for (const tool of ['bash', 'setsid', 'sleep', 'kill']) {
    const which = spawnSync('which', [tool], { encoding: 'utf8' });
    if (which.status === 0 && which.stdout.trim()) {
      fs.symlinkSync(which.stdout.trim(), path.join(dir, tool));
    }
  }
  for (const [name, content] of Object.entries(extraScripts)) {
    const p = path.join(dir, name);
    fs.writeFileSync(p, content, { mode: 0o755 });
  }
  return dir;
}

// ── SVC-1: refreshLimits() shell quoting ────────────────────────────────────
test('SVC-1: refreshLimits passes cmd as positional $1, preserves exit 127, avoids outer expansion', () => {
  const fnSrc = extractFunc(serviceSrc, 'refreshLimits');
  assert.doesNotMatch(fnSrc, /JSON\.stringify\s*\(\s*cmd\s*\)/,
    'refreshLimits must not interpolate JSON.stringify(cmd) into outer bash -c');

  const limitsRefresher = { running: false, launched: true, command: null };
  const limitsWatchdog = { restarted: 0, restart() { this.restarted++; } };
  const limitsKillTimer = { stopped: 0, stop() { this.stopped++; } };
  const root = {
    claudePresent: true,
    codexPresent: true,
    agyPresent: true,
    ready: true,
    limitsEverTried: false,
    limitsRefreshUnavailable: false,
  };
  const ctx = {
    root,
    limitsRefresher,
    limitsWatchdog,
    limitsKillTimer,
    limitsRefreshUnavailable: false,
  };
  vm.createContext(ctx);
  vm.runInContext(fnSrc, ctx);
  ctx.refreshLimits();

  assert.ok(Array.isArray(limitsRefresher.command), 'command must be an argv array');
  assert.equal(limitsRefresher.command[0], 'bash');
  assert.equal(limitsRefresher.command[1], '-c');
  assert.equal(limitsRefresher.command[3], '_');
  assert.match(limitsRefresher.command[2], /setsid bash -c "\$1"/);
  assert.equal(limitsRefresher.running, true);
  assert.equal(limitsWatchdog.restarted, 1);
  assert.equal(limitsKillTimer.stopped, 1);

  // Live bash test 1: missing omarchy-agent-usage-update MUST exit 127.
  const emptyBin = makeFakeBinDir();
  try {
    const res = spawnSync(limitsRefresher.command[0], limitsRefresher.command.slice(1), {
      env: { PATH: emptyBin, HOME: emptyBin, OMARCHY_PATH: '/nonexistent' },
      encoding: 'utf8',
    });
    assert.equal(res.status, 127, `expected exit 127 when updater missing, got ${res.status} (stderr: ${res.stderr})`);
  } finally {
    fs.rmSync(emptyBin, { recursive: true, force: true });
  }

  // Live bash test 2: custom exit code propagates through rc=$?; ...; exit $rc,
  // and OMARCHY_PATH containing shell metacharacters is NOT double-expanded.
  const markerFile = path.join(os.tmpdir(), `burnbar-svc1-inject-${process.pid}`);
  const fakeBin = makeFakeBinDir({
    'omarchy-agent-usage-update': '#!/usr/bin/env bash\nexit 42\n',
  });
  try {
    const hostilePath = `/nonexistent/$(touch ${markerFile})`;
    const res = spawnSync(limitsRefresher.command[0], limitsRefresher.command.slice(1), {
      env: { PATH: fakeBin, HOME: fakeBin, OMARCHY_PATH: hostilePath },
      encoding: 'utf8',
    });
    assert.equal(res.status, 42, `expected updater exit 42 to propagate, got ${res.status}`);
    assert.equal(fs.existsSync(markerFile), false, 'OMARCHY_PATH must never undergo command substitution');
  } finally {
    fs.rmSync(fakeBin, { recursive: true, force: true });
    fs.rmSync(markerFile, { force: true });
  }
});

test('SVC-1: refreshLimits SIGTERM trap exits 143 and terminates setsid process group', async () => {
  const fnSrc = extractFunc(serviceSrc, 'refreshLimits');
  const limitsRefresher = { running: false, launched: true, command: null };
  const ctx = {
    root: { claudePresent: true, codexPresent: false, agyPresent: false, ready: true, limitsEverTried: false },
    limitsRefresher,
    limitsWatchdog: { restart() {} },
    limitsKillTimer: { stop() {} },
    limitsRefreshUnavailable: false,
  };
  vm.createContext(ctx);
  vm.runInContext(fnSrc, ctx);
  ctx.refreshLimits();

  const pidFile = path.join(os.tmpdir(), `burnbar-svc1-pid-${process.pid}`);
  const fakeBin = makeFakeBinDir({
    'omarchy-agent-usage-update': `#!/usr/bin/env bash\nsleep 30 &\necho $! > "${pidFile}"\nwait\n`,
  });
  try {
    const child = spawn(limitsRefresher.command[0], limitsRefresher.command.slice(1), {
      env: { PATH: fakeBin, HOME: fakeBin },
      stdio: 'ignore',
    });
    // Wait for child script to write grandchild pid
    const deadline = Date.now() + 3000;
    while (!fs.existsSync(pidFile) && Date.now() < deadline) {
      await new Promise(r => setTimeout(r, 25));
    }
    assert.ok(fs.existsSync(pidFile), 'fake updater did not start');
    const grandPid = parseInt(fs.readFileSync(pidFile, 'utf8').trim(), 10);
    assert.ok(grandPid > 0);

    const exitCode = await new Promise((resolve) => {
      child.on('exit', (code, sig) => resolve(code !== null ? code : sig));
      child.kill('SIGTERM');
    });
    assert.equal(exitCode, 143);

    // Give kernel a brief moment to reap the process group
    await new Promise(r => setTimeout(r, 100));
    let alive = true;
    try { process.kill(grandPid, 0); } catch { alive = false; }
    assert.equal(alive, false, 'grandchild in setsid process group must be terminated on SIGTERM');
  } finally {
    fs.rmSync(fakeBin, { recursive: true, force: true });
    fs.rmSync(pidFile, { force: true });
  }
});

// ── SVC-2 / PNL-6 / PNL-12: manifest.json defaults/schema parity ───────────
test('SVC-2: manifest.json defaults and schema are 1:1 with matching values and fresh descriptions', () => {
  const { defaults, schema } = manifest.barWidget;
  assert.equal(defaults.stretch, false);
  assert.equal(defaults.width, 150);
  assert.equal(defaults.showLocal, true);
  assert.equal(defaults.showAccounts, true);
  assert.equal(defaults.bars, 12);
  assert.equal(defaults.localCells, 9);
  assert.equal(defaults.look, 'strip');
  assert.equal(defaults.hero, 'budget');
  assert.equal(defaults.glow, 'pace');
  assert.equal(defaults.advice, true);
  assert.equal(defaults.showSession, false);
  assert.equal(defaults.maxPerLane, 10);

  const byKey = new Map();
  for (const entry of schema) {
    assert.ok(!byKey.has(entry.key), `duplicate schema key: ${entry.key}`);
    assert.notEqual(entry.defaultValue, undefined, `schema key ${entry.key} is missing defaultValue`);
    byKey.set(entry.key, entry);
  }

  assert.equal(byKey.get('showSession').defaultValue, false);
  assert.equal(byKey.get('maxPerLane').defaultValue, 10);
  assert.equal(byKey.get('stretch').defaultValue, false);
  assert.equal(byKey.get('width').defaultValue, 150);

  const defaultKeys = Object.keys(defaults).sort();
  const schemaKeys = Array.from(byKey.keys()).sort();
  assert.deepEqual(defaultKeys, schemaKeys, 'barWidget.defaults keys must exactly match barWidget.schema keys');

  for (const key of schemaKeys) {
    assert.deepEqual(defaults[key], byKey.get(key).defaultValue,
      `defaults.${key} (${JSON.stringify(defaults[key])}) != schema.${key}.defaultValue (${JSON.stringify(byKey.get(key).defaultValue)})`);
  }

  // Descriptions must reflect current agents and hex endpoints.
  const maxPerLaneDesc = byKey.get('maxPerLane').description.toLowerCase();
  for (const needle of ['agy', 'kimi', 'zcode']) {
    assert.ok(maxPerLaneDesc.includes(needle), `maxPerLane description missing ${needle}`);
  }
  const limitsDesc = byKey.get('limitsRefreshSec').description.toLowerCase();
  for (const needle of ['agy', 'kimi', 'zcode']) {
    assert.ok(limitsDesc.includes(needle), `limitsRefreshSec description missing ${needle}`);
  }
  const hexDesc = byKey.get('hexUrl').description;
  for (const ep of ['/api/ps', '/api/tags', '/api/version', '/_meter/usage']) {
    assert.ok(hexDesc.includes(ep), `hexUrl description missing ${ep}`);
  }

  // Clamps in Service.qml and BarWidget.qml must remain byte-identical to manifest.
  const barsEntry = byKey.get('bars');
  const localCellsEntry = byKey.get('localCells');
  const wantBars = `boundedInt("bars", ${defaults.bars}, ${barsEntry.min}, ${barsEntry.max})`;
  const wantLocal = `boundedInt("localCells", ${defaults.localCells}, ${localCellsEntry.min}, ${localCellsEntry.max})`;
  assert.ok(serviceSrc.includes(wantBars), `Service.qml missing ${wantBars}`);
  assert.ok(barWidgetSrc.includes(wantBars), `BarWidget.qml missing ${wantBars}`);
  assert.ok(serviceSrc.includes(wantLocal), `Service.qml missing ${wantLocal}`);
  assert.ok(barWidgetSrc.includes(wantLocal), `BarWidget.qml missing ${wantLocal}`);
});

// ── SVC-3: settingsSynced startup gate & in-flight local probe guards ──────
test('SVC-3: settingsSynced gates startup timers and disables/cancels local probes cleanly', () => {
  assert.match(serviceSrc, /property bool settingsSynced:\s*false/);
  assert.match(serviceSrc, /interval:\s*500[\s\S]{0,120}running:\s*!root\.settingsSynced[\s\S]{0,120}onTriggered:\s*root\.settingsSynced\s*=\s*true/);
  assert.match(serviceSrc, /interval:\s*root\.intervalSec \* 1000[\s\S]{0,80}running:\s*root\.settingsSynced/);
  assert.match(serviceSrc, /interval:\s*300000[\s\S]{0,80}running:\s*root\.settingsSynced && root\.localEnabled/);
  assert.match(serviceSrc, /interval:\s*root\.localRefreshMs[\s\S]{0,80}running:\s*root\.settingsSynced && root\.localEnabled && root\.hasComputeGpu/);
  assert.match(serviceSrc, /id:\s*strataPreProbeTimer[\s\S]{0,120}interval:\s*30000[\s\S]{0,80}running:\s*root\.strataPreProbeNeeded/);

  // onLocalEnabledChanged stops watchdogs, kills running probes, runs collect() when synced,
  // and gates discoverGpu() on settingsSynced.
  const localChangedBlock = extractFollowingBlock(serviceSrc, 'onLocalEnabledChanged:');
  assert.match(localChangedBlock, /localWatchdog\.stop\(\)/);
  assert.match(localChangedBlock, /gpuDiscover\.running[\s\S]{0,60}gpuDiscover\.signal\(15\)/);
  assert.match(localChangedBlock, /localProbe\.running[\s\S]{0,60}localProbe\.signal\(15\)/);
  assert.match(localChangedBlock, /if\s*\(\s*root\.settingsSynced\s*\)\s*root\.collect\(\)/);
  assert.match(localChangedBlock, /else if\s*\(\s*root\.settingsSynced\s*\)\s*\{\s*discoverGpu\(\)/);

  // Guard in applyGpuDiscover and applyLocal prevents resurrecting cleared telemetry.
  const gpuBlock = extractEnclosingBlock(serviceSrc, 'id: gpuDiscover');
  const probeBlock = extractEnclosingBlock(serviceSrc, 'id: localProbe');
  assert.match(gpuBlock, /onExited:[\s\S]{0,140}if\s*\(\s*!root\.localEnabled\s*\)/);
  assert.match(probeBlock, /onExited:[\s\S]{0,200}if\s*\(\s*!root\.localEnabled && !root\.strataPreProbeNeeded\s*\)/);

  const root = {
    localEnabled: false,
    hasComputeGpu: false,
    hasComputeGpuChecked: true,
    computeGpuReason: 'local lane disabled',
    localOnline: false,
    localLoad: 0,
    localError: 'local lane disabled',
    cleared: 0,
    polled: 0,
    collected: 0,
    pushed: 0,
    clearLocalTelemetry() { this.cleared++; },
    pollLocal() { this.polled++; },
    collect() { this.collected++; },
    pushLocalSample() { this.pushed++; },
  };
  const ctx = { root };
  vm.createContext(ctx);
  vm.runInContext(extractFunc(serviceSrc, 'num'), ctx);
  vm.runInContext(extractFunc(serviceSrc, 'applyGpuDiscover'), ctx);
  vm.runInContext(extractFunc(serviceSrc, 'applyLocal'), ctx);

  ctx.applyGpuDiscover(JSON.stringify({ hasGpu: true, gpuName: 'RTX 5090', backend: 'nvidia' }));
  ctx.applyLocal(JSON.stringify({ online: true, load: 90, modelCount: 1, model: 'qwen', powerW: 250 }));

  assert.equal(root.hasComputeGpu, false, 'applyGpuDiscover must not resurrect hasComputeGpu when !localEnabled');
  assert.equal(root.localOnline, false, 'applyLocal must not resurrect localOnline when !localEnabled');
  assert.equal(root.localLoad, 0);
  assert.equal(root.localError, 'local lane disabled');
  assert.equal(root.cleared, 0);
  assert.equal(root.polled, 0);
  assert.equal(root.collected, 0);
  assert.equal(root.pushed, 0);
});

// ── SVC-4: normUrl(u, allowImplicitHttp) and sameBoxAsHex ──────────────────
test('SVC-4: normUrl canonicalizes scheme, host, loopback, trailing dot/slash, default ports', () => {
  assert.match(serviceSrc, /readonly property bool sameBoxAsHex:/);
  assert.match(serviceSrc, /normUrl\(hexUrl,\s*false\)/);
  assert.match(serviceSrc, /normUrl\(ollamaUrl,\s*true\)/);

  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(extractFunc(serviceSrc, 'normUrl'), ctx);
  const { normUrl } = ctx;
  const sameBox = (hexUrl, ollamaUrl) => {
    const h = normUrl(hexUrl, false);
    return h !== '' && h === normUrl(ollamaUrl, true);
  };

  // Explicit scheme required for hexUrl (allowImplicitHttp=false)
  assert.equal(normUrl('', false), '');
  assert.equal(normUrl('hex:11434', false), '');
  assert.equal(normUrl('127.0.0.1:11434', false), '');
  assert.equal(normUrl('ftp://hex:11434', false), '');
  assert.equal(normUrl('http:hex:11434', false), '');
  assert.equal(normUrl('http://', false), '');
  assert.equal(normUrl('http://hex:0', false), '');
  assert.equal(normUrl('http://hex:99999', false), '');
  assert.equal(normUrl('http://hex:abc', false), '');
  assert.equal(sameBox('hex:11434', 'hex:11434'), false);
  assert.equal(sameBox('', ''), false);
  assert.equal(sameBox('   ', '   '), false);

  // Implicit http:// for ollamaUrl (allowImplicitHttp=true)
  assert.equal(normUrl('hex:11434', true), 'http://hex:11434');
  assert.equal(normUrl('127.0.0.1:11434', true), 'http://localhost:11434');
  assert.equal(normUrl('[::1]:11434', true), 'http://localhost:11434');
  assert.equal(normUrl('::1', true), 'http://localhost');
  assert.equal(normUrl('http:hex:11434', true), '');

  // Equivalent forms must match
  assert.equal(sameBox('http://hex:11434', 'hex:11434'), true);
  assert.equal(sameBox('HTTP://HEX.:80/', 'http://hex'), true);
  assert.equal(sameBox('https://HEX.LOCAL.:443/Ollama///', 'https://hex.local/ollama'), true);
  assert.equal(sameBox('http://127.0.0.1:11434', 'http://localhost:11434/'), true);
  assert.equal(sameBox('http://[::1]:11434', 'http://127.0.0.1:11434'), true);
  assert.equal(sameBox('http://::1', 'localhost:80'), true);
  assert.equal(sameBox('http://localhost.:80/', '[::1]'), true);
  assert.equal(sameBox('https://[::1]:443', 'https://127.0.0.1./'), true);

  // Non-equivalent forms must not match
  assert.equal(sameBox('https://localhost:443', 'http://localhost:80'), false);
  assert.equal(sameBox('http://hex:11434', 'http://hex:11435'), false);
  assert.equal(sameBox('http://hex:11434/a', 'http://hex:11434/b'), false);
  assert.equal(sameBox('http://[fd00::1]:11434', 'http://[fd00::2]:11434'), false);
  assert.equal(normUrl('http://[fd00::1]:11434/', false), 'http://[fd00::1]:11434');

  // Pinning localRuntime to "strata" must not merge into HEX, and neither
  // must an auto-detected Strata: sameBoxAsHex releases on the strataDetected
  // latch, which a Strata-only pre-probe sets while the lane is suppressed
  // (the resolved localRuntimeName alone could never be set from there).
  assert.match(serviceSrc, /localRuntimeSetting !== "strata"\s*&&\s*!strataDetected\s*&&\s*h !== ""\s*&&\s*h === normUrl\(ollamaUrl,\s*true\)/);
  assert.match(serviceSrc, /readonly property bool strataPreProbeNeeded:[\s\S]{0,240}sameBoxAsHex && localRuntimeSetting === "auto" && !strataPreProbeBlocked/);
  const pollLocalSrc = extractFunc(serviceSrc, 'pollLocal');
  assert.match(pollLocalSrc, /if \(!root\.localEnabled && !root\.strataPreProbeNeeded\) return/);
  assert.match(pollLocalSrc, /if \(!root\.hasComputeGpu && root\.localEnabled\) return/);
  const probeBlock = extractEnclosingBlock(serviceSrc, 'id: localProbe');
  assert.match(probeBlock, /"--runtime", root\.localEnabled \? root\.localRuntimeSetting : "strata"/);
  assert.match(serviceSrc, /root\.strataDetected = data\.runtime === "strata" && data\.online === true/);
  assert.match(serviceSrc, /id:\s*strataPreProbeTimer[\s\S]{0,120}interval:\s*30000[\s\S]{0,80}running:\s*root\.strataPreProbeNeeded/);

  // applyLocal must not overwrite a suppressed lane when pre-probe stays
  // offline or when strataDetected drops back to false (re-engaging sameBoxAsHex),
  // and must block further pre-probes once a host proves GPU-less or remote.
  const preState = {
    strataDetected: false,
    strataPreProbeNeeded: true,
    strataPreProbeBlocked: false,
    sameBox: true,
    get localEnabled() { return !this.sameBox || this.strataDetected; },
    hasComputeGpu: false,
    localOnline: false,
    localRuntimeName: '',
    localError: 'tracked by hex card',
    localModel: '',
    pushed: 0,
    collected: 0,
    cleared: 0,
    clearLocalTelemetry() { this.cleared++; },
    pushLocalSample() { this.pushed++; },
    collect() { this.collected++; },
  };
  const preCtx = { root: preState };
  vm.createContext(preCtx);
  vm.runInContext(extractFunc(serviceSrc, 'num'), preCtx);
  vm.runInContext(extractFunc(serviceSrc, 'applyLocal'), preCtx);

  // Malformed pre-probe output leaves suppressed lane untouched.
  preCtx.applyLocal('not-json');
  assert.equal(preState.cleared, 0);
  assert.equal(preState.localError, 'tracked by hex card');
  assert.equal(preState.pushed, 0);

  // Offline pre-probe leaves suppressed lane untouched.
  preCtx.applyLocal(JSON.stringify({
    online: false, runtime: 'strata', hasGpu: true, error: 'Connection refused',
  }));
  assert.equal(preState.hasComputeGpu, false);
  assert.equal(preState.localError, 'tracked by hex card');
  assert.equal(preState.localRuntimeName, '');
  assert.equal(preState.strataPreProbeBlocked, false);
  assert.equal(preState.pushed, 0);

  // GPU-less or remote host blocks future pre-probes.
  preCtx.applyLocal(JSON.stringify({
    online: false, runtime: 'strata', hasGpu: false, remote: true, error: 'localhost only',
  }));
  assert.equal(preState.strataPreProbeBlocked, true);
  assert.equal(preState.hasComputeGpu, false);

  // Transitioning from detected Strata back to Ollama while sameBox is true
  // flips localEnabled -> false and returns without writing Ollama telemetry.
  preState.strataPreProbeBlocked = false;
  preState.strataDetected = true;
  preCtx.applyLocal(JSON.stringify({
    online: true, runtime: 'ollama', hasGpu: true, modelCount: 1, model: 'llama', load: 50,
  }));
  assert.equal(preState.strataDetected, false);
  assert.equal(preState.localEnabled, false);
  assert.equal(preState.hasComputeGpu, false);
  assert.equal(preState.localOnline, false);
  assert.equal(preState.localRuntimeName, '');
  assert.equal(preState.collected, 0);
});

// ── SVC-5: single-clear probe lifecycle & applyLocal num() safety ──────────
test('SVC-5: localProbe and gpuDiscover clear/apply exactly once and never clobber localError', () => {
  const probeBlock = extractEnclosingBlock(serviceSrc, 'id: localProbe');
  const gpuBlock = extractEnclosingBlock(serviceSrc, 'id: gpuDiscover');
  for (const [label, blk] of [['localProbe', probeBlock], ['gpuDiscover', gpuBlock]]) {
    assert.match(blk, /property bool timedOut:\s*false/, `${label} must track timedOut`);
    assert.match(blk, /property string stdoutBuf:\s*""/, `${label} must track stdoutBuf`);
  }

  // Simulate localProbe finishRun directly from Service.qml
  function makeLocalProbeHarness() {
    const calls = { clear: [], apply: [] };
    const root = {
      localEnabled: true,
      clearLocalTelemetry(reason) { calls.clear.push(reason); },
      applyLocal(raw) { calls.apply.push(raw); },
    };
    const localProbe = {
      running: true,
      launched: true,
      timedOut: false,
      exited: false,
      exitCode: 0,
      streamDone: false,
      stdoutBuf: '',
      settled: false,
      signals: [],
      signal(s) { this.signals.push(s); },
    };
    const ctx = {
      root,
      localProbe,
      get timedOut() { return localProbe.timedOut; },
      get exited() { return localProbe.exited; },
      get exitCode() { return localProbe.exitCode; },
      get streamDone() { return localProbe.streamDone; },
      get stdoutBuf() { return localProbe.stdoutBuf; },
      get settled() { return localProbe.settled; },
      set settled(v) { localProbe.settled = v; },
    };
    vm.createContext(ctx);
    vm.runInContext(extractFunc(probeBlock, 'finishRun'), ctx);
    localProbe.finishRun = ctx.finishRun;
    return { root, localProbe, calls };
  }

  // Case 1: Watchdog timeout followed by empty stdout + exit 143 -> 1 clear, error preserved
  {
    const { root, localProbe, calls } = makeLocalProbeHarness();
    // Watchdog fires
    localProbe.timedOut = true;
    localProbe.signal(15);
    if (!localProbe.settled && root.localEnabled) {
      localProbe.settled = true;
      root.clearLocalTelemetry('local probe timed out');
    }
    // Empty stdout closes
    localProbe.stdoutBuf = '';
    localProbe.streamDone = true;
    localProbe.finishRun();
    // Process exits with 143
    localProbe.exited = true;
    localProbe.exitCode = 143;
    localProbe.finishRun();

    assert.deepEqual(calls.clear, ['local probe timed out']);
    assert.deepEqual(calls.apply, []);
  }

  // Case 2: Non-zero exit with empty stdout, streamFinished BEFORE onExited
  {
    const { localProbe, calls } = makeLocalProbeHarness();
    localProbe.stdoutBuf = '';
    localProbe.streamDone = true;
    localProbe.finishRun();
    localProbe.exited = true;
    localProbe.exitCode = 1;
    localProbe.finishRun();
    assert.deepEqual(calls.clear, ['local probe exited 1']);
    assert.deepEqual(calls.apply, []);
  }

  // Case 3: Non-zero exit with empty stdout, onExited BEFORE streamFinished
  {
    const { localProbe, calls } = makeLocalProbeHarness();
    localProbe.exited = true;
    localProbe.exitCode = 2;
    localProbe.finishRun();
    localProbe.stdoutBuf = '';
    localProbe.streamDone = true;
    localProbe.finishRun();
    assert.deepEqual(calls.clear, ['local probe exited 2']);
    assert.deepEqual(calls.apply, []);
  }

  // Case 4: Exit 0 with valid JSON, both event orderings -> 1 apply, 0 clears
  for (const order of ['stream-first', 'exit-first']) {
    const { localProbe, calls } = makeLocalProbeHarness();
    if (order === 'stream-first') {
      localProbe.stdoutBuf = '{"online":true}';
      localProbe.streamDone = true;
      localProbe.finishRun();
      localProbe.exited = true;
      localProbe.exitCode = 0;
      localProbe.finishRun();
    } else {
      localProbe.exited = true;
      localProbe.exitCode = 0;
      localProbe.finishRun();
      localProbe.stdoutBuf = '{"online":true}';
      localProbe.streamDone = true;
      localProbe.finishRun();
    }
    assert.deepEqual(calls.apply, ['{"online":true}'], order);
    assert.deepEqual(calls.clear, [], order);
  }

  // Same single-clear / single-apply verification for gpuDiscover.finishRun
  function makeGpuDiscoverHarness() {
    const calls = { clear: [], apply: [] };
    const root = {
      localEnabled: true,
      hasComputeGpu: true,
      hasComputeGpuChecked: false,
      computeGpuReason: '',
      localReady: false,
      clearLocalTelemetry(reason) { calls.clear.push(reason); },
      applyGpuDiscover(raw) { calls.apply.push(raw); },
    };
    const gpuDiscover = {
      timedOut: false,
      exited: false,
      exitCode: 0,
      streamDone: false,
      stdoutBuf: '',
      settled: false,
    };
    const ctx = {
      root,
      gpuDiscover,
      get timedOut() { return gpuDiscover.timedOut; },
      get exited() { return gpuDiscover.exited; },
      get exitCode() { return gpuDiscover.exitCode; },
      get streamDone() { return gpuDiscover.streamDone; },
      get stdoutBuf() { return gpuDiscover.stdoutBuf; },
      get settled() { return gpuDiscover.settled; },
      set settled(v) { gpuDiscover.settled = v; },
    };
    vm.createContext(ctx);
    vm.runInContext(extractFunc(gpuBlock, 'finishRun'), ctx);
    gpuDiscover.finishRun = ctx.finishRun;
    return { root, gpuDiscover, calls };
  }

  // gpuDiscover non-zero exit with empty stdout (stream-first) -> single clear, exact exit code
  {
    const { root, gpuDiscover, calls } = makeGpuDiscoverHarness();
    gpuDiscover.stdoutBuf = '';
    gpuDiscover.streamDone = true;
    gpuDiscover.finishRun();
    gpuDiscover.exited = true;
    gpuDiscover.exitCode = 7;
    gpuDiscover.finishRun();
    assert.deepEqual(calls.clear, ['GPU discovery exited 7']);
    assert.deepEqual(calls.apply, []);
    assert.equal(root.computeGpuReason, 'GPU discovery exited 7');
  }

  // gpuDiscover timeout -> single clear, reason not clobbered by empty stdout or exit 143
  {
    const { root, gpuDiscover, calls } = makeGpuDiscoverHarness();
    gpuDiscover.timedOut = true;
    gpuDiscover.settled = true;
    root.computeGpuReason = 'GPU discovery timed out';
    root.clearLocalTelemetry(root.computeGpuReason);
    gpuDiscover.stdoutBuf = '';
    gpuDiscover.streamDone = true;
    gpuDiscover.finishRun();
    gpuDiscover.exited = true;
    gpuDiscover.exitCode = 143;
    gpuDiscover.finishRun();
    assert.deepEqual(calls.clear, ['GPU discovery timed out']);
    assert.deepEqual(calls.apply, []);
  }
});

test('SVC-5: applyLocal uses num() so non-numeric fields never poison localPeakPowerW with NaN', () => {
  const applyLocalSrc = extractFunc(serviceSrc, 'applyLocal');
  assert.doesNotMatch(applyLocalSrc, /Number\(\s*data\./,
    'applyLocal must use num(data.x) instead of raw Number(data.x || 0)');

  const root = {
    localEnabled: true,
    localThreshold: 8,
    localCells: 9,
    localHistory: [],
    localPowerHistory: [],
    localTimeHistory: [],
    localPeakLoad: 0,
    localPeakPowerW: 0,
    localPulse: 0,
    localOnline: false,
    localPowerW: 0,
  };
  const ctx = { root };
  vm.createContext(ctx);
  vm.runInContext(extractFunc(serviceSrc, 'num'), ctx);
  vm.runInContext(extractFunc(serviceSrc, 'pushLocalSample'), ctx);
  vm.runInContext(extractFunc(serviceSrc, 'clearLocalTelemetry'), ctx);
  vm.runInContext(applyLocalSrc, ctx);
  root.pushLocalSample = ctx.pushLocalSample;
  root.clearLocalTelemetry = ctx.clearLocalTelemetry;

  // First a healthy reading sets peaks.
  ctx.applyLocal(JSON.stringify({
    online: true, load: 55, cpu: 20, gpu: 55, modelCount: 1, model: 'qwen',
    powerW: 120.5, powerLimitW: 300, tempC: 65, vramUsedMb: 4000, vramTotalMb: 16000,
    vramModelsMb: 3500, clockMhz: 2100, clockMaxMhz: 2500, fanPct: 40, gpuRailW: 95,
  }));
  assert.equal(root.localPeakPowerW, 120.5);
  assert.equal(root.localPeakLoad, 55);

  // Next a toxic payload with non-numeric strings / Infinity / booleans / objects.
  ctx.applyLocal(JSON.stringify({
    online: true, load: 'bad', cpu: 'NaN', gpu: 'Infinity', modelCount: 'nope',
    powerW: 'not-a-watt', powerLimitW: {}, tempC: 'hot', vramUsedMb: 'x',
    vramTotalMb: true, vramModelsMb: null, clockMhz: 'inf', clockMaxMhz: [],
    fanPct: -10, gpuRailW: 'err',
  }));
  assert.equal(root.localLoad, 0);
  assert.equal(root.localCpu, 0);
  assert.equal(root.localGpu, 0);
  assert.equal(root.localModelCount, 0);
  assert.equal(root.localPowerW, 0);
  assert.equal(root.localPowerLimitW, 0);
  assert.equal(root.localTempC, 0);
  assert.equal(root.localVramUsedMb, 0);
  assert.equal(root.localVramTotalMb, 0);
  assert.equal(root.localVramModelsMb, 0);
  assert.equal(root.localClockMhz, 0);
  assert.equal(root.localClockMaxMhz, 0);
  assert.equal(root.localFanPct, 0);
  assert.equal(root.localGpuRailW, 0);
  assert.ok(Number.isFinite(root.localPeakPowerW) && root.localPeakPowerW === 120.5,
    `localPeakPowerW was poisoned: ${root.localPeakPowerW}`);
  assert.ok(Number.isFinite(root.localPeakLoad) && root.localPeakLoad === 55,
    `localPeakLoad was poisoned: ${root.localPeakLoad}`);

  // Strata authoritativeActive: false stays idle even if load >= localThreshold.
  ctx.applyLocal(JSON.stringify({
    online: true, active: false, load: 42, cpu: 2, gpu: 42, modelCount: 1,
    model: 'demo-model', configuredModel: 'demo-model', runtime: 'strata',
    capabilities: { catalog: false, eviction: false, modelVram: false, authoritativeActive: false },
  }));
  assert.equal(root.localActive, false);

  ctx.applyLocal(JSON.stringify({
    online: true, active: false, load: 42, cpu: 2, gpu: 42, modelCount: 1,
    model: 'demo-model', configuredModel: 'demo-model', runtime: 'strata',
    capabilities: { catalog: false, eviction: false, modelVram: false, authoritativeActive: true },
  }));
  assert.equal(root.localRuntimeName, 'strata');
  assert.equal(root.localConfiguredModel, 'demo-model');
  assert.equal(root.localActive, false);
  // The latch that releases sameBoxAsHex for an auto-detected Strata.
  assert.equal(root.strataDetected, true);

  ctx.applyLocal(JSON.stringify({
    online: true, active: true, load: 1, cpu: 1, gpu: 1, modelCount: 1,
    model: 'demo-model', configuredModel: 'demo-model', runtime: 'strata',
    capabilities: { catalog: false, eviction: false, modelVram: false, authoritativeActive: true },
  }));
  assert.equal(root.localActive, true);

  // An Ollama (or offline) reading clears the latch again, so sameBoxAsHex
  // can re-engage; only a parsed reading moves it.
  ctx.applyLocal(JSON.stringify({
    online: true, active: true, load: 1, cpu: 1, gpu: 1, modelCount: 1,
    model: 'llama', runtime: 'ollama', capabilities: {},
  }));
  assert.equal(root.strataDetected, false);

  // clearLocalTelemetry resets Strata fields too, but deliberately not the
  // latch: a failed sample must not flap a detected Strata lane off.
  ctx.applyLocal(JSON.stringify({
    online: true, active: false, load: 1, cpu: 1, gpu: 1, modelCount: 1,
    model: 'demo-model', configuredModel: 'demo-model', runtime: 'strata',
    capabilities: { authoritativeActive: true },
  }));
  assert.equal(root.strataDetected, true);
  ctx.clearLocalTelemetry('offline');
  assert.equal(root.localRuntimeName, '');
  assert.equal(root.localConfiguredModel, '');
  assert.equal(JSON.stringify(root.localCapabilities), '{}');
  assert.equal(root.strataDetected, true);
});

// ── SVC-6: collector.runStderr isolation & 3s SIGKILL escalation ───────────
test('SVC-6: collector isolates stderr in runStderr and all watchdogs escalate SIGTERM -> 3s SIGKILL', () => {
  const collectorBlock = extractEnclosingBlock(serviceSrc, 'id: collector');
  const collectFn = extractFunc(serviceSrc, 'collect');
  assert.match(collectorBlock, /property string runStderr:\s*""/);
  assert.match(collectFn, /collector\.runStderr\s*=\s*""/);
  assert.match(collectorBlock, /collector\.runStderr\s*=\s*line\.slice\(0,\s*240\)/);
  assert.doesNotMatch(extractFollowingBlock(collectorBlock, 'stderr: SplitParser'), /root\.lastError\s*=/,
    'SplitParser must not write directly to root.lastError before exit code is known');
  assert.match(collectorBlock, /if\s*\(\s*code\s*!==\s*0\s*\)[\s\S]{0,180}collector\.runStderr/);

  // Simulate collector stderr + exit handling directly using extracted handlers.
  const onExitedSrc = extractFollowingBlock(collectorBlock, 'onExited: function(code)');
  const onReadLine = extractFollowingBlock(collectorBlock, 'onRead: data =>');
  const root = {
    lastError: '',
    collectorBroken: false,
    lastCollectOk: false,
    collectPending: false,
    collect() {},
  };
  const collector = { running: false, launched: true, runStderr: '', timedOut: false };
  const watchdog = { stop() {} };
  const collectorKillTimer = { stop() {} };
  const historyFile = { reload() {} };
  const ctx = { root, collector, watchdog, collectorKillTimer, historyFile };
  vm.createContext(ctx);
  const runRead = vm.runInContext(`(data) => ${onReadLine}`, ctx);
  const runExit = vm.runInContext(`(code) => ${onExitedSrc}`, ctx);

  // Run 1: non-fatal stderr warning on exit 0 -> root.lastError stays empty, not broken
  collector.runStderr = '';
  collector.timedOut = false;
  runRead('DeprecationWarning: harmless warning');
  assert.equal(root.lastError, '');
  runExit(0);
  assert.equal(root.lastError, '');
  assert.equal(root.collectorBroken, false);
  assert.equal(root.lastCollectOk, true);

  // Run 2: failure with stderr -> copies runStderr into root.lastError
  collector.runStderr = '';
  collector.timedOut = false;
  runRead('burnbar-collect: cannot write state dir');
  runExit(1);
  assert.equal(root.lastError, 'burnbar-collect: cannot write state dir');
  assert.equal(root.collectorBroken, true);

  // Run 3: failure with NO stderr -> uses exit code, NEVER leaks previous run's lastError
  collector.runStderr = '';
  collector.timedOut = false;
  runExit(2);
  assert.equal(root.lastError, 'collector exited 2');

  // Run 4: watchdog timeout followed by exit 143 -> preserves timeout message
  collector.runStderr = '';
  collector.timedOut = true;
  root.lastError = 'collector timed out';
  runExit(143);
  assert.equal(root.lastError, 'collector timed out');

  // Verify 3-second SIGKILL follow-up timers exist for every watched process.
  const pairs = [
    ['id: watchdog', 'id: collectorKillTimer', 'collector'],
    ['id: limitsWatchdog', 'id: limitsKillTimer', 'limitsRefresher'],
    ['id: localWatchdog', 'id: localKillTimer', 'localProbe'],
    ['id: gpuDiscoverWatchdog', 'id: gpuDiscoverKillTimer', 'gpuDiscover'],
  ];
  for (const [wdId, killId, proc] of pairs) {
    const wd = extractEnclosingBlock(serviceSrc, wdId);
    const kt = extractEnclosingBlock(serviceSrc, killId);
    const killName = killId.replace('id: ', '');
    assert.match(wd, new RegExp(`${proc}\\.signal\\(15\\)`), `${wdId} must send SIGTERM`);
    assert.match(wd, new RegExp(`${killName}\\.restart\\(\\)`), `${wdId} must arm ${killName}`);
    assert.match(kt, /interval:\s*3000/, `${killId} must escalate after 3000ms`);
    assert.match(kt, new RegExp(`${proc}\\.signal\\(9\\)`), `${killId} must send SIGKILL`);
    const procBlock = extractEnclosingBlock(serviceSrc, `id: ${proc}`);
    assert.match(procBlock, new RegExp(`onExited:[\\s\\S]{0,120}${killName}\\.stop\\(\\)`),
      `${proc}.onExited must stop ${killName}`);
  }
});

// ── SVC-7 / BAR-10: agyQuotaPace never mixes weekly % with session pace ────
test('SVC-7: agyQuotaPace uses agyWeekly >= 0 guard so weekly % never pairs with 5-hour session pace', () => {
  assert.match(serviceSrc,
    /readonly property var agyQuotaPace:\s*agyWeekly\s*>=\s*0\s*\?\s*agyWeeklyPace\s*:\s*limitPace\(agyLimits,\s*"session",\s*agyLimitsMeasuredAt,\s*agyLimitsLive\)/);

  const now = Date.now();
  const future = new Date(now + 3600e3).toISOString();
  const past = new Date(now - 3600e3).toISOString();
  const root = { limitsTick: 0, limitsStaleMs: 900_000 };
  const ctx = { root };
  vm.createContext(ctx);
  for (const f of ['limitExpired', 'limitsStale', 'limitPercent', 'limitPace']) {
    vm.runInContext(extractFunc(serviceSrc, f), ctx);
  }

  function evalAgy(limits, measuredAt = now, live = true) {
    const agyWeekly = ctx.limitPercent(limits, 'weekly', measuredAt, live);
    const agyQuota = agyWeekly >= 0 ? agyWeekly : ctx.limitPercent(limits, 'session', measuredAt, live);
    const agyWeeklyPace = ctx.limitPace(limits, 'weekly', measuredAt, live);
    const agyQuotaPace = agyWeekly >= 0 ? agyWeeklyPace : ctx.limitPace(limits, 'session', measuredAt, live);
    return { agyWeekly, agyQuota, agyWeeklyPace, agyQuotaPace };
  }

  assert.equal(ctx.limitExpired({pace:{resetsMs:now - 1000}}), true);
  assert.equal(ctx.limitExpired({resetsAt:future, pace:{resetsMs:now - 1000}}), false);
  assert.equal(ctx.limitExpired({resetsAt:past, pace:{resetsMs:now + 10000}}), true);
  assert.equal(ctx.limitExpired({pace:{resetsMs:0}}), false);

  for (const percent of [null, false, "", NaN, -1]) {
    const rows = [{ label: 'Weekly (7-day)', percent, resetsAt: future, pace: { ratio: 1.6 } }];
    assert.equal(ctx.limitPercent(rows, 'weekly', now, true), -1);
    assert.equal(ctx.limitPace(rows, 'weekly', now, true), null);
  }
  const first = evalAgy([{ label: 'Weekly (7-day)', percent: 0.01, resetsAt: future,
    pace: { ratio: -1, windowMs: 604800000 } }]);
  assert.equal(first.agyQuotaPace.windowMs, 604800000);

  // Weekly % present with NO pace + session row WITH pace -> agyQuotaPace MUST be null!
  const mixed = evalAgy([
    { label: 'Weekly (7-day)', percent: 0.30, resetsAt: future, pace: null },
    { label: 'Session (5-hour)', percent: 0.80, resetsAt: future, pace: { ratio: 2.5 } },
  ]);
  assert.equal(mixed.agyWeekly, 0.30);
  assert.equal(mixed.agyQuota, 0.30);
  assert.equal(mixed.agyQuotaPace, null);

  // Weekly % + weekly pace -> returns weekly pace
  const bothWeekly = evalAgy([
    { label: 'Weekly (7-day)', percent: 0.30, resetsAt: future, pace: { ratio: 0.85 } },
    { label: 'Session (5-hour)', percent: 0.80, resetsAt: future, pace: { ratio: 2.5 } },
  ]);
  assert.equal(bothWeekly.agyQuota, 0.30);
  assert.equal(bothWeekly.agyQuotaPace.ratio, 0.85);

  // Ultra tier: no weekly row -> falls back cleanly to session % AND session pace
  const ultra = evalAgy([
    { label: 'Session (5-hour)', percent: 0.45, resetsAt: future, pace: { ratio: 1.2 } },
  ]);
  assert.equal(ultra.agyWeekly, -1);
  assert.equal(ultra.agyQuota, 0.45);
  assert.equal(ultra.agyQuotaPace.ratio, 1.2);

  // Expired weekly row + open session row -> both % and pace fall back to session
  const expiredWeekly = evalAgy([
    { label: 'Weekly (7-day)', percent: 0.99, resetsAt: past, pace: { ratio: 3.0 } },
    { label: 'Session (5-hour)', percent: 0.20, resetsAt: future, pace: { ratio: 0.5 } },
  ]);
  assert.equal(expiredWeekly.agyWeekly, -1);
  assert.equal(expiredWeekly.agyQuota, 0.20);
  assert.equal(expiredWeekly.agyQuotaPace.ratio, 0.5);
});

// ── SVC-11: immediate re-collection / rediscovery handlers ─────────────────
test('SVC-11: changing runtime settings triggers immediate collect() or discoverGpu() once synced', () => {
  assert.match(serviceSrc, /^\s*onWindowMinutesChanged:\s*if\s*\(settingsSynced\)\s*collect\(\)/m);
  assert.match(serviceSrc, /^\s*onHexUrlChanged:\s*\{\s*strataDetected = false;\s*strataPreProbeBlocked = false;\s*if\s*\(settingsSynced\)\s*collect\(\)\s*\}/m);
  assert.match(serviceSrc, /^\s*onMeterUnitChanged:\s*if\s*\(settingsSynced && localEnabled && hasComputeGpu\)\s*collect\(\)/m);
  assert.match(serviceSrc, /^\s*onOllamaUrlChanged:\s*\{\s*strataDetected = false;\s*strataPreProbeBlocked = false;\s*if\s*\(settingsSynced && localEnabled\)\s*discoverGpu\(\)\s*\}/m);
  assert.match(serviceSrc, /^\s*onLocalHostChanged:\s*\{\s*strataPreProbeBlocked = false;\s*if\s*\(settingsSynced && localEnabled\)\s*discoverGpu\(\)\s*\}/m);
});

// ── SVC-12: bucket validation for all optional fields & num() for *Latest ──
test('SVC-12: apply() validates kimi/zcode/local/hex/hexGb bucket fields and *Latest uses num()', () => {
  for (const agent of ['claude', 'codex', 'grok', 'kimi', 'zcode', 'agy', 'opencode']) {
    assert.match(serviceSrc, new RegExp(`readonly property real ${agent}Latest:\\s*buckets\\.length\\s*\\?\\s*num\\(buckets\\[buckets\\.length - 1\\]\\.${agent}\\)\\s*:\\s*0`),
      `${agent}Latest must use num(...)`);
  }

  function makeApplyCtx() {
    const root = {
      buckets: [],
      lastError: '',
      collectorBroken: false,
      ready: false,
      lastCollectOk: true,
      limitsEverTried: true,
      lastBucketT: 0,
      lastClaudeLatest: 0, lastCodexLatest: 0, lastGrokLatest: 0,
      lastKimiLatest: 0, lastZcodeLatest: 0, lastAgyLatest: 0, lastOpencodeLatest: 0,
      claudePulse: 0, codexPulse: 0, grokPulse: 0,
      kimiPulse: 0, zcodePulse: 0, agyPulse: 0, opencodePulse: 0,
      claudeLatest: 0, codexLatest: 0, grokLatest: 0,
      kimiLatest: 0, zcodeLatest: 0, agyLatest: 0, opencodeLatest: 0,
      refreshLimits() {},
    };
    const ctx = { root };
    vm.createContext(ctx);
    vm.runInContext(extractFunc(serviceSrc, 'fault'), ctx);
    vm.runInContext(extractFunc(serviceSrc, 'num'), ctx);
    vm.runInContext(extractFunc(serviceSrc, 'apply'), ctx);
    return { root, apply: ctx.apply, num: ctx.num };
  }

  // num() sanity
  const { num } = makeApplyCtx();
  assert.equal(num(42), 42);
  assert.equal(num('12.5'), 12.5);
  assert.equal(num(undefined), 0);
  assert.equal(num(null), 0);
  assert.equal(num('bad'), 0);
  assert.equal(num(NaN), 0);
  assert.equal(num(Infinity), 0);
  assert.equal(num(true), 0);

  // Full valid snapshot succeeds
  {
    const { root, apply } = makeApplyCtx();
    apply(JSON.stringify({
      buckets: [{ t: 1000, claude: 10, codex: 20, grok: 5, kimi: 3, zcode: 2, agy: 1, local: 7, hex: 4, hexGb: 8.5 }],
      claude: { total: 10 },
      codex: { total: 20 },
    }));
    assert.equal(root.ready, true);
    assert.equal(root.collectorBroken, false);
    assert.equal(root.buckets.length, 1);
  }

  // Legacy snapshot with omitted / null optional fields succeeds
  {
    const { root, apply } = makeApplyCtx();
    apply(JSON.stringify({
      buckets: [{ t: 1000, claude: 10, codex: 20, kimi: null, hexGb: null }],
      claude: { total: 10 },
      codex: { total: 20 },
    }));
    assert.equal(root.ready, true);
    assert.equal(root.collectorBroken, false);
  }

  // Every optional numeric field rejects non-numeric values
  for (const field of ['grok', 'kimi', 'zcode', 'agy', 'local', 'hex', 'hexGb']) {
    for (const badVal of ['bad', 'Infinity', true, {}]) {
      const { root, apply } = makeApplyCtx();
      const bk = { t: 1000, claude: 10, codex: 20, [field]: badVal };
      apply(JSON.stringify({ buckets: [bk], claude: { total: 10 }, codex: { total: 20 } }));
      assert.equal(root.collectorBroken, true, `expected malformed bucket fault for ${field}=${JSON.stringify(badVal)}`);
      assert.equal(root.lastError, 'History file has a malformed bucket');
      assert.equal(root.ready, false);
    }
  }

  // Required fields reject null/boolean/non-numeric
  for (const field of ['t', 'claude', 'codex']) {
    for (const badVal of [null, 'bad', true, {}]) {
      const { root, apply } = makeApplyCtx();
      const bk = { t: 1000, claude: 10, codex: 20, [field]: badVal };
      apply(JSON.stringify({ buckets: [bk], claude: { total: 10 }, codex: { total: 20 } }));
      assert.equal(root.collectorBroken, true, `expected malformed bucket fault for required ${field}=${JSON.stringify(badVal)}`);
      assert.equal(root.lastError, 'History file has a malformed bucket');
    }
  }
});

test('discoverPending queues re-discovery on in-flight settings changes and discards stale results', () => {
  assert.match(serviceSrc, /property bool discoverPending:\s*false/);
  const discFn = extractFollowingBlock(serviceSrc, 'function discoverGpu()');
  assert.match(discFn, /if\s*\(\s*gpuDiscover\.running\s*\)\s*\{\s*root\.discoverPending = true;?\s*return\s*\}/);
  const discBlock = extractEnclosingBlock(serviceSrc, 'id: gpuDiscover');
  assert.match(discBlock, /if\s*\(\s*root\.discoverPending\s*\)\s*\{[\s\S]{0,120}root\.discoverPending = false[\s\S]{0,120}root\.discoverGpu\(\)/);
});

test('snapshots expire after fifteen minutes even with a distant reset', () => {
  const now = 1800000000000;
  const ctx = {root:{limitsTick:1,limitsStaleMs:3600000}, Date:{now:()=>now}};
  vm.createContext(ctx);
  vm.runInContext(extractFunc(serviceSrc,'limitsStale'),ctx);
  assert.equal(ctx.limitsStale(now-95*3600000,false), true);
  assert.equal(ctx.limitsStale(now-900001,false), true);
  assert.equal(ctx.limitsStale(now-900000,false), false);
  assert.equal(ctx.limitsStale(now-900001,true), false);
  assert.equal(ctx.limitsStale(0,false), true);
  assert.equal(ctx.limitsStale(now+61000,true), true);
});
