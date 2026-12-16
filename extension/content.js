// Meet's class names change often, so this avoids them. Each participant tile carries
// data-participant-id, and while someone talks the audio-level indicator inside their tile
// keeps changing its classes. The tile with the most recent burst of changes is the speaker.
const BURST = 3;          // class changes needed inside the window
const WINDOW_MS = 800;
const SILENCE_MS = 1500;  // no burst this long: report silence

const changes = new Map(); // tile -> recent change times
let current = null;
let lastBurst = 0;

new MutationObserver((mutations) => {
  const now = Date.now();
  for (const m of mutations) {
    const tile = m.target.closest?.("[data-participant-id]");
    if (!tile || m.target.tagName === "VIDEO") continue;
    const times = (changes.get(tile) || []).filter((t) => now - t < WINDOW_MS);
    times.push(now);
    changes.set(tile, times);
  }
}).observe(document.body, { attributes: true, attributeFilter: ["class"], subtree: true });

// Tiles also hold tooltips and button labels as text ("Pin X to your main screen", "Zoom in",
// "You're continuously framed"); none of those is a name.
const NOT_A_NAME = /\b(you|your|you’re|you're|pin|unpin|zoom|framed|video|screen|presentation)\b|[.?!]$/i;
const SELF_HINT = /\(You\)|continuously framed|Others might still see/;

function nameOf(tile) {
  const self = Boolean(tile.querySelector("[data-self-name]")) || SELF_HINT.test(tile.innerText);
  // Icon ligatures such as "mic_off" or "more_vert" show up as text too.
  const name = tile.innerText.split("\n")
    .map((s) => s.trim().replace(/\s*\((Presentation|You)\)$/i, ""))
    .find((s) => s && s.length < 60 && !/^[a-z_]+$/.test(s) && !NOT_A_NAME.test(s));
  return name ? { name, self } : null;
}

function report(change) {
  const key = change.name + "|" + change.self;
  if (key === current) return;
  current = key;
  chrome.runtime.sendMessage({ t: Date.now(), ...change, meet: location.pathname.slice(1) });
}

setInterval(() => {
  const now = Date.now();
  let best = null, bestCount = 0;
  for (const [tile, times] of changes) {
    if (!tile.isConnected) { changes.delete(tile); continue; }
    const recent = times.filter((t) => now - t < WINDOW_MS).length;
    if (recent > bestCount) { best = tile; bestCount = recent; }
  }
  if (best && bestCount >= BURST) {
    lastBurst = now;
    const who = nameOf(best);
    if (who) report(who);
  } else if (now - lastBurst > SILENCE_MS) {
    report({ name: "", self: false });
  }
}, 250);
