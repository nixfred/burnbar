import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Burn Bar: one live thermal instrument for every model this machine runs.
//
// A single saved sequence orders the cloud lanes. Only adjacent Claude then
// Codex share a mirrored "now" line. Compute stays on the right, on its own scale.
//
// This is a heat map first: COLOUR carries the magnitude, on a per-agent ramp
// that runs cold ember → agent identity → amber → white-hot. Height is only a
// secondary swell (72%→100%) so the strip has a living profile instead of
// reading as a flat gradient bar. Cells are centred vertically, which makes it
// a glowing core rather than bars standing on a floor.
//
// Motion is data, never decoration:
//   · ember flicker      scales with a cell's own heat, cold coals sit still
//   · impact shockwave   fires outward from the now line when new burn lands
//   · rising sparks      density and speed follow total energy across all three
//   · idle drift         a slow travelling swell, so calm never looks broken
//   · fault              hard red, no idle animation, so an outage cannot hide
BarWidget {
  id: root
  moduleName: "nixfred.burnbar"

  property var anchorItem: button

  readonly property var svc: bar && bar.shell ? bar.shell.serviceFor(moduleName) : null
  readonly property bool ready: svc ? svc.ready : false
  readonly property var buckets: svc ? svc.buckets : []

  function boundedInt(name, fallback, low, high) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(low, Math.min(high, n))
  }
  // One clamp, the service's, so the strip can never draw a different
  // number of cells than the collector made buckets (bars: 0 used to read as
  // 12 here and 6 there). The fallback only matters before the service binds.
  // `bars` is the FLOOR for granularity, not the whole story. A strip
  // stretched across an ultrawide has room for far more, finer cells, and a
  // lane of twelve 33px blocks reads as a bar chart rather than a heat map.
  readonly property int baseBars: boundedInt("bars", 12, 6, 240)
  // `bars` is what the strip asks for, not what it insists on. On a crowded bar
  // it sheds cells down to this before it asks any neighbour for room: a
  // shorter window is a smaller loss than a lane that will not fit. The strip
  // is the glance; the cockpit still holds the whole window either way.
  readonly property int minBars: 6
  readonly property int cellCount: svc ? svc.bucketCount : baseBars
  // One cell plus its gap. Below this the lane smears; above it, it blocks up.
  readonly property real cellPitch: Math.max(2, Style.spaceReal(6))
  // Quantised to 4 so a pixel of drift does not re-run the collector. Reads
  // lane width, never cellCount, so this cannot feed back into itself.
  readonly property int adaptiveCells: {
    // The flames draw no cells, so the cockpit keeps the configured count.
    if (root.flames) return baseBars
    var lane = graph ? graph.sideWidth : 0
    if (!isFinite(lane) || lane <= 0) return baseBars
    var want = Math.round(Math.round(lane / cellPitch) / 4) * 4
    return Math.max(minBars, Math.min(240, want))
  }
  onAdaptiveCellsChanged: pushBuckets()
  function pushBuckets() {
    if (svc && svc.requestedBuckets !== undefined && svc.requestedBuckets !== adaptiveCells)
      svc.requestedBuckets = adaptiveCells
  }
  readonly property int localCells: svc ? svc.localCells : boundedInt("localCells", 9, 4, 20)
  // Presence comes from the collector. Until the first snapshot lands the
  // strip stays empty rather than inventing Claude/Codex/Grok lanes that
  // this machine may not use.
  readonly property bool showClaude: (svc ? svc.claudePresent : false) && focusOk("claude")
  readonly property bool showCodex: (svc ? svc.codexPresent : false) && focusOk("codex")
  readonly property bool showGrok: (svc ? svc.grokPresent : false) && focusOk("grok")
  readonly property int cloudAgents: (showClaude ? 1 : 0) + (showCodex ? 1 : 0) + (showGrok ? 1 : 0) + (showKimi ? 1 : 0) + (showZcode ? 1 : 0) + (showAgy ? 1 : 0) + (showOpencode ? 1 : 0)
  readonly property bool codexMirrored: showClaude && showCodex && visibleSubs.indexOf("codex") === visibleSubs.indexOf("claude") + 1
  readonly property bool grokExtra: showGrok && showClaude && showCodex
  // Grok sits left of Claude (beside Antigravity), so it never takes the
  // mirrored right side of the Claude/Codex "now" divider.
  readonly property bool grokAsRight: false
  // Kimi Code has no transcript store of its own: it rides in Claude's, and the
  // model id is the only thing that separates them. The lane stays hidden until
  // a Kimi-model turn actually appears, so a machine that has never run it sees
  // no change at all. It sits beside Grok as a second narrow band.
  readonly property bool showKimi: (svc ? svc.kimiPresent : false) && focusOk("kimi")
  readonly property bool kimiExtra: showKimi && showClaude && showCodex
  // Zcode has a store of its own, so presence is simply "a rollout exists";
  // like Kimi it takes the narrow band only when the mirrored pair fills
  // the strip.
  readonly property bool showZcode: (svc ? svc.zcodePresent : false) && focusOk("zcode")
  readonly property bool zcodeExtra: showZcode && showClaude && showCodex
  // Google Antigravity CLI (~/.gemini/antigravity-cli/brain). Same narrow band
  // rule when Claude and Codex both fill the mirrored pair.
  readonly property bool showAgy: (svc ? svc.agyPresent : false) && focusOk("agy")
  readonly property bool agyExtra: showAgy && showClaude && showCodex
  // OpenCode Go quota (/inference/go/v1/usage). Same narrow band rule when the
  // mirrored pair fills the strip.
  readonly property bool showOpencode: (svc ? svc.opencodePresent : false) && focusOk("opencode")
  readonly property bool opencodeExtra: showOpencode && showClaude && showCodex
  // The narrowest strip that still gives every cell a whole pixel and a gap.
  // A configured width below it is raised rather than honoured: overlapping
  // cells are a heat map of nothing.
  readonly property int minWidthForCells: {
    var n = Math.max(1, cloudAgents)
    // minBars, not cellCount: cellCount is derived from the width this number
    // helps decide, and reading it here would close the loop. It is minBars
    // rather than baseBars because this is the floor, the narrowest the strip
    // can be drawn, not the width it would like. Using baseBars held 136px on a
    // crowded bar and refused to yield the last 26 of them, which is the whole
    // complaint: it should shed cells before it hoards width.
    var cloudNeed = (2 * n * minBars + 3 + (showGauges ? 6 * n : 0) + (showLocal ? 4 : 0)) / (showLocal ? 0.75 : 1)
    var localNeed = showLocal ? (2 * localCells + 6) * 4 : 0
    return Math.max(110, Math.ceil(Math.max(cloudNeed, localNeed)) + 6)
  }
  // What the strip would LIKE: `bars` cells at a readable pitch plus the
  // furniture. minWidthForCells is what it can survive on. The gap between the
  // two is the space it is willing to hand back when the bar is busy.
  readonly property int comfortWidth: {
    var n = Math.max(1, cloudAgents)
    var cloudNeed = (2 * n * baseBars + 3 + (showGauges ? 6 * n : 0) + (showLocal ? 4 : 0)) / (showLocal ? 0.75 : 1)
    var localNeed = showLocal ? (2 * localCells + 6) * 4 : 0
    return Math.max(minWidthForCells, Math.ceil(Math.max(cloudNeed, localNeed)) + 6)
  }
  readonly property int configuredWidth: Math.max(minWidthForCells, boundedInt("width", 150, 110, 400))
  readonly property bool showGauges: setting("showGauges", true) !== false
  // Who each subscription is signed in to: on the cards and in the tooltips. On by
  // default; off for a screen share, where an email is not for everyone watching.
  readonly property bool showAccounts: setting("showAccounts", true) !== false
  // Local settings stay in the plugin schema so a GPU box can be pointed at,
  // but the lane itself only appears when a compute GPU was actually found
  // and the box is not already tracked by the dedicated HEX card.
  readonly property bool showLocal: setting("showLocal", true) !== false
    && !(svc && svc.sameBoxAsHex)
    && (svc ? svc.hasComputeGpu : false) && focusOk("local")
  readonly property bool emberFlicker: setting("emberFlicker", true) !== false
  readonly property bool sparks: setting("sparks", true) !== false
  // The strip, or the pace flames: one icon-sized flame per pace state, for a
  // bar that wants an icon rather than an instrument. The strip stays the
  // default; the cockpit behind either one is the same.
  readonly property bool flames: String(setting("look", "strip")) === "flames"

  // ── elastic width ─────────────────────────────────────────────────────────
  // The bar's sections do not negotiate: each is a Row pinned to its own edge
  // (or, for the centre, hung off the anchor module) and nothing hands out the
  // room left between them. So the strip claims it by hand, the way beatdeck
  // does on the left: measure where the neighbouring section begins, subtract
  // what the siblings in our own row still need, and take the rest. `width` is
  // the floor: the narrowest the strip will go, and its fixed size with the
  // fill turned off, and `maxWidth` the ceiling.
  //
  // Loop-safe because no input depends on our own width. Which edge of ours
  // is fixed depends on where the widget sits:
  //   · left row, or centre row after the anchor    → our LEFT edge is pinned
  //     by the siblings before us; we grow rightward to the next section.
  //   · right row, or centre row before the anchor  → our RIGHT edge is pinned
  //     (the row hangs from the right); we grow leftward.
  //   · centre row with no anchor                   → the whole row is centred;
  //     it can grow until either end meets a neighbouring section.
  //   · we are the anchor                           → we sit on the centre line
  //     and grow both ways, bounded by the tighter side.
  // Siblings in our own row are measured by implicitWidth, never by position:
  // their x moves when we grow, the space they need does not.
  // Fred, 2026-09-20: "Remove its variable size. I like the size of it right
  // now. Use that going forward." A strip that changes width with the bar's
  // mood is hard to read and hard to find; it is a fixed instrument now.
  // Filling the room is still available, it is simply no longer the default.
  readonly property bool stretch: setting("stretch", false) === true && !flames
  readonly property int maxWidth: Math.max(configuredWidth, boundedInt("maxWidth", 2400, 110, 4000))
  readonly property int stretchGap: boundedInt("stretchGap", 14, 0, 200)

  // Fred, 2026-09-18: "have a max space it can take ... per claude / codex /
  // grok / local and can shrink if needed." The ceiling is a PHYSICAL allowance
  // per visible lane, so the strip covers the same span of desk on a 27" 4K and
  // on a 49" ultrawide instead of ballooning with the pixel count. Tenths of an
  // inch because plugin settings carry integers. `maxWidth` still applies as the
  // absolute ceiling, and the floor always wins: a cap must never squeeze the
  // strip below what its least detailed layout needs.
  readonly property int maxPerLaneTenths: boundedInt("maxPerLane", 10, 2, 40)
  readonly property int laneCount: Math.max(1, cloudAgents + (showLocal ? 1 : 0))

  // Style units -> device pixels, sampled over 100 so rounding cannot land on 0.
  readonly property real styleScale: Math.max(0.01, Style.spaceReal(100) / 100)

  // What a stretching neighbour needs to know about us: the floor we will not
  // go under, and the ceiling we will not grow past. Burn Bar has always read
  // these two off Beatdeck; publishing them is what lets the partner take the
  // room this cap makes us refuse instead of leaving the gap blank.
  readonly property int stretchMinWidth: minWidthForCells
  readonly property int stretchMaxWidth: {
    var cap = laneCapPx(laneCount, maxPerLaneTenths, pixelsPerInch())
    if (!isFinite(cap)) return maxWidth
    return Math.max(minWidthForCells, Math.min(maxWidth, Math.round(cap / styleScale)))
  }

  // Device pixels. Seeded at the preferred width; measureStretch then
  // replaces it with a fair share of the hole to the centre section.
  readonly property real preferredWidth: Style.spaceReal(configuredWidth)
  property real stretchedWidth: preferredWidth
  readonly property real stripWidth: flames ? flameSlotWidth
    : stretch && !vertical
    ? Math.max(0, stretchedWidth)
    : preferredWidth

  implicitWidth: vertical ? barSize : stripWidth
  implicitHeight: vertical ? (flames ? flameSlotWidth : Style.spaceReal(configuredWidth)) : barSize
  // Bloom/glow is drawn larger than the slot; clip so it cannot paint
  // through the temperature and clock in the next section.
  clip: true

  function sameModule(a, b) {
    var x = String(a || ""), y = String(b || "")
    if (bar && typeof bar.canonicalWidgetId === "function") {
      x = String(bar.canonicalWidgetId(x) || x)
      y = String(bar.canonicalWidgetId(y) || y)
    }
    return x !== "" && x === y
  }

  function slotStretches(item) {
    // Now Playing (beatdeck) exposes `stretch` and `stretchedWidth`. Either
    // means it is filling the same hole we are; we split with it.
    if (!item || item === root) return false
    if (item.vertical === true) return false
    if (item.stretch === false) return false
    if (item.stretch === true) return true
    return typeof item.stretchedWidth === "number"
  }

  // What a partner will actually take. Beatdeck publishes `stretchMaxWidth`
  // and drops it to its minimum when nothing is playing; treating that as a
  // fair half would leave the gap it gave up sitting empty.
  function slotCap(item) {
    var n = Number(item && item.stretchMaxWidth)
    return isFinite(n) && n > 0 ? Style.spaceReal(n) : Infinity
  }

  function slotMinWidth(item) {
    var n = Number(item && item.stretchMinWidth)
    if (isFinite(n) && n > 0) return Style.spaceReal(n)
    n = Number(item && item.configuredWidth)
    if (isFinite(n) && n > 0) return Style.spaceReal(n)
    return Style.spaceReal(96)
  }

  // Logical (Qt item) pixels per physical inch for the screen this instance is
  // on: physicalPixelDensity * 25.4 is physical pixels/inch, divided by
  // devicePixelRatio so 1.0 in renders as one physical inch in Qt coordinates.
  // EDID lies (0 or absurd values), so anything outside 50..300 physical DPI
  // falls back to 96 logical pixels/inch.
  function pixelsPerInch() {
    var w = QsWindow.window
    var s = w && w.screen ? w.screen : null
    var dpr = s && Number(s.devicePixelRatio) > 0 ? Number(s.devicePixelRatio) : 1
    var physDpi = s && Number(s.physicalPixelDensity) > 0 ? Number(s.physicalPixelDensity) * 25.4 : 0
    if (physDpi >= 50 && physDpi <= 300) return physDpi / dpr
    return 96
  }

  // The ceiling in device pixels: one allowance per visible lane. Infinity when
  // the density is unusable, which means "no physical cap", not "zero width".
  function laneCapPx(lanes, tenths, dpi) {
    var n = Math.max(1, Math.floor(Number(lanes) || 0))
    var t = Math.max(1, Number(tenths) || 0)
    var d = Number(dpi)
    if (!isFinite(d) || d <= 0) return Infinity
    return n * (t / 10) * d
  }

  function measureStretch() {
    if (!stretch || vertical || !bar || !Array.isArray(bar.moduleSlots)) return

    var myRegion = ""
    for (var s = 0; s < bar.moduleSlots.length; s++) {
      var own = bar.moduleSlots[s]
      if (own && own.activeItem === root) {
        myRegion = String(own.region || "")
        break
      }
    }
    if (myRegion === "") myRegion = "left"
    // Left-to-centre stretching only applies in the left section; in the centre
    // or right sections hold the configured width so the strip cannot shrink
    // against its own siblings or overflow past the bar edge.
    if (myRegion !== "left") {
      var fixed = Style.spaceReal(configuredWidth)
      if (Math.abs(fixed - stretchedWidth) >= 1) stretchedWidth = fixed
      return
    }

    var maximum = Style.spaceReal(maxWidth)
    // The per-lane physical cap, never below the floor: the strip may shrink to
    // what it needs, but a cap that starved it would be worse than no cap.
    var laneCap = laneCapPx(laneCount, maxPerLaneTenths, pixelsPerInch())
    if (isFinite(laneCap)) maximum = Math.max(Style.spaceReal(minWidthForCells), Math.min(maximum, laneCap))
    var gap = Style.spaceReal(stretchGap)
    var ourMin = Style.spaceReal(Math.max(80, minWidthForCells))
    var origin
    try {
      origin = mapToItem(null, 0, 0)
    } catch (e) {
      return
    }
    if (!origin) return

    // Centre bound is screen x, not implicitWidth: weather has painted at
    // 68px with an implicitWidth of 0. Hidden indicators sit on the same x.
    var centreLeft = -1
    var trailing = 0
    var leftBefore = []
    var partnerX = -1
    var partnerMin = 0
    var partnerCap = Infinity
    var nPartners = 0

    for (var i = 0; i < bar.moduleSlots.length; i++) {
      var slot = bar.moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      if (slot.activeItem === root) continue

      var point
      try {
        point = slot.mapToItem(null, 0, 0)
      } catch (e2) {
        continue
      }
      if (!point) continue

      if (slot.region === "center") {
        if (point.x + 1 < origin.x) continue
        if (centreLeft < 0 || point.x < centreLeft) centreLeft = point.x
      } else if (slot.region === "left") {
        if (point.x > origin.x && slot.activeItem.visible)
          trailing += Math.max(0, Number(slot.implicitWidth) || 0)
        else if (point.x < origin.x) {
          var name = String(slot.moduleName || "")
          var peer = slotStretches(slot.activeItem)
            || name.indexOf("beatdeck") >= 0
            || name.indexOf("nowplaying") >= 0
            || name.indexOf("now-playing") >= 0
          if (!peer) {
            if (slot.activeItem.visible)
              leftBefore.push({ x: point.x, w: Math.max(0, Number(slot.implicitWidth) || 0) })
            continue
          }
          // Immediate predecessor that also fills: share from ITS left
          // edge (stable) not from our x (which it controls).
          if (point.x >= partnerX) {
            nPartners = 1
            partnerX = point.x
            partnerMin = slotMinWidth(slot.activeItem)
            partnerCap = slotCap(slot.activeItem)
          }
        }
      }
    }

    var between = 0
    if (partnerX >= 0) {
      for (var j = 0; j < leftBefore.length; j++) {
        if (leftBefore[j].x > partnerX && leftBefore[j].x < origin.x)
          between += leftBefore[j].w
      }
    }

    var boundary = centreLeft
    if (boundary < 0) {
      var barPoint
      try {
        barPoint = bar.mapToItem(null, 0, 0)
      } catch (e3) {
        return
      }
      if (!barPoint) return
      boundary = barPoint.x + bar.width
    }

    var holeStart = partnerX >= 0 ? partnerX : origin.x
    var hole = boundary - holeStart - between - trailing - gap
    var next
    if (partnerX >= 0 && nPartners > 0) {
      // Split the hole with the preceding stretcher (Now Playing).
      // Beatdeck sizes itself as (hole - our implicitWidth), so reporting
      // the fair share here is what makes the two converge instead of
      // one eating the other. Independent of our current x/width.
      var n = nPartners + 1
      var extra = hole - ourMin - partnerMin
      if (extra < 0) {
        next = hole * ourMin / Math.max(1, ourMin + partnerMin)
      } else {
        if (hole < Style.spaceReal(comfortWidth) + partnerMin) {
          // Crowded: the gap cannot seat this strip comfortably AND the partner,
          // so stop bidding for it. Drop to the floor and let the neighbour have
          // the rest. Splitting the leftover down the middle is only fair when
          // there is enough of it to make both of us usable; below that it is
          // just hoarding, and a shorter window costs less than a cramped bar.
          next = ourMin
        } else {
          next = ourMin + extra / n
          // The partner has capped itself under its share; it is yielding.
          // Take the room it will not use rather than leaving it blank.
          if (partnerCap < Infinity && partnerCap < hole - next)
            next = hole - partnerCap
        }
        next = Math.min(next, hole - partnerMin)
      }
    } else {
      next = hole
    }
    next = Math.round(Math.max(0, Math.min(maximum, next)))
    // First-frame mapToItem can report the bar origin (x≈0, bound≈0) before
    // slots exist; applying that would collapse the strip to 0px.
    if (boundary < origin.x + 24 && partnerX < 0) return
    if (next < 40 && stretchedWidth > 80) return
    if (Math.abs(next - stretchedWidth) >= 1) stretchedWidth = next
  }

  onStretchChanged: measureStretch()
  onConfiguredWidthChanged: measureStretch()
  onMaxWidthChanged: measureStretch()
  onStretchGapChanged: measureStretch()
  onXChanged: measureStretch()
  onBarChanged: measureStretch()
  Component.onCompleted: { measureStretch(); pushBuckets() }

  Connections {
    target: root.bar
    ignoreUnknownSignals: true
    // A plugin added to or removed from any section reassigns moduleSlots.
    function onModuleSlotsChanged() { settleTimer.restart() }
    function onWidthChanged() { settleTimer.restart() }
    function onBarConfigChanged() { settleTimer.restart() }
  }

  // Slots register before they have been laid out, so measure once the frame
  // has settled rather than on the register itself.
  Timer {
    id: settleTimer
    interval: 60
    repeat: false
    onTriggered: root.measureStretch()
  }

  // Safety net for the geometry changes QML gives no signal for: a
  // neighbour's label growing, the tray gaining an icon, a font or scale
  // change mid-session. Cheap next to the ember animation already running.
  Timer {
    interval: 500
    running: root.stretch && !root.vertical && root.visible
    repeat: true
    onTriggered: root.measureStretch()
  }

  // ── zones ─────────────────────────────────────────────────────────────────
  // The widget is three instruments in one slot, so each gets a tinted plate
  // and a coloured baseline in its own identity hue. Hovering a zone names it
  // and reports only that agent; a single blended tooltip made you do the
  // arithmetic of working out which number belonged to which lane.
  readonly property int zoneNone: -1
  readonly property int zoneClaude: 0
  readonly property int zoneCodex: 1
  readonly property int zoneGrok: 2
  readonly property int zoneLocal: 3
  readonly property int zoneKimi: 4
  readonly property int zoneZcode: 5
  readonly property int zoneAgy: 6
  // The flames are one target: the colours say how many states there are, and
  // only the words can say which subscription is in which.
  readonly property int zoneFlames: 7
  readonly property int zoneOpencode: 8

  property int hoverZone: zoneNone
  // The bar only offers a tooltip to a target that reports itself hovered, and
  // our own overlay takes the hover away from WidgetButton's MouseArea, so
  // this widget becomes the tooltip target in its place.
  readonly property bool tooltipHovered: zoneHover.containsMouse && visible

  function zoneAccent(zone) {
    if (zone === zoneCodex) return codexHot
    if (zone === zoneKimi) return kimiHot
    if (zone === zoneZcode) return zcodeHot
    if (zone === zoneAgy) return agyHot
    if (zone === zoneOpencode) return opencodeHot
    if (zone === zoneGrok) return grokHot
    if (zone === zoneLocal) return showLocal && !localOnline ? urgent : localHot
    return claudeHot
  }

  // A weekly figure the service could not vouch for reads as unknown, with
  // the age of the record behind it, never as a confident 0%.
  function quotaText(percent, updatedAt) {
    if (typeof percent !== "number" || !isFinite(percent) || percent < 0) {
      var t = Number(updatedAt) || 0
      return t > 0 ? "unknown  ·  measured " + Qt.formatTime(new Date(t), "h:mm AP") : "unknown"
    }
    return quotaShare(percent, false) + " used"
  }

  // Rounding must never turn an almost full window into a lockout.
  function quotaShare(used, remaining) {
    var p = Math.max(0, Math.min(1, used))
    var n = Math.round(p * 100)
    if (p > 0 && n === 0) return remaining ? ">99%" : "<1%"
    if (p < 1 && n === 100) return remaining ? "<1%" : ">99%"
    return (remaining ? 100 - n : n) + "%"
  }

  // "5h", "1h40m", "30m", never a window rounded to the nearest hour.
  function windowLabel(minutes) {
    var m = Math.round(Number(minutes) || 0)
    var h = Math.floor(m / 60), r = m % 60
    return h > 0 ? (r > 0 ? h + "h" + r + "m" : h + "h") : m + "m"
  }

  // "signed in as ..." for the tooltip, or nothing when the tool does not say or
  // the switch is off. The detail (an organisation) rides on the same line.
  function accountLine(id) {
    if (!showAccounts || !svc) return ""
    var who = String(svc[id + "Account"] || "")
    if (who === "") return ""
    var more = String(svc[id + "AccountDetail"] || "")
    return "\nsigned in as " + who + (more !== "" ? "  ·  " + more : "")
  }

  // Guidance under the numbers: where this sub stands, and whether it is the
  // one to reach for. The same words the cockpit uses.
  function adviceLines(id) {
    // Bare: the quota line above this one already says when a snapshot was taken.
    var now = Date.now()
    var st = standingText(id, now, true)
    var g = guidance
    var mark = g && g.count >= 2 && g.pick === id ? "\n▶ the one to use " + (g.urgent ? "now" : "next") : ""
    var sh = sessionHeatFor(id, now)
    var live = liveFor(id, now)
    var offload = hexOffload.ready && ((live && (live.over || live.dryAt || live.low)) || sh.hot)
      ? "\n▶ hex idle  ·  " + hexOffload.model + " warm" : ""
    return (st !== "" ? "\n" + st : "") + mark + offload
  }

  function sessionTipLine(id) {
    var now = Date.now()
    var sh = sessionHeatFor(id, now)
    if (!sh.hot) return ""
    var prim = primaryLimit(id)
    if (prim && /session|5-hour/i.test(String(prim.label || ""))) return ""
    var warning = sh.spent ? "Limit reached" : sh.dryAt ? "May run out " + calendarTime(sh.dryAt, now) : "Almost out"
    return "\n5-hour quota " + quotaShare(sh.used, false) + " used  ·  " + resetText(sh.resetsMs, now, false)
      + "\n" + warning
  }

  function zoneTooltip(zone) {
    if (!svc) return "Burn Bar: starting up"
    if (broken && zone !== zoneLocal)
      return "CLOUD FAULT: " + (svc.lastError || "collector failed")
    // Before the first history.json is parsed every total is zero, and a
    // confident "0 tokens" while burning is a lie. The plugin withholds
    // unknown quotas for the same reason; a tooltip is no different. This is
    // the state Fred caught seconds after a shell restart, 2026-09-20.
    if (!svc.ready) return "Burn Bar: collecting…"
    if (zone === zoneFlames) return flamesTooltip()
    var span = windowLabel(svc.windowMinutes || 300)
    if (zone === zoneClaude)
      return "CLAUDE  ·  " + compact(svc.claudeTotal) + " tokens / last " + span + accountLine("claude")
        + "\nnow " + compact(svc.claudeLatest) + " this bucket  ·  " + svc.claudeSessions + " sessions"
        + "\nweekly quota " + quotaText(svc.claudeWeekly, svc.claudeLimitsMeasuredAt)
        + adviceLines("claude")
        + sessionTipLine("claude")
    if (zone === zoneCodex)
      return "CODEX  ·  " + compact(svc.codexTotal) + " tokens / last " + span + accountLine("codex")
        + "\nnow " + compact(svc.codexLatest) + " this bucket  ·  " + svc.codexSessions + " sessions"
        + "\nweekly quota " + quotaText(svc.codexWeekly, svc.codexLimitsMeasuredAt)
        + adviceLines("codex")
        + sessionTipLine("codex")
    if (zone === zoneKimi)
      return "KIMI  ·  " + compact(svc.kimiTotal) + " tokens / last " + span + accountLine("kimi")
        + "\nnow " + compact(svc.kimiLatest) + " this bucket  ·  " + svc.kimiSessions + " sessions"
        + "\n" + (svc.kimiPlanTier !== "" ? svc.kimiPlanTier + " plan" : "plan unknown")
        + "  ·  monthly quota " + quotaText(svc.kimiMonthly, svc.kimiLimitsMeasuredAt)
        + adviceLines("kimi")
        + sessionTipLine("kimi")
    if (zone === zoneZcode)
      return "ZCODE  ·  " + compact(svc.zcodeTotal) + " tokens / last " + span + accountLine("zcode")
        + "\nnow " + compact(svc.zcodeLatest) + " this bucket  ·  " + svc.zcodeSessions + " sessions"
        + adviceLines("zcode")
    if (zone === zoneAgy)
      return "ANTIGRAVITY  ·  " + compact(svc.agyTotal) + " tokens / last " + span + accountLine("agy")
        + "\nnow " + compact(svc.agyLatest) + " this bucket  ·  " + svc.agySessions + " sessions"
        + "\n" + (svc.agyPlanTier !== "" ? svc.agyPlanTier + " plan  ·  " : "")
        + (svc.agyWeekly >= 0 ? "weekly quota " : "5-hour quota ")
        + quotaText(svc.agyQuota, svc.agyLimitsMeasuredAt)
        + (svc.agyQuota >= 0 && asOfText("agy") !== "" ? "  ·  " + asOfText("agy") : "")
        + (svc.agyLimitsStatus !== "" ? "\n" + svc.agyLimitsStatus : "")
        + adviceLines("agy")
        + sessionTipLine("agy")
    if (zone === zoneOpencode)
      return "OPENCODE GO" + (svc.opencodeTotal > 0
          ? "  ·  " + compact(svc.opencodeTotal) + " tokens / last " + span + accountLine("opencode")
            + "\nnow " + compact(svc.opencodeLatest) + " this bucket  ·  " + svc.opencodeSessions + " sessions"
          : accountLine("opencode"))
        + "\nweekly quota " + quotaText(svc.opencodeWeekly, svc.opencodeLimitsMeasuredAt)
        + (svc.opencodeMonthly >= 0 ? "  ·  monthly " + quotaShare(svc.opencodeMonthly, false) : "")
        + (svc.opencodeLimitsStatus !== "" ? "\n" + svc.opencodeLimitsStatus : "")
        + adviceLines("opencode")
        + sessionTipLine("opencode")
    if (zone === zoneGrok)
      return "GROK  ·  " + compact(svc.grokTotal) + " tokens / last " + span + accountLine("grok")
        + "\nnow " + compact(svc.grokLatest) + " this bucket  ·  " + svc.grokSessions + " sessions"
        + "\n" + (svc.grokPlanTier !== "" ? svc.grokPlanTier + " plan  ·  " : "")
        + "weekly quota " + quotaText(svc.grokWeekly, svc.grokLimitsMeasuredAt)
        + (svc.grokWeekly >= 0 && asOfText("grok") !== "" ? "  ·  " + asOfText("grok") : "")
        + (svc.grokLimitsStatus !== "" ? "\n" + svc.grokLimitsStatus : "")
        + adviceLines("grok")
        + sessionTipLine("grok")
    if (zone === zoneLocal) {
      var rtName = svc.localRuntimeName === "strata" ? "Strata"
        : svc.localRuntimeName === "ollama" ? "Ollama" : "Local runner"
      var strataModelLine = svc.localModel !== ""
        ? svc.localModel
        : (svc.localConfiguredModel !== "" ? svc.localConfiguredModel + " (unloaded)" : "no model loaded")
      return svc.localHost.toUpperCase() + "  ·  " + (!svc.localOnline
          ? rtName + " offline" + (svc.localError !== "" ? "\n" + svc.localError : "")
          : (svc.localActive ? "inferencing " : "idle ") + Math.round(svc.localLoad) + "%"
            + "  ·  " + String(svc.localBackend).toUpperCase()
            + (svc.localRuntimeName !== "" ? "  ·  " + rtName : "")
            + "\n" + (svc.localRuntimeName === "strata" ? strataModelLine : (svc.localModel !== "" ? svc.localModel : "no model resident"))
            + (svc.localRuntimeName === "strata"
                ? "\n" + (svc.localModelCount > 0 ? "model loaded" : "model unloaded")
                : "\n" + svc.localModelCount + " model(s) warm"))
        + (svc.localTokensAvailable
            ? "\n" + compact(svc.localTokensTotal) + " tokens / last " + span
              + "  ·  " + Math.round(svc.offloadShare * 100) + "% offloaded from frontier"
            : "")
        + (svc.hexTurns > 0 || (svc.hexAll && svc.hexAll.requests !== undefined) || (svc.hexGpu && svc.hexGpu.busyPct !== undefined)
            ? "\nhex  ·  "
              + (svc.hexAll && svc.hexAll.requests !== undefined
                  ? compact(Number(svc.hexAll.prompt || 0) + Number(svc.hexAll.output || 0)) + " tokens in " + svc.hexAll.requests + " requests (all clients)"
                  : svc.hexTurns > 0 ? compact(svc.hexTotal) + " tokens in " + svc.hexTurns + " requests" : "online")
              + (svc.hexGpu && svc.hexGpu.busyPct !== undefined
                  ? "  ·  GPU " + Math.round(Number(svc.hexGpu.busyPct || 0)) + "%"
                    + (Number(svc.hexGpu.vramUsedGb || 0) > 0 ? " " + Number(svc.hexGpu.vramUsedGb).toFixed(1) + "GB" : "")
                    + (svc.hexGpu.tempC !== undefined ? " " + Math.round(Number(svc.hexGpu.tempC)) + "°C" : "")
                  : "")
              + (svc.hexBoxConfigured && !svc.hexBoxOnline ? "  ·  box unreachable" : "")
              + (hexThrash.thrashing
                  ? "\n⚠ swap thrash: " + hexThrash.swaps + " swaps"
                    + (hexThrash.anchorId !== "" ? " (" + hexThrash.anchorId + " warm longest; loading another evicts it)" : "")
                  : "")
            : "")
    }
    return ""
  }

  // Bound, not computed once at zone entry: a tooltip left open while the
  // quota rolls over, a fresh sample lands, or the collector fails has to
  // change under the pointer. showTooltip re-checks tooltipHovered on this
  // widget, so a stale request from a pointer that has already left resolves
  // to nothing.
  readonly property string hoverText: {
    if (hoverZone === zoneNone) return ""
    var detail = zoneTooltip(hoverZone)
    if (!detail || !panel.pluginVersion) return detail
    return panel.pluginTitle + "\n" + detail.replace(/^Burn Bar: /, "")
  }
  onHoverTextChanged: if (hoverZone !== zoneNone && bar) bar.showTooltip(root, hoverText)

  // One block per subscription: its state in words, then the two numbers the
  // colour was decided from, so a red flame can always be checked by hand.
  function flamesTooltip() {
    var words = { fire: "on fire", steady: "steady burn", cold: "gone cold", unknown: "not measured" }
    var rows = flameRows, now = Date.now(), out = []
    for (var i = 0; i < rows.length; i++) {
      var id = rows[i].id, live = liveFor(id, now), meta = subMeta(id), limit = primaryLimit(id)
      var line = subName(id).toUpperCase() + "  ·  " + words[rows[i].state]
      // A stale reading says how old it is, so a grey flame explains itself.
      var seen = Number(meta.measuredAt) || 0
      var asOf = asOfText(id)
      if (live) {
        line += "\n" + quotaShare(live.used, false) + " used  ·  " + Math.round(live.elapsed * 100) + "% of the "
          + windowWord(limit) + " elapsed"
          + (asOf !== "" ? "  ·  " + asOf : "")
        line += "\n" + standingText(id, now, true)
      } else if (seen > 0 && svc && svc.limitsStale(meta.measuredAt, meta.live)) {
        line += "\nlast limit reading " + Qt.formatTime(new Date(seen), "h:mm AP") + ", too old to judge by"
      } else if (limit && svc && svc.limitExpired(limit)) {
        line += "\nWaiting for usage after reset"
      } else if (limitUsable(id, limit)) {
        line += "\n" + quotaShare(limit.percent, false) + " used  ·  " + resetText(resetTime(limit), now, false)
      } else {
        line += "\nno limit reading to judge it by"
      }
      line += sessionTipLine(id)
      out.push(line)
    }
    return out.length > 0 ? out.join("\n\n") : "Burn Bar: no subscriptions seen on this machine"
  }

  function updateZone(x) {
    if (root.flames) { hoverZone = zoneFlames; return }
    var zone = graph.zoneAt(x - graph.x)
    if (zone === hoverZone) return
    hoverZone = zone
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // Settings the widget changes itself (which lane the icon shows) go back
  // through the bar, the same way every other inline widget setting does. A
  // third-party bar may hand out a facade with no updateEntryInline, so the
  // change still applies in memory and simply does not outlive the session.
  function persist(values) {
    var entry = { id: moduleName }
    for (var existing in settings) if (existing !== "id") entry[existing] = settings[existing]
    for (var key in values) entry[key] = values[key]
    settings = entry
    if (bar && bar.shell && typeof bar.shell.updateEntryInline === "function")
      bar.shell.updateEntryInline(moduleName, entry)
  }

  // What the icon is showing: an empty list is every lane, otherwise exactly
  // the subscriptions ticked in the right-click menu. Fred, 2026-09-20: "on
  // right click multi selection possible" - one lane was never the only useful
  // answer; Claude AND Kimi without the rest is.
  readonly property var focusLanes: {
    var raw = String(setting("lanes", "") || "").trim()
    if (raw === "") {
      // A single-lane pick from before multi-select still means what it said.
      var old = String(setting("focus", "") || "").trim()
      return old === "" ? [] : [old]
    }
    var out = []
    var parts = raw.split(",")
    for (var i = 0; i < parts.length; i++) {
      var id = parts[i].trim()
      if (id !== "" && out.indexOf(id) < 0) out.push(id)
    }
    return out
  }
  function focusOk(id) {
    if (focusLanes.length === 0) return true
    if (focusLanes.indexOf(id) >= 0) return true
    var all = knownLanes()
    for (var i = 0; i < focusLanes.length; i++)
      if (all.indexOf(focusLanes[i]) >= 0) return false
    return true
  }

  // The cockpit's two view choices live with the lanes, because the same right
  // click menu sets all three. "budget" leads each card with how much of the
  // plan is left and how to pace it. "tokens" leads with raw burn.
  readonly property string heroMode: String(setting("hero", "budget")) === "tokens" ? "tokens" : "budget"
  function setHeroMode(mode) { persist({ hero: mode === "tokens" ? "tokens" : "budget" }) }
  // Fred, 2026-09-20: "I really don't care about the 5hr window so make that
  // optional to TURN ON but not on by default."
  readonly property bool showSessionWindows: setting("showSession", false) === true
  function toggleSessionWindows() { persist({ showSession: !showSessionWindows }) }

  // What a card's glow MEANS, chosen in SETUP. One reason at a time on purpose:
  // a glow that could mean four things says nothing from across the room.
  readonly property var glowReasons: ["pace", "burn", "spent", "stop", "off"]
  readonly property string glowMode: glowReasons.indexOf(String(setting("glow", "pace"))) >= 0
    ? String(setting("glow", "pace")) : "pace"
  function setGlowMode(mode) { persist({ glow: glowReasons.indexOf(mode) >= 0 ? mode : "pace" }) }

  // Tick or untick one lane. Ticking every lane, or unticking the last one,
  // both mean "all of them": an empty strip helps nobody.
  function toggleLane(id) {
    if (String(id || "") === "") { persist({ lanes: "", focus: "" }); return }
    // "All" is every box ticked, so unticking one from there means everything
    // EXCEPT that one - which is what a row of ticked checkboxes promises.
    var all = knownLanes()
    var valid = focusLanes.filter(function(x) { return all.indexOf(x) >= 0 })
    var next = valid.length === 0 ? all.slice() : valid
    var at = next.indexOf(id)
    if (at >= 0) next.splice(at, 1)
    else next.push(id)
    if (next.length === 0 || next.length >= all.length) persist({ lanes: "", focus: "" })
    else persist({ lanes: next.join(","), focus: "" })
  }

  // Save all providers, including ones absent on this machine. Moving a row
  // swaps only the two present providers, leaving every missing slot intact.
  function normalizedOrder(raw) {
    var defaults = ["agy", "grok", "claude", "codex", "kimi", "zcode", "opencode"]
    var parts = String(raw || "").toLowerCase().split(",").concat(defaults), out = []
    for (var i = 0; i < parts.length; i++) {
      var id = parts[i].trim()
      if (defaults.indexOf(id) >= 0 && out.indexOf(id) < 0) out.push(id)
    }
    return out
  }
  readonly property var laneOrder: normalizedOrder(setting("laneOrder", ""))
  readonly property var presentSubs: laneOrder.filter(function(id) { return !!svc && !!svc[id + "Present"] })
  readonly property var visibleSubs: presentSubs.filter(function(id) { return root.focusOk(id) })
  function knownLanes() {
    var out = presentSubs.slice()
    if (svc && svc.localEnabled && svc.hasComputeGpu && !svc.sameBoxAsHex) out.push("local")
    return out
  }
  function moveLane(id, step) {
    var at = presentSubs.indexOf(id), to = at + step
    if (at < 0 || (step !== -1 && step !== 1) || to < 0 || to >= presentSubs.length) return
    var next = laneOrder.slice(), other = presentSubs[to]
    next[next.indexOf(id)] = other
    next[laneOrder.indexOf(other)] = id
    persist({ laneOrder: next.join(",") })
  }

  // What the right-click menu offers to re-arm, and what it says it will.
  readonly property int acknowledgedCount: {
    var n = 0
    for (var k in (paceAck || ({}))) n++
    return n
  }

  // Put every answered warning back on the table, without having to overspend
  // further to earn it.
  function clearPaceAck() {
    paceAck = ({})
    try { paceAckFile.setText("{}") } catch (e) { /* a warning is not worth a crash */ }
  }

  function syncServiceSettings() {
    if (!svc) return
    svc.settings = settings || ({})
    svc.settingsSynced = true
  }
  onSvcChanged: { syncServiceSettings(); pushBuckets() }
  onSettingsChanged: syncServiceSettings()

  // ── theme palette ─────────────────────────────────────────────────────────
  // The shell's Color singleton keeps only five roles (foreground, background,
  // accent, urgent, muted) and discards the rest of the theme, so read
  // colors.toml directly for the named hues the heat ramps need. Five of the
  // installed themes ship no colors.toml at all; those fall through to the
  // built-in ramp below, which is why every stop keeps a literal base.
  readonly property bool themeColors: setting("themeColors", true) !== false
  readonly property string themePalettePath:
    (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state")
      + "/omarchy/current/theme/colors.toml"
  property var themePalette: ({})

  function parsePalette(raw) {
    var out = {}
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var m = lines[i].match(/^\s*([A-Za-z0-9_]+)\s*=\s*["']?(#[0-9A-Fa-f]{6})/)
      if (m) out[m[1]] = m[2]
    }
    return out
  }

  // 0..1, or -1 for a grey with no hue to borrow.
  function hexHue(hex) {
    var r = parseInt(hex.substr(1, 2), 16) / 255
    var g = parseInt(hex.substr(3, 2), 16) / 255
    var b = parseInt(hex.substr(5, 2), 16) / 255
    var mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn
    if (d === 0) return -1
    var h
    if (mx === r) h = ((g - b) / d) % 6
    else if (mx === g) h = (b - r) / d + 2
    else h = (r - g) / d + 4
    h /= 6
    return h < 0 ? h + 1 : h
  }

  // Hue from the theme, saturation and lightness from our own ramp. Taking the
  // theme colour whole turns the strip pastel on the muted themes and it stops
  // reading as heat; taking only the hue re-tints with the desktop while the
  // embers keep their glow.
  function themed(base, key, fallbackKey) {
    if (!themeColors) return base
    var hex = themePalette[key] || (fallbackKey ? themePalette[fallbackKey] : "")
    if (!hex) return base
    var h = hexHue(hex)
    if (h < 0) return base
    return Qt.hsla(h, base.hslSaturation, base.hslLightness, 1)
  }

  FileView {
    path: root.themePalettePath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.themePalette = root.parsePalette(text())
    onLoadFailed: root.themePalette = ({})
  }

  // ── heat ramps ────────────────────────────────────────────────────────────
  // Cloud + local converge on the same amber/white at the top end, because
  // hot is hot. Identity lives in the cold and mid stops: Claude orange,
  // Codex teal, Grok rose, local violet, separable at 3px in every theme.
  // Each stop keeps its literal as the base the theme hue is applied to.
  readonly property color baseClaudeCold: "#4A2113"
  readonly property color baseClaudeWarm: "#C4542A"
  readonly property color baseClaudeHot:  "#FF8A4B"
  readonly property color claudeCold: themed(baseClaudeCold, "orange", "yellow")
  readonly property color claudeWarm: themed(baseClaudeWarm, "orange", "yellow")
  readonly property color claudeHot:  themed(baseClaudeHot,  "orange", "yellow")

  readonly property color baseCodexCold: "#0C3E33"
  readonly property color baseCodexWarm: "#12977A"
  readonly property color baseCodexHot:  "#2BE8B0"
  readonly property color codexCold: themed(baseCodexCold, "green", "cyan")
  readonly property color codexWarm: themed(baseCodexWarm, "green", "cyan")
  readonly property color codexHot:  themed(baseCodexHot,  "green", "cyan")

  readonly property color baseGrokCold: "#3F1428"
  readonly property color baseGrokWarm: "#C43B7A"
  readonly property color baseGrokHot:  "#FF6BB4"
  readonly property color grokCold: themed(baseGrokCold, "magenta", "red")
  readonly property color grokWarm: themed(baseGrokWarm, "magenta", "red")
  readonly property color grokHot:  themed(baseGrokHot,  "magenta", "red")

  readonly property color baseKimiCold: "#0B2E3F"
  readonly property color baseKimiWarm: "#1E7FA8"
  readonly property color baseKimiHot:  "#4FD6FF"
  readonly property color kimiCold: themed(baseKimiCold, "cyan", "blue")
  readonly property color kimiWarm: themed(baseKimiWarm, "cyan", "blue")
  readonly property color kimiHot:  themed(baseKimiHot,  "cyan", "blue")

  // Zcode stays literal on purpose: every named theme hue a lane could borrow
  // is already claimed (Grok magenta, Kimi cyan, Local violet/blue, Claude
  // orange, Codex green), and borrowing the theme's red would read as a fault.
  // Lime is the one identity hue no other lane uses.
  readonly property color zcodeCold: "#233312"
  readonly property color zcodeWarm: "#6B9A2E"
  readonly property color zcodeHot:  "#B8E356"
  // Google Antigravity: electric cobalt blue, literal so it stays apart from
  // Kimi cyan and local violet on every theme.
  readonly property color agyCold: "#122552"
  readonly property color agyWarm: "#2B6BF3"
  readonly property color agyHot:  "#60A5FA"
  // OpenCode Go: warm gold, literal so it stays distinct from Claude orange,
  // Zcode lime, and alert red on every theme.
  readonly property color opencodeCold: "#3D2D0A"
  readonly property color opencodeWarm: "#C99318"
  readonly property color opencodeHot:  "#FACC15"
  // hex, the shared Ollama box: fuchsia, apart from every lane's hue.
  readonly property color hexCold: "#2E0A36"
  readonly property color hexWarm: "#9B2FB8"
  readonly property color hexHot:  "#E879F9"

  readonly property color baseLocalCold: "#241046"
  readonly property color baseLocalWarm: "#7A3BE0"
  readonly property color baseLocalHot:  "#C79BFF"
  readonly property color localCold: themed(baseLocalCold, "blue", "accent")
  readonly property color localWarm: themed(baseLocalWarm, "blue", "accent")
  readonly property color localHot:  themed(baseLocalHot,  "blue", "accent")

  readonly property color baseEmberAmber: "#FFC46B"
  readonly property color emberAmber: themed(baseEmberAmber, "yellow", "orange")
  // The convergence point is deliberately near-white; its saturation is low
  // enough that borrowing a hue would not be visible, so it stays literal.
  readonly property color whiteHot: "#FFF6EC"

  // Quota and temperature ramps read literally: green/yellow/red mean the same
  // thing in every theme, and there is no identity to preserve.
  readonly property color gaugeGood: themeColors && themePalette["green"]
    ? themePalette["green"] : "#22c55e"
  readonly property color gaugeWarn: themeColors && themePalette["yellow"]
    ? themePalette["yellow"] : "#facc15"
  readonly property color okGreen: themeColors && themePalette["green"]
    ? themePalette["green"] : "#35f28b"

  readonly property color urgent: Commons.Color.urgent

  function mix(a, b, t) {
    var u = Math.max(0, Math.min(1, t))
    return Qt.rgba(a.r + (b.r - a.r) * u,
                   a.g + (b.g - a.g) * u,
                   a.b + (b.b - a.b) * u,
                   a.a + (b.a - a.a) * u)
  }

  // cold → warm → hot → amber → white. Four segments, deliberately uneven: most
  // of the resolution sits in the low-mid where day-to-day burn actually lives.
  // `faulted` is per lane: a dead cloud collector reddens the cloud lanes and
  // nothing else. Local telemetry has its own probe and its own truth.
  function heat(level, cold, warm, hot, faulted) {
    if (faulted === undefined ? root.broken : faulted) return Qt.rgba(urgent.r, urgent.g, urgent.b, 1)
    var l = Math.max(0, Math.min(1, level))
    if (l < 0.30) return mix(cold, warm, l / 0.30)
    if (l < 0.62) return mix(warm, hot, (l - 0.30) / 0.32)
    if (l < 0.86) return mix(hot, emberAmber, (l - 0.62) / 0.24)
    return mix(emberAmber, whiteHot, (l - 0.86) / 0.14)
  }

  // ── scale ─────────────────────────────────────────────────────────────────
  // A power curve, not a log one. Log flatters idleness: a 1k-token blip would
  // read half as hot as a 1M-token burst and the strip would look busy when it
  // is not. ^0.45 keeps small burns visible without lying about magnitude.
  readonly property real scaleFloor: 150000
  readonly property real claudeRef: Math.max(svc ? svc.claudePeak : 0, scaleFloor)
  readonly property real codexRef: Math.max(svc ? svc.codexPeak : 0, scaleFloor)
  readonly property real grokRef: Math.max(svc ? svc.grokPeak : 0, scaleFloor)
  readonly property real kimiRef: Math.max(svc ? svc.kimiPeak : 0, scaleFloor)
  readonly property real zcodeRef: Math.max(svc ? svc.zcodePeak : 0, scaleFloor)
  readonly property real agyRef: Math.max(svc ? svc.agyPeak : 0, scaleFloor)
  readonly property real opencodeRef: Math.max(svc ? svc.opencodePeak : 0, scaleFloor)

  function norm(tokens, reference) {
    if (!(tokens > 0)) return 0
    return Math.min(1, Math.pow(tokens / Math.max(1, reference), 0.45))
  }

  // Claude reads oldest→newest left to right, ending at the divider.
  function claudeLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].claude || 0) : 0, root.claudeRef)
  }

  // Codex mirrors Claude only when paired beside it on the shared "now" divider.
  // Otherwise the lane is drawn newest-last (see newestLast on codexLane).
  function codexLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = root.codexMirrored ? b.length - 1 - i : b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].codex || 0) : 0, root.codexRef)
  }

  // Grok mirrors Claude when it takes the right side of the "now" divider
  // (grokAsRight); otherwise it runs oldest→newest left to right.
  function grokLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = root.grokAsRight ? b.length - 1 - i : b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].grok || 0) : 0, root.grokRef)
  }

  // Kimi rides after Grok on the same token scale.
  function kimiLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].kimi || 0) : 0, root.kimiRef)
  }

  // Zcode rides after Kimi, same scale again.
  function zcodeLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].zcode || 0) : 0, root.zcodeRef)
  }

  // Google Antigravity rides after Zcode on the same token scale.
  function agyLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].agy || 0) : 0, root.agyRef)
  }

  // OpenCode Go on the same token scale.
  function opencodeLevel(i) {
    var b = root.buckets
    if (!b || !b.length) return 0
    var idx = b.length - root.cellCount + i
    return root.norm(idx >= 0 && idx < b.length ? Number(b[idx].opencode || 0) : 0, root.opencodeRef)
  }

  // Local is already a percentage, so it needs no reference peak, but it does
  // need the same gamma, or a 40% GPU would read cooler than a small token blip
  // sitting right next to it.
  function localLevel(i) {
    var h = svc ? svc.localHistory : []
    if (!h || !h.length) return 0
    var v = i < h.length ? Number(h[i] || 0) : 0
    if (!(v > 0)) return 0
    return Math.min(1, Math.pow(v / 100, 0.55))
  }

  function compact(n) {
    var v = Number(n) || 0
    if (v >= 1e9) return (v / 1e9).toFixed(1) + "B"
    if (v >= 1e6) return (v / 1e6).toFixed(1) + "M"
    if (v >= 1e3) return (v / 1e3).toFixed(0) + "k"
    return String(Math.round(v))
  }

  // An acknowledged warning reopens if the situation gets worse.
  //   1 over pace   2 way over (1.5x)   3 almost out or 2.5x   4 limit hit
  function paceStage(ratio, percent) {
    var r = Number(ratio), p = Number(percent)
    // Within 5% of an even spend is on pace everywhere: the panel already
    // refused to print a multiplier there while the badge said "1.0x OVER".
    // Acknowledging an almost-full warning must not hide an actual limit.
    if (p >= 1) return 4
    if (p >= 0.995) return 3
    if (!(r > 1.05)) return 0
    if (r > 2.5) return 3
    if (r > 1.5) return 2
    return 1
  }

  // What has been clicked away: { key: { resets, stage } }. Kept on disk so a
  // shell restart does not re-open a warning Fred already answered.
  property var paceAck: ({})
  readonly property string paceAckPath: (Quickshell.env("XDG_STATE_HOME")
    || Quickshell.env("HOME") + "/.local/state") + "/omarchy/burnbar/pace-ack.json"

  FileView {
    id: paceAckFile
    path: root.paceAckPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        var parsed = JSON.parse(text())
        root.paceAck = (parsed && typeof parsed === "object") ? parsed : ({})
      } catch (e) { root.paceAck = ({}) }
    }
    onLoadFailed: root.paceAck = ({})
  }

  // Clicking the strip answers the warning it is showing: it fades, and stays
  // gone until this window reaches a WORSE stage or its window rolls over.
  function acknowledgePace() {
    var w = root.worstPace
    if (!w || w.stage <= 0 || w.key === "") return
    var next = {}
    for (var k in root.paceAck) next[k] = root.paceAck[k]
    next[w.key] = { resets: w.resets, stage: w.stage }
    root.paceAck = next
    try { paceAckFile.setText(JSON.stringify(next)) } catch (e) { /* a warning is not worth a crash */ }
  }

  // Pick the soonest actionable daily stop-clock (within 12h, before reset,
  // not already spent/over) so the strip can show "PAUSE BY 4:40P" before today's
  // share runs out. Pure, so it is tested.
  function stopClockChip(rows, nowMs, clockFn, warnColor) {
    var now = Number(nowMs) || Date.now()
    var best = null
    for (var i = 0; i < rows.length; i++) {
      var r = rows[i]
      if (!r || !r.pace || r.ack) continue
      if (r.live && (r.live.spent || r.live.low || r.live.over || r.live.leftMs < 86400000)) continue
      var stopAt = Number(r.pace.stopAtMs) || 0
      var resets = Number(r.pace.resetsMs) || 0
      if (!(stopAt > now && stopAt - now <= 12 * 3600000)) continue
      if (resets > 0 && stopAt >= resets) continue
      if (!best || stopAt < best.stopAt) {
        best = { id: r.id, label: r.label, stopAt: stopAt, resets: resets }
      }
    }
    if (!best) return null
    var stamp = clockFn(best.stopAt)
    var prefix = best.id === "agy" ? "AGY" : best.id === "opencode" ? "GO" : best.label
    return {
      text: prefix + " PAUSE BY " + stamp,
      short: "PAUSE " + stamp,
      third: "SLOW DOWN",
      mult: "SLOW",
      stage: 1,
      key: best.id + "|stop",
      resets: best.resets,
      color: warnColor,
      stopClock: true,
      advice: (best.stopAt - now) > 3600000,
    }
  }

  // Shared Ollama box readiness for offload hints: online, at least one model
  // warm, nothing in flight, and GPU not already heavily loaded. Pure.
  function hexOffloadInfo(online, loaded, all, gpu) {
    if (online !== true || !Array.isArray(loaded) || loaded.length === 0)
      return { ready: false, model: "", vramGb: 0 }
    if (all && Number(all.inflight || 0) > 0)
      return { ready: false, model: "", vramGb: 0 }
    if (gpu && gpu.busyPct !== undefined && Number(gpu.busyPct) >= 60)
      return { ready: false, model: "", vramGb: 0 }
    var first = loaded[0]
    var name = first && first.name ? String(first.name) : ""
    return { ready: name !== "", model: name, vramGb: first ? Number(first.vramGb || 0) : 0 }
  }
  readonly property var hexOffload: hexOffloadInfo(
    svc ? svc.hexBoxOnline : false,
    svc ? svc.hexBoxLoaded : [],
    svc ? svc.hexAll : ({}),
    svc ? svc.hexGpu : ({}))

  // Detect frequent model evictions on the shared Ollama box and name the
  // longest-warm anchor model that a new load would evict. Pure.
  function hexThrashInfo(swaps, warmMs, windowMinutes) {
    var s = Math.max(0, Number(swaps) || 0)
    var hrs = Math.max(1, Math.round((Number(windowMinutes) || 300) / 60))
    var threshold = Math.max(6, hrs)
    var bestId = "", bestMs = 0
    if (warmMs && typeof warmMs === "object") {
      for (var k in warmMs) {
        var v = Number(warmMs[k] || 0)
        if (v > bestMs) { bestMs = v; bestId = String(k) }
      }
    }
    return { thrashing: s >= threshold, swaps: s, threshold: threshold, anchorId: bestId, anchorMs: bestMs }
  }
  readonly property var hexThrash: hexThrashInfo(
    svc ? svc.hexSwaps : 0,
    svc ? svc.hexWarmMs : ({}),
    svc ? svc.windowMinutes : 300)

  // The worst window on this machine, when one is past its even-spend pace.
  // Empty when everything is on track, which is the point: the chip below only
  // exists while it has something to say.
  readonly property var worstPace: {
    var none = { text: "", short: "", third: "", mult: "", color: urgent, ratio: 0, stage: 0, key: "", resets: 0 }
    if (!svc || root.broken) return none
    void svc.limitsTick   // the rest time counts down even when no new sample lands
    var now = Date.now()
    var rows = [["CLAUDE", svc.claudeWeeklyPace, "claude|weekly", Math.min(1, svc.claudeWeekly)],
                ["CODEX", svc.codexWeeklyPace, "codex|weekly", Math.min(1, svc.codexWeekly)],
                ["GROK", svc.grokWeeklyPace, "grok|weekly", Math.min(1, svc.grokWeekly)],
                ["KIMI", svc.kimiMonthlyPace, "kimi|monthly", svc.kimiMonthly],
                ["ANTIGRAVITY", svc.agyQuotaPace, "agy|quota", Math.min(1, svc.agyQuota)],
                ["OPENCODE GO", svc.opencodeWeeklyPace, "opencode|weekly", Math.min(1, svc.opencodeWeekly)]]
    var best = none
    var stopCandidates = []
    for (var i = 0; i < rows.length; i++) {
      var pace = rows[i][1]
      if (!pace) continue
      // A lane the user unticked has no card and no cells, so it gets no badge
      // either: with Codex hidden the strip still said "SPENT" about Codex.
      var key = rows[i][2]
      var id = key.split("|")[0]
      if (!focusOk(id)) continue
      var live = liveFor(id, now)
      if (!live || snapshotOutrun(id)) continue
      var stopAck = root.paceAck ? root.paceAck[id + "|stop"] : null
      var stopResets = Number(pace.resetsMs) || 0
      stopCandidates.push({
        id: id, label: rows[i][0], pace: pace, live: live,
        ack: !!(stopAck && Number(stopAck.stage) >= 1 && Number(stopAck.resets) === stopResets),
      })
      var r = Number(live.ratio)
      if (!live.over && !live.spent && !live.low && !live.dryAt) continue
      // At the reset instant there is no meaningful ratio yet.
      var stage = live.over && !live.spent && !live.low && !(r >= 0) ? 1 : paceStage(r, rows[i][3])
      if (live.dryAt && stage === 0) stage = 1
      if (!(stage > 0)) continue
      if (!(stage > best.stage || (stage === best.stage && r > best.ratio))) continue
      // The window instance, not a moving target: backOnPaceAt shifts with every
      // percentage change and would re-open a warning that was already answered.
      var resets = Number(pace.resetsMs) || 0
      // Answered already, and nothing has got worse since: stay quiet.
      var seen = root.paceAck ? root.paceAck[key] : null
      if (seen && Number(seen.stage) >= stage && Number(seen.resets) === resets) continue
      // A pace warning is advisory. Only an exhausted window has to reset.
      var word = live.spent ? "LIMIT HIT" : live.low ? "ALMOST OUT" : "SLOW DOWN"
      var action = live.spent ? "WAIT" : live.low ? "LOW" : "SLOW"
      best = { text: rows[i][0] + "  " + word,
               short: word, third: action, mult: action,
               stage: stage, key: key, resets: resets, forecast: !!(live.dryAt && !live.over && !live.low),
               color: stage >= 2 || r > 1.5 ? urgent : Qt.lighter(urgent, 1.35), ratio: r }
    }
    // A hot 5-hour window on any visible plan outranks a week that is merely
    // over pace, not one that is spent or way over (sessionOutranks). Answered
    // the same way, keyed to its own reset so the next 5-hour window starts
    // unanswered.
    var heat = worstSessionHeat
    if (sessionOutranks(best.stage, heat)) {
      var sid = heat.agent || "claude"
      var sname = sid === "agy" ? "AGY" : sid === "opencode" ? "GO" : subName(sid).toUpperCase()
      var sw = sessionChipWords(heat, now, sname)
      return { text: sw.text, short: sw.short, third: sw.third, mult: sw.mult,
               stage: heat.stage, key: sid + "|session", resets: heat.resetsMs,
               color: urgent, session: true, sessionAgent: sid }
    }
    if (best.stage === 0 || best.forecast) {
      var stopChip = stopClockChip(stopCandidates, now, function(ms) {
        return Qt.formatDateTime(new Date(ms), "h:mm AP").replace(" AM", "A").replace(" PM", "P")
      }, gaugeWarn)
      if (stopChip) return stopChip
    }
    return best
  }

  function gaugeColor(percent) {
    if (percent >= 0.9) return urgent
    if (percent >= 0.75) return gaugeWarn
    return gaugeGood
  }

  // ── guidance ───────────────────────────────────────────────────────────────
  // Fred, 2026-09-20: "We dont want data, we want guidance to the user about
  // what to do AND the data." Three questions, answered in plain words:
  //   · am I ahead, and by how much?   (banked: shown only when ahead)
  //   · if I am behind, when can I come back?   (a countdown, never a ratio)
  //   · with more than one subscription, which one should I reach for next?
  // Budget means an even spend across the window, so everything here falls out
  // of two numbers: how much of the plan is used, and how much of the clock.

  // Where one window stands RIGHT NOW. The collector's percentage only moves
  // when a provider reports, but the clock never stops: a subscription left
  // alone gets further ahead every second, so elapsed is worked out from the
  // reset and the present, not read from the last collector run. Pure.
  function paceLive(percent, resetsMs, windowMs, nowMs, wallNowMs, dryAtMs) {
    var p = Number(percent), reset = Number(resetsMs), span = Number(windowMs), now = Number(nowMs)
    var wall = wallNowMs === undefined ? now : Number(wallNowMs)
    if (typeof percent !== "number" || !isFinite(p) || !isFinite(reset) || reset > 8640000000000000 || !isFinite(span)
        || !(p >= 0) || !(reset > 0) || !(span > 0) || !(now > 0) || !(wall > 0) || now >= reset || wall >= reset) return null
    p = Math.min(1, p)
    // Usage can be an older sample. The schedule still advances to wall time.
    // Never restart a past catch-up timer from the current moment.
    var left = reset - wall
    var e = Math.max(0, Math.min(1, 1 - left / span))
    var out = { used: p, elapsed: e, leftMs: left, windowMs: span, resetsMs: reset,
                ratio: e > 0 ? p / e : -1,
                daily: (1 - p) * Math.min(1, 86400000 / left),
                banked: 0, bankedMs: 0, behind: 0, over: false, comeBackAt: 0, comeBackMs: 0,
                dryAt: p < 1 && dryAtMs > wall && dryAtMs < reset ? Number(dryAtMs) : 0,
                room: 0, low: p >= 0.995 && p < 1, spent: p >= 1 }
    if (out.spent) {
      // Only the provider reset restores an exhausted quota.
      out.behind = Math.max(0, p - e)
      out.over = true
      out.comeBackAt = reset
      out.comeBackMs = Math.max(0, reset - wall)
    } else if (e > p) {
      // The share of the plan an even spend would have used by now and did not.
      // Do not earn new credit for an interval with unmeasured activity.
      out.banked = Math.max(0, Math.min(e, 1 - (reset - now) / span) - p)
      out.bankedMs = out.banked * span
    } else if (p > e) {
      out.behind = p - e
      // "Over" is the same judgement the verdict pill makes: more than 5% past
      // an even spend, and by at least a whole percent of the plan. Inside that
      // grace a sub is on pace, not told to go away.
      out.over = out.behind > 0.01 + 1e-12 && p > e * 1.05 + 1e-12
      out.comeBackAt = Math.min(reset, Math.round(reset - span * (1 - p)))
      out.comeBackMs = Math.max(0, out.comeBackAt - wall)
    }
    // What is left of the plan over what is left of the clock. 1 is exactly on
    // pace, 2 means the rest of the window can take twice an even spend. The
    // same figure for a week and for a month, so they can be compared, and it
    // climbs on its own as a reset nears with budget unspent.
    out.room = e < 1 ? (1 - p) / (1 - e) : 0
    return out
  }

  // ── pace flames ───────────────────────────────────────────────────────────
  // Same thresholds as the card. The flame never gets a second tolerance.
  function paceFlameState(live) {
    if (!live) return "unknown"
    if (live.spent || live.low || live.dryAt || live.over) return "fire"
    return live.banked >= 0.01 ? "cold" : "steady"
  }

  // One flame per state, hot to cold, each as big as the hardest burn it holds.
  // rows: [{ id, state, burn }]. pulseId names the subscription whose flame
  // breathes (Claude while its 5-hour window bites), "" for none. Pure.
  function flameGroups(rows, pulseId) {
    var order = ["fire", "steady", "cold", "unknown"], by = {}, out = []
    for (var i = 0; i < rows.length; i++) {
      var r = rows[i]
      if (!by[r.state]) by[r.state] = { state: r.state, burn: 0, ids: [], pulse: false }
      var g = by[r.state]
      g.burn = Math.max(g.burn, Math.max(0, Math.min(1, Number(r.burn) || 0)))
      g.ids.push(r.id)
      if (pulseId !== "" && r.id === pulseId) g.pulse = true
    }
    for (var k = 0; k < order.length; k++) if (by[order[k]]) out.push(by[order[k]])
    return out
  }

  // How hard a subscription is burning right now, 0..1. The newest heat cell
  // alone empties at every bucket boundary, which shrank a busy flame to an
  // ember on the half hour, so the cell before it fades out across the current
  // bucket instead. intoBucket is how far through the current bucket we are,
  // 0..1. Pure.
  function burnNow(current, previous, intoBucket) {
    var v = intoBucket === null || intoBucket === "" ? NaN : Number(intoBucket)
    var f = isFinite(v) ? Math.max(0, Math.min(1, v)) : 1
    return Math.max(Number(current) || 0, (Number(previous) || 0) * (1 - f))
  }

  // The newest and the one-before heat cells for a lane, in that lane's own
  // order: mirrored lanes beside the "now" divider run newest-first, others newest-last.
  function laneBurn(id, nowMs) {
    var n = root.cellCount
    var b = root.buckets
    var mins = svc ? Number(svc.bucketMinutes) || 0 : 0
    var start = b && b.length ? Number(b[b.length - 1].t) || 0 : 0
    var into = mins > 0 && start > 0 ? (Number(nowMs) - start) / (mins * 60000) : 1
    if (id === "codex" && root.codexMirrored) return burnNow(codexLevel(0), codexLevel(1), into)
    if (id === "grok" && root.grokAsRight) return burnNow(grokLevel(0), grokLevel(1), into)
    var level = id === "claude" ? claudeLevel : id === "codex" ? codexLevel : id === "grok" ? grokLevel
      : id === "kimi" ? kimiLevel : id === "zcode" ? zcodeLevel : id === "agy" ? agyLevel : id === "opencode" ? opencodeLevel : null
    return level ? burnNow(level(n - 1), level(n - 2), into) : 0
  }

  readonly property var flameRows: {
    if (!root.flames) return []
    void (svc ? svc.limitsTick : 0)
    void root.buckets
    var now = Date.now(), rows = []
    for (var i = 0; i < visibleSubs.length; i++) {
      var id = visibleSubs[i]
      rows.push({ id: id, state: snapshotOutrun(id) ? "unknown" : paceFlameState(liveFor(id, now)), burn: laneBurn(id, now) })
    }
    return rows
  }

  // What the bar draws: the groups, or one flame saying there is nothing to
  // judge yet (waiting), the collector failed (fault), or no subscription has
  // been seen at all (unknown).
  readonly property var flameItems: {
    var one = function (s) { return [{ state: s, burn: 0, ids: [], pulse: false }] }
    if (!svc) return one("waiting")
    if (broken) return one("fault")
    if (!ready) return one("waiting")
    var groups = flameGroups(flameRows, sessionClaimsPulse ? (stripChip.sessionAgent || "claude") : "")
    return groups.length > 0 ? groups : one("unknown")
  }
  // The flame is drawn in 14 units, the bar's icon size at the default scale.
  readonly property real flameUnit: Style.font.icon / 14
  readonly property real flameSlotWidth: (flameItems.length > 1 ? 10 + 9.5 * (flameItems.length - 1) : 14) * flameUnit
    + Style.spaceReal(8)

  // The theme's own red, blue and green, ranked by how far they stand out from
  // the bar: on fire the most, because a plan in debt can stop the work; gone
  // cold in the middle; a steady burn faded, because on pace needs nothing from
  // you. Ranking by contrast rather than hue is what keeps them apart in a
  // theme whose blue and green nearly match (Osaka Jade's are 15° apart).
  function relLum(c) {
    function lin(v) { return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
  }
  function contrastOn(c, ground) {
    var a = relLum(c), b = relLum(ground)
    return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
  }
  // Mixed toward the bar until it stands out no more than `target`, never past 70%.
  function fadeTo(c, ground, target) {
    for (var t = 0; t <= 0.7; t += 0.05) {
      var out = mix(c, ground, t)
      if (contrastOn(out, ground) <= target) return out
    }
    return mix(c, ground, 0.7)
  }
  // Pick the first theme colour that meets a minimum contrast floor against
  // the bar background, so a dark theme's muted ANSI blue never drags cold
  // and steady flames down into invisibility.
  function pickReadable(keys, fallback, ground, minContrast) {
    if (!themeColors) return Qt.color(fallback)
    var best = null, bestC = -1
    for (var i = 0; i < keys.length; i++) {
      var raw = themePalette[keys[i]]
      if (!raw) continue
      var c = Qt.color(raw)
      var cr = contrastOn(c, ground)
      if (cr >= minContrast) return c
      if (cr > bestC) { bestC = cr; best = c }
    }
    return best !== null ? best : Qt.color(fallback)
  }
  readonly property color flameGround: themeColors && themePalette["background"] ? themePalette["background"] : "#16181d"
  readonly property color flameInk: themeColors && themePalette["foreground"] ? themePalette["foreground"] : "#c8c8c8"
  readonly property color flameRedBase: pickReadable(["red", "bright_red"], "#ff5a4a", flameGround, 3.5)
  readonly property color flameBlueBase: pickReadable(["blue", "bright_blue", "cyan", "bright_cyan"], "#4aa8ff", flameGround, 3.5)
  readonly property color flameGreenBase: pickReadable(["green", "bright_green"], "#47d16c", flameGround, 3.5)
  readonly property color flameFire: flameRedBase
  readonly property color flameCold: fadeTo(flameBlueBase, flameGround, Math.max(3.6, contrastOn(flameFire, flameGround) * 0.8))
  readonly property color flameSteady: fadeTo(mix(flameGreenBase, flameGround, 0.15), flameGround,
    Math.max(3.2, contrastOn(flameCold, flameGround) * 0.72))
  readonly property color flameUnknown: mix(flameInk, flameGround, 0.28)

  // Which subscription to reach for next. rows: [{ id, live, fresh, blocked }]
  // where live is paceLive(), fresh says the figure can be vouched for, and
  // blocked says a short session window is full. Pure, so it is tested.
  //   · one subscription: nothing to choose between, so nothing is said.
  //   · only a sub that is AHEAD is ever suggested; the most room wins, which
  //     turns into earliest-deadline-first as a reset nears with budget unspent.
  //   · the last answer sticks until another beats it clearly, so the advice
  //     does not flap between two near-equal subs on every refresh.
  function guidePick(rows, previousId) {
    var MIN_BANK = 0.02, STICK = 1.15
    // "Use it or lose it" is about the calendar, not the window: 15% of a month
    // is four and a half days, and crying wolf that early gets the chip ignored.
    var LOSE_IT_MS = 72 * 3600000, LOSE_IT_SHARE = 0.15, LOSE_IT_LEFT = 0.10
    var out = { count: 0, readable: 0, blocked: 0, risk: "", pick: "", next: "", urgent: false, room: 0, rest: [], ahead: 0 }
    var list = rows || []
    var ok = [], i
    for (i = 0; i < list.length; i++) {
      var r = list[i]
      if (!r || !r.id) continue
      out.count++
      if (!r.live || !r.fresh) continue
      out.readable++
      if (r.blocked) out.blocked++
      // A plan can be ahead overall but running out at its recent rate.
      if (!r.blocked && (r.live.dryAt || r.live.low) && !out.risk) out.risk = r.id
      if (r.live.spent || (r.live.over && !r.live.low && !r.live.dryAt && !r.blocked))
        out.rest.push({ id: r.id, comeBackAt: r.live.comeBackAt, spent: r.live.spent, behind: r.live.behind })
      // A snapshot may have been outrun by use nobody measured, so it has to
      // be further ahead before it is worth acting on. And the sub already
      // being suggested keeps the job down to half the bar, so advice does not
      // blink on and off around the threshold.
      var need = r.minBank > 0 ? r.minBank : MIN_BANK
      if (r.id === previousId) need = need * 0.5
      if (r.live.spent || r.live.low || r.live.dryAt || r.blocked || !(r.live.banked >= need)) continue
      if (r.hourSafe === false) continue
      ok.push(r)
    }
    out.ahead = ok.length
    out.rest.sort(function(a, b) { return a.comeBackAt - b.comeBackAt })
    if (out.count < 2 || ok.length === 0) return out
    ok.sort(function(a, b) {
      if (!!a.snapshot !== !!b.snapshot) return a.snapshot ? 1 : -1
      if (b.live.room !== a.live.room) return b.live.room - a.live.room
      if (b.live.banked !== a.live.banked) return b.live.banked - a.live.banked
      return a.live.leftMs - b.live.leftMs
    })
    if (previousId && previousId !== ok[0].id) {
      for (i = 1; i < ok.length; i++) {
        if (ok[i].id !== previousId) continue
        // The challenger has to be clearly better, not better by a rounding.
        if (!!ok[0].snapshot === !!ok[i].snapshot && ok[0].live.room < ok[i].live.room * STICK) ok.unshift(ok.splice(i, 1)[0])
        break
      }
    }
    out.pick = ok[0].id
    out.room = ok[0].live.room
    out.urgent = ok[0].live.windowMs >= 24 * 3600000
      && ok[0].live.leftMs <= Math.min(LOSE_IT_MS, ok[0].live.windowMs * LOSE_IT_SHARE)
      && (1 - ok[0].live.used) >= LOSE_IT_LEFT
    out.next = ok.length > 1 ? ok[1].id : ""
    return out
  }

  // A running clock for the card: "3d 09:12:45", "7:13:22", "13:22". Banked time
  // climbs one second per second while a sub is left alone and a come-back time
  // counts down, and seeing it move is the point. Pure.
  function clockSpan(ms) {
    var total = Math.max(0, Math.floor(Number(ms) / 1000))
    if (!(total >= 0)) return "0:00"
    var d = Math.floor(total / 86400), h = Math.floor((total % 86400) / 3600)
    var m = Math.floor((total % 3600) / 60), sec = total % 60
    var two = function(n) { return (n < 10 ? "0" : "") + n }
    if (d > 0) return d + "d " + two(h) + ":" + two(m) + ":" + two(sec)
    if (h > 0) return h + ":" + two(m) + ":" + two(sec)
    return m + ":" + two(sec)
  }
  // The largest unit only, for the chip on the bar: "7H", "2D", "45M". Pure.
  function spanShort(ms) {
    var mins = Math.max(1, Math.round(Number(ms) / 60000))
    if (!(mins >= 1)) return "1M"
    if (mins >= 1440) return Math.round(mins / 1440) + "D"
    if (mins >= 60) return Math.round(mins / 60) + "H"
    return mins + "M"
  }

  // "3d 10h", "6h 40m", "45m": a span a person can plan around. Two units at
  // most, because "3d 10h 22m" is a stopwatch, not advice. Pure.
  function spanWords(ms) {
    var mins = Math.max(0, Math.round(Number(ms) / 60000))
    if (!(mins >= 1)) return "under a minute"
    var d = Math.floor(mins / 1440), h = Math.floor((mins % 1440) / 60), m = mins % 60
    if (d > 0) return h > 0 ? d + "d " + h + "h" : d + "d"
    if (h > 0) return m > 0 ? h + "h " + m + "m" : h + "h"
    return m + "m"
  }

  // The collector rounds the window identifier. Prefer the provider's exact
  // reset for clocks and calculations, even in the last minute.
  function resetTime(limit) {
    if (!limit) return 0
    var t = Date.parse(String(limit.resetsAt || ""))
    if (!isFinite(t)) t = Number(limit.pace && limit.pace.resetsMs)
    return t > 0 && t <= 8640000000000000 ? t : 0
  }

  function calendarTime(ms, now) {
    // The same weekday can occur twice within a quota window.
    return Qt.formatDateTime(new Date(ms), ms - now >= 6 * 86400000 ? "MMM d h:mm AP" : "ddd h:mm AP")
  }

  function resetText(ms, now, compact) {
    if (!(ms > 0)) return "Reset time unknown"
    if (ms <= now) return "Waiting for usage after reset"
    var left = ms - now
    return "Resets " + calendarTime(ms, now)
      + (compact ? "" : " (in " + (left < 60000 ? "<1m" : spanWords(left)) + ")")
  }

  // The target is a share of the full quota. Round down so following the
  // displayed rate for the entire remaining window can't overspend it.
  function targetText(live, compact) {
    if (!live || live.spent || live.leftMs < 3600000) return ""
    var daily = live.leftMs >= 86400000
    var pct = 100 * (daily ? live.daily : (1 - live.used) * 3600000 / live.leftMs)
    var scale = pct < 0.1 ? 100 : 10
    var value = Math.floor(pct * scale + 1e-9) / scale
    return (value > 0 ? String(value) : "<0.01") + "%"
      + (compact ? (daily ? "/day" : "/hour") : (daily ? " per day" : " per hour"))
  }

  // This is one schedule, shared by the tooltip and the panel. A break
  // catches up with the elapsed share. It never replenishes the quota.
  function usageAdvice(live, now, compact) {
    if (!live) return ""
    if (live.spent) return compact ? "Switch plans or wait\nfor the reset." : "Switch plans or wait for the reset."
    var target = targetText(live, false)
    var action = target ? (target[0] === "<" ? "Stay below " + target.slice(1)
      : (live.dryAt ? "Slow to " : "Use up to ") + target) + "."
      : live.leftMs < 60000 ? "Reset in under a minute." : "Stretch what's left over " + spanWords(live.leftMs) + "."
    if (live.dryAt) return action + "\n" + (compact ? "Out ~" : "At this rate, out by ") + calendarTime(live.dryAt, now) + "."
    if (live.low) return action + "\nSave big tasks for later."
    if (live.over) return action + "\nOr pause for " + spanWords(live.comeBackMs) + (compact ? "." : " to catch up.")
    return action
  }

  function subName(id) {
    return id === "claude" ? "Claude" : id === "codex" ? "Codex" : id === "grok" ? "Grok" : id === "kimi" ? "Kimi" : id === "zcode" ? "Zcode" : id === "agy" ? "Antigravity" : id === "opencode" ? "OpenCode Go" : ""
  }
  function subColor(id) {
    return id === "claude" ? claudeHot : id === "codex" ? codexHot : id === "grok" ? grokHot : id === "kimi" ? kimiHot : id === "zcode" ? zcodeHot : id === "agy" ? agyHot : id === "opencode" ? opencodeHot : kimiHot
  }
  function subLimits(id) {
    if (!svc) return []
    return (id === "claude" ? svc.claudeLimits : id === "codex" ? svc.codexLimits
      : id === "grok" ? svc.grokLimits : id === "kimi" ? svc.kimiLimits
      : id === "agy" ? svc.agyLimits : id === "opencode" ? svc.opencodeLimits : []) || []
  }
  function subMeta(id) {
    if (!svc) return { measuredAt: 0, live: true, lastAt: 0, present: false }
    return id === "claude" ? { measuredAt: svc.claudeLimitsMeasuredAt, live: svc.claudeLimitsLive, lastAt: svc.claudeLastAt, present: svc.claudePresent }
      : id === "codex" ? { measuredAt: svc.codexLimitsMeasuredAt, live: svc.codexLimitsLive, lastAt: svc.codexLastAt, present: svc.codexPresent }
      : id === "grok" ? { measuredAt: svc.grokLimitsMeasuredAt, live: svc.grokLimitsLive, lastAt: svc.grokLastAt, present: svc.grokPresent }
      : id === "kimi" ? { measuredAt: svc.kimiLimitsMeasuredAt, live: svc.kimiLimitsLive, lastAt: svc.kimiLastAt, present: svc.kimiPresent }
      : id === "zcode" ? { measuredAt: svc.zcodeLimitsMeasuredAt, live: svc.zcodeLimitsLive, lastAt: svc.zcodeLastAt, present: svc.zcodePresent }
      : id === "agy" ? { measuredAt: svc.agyLimitsMeasuredAt, live: svc.agyLimitsLive, lastAt: svc.agyLastAt, present: svc.agyPresent }
      : id === "opencode" ? { measuredAt: svc.opencodeLimitsMeasuredAt, live: svc.opencodeLimitsLive, lastAt: svc.opencodeLastAt, present: svc.opencodePresent }
      : { measuredAt: 0, live: true, lastAt: 0, present: false }
  }
  function isSessionLabel(label) { return /session|5-hour/i.test(String(label || "")) }

  // The window a subscription is judged by: the weekly one where there is one,
  // otherwise the monthly pool, otherwise the first that is not a short session
  // window. Google AI Ultra exposes only a 5-hour session window, so agy falls
  // back to it when no longer window exists.
  function primaryLimit(id) {
    var rows = subLimits(id), i
    // Match the service gauge when a weekly row rolls over before the session.
    if (id === "agy" && svc && svc.agyWeekly < 0) {
      for (i = 0; i < rows.length; i++)
        if (isSessionLabel(rows[i].label) && limitUsable(id, rows[i])) return rows[i]
    }
    for (i = 0; i < rows.length; i++)
      if (/^weekly/i.test(String(rows[i].label || ""))) return rows[i]
    for (i = 0; i < rows.length; i++)
      if (/monthly \(total\)/i.test(String(rows[i].label || ""))) return rows[i]
    for (i = 0; i < rows.length; i++)
      if (!isSessionLabel(rows[i].label)) return rows[i]
    if (id === "agy" && rows.length > 0) return rows[0]
    return null
  }
  // Can this figure be stood behind at all? Same withholding rules as the
  // gauges: a stale record, a rolled-over window or an unreadable percentage
  // has no pace, and so no advice.
  function limitUsable(id, limit) {
    if (!svc || !limit) return false
    var meta = subMeta(id)
    if (svc.limitsStale(meta.measuredAt, meta.live)) return false
    if (svc.limitExpired(limit)) return false
    return typeof limit.percent === "number" && isFinite(limit.percent) && limit.percent >= 0
  }
  // A snapshot (Grok logs its credits only when Grok starts) cannot be
  // re-measured, so it is never treated as exact: it needs five times the margin
  // before it is suggested, and the advice says when it was taken. If Grok has
  // been used since, the percentage can only have gone up by an amount nobody
  // measured, and the words say that too. lastWriteAt sees use that is older
  // than the history window, which lastAt cannot.
  function isSnapshot(id) { return subMeta(id).live === false }
  function snapshotOutrun(id) {
    var meta = subMeta(id)
    if (meta.live !== false) return false
    var seen = Math.max(Number(meta.lastAt) || 0, id === "grok" && svc ? Number(svc.grokLastWriteAt) || 0 : 0)
    return seen > Number(meta.measuredAt) + 600000
  }
  function asOfText(id) {
    if (!isSnapshot(id)) return ""
    var t = Number(subMeta(id).measuredAt) || 0
    if (!(t > 0)) return ""
    return "as of " + Qt.formatDateTime(new Date(t), "ddd h:mm AP") + (snapshotOutrun(id) ? ", used since" : "")
  }
  // A short session window that is nearly full blocks a sub right now even when
  // its week is wide open. The 5-hour rows are hidden by default; they still
  // count here, because sending someone into a wall is not guidance.
  function sessionBlock(id) {
    var rows = subLimits(id)
    for (var i = 0; i < rows.length; i++) {
      if (!isSessionLabel(rows[i].label) || !limitUsable(id, rows[i])) continue
      var full = Number(rows[i].percent)
      var rate = rows[i].pace ? Number(rows[i].pace.ratePerHour) : 0
      // Full, or filling fast enough to be full inside half an hour: sending
      // someone to a sub that locks them out in ten minutes is not guidance.
      if (full >= 0.9 || (rate > 0 && (1 - full) / rate < 0.5))
        return resetTime(rows[i]) || 1
    }
    return 0
  }

  // ── the 5-hour window, when it is the one that bites ───────────────────
  // Fred, 2026-09-20: "I really don't care about the 5hr window so make that
  // optional to TURN ON but not on by default." Fred, 2026-10-03, after it
  // nearly ran dry mid-work while the bar showed only the week: "Add the
  // 5-hour measurements ... about to bite me." Both are true: calm by
  // default, loud when the short window is the binding one. showSession still
  // means "always list it"; off now means "only when it is hot".
  function sessionLimit(id) {
    var rows = subLimits(id)
    for (var i = 0; i < rows.length; i++)
      if (isSessionLabel(rows[i].label) && limitUsable(id, rows[i])) return rows[i]
    return null
  }
  // Is the 5-hour window about to bite? session is the limit row (percent,
  // resetsAt, and the collector's pace block), weekLive is paceLive() for the
  // week or null, nowMs the moment the figure stands for. Hot only when the
  // window cannot last to its own reset:
  //   spent   the window is used up before its reset
  //   dry     the measured rate runs it dry before it resets (collector dryAt,
  //           which is only ever set when the projection crosses the ceiling
  //           inside the window)
  // How much is gone and how far over its even pace it is are not reasons on
  // their own: 70% with the clock on its side, or a pace the window can carry
  // to its reset, is not news. They feed the stage, so an answered warning
  // re-opens when it gets worse: dry 1, dry and over its own pace 2, spent 4.
  // A week that is already spent is the wall, so the 5-hour window says
  // nothing then. The pace is the same paceLive() the week uses. Pure, so it
  // is tested.
  function sessionHeat(session, weekLive, nowMs) {
    var calm = { hot: false, reason: "", stage: 0, used: -1, resetsMs: 0, dryAt: 0, spent: false }
    if (!session || !(Number(session.percent) >= 0)) return calm
    if (weekLive && weekLive.spent) return calm
    var pace = session.pace || {}
    var reset = resetTime(session)
    var now = Number(nowMs) || Date.now()
    var live = paceLive(session.percent, reset, Number(pace.windowMs) || 5 * 3600000, now, now, pace.dryAt)
    if (!live) return calm
    if (!live.spent && !live.low && !live.dryAt) return calm
    return { hot: true, reason: live.spent ? "spent" : live.dryAt ? "dry" : "low",
             stage: live.spent ? 4 : live.low ? 3 : live.over ? 2 : 1,
             used: live.used, resetsMs: reset,
             dryAt: live.dryAt, spent: live.spent }
  }
  // Which warning the strip carries when the week and the 5-hour window both
  // have one. A week that is spent or way over (stage 2 and up) is the wall
  // already, so it keeps the chip and the one pulse; the 5-hour window
  // outranks only a week that is merely over pace, or none, because it locks
  // Claude out in hours and that week in days. Pure, so it is tested.
  function sessionOutranks(weekStage, heat) {
    return !!(heat && heat.hot) && !(Number(weekStage) >= 2)
  }
  // The strip chip's words for a hot 5-hour window, counted down from nowMs,
  // the present. Every form names the 5-hour window, because "CLAUDE REST 2H"
  // already means the week. Once the dry moment has passed and the collector
  // has not re-measured yet, the window is running out now, not "in 1M". Pure.
  function sessionChipWords(heat, nowMs, agentLabel) {
    var now = Number(nowMs) || Date.now()
    if (!heat || !heat.hot || heat.resetsMs <= now) return { text: "", short: "", third: "", mult: "" }
    var outIn = heat.dryAt - now
    var prefix = String(agentLabel || "CLAUDE").toUpperCase()
    var until = heat.resetsMs - now < 60000 ? "<1M" : spanWords(heat.resetsMs - now).toUpperCase()
    var word = heat.reason === "spent" ? "RESETS IN " + until
      : outIn > 0 ? "OUT IN ~" + spanShort(outIn) : "ALMOST OUT"
    var brief = heat.reason === "spent" ? "RESET " + until
      : outIn > 0 ? "OUT ~" + spanShort(outIn) : "LOW"
    return { text: prefix + " 5-HOUR  " + word, short: "5H " + brief,
             third: "5H " + (heat.reason === "spent" ? "WAIT" : quotaShare(heat.used, false)),
             mult: "5H" }
  }
  // The Claude card's 5-hour row, longest first, so a narrow card can take the
  // longest that fits instead of eliding. The run-out time leads every form
  // and is never the part that goes: the reset's clock time is dropped first,
  // then the countdown loses its seconds, and last the reset itself. A spent
  // window has no run-out left to show. clock(ms) is the time of day, the
  // countdown runs from nowMs. Pure, so it is tested.
  function sessionRowWords(heat, nowMs, clock) {
    if (!heat || !heat.hot) return []
    var now = Number(nowMs) || Date.now()
    var left = heat.resetsMs - now
    if (left <= 0) return []
    var out = heat.dryAt > now ? "out ~" + clock(heat.dryAt) : ""
    var lead = out !== "" ? out + "  ·  " : ""
    var forms = [lead + "resets " + clock(heat.resetsMs) + "  ·  in " + clockSpan(left),
                 lead + "resets in " + clockSpan(left),
                 lead + "resets in " + spanWords(left)]
    if (out !== "") {
      forms.push(out + " · reset in " + spanWords(left))
      forms.push("out ~" + spanShort(heat.dryAt - now).toLowerCase() + " · reset in " + spanWords(left), out)
    } else {
      forms.splice(1, 0, "resets " + clock(heat.resetsMs))
    }
    return forms
  }
  // Rank multiple providers' hot 5-hour windows: spent (4) > dry+over (2) >
  // dry (1), then earliest dryAt / resetsMs. Pure, so it is tested.
  function pickWorstSessionHeat(candidates) {
    var calm = { hot: false, reason: "", stage: 0, used: -1, resetsMs: 0, dryAt: 0, spent: false, agent: "" }
    var best = calm
    for (var i = 0; i < candidates.length; i++) {
      var h = candidates[i]
      if (!h || !h.hot) continue
      if (!best.hot || h.stage > best.stage) { best = h; continue }
      if (h.stage === best.stage) {
        var hAt = h.dryAt > 0 ? h.dryAt : h.resetsMs
        var bAt = best.dryAt > 0 ? best.dryAt : best.resetsMs
        if (hAt > 0 && (bAt <= 0 || hAt < bAt)) best = h
      }
    }
    return best
  }
  function sessionHeatFor(id, nowMs) {
    var calm = { hot: false, reason: "", stage: 0, used: -1, resetsMs: 0, dryAt: 0, spent: false, agent: id }
    var s = sessionLimit(id)
    if (!s) return calm
    var now = Number(nowMs) || Date.now()
    var prim = primaryLimit(id)
    var sameAsPrimary = !!(prim && /session|5-hour/i.test(String(prim.label || "")))
    var h = sessionHeat(s, sameAsPrimary ? null : liveFor(id, now), now)
    h.agent = id
    return h
  }
  readonly property var claudeSessionHeat: {
    void (svc ? svc.limitsTick : 0)
    return sessionHeatFor("claude", Date.now())
  }
  readonly property var worstSessionHeat: {
    void (svc ? svc.limitsTick : 0)
    var now = Date.now(), ids = ["claude", "codex", "kimi", "agy", "grok", "opencode"], out = []
    for (var i = 0; i < ids.length; i++) {
      var id = ids[i]
      if (!subMeta(id).present || !focusOk(id)) continue
      var h = sessionHeatFor(id, now)
      if (!h.hot) continue
      var seen = root.paceAck ? root.paceAck[id + "|session"] : null
      if (seen && Number(seen.stage) >= h.stage && Number(seen.resets) === h.resetsMs) continue
      out.push(h)
    }
    return pickWorstSessionHeat(out)
  }
  function subBurning(id) {
    if (!svc) return false
    return (id === "claude" ? svc.claudeTrailing5 : id === "codex" ? svc.codexTrailing5
      : id === "grok" ? svc.grokTrailing5 : id === "kimi" ? svc.kimiTrailing5
      : id === "zcode" ? svc.zcodeTrailing5 : id === "agy" ? svc.agyTrailing5 : id === "opencode" ? svc.opencodeTrailing5 : 0) > 0
  }
  // The moment a percentage is true FOR. A provider's figure only moves when it
  // is re-measured, so running the clock past that moment while tokens are
  // leaving would let "banked" climb between probes and then jump back down.
  //   · resting: the present. Nothing is being spent, the figure still holds,
  //     and banked time really does grow a second every second.
  //   · burning: only credit earned at the last measurement is safe to bank.
  //     The reset and even-pace clocks keep running.
  //   · a snapshot that has been used since: the snapshot's own moment, which
  //     is exactly what "as of Sat 9:20 PM" claims.
  function standingAt(id, nowMs) {
    var now = Number(nowMs) || Date.now()
    var measured = Number(subMeta(id).measuredAt) || 0
    if (measured > 0 && measured < now && (subBurning(id) || snapshotOutrun(id))) return measured
    return now
  }
  function liveFor(id, nowMs) {
    var limit = primaryLimit(id)
    if (!limitUsable(id, limit) || !limit.pace) return null
    var wall = Number(nowMs) || Date.now()
    return paceLive(limit.percent, resetTime(limit), limit.pace.windowMs, standingAt(id, wall), wall, limit.pace.dryAt)
  }
  function windowWord(limit) {
    var label = String((limit && limit.label) || "")
    return /week/i.test(label) ? "week" : /month/i.test(label) ? "month" : /session|5-hour/i.test(label) ? "session" : "window"
  }

  // The advice itself. Local is never a candidate: it is not a subscription,
  // and this is about where you stand on your plans, not where work should run.
  // Hidden lanes are left out too: a sub the user unticked is one they do not
  // want to hear about.
  property var guidance: ({ count: 0, pick: "", next: "", urgent: false, room: 0, rest: [], ahead: 0 })
  function hourSafe(limit, now) {
    if (!limit) return true
    var rate = Number((limit.pace || {}).ratePerHour)
    var hours = Math.min(1, (resetTime(limit) - now) / 3600000)
    return hours > 0 && !(rate > 0 && limit.percent + rate * hours >= 1)
  }

  function readingLabel(id, now) {
    if (!svc) return "Waiting"
    if (svc.delayed && svc.delayed.indexOf(id) >= 0) return "Delayed"
    var meta = subMeta(id), at = Number(meta.measuredAt)
    if (!(at > 0)) return "No reading"
    var age = Math.max(0, Math.floor((now - at) / 60000))
    var source = svc.limitsStale(at, meta.live) ? "Stale" : snapshotOutrun(id) ? "Used since"
      : svc.peerSync && svc.peerSync.used.indexOf(id) >= 0 ? "Synced" : meta.live ? "Live" : "Snapshot"
    return source + " · " + (age < 1 ? "just now" : age < 60 ? age + "m ago"
      : age < 1440 ? Math.floor(age / 60) + "h ago" : Math.floor(age / 1440) + "d ago")
  }

  function refreshGuidance() {
    var ids = ["claude", "codex", "grok", "kimi", "agy", "opencode"], rows = [], now = Date.now()
    for (var i = 0; i < ids.length; i++) {
      var id = ids[i]
      if (!subMeta(id).present || !focusOk(id)) continue
      // Once activity overtakes the snapshot, its remaining allowance is unknown.
      var safe = hourSafe(primaryLimit(id), now) && hourSafe(sessionLimit(id), now)
      rows.push({ id: id, live: liveFor(id, now), fresh: !snapshotOutrun(id),
                  snapshot: isSnapshot(id), hourSafe: safe,
                  blocked: guideBlocked(id, sessionBlock(id) > 0, sessionHeatFor(id, now)),
                  minBank: isSnapshot(id) ? 0.10 : 0 })
    }
    guidance = guidePick(rows, guidance ? guidance.pick : "")
  }
  // A sub the advice must not send anyone to. Any hot 5-hour window counts as
  // well as a full one, so the strip never warns that a sub is running dry and
  // recommends it in the same breath: one rule decides whether that window
  // bites. When heat carries no agent tag (legacy callers), it belongs to
  // claude. Pure, so it is tested.
  function guideBlocked(id, sessionBlocked, heat) {
    var owner = heat && heat.agent ? heat.agent : "claude"
    return !!sessionBlocked || (!!(heat && heat.hot) && id === owner)
  }
  Timer { interval: root.opened ? 1000 : 30000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshGuidance() }
  Connections {
    target: root.svc
    ignoreUnknownSignals: true
    function onGeneratedAtChanged() { root.refreshGuidance() }
  }
  onFocusLanesChanged: refreshGuidance()

  // Headline and reason, shared by the cockpit banner and the tooltips so the
  // bar and the panel can never give different advice.
  function guideHeadline() {
    var g = guidance
    if (!g || g.count < 2) return ""
    // Already on the right one: say so, rather than telling them to switch to
    // what they are using.
    if (g.pick !== "" && pickBurning()) return "Keep using " + subName(g.pick)
    if (g.pick !== "") return "Use " + subName(g.pick) + (g.urgent ? " now" : " next")
    if (g.risk) return "Slow down on " + subName(g.risk)
    if (g.rest.length > 0) return g.rest[0].spent ? "Limit reached" : "How to make it last"
    if (g.blocked > 0) return "Check 5-hour limits"
    if (g.readable < g.count) return "Usage incomplete"
    return "On track"
  }
  function pickBurning() { return guidance && guidance.pick !== "" && subBurning(guidance.pick) }
  function guideReason(nowMs) {
    var g = guidance
    if (!g || g.count < 2) return ""
    var now = Number(nowMs) || Date.now()
    if (g.pick !== "") {
      var live = liveFor(g.pick, now)
      if (!live) return ""
      var session = sessionLimit(g.pick)
      return "Next hour · " + quotaShare(live.used, true) + " left"
        + (session ? " · 5h " + quotaShare(session.percent, true) + " left" : "")
        + " · " + resetText(live.resetsMs, now, true) + " · " + readingLabel(g.pick, now)
    }
    if (g.risk) return usageAdvice(liveFor(g.risk, now), now, false).replace("\n", " ")
    if (g.rest.length > 0) {
      var first = g.rest[0]
      var restLive = liveFor(first.id, now)
      if (!restLive) return "Waiting for updated usage."
      if (restLive.spent)
        return subName(first.id) + " resets " + calendarTime(restLive.resetsMs, now) + ". Switch plans or wait."
      return subName(first.id) + "  ·  " + usageAdvice(restLive, now, false).replace("\n", " ")
    }
    if (g.blocked > 0) return "A 5-hour limit can stop you even with weekly quota left."
    if (g.readable < g.count) return "Check missing limits with your provider."
    return "Follow each plan's target to make its remaining quota last until reset."
  }
  function standingText(id, nowMs, bare) {
    var now = Number(nowMs) || Date.now()
    var live = liveFor(id, now)
    if (!live) {
      var limit = primaryLimit(id)
      return limitUsable(id, limit) ? resetText(resetTime(limit), now, false) : ""
    }
    var asOf = bare ? "" : asOfText(id)
    var note = snapshotOutrun(id) && !live.spent ? "Usage changed. Check your provider's latest reading." : usageAdvice(live, now, false)
    return resetText(live.resetsMs, now, false) + "\n" + note + (asOf ? "  ·  " + asOf : "")
  }

  // The chip on the strip when there is no warning to show: the sub to use.
  readonly property bool showAdvice: setting("advice", true) !== false
  function toggleAdvice() { persist({ advice: !showAdvice }) }
  readonly property var adviceChip: {
    var none = { text: "", short: "", third: "", mult: "", color: urgent, advice: true }
    var g = guidance
    if (!showAdvice || !g || g.count < 2) return none
    if (g.pick === "") {
      // Every cloud sub is resting or spent: if the shared Ollama box is idle
      // with a model warm, offer it as the offload target.
      if (g.rest.length > 0 && hexOffload.ready) {
        return { text: "USE HEX", short: "HEX", third: "HEX", mult: "H",
                 color: hexHot, advice: true }
      }
      return none
    }
    if (pickBurning()) return none
    var name = subName(g.pick).toUpperCase()
    return { text: "USE " + name,
             short: g.pick === "agy" ? "USE AGY" : g.pick === "opencode" ? "USE GO" : name,
             third: g.pick === "agy" ? "AGY" : g.pick === "opencode" ? "GO" : name,
             mult: name.charAt(0),
             color: subColor(g.pick), advice: true }
  }
  // A warning outranks advice: what to stop comes before what to start.
  readonly property var stripChip: worstPace.text !== "" ? worstPace : adviceChip
  // Fred's motion rule: at most one thing pulses, the most urgent one. A hot
  // 5-hour window on the chip is that thing, so every other beat on the strip
  // and in the cockpit holds still while it shows.
  readonly property bool sessionClaimsPulse: stripChip.session === true

  // ── state ─────────────────────────────────────────────────────────────────
  readonly property bool broken: svc ? svc.collectorBroken : false
  readonly property bool localOnline: svc ? svc.localOnline : false
  readonly property bool localActive: svc ? svc.localActive : false
  readonly property real localLoad: svc ? svc.localLoad : 0

  // Nothing burning is a real and common state, and a dead-flat widget reads as
  // broken. A slow travelling swell keeps the strip alive without inventing
  // data. A fault must never animate like a calm idle strip; that is how a
  // total outage hides in plain sight.
  readonly property bool idle: !broken && (!ready
    || ((!showClaude || (svc ? svc.claudeLatest : 0) <= 0)
        && (!showCodex || (svc ? svc.codexLatest : 0) <= 0)
        && (!showGrok || (svc ? svc.grokLatest : 0) <= 0)
        && (!showKimi || (svc ? svc.kimiLatest : 0) <= 0)
        && (!showZcode || (svc ? svc.zcodeLatest : 0) <= 0)
        && (!showAgy || (svc ? svc.agyLatest : 0) <= 0)
        && (!showOpencode || (svc ? svc.opencodeLatest : 0) <= 0)))

  // One number for "how hard is this machine working right now", across all
  // visible agents. Drives every global effect: under-glow, sparks, frame rate.
  readonly property real energy: Math.max(
      root.broken || !root.showClaude ? 0 : root.claudeLevel(root.cellCount - 1),
      root.broken || !root.showCodex ? 0 : root.codexLevel(root.codexMirrored ? 0 : root.cellCount - 1),
      root.broken || !root.showGrok ? 0 : root.grokLevel(root.grokAsRight ? 0 : root.cellCount - 1),
      root.broken || !root.showKimi ? 0 : root.kimiLevel(root.cellCount - 1),
      root.broken || !root.showZcode ? 0 : root.zcodeLevel(root.cellCount - 1),
      root.broken || !root.showAgy ? 0 : root.agyLevel(root.cellCount - 1),
      root.broken || !root.showOpencode ? 0 : root.opencodeLevel(root.cellCount - 1),
      root.showLocal && root.localOnline ? root.localLevel(0) : 0)

  readonly property color energyColor: root.broken ? urgent
    : root.mix(root.mix(root.mix(root.claudeHot, root.codexHot, 0.5), root.grokHot, 0.35),
               root.localHot, root.showLocal && root.localActive ? 0.45 : 0.12)

  // ── ember motion ──────────────────────────────────────────────────────────
  // Driven by a 20fps timer rather than a frame-rate NumberAnimation: with up to
  // 80 cells each re-deriving colour from the phase, 60fps would be three times
  // the property churn for flicker nobody can see.
  // Two phases, both wrapped at exactly 2π, and EVERY consumer reads them at a
  // whole-number harmonic (×1, ×2, ×3). That is what makes the wrap invisible:
  // sin(k·(φ+2π)) === sin(k·φ) only when k is an integer. Reading the same phase
  // at ×1.7 or ×0.35 puts a hard discontinuity in the shimmer every time it
  // wraps, which is exactly the visual restart this replaced, the strip
  // appeared to loop every 1.65s because that is how long the wrap took.
  property real emberPhase: 0
  // Idle drift needs a period measured in tens of seconds, not one second, so it
  // gets its own slow phase instead of a fractional harmonic of the fast one.
  property real driftPhase: 0

  Timer {
    id: emberClock
    // 20fps while something is burning, 5fps when nothing is: the idle swell is
    // a slow drift and does not need frame-accurate updates on battery.
    readonly property bool resting: root.idle && !(root.showLocal && root.localActive)
    interval: resting ? 200 : 50
    running: root.emberFlicker && root.visible && !root.broken && !root.flames
    repeat: true
    onTriggered: {
      // Steps are scaled by interval so neither phase changes speed when the
      // frame rate drops: only the smoothness changes.
      root.emberPhase = (root.emberPhase + (resting ? 0.56 : 0.14)) % (Math.PI * 2)
      root.driftPhase = (root.driftPhase + (resting ? 0.050 : 0.0125)) % (Math.PI * 2)
      // Already repainting at 20fps, so the pulses ride this tick instead of
      // adding frames of their own in between.
      if (!resting && root.pulseDemand > 0) root.pulseMs += interval
    }
  }

  // ── pulse clock ───────────────────────────────────────────────────────────
  // The heartbeats (live cell, quota at 90%, the over-pace chip, the local
  // core) were each an Animation.Infinite, and a running Animation asks for a
  // new frame on every vsync of every screen the bar is on: 120fps on a 120Hz
  // panel, for a ring that breathes once every 1.8s. Measured on a three-screen
  // bar, the live ring alone held the shell at ~50% of a core against ~18%
  // without it. They now read one shared clock at 10fps (20fps while the
  // embers are already running), which a breath that slow cannot tell apart.
  // Each pulse holds a ticket while it is on screen and the clock only runs
  // while someone holds one, so a quiet strip still costs nothing.
  property int pulseDemand: 0
  // Monotonic milliseconds rather than a wrapped phase: every pulse has its own
  // period, and taking the modulo per consumer keeps each one seamless.
  property real pulseMs: 0

  Timer {
    interval: 100
    running: root.pulseDemand > 0 && root.visible && !(emberClock.running && !emberClock.resting)
    repeat: true
    onTriggered: root.pulseMs += interval
  }

  // Eased from `from` to `to` and back over periodMs, starting at `from`. The
  // cosine is the smooth ease the InOutQuad pairs approximated.
  function pulse(periodMs, from, to) {
    var t = (root.pulseMs % periodMs) / periodMs
    return from + (to - from) * (0.5 - 0.5 * Math.cos(2 * Math.PI * t))
  }

  component PulseTicket: QtObject {
    property bool active: false
    property bool held: false
    function sync() {
      if (active === held) return
      root.pulseDemand += active ? 1 : -1
      held = active
    }
    onActiveChanged: sync()
    Component.onCompleted: sync()
    Component.onDestruction: if (held) root.pulseDemand -= 1
  }

  property real claudeFlash: 0
  property real codexFlash: 0
  property real grokFlash: 0
  property real kimiFlash: 0
  property real zcodeFlash: 0
  property real agyFlash: 0
  property real opencodeFlash: 0
  property real localFlash: 0
  // Wave position gets its own monotonic 0→1. The flash value (up in 90 ms,
  // down over 700) is brightness only; driving position from it sent the
  // band racing outward and then drifting back toward the divider as it faded.
  property real claudeWave: 0
  property real codexWave: 0
  property real grokWave: 0

  ParallelAnimation {
    id: claudeImpact
    NumberAnimation { target: root; property: "claudeWave"; from: 0; to: 1; duration: 790; easing.type: Easing.OutCubic }
    SequentialAnimation {
      NumberAnimation { target: root; property: "claudeFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
      NumberAnimation { target: root; property: "claudeFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
    }
  }
  ParallelAnimation {
    id: codexImpact
    NumberAnimation { target: root; property: "codexWave"; from: 0; to: 1; duration: 790; easing.type: Easing.OutCubic }
    SequentialAnimation {
      NumberAnimation { target: root; property: "codexFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
      NumberAnimation { target: root; property: "codexFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
    }
  }
  ParallelAnimation {
    id: grokImpact
    NumberAnimation { target: root; property: "grokWave"; from: 0; to: 1; duration: 790; easing.type: Easing.OutCubic }
    SequentialAnimation {
      NumberAnimation { target: root; property: "grokFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
      NumberAnimation { target: root; property: "grokFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
    }
  }
  // Kimi lands burn like everyone else. It had a flash property and nothing
  // that ever drove it, so its lane never reacted to new tokens.
  SequentialAnimation {
    id: kimiImpact
    NumberAnimation { target: root; property: "kimiFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "kimiFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
  }
  SequentialAnimation {
    id: zcodeImpact
    NumberAnimation { target: root; property: "zcodeFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "zcodeFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
  }
  SequentialAnimation {
    id: agyImpact
    NumberAnimation { target: root; property: "agyFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "agyFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
  }
  SequentialAnimation {
    id: opencodeImpact
    NumberAnimation { target: root; property: "opencodeFlash"; to: 1; duration: 90; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "opencodeFlash"; to: 0; duration: 700; easing.type: Easing.OutCubic }
  }
  SequentialAnimation {
    id: localImpact
    NumberAnimation { target: root; property: "localFlash"; to: 1; duration: 80; easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "localFlash"; to: 0; duration: 620; easing.type: Easing.OutCubic }
  }

  Connections {
    target: root.svc
    // The flames draw no shockwave, so new burn starts no animation behind them.
    enabled: !root.flames && root.visible
    function onClaudePulseChanged() { if (root.visible && root.showClaude) claudeImpact.restart() }
    function onCodexPulseChanged() { if (root.visible && root.showCodex) codexImpact.restart() }
    function onGrokPulseChanged() { if (root.visible && root.showGrok) grokImpact.restart() }
    function onKimiPulseChanged() { if (root.visible && root.showKimi) kimiImpact.restart() }
    function onZcodePulseChanged() { if (root.visible && root.showZcode) zcodeImpact.restart() }
    function onAgyPulseChanged() { if (root.visible && root.showAgy) agyImpact.restart() }
    function onOpencodePulseChanged() { if (root.visible && root.showOpencode) opencodeImpact.restart() }
    function onLocalPulseChanged() { if (root.visible && root.showLocal) localImpact.restart() }
  }

  // ── one lane of thermal cells ─────────────────────────────────────────────
  // An inline component so Claude, Codex and Local are literally the same
  // instrument with different inputs, when the visual language changes it
  // changes in one place, which is how the three lanes stay readable as one
  // widget instead of drifting into three dialects.
  // One pace flame, drawn in 14 units: an outline in its state's colour and,
  // inside it, a filled copy grown from the base by how hard the hardest
  // subscription in that state is burning. A dashed grey outline has nothing
  // to judge yet; a grey one struck through is a collector that failed, which
  // can no longer be red now that red means on fire.
  component PaceFlame: Item {
    id: pf
    property string kind: "steady"
    property real burn: 0
    property bool pulsing: false
    readonly property bool judged: kind === "fire" || kind === "steady" || kind === "cold"
    readonly property color tint: kind === "fire" ? root.flameFire : kind === "cold" ? root.flameCold
      : kind === "steady" ? root.flameSteady : root.flameUnknown
    readonly property string outline: "M7 .8C7.5 3 11 4.9 11 8.7 11 11.3 9.2 13.2 7 13.2S3 11.3 3 8.7C3 7 3.8 5.8 4.8 5 4.8 6.3 5.3 7.2 6.2 7.6 5.9 5.4 6.1 3 7 .8Z"
    width: 14
    height: 14
    // Fred's one-pulse rule: only the flame holding Claude breathes, and only
    // while its 5-hour window is the thing that bites.
    opacity: pulsing ? root.pulse(1800, 1.0, 0.4) : 1
    readonly property PulseTicket ticket: PulseTicket { active: pf.pulsing && root.visible && root.flames }

    // Subtle base tint on judged flames so an idle on-pace flame stays clearly
    // visible on dark bars instead of disappearing into a thin hollow wireframe.
    Shape {
      anchors.fill: parent
      visible: pf.judged
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: -1
        strokeColor: "transparent"
        fillColor: Util.alpha(pf.tint, 0.22)
        PathSvg { path: pf.outline }
      }
    }
    Shape {
      anchors.fill: parent
      visible: pf.judged && pf.burn > 0
      preferredRendererType: Shape.CurveRenderer
      transform: Scale {
        origin.x: 7; origin.y: 13.2
        xScale: 0.3 + 0.7 * pf.burn; yScale: 0.3 + 0.7 * pf.burn
      }
      ShapePath {
        strokeWidth: -1
        strokeColor: "transparent"
        fillColor: pf.tint
        PathSvg { path: pf.outline }
      }
    }
    Shape {
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: 1.25
        strokeColor: pf.tint
        strokeStyle: pf.judged || pf.kind === "fault" ? ShapePath.SolidLine : ShapePath.DashLine
        // Coarse on purpose: a finer dash closes up into a solid line at 14 px.
        dashPattern: [2.4, 2.0]
        joinStyle: ShapePath.RoundJoin
        fillColor: "transparent"
        PathSvg { path: pf.outline }
      }
    }
    Shape {
      anchors.fill: parent
      visible: pf.kind === "fault"
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: 1.3
        strokeColor: root.urgent
        capStyle: ShapePath.RoundCap
        fillColor: "transparent"
        startX: 2.6; startY: 12.6
        PathLine { x: 11.6; y: 2 }
      }
    }
  }

  component ThermalLane: Item {
    id: lane

    property int count: 12
    property color cold: "#000000"
    property color warm: "#888888"
    property color hot: "#ffffff"
    // function(index) → 0..1. Reading svc state inside it keeps the binding
    // live; QML tracks property reads through the call.
    property var levelAt: null
    // true when index 0 is the OLDEST sample (Claude); false when index 0 is
    // the newest (Codex, Local).
    property bool newestLast: true
    property real flash: 0
    property real phaseSign: 1
    // Which instrument's fault this lane shows. Cloud lanes follow the
    // collector; the local lane never does.
    property bool faulted: root.broken
    property bool idle: root.idle

    readonly property real slot: width / Math.max(1, count)
    readonly property real cellWidth: Math.max(1, slot - Style.spaceReal(1))

    Repeater {
      model: lane.visible ? lane.count : 0
      delegate: Item {
        id: cell
        required property int index

        readonly property real level: lane.levelAt ? lane.levelAt(index) : 0
        // 1 = newest. Everything visual leans on this: recency is what makes
        // the lane read as a comet tail pointing at now.
        readonly property real recency: lane.count <= 1 ? 1
          : (lane.newestLast ? index / (lane.count - 1) : 1 - index / (lane.count - 1))
        readonly property bool live: lane.newestLast ? index === lane.count - 1 : index === 0

        // Hot cells flicker harder: cold coals sit still, a live fire does not.
        // ×2 and ×3 against the same phase: two harmonics that beat against each
        // other into something that never repeats obviously, and both survive
        // the 2π wrap untouched. The per-cell offset is what stops the lane
        // pulsing as one block.
        readonly property real flicker: root.emberFlicker
          ? Math.sin(root.emberPhase * 2 + index * 0.8 * lane.phaseSign) * 0.06 * level
            + Math.sin(root.emberPhase * 3 - index * 0.4 * lane.phaseSign) * 0.035 * level
          : 0
        readonly property real idleSwell: lane.idle && !lane.faulted
          ? 0.06 + Math.sin(root.driftPhase + index * 0.42 * lane.phaseSign) * 0.05 : 0

        // Motion (flicker, idle drift, impact) rides on top of the sample.
        // Colour reads the sum. Height reads the sample through an eased
        // Behavior and the motion through a plain scale, so a 5 Hz flicker
        // step never restarts a 420 ms height animation on every cell, which
        // is what kept two rectangles per cell animating continuously while
        // the strip was supposedly idle.
        readonly property real motion: flicker + lane.flash * recency * recency * 0.25 + idleSwell
        readonly property real heatLevel: Math.max(0, level + motion)
        readonly property color tint: root.heat(heatLevel, lane.cold, lane.warm, lane.hot, lane.faulted)

        width: lane.cellWidth
        height: lane.height
        x: index * lane.slot
        anchors.verticalCenter: parent.verticalCenter

        // Height is the secondary channel: a 72%→100% swell that gives the lane
        // a profile without stealing the story from colour.
        readonly property real cellHeight:
          lane.height * (0.72 + 0.28 * Math.min(1, cell.level))
        readonly property real motionScale: Math.max(0.6, Math.min(1.3, 1 + 0.28 * cell.motion))

        // Bloom: a wider, softer ghost behind the cell. A cheap fake glow that
        // costs one rectangle instead of a blur pass.
        Rectangle {
          id: bloom
          anchors.centerIn: parent
          width: parent.width + Style.spaceReal(3)
          height: cell.cellHeight + Style.spaceReal(3)
          radius: Style.spaceReal(2)
          color: cell.tint
          border.width: 0
          opacity: Math.pow(cell.level, 1.6) * 0.42 * (0.4 + 0.6 * cell.recency)
            + lane.flash * cell.recency * cell.recency * 0.45
          transform: Scale { origin.x: bloom.width / 2; origin.y: bloom.height / 2; yScale: cell.motionScale }
          Behavior on height { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }
        }

        Rectangle {
          id: body
          anchors.centerIn: parent
          width: parent.width
          height: cell.cellHeight
          radius: Style.spaceReal(1)
          // Subtle vertical thermal gradient: hotter glowing tip over a deeper
          // ember base, pure GPU-composited with zero extra timers.
          gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.lighter(cell.tint, 1.18) }
            GradientStop { position: 0.5; color: cell.tint }
            GradientStop { position: 1.0; color: Qt.darker(cell.tint, 1.25) }
          }
          // Age fades toward the outer edge.
          opacity: 0.60 + 0.40 * cell.recency
          // Rectangle.border.width defaults to 1, not 0. Left implicit it
          // outlines every cell and the lane reads as a hollow comb.
          border.width: 0
          transform: Scale { origin.x: body.width / 2; origin.y: body.height / 2; yScale: cell.motionScale }
          Behavior on height { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }
        }

        // Hot core: a thin white-hot filament that only appears once a cell is
        // genuinely hot, so the top of the scale has somewhere left to go.
        Rectangle {
          anchors.centerIn: parent
          width: Math.max(1, parent.width * 0.42)
          height: cell.cellHeight * 0.42
          radius: width / 2
          color: root.whiteHot
          border.width: 0
          opacity: Math.max(0, cell.heatLevel - 0.55) * 1.5
        }

        // The live cell breathes continuously between samples so the lane never
        // looks frozen at collector granularity. It rides on its own overlay so
        // it can never leak a border onto the fill.
        Rectangle {
          id: liveRing
          visible: cell.live && !lane.idle && !lane.faulted && root.visible
          anchors.centerIn: parent
          width: parent.width
          height: cell.cellHeight
          radius: Style.spaceReal(1)
          color: "transparent"
          border.color: root.whiteHot
          border.width: Style.spaceReal(1)
          // Visibility first, so a hidden ring never subscribes to the clock.
          // It holds still, still marking the live cell, while a hot 5-hour
          // window owns the one pulse.
          readonly property bool breathing: visible && !root.sessionClaimsPulse
          opacity: breathing ? root.pulse(1800, 0, 0.55) : visible ? 0.3 : 0
          readonly property PulseTicket ticket: PulseTicket { active: liveRing.breathing }
        }
      }
    }
  }

  // ── a quota column ────────────────────────────────────────────────────────
  component QuotaGauge: Item {
    id: gauge
    property real percent: 0
    property color accent: "#ffffff"
    required property string agent
    readonly property var live: root.liveFor(agent, Date.now())
    readonly property real ratio: live ? live.ratio : -1
    readonly property real elapsed: live ? live.elapsed : -1
    readonly property bool overPace: !!live && live.over
    // Over budget is a colour, not a number to read: urgent past 1.25x, warmer
    // between 1.0 and 1.25x, and the ordinary quota colour when under pace.
    readonly property color paceColor: overPace && (ratio > 1.25 || percent >= 0.995) ? Commons.Color.urgent
      : overPace ? Qt.lighter(Commons.Color.urgent, 1.35)
      : root.gaugeColor(gauge.percent)
    // Negative means the service would not vouch for the number: the record
    // is stale or its window rolled over. An unknown gauge is an empty,
    // dimmer track, not a green sliver that reads as "0% used".
    readonly property bool unknown: percent < 0

    Rectangle {
      anchors.fill: parent
      radius: width / 2
      color: Util.alpha(gauge.accent, gauge.unknown ? 0.06 : 0.14)
      border.width: 1
      border.color: Util.alpha(gauge.accent, gauge.unknown ? 0.10 : 0.24)
      Behavior on color { ColorAnimation { duration: 400 } }
    }
    Rectangle {
      id: fill
      anchors.bottom: parent.bottom
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width
      radius: width / 2
      height: gauge.unknown || !(gauge.percent > 0) ? 0 : Math.max(1, parent.height * Math.min(1, gauge.percent))
      visible: !gauge.unknown
      gradient: Gradient {
        GradientStop { position: 0.0; color: Qt.lighter(gauge.paceColor, 1.18) }
        GradientStop { position: 1.0; color: Qt.darker(gauge.paceColor, 1.12) }
      }
      border.width: 0
      Behavior on height { NumberAnimation { duration: 900; easing.type: Easing.OutCubic } }

      // Quota nearly gone gets its own heartbeat; you should not have to read
      // a number to learn you are about to be cut off. Gated on the gauge
      // actually being on screen, and the fill sits at full whenever the beat
      // is off so a quota that drops under 90% mid-pulse is not left dim.
      readonly property bool beating: !gauge.unknown && gauge.percent >= 0.9 && gauge.visible && root.visible
        && !root.flames && !root.sessionClaimsPulse
      opacity: beating ? root.pulse(1400, 1.0, 0.35) : 1
      readonly property PulseTicket ticket: PulseTicket { active: fill.beating }
    }

    // Where an even spend would have you by now. The gap between this tick and
    // the fill IS the overspend, which is the whole point: no number to read.
    Rectangle {
      visible: !gauge.unknown && gauge.elapsed >= 0 && gauge.elapsed <= 1
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width + 1
      height: Math.max(1, Style.spaceReal(1.5))
      y: Math.round(parent.height * (1 - Math.min(1, Math.max(0, gauge.elapsed)))) - 1
      color: Util.alpha(root.whiteHot, 0.90)
      Behavior on y { NumberAnimation { duration: 900; easing.type: Easing.OutCubic } }
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: true
    fixedWidth: root.vertical ? root.barSize : root.stripWidth
    active: false
    useActiveColor: false
    // Tooltips are driven per zone from the hover overlay below, which owns the
    // pointer; leaving text here as well would race two tooltips for one slot.
    tooltipText: ""

    // ── under-glow ──────────────────────────────────────────────────────────
    // The whole widget sits on a bed of light that brightens with total energy.
    // It is the only element that spans all three lanes, and it is what makes a
    // busy machine visible from across the room without reading a single cell.
    Rectangle {
      visible: !root.flames
      anchors.centerIn: parent
      width: graph.width + Style.spaceReal(10)
      height: Math.max(Style.spaceReal(6), graph.height * 0.5)
      radius: height / 2
      color: root.energyColor
      border.width: 0
      opacity: 0.05 + 0.20 * Math.pow(root.energy, 1.4)
        + 0.12 * Math.max(root.claudeFlash, root.codexFlash, root.grokFlash,
                          root.kimiFlash, root.zcodeFlash, root.agyFlash, root.opencodeFlash, root.localFlash)
      Behavior on opacity { NumberAnimation { duration: 300 } }
    }

    // ── over budget, in words, on top of everything ─────────────────────
    // While a window is past an even spend the strip says which service and
    // by how much, BESIDE the cells rather than over them: the history is the
    // reason the plugin exists and a warning must not be a curtain across it. Clicking the strip answers
    // it: the chip fades out and stays gone until that window reaches a WORSE
    // stage (1.5x, 2.5x, spent out) or its window rolls over. The holder owns
    // the fade so it cannot fight the pulse, which lives on the pill.
    Item {
      id: overChip
      z: 50
      anchors.left: parent.left
      anchors.leftMargin: Style.spaceReal(2)
      anchors.verticalCenter: parent.verticalCenter

      // Never let the chip starve the strip below its fixed furniture plus a
      // minimal readable lane width (especially on vertical or squeezed bars).
      readonly property real furniture: graph.ruleWidth + graph.gaugesSpace + graph.dividerSpace
        + graph.grokSepSpace + graph.kimiSepSpace + graph.zcodeSepSpace + graph.agySepSpace + graph.opencodeSepSpace
      readonly property real minGraphWidth: root.cloudAgents > 0
        ? Math.ceil((furniture + root.cloudAgents * Style.spaceReal(4)) / (root.showLocal ? 0.75 : 1))
        : (root.showLocal ? Style.spaceReal(24) : 0)
      readonly property real availForChip: Math.max(0, parent.width - Style.space(6) - Style.spaceReal(4) - minGraphWidth)
      readonly property real maxWidth: Math.min(availForChip, Math.max(Style.spaceReal(52), root.stripWidth * 0.42))
      // The flames carry pace in colour alone; the words move to the tooltip.
      readonly property bool showing: root.stripChip.text !== "" && !root.flames && maxWidth >= Style.spaceReal(16)
      readonly property real pad: Style.spaceReal(7)
      readonly property string label: measureFull.implicitWidth + pad <= maxWidth ? root.stripChip.text
        : measureShort.implicitWidth + pad <= maxWidth ? root.stripChip.short
        : measureThird.implicitWidth + pad <= maxWidth ? root.stripChip.third
        : root.stripChip.mult

      clip: true
      height: Math.max(Style.spaceReal(10), Math.min(parent.height - Style.spaceReal(3), Style.spaceReal(13)))
      width: Math.max(0, Math.min(maxWidth, chipText.implicitWidth + pad))
      opacity: showing ? 1 : 0
      visible: opacity > 0.01
      // Answered warnings fade rather than blink out: the eye should see it
      // go, so a click feels like it did something.
      Behavior on opacity { NumberAnimation { duration: 450; easing.type: Easing.OutCubic } }

      Rectangle {
        id: pill
        anchors.fill: parent
        radius: height / 2
        gradient: Gradient {
          GradientStop { position: 0.0; color: Qt.lighter(root.stripChip.color, 1.12) }
          GradientStop { position: 1.0; color: root.stripChip.color }
        }
        border.width: 1
        border.color: Util.alpha(root.whiteHot, 0.28)

        // Only a warning pulses. Advice sits still: it is an offer, not an alarm.
        readonly property bool beating: overChip.visible && root.visible && root.stripChip.advice !== true
        opacity: beating ? root.pulse(1800, 1.0, 0.55) : 1
        readonly property PulseTicket ticket: PulseTicket { active: pill.beating }
      }

      Text {
        id: chipText
        anchors.centerIn: parent
        text: overChip.label
        color: "#0c1017"
        font.family: root.bar ? root.bar.fontFamily : Style.font.family
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 0.4
      }

      // Never drawn: they exist so the chip can ask how wide each candidate
      // label would be before choosing one.
      Text {
        id: measureFull
        visible: false
        text: root.stripChip.text
        font.family: chipText.font.family
        font.pixelSize: chipText.font.pixelSize
        font.bold: true
      }
      Text {
        id: measureShort
        visible: false
        text: root.stripChip.short
        font.family: chipText.font.family
        font.pixelSize: chipText.font.pixelSize
        font.bold: true
      }
      Text {
        id: measureThird
        visible: false
        text: root.stripChip.third
        font.family: chipText.font.family
        font.pixelSize: chipText.font.pixelSize
        font.bold: true
      }
    }

    // ── pace flames ─────────────────────────────────────────────────────────
    // One flame per pace state, hot to cold. Several sit in one box, so they
    // read as a single icon rather than a row of them.
    Item {
      id: flameView
      visible: root.flames
      anchors.centerIn: parent
      readonly property int count: root.flameItems.length
      readonly property bool boxed: count > 1
      width: (boxed ? 10 + 9.5 * (count - 1) : 14) * root.flameUnit
      height: (boxed ? 16 : 14) * root.flameUnit

      Rectangle {
        anchors.fill: parent
        visible: flameView.boxed
        color: Util.alpha("#060a10", 0.42)
        radius: 3.5 * root.flameUnit
        border.width: 1
        border.color: Qt.rgba(root.flameInk.r, root.flameInk.g, root.flameInk.b, 0.52)
      }
      Repeater {
        model: root.flames ? root.flameItems : []
        delegate: PaceFlame {
          required property var modelData
          required property int index
          kind: modelData.state
          burn: modelData.burn
          pulsing: modelData.pulse
          scale: root.flameUnit
          transformOrigin: Item.TopLeft
          x: (flameView.boxed ? -2 + 9.5 * index : 0) * root.flameUnit
          y: (flameView.boxed ? 1 : 0) * root.flameUnit
        }
      }
    }

    // Recessed instrument housing behind the strip so Burn Bar reads as a
    // precision machined telemetry module on any Omarchy bar theme.
    Rectangle {
      visible: !root.flames && graph.width > 0
      x: graph.x - Style.spaceReal(2)
      y: graph.y - Style.spaceReal(2)
      width: graph.width + Style.spaceReal(4)
      height: graph.height + Style.spaceReal(4)
      radius: Style.spaceReal(4)
      color: Util.alpha(root.bar ? root.bar.background : Commons.Color.background, 0.34)
      border.width: 1
      border.color: root.broken
        ? Util.alpha(Commons.Color.urgent, 0.72)
        : Util.alpha(root.bar ? root.bar.barForeground : Commons.Color.foreground, 0.14)
    }

    Item {
      id: graph
      visible: !root.flames
      // The strip starts after the warning badge, never under it.
      anchors.left: parent.left
      anchors.leftMargin: Style.space(3) + (overChip.visible ? overChip.width + Style.spaceReal(4) : 0)
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(0, parent.width - Style.space(6) - (overChip.visible ? overChip.width + Style.spaceReal(4) : 0))
      height: Math.max(Style.space(12), Math.round(parent.height * 0.62))

      readonly property int gaugeWidth: root.showGauges ? Style.space(3) : 0
      readonly property int gaugeGap: root.showGauges ? Style.space(3) : 0
      readonly property int dividerWidth: Style.space(3)
      // The local lane gets a quarter of the strip, never a third. It is a
      // supporting instrument: the cloud agents are what costs money. When no
      // cloud lane is shown, local takes the whole strip with no hard rule.
      readonly property real localWidth: !root.showLocal ? 0
        : root.cloudAgents === 0 ? Math.max(0, width) : Math.max(0, Math.round(width * 0.25))
      readonly property int ruleWidth: root.showLocal && root.cloudAgents > 0 ? Style.space(4) : 0
      readonly property int grokSep: Style.space(2)
      readonly property bool showDivider: root.codexMirrored
      // Zcode draws no gauge (no quota to show), so it must not buy gauge
      // space either, or the strip grows dead pixels at its right end.
      readonly property int gaugeAgents: (root.showClaude ? 1 : 0) + (root.showCodex ? 1 : 0)
        + (root.showGrok ? 1 : 0) + (root.showKimi ? 1 : 0) + (root.showAgy ? 1 : 0) + (root.showOpencode ? 1 : 0)
      readonly property int gaugeCount: root.showGauges ? gaugeAgents : 0
      readonly property real gaugesSpace: gaugeCount * (gaugeWidth + gaugeGap)
      readonly property real dividerSpace: showDivider ? dividerWidth : 0
      // `graph.grokSep`, qualified: the separator Item below is `id: grokSep`,
      // and an id outranks a property of the same name in scope resolution.
      // Unqualified, this bound an Item into a real and made the whole chain
      // below (inner → sideWidth → every lane width) NaN.
      readonly property real grokSepSpace: root.grokExtra ? graph.grokSep : 0
      readonly property real kimiSepSpace: root.kimiExtra ? graph.grokSep : 0
      readonly property real zcodeSepSpace: root.zcodeExtra ? graph.grokSep : 0
      readonly property real agySepSpace: root.agyExtra ? graph.grokSep : 0
      readonly property real opencodeSepSpace: root.opencodeExtra ? graph.grokSep : 0
      readonly property real inner: Math.max(1, width - localWidth - ruleWidth
        - gaugesSpace - dividerSpace - grokSepSpace - kimiSepSpace - zcodeSepSpace - agySepSpace - opencodeSepSpace)
      // Keep the pair's added lanes narrow, but never reserve more than
      // an equal share when the strip is squeezed.
      readonly property real narrowWidth: Math.min(inner / Math.max(1, root.cloudAgents),
        Math.max(Style.space(10), Math.round(inner * 0.16)))
      readonly property real extraGrokW: root.grokExtra ? narrowWidth : 0
      // Kimi takes the same narrow band as Grok. Every term here is 0 while the
      // lane is hidden, so a strip without Kimi lays out exactly as before.
      readonly property real extraKimiW: root.kimiExtra ? narrowWidth : 0
      // Zcode takes the same narrow band as Kimi and Grok.
      readonly property real extraZcodeW: root.zcodeExtra ? narrowWidth : 0
      // Google Antigravity takes the same narrow band when the pair fills the strip.
      readonly property real extraAgyW: root.agyExtra ? narrowWidth : 0
      // OpenCode Go takes the same narrow band when the pair fills the strip.
      readonly property real extraOpencodeW: root.opencodeExtra ? narrowWidth : 0
      readonly property real pairInner: Math.max(1, inner - extraGrokW - extraKimiW - extraZcodeW - extraAgyW - extraOpencodeW)
      // Without the Claude/Codex pair there can still be three or more
      // full lanes. Divide by every visible lane not already reserved above.
      readonly property int fullLaneCount: root.cloudAgents - (root.grokExtra ? 1 : 0)
        - (root.kimiExtra ? 1 : 0) - (root.zcodeExtra ? 1 : 0) - (root.agyExtra ? 1 : 0) - (root.opencodeExtra ? 1 : 0)
      readonly property real sideWidth: pairInner / Math.max(1, fullLaneCount)
      readonly property real claudeLaneWidth: !root.showClaude ? 0
        : root.cloudAgents === 1 ? pairInner : sideWidth
      readonly property real codexLaneWidth: !root.showCodex ? 0
        : root.cloudAgents === 1 ? pairInner : sideWidth
      readonly property real grokLaneWidth: !root.showGrok ? 0
        : root.cloudAgents === 1 ? pairInner
        : root.grokExtra ? extraGrokW
        : sideWidth
      readonly property real kimiLaneWidth: !root.showKimi ? 0
        : root.cloudAgents === 1 ? pairInner
        : root.kimiExtra ? extraKimiW
        : sideWidth
      readonly property real zcodeLaneWidth: !root.showZcode ? 0
        : root.cloudAgents === 1 ? pairInner
        : root.zcodeExtra ? extraZcodeW
        : sideWidth
      readonly property real agyLaneWidth: !root.showAgy ? 0
        : root.cloudAgents === 1 ? pairInner
        : root.agyExtra ? extraAgyW
        : sideWidth
      readonly property real opencodeLaneWidth: !root.showOpencode ? 0
        : root.cloudAgents === 1 ? pairInner
        : root.opencodeExtra ? extraOpencodeW
        : sideWidth

      // Zone spans are the single layout for painting, hit testing and labels.
      // Divide the existing gap budget between neighbours. Each owns half a
      // gap, including the special divider between adjacent Claude and Codex.
      readonly property var zones: laneGeometry(root.visibleSubs, graph)

      function laneGeometry(ids, g) {
        var out = {}, x = 0, edge = 0
        var gaps = Math.max(1, ids.length - 1 - (g.showDivider ? 1 : 0))
        var gap = (g.grokSepSpace + g.kimiSepSpace + g.zcodeSepSpace + g.agySepSpace + g.opencodeSepSpace) / gaps
        for (var i = 0; i < ids.length; i++) {
          var id = ids[i], last = i === ids.length - 1
          var after = last ? g.ruleWidth : (g.showDivider && id === "claude" ? g.dividerSpace : gap)
          var w = g[id + "LaneWidth"] + (id === "zcode" ? 0 : g.gaugeWidth + g.gaugeGap)
          var end = x + w + after / 2
          out[id] = { x: x, from: edge, span: end - edge }
          edge = end
          x += w + after
        }
        out.local = { x: x, from: edge, span: Math.max(0, g.width - edge) }
        return out
      }
      function laneX(id) { return zones[id] ? zones[id].x : 0 }
      readonly property var plates: {
        var tags = { agy: root.zoneAgy, grok: root.zoneGrok, claude: root.zoneClaude,
                     codex: root.zoneCodex, kimi: root.zoneKimi, zcode: root.zoneZcode,
                     opencode: root.zoneOpencode, local: root.zoneLocal }
        var ids = root.visibleSubs.slice(), out = []
        if (root.showLocal) ids.push("local")
        for (var i = 0; i < ids.length; i++) {
          var z = zones[ids[i]]
          if (z) out.push({ zone: tags[ids[i]], from: z.from, span: z.span })
        }
        return out
      }
      function zoneAt(x) {
        for (var i = 0; i < plates.length; i++)
          if (x < plates[i].from + plates[i].span) return plates[i].zone
        return plates.length ? plates[plates.length - 1].zone : root.zoneNone
      }
      onPlatesChanged: if (zoneHover && zoneHover.containsMouse) root.updateZone(zoneHover.mouseX)

      // Tinted plates: the cheapest possible answer to "where does Claude end
      // and Codex begin". Always faintly on, so the three sections are legible
      // at a glance; brighter under the pointer, so hovering confirms which one
      // the tooltip is talking about.
      Repeater {
        model: graph.plates
        delegate: Item {
          required property var modelData
          visible: modelData.span > 0
          x: modelData.from
          width: modelData.span
          height: graph.height + Style.spaceReal(4)
          anchors.verticalCenter: parent.verticalCenter

          readonly property bool hovered: root.hoverZone === modelData.zone
          readonly property color accent: root.zoneAccent(modelData.zone)

          Rectangle {
            anchors.fill: parent
            radius: Style.spaceReal(3)
            color: parent.accent
            border.width: 0
            opacity: parent.hovered ? 0.16 : 0.055
            Behavior on opacity { NumberAnimation { duration: 160 } }
          }

          // Identity baseline. Three different colours sitting on the same
          // floor is what turns one strip into three labelled sections.
          Rectangle {
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - Style.spaceReal(3))
            height: Style.spaceReal(1.5)
            radius: height / 2
            color: parent.accent
            border.width: 0
            opacity: parent.hovered ? 1.0 : 0.45
            Behavior on opacity { NumberAnimation { duration: 160 } }
          }
        }
      }

      // Gauges move with their subscription, even with other lanes hidden.
      QuotaGauge {
        id: agyGauge
        visible: root.showGauges && root.showAgy
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        x: graph.laneX("agy")
        anchors.verticalCenter: parent.verticalCenter
        percent: root.svc ? Math.min(1, root.svc.agyQuota) : -1
        agent: "agy"
        accent: root.agyHot
      }

      ThermalLane {
        id: agyLane
        visible: root.showAgy
        width: graph.agyLaneWidth
        height: parent.height
        anchors.left: agyGauge.right
        anchors.leftMargin: agyGauge.visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.agyCold; warm: root.agyWarm; hot: root.agyHot
        newestLast: true
        flash: root.agyFlash
        phaseSign: 1
        levelAt: function(i) { return root.agyLevel(i) }
      }

      // Grok quota gauge and lane.
      QuotaGauge {
        id: grokGauge
        visible: root.showGauges && root.showGrok
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        x: graph.laneX("grok")
        anchors.verticalCenter: parent.verticalCenter
        percent: root.svc ? Math.min(1, root.svc.grokWeekly) : -1
        agent: "grok"
        accent: root.grokHot
      }

      ThermalLane {
        id: grokLane
        visible: root.showGrok
        width: graph.grokLaneWidth
        height: parent.height
        anchors.left: grokGauge.right
        anchors.leftMargin: grokGauge.visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.grokCold; warm: root.grokWarm; hot: root.grokHot
        newestLast: true
        flash: root.grokFlash
        phaseSign: 1
        levelAt: function(i) { return root.grokLevel(i) }
      }

      Rectangle {
        id: grokWave
        visible: root.visible && root.showGrok && root.grokFlash > 0.01
        width: Style.spaceReal(3)
        height: graph.height
        radius: width / 2
        color: root.grokHot
        border.width: 0
        anchors.verticalCenter: parent.verticalCenter
        x: grokLane.x + grokLane.width * (grokLane.newestLast ? (1 - root.grokWave) : root.grokWave) - width / 2
        opacity: root.grokFlash * 0.55
      }

      // Claude weekly fuel gauge.
      QuotaGauge {
        id: claudeGauge
        visible: root.showGauges && root.showClaude
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        x: graph.laneX("claude")
        anchors.verticalCenter: parent.verticalCenter
        percent: root.svc ? Math.min(1, root.svc.claudeWeekly) : -1
        agent: "claude"
        accent: root.claudeHot
      }

      ThermalLane {
        id: claudeLane
        visible: root.showClaude
        width: graph.claudeLaneWidth
        height: parent.height
        anchors.left: claudeGauge.right
        anchors.leftMargin: claudeGauge.visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.claudeCold; warm: root.claudeWarm; hot: root.claudeHot
        newestLast: true
        flash: root.claudeFlash
        phaseSign: 1
        levelAt: function(i) { return root.claudeLevel(i) }
      }

      // ── the now line ────────────────────────────────────────────────────────
      Item {
        id: divider
        visible: graph.showDivider
        width: graph.showDivider ? graph.dividerWidth : 0
        height: parent.height
        anchors.left: claudeLane.right
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          anchors.centerIn: parent
          width: Style.spaceReal(1.5)
          height: parent.height + Style.spaceReal(3)
          radius: width / 2
          color: root.bar ? root.bar.barForeground : Commons.Color.foreground
          border.width: 0
          opacity: 0.38 + 0.55 * Math.max(root.claudeFlash,
            root.showCodex ? root.codexFlash : root.grokAsRight ? root.grokFlash : 0)
        }

        // Filament caps: two bright points that mark the exact instant of now.
        Repeater {
          model: 2
          delegate: Rectangle {
            required property int index
            width: Style.spaceReal(2.5)
            height: width
            radius: width / 2
            anchors.horizontalCenter: parent.horizontalCenter
            y: index === 0 ? -Style.spaceReal(2) : parent.height - height + Style.spaceReal(2)
            color: root.energyColor
            border.width: 0
            opacity: 0.35 + 0.5 * root.energy
            scale: 1 + 0.6 * Math.max(root.claudeFlash,
              root.showCodex ? root.codexFlash : root.grokAsRight ? root.grokFlash : 0)
          }
        }

        // Impact rings: one flick outward per side when new burn lands.
        Rectangle {
          visible: root.visible && root.showClaude && root.claudeFlash > 0.01
          anchors.centerIn: parent
          width: Style.spaceReal(3) + root.claudeFlash * Style.spaceReal(10)
          height: width
          radius: width / 2
          color: "transparent"
          border.width: Style.spaceReal(1)
          border.color: root.claudeHot
          opacity: root.claudeFlash * 0.85
        }
        Rectangle {
          visible: root.visible && root.showCodex && root.codexFlash > 0.01
          anchors.centerIn: parent
          width: Style.spaceReal(3) + root.codexFlash * Style.spaceReal(10)
          height: width
          radius: width / 2
          color: "transparent"
          border.width: Style.spaceReal(1)
          border.color: root.codexHot
          opacity: root.codexFlash * 0.85
        }
        Rectangle {
          visible: root.visible && root.grokAsRight && root.grokFlash > 0.01
          anchors.centerIn: parent
          width: Style.spaceReal(3) + root.grokFlash * Style.spaceReal(10)
          height: width
          radius: width / 2
          color: "transparent"
          border.width: Style.spaceReal(1)
          border.color: root.grokHot
          opacity: root.grokFlash * 0.85
        }
      }

      ThermalLane {
        id: codexLane
        visible: root.showCodex
        width: graph.codexLaneWidth
        height: parent.height
        x: graph.laneX("codex")
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.codexCold; warm: root.codexWarm; hot: root.codexHot
        newestLast: !root.codexMirrored
        flash: root.codexFlash
        phaseSign: root.codexMirrored ? -1 : 1
        levelAt: function(i) { return root.codexLevel(i) }
      }

      // Shockwaves: a bright band that rides outward from the now line along
      // each lane when that agent lands new burn. This is the movement you see
      // from the corner of your eye; it means tokens just left the building.
      Rectangle {
        id: claudeWave
        visible: root.visible && root.showClaude && root.claudeFlash > 0.01
        width: Style.spaceReal(3)
        height: graph.height
        radius: width / 2
        color: root.claudeHot
        border.width: 0
        anchors.verticalCenter: parent.verticalCenter
        x: claudeLane.x + claudeLane.width * (1 - root.claudeWave) - width / 2
        opacity: root.claudeFlash * 0.55
      }
      Rectangle {
        id: codexWave
        visible: root.visible && root.showCodex && root.codexFlash > 0.01
        width: Style.spaceReal(3)
        height: graph.height
        radius: width / 2
        color: root.codexHot
        border.width: 0
        anchors.verticalCenter: parent.verticalCenter
        x: codexLane.x + codexLane.width * (codexLane.newestLast ? (1 - root.codexWave) : root.codexWave) - width / 2
        opacity: root.codexFlash * 0.55
      }

      // Codex weekly fuel gauge, the right bookend of the mirrored pair.
      QuotaGauge {
        id: codexGauge
        visible: root.showGauges && root.showCodex
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        anchors.left: codexLane.right
        anchors.leftMargin: visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        percent: root.svc ? Math.min(1, root.svc.codexWeekly) : -1
        agent: "codex"
        accent: root.codexHot
      }

      ThermalLane {
        id: kimiLane
        visible: root.showKimi
        width: graph.kimiLaneWidth
        height: parent.height
        x: graph.laneX("kimi")
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.kimiCold; warm: root.kimiWarm; hot: root.kimiHot
        newestLast: true
        flash: root.kimiFlash
        phaseSign: 1
        levelAt: function(i) { return root.kimiLevel(i) }
      }

      QuotaGauge {
        id: kimiGauge
        visible: root.showGauges && root.showKimi
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        anchors.left: kimiLane.right
        anchors.leftMargin: visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        // The monthly credit pool is the one that runs out; the 5-hour window
        // refills on its own. -1 when it has not been read, never a false 0%.
        percent: root.svc ? root.svc.kimiMonthly : -1
        agent: "kimi"
        accent: root.kimiHot
      }

      ThermalLane {
        id: zcodeLane
        visible: root.showZcode
        width: graph.zcodeLaneWidth
        height: parent.height
        x: graph.laneX("zcode")
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.zcodeCold; warm: root.zcodeWarm; hot: root.zcodeHot
        newestLast: true
        flash: root.zcodeFlash
        phaseSign: 1
        levelAt: function(i) { return root.zcodeLevel(i) }
      }

      ThermalLane {
        id: opencodeLane
        visible: root.showOpencode
        width: graph.opencodeLaneWidth
        height: parent.height
        x: graph.laneX("opencode")
        anchors.verticalCenter: parent.verticalCenter
        count: root.cellCount
        cold: root.opencodeCold; warm: root.opencodeWarm; hot: root.opencodeHot
        newestLast: true
        flash: root.opencodeFlash
        phaseSign: 1
        levelAt: function(i) { return root.opencodeLevel(i) }
      }

      QuotaGauge {
        id: opencodeGauge
        visible: root.showGauges && root.showOpencode
        width: visible ? graph.gaugeWidth : 0
        height: parent.height
        anchors.left: opencodeLane.right
        anchors.leftMargin: visible ? graph.gaugeGap : 0
        anchors.verticalCenter: parent.verticalCenter
        percent: root.svc ? Math.min(1, root.svc.opencodeWeekly) : -1
        agent: "opencode"
        accent: root.opencodeHot
      }

      // ── the hard rule ───────────────────────────────────────────────────────
      // Everything left of this line is metered cloud spend in tokens per
      // bucket. Everything right of it is free local compute in percent per
      // second. Different money, different clock, different scale, so they get
      // a wall between them rather than a gap you might read as a pause.
      Item {
        id: localRule
        visible: root.showLocal && root.cloudAgents > 0
        width: graph.ruleWidth
        height: parent.height
        x: graph.laneX("local") - graph.ruleWidth
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          anchors.centerIn: parent
          width: 1
          height: parent.height + Style.spaceReal(4)
          color: root.bar ? root.bar.barForeground : Commons.Color.foreground
          border.width: 0
          opacity: 0.22
        }
      }

      // ── local intelligence lane ─────────────────────────────────────────────
      Item {
        id: localZone
        visible: root.showLocal
        width: graph.localWidth
        height: parent.height
        anchors.left: localRule.right
        anchors.verticalCenter: parent.verticalCenter

        readonly property color stateColor: !root.localOnline ? root.urgent
          : root.localActive ? root.localHot : root.okGreen
        readonly property real core: Math.max(Style.spaceReal(4),
          Math.min(width * 0.34, parent.height * 0.62))

        // Reactor core: the one glyph in the widget, and the only thing that
        // can say "offline" out loud. Red ring means Ollama is not answering;
        // green means it is warm and waiting; violet means it is thinking.
        Item {
          id: reactor
          width: localZone.core
          height: width
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter

          // Halo: pushed out by inference load, so the core visibly inflates
          // when a local model is chewing.
          Rectangle {
            anchors.centerIn: parent
            width: parent.width * (1.05 + 0.45 * Math.min(1, root.localLoad / 100))
            height: width
            radius: width / 2
            color: localZone.stateColor
            border.width: 0
            opacity: root.localActive ? 0.30 : 0.14
            Behavior on width { NumberAnimation { duration: 320; easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: 240 } }
          }

          Rectangle {
            id: coreDot
            anchors.centerIn: parent
            width: parent.width * 0.66
            height: width
            radius: width / 2
            color: localZone.stateColor
            border.width: 0
            Behavior on color { ColorAnimation { duration: 260 } }

            // Both beats are gated on the lane actually being shown, and each
            // property sits at rest whenever its beat is off.
            readonly property bool throbbing: root.localActive && root.visible && !root.flames
              && localZone.visible && root.showLocal && !root.sessionClaimsPulse
            scale: throbbing ? root.pulse(960, 0.94, 1.16) : 1
            readonly property PulseTicket throbTicket: PulseTicket { active: coreDot.throbbing }
            // Offline is a fault, and faults strobe rather than breathe.
            readonly property bool strobing: !root.localOnline && root.visible && !root.flames
              && localZone.visible && root.showLocal && !root.sessionClaimsPulse
            opacity: strobing ? root.pulse(1240, 1.0, 0.25) : 1
            readonly property PulseTicket strobeTicket: PulseTicket { active: coreDot.strobing }
          }

          // Hollow centre, so the core reads as a reactor and not a dot.
          Rectangle {
            anchors.centerIn: parent
            width: parent.width * 0.28
            height: width
            radius: width / 2
            color: root.bar ? root.bar.background : Commons.Color.background
            border.width: 0
            opacity: 0.9
          }

          // Ignition ring on a load surge.
          Rectangle {
            visible: root.visible && root.showLocal && root.localFlash > 0.01
            anchors.centerIn: parent
            width: parent.width * (0.7 + root.localFlash * 1.5)
            height: width
            radius: width / 2
            color: "transparent"
            border.width: Style.spaceReal(1)
            border.color: root.localHot
            opacity: root.localFlash * 0.9
          }
        }

        ThermalLane {
          id: localLane
          anchors.left: reactor.right
          anchors.leftMargin: Style.spaceReal(2)
          anchors.right: parent.right
          height: parent.height
          anchors.verticalCenter: parent.verticalCenter
          count: root.localCells
          cold: root.localCold; warm: root.localWarm; hot: root.localHot
          newestLast: false
          flash: root.localFlash
          phaseSign: -1
          idle: !root.localOnline || !root.localActive
          faulted: !root.localOnline
          // Offline drops the lane to nothing rather than freezing the last
          // reading, which would be a lie that looks like data.
          levelAt: function(i) { return root.localOnline ? root.localLevel(i) : 0 }
        }
      }

      // ── sparks ──────────────────────────────────────────────────────────────
      // Embers lifting off the strip. Count is fixed; visibility, speed and
      // brightness all ride on total energy, so an idle machine emits nothing
      // and a hammered one throws a column of them. GPU-side animations, so
      // this costs no property churn on the QML side.
      Repeater {
        model: root.sparks && !root.flames ? 7 : 0
        delegate: Rectangle {
          id: spark
          required property int index

          readonly property real seed: (index * 0.37) % 1
          width: Style.spaceReal(1)
          height: width
          radius: width / 2
          color: index % 3 === 0 ? root.whiteHot : root.energyColor
          border.width: 0
          x: graph.width * (0.10 + 0.80 * seed)
          visible: root.energy > 0.12 && !root.broken
          opacity: 0

          SequentialAnimation {
            running: spark.visible && root.visible
            loops: Animation.Infinite
            PauseAnimation { duration: Math.round(120 + spark.seed * 1600) }
            ParallelAnimation {
              NumberAnimation {
                target: spark; property: "y"
                from: graph.height * 0.62; to: -graph.height * 0.30
                // Each spark rises at its own rate. Identical durations made all
                // seven re-sync into one visible pulse, which read as a loop.
                duration: Math.round((1300 + spark.seed * 1400) - 600 * root.energy)
                easing.type: Easing.OutQuad
              }
              SequentialAnimation {
                NumberAnimation {
                  target: spark; property: "opacity"; to: 0.30 + 0.55 * root.energy
                  duration: 160
                }
                NumberAnimation { target: spark; property: "opacity"; to: 0; duration: 900 }
              }
            }
          }
        }
      }
    }

    // ── zone hover ──────────────────────────────────────────────────────────
    // Buttons only ever carry one tooltip, and this widget is three
    // instruments, so the pointer is read here and the bar's tooltip is driven
    // by hand with whatever lane the cursor is actually over. Clicks are not
    // accepted, so they fall straight through to the button underneath.
    MouseArea {
      id: zoneHover
      anchors.fill: parent
      acceptedButtons: Qt.NoButton
      hoverEnabled: true
      onPositionChanged: root.updateZone(mouseX)
      onEntered: root.updateZone(mouseX)
      onExited: {
        root.hoverZone = root.zoneNone
        if (root.bar) root.bar.hideTooltip(root)
      }
    }

    onPressed: function(code) {
      // The button hides its own tooltip on press, but ours is registered
      // against the widget, so it has to be dismissed by hand or it hangs over
      // the panel that just opened. Clearing the zone re-arms the next hover.
      if (root.bar) root.bar.hideTooltip(root)
      root.hoverZone = root.zoneNone
      if (code === Qt.MiddleButton) { if (root.svc) { root.svc.refreshLimits(); root.svc.collect(); root.svc.pollLocal() } }
      else if (code === Qt.RightButton) {
        // Right click answers the warning and nothing else. Choosing what the
        // strip shows moved to SETUP in the cockpit (Fred, 2026-09-20), where
        // every option lives together instead of hiding behind a button most
        // people never press.
        root.acknowledgePace()
      }
      else {
        // The click that opens the cockpit is also the answer to whatever the
        // strip was warning about: you looked, so it stops shouting until the
        // next stage.
        root.acknowledgePace()
        root.toggleCockpit()
      }
    }
  }

  readonly property bool opened: panel.opened
  function open() { panel.controller.show(); if (svc) { svc.refreshLimits(); svc.collect(); svc.pollLocal() } }
  function close() { panel.controller.hide() }
  function toggle() { opened ? close() : open() }
  // Left click is always the cockpit, even if SETUP was the last thing open.
  function toggleCockpit() {
    if (opened && panel.mode === "cockpit") { close(); return }
    panel.mode = "cockpit"
    if (!opened) open()
  }
  // SETUP is a page of the cockpit, reached from its own button.
  function openSetup() {
    panel.mode = "setup"
    if (!opened) open()
  }
  function closeForPopoutSwitch() { close() }
  readonly property bool popoutSwitchClosing: false

  BurnPanel {
    id: panel
    widget: root
  }
}
