import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The strip follows recent activity. The panel compares remaining allowances,
// their reset clocks and token activity, in the same order as the strip.
// Only individual data lists scroll. Setup shares the same keyboard surface.
Panel {
  id: panel
  moduleName: "nixfred.burnbar"
  manageIpc: false

  required property var widget
  readonly property var svc: widget.svc

  // Cockpit, History and Setup share one KeyboardPanel. A
  // second panel for the same owner would fight this one for focus.
  property string mode: "cockpit"

  // Everything the icon can show, with the current pick marked and each
  // subscription's own verdict beside it, so the menu doubles as a summary.
  // Kept independent of panel.tick so the SetupRow Repeater does not tear down
  // and rebuild every second; each row reads paceNote() itself on the tick.
  function viewOptions() {
    var w = panel.widget, ids = w.knownLanes()
    var out = [{ id: "", label: "All lanes", accent: panel.foreground, current: true }]
    for (var i = 0; i < ids.length; i++) {
      var id = ids[i], local = id === "local", checked = w.focusOk(id)
      out.push({ id: id, label: local ? "Local GPU" : w.subName(id),
                 accent: local ? w.localHot : w.subColor(id), current: checked })
      if (!checked) out[0].current = false
    }
    return out
  }

  // Where a sub stands, in the same words the cards use. It used to print a
  // multiplier ("2.0x over"); Fred asked whether 1.0x meant on target, which is
  // the whole case against multipliers. A rest time is something you can act on.
  function paceNote(id) {
    void panel.tick
    var live = panel.widget.liveFor(id, Date.now())
    if (!live) return ""
    if (live.spent) return "limit reached"
    if (panel.widget.snapshotOutrun(id)) return "snapshot"
    if (live.low) return "almost out"
    if (live.over || live.dryAt) return "slow down"
    return "on track"
  }

  // Ticking a lane leaves the menu open: picking two of four should not cost
  // two round trips through a right click.
  function chooseView(id) { panel.widget.toggleLane(id) }

  // A boolean option as the widget reads it: defaults-on options are off only
  // when explicitly false, defaults-off options are on only when explicitly true.
  function optOn(name, fallback) {
    var v = panel.widget.setting(name, fallback)
    return fallback ? v !== false : v === true
  }
  function flip(name, fallback) {
    var change = {}
    change[name] = !optOn(name, fallback)
    panel.widget.persist(change)
  }

  readonly property color foreground: widget.bar ? widget.bar.foreground : Commons.Color.foreground
  readonly property color dim: Util.alpha(foreground, 0.78)
  readonly property color surface: Util.alpha(foreground, 0.035)
  readonly property color heading: Commons.Color.accent
  readonly property color caution: panel.widget.contrastOn(Qt.rgba(1, 0.745, 0.44, 1), Commons.Color.background) >= 4.5 ? "#ffbe70" : "#8a4700"
  readonly property color limitWarning: panel.widget.contrastOn(Commons.Color.urgent, Commons.Color.background) >= 4.5
    ? Commons.Color.urgent : panel.widget.contrastOn(Qt.rgba(1, 0.55, 0.5, 1), Commons.Color.background) >= 4.5 ? "#ff8c80" : "#982920"
  readonly property color faint: Util.alpha(foreground, 0.10)
  readonly property string fontFamily: widget.bar ? widget.bar.fontFamily : Style.font.family

  // Replacement bars may omit the registry. Read the installed manifest
  // beside the QML so the title, tooltip and Setup share one version.
  property var manifestFromDisk: ({})
  readonly property var pluginManifest: {
    var reg = widget && widget.bar && widget.bar.shell ? widget.bar.shell.pluginRegistry : null
    var fromRegistry = reg && reg.installedPlugins
      ? (reg.installedPlugins[panel.moduleName] || null) : null
    return fromRegistry || manifestFromDisk
  }

  FileView {
    path: decodeURIComponent(String(Qt.resolvedUrl("manifest.json")).replace(/^file:\/\//, ""))
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { panel.manifestFromDisk = JSON.parse(text()) || ({}) }
      catch (e) { panel.manifestFromDisk = ({}) }
    }
    onLoadFailed: panel.manifestFromDisk = ({})
  }
  readonly property string pluginVersion: String(manifestFromDisk.version || pluginManifest.version || "")
  readonly property string pluginTitle: pluginVersion ? "Burn Bar v" + pluginVersion : "Burn Bar"
  readonly property string repoUrl: pluginManifest && pluginManifest.repository
    ? String(pluginManifest.repository) : "https://github.com/nixfred/burnbar"
  readonly property string homeUrl: pluginManifest && pluginManifest.homepage
    ? String(pluginManifest.homepage) : "https://nixfred.com"

  // Ask for one full-width card per visible lane. Only fittedContentWidth()
  // caps the row, so more lanes can use the extra room on a wide display.
  readonly property int panelWidth: Style.space(Math.max(860, cardCount * 396 + 44))

  // Relative times ("3m ago", "evicts in 4m") go stale the moment they are
  // drawn; a 1s tick re-evaluates every binding that reads it.
  property int tick: 0
  Timer { interval: 1000; running: panel.opened; repeat: true; onTriggered: panel.tick++ }

  // ── entrance ──────────────────────────────────────────────────────────────
  // Everything grows into place on open: bars wipe left→right, numbers count
  // up, sections rise a few pixels as they fade in. Data-driven motion after
  // that: the live column breathes, bars ease to new values, a pulse flashes
  // the chart when the collector lands new burn.
  property real reveal: 0
  property int counterEpoch: 0
  property real chartFlash: 0

  NumberAnimation {
    id: revealAnim
    target: panel; property: "reveal"
    from: 0; to: 1; duration: 720; easing.type: Easing.OutCubic
  }
  SequentialAnimation {
    id: chartImpact
    NumberAnimation { target: panel; property: "chartFlash"; to: 1; duration: 80 }
    NumberAnimation { target: panel; property: "chartFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
  }
  Connections {
    target: panel.svc
    function onClaudePulseChanged() { if (panel.opened) chartImpact.restart() }
    function onCodexPulseChanged() { if (panel.opened) chartImpact.restart() }
    function onGrokPulseChanged() { if (panel.opened) chartImpact.restart() }
    function onKimiPulseChanged() { if (panel.opened) chartImpact.restart() }
    function onZcodePulseChanged() { if (panel.opened) chartImpact.restart() }
    function onAgyPulseChanged() { if (panel.opened) chartImpact.restart() }
    function onOpencodePulseChanged() { if (panel.opened) chartImpact.restart() }
  }

  // Left→right stagger for a row of n bars.
  function wipe(i, n) {
    return Math.max(0, Math.min(1, panel.reveal * 1.5 - (i / Math.max(1, n)) * 0.5))
  }

  onOpenedChanged: {
    if (opened) {
      reveal = 0
      revealAnim.restart()
      counterEpoch++
      refreshLocalModels()
      if (widget) widget.refreshGuidance()
      fitCheck.restart()
    } else {
      squeeze = 0
      // Closing forgets the menu: the next left click is the cockpit again.
      mode = "cockpit"
      keyCatcher.escHeld = false
      escRelease.stop()
    }
  }

  function switchPanel(direction) {
    if (widget.bar && typeof widget.bar.switchPanelFrom === "function")
      return widget.bar.switchPanelFrom(widget, direction)
    return false
  }

  // ── formatting ────────────────────────────────────────────────────────────
  function untilText(iso) {
    void panel.tick
    var t = Date.parse(String(iso || ""))
    if (!isFinite(t)) return "--"
    var ms = t - Date.now()
    if (ms <= 0) return "rolled over"
    var mins = Math.floor(ms / 60000)
    var days = Math.floor(mins / 1440)
    var hours = Math.floor((mins % 1440) / 60)
    if (days > 0) return days + "d " + hours + "h"
    if (hours > 0) return hours + "h " + (mins % 60) + "m"
    return mins === 0 ? "<1m" : mins + "m"
  }

  function agoText(ms) {
    void panel.tick
    var t = Number(ms) || 0
    if (t <= 0) return "never"
    var s = Math.max(0, (Date.now() - t) / 1000)
    if (s < 60) return Math.round(s) + "s ago"
    if (s < 3600) return Math.floor(s / 60) + "m ago"
    if (s >= 86400) return Math.floor(s / 86400) + "d ago"
    return (s / 3600).toFixed(1) + "h ago"
  }

  function clockText(ms) {
    var t = Number(ms) || 0
    return t > 0 ? Qt.formatTime(new Date(t), "h:mm AP") : "--"
  }

  // All verdicts, gauges and countdowns advance on the same clock. The
  // primary card passes its live value to preserve snapshot credit limits.
  function windowLive(limit, unknown) {
    void panel.tick
    if (unknown || !limit || !limit.pace) return null
    var now = Date.now()
    return panel.widget.paceLive(limit.percent, panel.widget.resetTime(limit), limit.pace.windowMs, now, now, limit.pace.dryAt)
  }
  function paceVerdict(limit, unknown, reading) {
    var live = reading === undefined ? windowLive(limit, unknown) : reading
    if (!live) return { word: "", color: panel.dim }
    if (live.spent) return { word: "LIMIT HIT", color: panel.limitWarning }
    if (live.low) return { word: "ALMOST OUT", color: panel.limitWarning }
    if (live.dryAt || live.over) return { word: "SLOW DOWN", color: panel.caution }
    if (live.banked >= 0.01) return { word: "UNDER BUDGET", color: panel.widget.gaugeColor(0.2) }
    return { word: "ON TRACK", color: panel.foreground }
  }
  function shareText(share) {
    var pct = 100 * Math.max(0, share)
    return pct > 0 && pct < 0.05 ? "<0.1%" : pct.toFixed(1) + "%"
  }
  function allowanceText(live) {
    var target = panel.widget.targetText(live, true)
    return target ? "Target " + target : ""
  }
  function paceText(limit, unknown, reading) {
    void panel.tick
    var live = reading === undefined ? windowLive(limit, unknown) : reading
    if (!live) return { text: "", urgent: false }
    var p = limit.pace, now = Date.now()
    var text = panel.widget.usageAdvice(live, now, panel.compactCards)
    var urgent = live.spent || live.low || live.over || !!live.dryAt
    if (panel.compactCards || live.spent || live.low) return { text: text, urgent: urgent }
    var stop = Number(p.stopAtMs)
    if (stop > now && stop < live.resetsMs && live.leftMs >= 86400000)
      text += "\nDaily target reached around " + panel.widget.calendarTime(stop, now) + "."
    else if (p.overDaily === true) text += "\nPast today's target. Quota still available."
    else if (!urgent && Number(p.ratePerHour) > 0.00005 && p.projected >= 0 && p.projected <= 1)
      text += "\nAt this rate, about " + panel.widget.quotaShare(p.projected, true) + " left at reset."
    return { text: text, urgent: urgent }
  }

  // "2h 10m", "45m" - a duration a human can act on, never a decimal of hours.
  function spanText(ms) {
    var mins = Math.max(0, Math.round(Number(ms) / 60000))
    var h = Math.floor(mins / 60), m = mins % 60
    return h > 0 ? (m > 0 ? h + "h " + m + "m" : h + "h") : m + "m"
  }

  function prettyModel(id) {
    return String(id || "")
      .replace("claude-", "")
      .replace(/-\d{8}$/, "")
      .replace(/-/g, " ")
  }

  function sortedModels(byModel) {
    var out = []
    for (var k in byModel) out.push({ id: k, tokens: Number(byModel[k] || 0) })
    out.sort(function(a, b) { return b.tokens - a.tokens })
    return out
  }

  function gb(mb) { return (Number(mb || 0) / 1024).toFixed(1) }

  // ── derived cloud metrics ─────────────────────────────────────────────────
  readonly property var buckets: svc ? svc.buckets : []
  readonly property real bucketMinutes: svc ? Math.max(0.25, svc.bucketMinutes) : 25
  readonly property real windowMinutes: svc ? svc.windowMinutes : 300

  // Rates come from the collector's exact trailing sums, tokens in the last
  // 5 and 60 minutes from timestamped points, and the exact window total.
  // No bucket arithmetic: two 30-minute buckets called "1 HOUR" covered 31 to
  // 61 minutes depending on the clock, and a one-minute denominator floor
  // read 90 tokens in a 30-second bucket as 90/min.
  function trailing5(agent) {
    if (!svc) return 0
    return agent === "claude" ? svc.claudeTrailing5
      : agent === "codex" ? svc.codexTrailing5
      : agent === "grok" ? svc.grokTrailing5
      : agent === "kimi" ? svc.kimiTrailing5
      : agent === "zcode" ? svc.zcodeTrailing5
      : agent === "agy" ? svc.agyTrailing5
      : agent === "opencode" ? svc.opencodeTrailing5
      : agent === "hex" ? svc.hexTrailing5
      : svc.localTokensTrailing5
  }
  function trailing60(agent) {
    if (!svc) return 0
    return agent === "claude" ? svc.claudeTrailing60
      : agent === "codex" ? svc.codexTrailing60
      : agent === "grok" ? svc.grokTrailing60
      : agent === "kimi" ? svc.kimiTrailing60
      : agent === "zcode" ? svc.zcodeTrailing60
      : agent === "agy" ? svc.agyTrailing60
      : agent === "opencode" ? svc.opencodeTrailing60
      : agent === "hex" ? svc.hexTrailing60
      : svc.localTokensTrailing60
  }
  function windowTotal(agent) {
    if (!svc) return 0
    return agent === "claude" ? svc.claudeTotal
      : agent === "codex" ? svc.codexTotal
      : agent === "grok" ? svc.grokTotal
      : agent === "kimi" ? svc.kimiTotal
      : agent === "zcode" ? svc.zcodeTotal
      : agent === "agy" ? svc.agyTotal
      : agent === "opencode" ? svc.opencodeTotal
      : agent === "hex" ? svc.hexTotal
      : svc.localTokensTotal
  }
  function rateNow(agent) { return trailing5(agent) / 5 }
  function rateHour(agent) { return trailing60(agent) / 60 }
  function rateWindow(agent) { return windowTotal(agent) / Math.max(1, windowMinutes) }
  readonly property bool localTokens: svc ? svc.localTokensAvailable : false
  readonly property bool showClaude: widget.showClaude
  readonly property bool showCodex: widget.showCodex
  readonly property bool showGrok: widget.showGrok
  readonly property bool showKimi: widget.showKimi
  readonly property bool showZcode: widget.showZcode
  readonly property bool showAgy: widget.showAgy
  readonly property bool showOpencode: widget.showOpencode
  // The lane needs burn to draw; a plan row only needs a plan. Kimi's tier
  // comes back from /me, so the subscription is known before a single token
  // has gone through it.
  // One builder for the note under a plan limit, so the standalone caption and
  // the line under an agent's rows can never disagree about whether a figure is
  // trustworthy. Empty text means the record is healthy and needs no comment.
  function limitNote(updatedAt, status, help, live, info, agent) {
    void panel.tick
    if (!svc) return { text: "", urgent: false }
    if (agent === "zcode") return {text: "", urgent: false}
    if (svc.delayed && svc.delayed.indexOf(agent) >= 0)
      return {text: "Collection delayed. Retrying automatically.", urgent: true}
    var usesOmarchyUpdater = agent === "claude" || agent === "codex" || agent === "agy"
    var stale = svc.limitsStale(updatedAt, live)
    var aged = svc.limitsSnapshotAged(updatedAt, live)
    var quiet = !stale && !aged && status === ""
      && !(svc.limitsRefreshUnavailable && live && usesOmarchyUpdater)
    if (quiet) return { text: "", urgent: false }
    var parts = []
    if (stale && agent === "grok") parts.push("Open Grok to refresh usage")
    if (status !== "") parts.push(status)
    // Only when a figure is actually withheld: the remedy is noise otherwise.
    if (status !== "" && info !== true && String(help || "") !== "") parts.push(help)
    var t = Number(updatedAt) || 0
    if (t > 0) parts.push((aged ? "snapshot measured " : "measured ")
      + Qt.formatDateTime(new Date(t), "ddd h:mm AP") + (stale ? "  ·  stale" : ""))
    else parts.push("no measurement time")
    if (svc.limitsRefreshUnavailable && live && usesOmarchyUpdater)
      parts.push("omarchy-agent-usage-update not found, cannot refresh")
    return { text: parts.join("  ·  "),
             urgent: stale || (status !== "" && info !== true) }
  }

  readonly property bool showKimiPlan: showKimi || (svc ? svc.kimiPlanTier !== "" : false)
  readonly property bool showLocal: widget.showLocal
  onShowLocalChanged: if (showLocal && opened) refreshLocalModels()
  // The box's name, as the user configured it: what the panel calls the
  // lane wherever it used to say "local". Always known, even offline.
  readonly property string boxName: svc ? svc.localHost : "localhost"
  readonly property string boxLabel: boxName.toUpperCase()
  readonly property real offload: svc ? svc.offloadShare : 0
  function topModel(byModel) {
    var rows = sortedModels(byModel)
    return rows.length ? rows[0].id : ""
  }
  // "30" for whole minutes, "8.3" for fractional buckets.
  function bucketLabel(minutes) {
    var m = Number(minutes) || 0
    return m === Math.round(m) ? String(Math.round(m)) : m.toFixed(1)
  }
  // Visible rows before an item list scrolls in place. The page itself never
  // scrolls; density tightens the visible window so a crowded screen never clips.
  readonly property int maxRows: panel.tight(6, 3, 2)

  function splitTotal(split) {
    return Number(split.input || 0) + Number(split.cacheWrite || 0) + Number(split.output || 0)
  }
  // Cache reads as a share of everything the model took IN. Output is not
  // input: counting it in the denominator understated what the label claims.
  // It is a token share, not money: cache hits are billed too, at a lower rate.
  function cacheShare(split) {
    var taken = Number(split.input || 0) + Number(split.cacheWrite || 0)
    var read = Number(split.cacheRead || 0)
    return taken + read > 0 ? read / (taken + read) : 0
  }

  // ── local model control ───────────────────────────────────────────────────
  property var localOptions: []
  property string selectedModel: ""
  property bool localBusy: false
  property string localNote: ""

  readonly property bool localOnline: svc ? svc.localOnline : false
  readonly property bool localActive: svc ? svc.localActive : false
  readonly property string localRuntimeName: svc ? svc.localRuntimeName : ""
  onLocalRuntimeNameChanged: if (showLocal && opened && localRuntimeName !== "") refreshLocalModels()
  readonly property var localCaps: svc && svc.localCapabilities && typeof svc.localCapabilities === "object"
    ? svc.localCapabilities : ({})
  readonly property bool localIsStrata: localRuntimeName === "strata"
  readonly property bool localHasCatalog: localCaps.catalog !== false && !localIsStrata
  readonly property bool localHasEviction: localCaps.eviction !== false && !localIsStrata
  readonly property bool localHasModelVram: localCaps.modelVram !== false && !localIsStrata
  readonly property string localRuntimeLabel: localIsStrata ? "Strata"
    : localRuntimeName === "ollama" ? "Ollama" : "Local runner"
  readonly property string localActionModel: localHasCatalog
    ? selectedModel
    : (svc && svc.localConfiguredModel !== "" ? svc.localConfiguredModel : selectedModel)
  readonly property color localState: !localOnline ? Commons.Color.urgent
    : localActive ? widget.localHot : widget.okGreen
  readonly property color powerColor: widget.emberAmber

  function plainText(value, limit) {
    return String(value || "").slice(0, limit).replace(/[<>&]/g, function(character) {
      return character === "<" ? "‹" : character === ">" ? "›" : "＆"
    }).replace(/[\u0000-\u001f\u007f]/g, " ")
  }

  function refreshLocalModels() {
    if (!panel.showLocal || listProc.running || !svc) return
    var rt = (svc.localRuntimeName === "ollama" || svc.localRuntimeName === "strata")
      ? svc.localRuntimeName : svc.localRuntimeSetting
    listProc.command = ["python3", svc.localControlPath, "--runtime", rt,
      "--url", svc.ollamaUrl, "--strata-url", svc.strataUrl, "--host", svc.localHost, "list"]
    listProc.launched = false
    listProc.timedOut = false
    listProc.exited = false
    listProc.streamDone = false
    listProc.stdoutBuf = ""
    listProc.settled = false
    listKillTimer.stop()
    listProc.running = true
    listWatchdog.restart()
  }

  function refreshAll() {
    refreshLocalModels()
    if (svc) { svc.refreshLimits(); svc.collect(); svc.pollLocal() }
  }

  function runLocalAction(action) {
    var target = panel.localActionModel
    if (localBusy || actionProc.running || target === "" || !svc) return
    localBusy = true
    localNote = (action === "load" ? (panel.localIsStrata ? "Loading " : "Warming ") : "Unloading ") + target + "…"
    var rt = (svc.localRuntimeName === "ollama" || svc.localRuntimeName === "strata")
      ? svc.localRuntimeName : svc.localRuntimeSetting
    actionProc.command = ["python3", svc.localControlPath, "--runtime", rt,
      "--url", svc.ollamaUrl, "--strata-url", svc.strataUrl, "--host", svc.localHost, "--", action, target]
    actionProc.launched = false
    actionProc.timedOut = false
    actionProc.exited = false
    actionProc.streamDone = false
    actionProc.stdoutBuf = ""
    actionProc.settled = false
    actionKillTimer.stop()
    actionProc.running = true
    actionWatchdog.restart()
  }

  function parseLocalModels(raw) {
    try {
      var data = JSON.parse(String(raw || ""))
      if (!Array.isArray(data.models)) throw new Error("Invalid model list")
      var options = []
      for (var i = 0; i < Math.min(data.models.length, 128); i++) {
        var m = data.models[i]
        var name = String(m.name || "").slice(0, 256)
        if (name === "") continue
        options.push({
          value: name,
          label: panel.plainText(name, 256) + (m.loaded ? "  • warm" : ""),
          description: [panel.plainText(m.parameters, 64), panel.plainText(m.quantization, 64),
                        m.size > 0 ? (Number(m.size) / 1073741824).toFixed(1) + " GB" : ""]
            .filter(Boolean).join(" · ")
        })
      }
      panel.localOptions = options
      if (panel.localNote === "Could not read installed models"
          || panel.localNote === "Could not read Strata model"
          || panel.localNote === "Model list timed out"
          || panel.localNote === "python3 not found")
        panel.localNote = ""
      // Reconcile the selection against every list, not just the first: a
      // model removed outside the panel stayed selected and actionable.
      var stillThere = false
      for (var k = 0; k < options.length; k++) if (options[k].value === panel.selectedModel) stillThere = true
      if (!stillThere) panel.selectedModel = options.length > 0 ? options[0].value : ""
    } catch (e) {
      if (!listProc.timedOut) panel.localNote = panel.localIsStrata
        ? "Could not read Strata model" : "Could not read installed models"
    }
  }

  // Quickshell emits no exited() for a command that could not start (no
  // python3): running just flips back to false. Each process tracks whether
  // it ever started so a failed launch still clears busy state and says why.
  Process {
    id: listProc
    property bool launched: false
    property bool timedOut: false
    property bool exited: false
    property bool streamDone: false
    property string stdoutBuf: ""
    property bool settled: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        listProc.stdoutBuf = String(text || "")
        listProc.streamDone = true
        listProc.finishRun()
      }
    }
    function finishRun() {
      if (settled || !exited || (!timedOut && !streamDone)) return
      settled = true
      if (!timedOut) panel.parseLocalModels(stdoutBuf)
    }
    onStarted: launched = true
    onRunningChanged: if (!running && !launched) { listWatchdog.stop(); listKillTimer.stop(); settled = true; panel.localNote = "python3 not found" }
    onExited: { listWatchdog.stop(); listKillTimer.stop(); exited = true; finishRun() }
  }
  Timer {
    id: listWatchdog
    interval: 15000
    repeat: false
    onTriggered: if (listProc.running) {
      listProc.timedOut = true
      listProc.settled = true
      listProc.signal(15)
      panel.localNote = "Model list timed out"
      listKillTimer.restart()
    }
  }
  Timer {
    id: listKillTimer
    interval: 3000
    repeat: false
    onTriggered: if (listProc.running) listProc.signal(9)
  }

  Process {
    id: actionProc
    property bool launched: false
    property bool timedOut: false
    property bool exited: false
    property bool streamDone: false
    property string stdoutBuf: ""
    property bool settled: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        actionProc.stdoutBuf = String(text || "")
        actionProc.streamDone = true
        actionProc.finishRun()
      }
    }
    function finishRun() {
      if (settled || !exited || (!timedOut && !streamDone)) return
      settled = true
      panel.localBusy = false
      if (!timedOut) {
        try {
          var result = JSON.parse(String(stdoutBuf || ""))
          panel.localNote = panel.plainText(result.ok ? result.message : result.error, 384)
        } catch (e) {
          panel.localNote = panel.localRuntimeLabel + " action failed"
        }
      }
      settleTimer.restart()
    }
    onStarted: launched = true
    onRunningChanged: if (!running && !launched) { actionWatchdog.stop(); actionKillTimer.stop(); settled = true; panel.localBusy = false; panel.localNote = "python3 not found" }
    onExited: {
      actionWatchdog.stop()
      actionKillTimer.stop()
      exited = true
      finishRun()
    }
  }
  // Warming a model on the Jetson (or loading a large MoE in Strata) takes
  // tens of seconds; three minutes is the budget before the buttons return.
  Timer {
    id: actionWatchdog
    interval: 180000
    repeat: false
    onTriggered: if (actionProc.running) {
      actionProc.timedOut = true
      actionProc.settled = true
      actionProc.signal(15)
      panel.localBusy = false
      panel.localNote = panel.localRuntimeLabel + " action timed out after 3 minutes"
      actionKillTimer.restart()
    }
  }
  Timer {
    id: actionKillTimer
    interval: 3000
    repeat: false
    onTriggered: if (actionProc.running) actionProc.signal(9)
  }

  Timer {
    id: settleTimer
    interval: 500
    repeat: false
    onTriggered: {
      panel.refreshLocalModels()
      if (panel.svc) panel.svc.pollLocal()
    }
  }

  // ── reusable pieces ───────────────────────────────────────────────────────
  component Caption: Text {
    textFormat: Text.PlainText
    color: panel.dim
    font.family: panel.fontFamily
    font.pixelSize: Style.font.caption
    elide: Text.ElideRight
  }
  // Dim like the rest of the footer, so it reads as provenance rather than a
  // control; underlined on hover so it is still discoverably clickable.
  component Link: Text {
    id: linkText
    property string url: ""
    textFormat: Text.PlainText
    color: linkArea.containsMouse ? panel.foreground : panel.dim
    font.family: panel.fontFamily
    font.pixelSize: Style.font.caption
    font.underline: linkArea.containsMouse
    elide: Text.ElideRight
    MouseArea {
      id: linkArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: if (linkText.url !== "") Quickshell.execDetached(["xdg-open", linkText.url])
    }
  }
  component Body: Text {
    textFormat: Text.PlainText
    color: panel.foreground
    font.family: panel.fontFamily
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
  }

  // A number that counts up to its target when the panel opens and eases to
  // every new value after that.
  component Counter: Text {
    id: counter
    property real target: 0
    property real shown: 0
    property var format: null
    textFormat: Text.PlainText
    font.family: panel.fontFamily
    text: format ? format(shown) : String(Math.round(shown))
    Behavior on shown {
      id: counterMotion
      NumberAnimation { duration: 800; easing.type: Easing.OutCubic }
    }
    onTargetChanged: shown = target
    Component.onCompleted: { counterMotion.enabled = false; shown = target; counterMotion.enabled = true }
    Connections {
      target: panel
      function onCounterEpochChanged() {
        counterMotion.enabled = false
        counter.shown = 0
        counterMotion.enabled = true
        counter.shown = counter.target
      }
    }
  }

  // Caption over a big number over a thin fill bar. The whole right column is
  // built from these, so every GPU metric reads the same way.
  component StatTile: Rectangle {
    id: tile
    property string caption: ""
    property real value: 0
    property var format: null
    property string unit: ""
    property string sub: ""
    // 0..1 fills the bar; negative hides it (for metrics with no ceiling).
    property real fraction: -1
    property color accent: panel.foreground

    Layout.fillWidth: true
    implicitHeight: Style.space(panel.compactCards ? 44 : panel.tight(66, 56, 48))
    radius: Style.space(6)
    gradient: Gradient {
      GradientStop { position: 0.0; color: Util.alpha(tile.accent, 0.12) }
      GradientStop { position: 1.0; color: Util.alpha(tile.accent, 0.03) }
    }
    border.width: 1
    border.color: Util.alpha(tile.accent, 0.28)
    clip: true

    Rectangle {
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(6)
      height: 1
      color: tile.accent
      opacity: 0.45
    }

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.space(panel.tight(8, 6, 4))
      spacing: panel.density >= 2 ? 0 : 1
      Caption { text: tile.caption; font.bold: true; font.letterSpacing: 0.5; Layout.fillWidth: true }
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(3)
        Counter {
          target: tile.value
          format: tile.format
          color: tile.accent
          font.pixelSize: panel.density >= 2 ? Style.font.bodySmall : panel.density === 1 ? Style.font.body : Style.font.title
          font.bold: true
        }
        Caption { text: tile.unit; Layout.alignment: Qt.AlignBaseline; Layout.fillWidth: true }
      }
      Caption { text: tile.sub; Layout.fillWidth: true; visible: !panel.compactCards && tile.sub !== "" }
      Rectangle {
        Layout.fillWidth: true
        visible: tile.fraction >= 0
        implicitHeight: Style.space(3)
        radius: height / 2
        color: Util.alpha(panel.foreground, 0.09)
        Rectangle {
          height: parent.height
          radius: height / 2
          width: parent.width * Math.max(0, Math.min(1, tile.fraction)) * panel.reveal
          gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Qt.darker(tile.accent, 1.18) }
            GradientStop { position: 1.0; color: Qt.lighter(tile.accent, 1.15) }
          }
          Behavior on width { NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
        }
      }
    }
  }

  // A row of thin bars from a ring of samples, newest on the right, the same
  // orientation as the cloud chart, so time reads one way across the panel.
  component Trace: ColumnLayout {
    id: trace
    property string caption: ""
    property string valueText: ""
    property var samples: []        // newest first
    property real max: 100
    property color accent: panel.foreground
    spacing: panel.density >= 2 ? 2 : 3
    Layout.fillWidth: true

    RowLayout {
      Layout.fillWidth: true
      Caption { text: trace.caption; font.bold: true; Layout.fillWidth: true }
      Caption { text: trace.valueText; color: trace.accent; font.bold: true }
    }
    Item {
      id: traceArea
      Layout.fillWidth: true
      implicitHeight: Style.space(panel.tight(26, 20, 16))
      readonly property int n: trace.samples ? trace.samples.length : 0
      readonly property real slot: n > 0 ? width / n : width
      Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: 1
        color: panel.faint
      }
      Repeater {
        model: traceArea.n
        delegate: Item {
          required property int index
          readonly property real v: Math.max(0, Math.min(1,
            Number(trace.samples[traceArea.n - 1 - index] || 0) / Math.max(1, trace.max)))
          readonly property bool newest: index === traceArea.n - 1
          x: index * traceArea.slot
          width: Math.max(1, traceArea.slot - 2)
          height: traceArea.height
          Rectangle {
            anchors.fill: parent
            radius: 1
            color: Util.alpha(panel.foreground, 0.03)
          }
          Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Math.max(2, traceArea.height * v * panel.wipe(index, traceArea.n))
            radius: 1
            gradient: Gradient {
              GradientStop { position: 0.0; color: Qt.lighter(trace.accent, 1.15) }
              GradientStop { position: 1.0; color: Qt.darker(trace.accent, 1.35) }
            }
            opacity: 0.40 + 0.60 * (index / Math.max(1, traceArea.n - 1))
            Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
            Rectangle {
              visible: newest && v > 0.02
              anchors.top: parent.top
              anchors.left: parent.left
              anchors.right: parent.right
              height: 1
              color: panel.widget.whiteHot
              opacity: 0.85
            }
          }
        }
      }
    }
  }

  // Thin horizontal gauge that wipes in on open and eases on change.
  // The budget bar: thick enough to read across the room, with a bright tick at
  // the point an even spend would have reached by now. Fill past the tick is
  // overspend, and it is meant to be obvious without reading anything.
  component BudgetGauge: Rectangle {
    id: bgauge
    property real fraction: 0
    property real elapsed: -1
    property color accent: panel.foreground
    Layout.fillWidth: true
    implicitHeight: Style.space(12)
    radius: height / 2
    color: Util.alpha(panel.foreground, 0.07)
    border.width: 1
    border.color: Util.alpha(panel.foreground, 0.11)
    Rectangle {
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      height: parent.height - 2
      anchors.leftMargin: 1
      radius: height / 2
      width: Math.max(0, (parent.width - 2) * Math.max(0, Math.min(1, bgauge.fraction)) * panel.reveal)
      gradient: Gradient {
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Qt.darker(bgauge.accent, 1.2) }
        GradientStop { position: 0.78; color: bgauge.accent }
        GradientStop { position: 1.0; color: Qt.lighter(bgauge.accent, 1.18) }
      }
      Behavior on width { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
    }
    Rectangle {
      visible: bgauge.elapsed >= 0 && bgauge.elapsed <= 1
      width: Math.max(6, Style.space(6))
      height: parent.height + Style.space(6)
      y: -Style.space(3)
      x: Math.round(parent.width * Math.max(0, Math.min(1, bgauge.elapsed))) - width / 2
      radius: width / 2
      color: Util.alpha(panel.widget.whiteHot, 0.22)
      Behavior on x { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
    }
    Rectangle {
      visible: bgauge.elapsed >= 0 && bgauge.elapsed <= 1
      width: Math.max(2, Style.space(2))
      height: parent.height + Style.space(4)
      y: -Style.space(2)
      x: Math.round(parent.width * Math.max(0, Math.min(1, bgauge.elapsed))) - width / 2
      radius: width / 2
      color: panel.widget.whiteHot
      Behavior on x { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
    }
  }

  component Gauge: Rectangle {
    id: gauge
    property real fraction: 0
    property color accent: panel.foreground
    Layout.fillWidth: true
    implicitHeight: Style.space(6)
    radius: height / 2
    color: Util.alpha(panel.foreground, 0.07)
    border.width: 1
    border.color: Util.alpha(panel.foreground, 0.09)
    Rectangle {
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: 1
      height: Math.max(2, parent.height - 2)
      radius: height / 2
      width: Math.max(0, (parent.width - 2) * Math.max(0, Math.min(1, gauge.fraction)) * panel.reveal)
      gradient: Gradient {
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Qt.darker(gauge.accent, 1.15) }
        GradientStop { position: 1.0; color: Qt.lighter(gauge.accent, 1.14) }
      }
      Behavior on width { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
    }
  }

  // ══ 2.0: ONE CARD PER SUBSCRIPTION ════════════════════════════════════════
  // Fred, 2026-09-20: "You have separate sections for diff information. Each
  // sub should have a section that cleanly displays all the info about it in
  // one large card ... burn rate in a section and cache in another. I like
  // graphs. I like cool factor."  The 1.x cockpit was organised by KIND of
  // number (limits here, rates there, cache somewhere else), so answering "how
  // is Codex doing" meant reading four sections. 2.0 is organised by the thing
  // you pay for. A subscription that is not ticked in the right-click menu has
  // no card at all.
  readonly property string heroMode: widget.heroMode
  readonly property bool showSessionWindows: widget.showSessionWindows

  // ── the glow ──────────────────────────────────────────────────────────────
  // Fred, 2026-09-20: "I also want the subscriptions card to glow and the
  // reason for the glow is something the user can select within setup." One
  // reason at a time, on purpose: a glow that could mean four things says
  // nothing from across the room. Every reason answers with the same three
  // facts - how strong (0 is dark), what colour, whether it breathes - so a
  // card has one glow to draw and SETUP decides what it is about.
  readonly property string glowMode: widget.glowMode

  // ── fit ───────────────────────────────────────────────────────────────────
  // The cockpit never scrolls, and it must never CLIP either: clipping is worse,
  // because nothing tells you rows are missing. 2.1 added a guidance line to
  // every card and the footer fell off the bottom of a 1080p laptop. So the
  // panel measures the screen it opens on and tightens itself: shorter graphs,
  // closer rows, a one-line footer. `density` starts from the room available
  // and `squeeze` raises it if the real content still does not fit (a plan with
  // five quota windows, a long model list). It only ever tightens while open,
  // so it cannot oscillate, and it relaxes again on the next open.
  readonly property real roomUnits: kpanel.availableCardHeight > 0
    ? (kpanel.availableCardHeight - kpanel.verticalContentInset) / Math.max(0.5, Style.spaceReal(1)) : 9999
  // Compact the contents, never the number of cards in the row. Use the
  // fitted width here so changing density cannot feed back into panelWidth.
  readonly property bool compactCards: roomUnits < 740
    || (kpanel.contentWidth > 0 && kpanel.contentWidth < Style.space(320 * cardCount))
  property int squeeze: 0
  readonly property int density: compactCards ? 2 : Math.max(roomUnits >= 960 ? 0 : roomUnits >= 830 ? 1 : 2, squeeze)
  function tight(roomy, snug, packed) { return density === 0 ? roomy : density === 1 ? snug : packed }
  Timer {
    id: fitCheck
    interval: 150
    onTriggered: {
      if (!panel.opened || panel.mode !== "cockpit" || panel.density >= 2) return
      var room = Math.min(kpanel.availableCardHeight - kpanel.verticalContentInset, Style.space(960))
      if (room > 0 && content.implicitHeight > room) {
        panel.squeeze = Math.min(2, panel.density + 1)
        fitCheck.restart()
      }
    }
  }

  // ── guidance ──────────────────────────────────────────────────────────────
  // What to do, before any of the data. The arithmetic lives in the widget so
  // the chip on the bar, the tooltips and this panel can never disagree; the
  // panel only re-reads it each second so "banked" and "come back in" move in
  // real time while it is open.
  readonly property var guidance: widget.guidance
  readonly property bool guideShown: guidance.count >= 2
  readonly property string guideHeadline: { void panel.tick; return widget.guideHeadline() }
  readonly property string guideReason: { void panel.tick; return widget.guideReason(Date.now()) }
  readonly property color guideTone: guidance.pick !== "" ? widget.subColor(guidance.pick)
    : guidance.rest.length > 0 || guidance.blocked > 0 ? panel.caution : panel.foreground
  // Everyone who is not the pick, in one breath: who is next, and when each
  // sub that needs a rest is back.
  readonly property string guideAside: {
    void panel.tick
    var g = guidance, parts = []
    if (g.pick === "") {
      if (g.rest.length > 0 && panel.widget && panel.widget.hexOffload && panel.widget.hexOffload.ready)
        return "hex idle  ·  " + panel.prettyModel(panel.widget.hexOffload.model) + " warm"
      return ""
    }
    if (g.next !== "") parts.push("then " + widget.subName(g.next))
    var now = Date.now()
    for (var i = 0; i < g.rest.length && parts.length < 2; i++) {
      var row = g.rest[i]
      if (row.comeBackAt <= now) continue
      parts.push(row.spent ? widget.subName(row.id) + " resets " + widget.calendarTime(row.comeBackAt, now)
        : "Optional " + widget.subName(row.id) + " break " + widget.spanWords(row.comeBackAt - now))
    }
    return parts.join("  ·  ")
  }
  readonly property var glowOptions: [
    { id: "pace",  label: "Over pace",    note: "using too fast" },
    { id: "burn",  label: "Burning now",  note: "last 5 minutes" },
    { id: "spent", label: "Budget spent", note: "by usage" },
    { id: "stop",  label: "Suggested pause", note: "daily target" },
    { id: "off",   label: "No glow",      note: "" }
  ]
  function glowLabel() {
    for (var i = 0; i < glowOptions.length; i++)
      if (glowOptions[i].id === glowMode) return glowOptions[i].label.toLowerCase()
    return ""
  }
  function glowFor(agent, limit, unknown) {
    void panel.tick
    var dark = { strength: 0, color: panel.foreground, breathe: false }
    var mode = panel.glowMode
    if (mode === "off") return dark
    if (mode === "burn") {
      // The only reason that needs no budget, so it also works for a
      // subscription whose quota nobody can measure.
      var now = rateNow(agent)
      if (!(now > 0)) return dark
      var usual = Math.max(1, rateHour(agent))
      return { strength: Math.min(1, 0.4 + 0.6 * Math.min(1, now / (usual * 2))),
               color: agentHot(agent), breathe: true }
    }
    // Everything below is about a budget. No measured budget, no glow: a card
    // must never light up over a number that was guessed.
    if (unknown || !limit) return dark
    var pct = Math.max(0, Math.min(1, Number(limit.percent) || 0))
    if (mode === "spent") {
      if (pct <= 0.02) return dark
      return { strength: Math.min(1, 0.15 + 0.85 * pct), color: widget.gaugeColor(pct), breathe: pct >= 0.9 }
    }
    var p = limit.pace
    if (!p) return dark
    var amber = Qt.lighter(Commons.Color.urgent, 1.35)
    if (mode === "stop") {
      if (p.overDaily === true) return { strength: 1, color: Commons.Color.urgent, breathe: true }
      var stopIn = Number(p.stopAtMs) - Date.now()
      if (!(stopIn > 0) || stopIn > 3600000) return dark
      return { strength: 0.45 + 0.55 * (1 - stopIn / 3600000), color: amber, breathe: false }
    }
    // pace: the same four stages the badge on the bar climbs through.
    var live = windowLive(limit, unknown)
    if (!live || !(live.over || live.low || live.dryAt)) return dark
    var stage = live.ratio < 0 && !live.spent && !live.low ? 1 : widget.paceStage(live.ratio, limit.percent)
    if (live.dryAt) stage = Math.max(1, stage)
    if (stage <= 0) return dark
    // Breathing means "you can still do something about this". A window that
    // is already spent out burns steady: there is nothing left to slow down.
    return { strength: [0, 0.5, 0.75, 1, 1][stage], color: live.spent || live.low ? panel.limitWarning : panel.caution, breathe: stage === 3 }
  }

  // Every per-agent figure the service carries is named <agent><Suffix>, so a
  // card asks by name instead of repeating a four-way ternary thirty times.
  function sv(agent, suffix, fallback) {
    var s = panel.svc
    if (!s) return fallback
    var v = s[agent + suffix]
    return (v === undefined || v === null) ? fallback : v
  }
  function agentName(a) {
    return a === "claude" ? "Claude" : a === "codex" ? "Codex" : a === "grok" ? "Grok" : a === "kimi" ? "Kimi" : a === "zcode" ? "Zcode" : a === "agy" ? "Antigravity" : a === "opencode" ? "OpenCode Go" : a === "hex" ? "Hex" : "Kimi"
  }
  function agentHot(a) {
    var w = panel.widget
    return a === "claude" ? w.claudeHot : a === "codex" ? w.codexHot : a === "grok" ? w.grokHot : a === "kimi" ? w.kimiHot : a === "zcode" ? w.zcodeHot : a === "agy" ? w.agyHot : a === "opencode" ? w.opencodeHot : a === "hex" ? w.hexHot : w.kimiHot
  }
  function agentWarm(a) {
    var w = panel.widget
    return a === "claude" ? w.claudeWarm : a === "codex" ? w.codexWarm : a === "grok" ? w.grokWarm : a === "kimi" ? w.kimiWarm : a === "zcode" ? w.zcodeWarm : a === "agy" ? w.agyWarm : a === "opencode" ? w.opencodeWarm : a === "hex" ? w.hexWarm : w.kimiWarm
  }
  function agentCold(a) {
    var w = panel.widget
    return a === "claude" ? w.claudeCold : a === "codex" ? w.codexCold : a === "grok" ? w.grokCold : a === "kimi" ? w.kimiCold : a === "zcode" ? w.zcodeCold : a === "agy" ? w.agyCold : a === "opencode" ? w.opencodeCold : a === "hex" ? w.hexCold : w.kimiCold
  }
  function agentShown(a) {
    return a === "claude" ? showClaude : a === "codex" ? showCodex
      : a === "grok" ? showGrok : a === "kimi" ? showKimi : a === "zcode" ? showZcode : a === "agy" ? showAgy : a === "opencode" ? showOpencode : a === "hex" ? hexShown : false
  }
  // hex: a shared Ollama box this machine only calls over HTTP. Shown once it
  // has logged a request or Burn Bar was told where it lives, and independent
  // of the local GPU lane: a machine that hides that lane still sees hex.
  readonly property bool hexShown: !!svc && (svc.hexTurns > 0 || svc.hexBoxConfigured)
  // hex's card is about the whole box, so its headline is what the box holds.
  // True when a meter in front of hex reports every client's tokens; otherwise the card is
  // honest that its token numbers are this machine's own.
  // The shell detaches the service before destroying the panel. A visibility
  // binding can still be true for one evaluation while its data disappears.
  readonly property var hexUsage: sv("hex", "All", ({}))
  readonly property var hexTelemetry: sv("hex", "Gpu", ({}))
  readonly property bool hexAllOn: hexUsage.requests !== undefined
  readonly property bool hasHexGpu: hexTelemetry.busyPct !== undefined
  function hexAllTable(key) {
    var out = {}, t = hexUsage[key]
    for (var k in t) out[k] = Number(t[k].tokens || 0)
    return out
  }
  readonly property int hexWarmCount: svc && svc.hexBoxLoaded ? svc.hexBoxLoaded.length : 0
  function hexWarmSum() {
    var t = 0, m = svc ? svc.hexWarmMs : ({})
    for (var k in m) t += Number(m[k] || 0)
    return Math.max(1, t)
  }
  // "3h 12m", "45m", "20s": how long a model stayed warm.
  function warmSpan(ms) {
    var m = Math.round(Number(ms || 0) / 60000)
    if (m >= 60) return Math.floor(m / 60) + "h " + (m % 60) + "m"
    return m >= 1 ? m + "m" : Math.round(Number(ms || 0) / 1000) + "s"
  }
  function hexState() {
    var s = svc
    if (!s || !s.hexBoxConfigured) return "Set the Ollama URL in plugin settings"
    if (!s.hexBoxOnline) return "box unreachable" + (s.hexBoxError !== "" ? ": " + plainText(s.hexBoxError, 60) : "")
    return ""
  }
  readonly property int cardCount: (showClaude ? 1 : 0) + (showCodex ? 1 : 0) + (showGrok ? 1 : 0)
    + (showKimi ? 1 : 0) + (showZcode ? 1 : 0) + (showAgy ? 1 : 0) + (showOpencode ? 1 : 0) + (showLocal ? 1 : 0) + (hexShown ? 1 : 0)

  // The 5-hour window is opt-in here: the weekly and monthly windows are the
  // ones that usually end a working day. Urgent sessions always have their
  // own warning on the card (shortWindow below).
  // Google AI Ultra exposes only a 5-hour session window, so agy keeps it when
  // no longer window exists.
  function isSessionWindow(label) { return /session|5-hour/i.test(String(label || "")) }
  function agentWindows(a) {
    var rows = sv(a, "Limits", []) || []
    var out = []
    for (var i = 0; i < rows.length; i++) {
      if (!panel.showSessionWindows && isSessionWindow(rows[i].label)) continue
      out.push(rows[i])
    }
    if (a === "agy" && rows.length > 0 && (!out.length || (panel.svc && panel.svc.agyWeekly < 0))) return rows
    return out
  }
  // The window a card is ABOUT: the weekly one where there is one, otherwise
  // the monthly pool, otherwise whatever the provider offers first.
  function primaryWindow(a) {
    if (a === "agy" && panel.widget) return panel.widget.primaryLimit(a)
    var rows = agentWindows(a)
    var i
    for (i = 0; i < rows.length; i++)
      if (/^weekly/i.test(String(rows[i].label || ""))) return rows[i]
    for (i = 0; i < rows.length; i++)
      if (/monthly \(total\)/i.test(String(rows[i].label || ""))) return rows[i]
    return rows.length > 0 ? rows[0] : null
  }
  function windowUnknown(a, limit) {
    void panel.tick
    if (!limit || !panel.svc) return true
    if (panel.svc.limitsStale(sv(a, "LimitsMeasuredAt", 0), sv(a, "LimitsLive", true))) return true
    if (panel.svc.limitExpired(limit) || panel.widget.snapshotOutrun(a)) return true
    return typeof limit.percent !== "number" || !isFinite(limit.percent) || limit.percent < 0
  }
  function windowShort(label) {
    var t = String(label || "")
    if (/monthly/i.test(t)) return "monthly"
    if (/weekly/i.test(t)) return /fable/i.test(t) ? "Fable" : "weekly"
    if (isSessionWindow(t)) return "5-hour"
    return t.toLowerCase()
  }

  // One setup option: geometric toggle pill or radio ring (never raw unicode
  // checkmarks), a label, a note, and a crisp click surface.
  component MoveButton: Rectangle {
    id: move
    required property string lane
    required property int step
    Layout.preferredWidth: Style.space(30)
    Layout.preferredHeight: Style.space(30)
    property int position: panel.widget.presentSubs.indexOf(lane)
    enabled: position >= 0 && position + step >= 0 && position + step < panel.widget.presentSubs.length
    radius: Style.space(5)
    color: hover.hovered || activeFocus ? Util.alpha(panel.heading, 0.24) : panel.faint
    opacity: enabled ? 1 : 0.28
    activeFocusOnTab: enabled
    Accessible.role: Accessible.Button
    Accessible.name: "Move " + panel.widget.subName(lane) + (step < 0 ? " up" : " down")
    Accessible.onPressAction: activate()
    function activate() { if (enabled) panel.widget.moveLane(lane, step) }
    Keys.onReturnPressed: activate()
    Keys.onSpacePressed: activate()
    HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
    TapHandler { onTapped: move.activate() }
    ToolTip.visible: hover.hovered
    ToolTip.text: Accessible.name
    ToolTip.delay: 350
    Item {
      anchors.centerIn: parent
      width: Style.space(12); height: Style.space(10)
      rotation: move.step > 0 ? 180 : 0
      Repeater {
        model: 2
        delegate: Rectangle {
          required property int index
          width: Style.space(8); height: Style.space(2); radius: 1
          anchors.centerIn: parent
          anchors.horizontalCenterOffset: (index ? 1 : -1) * Style.spaceReal(2.5)
          rotation: index ? 45 : -45
          color: panel.foreground
        }
      }
    }
  }

  component SetupRow: Rectangle {
    id: srow
    property string mark: "☐"
    property string label: ""
    property string note: ""
    property color tone: panel.foreground
    property bool on: false
    property bool noteUrgent: false
    readonly property bool isToggle: mark === "☑" || mark === "☐"
    readonly property bool isRadio: mark === "◉" || mark === "○"
    signal activated()
    Layout.fillWidth: true
    implicitHeight: Style.space(34)
    radius: Style.space(5)
    color: srowHover.hovered || activeFocus ? Util.alpha(srow.tone, 0.14)
      : srow.on ? Util.alpha(srow.tone, 0.055) : "transparent"
    activeFocusOnTab: true
    Accessible.role: isToggle ? Accessible.CheckBox : isRadio ? Accessible.RadioButton : Accessible.Button
    Accessible.name: label
    Accessible.checked: on
    Accessible.onPressAction: activated()
    Keys.onSpacePressed: activated()
    Keys.onReturnPressed: activated()
    Behavior on color { ColorAnimation { duration: 110 } }
    HoverHandler { id: srowHover }
    RowLayout {
      anchors.fill: parent
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(9)

      // Precision toggle switch for boolean options.
      Rectangle {
        visible: srow.isToggle
        Layout.preferredWidth: Style.space(22)
        Layout.preferredHeight: Style.space(12)
        radius: height / 2
        color: srow.on ? Util.alpha(srow.tone, 0.28) : Util.alpha(panel.foreground, 0.09)
        border.width: 1
        border.color: srow.on ? Util.alpha(srow.tone, 0.8) : Util.alpha(panel.foreground, 0.22)
        Rectangle {
          width: parent.height - 4
          height: width
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          x: srow.on ? parent.width - width - 2 : 2
          color: srow.on ? srow.tone : panel.dim
          Behavior on x { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        }
      }

      // Precision radio reticle for exclusive choices.
      Rectangle {
        visible: srow.isRadio
        Layout.preferredWidth: Style.space(13)
        Layout.preferredHeight: Style.space(13)
        radius: width / 2
        color: "transparent"
        border.width: 1.5
        border.color: srow.on ? srow.tone : Util.alpha(panel.foreground, 0.32)
        Rectangle {
          visible: srow.on
          anchors.centerIn: parent
          width: Style.space(6)
          height: width
          radius: width / 2
          color: srow.tone
        }
      }

      // Action icon fallback (e.g. reload glyph on Warn me again).
      Body {
        visible: !srow.isToggle && !srow.isRadio
        text: srow.mark
        color: srow.on ? srow.tone : panel.dim
        Layout.preferredWidth: Style.space(14)
      }

      Body { text: srow.label; color: srow.tone; font.bold: srow.on; Layout.fillWidth: true; Layout.minimumWidth: 0 }
      Caption { text: srow.note; Layout.maximumWidth: srow.width * 0.50; color: srow.noteUrgent ? panel.caution : panel.dim }
    }
    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: srow.activated()
    }
  }

  // A rounded verdict chip: the one word a card is really about.
  component Pill: Rectangle {
    id: pill
    property string text: ""
    property color tone: panel.foreground
    visible: text !== ""
    implicitWidth: pillText.implicitWidth + Style.space(14)
    implicitHeight: pillText.implicitHeight + Style.space(5)
    radius: Style.space(4)
    color: Util.alpha(pill.tone, 0.12)
    Text {
      id: pillText
      anchors.centerIn: parent
      text: pill.text
      textFormat: Text.PlainText
      color: pill.tone
      font.family: panel.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      font.letterSpacing: 0.6
    }
  }

  // The budget burndown. x is the window from its start to its reset, y is the
  // plan from 0 to 100%, so an even spend is simply the diagonal and the whole
  // verdict is visible as geometry: the line above the diagonal is overspend,
  // the dashed continuation is where the present rate lands, and if that
  // continuation hits the ceiling before the right edge, that is the moment the
  // subscription runs dry.
  component Burndown: Item {
    id: bd
    property var series: []
    property real elapsed: -1
    property real percent: -1
    property real projected: -1
    property color tone: panel.foreground
    // The far end of the time axis in words: without it a first-time reader
    // sees a sparkline, not a window that runs out at a reset.
    property string endText: ""
    Layout.fillWidth: true
    implicitHeight: Style.space(panel.compactCards ? 42 : panel.tight(108, 84, 62))

    function px(x) { return Math.max(0, Math.min(1, Number(x) || 0)) * bd.width }
    function py(y) { return bd.height - Math.max(0, Math.min(1, Number(y) || 0)) * bd.height }

    // What was actually sampled, always at least two points so a polyline has
    // something to draw.
    readonly property var linePoints: {
      var pts = []
      var s = bd.series || []
      for (var i = 0; i < s.length; i++) pts.push(Qt.point(px(s[i][0]), py(s[i][1])))
      if (pts.length === 0 && bd.elapsed >= 0 && bd.percent >= 0)
        pts.push(Qt.point(px(bd.elapsed), py(bd.percent)))
      if (pts.length === 1) pts.push(Qt.point(pts[0].x + 0.5, pts[0].y))
      return pts
    }
    // Before the first sample the path is unknown in shape but not at its end:
    // every window starts at zero. Drawn dim, so it reads as inferred.
    readonly property var inferredPoints: {
      var pts = [Qt.point(0, bd.height)]
      var first = bd.linePoints.length > 0 ? bd.linePoints[0] : Qt.point(0, bd.height)
      pts.push(Qt.point(first.x, first.y))
      return pts
    }
    readonly property var fillPoints: {
      var pts = [Qt.point(0, bd.height)]
      for (var i = 0; i < bd.linePoints.length; i++) pts.push(bd.linePoints[i])
      var last = bd.linePoints.length > 0 ? bd.linePoints[bd.linePoints.length - 1] : Qt.point(0, bd.height)
      pts.push(Qt.point(last.x, bd.height))
      pts.push(Qt.point(0, bd.height))
      return pts
    }
    // Where the present rate lands. Past 100% the line stops at the ceiling,
    // at the x where it crosses - the dry moment.
    readonly property bool hasProjection: bd.projected >= 0 && bd.elapsed >= 0 && bd.percent >= 0
      && bd.projected > bd.percent + 0.0005
    readonly property real dryX: bd.projected > 1
      ? bd.elapsed + (1 - bd.percent) * (1 - bd.elapsed) / Math.max(0.000001, bd.projected - bd.percent) : 1
    readonly property var projectionPoints: [
      Qt.point(px(bd.elapsed), py(bd.percent)),
      Qt.point(px(bd.hasProjection ? bd.dryX : bd.elapsed), py(bd.hasProjection ? Math.min(1, bd.projected) : bd.percent))
    ]

    // Calibrated flight-plot well: recessed obsidian glass, quarter horizontal
    // and vertical reticle hairlines, and subtle scale ticks.
    Rectangle {
      anchors.fill: parent
      radius: Style.space(5)
      gradient: Gradient {
        GradientStop { position: 0.0; color: Util.alpha(panel.foreground, 0.05) }
        GradientStop { position: 1.0; color: Util.alpha(panel.foreground, 0.015) }
      }
      border.width: 1
      border.color: Util.alpha(panel.foreground, 0.09)
    }
    Repeater {
      model: 3
      delegate: Rectangle {
        required property int index
        y: Math.round(bd.height * (index + 1) / 4)
        width: bd.width
        height: 1
        color: Util.alpha(panel.foreground, index === 1 ? 0.09 : 0.05)
      }
    }
    Repeater {
      model: 3
      delegate: Rectangle {
        required property int index
        x: Math.round(bd.width * (index + 1) / 4)
        width: 1
        height: bd.height
        color: Util.alpha(panel.foreground, 0.04)
      }
    }
    Caption {
      visible: !panel.compactCards && bd.height >= Style.space(56)
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.leftMargin: Style.space(4)
      anchors.topMargin: 1
      text: "100%"
      opacity: 0.38
    }
    Caption {
      visible: !panel.compactCards && bd.height >= Style.space(70)
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(4)
      text: "50%"
      opacity: 0.30
    }

    // Wipes in from the left on open, like every other trace in the cockpit.
    Item {
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: parent.width * panel.reveal
      clip: true

      Shape {
        width: bd.width
        height: bd.height
        layer.enabled: true
        layer.samples: 4

        // Even pace: the diagonal.
        ShapePath {
          strokeColor: Util.alpha(panel.foreground, 0.38)
          strokeWidth: 1
          strokeStyle: ShapePath.DashLine
          dashPattern: [4, 4]
          fillColor: "transparent"
          startX: 0
          startY: bd.height
          PathLine { x: bd.width; y: 0 }
        }
        // Spent so far, filled down to the floor.
        ShapePath {
          strokeColor: "transparent"
          strokeWidth: 0
          fillGradient: LinearGradient {
            x1: 0; y1: 0; x2: 0; y2: bd.height
            GradientStop { position: 0.0; color: Util.alpha(bd.tone, 0.40) }
            GradientStop { position: 1.0; color: Util.alpha(bd.tone, 0.02) }
          }
          PathPolyline { path: bd.fillPoints }
        }
        // Start of window to first sample: inferred, so dim.
        ShapePath {
          strokeColor: Util.alpha(bd.tone, 0.35)
          strokeWidth: 1.5
          strokeStyle: ShapePath.DashLine
          dashPattern: [2, 3]
          fillColor: "transparent"
          PathPolyline { path: bd.inferredPoints }
        }
        // The glow under the line, then the line.
        ShapePath {
          strokeColor: Util.alpha(bd.tone, 0.22)
          strokeWidth: 7
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathPolyline { path: bd.linePoints }
        }
        ShapePath {
          strokeColor: bd.tone
          strokeWidth: 2
          fillColor: "transparent"
          capStyle: ShapePath.RoundCap
          joinStyle: ShapePath.RoundJoin
          PathPolyline { path: bd.linePoints }
        }
        // At this rate.
        ShapePath {
          strokeColor: bd.hasProjection ? Util.alpha(bd.tone, 0.85) : "transparent"
          strokeWidth: 1.5
          strokeStyle: ShapePath.DashLine
          dashPattern: [3, 3]
          fillColor: "transparent"
          PathPolyline { path: bd.projectionPoints }
        }
      }
    }

    // Now: a hairline, an outer target reticle ring, and a dot that breathes
    // right where you actually are.
    Rectangle {
      visible: bd.elapsed >= 0
      x: Math.round(bd.px(bd.elapsed))
      width: 1
      height: bd.height
      color: Util.alpha(bd.tone, 0.34)
    }
    Rectangle {
      id: nowHalo
      visible: bd.elapsed >= 0 && bd.percent >= 0
      width: Style.space(16)
      height: width
      radius: width / 2
      x: bd.px(bd.elapsed) - width / 2
      y: bd.py(bd.percent) - height / 2
      color: Util.alpha(bd.tone, 0.14)
      border.width: 1
      border.color: Util.alpha(bd.tone, 0.45)
    }
    Rectangle {
      id: nowDot
      visible: bd.elapsed >= 0 && bd.percent >= 0
      width: Style.space(8)
      height: width
      radius: width / 2
      x: bd.px(bd.elapsed) - width / 2
      y: bd.py(bd.percent) - height / 2
      color: bd.tone
      border.width: 1.5
      border.color: panel.widget.whiteHot
      SequentialAnimation on scale {
        running: nowDot.visible && panel.opened && !panel.widget.sessionClaimsPulse
        loops: Animation.Infinite
        NumberAnimation { to: 1.35; duration: 900; easing.type: Easing.InOutQuad }
        NumberAnimation { to: 0.9; duration: 900; easing.type: Easing.InOutQuad }
        onStopped: nowDot.scale = 1
      }
    }
    // The dry moment, when the present rate reaches the ceiling early: sharp
    // rotated crimson diamond reticle at the exact ceiling intercept.
    Rectangle {
      visible: bd.hasProjection && bd.projected > 1
      width: Style.space(8)
      height: width
      rotation: 45
      x: bd.px(bd.dryX) - width / 2
      y: -height / 2 + 2
      color: Commons.Color.urgent
      border.width: 1
      border.color: panel.widget.whiteHot
    }
    AxisEnds { endText: bd.endText }
  }

  // One subscription's burn over the window, as heat-ramped bars from a floor.
  component AxisEnds: Item {
    id: ax
    // Only the reset end is labelled. A start label sat in the bottom-left
    // corner, which is exactly where the line of a barely-touched plan runs.
    property string endText: ""
    anchors.fill: parent
    Caption {
      anchors.right: parent.right; anchors.bottom: parent.bottom
      anchors.rightMargin: Style.space(4); anchors.bottomMargin: 1
      text: ax.endText
      opacity: 0.7
    }
  }

  component BurnBars: Item {
    id: bb
    property string agent: "claude"
    // The bucket field to draw, when it is not the agent's own burn (hex draws
    // the memory the box held), and the peak that scales it.
    property string series: agent
    property real seriesPeak: Number(panel.sv(bb.agent, "Peak", 1))
    Layout.fillWidth: true
    implicitHeight: Style.space(panel.compactCards ? 20 : panel.tight(52, 40, 30))
    readonly property int n: panel.buckets.length
    readonly property real slot: n > 0 ? width / n : width
    readonly property real peak: Math.max(1, bb.seriesPeak)

    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: panel.faint }
    Repeater {
      model: bb.n
      delegate: Item {
        id: bar
        required property int index
        readonly property real v: Number((panel.buckets[index] || ({}))[bb.series] || 0)
        readonly property real level: Math.min(1, Math.pow(v / bb.peak, 0.6))
        readonly property bool live: index === bb.n - 1
        readonly property color barTint: panel.widget.heat(bar.level, panel.agentCold(bb.agent), panel.agentWarm(bb.agent), panel.agentHot(bb.agent))
        x: index * bb.slot
        width: bb.slot
        height: bb.height
        // Recessed empty slot track so zero-burn buckets read as calibrated cells.
        Rectangle {
          anchors.bottom: parent.bottom
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.max(2, bb.slot - 3)
          height: bb.height - 2
          radius: 2
          color: Util.alpha(panel.foreground, 0.032)
        }
        Rectangle {
          anchors.bottom: parent.bottom
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.max(2, bb.slot - 3)
          height: Math.max(bar.v > 0 ? 2 : 0, (bb.height - 2) * bar.level) * panel.wipe(bar.index, bb.n)
          radius: 2
          gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.lighter(bar.barTint, 1.14) }
            GradientStop { position: 0.55; color: bar.barTint }
            GradientStop { position: 1.0; color: Qt.darker(bar.barTint, 1.32) }
          }
          opacity: 0.62 + 0.38 * (bar.index / Math.max(1, bb.n - 1))
          Behavior on height { NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
          Rectangle {
            visible: bar.v > 0 && parent.height >= 4
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: panel.widget.whiteHot
            opacity: 0.35 + 0.45 * bar.level
          }
        }
        // The live bucket breathes, as the live cell on the strip does.
        Rectangle {
          id: liveBox
          visible: bar.live
          anchors.horizontalCenter: parent.horizontalCenter
          width: Math.max(2, bb.slot - 3)
          height: bb.height
          radius: 2
          color: Util.alpha(panel.widget.whiteHot, panel.chartFlash * 0.25)
          border.width: 1
          border.color: panel.widget.whiteHot
          property real breathe: 0.1
          opacity: Math.min(1, breathe + panel.chartFlash)
          SequentialAnimation on breathe {
            running: bar.live && panel.opened && !panel.widget.sessionClaimsPulse
            loops: Animation.Infinite
            NumberAnimation { to: 0.45; duration: 900; easing.type: Easing.InOutQuad }
            NumberAnimation { to: 0.06; duration: 900; easing.type: Easing.InOutQuad }
            onStopped: liveBox.breathe = 0.3
          }
        }
      }
    }
  }

  // A small labelled figure, three of which make a card's rate strip.
  component MiniStat: ColumnLayout {
    id: mini
    property string label: ""
    property real value: 0
    property color tone: panel.foreground
    spacing: 0
    Layout.fillWidth: true
    Layout.preferredWidth: 1
    Counter {
      target: mini.value
      format: panel.widget.compact
      color: mini.tone
      font.pixelSize: Style.font.body
      font.bold: true
    }
    Caption { text: mini.label; font.bold: true }
  }

  // The quota, reset clock and model controls need a minimum text measure.
  // Below that width fit each body as a unit, including its hit targets.
  // The row still sizes the card frame and glow in screen coordinates.
  component CardBody: ColumnLayout {
    readonly property int inset: Style.space(parent.width < Style.space(220) ? 6 : panel.tight(13, 11, 10))
    readonly property real innerWidth: Math.max(0, parent.width - 2 * inset)
    readonly property real innerHeight: Math.max(0, parent.height - 2 * inset)
    // Measure at the fitted width only. Using the final scale here would
    // feed the row's allocated height back into its requested height.
    readonly property real fullHeight: Math.ceil(implicitHeight * innerWidth / width) + 2 * inset
    x: (parent.width - width * scale) / 2
    y: inset
    width: Math.max(Style.space(200), innerWidth)
    scale: Math.min(innerWidth / width, innerHeight / Math.max(1, implicitHeight))
    transformOrigin: Item.TopLeft
    height: scale > 0 ? innerHeight / scale : 0
    spacing: Style.space(panel.compactCards ? 3 : panel.tight(8, 6, 4))
    clip: true
  }

  // ── the card ──────────────────────────────────────────────────────────────
  // The glow itself: the card's own outline, blurred until it reads as light.
  // Only the outline is drawn, never a filled shape - the cards are nearly
  // transparent, and a filled halo behind one would flood it with colour. Half
  // the light falls outside the card and half inside, which is what a lit edge
  // does. `level` eases, so a card warms up and cools down instead of snapping.
  component CardGlow: Item {
    id: cg
    property color tone: panel.foreground
    property real strength: 0
    property bool breathe: false
    property real corner: Style.cornerRadius
    property real eased: strength
    property real breath: 1
    readonly property real level: eased * breath
    Behavior on eased { NumberAnimation { duration: 700; easing.type: Easing.InOutQuad } }
    Behavior on tone { ColorAnimation { duration: 700 } }
    anchors.fill: parent
    z: -1
    visible: level > 0.01
    opacity: Math.min(1, level)

    // Breathing runs only while the panel is open and this card is lit: a
    // closed panel animating four blurs would be heat for nobody. It also
    // holds still while a hot 5-hour window owns the one pulse on screen.
    SequentialAnimation {
      running: panel.opened && cg.breathe && cg.strength > 0 && !panel.widget.sessionClaimsPulse
      loops: Animation.Infinite
      NumberAnimation { target: cg; property: "breath"; to: 0.5; duration: 1500; easing.type: Easing.InOutSine }
      NumberAnimation { target: cg; property: "breath"; to: 1; duration: 1500; easing.type: Easing.InOutSine }
      onStopped: cg.breath = 1
    }

    // The outline sits just OUTSIDE the card, so most of the light falls into
    // the gap between cards and the text inside stays on a clean background.
    Rectangle {
      id: cgEdge
      anchors.fill: parent
      anchors.margins: -border.width
      radius: cg.corner + border.width
      color: "transparent"
      border.width: Style.space(6)
      border.color: cg.tone
      visible: false
    }
    // Two passes of the same outline: a wide soft one for the halo, a tight
    // one for the hot rim. One blur alone is either a smear or a hairline.
    MultiEffect {
      source: cgEdge
      anchors.fill: cgEdge
      blurEnabled: true
      blur: 1
      blurMax: 64
      autoPaddingEnabled: true
      opacity: 0.8
    }
    MultiEffect {
      source: cgEdge
      anchors.fill: cgEdge
      blurEnabled: true
      blur: 1
      blurMax: 18
      autoPaddingEnabled: true
    }
  }

  component SubCard: Rectangle {
    id: card
    property string agent: "claude"

    readonly property color accent: panel.agentHot(agent)
    // No tick here: a fresh array every second made the Repeater below tear
    // down and rebuild every window row once a second. The rows read the tick
    // themselves for their countdowns.
    // The main comparison already displays its quota and clock. Reserve the
    // list for additional limits, retaining the primary when it is unreadable.
    readonly property var windows: {
      var rows = panel.agentWindows(agent)
      var main = primary && !primaryUnknown && (budgetHero || pace) ? primary.label : ""
      var alert = shortWindow.alertLabel
      return rows.filter(function(row) { return row.label !== main && row.label !== alert })
    }
    readonly property var primary: panel.primaryWindow(agent)
    readonly property bool primaryUnknown: panel.windowUnknown(agent, primary)
    readonly property var pace: live && primary ? primary.pace : null
    readonly property bool uncertain: !!live && panel.widget.snapshotOutrun(agent)
    readonly property var verdict: uncertain && live && !live.spent
      ? {word: "SNAPSHOT", color: panel.dim} : panel.paceVerdict(primary, primaryUnknown, live)
    readonly property var sentence: {
      if (uncertain && live && !live.spent)
        return {text: "Usage changed. Check your provider's latest reading.", urgent: false}
      return panel.paceText(primary, primaryUnknown, live)
    }
    // Budget leads when there is a budget to lead with; a subscription whose
    // quota is unknown falls back to tokens rather than printing a dash at
    // display size.
    readonly property bool budgetHero: panel.heroMode === "budget" && primary !== null && !primaryUnknown
    readonly property bool hexAll: agent === "hex" && panel.hexAllOn
    readonly property bool warmMode: agent === "hex" && !panel.hexAllOn && Object.keys(panel.sv("hex", "WarmMs", ({}))).length > 0
    readonly property real total: hexAll ? Number(panel.hexUsage.prompt || 0) + Number(panel.hexUsage.output || 0)
      : Number(panel.sv(agent, "Total", 0))
    // Nothing burned in the window: the budget half of the card still matters,
    // the burn half is rows of zeros and an empty graph. It collapses to a line.
    readonly property bool active: total > 0
    readonly property var split: hexAll ? ({ input: panel.hexUsage.prompt, cacheWrite: 0, output: panel.hexUsage.output, cacheRead: 0 })
      : panel.sv(agent, "Split", ({}))
    readonly property real splitSum: Math.max(1, panel.splitTotal(split))
    // hex ranks models by how long each stayed warm on the box (any client); the others by tokens.
    readonly property var models: panel.sortedModels(warmMode ? panel.sv("hex", "WarmMs", ({}))
      : hexAll ? panel.hexAllTable("byModel") : panel.sv(agent, "ByModel", ({})))
    readonly property real modelTotal: warmMode ? panel.hexWarmSum() : total
    readonly property string tier: (agent === "kimi" || agent === "grok" || agent === "agy") ? String(panel.sv(agent, "PlanTier", "")) : ""
    // Who this subscription is signed in to. Fred, 2026-10-13: people run more than
    // one subscription and want to see which login each card is reading.
    readonly property string account: panel.widget.showAccounts ? String(panel.sv(agent, "Account", "")) : ""
    readonly property var planChange: agent === "grok" ? panel.sv("grok", "PlanChange", ({})) : ({})
    readonly property var glow: panel.glowFor(agent, primary, primaryUnknown)
    // Where this sub stands this second, and whether it is the one to use.
    readonly property var live: {
      void panel.tick
      if (primaryUnknown || !primary) return null
      var main = panel.widget.primaryLimit(agent)
      return main && primary.label === main.label ? panel.widget.liveFor(agent, Date.now())
        : panel.windowLive(primary, primaryUnknown)
    }
    readonly property bool isPick: panel.guideShown && panel.guidance.pick === agent
    readonly property bool lit: visible && Number(glow.strength) > 0
    readonly property var trust: {
      void panel.tick
      return panel.limitNote(panel.sv(agent, "LimitsMeasuredAt", 0), String(panel.sv(agent, "LimitsStatus", "")),
        String(panel.sv(agent, "LimitsHelp", "")), panel.sv(agent, "LimitsLive", true),
        agent === "kimi" ? panel.sv("kimi", "LimitsInfo", false)
          : agent === "agy" ? panel.sv("agy", "LimitsInfo", false) : false,
        agent)
    }

    visible: panel.agentShown(agent)
    Layout.fillWidth: visible
    Layout.fillHeight: true
    Layout.preferredWidth: visible ? 1 : 0
    Layout.minimumWidth: 0
    implicitHeight: visible ? body.fullHeight : 0
    radius: Style.space(12)
    color: card.isPick ? Util.alpha(card.accent, 0.07) : panel.surface
    border.width: 1
    border.color: card.lit ? Util.alpha(card.glow.color, 0.45 + 0.45 * Number(card.glow.strength))
      : card.isPick ? Util.alpha(card.accent, 0.65) : panel.faint
    opacity: panel.reveal
    transform: Translate { y: (1 - panel.reveal) * 12 }

    CardGlow {
      tone: card.glow.color
      strength: card.visible ? Number(card.glow.strength) : 0
      breathe: card.glow.breathe === true
      corner: card.radius
    }

    CardBody {
      id: body

      // ── name · status pip · tier · verdict ─────────────────────────────
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(panel.compactCards ? 4 : 7)
        // Live flight-deck status orb: pulses when tokens are moving right now.
        Item {
          readonly property bool hot: card.agent === "hex"
            ? (panel.rateNow("hex") > 0
               || (card.hexAll && Number(panel.hexUsage.inflight || 0) > 0)
               || (panel.hasHexGpu && (Number(panel.hexTelemetry.busyPct || 0) >= 15 || Number(panel.hexTelemetry.avgBusyPct || 0) >= 15)))
            : panel.rateNow(card.agent) > 0
          Layout.preferredWidth: Style.space(8)
          Layout.preferredHeight: Style.space(8)
          Rectangle {
            visible: parent.hot
            anchors.centerIn: parent
            width: Style.space(13)
            height: width
            radius: width / 2
            color: Util.alpha(card.accent, 0.25)
            opacity: 0.4 + 0.6 * Math.abs(Math.sin(panel.widget.emberPhase * 1.6))
          }
          Rectangle {
            anchors.centerIn: parent
            width: Style.space(6)
            height: width
            radius: width / 2
            color: parent.hot ? card.accent : card.active ? Util.alpha(card.accent, 0.72) : "transparent"
            border.width: parent.hot || card.active ? 0 : 1
            border.color: Util.alpha(card.accent, 0.45)
          }
        }
        Text {
          text: panel.agentName(card.agent)
          textFormat: Text.PlainText
          color: card.accent
          font.family: panel.fontFamily
          font.pixelSize: panel.compactCards ? Style.font.body : Style.font.title
          font.bold: true
          font.letterSpacing: panel.compactCards ? 0 : 0.8
          elide: Text.ElideRight
          Layout.preferredWidth: Math.ceil(implicitWidth)
        }
        Caption {
          text: card.tier !== "" ? card.tier + " plan" : ""
          Layout.fillWidth: true
          Layout.minimumWidth: 0
        }
        Pill { text: card.isPick ? (panel.guidance.urgent ? "USE NOW" : "PICK") : card.verdict.word
               tone: card.isPick ? card.accent : card.verdict.color }
      }

      // ── who is signed in ───────────────────────────────────────────────
      RowLayout {
        visible: card.agent !== "hex" && card.agent !== "zcode"
        Layout.fillWidth: true
        Caption {
          Layout.fillWidth: true
          Layout.minimumWidth: 0
          text: card.account
          elide: Text.ElideMiddle
        }
        Caption {
          text: { void panel.tick; return panel.widget.readingLabel(card.agent, Date.now()) }
          color: card.primaryUnknown ? panel.caution : panel.dim
        }
      }

      // Show the runout and reset together even when all sessions are listed.
      // Only the label feeds the list, so the countdown never rebuilds it.
      Rectangle {
        id: shortWindow
        readonly property var heat: {
          void panel.tick
          return card.agent !== "hex" && panel.widget ? panel.widget.sessionHeatFor(card.agent, Date.now()) : null
        }
        readonly property var row: heat && heat.hot ? panel.widget.sessionLimit(card.agent) : null
        readonly property string alertLabel: row && !panel.isSessionWindow(card.primary ? card.primary.label : "") ? row.label : ""
        readonly property var v: {
          if (!row) return { word: "", color: panel.dim }
          return { word: heat.spent ? "WAIT" : "SLOW", color: panel.limitWarning }
        }
        readonly property color tone: heat && (heat.spent || heat.used >= 0.9) ? panel.limitWarning : panel.caution
        visible: alertLabel !== ""
        Layout.fillWidth: true
        implicitHeight: Style.space(panel.compactCards ? 24 : panel.tight(32, 30, 28))
        radius: Style.space(6)
        gradient: Gradient {
          orientation: Gradient.Horizontal
          GradientStop { position: 0.0; color: Util.alpha(shortWindow.tone, 0.17) }
          GradientStop { position: 1.0; color: Util.alpha(shortWindow.tone, 0.05) }
        }
        border.width: 1
        border.color: Util.alpha(tone, 0.65)
        RowLayout {
          anchors.fill: parent
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(8)
          spacing: Style.space(8)
          Text {
            textFormat: Text.PlainText
            color: shortWindow.tone
            font.family: panel.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
            Layout.minimumWidth: 0
            text: shortWindow.heat && shortWindow.heat.hot
              ? "5H " + panel.widget.quotaShare(shortWindow.heat.used, false) : ""
          }
          // Run-out first, because it is the fact that matters here. Side by
          // side with another card the full line does not fit, so it takes
          // the longest form that does, measured, rather than eliding the end.
          // The room is the holder's, which only the layout sizes; the text's
          // own width would follow the words it is choosing.
          Item {
            id: shortRoom
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            implicitHeight: shortWords.implicitHeight
            readonly property var forms: {
              void panel.tick
              return panel.widget.sessionRowWords(shortWindow.heat, Date.now(),
                function(ms) { return Qt.formatDateTime(new Date(ms), "h:mm AP") })
            }
            Caption {
              id: shortWords
              width: shortRoom.width
              anchors.verticalCenter: parent.verticalCenter
              text: {
                var f = shortRoom.forms
                for (var i = 0; i < f.length - 1; i++)
                  if (Math.ceil(shortMetrics.advanceWidth(f[i])) <= shortRoom.width) return f[i]
                return f.length > 0 ? f[f.length - 1] : ""
              }
            }
            FontMetrics { id: shortMetrics; font: shortWords.font }
          }
          Pill { text: shortWindow.v.word; tone: shortWindow.v.color }
        }
      }

      // ── the headline: budget or tokens, click to flip ──────────────────
      Item {
        Layout.fillWidth: true
        implicitHeight: heroRow.implicitHeight
        RowLayout {
          id: heroRow
          // Quota figures never count up through fake readings on open.
          Text {
            visible: card.budgetHero
            text: (card.budgetHero && card.primary)
              ? panel.widget.quotaShare(card.primary.percent, true) : ""
            color: card.live && card.live.spent ? panel.limitWarning : panel.foreground
            font.family: panel.fontFamily
            font.pixelSize: panel.compactCards ? Style.font.display : Style.font.displayLarge
            font.bold: true
            textFormat: Text.PlainText
          }
          anchors.left: parent.left
          anchors.right: parent.right
          spacing: Style.space(10)
          Counter {
            id: heroValue
            visible: !card.budgetHero
            target: card.agent === "hex"
              ? (panel.hasHexGpu && Number(panel.hexTelemetry.vramUsedGb || 0) > 0
                  ? Number(panel.hexTelemetry.vramUsedGb) : Number(panel.sv("hex", "ResidentGb", 0)))
              : card.total
            format: card.agent === "hex" ? function(v) { return Math.round(v) + " GB" }
              : panel.widget.compact
            color: card.accent
            font.pixelSize: panel.compactCards ? Style.font.display : Style.font.displayLarge
            font.bold: true
          }
          ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.alignment: Qt.AlignVCenter
            spacing: 0
            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(6)
              Caption {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                font.bold: true
                color: panel.foreground
                text: card.agent === "hex"
                  ? (panel.hasHexGpu && Number(panel.hexTelemetry.vramTotalGb || 0) > 0
                      ? panel.compactCards ? "of " + Math.round(Number(panel.hexTelemetry.vramTotalGb)) + " GB · " + panel.hexWarmCount + " warm"
                      : "GPU memory of " + Math.round(Number(panel.hexTelemetry.vramTotalGb)) + " GB  ·  "
                        + panel.hexWarmCount + " Ollama warm (" + Math.round(Number(panel.sv("hex", "ResidentGb", 0))) + " GB)"
                      : "resident now  ·  " + panel.hexWarmCount + " warm of " + panel.sv("hex", "Installed", 0) + " installed")
                  : (card.budgetHero && card.primary)
                  ? (panel.isSessionWindow(card.primary.label) ? "left (5h)" : width < Style.space(91) ? "left" : "left this " + panel.widget.windowWord(card.primary))
                  : "tokens  ·  last " + panel.widget.windowLabel(panel.windowMinutes)
              }
              Caption {
                // Lives on line 1 so line 2 gets full width to the card edge and
                // never clips the reset countdown on narrow cards.
                visible: card.budgetHero && !card.uncertain && text !== ""
                text: panel.allowanceText(card.live)
                color: card.accent
                font.bold: true
                font.pixelSize: panel.compactCards ? Style.font.bodySmall : Style.font.body
              }
            }
            Caption {
              id: resetCaption
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              readonly property string details: {
                void panel.tick
                // Held in a local: primary can go null a beat before budgetHero
                // follows it, and reading it twice logged a TypeError each time.
                var primary = card.primary
                if (card.budgetHero && primary) {
                  // A surprise reset mid-window: say so, or a week that reads
                  // 11% on a Thursday night looks like a broken meter.
                  var gift = card.pace ? Number(card.pace.giftAt) || 0 : 0
                  // A plan change mid-window moves the percentage without
                  // anything being spent (14% to 8% on Plus to Heavy).
                  var pc = card.planChange
                  var change = pc && Number(pc.at) > 0
                    ? "  ·  " + (pc.direction === "up" ? "upgraded to " : pc.direction === "down" ? "moved down to " : "plan now ")
                      + String(pc.to) + " " + Qt.formatDateTime(new Date(Number(pc.at)), "ddd h:mm AP") : ""
                  // Reset time leads so a narrow card can never elide it.
                  return panel.widget.resetText(panel.widget.resetTime(primary), Date.now(), false)
                    + "  ·  " + panel.widget.compact(card.total) + " tokens"
                    + (gift > 0 ? "  ·  bonus reset " + Qt.formatDateTime(new Date(gift), "ddd h:mm AP") : "")
                    + change
                }
                if (card.primary && !card.primaryUnknown)
                  return panel.widget.resetText(panel.widget.resetTime(card.primary), Date.now(), false)
                    + "  ·  " + panel.widget.quotaShare(card.primary.percent, false) + " of " + panel.windowShort(card.primary.label) + " quota used"
                if (card.agent === "hex") {
                  if (panel.hexState() !== "") return panel.hexState()
                  if (panel.hasHexGpu) {
                    var g = panel.hexTelemetry
                    if (panel.compactCards)
                      return "GPU " + Math.round(Number(g.busyPct || 0)) + "%"
                        + (g.tempC !== undefined ? " " + Math.round(Number(g.tempC)) + "°C" : "")
                        + (g.powerW !== undefined ? " " + Math.round(Number(g.powerW)) + "W" : "")
                    return "GPU " + Math.round(Number(g.busyPct || 0)) + "% now (" + Math.round(Number(g.avgBusyPct || 0)) + "% 1m)"
                      + (g.tempC !== undefined ? "  ·  " + Math.round(Number(g.tempC)) + "°C" : "")
                      + (g.powerW !== undefined ? "  ·  " + Math.round(Number(g.powerW)) + " W" : "")
                  }
                  return panel.sv("hex", "DiskGb", 0) + " GB installed  ·  ollama " + panel.sv("hex", "Version", "") + "  ·  all clients"
                }
                return panel.sv(card.agent, "Turns", 0) + " turns  ·  " + panel.sv(card.agent, "Sessions", 0) + " sessions"
              }
              // Drop whole secondary items, never a piece of a time or unit.
              text: {
                if (!card.primary || card.primaryUnknown || resetMetrics.advanceWidth(details) <= width) return details
                var reset = panel.widget.resetTime(card.primary)
                var full = panel.widget.resetText(reset, Date.now(), false)
                return resetMetrics.advanceWidth(full) <= width ? full : panel.widget.resetText(reset, Date.now(), true)
              }
              FontMetrics { id: resetMetrics; font: resetCaption.font }
            }
          }
        }
        MouseArea {
          id: heroFlip
          anchors.fill: parent
          hoverEnabled: true
          enabled: !!card.primary && !card.primaryUnknown
          cursorShape: Qt.PointingHandCursor
          ToolTip.visible: containsMouse
          ToolTip.text: resetCaption.details + (card.live && !card.live.spent && !card.uncertain
            ? "\nTargets are a share of the full quota. Breaks are optional." : "")
            + (panel.heroMode === "budget" ? "\nShow tokens" : "\nShow remaining budget")
          ToolTip.delay: 300
          onClicked: panel.widget.setHeroMode(panel.heroMode === "budget" ? "tokens" : "budget")
        }
      }

      // Compare like percentages on the same baseline, even in token mode.
      Rectangle {
        id: standing
        visible: !!card.live
        Layout.fillWidth: true
        implicitHeight: Style.space(panel.compactCards ? 24 : panel.tight(32, 30, 28))
        color: Util.alpha(card.verdict.color, 0.08)
        radius: Style.space(5)
        RowLayout {
          anchors.fill: parent
          anchors.leftMargin: Style.space(8)
          anchors.rightMargin: Style.space(8)
          spacing: Style.space(6)
          Body {
            text: card.live ? panel.widget.quotaShare(card.live.used, false) + " used" : ""
            font.bold: true
            color: card.verdict.color
          }
          BudgetGauge {
            fraction: card.live ? card.live.used : 0
            elapsed: card.live ? card.live.elapsed : -1
            accent: card.verdict.color
            implicitHeight: Style.space(7)
            Layout.minimumWidth: 0
          }
          Body {
            text: card.live ? panel.shareText(card.live.elapsed) + " elapsed" : ""
            elide: Text.ElideRight
            Layout.minimumWidth: 0
          }
        }
      }

      RowLayout {
        visible: !!card.pace && card.pace.todayAllowance >= 0 && !card.uncertain && !card.live.spent
        Layout.fillWidth: true
        spacing: Style.space(4)
        Caption { text: "Today"; font.bold: true }
        Body {
          Layout.fillWidth: true
          horizontalAlignment: Text.AlignHCenter
          text: card.pace ? panel.shareText(card.pace.todayUsed) + " of " + panel.shareText(card.pace.todayAllowance) : ""
        }
        Body {
          text: card.pace ? panel.shareText(card.pace.todayRemaining || 0) + " left" : ""
          color: card.pace && card.pace.overDaily ? panel.caution : card.accent
          font.bold: true
        }
      }

      // Each chart and list gets the full width of its card.
      ColumnLayout {
        id: budgetGrid
        visible: card.pace !== null || card.windows.length > 0 || (card.agent !== "hex" && card.trust.text !== "")
        Layout.fillWidth: true
        spacing: body.spacing

        // ── burndown: the verdict as geometry ────────────────────────────
        ColumnLayout {
          id: burndownCol
          visible: card.pace !== null
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.alignment: Qt.AlignTop
          spacing: Style.space(panel.compactCards ? 2 : panel.tight(6, 4, 3))

          RowLayout {
            Layout.fillWidth: true
            visible: card.pace !== null
            Caption {
              Layout.fillWidth: true
              font.bold: true
              text: !card.primary ? "" : panel.compactCards ? panel.windowShort(card.primary.label).toUpperCase()
                : "BURNDOWN  ·  " + String(card.primary.label).toUpperCase()
            }
            Caption { text: "even pace"; visible: card.pace !== null }
          }
          Burndown {
            visible: card.pace !== null
            series: card.pace ? (card.pace.series || []) : []
            elapsed: card.live ? card.live.elapsed : -1
            percent: card.primary && !card.primaryUnknown ? Number(card.primary.percent) : -1
            projected: card.pace && Number(card.pace.ratePerHour) > 0.00005 ? Number(card.pace.projected) : -1
            tone: card.verdict.word !== "" ? card.verdict.color : card.accent
            // The header always has the reset. On compact charts a second
            // label here would cover the projection.
            endText: !panel.compactCards && card.live ? panel.widget.resetText(card.live.resetsMs, Date.now(), true) : ""
          }
          Body {
            visible: card.sentence.text !== ""
            Layout.fillWidth: true
            text: card.sentence.text
            Layout.minimumHeight: panel.compactCards ? 0 : Math.ceil(font.pixelSize * 2.9)
            color: card.sentence.urgent ? card.verdict.color : panel.foreground
            wrapMode: Text.WordWrap
            maximumLineCount: panel.compactCards ? 2 : 4
            elide: panel.compactCards ? Text.ElideRight : Text.ElideNone
          }
        }

        // ── every window this plan meters ────────────────────────────────
        ColumnLayout {
          id: windowsCol
          visible: card.windows.length > 0 || (card.agent !== "hex" && card.trust.text !== "")
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.alignment: Qt.AlignTop
          spacing: Style.space(panel.compactCards ? 3 : panel.tight(6, 4, 3))

          Flickable {
            id: windowsScroll
            visible: card.windows.length > 0
            Layout.fillWidth: true
            implicitHeight: panel.compactCards
              ? Math.min(windowsList.implicitHeight, Style.space(52))
              : Math.min(windowsList.implicitHeight, Style.space(panel.tight(145, 112, 85)))
            contentWidth: width
            contentHeight: windowsList.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height
            clip: true
            ColumnLayout {
              id: windowsList
              width: windowsScroll.width
              spacing: Style.space(panel.compactCards ? 3 : panel.tight(6, 4, 3))
              Repeater {
                // Bind by length so fresh arrays from panel.tick / history reloads
                // update bindings in place instead of destroying and re-wiping gauges.
                model: card.windows.length
                delegate: ColumnLayout {
                  id: win
                  required property int index
                  readonly property var limitRow: index >= 0 && index < card.windows.length ? card.windows[index] : null
                  readonly property bool unknown: panel.windowUnknown(card.agent, limitRow)
                  readonly property var reading: panel.windowLive(limitRow, unknown)
                  readonly property var v: panel.paceVerdict(limitRow, unknown, reading)
                  Layout.fillWidth: true
                  spacing: 2
                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)
                    Body { text: !win.limitRow ? "" : panel.compactCards ? panel.windowShort(win.limitRow.label) : win.limitRow.label; Layout.fillWidth: true; Layout.minimumWidth: 0 }
                    Caption {
                      text: {
                        void panel.tick
                        if (!win.limitRow) return ""
                        if (win.unknown) return panel.svc && panel.svc.limitExpired(win.limitRow) ? "Awaiting new usage" : "Usage unknown"
                        var reset = panel.widget.resetTime(win.limitRow)
                        return panel.compactCards && reset > Date.now() ? "in " + panel.untilText(new Date(reset).toISOString())
                          : panel.widget.resetText(reset, Date.now(), true)
                      }
                    }
                    Body {
                      text: win.unknown || !win.limitRow ? "--" : panel.widget.quotaShare(win.limitRow.percent, false)
                      color: win.unknown ? panel.dim : (win.v.word !== "" ? win.v.color : panel.foreground)
                      font.bold: true
                      Layout.preferredWidth: Style.space(38)
                      horizontalAlignment: Text.AlignRight
                    }
                  }
                  BudgetGauge {
                    implicitHeight: Style.space(7)
                    fraction: win.unknown || !win.limitRow ? 0 : Number(win.limitRow.percent)
                    elapsed: win.reading ? win.reading.elapsed : -1
                    accent: win.unknown ? panel.dim : (win.v.word !== "" ? win.v.color : card.accent)
                  }
                }
              }
            }
          }
          Caption {
            visible: card.agent !== "hex" && card.trust.text !== ""
            Layout.fillWidth: true
            text: card.trust.text
            color: card.trust.urgent === true ? Commons.Color.urgent : panel.dim
            wrapMode: Text.WordWrap
            maximumLineCount: panel.compactCards ? (card.active ? 2 : 4) : 2147483647
            elide: panel.compactCards ? Text.ElideRight : Text.ElideNone
          }
        }
      }

      Caption {
        visible: !card.active && !(card.agent === "hex" && panel.svc && panel.svc.hexBoxConfigured)
        Layout.fillWidth: true
        text: {
          void panel.tick
          var last = Number(panel.sv(card.agent, "LastAt", 0))
          return "no burn in the last " + panel.widget.windowLabel(panel.windowMinutes)
            + (last > 0 ? "  ·  last active " + panel.agoText(last) : "")
        }
      }

      ColumnLayout {
        id: burnGrid
        visible: card.active || card.agent === "hex"
        Layout.fillWidth: true
        spacing: body.spacing

        ColumnLayout {
          id: burnCol
          visible: card.active || card.agent === "hex"
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.alignment: Qt.AlignTop
          spacing: Style.space(panel.compactCards ? 2 : panel.tight(6, 4, 3))

          // ── burn: how hard, and when ───────────────────────────────────
          RowLayout {
            visible: card.active && card.agent !== "hex"
            Layout.fillWidth: true
            Caption { Layout.fillWidth: true; font.bold: true; text: panel.compactCards ? "TOKENS / MIN" : "BURN  ·  TOKENS / MIN" }
            Caption {
              text: "peak " + panel.widget.compact(panel.sv(card.agent, "Peak", 0))
                + (!panel.compactCards && panel.sv(card.agent, "PeakAt", 0) > 0 ? " at " + panel.clockText(panel.sv(card.agent, "PeakAt", 0)) : "")
            }
          }
          // ── hex: what the box held, whoever asked ──────────────────────
          Caption {
            visible: card.agent === "hex"
            Layout.fillWidth: true
            font.bold: true
            text: panel.compactCards ? (panel.hasHexGpu ? "GPU  /  ALL CLIENTS" : "RESIDENT MEMORY") : panel.hasHexGpu ? "BOX GPU  ·  MEMORY & COMPUTE  ·  ALL CLIENTS" : "BOX MEMORY  ·  GB RESIDENT OVER TIME  ·  ALL CLIENTS"
          }
          RowLayout {
            visible: card.agent === "hex"
            Layout.fillWidth: true
            spacing: Style.space(8)
            MiniStat {
              label: panel.hasHexGpu ? "GPU %" : "PEAK GB"
              value: panel.hasHexGpu ? Number(panel.hexTelemetry.busyPct || 0) : Number(panel.sv("hex", "PeakGb", 0))
              tone: card.accent
            }
            MiniStat {
              label: panel.hasHexGpu ? "1M AVG %" : "SWAPS"
              value: panel.hasHexGpu ? Number(panel.hexTelemetry.avgBusyPct || 0) : Number(panel.sv("hex", "Swaps", 0))
              tone: !panel.hasHexGpu && panel.widget && panel.widget.hexThrash && panel.widget.hexThrash.thrashing ? Commons.Color.urgent : panel.foreground
            }
            MiniStat {
              label: panel.hasHexGpu ? "PEAK GB" : "BUSY %"
              value: panel.hasHexGpu ? Number(panel.sv("hex", "PeakGb", 0)) : Number(panel.sv("hex", "BusyPct", 0))
            }
            MiniStat {
              visible: panel.hasHexGpu
              label: "SWAPS"
              value: Number(panel.sv("hex", "Swaps", 0))
              tone: panel.widget && panel.widget.hexThrash && panel.widget.hexThrash.thrashing ? Commons.Color.urgent : panel.foreground
            }
          }
          BurnBars { agent: "hex"; series: "hexGb"; seriesPeak: Number(panel.sv("hex", "PeakGb", 0)); visible: card.agent === "hex" }

          RowLayout {
            visible: card.active && card.agent !== "hex"
            Layout.fillWidth: true
            spacing: Style.space(8)
            MiniStat { label: "/MIN NOW"; value: panel.rateNow(card.agent); tone: card.accent }
            MiniStat { label: "/MIN 1H"; value: panel.rateHour(card.agent) }
            MiniStat { label: "/MIN " + panel.widget.windowLabel(panel.windowMinutes).toUpperCase(); value: panel.rateWindow(card.agent) }
          }
          BurnBars { agent: card.agent; visible: card.active && card.agent !== "hex" }
        }

        // ── what burned, and how much came out of the cache ──────────────
        ColumnLayout {
          id: mixCol
          visible: card.active
          Layout.fillWidth: true
          Layout.preferredWidth: 1
          Layout.minimumWidth: 0
          Layout.alignment: Qt.AlignTop
          spacing: Style.space(panel.compactCards ? 2 : panel.tight(6, 4, 3))

          RowLayout {
            Layout.fillWidth: true
            Caption { font.bold: true; text: card.agent === "hex" ? (panel.compactCards ? (card.hexAll ? "ALL" : "LOCAL") : card.hexAll ? "TOKENS  ·  ALL CLIENTS" : "TOKENS FROM THIS MACHINE ONLY") : "TOKEN MIX" }
            Caption {
              Layout.minimumWidth: 0
              Layout.fillWidth: true
              horizontalAlignment: Text.AlignRight
              text: card.agent === "hex"
                ? (card.hexAll ? panel.hexUsage.requests : panel.sv("hex", "Turns", 0)) + (panel.compactCards ? " req" : " requests")
                  + (card.hexAll && panel.hexUsage.errors > 0 ? ", " + panel.hexUsage.errors + " failed" : "")
                  + ((card.hexAll ? panel.hexUsage.tokPerSec : Number(panel.sv("hex", "TokPerSec", 0))) > 0
                      ? (panel.compactCards ? " · " : "  ·  ") + Number(card.hexAll ? panel.hexUsage.tokPerSec : Number(panel.sv("hex", "TokPerSec", 0))).toFixed(0) + " tok/s" : "")
                : panel.compactCards ? Math.round(panel.cacheShare(card.split) * 100) + "% cached"
                : "cache read " + panel.widget.compact(card.split.cacheRead || 0) + "  ·  "
                + Math.round(panel.cacheShare(card.split) * 100) + "% of input"
              color: card.accent
              font.bold: true
            }
          }
          Item {
            Layout.fillWidth: true
            implicitHeight: Style.space(panel.compactCards ? 6 : 8)
            Rectangle { anchors.fill: parent; radius: height / 2; color: panel.faint }
            Row {
              anchors.fill: parent
              Rectangle {
                height: parent.height
                width: parent.width * Number(card.split.input || 0) / card.splitSum * panel.reveal
                color: Util.alpha(card.accent, 0.45)
                Behavior on width { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
              }
              Rectangle {
                height: parent.height
                width: parent.width * Number(card.split.cacheWrite || 0) / card.splitSum * panel.reveal
                color: Util.alpha(card.accent, 0.75)
                Behavior on width { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
              }
              Rectangle {
                height: parent.height
                width: parent.width * Number(card.split.output || 0) / card.splitSum * panel.reveal
                color: card.accent
                Behavior on width { NumberAnimation { duration: 500; easing.type: Easing.OutCubic } }
              }
            }
          }
          Caption {
            Layout.fillWidth: true
            text: "in " + panel.widget.compact(card.split.input || 0)
              + (card.agent === "hex" ? "" : (panel.compactCards ? "  write " : "  ·  cache-write ") + panel.widget.compact(card.split.cacheWrite || 0))
              + (panel.compactCards ? "  out " : "  ·  out ") + panel.widget.compact(card.split.output || 0)
          }
        }
      }

      // Currently loaded models on hex (merged from the duplicate local GPU card).
      Caption {
        visible: card.agent === "hex" && panel.hexWarmCount > 0
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        color: card.accent
        font.bold: true
        text: {
          void panel.tick
          var rows = panel.svc && panel.svc.hexBoxLoaded ? panel.svc.hexBoxLoaded : []
          var parts = []
          for (var i = 0; i < Math.min(2, rows.length); i++) {
            var m = rows[i]
            var piece = panel.plainText(m.name, 28)
            if (Number(m.vramGb) > 0) piece += " " + Number(m.vramGb).toFixed(1) + "GB"
            var exp = Number(m.expiresAt)
            if (isFinite(exp) && exp > 0)
              piece += " (" + (exp - Date.now() > 315360000000 ? "pinned" : panel.untilText(new Date(exp).toISOString())) + ")"
            parts.push(piece)
          }
          if (rows.length > 2) parts.push("+" + (rows.length - 2) + " more")
          return "WARM NOW  ·  " + parts.join("  ·  ")
        }
      }

      // ── which models did the burning ───────────────────────────────────
      Caption {
        visible: (card.active || card.agent === "hex") && card.models.length > 0
        Layout.fillWidth: true
        font.bold: true
        text: card.warmMode ? "MOST TIME WARM  ·  ALL CLIENTS" : card.hexAll ? "BY MODEL  ·  ALL CLIENTS" : "BY MODEL"
      }
      Flickable {
        id: modelsScroll
        visible: (card.active || card.agent === "hex") && card.models.length > 0
        Layout.fillWidth: true
        implicitHeight: panel.compactCards
          ? Math.min(modelsList.implicitHeight, Style.space(36))
          : Math.min(modelsList.implicitHeight, Style.space(84))
        contentWidth: width
        contentHeight: modelsList.implicitHeight
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        clip: true
        ColumnLayout {
          id: modelsList
          width: modelsScroll.width
          spacing: Style.space(panel.compactCards ? 2 : panel.tight(4, 3, 2))
          Repeater {
            // Bind by length so 5s history reloads update rows in place
            // without tearing down an active hover tooltip.
            model: card.active || card.agent === "hex" ? card.models.length : 0
            delegate: RowLayout {
              id: modelRow
              required property int index
              readonly property var modelEntry: index >= 0 && index < card.models.length ? card.models[index] : null
              readonly property real share: modelEntry && card.modelTotal > 0 ? modelEntry.tokens / card.modelTotal : 0
              Layout.fillWidth: true
              spacing: Style.space(6)
              Body {
                id: modelLabel
                text: modelRow.modelEntry ? panel.prettyModel(modelRow.modelEntry.id) : ""
                Layout.preferredWidth: Math.min(Style.space(92), Math.max(Style.space(56), card.width * 0.32))
                Layout.minimumWidth: 0
                HoverHandler { id: modelHover }
                PanelToolTip {
                  visible: modelHover.hovered && modelLabel.truncated && text !== ""
                  text: modelRow.modelEntry ? panel.plainText(modelRow.modelEntry.id, 64) : ""
                  delay: 300
                }
              }
              Gauge { fraction: modelRow.share; accent: card.accent }
              Caption { text: Math.round(modelRow.share * 100) + "%"; Layout.preferredWidth: Style.space(28); horizontalAlignment: Text.AlignRight }
              Body {
                text: !modelRow.modelEntry ? "" : card.warmMode ? panel.warmSpan(modelRow.modelEntry.tokens) : panel.widget.compact(modelRow.modelEntry.tokens)
                color: card.accent
                font.bold: true
                Layout.preferredWidth: Style.space(card.warmMode ? 52 : 40)
                horizontalAlignment: Text.AlignRight
              }
            }
          }
        }
      }

      Caption {
        visible: card.hexAll && Object.keys(panel.hexAllTable("byClient")).length > 0
        Layout.fillWidth: true
        font.bold: true
        text: "BY CLIENT  ·  WHO IS USING HEX"
      }
      Flickable {
        id: clientsScroll
        visible: card.hexAll && Object.keys(panel.hexAllTable("byClient")).length > 0
        Layout.fillWidth: true
        implicitHeight: panel.compactCards
          ? Math.min(clientsList.implicitHeight, Style.space(36))
          : Math.min(clientsList.implicitHeight, Style.space(84))
        contentWidth: width
        contentHeight: clientsList.implicitHeight
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        clip: true
        ColumnLayout {
          id: clientsList
          width: clientsScroll.width
          spacing: Style.space(panel.compactCards ? 2 : panel.tight(4, 3, 2))
          Repeater {
            model: card.hexAll ? panel.sortedModels(panel.hexAllTable("byClient")) : []
            delegate: RowLayout {
              required property var modelData
              readonly property real share: card.total > 0 ? modelData.tokens / card.total : 0
              Layout.fillWidth: true
              spacing: Style.space(6)
              Body {
                text: panel.plainText(modelData.id, 18)
                Layout.preferredWidth: Math.min(Style.space(92), Math.max(Style.space(56), card.width * 0.32))
                Layout.minimumWidth: 0
                elide: Text.ElideRight
              }
              Gauge { fraction: share; accent: card.accent }
              Caption { text: Math.round(share * 100) + "%"; Layout.preferredWidth: Style.space(28); horizontalAlignment: Text.AlignRight }
              Body { text: panel.widget.compact(modelData.tokens); color: card.accent; font.bold: true
                Layout.preferredWidth: Style.space(40); horizontalAlignment: Text.AlignRight }
            }
          }
        }
      }

      Item { Layout.fillHeight: true }

      Caption {
        visible: card.active || (card.agent === "hex" && panel.hexState() === "")
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        maximumLineCount: 2
        color: card.agent === "hex" && panel.hexState() === "" && panel.widget && panel.widget.hexThrash && panel.widget.hexThrash.thrashing
          ? Commons.Color.urgent : panel.dim
        text: {
          void panel.tick
          if (card.agent === "hex") {
            if (panel.hexState() !== "")
              return panel.sv("hex", "Turns", 0) + " requests from this machine  ·  active " + panel.agoText(panel.sv("hex", "LastAt", 0))
            var thr = panel.widget ? panel.widget.hexThrash : null
            if (thr && thr.thrashing) {
              var lead = card.hexAll && panel.hexUsage.inflight > 0 ? panel.hexUsage.inflight + " in flight  ·  " : ""
              return lead + "⚠ " + thr.swaps + " swaps  ·  "
                + (thr.anchorId !== "" ? panel.prettyModel(thr.anchorId) + " warm " + panel.warmSpan(thr.anchorMs) + " (new model evicts it)" : "frequent model evictions")
            }
            var swapAt = panel.sv("hex", "LastSwapAt", 0)
            var swap = swapAt > 0 ? "swap " + panel.agoText(swapAt) : "no swaps"
            if (!card.hexAll) return swap + "  ·  all clients"
            var state = panel.hexUsage.inflight > 0 ? panel.hexUsage.inflight + " in flight" : "idle"
            return state + "  ·  request " + panel.agoText(panel.hexUsage.lastAt) + "  ·  " + swap
          }
          return panel.sv(card.agent, "Turns", 0) + " turns  ·  " + panel.sv(card.agent, "Sessions", 0)
            + " sessions" + (panel.compactCards ? "\n" : "  ·  ") + "active " + panel.agoText(panel.sv(card.agent, "LastAt", 0))
        }
      }
    }
  }

  // Observed usage is a share of the full quota. Ratios are relative to
  // the even allowance during the measured time, never to missing hours.
  function periodSummary(pair, days) {
    var current = pair && pair[0], prior = pair && pair[1]
    if (!current || current.used < 0 || !(current.hours > 0))
      return {value: "No data", comparison: "No readings", coverage: "", valid: false}
    var coverage = Math.min(100, Math.floor(100 * current.hours / (24 * days)))
    var comparable = coverage >= 80 && prior && prior.used >= 0 && prior.hours >= 0.8 * 24 * days
    var diff = comparable ? 100 * (current.used - prior.used) : 0
    return {value: panel.shareText(current.used), valid: true,
      comparison: comparable ? (diff > 0.049 ? "+" : "") + (Math.abs(diff) < 0.05 ? 0 : diff).toFixed(1) + " pts"
                             : "Partial history",
      coverage: coverage < 1 ? "<1% coverage" : coverage + "% coverage"}
  }

  function utilization(pair, span) {
    var period = pair && pair[0]
    if (!period || !(span >= 86400000) || !(period.used >= 0) || period.hours < 576)
      return {ratio: -1, note: "Need 80% coverage"}
    var ratio = period.used * span / (period.hours * 3600000)
    return {ratio: ratio, note: ratio < 0.5 ? "Light use" : ratio > 1.05 ? "Above pace" : "Within budget"}
  }

  readonly property real trendWidth: Math.max(0, (historyContent.width - 2 * Style.space(12)
    - 5 * Style.space(16) - Style.space(190) - Style.space(170) - Style.space(194)) / 3)

  component TrendCell: ColumnLayout {
    id: trend
    required property var period
    required property int days
    readonly property var summary: panel.periodSummary(period, days)
    anchors.verticalCenter: parent.verticalCenter
    width: panel.trendWidth
    spacing: Style.space(2)
    Body {
      text: trend.summary.value
      font.pixelSize: Style.font.body
      font.bold: true
      color: trend.summary.valid ? panel.foreground : panel.dim
    }
    Caption { text: trend.summary.comparison }
    Caption { text: trend.summary.coverage; visible: text !== "" }
  }

  component HistoryRow: Rectangle {
    id: hist
    required property string agent
    readonly property var main: panel.widget.primaryLimit(agent)
    readonly property var series: panel.svc && panel.svc.comparisons && main
      ? (panel.svc.comparisons[agent + "|" + main.label] || []) : []
    readonly property var live: {
      void panel.tick
      return panel.windowUnknown(agent, main) ? null : panel.widget.liveFor(agent, Date.now())
    }
    readonly property var value: panel.utilization(series[2],
      main && main.pace ? main.pace.fullWindowMs || main.pace.windowMs : 0)
    Layout.fillWidth: true
    implicitHeight: Style.space(84)
    color: historyHover.hovered ? panel.faint : panel.surface
    HoverHandler { id: historyHover }
    Row {
      anchors.fill: parent
      anchors.margins: Style.space(12)
      spacing: Style.space(16)
      ColumnLayout {
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(190)
        spacing: Style.space(3)
        Body { text: panel.agentName(hist.agent); font.pixelSize: Style.font.title; font.bold: true; color: panel.agentHot(hist.agent) }
        Caption { text: { void panel.tick; return panel.widget.readingLabel(hist.agent, Date.now()) } }
      }
      ColumnLayout {
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(170)
        spacing: Style.space(3)
        Body {
          text: hist.live ? panel.widget.quotaShare(hist.live.used, true) + " left" : "Unavailable"
          font.bold: true
          font.pixelSize: Style.font.body
        }
        Caption {
          text: hist.live ? (hist.live.spent ? "Limit reached" : panel.allowanceText(hist.live) || "Reset soon")
            : hist.main ? "Check provider" : "No quota reported"
        }
      }
      TrendCell { period: hist.series[0]; days: 1 }
      TrendCell { period: hist.series[1]; days: 7 }
      TrendCell { period: hist.series[2]; days: 30 }
      ColumnLayout {
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(194)
        spacing: Style.space(5)
        Body {
          text: hist.value.ratio < 0 ? "Insufficient history" : panel.shareText(hist.value.ratio) + " of pace"
          font.bold: true
          color: hist.value.ratio > 1.05 ? panel.caution : panel.foreground
        }
        Rectangle {
          Layout.fillWidth: true
          implicitHeight: Style.space(5)
          radius: height / 2
          color: panel.faint
          Rectangle {
            height: parent.height
            radius: height / 2
            width: parent.width * Math.max(0, Math.min(1, hist.value.ratio))
            color: hist.value.ratio > 1.05 ? panel.caution : panel.agentHot(hist.agent)
          }
        }
        Caption { text: hist.value.note }
      }
    }
  }

  KeyboardPanel {
    id: kpanel
    anchorItem: panel.widget.anchorItem
    owner: panel.widget
    bar: panel.widget.bar
    open: panel.opened
    focusTarget: keyCatcher
    // Fred, 2026-10-08, fourth report of "Esc went to the terminal under the
    // panel and stopped the agent" (2.1.1, 2.2.3 and 2.2.4 each patched one
    // way the keys were lost). KeyboardPanel primes Exclusive for 75ms and
    // settles on OnDemand, and Hyprland 0.56 treats an OnDemand layer as
    // nobody's: refocusLastWindow() (InputManager.cpp) skips an OnDemand layer
    // under the cursor and hands the keys to the last window whenever a layer
    // or window unmaps, and only an Exclusive layer makes fullWindowFocus()
    // refuse a window ("Refusing a keyboard focus to a window because of an
    // exclusive ls", FocusState.cpp). So this panel stays Exclusive for as long
    // as it is open, the one state the compositor guarantees, and the theft
    // heuristics (a focus-loss timer, counting other clients' layers) went
    // with the theft.
    //
    // Pointer: an Exclusive layer is "forced above all" in mouseMoveUnified,
    // so every click from every output lands on this surface, translated.
    // KeyboardPanel's dismiss area closes on any click outside the card, which
    // is what a click outside should do; a click in another output's bar
    // never forwards, because its translated point is outside this bar.
    // slurp, the menu and the clipboard map Exclusive AFTER this panel, win
    // the hit test while they are up, and Hyprland's refocus() brings the keys
    // back here when they close. Nothing re-primes from this side: the 2.2.3
    // bug was a re-prime jumping in front of slurp.
    //
    // Open stays true until the Esc that closes the panel is RELEASED (see
    // keyCatcher): closing on the press dropped the layer to None while Esc
    // was still down, so Hyprland focused the terminal with Esc in the
    // keyboard-enter pressed set and then delivered the release to it.
    WlrLayershell.keyboardFocus: panel.opened ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    contentWidth: panel.mode === "setup" || panel.mode === "history"
      ? fittedContentWidth(Style.space(1180))
      : fittedContentWidth(panel.panelWidth)
    // Never a Flickable in here: the cap is the screen, and everything below
    // is sized to fit inside it.
    contentHeight: panel.mode === "setup"
      ? fittedContentHeight(setupContent.implicitHeight, Style.space(700))
      : panel.mode === "history" ? fittedContentHeight(historyContent.implicitHeight, Style.space(820))
      : fittedContentHeight(content.implicitHeight, Style.space(960))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: modelPicker.popupOpen
      // PanelKeyCatcher asks to close on the Esc PRESS. The close waits for
      // the release, so the terminal under the panel is never handed a
      // keyboard with Esc still held (kpanel.keyboardFocus says why). A
      // release that never arrives, because focus moved elsewhere, lets go
      // after a beat; Esc auto-repeat restarts the wait rather than closing.
      property bool escHeld: false
      onCloseRequested: {
        if (!panel.opened) return
        escHeld = true
        escRelease.restart()
      }
      Keys.onReleased: function(event) {
        if (event.key !== Qt.Key_Escape || !keyCatcher.escHeld) return
        event.accepted = true
        if (event.isAutoRepeat) { escRelease.restart(); return }
        keyCatcher.releaseEsc()
      }
      Timer { id: escRelease; interval: 400; onTriggered: keyCatcher.releaseEsc() }
      function releaseEsc() {
        escRelease.stop()
        if (!escHeld) return
        escHeld = false
        panel.widget.close()
      }
      onTabRequested: direction => panel.switchPanel(direction)
      onTextKey: function(text) {
        if (text === "r" || text === "R") panel.refreshAll()
        if (text === "h" || text === "H") panel.mode = panel.mode === "history" ? "cockpit" : "history"
      }

      // ── SETUP ───────────────────────────────────────────────────────────
      // Fred, 2026-09-20: "move the sub selection away from right click and add
      // it to SETUP button where all options are available across all
      // features." Every choice the plugin offers, in one place, three columns
      // wide so none of it scrolls. Each row writes straight through the bar,
      // so a change here is the same change the shell's own settings page
      // would make, and it survives a restart.
      ColumnLayout {
        id: setupContent
        visible: panel.mode === "setup"
        width: parent.width
        spacing: Style.space(10)

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(10)
          Text {
            text: "Burn Bar  /  Setup"
            textFormat: Text.PlainText
            color: panel.foreground
            font.family: panel.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
            font.letterSpacing: 1.0
          }
          Pill {
            visible: panel.pluginVersion !== ""
            text: "v" + panel.pluginVersion
            tone: panel.widget.claudeHot
          }
          Caption { Layout.fillWidth: true; text: "Changes apply immediately" }
          Button {
            text: "Done"
            onClicked: panel.mode = "cockpit"
          }
        }

        GridLayout {
          Layout.fillWidth: true
          columns: 3
          columnSpacing: Style.space(14)
          rowSpacing: Style.space(8)

          // ── column 1: what gets a card and a lane ──────────────────────
          Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            implicitHeight: setupCol1.implicitHeight + Style.space(18)
            radius: Style.space(8)
            color: panel.surface
            border.width: 1
            border.color: Util.alpha(panel.foreground, 0.08)
            ColumnLayout {
              id: setupCol1
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(4)
              PanelSectionHeader {
                Layout.fillWidth: true
                text: "SUBSCRIPTIONS  /  DISPLAY ORDER"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              Repeater {
                model: panel.viewOptions()
                delegate: RowLayout {
                  id: line
                  required property var modelData
                  readonly property bool movable: modelData.id !== "" && modelData.id !== "local"
                  readonly property string liveNote: modelData.id === "" || modelData.id === "local" ? "" : panel.paceNote(modelData.id)
                  Layout.fillWidth: true
                  spacing: Style.space(4)
                  SetupRow {
                    mark: line.modelData.id === "" ? "+" : line.modelData.current ? "☑" : "☐"
                    enabled: line.modelData.id !== "" || !line.modelData.current
                    on: line.modelData.current
                    label: line.modelData.id !== "" ? line.modelData.label : line.modelData.current ? "All lanes shown" : "Show all lanes"
                    note: line.liveNote
                    tone: line.modelData.accent
                    noteUrgent: /^(slow|almost|limit)/.test(line.liveNote)
                    onActivated: panel.chooseView(line.modelData.id)
                  }
                  MoveButton { visible: line.movable; lane: line.modelData.id; step: -1 }
                  MoveButton { visible: line.movable; lane: line.modelData.id; step: 1 }
                }
              }
              Caption {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
                text: "Up moves left. Hidden lanes keep their place."
              }
              Button {
                text: "Restore default order"
                enabled: panel.widget.setting("laneOrder", "") !== ""
                onClicked: panel.widget.persist({ laneOrder: "" })
              }
              PanelSectionHeader {
                Layout.fillWidth: true
                text: "WARNINGS"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              SetupRow {
                // The same refresh glyph the header button uses: the plain arrow is not
                // in the panel font and rendered as a stray hook.
                mark: "󰑐"
                label: "Warn me again"
                note: panel.widget.acknowledgedCount > 0
                  ? panel.widget.acknowledgedCount + " dismissed" : "nothing dismissed"
                onActivated: panel.widget.clearPaceAck()
              }
            }
          }

          // ── column 2: what the cards say ───────────────────────────────
          Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            implicitHeight: setupCol2.implicitHeight + Style.space(18)
            radius: Style.space(8)
            color: panel.surface
            border.width: 1
            border.color: Util.alpha(panel.foreground, 0.08)
            ColumnLayout {
              id: setupCol2
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(4)
              PanelSectionHeader {
                Layout.fillWidth: true
                text: "CARD HEADLINE"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              SetupRow {
                mark: panel.heroMode === "budget" ? "◉" : "○"
                on: panel.heroMode === "budget"
                label: "Budget"
                note: "remaining and pace"
                onActivated: panel.widget.setHeroMode("budget")
              }
              SetupRow {
                mark: panel.heroMode === "tokens" ? "◉" : "○"
                on: panel.heroMode === "tokens"
                label: "Tokens"
                note: "raw burn in the window"
                onActivated: panel.widget.setHeroMode("tokens")
              }

              PanelSectionHeader {
                Layout.fillWidth: true
                text: "GLOW WHEN"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              Repeater {
                model: panel.glowOptions
                delegate: SetupRow {
                  required property var modelData
                  mark: panel.glowMode === modelData.id ? "◉" : "○"
                  on: panel.glowMode === modelData.id
                  label: modelData.label
                  note: modelData.note
                  onActivated: panel.widget.setGlowMode(modelData.id)
                }
              }

              PanelSectionHeader {
                Layout.fillWidth: true
                text: "BUDGET WINDOWS"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              SetupRow {
                mark: panel.showSessionWindows ? "☑" : "☐"
                on: panel.showSessionWindows
                label: "5-hour windows"
                note: panel.showSessionWindows ? "always" : "only when at risk"
                onActivated: panel.widget.toggleSessionWindows()
              }

              PanelSectionHeader {
                Layout.fillWidth: true
                text: "HISTORY WINDOW"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              // Connected segmented control bar for the history window.
              Rectangle {
                Layout.fillWidth: true
                implicitHeight: Style.space(32)
                radius: Style.space(7)
                color: Util.alpha(panel.foreground, 0.04)
                border.width: 1
                border.color: Util.alpha(panel.foreground, 0.10)
                RowLayout {
                  anchors.fill: parent
                  anchors.margins: Style.space(3)
                  spacing: Style.space(4)
                  Repeater {
                    model: [180, 300, 720, 1440]
                    delegate: Rectangle {
                      id: chip
                      required property int modelData
                      readonly property bool on: Math.round(panel.windowMinutes) === modelData
                      Layout.fillWidth: true
                      Layout.fillHeight: true
                      radius: Style.space(5)
                      color: chip.on ? Util.alpha(panel.widget.claudeHot, 0.24)
                        : chipHover.hovered ? Util.alpha(panel.foreground, 0.09) : "transparent"
                      border.width: 1
                      border.color: chip.on ? Util.alpha(panel.widget.claudeHot, 0.72) : "transparent"
                      Behavior on color { ColorAnimation { duration: 150 } }
                      HoverHandler { id: chipHover }
                      Body {
                        anchors.centerIn: parent
                        text: panel.widget.windowLabel(chip.modelData)
                        color: chip.on ? panel.widget.claudeHot : panel.foreground
                        font.bold: chip.on
                      }
                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.widget.persist({ windowMinutes: chip.modelData })
                      }
                    }
                  }
                }
              }
            }
          }

          // ── column 3: how the strip on the bar behaves ─────────────────
          Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            implicitHeight: setupCol3.implicitHeight + Style.space(18)
            radius: Style.space(8)
            color: panel.surface
            border.width: 1
            border.color: Util.alpha(panel.foreground, 0.08)
            ColumnLayout {
              id: setupCol3
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(4)
              PanelSectionHeader {
                Layout.fillWidth: true
                text: "BAR DISPLAY"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
              }
              SetupRow {
                mark: panel.widget.flames ? "☑" : "☐"
                on: panel.widget.flames
                label: "Pace flames"
                note: "group by pace"
                onActivated: panel.widget.persist({ look: panel.widget.flames ? "strip" : "flames" })
              }
              SetupRow {
                mark: panel.optOn("showGauges", true) ? "☑" : "☐"
                on: panel.optOn("showGauges", true)
                label: "Quota gauges"
                note: "usage vs time"
                onActivated: panel.flip("showGauges", true)
              }
              SetupRow {
                mark: panel.optOn("advice", true) ? "☑" : "☐"
                on: panel.optOn("advice", true)
                label: "Suggest a sub"
                note: "when on pace"
                onActivated: panel.flip("advice", true)
              }
              SetupRow {
                mark: panel.optOn("showAccounts", true) ? "☑" : "☐"
                on: panel.optOn("showAccounts", true)
                label: "Account names"
                note: "show login"
                onActivated: panel.flip("showAccounts", true)
              }
              SetupRow {
                mark: panel.optOn("showLocal", true) ? "☑" : "☐"
                on: panel.optOn("showLocal", true)
                label: "Local GPU lane"
                note: "if available"
                onActivated: panel.flip("showLocal", true)
              }
              SetupRow {
                mark: panel.optOn("stretch", false) ? "☑" : "☐"
                on: panel.optOn("stretch", false)
                label: "Expand strip"
                note: "use free space"
                onActivated: panel.flip("stretch", false)
              }
              SetupRow {
                mark: panel.optOn("emberFlicker", true) ? "☑" : "☐"
                on: panel.optOn("emberFlicker", true)
                label: "Ember flicker"
                note: "live cells breathe"
                onActivated: panel.flip("emberFlicker", true)
              }
              SetupRow {
                mark: panel.optOn("sparks", true) ? "☑" : "☐"
                on: panel.optOn("sparks", true)
                label: "Rising sparks"
                note: "on fresh burn"
                onActivated: panel.flip("sparks", true)
              }
              SetupRow {
                mark: panel.optOn("themeColors", true) ? "☑" : "☐"
                on: panel.optOn("themeColors", true)
                label: "Theme colours"
                note: "match desktop"
                onActivated: panel.flip("themeColors", true)
              }
              Caption {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
                text: "Set width, refresh intervals and server addresses in the shell settings."
              }
            }
          }
        }
      }

      ColumnLayout {
        id: historyContent
        visible: panel.mode === "history"
        width: parent.width
        spacing: Style.space(6)
        RowLayout {
          Layout.fillWidth: true
          Layout.bottomMargin: Style.space(12)
          Body { text: "Subscription history"; font.pixelSize: Style.font.title; font.bold: true }
          Item { Layout.fillWidth: true }
          Caption {
            text: !panel.svc || !panel.svc.peerSync ? "Local readings" : panel.svc.peerSync.online
              ? "Private sync · connected" : "Private sync · offline"
          }
          Button { text: "Back to Burn Bar"; onClicked: panel.mode = "cockpit" }
        }
        RowLayout {
          Layout.fillWidth: true
          Layout.leftMargin: Style.space(12)
          Layout.rightMargin: Style.space(12)
          spacing: Style.space(16)
          Caption { text: "SUBSCRIPTION"; font.bold: true; Layout.preferredWidth: Style.space(190) }
          Caption { text: "NOW"; font.bold: true; Layout.preferredWidth: Style.space(170) }
          Repeater {
            model: ["YESTERDAY", "LAST 7 DAYS", "LAST 30 DAYS"]
            delegate: Caption {
              required property string modelData
              Layout.fillWidth: true
              Layout.preferredWidth: 1
              Layout.minimumWidth: 0
              text: modelData
              font.bold: true
            }
          }
          Caption { text: "30-DAY UTILIZATION"; font.bold: true; Layout.preferredWidth: Style.space(194) }
        }
        Repeater {
          model: panel.widget.visibleSubs
          delegate: HistoryRow {
            required property string modelData
            agent: modelData
          }
        }
        Body {
          visible: panel.widget.visibleSubs.length === 0
          text: "Show a subscription in Setup to see usage here."
          Layout.margins: Style.space(18)
        }
        Body {
          Layout.topMargin: Style.space(10)
          text: "Usage adds up across resets. Changes compare completed days with the preceding period in percentage points."
        }
        Caption {
          text: "Coverage is time observed. Utilization compares usage with even pace during those hours. Light use means below 50% of pace."
        }
      }

      ColumnLayout {
        id: content
        visible: panel.mode === "cockpit"
        width: parent.width
        height: Math.min(implicitHeight, parent.height)
        spacing: Style.space(panel.tight(10, 7, 5))
        // The content grew (a window row appeared, a model list filled in):
        // check again that it still fits the screen.
        onImplicitHeightChanged: if (panel.opened) fitCheck.restart()

        // ── hero ─────────────────────────────────────────────────────────────
        PanelHero {
          Layout.fillWidth: true
          title: panel.pluginTitle
          // "burned", not "billed": this figure deliberately leaves cache
          // reads out, and those are billed too, at a lower rate.
          meta: "frontier tokens burned · last " + panel.widget.windowLabel(panel.windowMinutes) + "  ·  "
            + ((panel.svc
              ? (panel.showClaude ? panel.svc.claudeTurns : 0)
                + (panel.showCodex ? panel.svc.codexTurns : 0)
                + (panel.showGrok ? panel.svc.grokTurns : 0)
                + (panel.showKimi ? panel.svc.kimiTurns : 0)
                + (panel.showZcode ? panel.svc.zcodeTurns : 0)
                + (panel.showAgy ? panel.svc.agyTurns : 0)
                + (panel.showOpencode ? panel.svc.opencodeTurns : 0) : 0)) + " turns  ·  "
            + ((panel.svc
              ? (panel.showClaude ? panel.svc.claudeSessions : 0)
                + (panel.showCodex ? panel.svc.codexSessions : 0)
                + (panel.showGrok ? panel.svc.grokSessions : 0)
                + (panel.showKimi ? panel.svc.kimiSessions : 0)
                + (panel.showZcode ? panel.svc.zcodeSessions : 0)
                + (panel.showAgy ? panel.svc.agySessions : 0)
                + (panel.showOpencode ? panel.svc.opencodeSessions : 0) : 0)) + " sessions"
            + (panel.showLocal && panel.localTokens ? "  ·  " + Math.round(panel.offload * 100) + "% kept on " + panel.boxName
              : !panel.showLocal && panel.hexShown && panel.svc && panel.svc.hexTurns > 0
                ? "  ·  " + Math.round(panel.svc.hexShare * 100) + "% kept on hex" : "")
          detail: panel.svc
            ? panel.widget.compact(
                (panel.showClaude ? panel.rateNow("claude") : 0)
                + (panel.showCodex ? panel.rateNow("codex") : 0)
                + (panel.showGrok ? panel.rateNow("grok") : 0)
                + (panel.showKimi ? panel.rateNow("kimi") : 0)
                + (panel.showZcode ? panel.rateNow("zcode") : 0)
                + (panel.showAgy ? panel.rateNow("agy") : 0)
                + (panel.showOpencode ? panel.rateNow("opencode") : 0)) + "/min last 5m  ·  "
              + panel.widget.compact(
                (panel.showClaude ? panel.rateHour("claude") : 0)
                + (panel.showCodex ? panel.rateHour("codex") : 0)
                + (panel.showGrok ? panel.rateHour("grok") : 0)
                + (panel.showKimi ? panel.rateHour("kimi") : 0)
                + (panel.showZcode ? panel.rateHour("zcode") : 0)
                + (panel.showAgy ? panel.rateHour("agy") : 0)
                + (panel.showOpencode ? panel.rateHour("opencode") : 0)) + "/min last hour"
              // Narrow headers need the space for the full title. Each card
              // already shows its own last activity.
              + (width < Style.space(1020) ? "" : "  ·  active " + panel.agoText(Math.max(
                panel.showClaude ? panel.svc.claudeLastAt : 0,
                panel.showCodex ? panel.svc.codexLastAt : 0,
                panel.showGrok ? panel.svc.grokLastAt : 0,
                panel.showKimi ? panel.svc.kimiLastAt : 0,
                panel.showZcode ? panel.svc.zcodeLastAt : 0,
                panel.showAgy ? panel.svc.agyLastAt : 0,
                panel.showOpencode ? panel.svc.opencodeLastAt : 0)))
            : ""
          foreground: panel.foreground
          fontFamily: panel.fontFamily
          iconComponent: Component {
            Item {
              implicitWidth: totalRow.implicitWidth
              implicitHeight: totalRow.implicitHeight
              RowLayout {
                id: totalRow
                spacing: Style.space(6)
                Counter {
                  target: panel.svc
                    ? (panel.showClaude ? panel.svc.claudeTotal : 0)
                      + (panel.showCodex ? panel.svc.codexTotal : 0)
                      + (panel.showGrok ? panel.svc.grokTotal : 0)
                      + (panel.showKimi ? panel.svc.kimiTotal : 0)
                      + (panel.showZcode ? panel.svc.zcodeTotal : 0)
                      + (panel.showAgy ? panel.svc.agyTotal : 0)
                      + (panel.showOpencode ? panel.svc.opencodeTotal : 0) : 0
                  format: panel.widget.compact
                  color: panel.heading
                  font.pixelSize: Style.font.displayLarge
                  font.bold: true
                }
              }
            }
          }
          trailingControl: Component {
            RowLayout {
              spacing: Style.space(6)
              Button {
                text: panel.heroMode === "budget" ? "Show tokens" : "Show budget"
                onClicked: panel.widget.setHeroMode(panel.heroMode === "budget" ? "tokens" : "budget")
              }
              Button {
                text: "History"
                onClicked: panel.mode = "history"
              }
              Button {
                text: "Setup"
                onClicked: panel.mode = "setup"
              }
              PanelActionButton {
                iconText: "󰑐"
                tooltipText: "Refresh everything (R)"
                foreground: panel.foreground
                fontFamily: panel.fontFamily
                onClicked: panel.refreshAll()
              }
            }
          }
        }

        // ── fleet burn share ribbon ─────────────────────────────────────────
        // A 4px proportional spectrum of every active AI + local/hex offload
        // right under the hero header so the entire fleet balance reads in 50ms.
        // Hidden in 2-row wrapped mode to keep worst-case height strictly under Law 17.
        Item {
          id: fleetRibbon
          readonly property var segments: {
            var s = panel.svc
            if (!s) return []
            var raw = panel.widget.visibleSubs.map(function(id) {
              return { id: id, v: Number(s[id + "Total"] || 0), c: panel.agentHot(id) }
            })
            if (panel.hexShown) raw.push({ id: "hex", v: Number(s.hexTotal || 0), c: panel.widget.hexHot })
            if (panel.showLocal) raw.push({ id: "local", v: Number(s.localTotal || 0), c: panel.widget.localHot })
            var sum = 0, out = []
            for (var i = 0; i < raw.length; i++) if (raw[i].v > 0) sum += raw[i].v
            if (sum <= 0) return []
            for (var j = 0; j < raw.length; j++)
              if (raw[j].v > 0) out.push({ id: raw[j].id, frac: raw[j].v / sum, color: raw[j].c })
            return out
          }
          visible: !panel.compactCards && segments.length > 0
          Layout.fillWidth: true
          implicitHeight: visible ? Style.space(4) : 0
          Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: Util.alpha(panel.foreground, 0.06)
          }
          Row {
            anchors.fill: parent
            spacing: Style.space(2)
            Repeater {
              model: fleetRibbon.segments
              delegate: Rectangle {
                required property var modelData
                height: fleetRibbon.height
                radius: height / 2
                width: Math.max(0,
                  (fleetRibbon.width - Math.max(0, fleetRibbon.segments.length - 1) * Style.space(2))
                    * modelData.frac * panel.reveal)
                color: modelData.color
                Behavior on width { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }
              }
            }
          }
        }

        // ── guidance: tactical dispatch strip, before any of the data ──────
        // Only with two or more subscriptions: one sub leaves nothing to choose
        // between. Never the local GPU: this is about where you stand on your
        // plans, not about where work should run.
        Rectangle {
          id: guideBar
          visible: panel.guideShown && panel.guideHeadline !== ""
          Layout.fillWidth: true
          implicitHeight: visible ? Style.space(panel.tight(38, 34, 30)) : 0
          radius: Style.space(6)
          color: Util.alpha(panel.guideTone, 0.09)
          opacity: panel.reveal
          RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(14)
            spacing: Style.space(12)
            Body {
              text: panel.guideHeadline
              font.bold: true
              font.pixelSize: Style.font.body
              color: panel.guideTone
            }
            Rectangle { implicitWidth: 1; implicitHeight: Style.space(14); color: Util.alpha(panel.guideTone, 0.40) }
            Body {
              Layout.fillWidth: true
              text: panel.guideReason
              elide: Text.ElideRight
            }
            Caption {
              visible: text !== ""
              text: panel.guideAside
              elide: Text.ElideRight
              Layout.maximumWidth: guideBar.width * 0.42
            }
          }
        }

        RowLayout {
          id: cards
          Layout.fillWidth: true
          Layout.fillHeight: true
          Layout.minimumHeight: 0
          spacing: Style.space(panel.tight(14, 12, 8))

          Repeater {
            model: panel.widget.laneOrder.concat(["hex"])
            delegate: SubCard {
              required property string modelData
              agent: modelData
            }
          }

          // The local GPU is a card like the rest. It has no plan to run out
          // of, so it leads with what it saved instead.
          Rectangle {
            id: localCard
            visible: panel.showLocal
            Layout.fillWidth: visible
            Layout.fillHeight: true
            Layout.preferredWidth: visible ? 1 : 0
            Layout.minimumWidth: 0
            implicitHeight: visible ? localBody.fullHeight : 0
            radius: Style.space(12)
            color: panel.surface
            border.width: 1
            border.color: panel.faint
            opacity: panel.reveal
            transform: Translate { y: (1 - panel.reveal) * 12 }

            // No plan to run out of, so the only reason that applies here is
            // "burning now": the GPU card lights while the GPU is working.
            CardGlow {
              tone: panel.widget.localHot
              strength: localCard.visible && panel.glowMode === "burn" && panel.localActive ? 0.8 : 0
              breathe: true
              corner: localCard.radius
            }

            CardBody {
              id: localBody


            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(8)
              // Reactor glyph, same language as the bar.
              Item {
                implicitWidth: Style.space(26)
                implicitHeight: Style.space(26)
                Rectangle {
                  anchors.centerIn: parent
                  width: parent.width * (0.8 + 0.3 * Math.min(1, (panel.svc ? panel.svc.localLoad : 0) / 100))
                  height: width; radius: width / 2
                  color: panel.localState; opacity: panel.localActive ? 0.30 : 0.14
                  Behavior on width { NumberAnimation { duration: 320 } }
                }
                Rectangle {
                  id: localCore
                  anchors.centerIn: parent
                  width: parent.width * 0.58; height: width; radius: width / 2
                  color: panel.localState
                  Behavior on color { ColorAnimation { duration: 260 } }
                  SequentialAnimation on scale {
                    running: panel.localActive && panel.opened && !panel.widget.sessionClaimsPulse
                    loops: Animation.Infinite
                    NumberAnimation { to: 1.14; duration: 480; easing.type: Easing.InOutSine }
                    NumberAnimation { to: 0.94; duration: 480; easing.type: Easing.InOutSine }
                    onStopped: localCore.scale = 1
                  }
                }
                Rectangle {
                  anchors.centerIn: parent
                  width: parent.width * 0.24; height: width; radius: width / 2
                  color: panel.widget.bar ? panel.widget.bar.background : Commons.Color.background
                }
              }
              ColumnLayout {
                Layout.fillWidth: true
                spacing: 0
                Caption {
                  Layout.fillWidth: true
                  text: panel.boxLabel + "  ·  " + (!panel.localOnline ? "OFFLINE" : panel.localActive ? "INFERENCING" : "IDLE")
                  color: panel.localState
                  font.bold: true
                }
                // Residency came over HTTP; the hardware line comes over ssh
                // and can be missing on its own. Say which, in red, rather
                // than showing a board full of zeros.
                Caption {
                  Layout.fillWidth: true
                  color: panel.svc && panel.localOnline && panel.svc.localTelemetryError !== "" ? Commons.Color.urgent : panel.dim
                  text: {
                    if (!panel.svc) return ""
                    var rtTag = panel.svc.localVersion !== ""
                      ? "  ·  " + panel.localRuntimeLabel.toLowerCase() + " " + panel.svc.localVersion
                      : (panel.localRuntimeName !== "" ? "  ·  " + panel.localRuntimeLabel.toLowerCase() : "")
                    if (panel.localOnline && panel.svc.localTelemetryError !== "")
                      return "no hardware telemetry  ·  " + panel.svc.localTelemetryError + rtTag
                    var gpu = panel.svc.localGpuName !== "" ? panel.svc.localGpuName : "no telemetry yet"
                    var be = String(panel.svc.localBackend || "").toUpperCase()
                    var showBe = be !== "" && be !== "NONE" && gpu.toUpperCase().indexOf(be) < 0
                    return gpu + (showBe ? "  ·  " + be : "") + rtTag
                      + (panel.svc.localAuthError !== "" ? "  ·  auth key needed" : "")
                  }
                }
              }
            }

            // ── local tokens and the offload share ─────────────────────────
            // The headline of this column: how much burned here instead of at
            // a frontier model, in the same unit as the cloud tiles, and what
            // share of everything that burned that was.
            PanelSectionHeader {
              Layout.fillWidth: true
              text: panel.localTokens
                ? panel.boxLabel + " TOKENS  ·  " + Math.round(panel.offload * 100) + "% OFFLOADED FROM FRONTIER"
                : panel.boxLabel + " TOKENS  ·  NO RECORD"
              foreground: panel.foreground
              fontFamily: panel.fontFamily
              elide: Text.ElideRight
            }
            Gauge {
              visible: panel.localTokens
              fraction: panel.offload
              accent: panel.widget.localHot
            }
            Caption {
              Layout.fillWidth: true
              wrapMode: Text.WordWrap
              maximumLineCount: panel.compactCards ? 3 : 2147483647
              elide: panel.compactCards ? Text.ElideRight : Text.ElideNone
              color: panel.localTokens ? panel.dim : Commons.Color.urgent
              text: {
                void panel.tick
                var s = panel.svc
                if (!s) return ""
                if (!panel.localTokens) return s.localTokensReason !== ""
                  ? s.localTokensReason
                  : (panel.localIsStrata
                    ? "Strata token metrics are unavailable"
                    : "the Ollama journal is not readable from this account")
                var sp = s.localTokensSplit || {}
                var top = panel.topModel(s.localTokensByModel)
                return panel.widget.compact(s.localTokensTotal) + " tokens burned on " + panel.boxName + " · "
                  + s.localTokensTurns + " turns · prompt " + panel.widget.compact(sp.input || 0)
                  + " · generated " + panel.widget.compact(sp.output || 0)
                  + " · cached " + panel.widget.compact(sp.cacheRead || 0)
                  + (top !== "" ? " · mostly " + panel.plainText(top, 48) : "")
              }
            }

            // Keep two tiles across, even on a narrow local card.
            GridLayout {
              Layout.fillWidth: true
              columns: 2
              columnSpacing: Style.space(panel.tight(6, 5, 4))
              rowSpacing: Style.space(panel.tight(6, 5, 4))

              StatTile {
                caption: "GPU LOAD"
                value: panel.svc ? panel.svc.localGpu : 0
                unit: "%"
                sub: "runner cpu " + (panel.svc ? Math.round(panel.svc.localCpu) : 0) + "%"
                fraction: panel.svc ? panel.svc.localGpu / 100 : 0
                accent: panel.localState
              }
              StatTile {
                // VDD_IN: the whole board at the barrel jack. The CPU/GPU/CV
                // rail is the part inference moves, so it rides underneath.
                caption: panel.compactCards ? "POWER" : "POWER DRAW"
                value: panel.svc ? panel.svc.localPowerW : 0
                format: function(v) { return v > 0 ? v.toFixed(1) : "--" }
                unit: "W"
                sub: (panel.svc && panel.svc.localGpuRailW > 0 ? "cpu/gpu rail " + panel.svc.localGpuRailW.toFixed(1) + " W · " : "")
                  + (panel.svc && panel.svc.localPowerLimitW > 0
                    ? "limit " + Math.round(panel.svc.localPowerLimitW) + " W"
                    : "peak " + (panel.svc ? panel.svc.localPeakPowerW.toFixed(1) : 0) + " W")
                fraction: panel.svc && panel.svc.localPowerLimitW > 0
                  ? panel.svc.localPowerW / panel.svc.localPowerLimitW
                  : (panel.svc && panel.svc.localPeakPowerW > 0 ? panel.svc.localPowerW / panel.svc.localPeakPowerW : -1)
                accent: panel.powerColor
              }
              StatTile {
                caption: "TEMPERATURE"
                value: panel.svc ? panel.svc.localTempC : 0
                format: function(v) { return v > 0 ? String(Math.round(v)) : "--" }
                unit: "°C"
                sub: panel.svc && panel.svc.localFanPct > 0 ? "fan " + Math.round(panel.svc.localFanPct) + "%"
                  : (!panel.svc || panel.svc.localTempC <= 0 ? "no sensor reading"
                    : panel.svc.localTempC >= 85 ? "throttle territory"
                    : panel.svc.localTempC >= 70 ? "warm" : "cool")
                fraction: panel.svc && panel.svc.localTempC > 0 ? panel.svc.localTempC / 95 : -1
                accent: panel.svc && panel.svc.localTempC >= 85 ? Commons.Color.urgent
                  : panel.svc && panel.svc.localTempC >= 70 ? panel.widget.gaugeWarn : panel.widget.localHot
              }
              StatTile {
                // Unified memory: the GPU and the OS draw from the same pool.
                caption: panel.compactCards ? "SHARED RAM" : "MEMORY  ·  UNIFIED"
                value: panel.svc ? panel.svc.localVramUsedMb / 1024 : 0
                format: function(v) { return panel.svc && panel.svc.localVramTotalMb > 0 ? v.toFixed(1) : "--" }
                unit: panel.svc && panel.svc.localVramTotalMb > 0 ? "/ " + panel.gb(panel.svc.localVramTotalMb) + " GB" : ""
                sub: panel.svc && panel.svc.localVramTotalMb > 0
                  ? (panel.localHasModelVram ? "models " + panel.gb(panel.svc.localVramModelsMb) + " GB · " : "")
                    + "free " + panel.gb(Math.max(0, panel.svc.localVramTotalMb - panel.svc.localVramUsedMb)) + " GB"
                  : ""
                fraction: panel.svc && panel.svc.localVramTotalMb > 0 ? panel.svc.localVramUsedMb / panel.svc.localVramTotalMb : -1
                accent: panel.widget.localHot
              }
              StatTile {
                caption: "GPU CLOCK"
                value: panel.svc ? panel.svc.localClockMhz : 0
                format: function(v) { return v > 0 ? String(Math.round(v)) : "--" }
                unit: "MHz"
                sub: panel.svc && panel.svc.localClockMaxMhz > 0
                  ? "ceiling " + Math.round(panel.svc.localClockMaxMhz) + " MHz" : ""
                fraction: panel.svc && panel.svc.localClockMaxMhz > 0 ? panel.svc.localClockMhz / panel.svc.localClockMaxMhz : -1
                accent: panel.widget.localHot
              }
              StatTile {
                caption: panel.localHasCatalog ? "WARM MODELS" : "LOADED MODEL"
                value: panel.svc ? panel.svc.localModelCount : 0
                unit: panel.svc && panel.svc.localModelCount === 1 ? "model" : "models"
                sub: panel.svc && panel.svc.localSampledAt > 0
                  ? "sampled " + panel.agoText(panel.svc.localSampledAt)
                    + " · every " + (panel.svc.localRefreshMs / 1000).toFixed(1) + "s"
                  : "no sample yet"
                fraction: -1
                accent: panel.localState
              }
            }

            ColumnLayout {
              Layout.fillWidth: true
              spacing: localBody.spacing

              Trace {
                Layout.preferredWidth: 1
                Layout.minimumWidth: 0
                // The span the ring actually covers, from its own timestamps,
                // polls skip while a probe runs and refreshes add early samples.
                caption: (panel.compactCards ? "LOAD " : "LOAD  ·  LAST ") + Math.round((panel.svc ? panel.svc.localSpanMs : 0) / 1000) + "S"
                valueText: (panel.svc ? Math.round(panel.svc.localLoad) : 0) + "%  ·  peak " + (panel.svc ? Math.round(panel.svc.localPeakLoad) : 0) + "%"
                samples: panel.svc ? panel.svc.localHistory : []
                max: 100
                accent: panel.localState
              }
              Trace {
                Layout.preferredWidth: 1
                Layout.minimumWidth: 0
                caption: panel.compactCards ? "POWER" : "POWER DRAW"
                valueText: (panel.svc ? panel.svc.localPowerW.toFixed(1) : "0") + " W  ·  peak " + (panel.svc ? panel.svc.localPeakPowerW.toFixed(1) : "0") + " W"
                samples: panel.svc ? panel.svc.localPowerHistory : []
                max: panel.svc && panel.svc.localPowerLimitW > 0 ? panel.svc.localPowerLimitW : Math.max(1, panel.svc ? panel.svc.localPeakPowerW : 1)
                accent: panel.powerColor
              }
            }

            PanelSectionHeader {
              Layout.fillWidth: true
              // "loaded", not "in memory": /api/ps lists CPU-resident models
              // too, and each row says how much GPU memory it actually holds.
              text: "RESIDENT MODELS  ·  " + (panel.svc ? panel.svc.localModelCount : 0) + " LOADED"
              foreground: panel.foreground
              fontFamily: panel.fontFamily
            }

            Caption {
              visible: residentRepeater.count === 0
              text: !panel.localOnline
                ? (panel.svc ? panel.svc.localError : "")
                : panel.localIsStrata && panel.svc && panel.svc.localConfiguredModel !== ""
                  ? panel.plainText(panel.svc.localConfiguredModel, 64) + " is unloaded — click Load below"
                  : "nothing warm: pick a model below and load it"
              Layout.fillWidth: true
              wrapMode: Text.WordWrap
              elide: Text.ElideNone
            }

            // Bounded in-place scrollable list: every resident model stays
            // reachable without the page ever scrolling or clipping.
            Flickable {
              id: residentScroll
              visible: residentRepeater.count > 0
              Layout.fillWidth: true
              implicitHeight: Math.min(residentList.implicitHeight,
                Style.space(panel.compactCards ? 36 : panel.maxRows * 34))
              contentWidth: width
              contentHeight: residentList.implicitHeight
              flickableDirection: Flickable.VerticalFlick
              boundsBehavior: Flickable.StopAtBounds
              interactive: contentHeight > height
              clip: true
              ColumnLayout {
                id: residentList
                width: residentScroll.width
                spacing: Style.space(panel.tight(4, 3, 2))
                Repeater {
                  id: residentRepeater
                  readonly property var rows: panel.svc ? panel.svc.localModelDetails : []
                  model: rows
                  delegate: ColumnLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 1
                    RowLayout {
                      Layout.fillWidth: true
                      Body { text: panel.plainText(modelData.name, 64); color: panel.widget.localHot; font.bold: true; Layout.fillWidth: true; Layout.minimumWidth: 0 }
                      Caption {
                        // Ollama reports an eviction deadline; Strata has no
                        // keep-alive TTL so show its live model state instead.
                        text: {
                          if (!panel.localHasEviction)
                            return panel.localActive ? "inferencing" : "loaded"
                          var exp = Date.parse(String(modelData.expiresAt || ""))
                          if (!isFinite(exp) || exp <= 0) return "pinned"
                          return exp - Date.now() > 315360000000
                            ? "pinned" : "evicts in " + panel.untilText(modelData.expiresAt)
                        }
                      }
                    }
                    Caption {
                      Layout.fillWidth: true
                      text: [panel.plainText(modelData.parameters, 16), panel.plainText(modelData.quantization, 16),
                             panel.plainText(modelData.family, 16),
                             modelData.sizeVram > 0 ? (Number(modelData.sizeVram) / 1073741824).toFixed(1) + " GB gpu" : "",
                             modelData.contextLength > 0 ? panel.widget.compact(modelData.contextLength) + " ctx" : ""]
                        .filter(Boolean).join("  ·  ")
                    }
                  }
                }
              }
            }

            PanelSectionHeader {
              Layout.fillWidth: true
              text: panel.localHasCatalog
                ? "MODEL CONTROL  ·  " + panel.localOptions.length + " INSTALLED"
                : "MODEL CONTROL  ·  " + panel.localRuntimeLabel.toUpperCase()
              foreground: panel.foreground
              fontFamily: panel.fontFamily
            }

            ColumnLayout {
              Layout.fillWidth: true
              spacing: localBody.spacing

              SearchableDropdown {
                id: modelPicker
                visible: panel.localHasCatalog
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                label: panel.compactCards ? "" : "Installed Ollama model"
                placeholderText: "Choose a model…"
                fontFamily: panel.fontFamily
                options: panel.localOptions
                value: panel.selectedModel
                onChanged: function(value) { panel.selectedModel = value }
              }

              RowLayout {
                visible: !panel.localHasCatalog
                Layout.fillWidth: true
                spacing: Style.space(6)
                Body {
                  Layout.fillWidth: true
                  Layout.minimumWidth: 0
                  text: panel.plainText(panel.localActionModel || "no model configured", 64)
                  color: panel.foreground
                  font.bold: true
                }
                Caption {
                  text: !panel.localOnline ? "offline"
                    : panel.localActive ? "inferencing"
                    : (panel.svc && panel.svc.localModelCount > 0 ? "loaded" : "unloaded")
                  color: panel.localState
                }
              }

              RowLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: Style.space(panel.tight(8, 6, 4))
                Button {
                  text: panel.localBusy ? "Working…" : (!panel.localHasCatalog || panel.compactCards ? "Load" : "Load & keep warm")
                  enabled: !panel.localBusy && panel.localOnline && panel.localActionModel !== ""
                    && (panel.localHasCatalog || !panel.svc || panel.svc.localModelCount === 0)
                  Layout.minimumWidth: 0
                  clip: true
                  onClicked: panel.runLocalAction("load")
                }
                Button {
                  text: "Unload"
                  enabled: !panel.localBusy && panel.localOnline && panel.localActionModel !== ""
                    && (panel.localHasCatalog || (panel.svc && panel.svc.localModelCount > 0 && !panel.localActive))
                  Layout.minimumWidth: 0
                  clip: true
                  onClicked: panel.runLocalAction("unload")
                }
                Item { Layout.fillWidth: true }
              }

              Caption {
                visible: !panel.localHasCatalog && panel.localActive
                Layout.fillWidth: true
                text: "Busy — wait for the running request to finish before unloading"
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
              }
            }

            Caption {
              Layout.fillWidth: true
              visible: panel.localNote !== ""
              text: panel.localNote
              color: panel.localState
              wrapMode: Text.WordWrap
              maximumLineCount: panel.compactCards ? 1 : 3
              elide: panel.compactCards ? Text.ElideRight : Text.ElideNone
            }

              Item { Layout.fillHeight: true }
            }
          }
        }

        PanelSeparator { Layout.fillWidth: true; foreground: panel.foreground }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(12)
          Caption {
            Layout.fillWidth: true
            text: panel.svc && panel.svc.lastError !== "" ? panel.svc.lastError
              : panel.svc && panel.svc.sourcesError !== "" ? "other machine: " + panel.plainText(panel.svc.sourcesError, 120)
              : "Targets use the full quota  ·  Local times  ·  Breaks are optional"
                + (panel.glowMode !== "off" && width >= Style.space(640) ? "    ·    Glow = " + panel.glowLabel() : "")
            color: panel.svc && (panel.svc.lastError !== "" || panel.svc.sourcesError !== "") ? Commons.Color.urgent : panel.dim
          }
          Caption {
            text: "collected " + panel.agoText(panel.svc ? panel.svc.generatedAt : 0)
              + (panel.svc && panel.svc.sourcesOk && panel.svc.sourcesOk.length > 0
                ? " · with " + panel.plainText(panel.svc.sourcesOk.join(", "), 60) : "")
              + "  ·  R refresh  ·  Esc close"
          }
        }

        // Keep the project links on roomy screens. The title always shows the version.
        RowLayout {
          visible: panel.density === 0
          Layout.fillWidth: true
          spacing: Style.space(6)
          Caption {
            text: panel.pluginTitle
          }
          Caption { text: "·"; visible: panel.repoUrl !== "" }
          Link {
            visible: panel.repoUrl !== ""
            text: panel.repoUrl.replace(/^https?:\/\//, "")
            url: panel.repoUrl
          }
          Caption { text: "·"; visible: panel.homeUrl !== "" }
          Link {
            visible: panel.homeUrl !== ""
            text: panel.homeUrl.replace(/^https?:\/\//, "")
            url: panel.homeUrl
          }
          Item { Layout.fillWidth: true }
        }
      }
    }
  }
}
