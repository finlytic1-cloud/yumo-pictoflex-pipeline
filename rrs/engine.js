/* Revenue Recovery System rules engine. No network, no real messages: the host page decides what "send" means.
   Every action has a key, so the same event arriving twice does nothing the second time. */
function RRS(opts) {
  const MIN = 6e4, DAY = 864e5;
  const S = { now: opts.now, paused: false, down: false, n: 0, people: [], msgs: [], quotes: [], visits: [], queue: [], log: [], tasks: [], seen: {} };
  const W = Object.assign({
    enquiry: "Hi {first}, thanks for asking {firm} about your {job}. {who} will call you {when}. To help us get going, roughly how big is the room, and when would you like it done? Reply STOP to opt out.",
    missed: "Hi, sorry we missed your call, we're probably on a job. It's {firm}. Text us what you need and we'll ring you back {when}. Reply STOP to opt out.",
    follow1: "Hi {first}, it's {who} at {firm}. Did the quote for your {job} come through all right? Happy to go through anything in it. Reply STOP to opt out.",
    follow2: "Hi {first}, just checking whether you've had a chance to look at the {job} quote. Is there anything you'd like changed? Reply STOP to opt out.",
    follow3: "Hi {first}, last message from me about the {job} quote. Shall I keep it open for you, or close it? Either is fine. Reply STOP to opt out.",
    visit: "Hi {first}, you're booked in for {slot}. Reply CHANGE if you need another time.",
    remind: "Hi {first}, a reminder that {who} is visiting tomorrow at {time} to measure up. Reply CHANGE if that no longer works.",
    stop: "You won't get any more messages from us about this. Thanks, {firm}."
  }, opts.words || {});
  const R = Object.assign({ firm: "", owner: "", open: 8, close: 18, follow: [2, 5, 10], sundays: false }, opts.rules || {});
  const D = t => new Date(t), at = (t, h, m) => { const d = D(t); d.setHours(h, m || 0, 0, 0); return +d; };
  const person = id => S.people.find(p => p.id === id), quote = id => S.quotes.find(q => q.id === id), id = p => p + (++S.n);
  const note = (type, text, who, extra) => S.log.push(Object.assign({ t: S.now, type, text, who }, extra));
  const working = t => { let d = D(t); while (d.getDay() === 0 && !R.sundays) d = D(+d + DAY); return +d; };
  const open = t => { const h = D(t).getHours(); return h >= R.open && h < R.close && (R.sundays || D(t).getDay() !== 0); };
  function when() {
    if (open(S.now) && D(S.now).getHours() < R.close - 1) return "within the hour";
    const today = D(S.now).getHours() < R.open && working(S.now) === S.now;
    const d = today ? S.now : working(S.now + DAY);
    return today ? "this morning" : d - S.now < 1.5 * DAY ? "tomorrow morning" : "on " + D(d).toLocaleDateString("en-GB", { weekday: "long" }) + " morning";
  }
  const clock = t => D(t).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" });
  const slotText = t => D(t).toLocaleDateString("en-GB", { weekday: "long", day: "numeric", month: "long" }) + " at " + clock(t);
  const fill = (k, p, x) => W[k].replace(/\{(\w+)\}/g, (_, w) => ({ first: (p.name || "").split(" ")[0], firm: R.firm, who: R.owner, job: p.job || "job", when: when() }[w]) ?? (x || {})[w] ?? "");
  function queue(t, key, kind, pid, x) { if (S.seen[key]) return false; S.seen[key] = 1; S.queue.push(Object.assign({ t, key, kind, pid, tries: 0 }, x)); return true; }
  function send(q) {      // rules are checked again at the moment of sending, not when it was planned
    const p = person(q.pid), Q = q.qid && quote(q.qid), V = q.vid && S.visits.find(v => v.id === q.vid);
    if (p.stopped && q.kind !== "stop") return note("held", "Not sent: " + p.name + " asked us to stop", p.id);
    if (Q && Q.status !== "open") return;
    if (V && V.status !== "booked") return;
    if (S.paused && q.kind !== "stop") { S.queue.push(q); q.t = S.now + 30 * MIN; q.held = 1; return; }
    if (S.down) {
      if (++q.tries >= 3) { task("Text to " + p.name + " failed three times. Ring them instead.", p.id, "fail:" + q.key); return note("failed", "Message to " + p.name + " failed 3 times. You were told to ring.", p.id); }
      q.t = S.now + 5 * MIN; S.queue.push(q); return note("retry", "Message to " + p.name + " didn't go. Trying again in 5 minutes.", p.id);
    }
    S.msgs.push({ t: S.now, pid: p.id, dir: "out", text: fill(q.kind, p, q.x), kind: q.kind });
    if (Q) Q.sent++;
    note("sent", { enquiry: "Answered " + p.name + "'s enquiry", missed: "Texted back the missed call from " + p.name, visit: "Confirmed " + p.name + "'s visit", remind: "Reminded " + p.name + " about the visit", stop: "Confirmed " + p.name + "'s opt-out" }[q.kind] || "Followed up " + p.name + "'s quote (" + q.kind.slice(-1) + " of " + R.follow.length + ")", p.id, { kind: q.kind });
  }
  function task(text, pid, key) { if (key && S.seen["task:" + key]) return; if (key) S.seen["task:" + key] = 1; S.tasks.push({ id: id("t"), t: S.now, text, pid, done: false }); }
  function run() { for (let g = 0; g < 500; g++) { S.queue.sort((a, b) => a.t - b.t); if (!S.queue.length || S.queue[0].t > S.now) return; send(S.queue.shift()); } }
  function find(phone, name) { return S.people.find(p => p.phone && p.phone === phone) || null; }
  function add(o) { const p = { id: id("p"), name: o.name || "Unknown caller", phone: o.phone || "", job: o.job || "job", stopped: false, stage: "New", since: S.now }; S.people.push(p); return p; }
  const endQuotes = (pid, status, why) => S.quotes.filter(q => q.pid === pid && q.status === "open").forEach(q => { q.status = status; q.why = why; q.closed = S.now; });

  const api = {
    S, R, W, person, slotText, clock,
    enquiry(o) {
      if (o.key && S.seen["in:" + o.key]) return null; if (o.key) S.seen["in:" + o.key] = 1;
      let p = find(o.phone); if (!p) p = add(o); else if (o.name && p.name === "Unknown caller") { p.name = o.name; p.job = o.job || p.job; }
      S.msgs.push({ t: S.now, pid: p.id, dir: "in", text: o.text || "I'd like a quote for a " + p.job + ".", via: "Website form" });
      note("enquiry", "New enquiry from " + p.name, p.id); task("Ring " + p.name + " about the " + p.job, p.id, "ring:" + p.id + ":" + S.n);
      queue(S.now, "enq:" + (o.key || p.id + ":" + S.n), "enquiry", p.id); run(); return p;
    },
    missed(o) {
      if (o.key && S.seen["in:" + o.key]) return null; if (o.key) S.seen["in:" + o.key] = 1;
      const p = find(o.phone) || add(o); S.msgs.push({ t: S.now, pid: p.id, dir: "call", text: "Missed call" }); note("missed", "Missed call from " + p.name, p.id);
      task("Ring back " + p.name, p.id, "back:" + p.id + ":" + D(S.now).toDateString());
      if (!p.textedBack || S.now - p.textedBack > DAY) { p.textedBack = S.now; queue(S.now, "miss:" + p.id + ":" + S.now, "missed", p.id); }     // one text a day, however often they ring
      run(); return p;
    },
    quote(pid, amount) {
      const p = person(pid); if (S.quotes.some(q => q.pid === pid && q.status === "open")) return null;
      const q = { id: id("q"), pid, amount, t: S.now, status: "open", sent: 0, due: [] }; S.quotes.push(q); p.stage = "Quoted";
      R.follow.forEach((d, i) => { const t = working(at(S.now + d * DAY, 10)); q.due.push(t); queue(t, "fol:" + q.id + ":" + i, "follow" + (i + 1), pid, { qid: q.id }); });
      S.msgs.push({ t: S.now, pid, dir: "quote", text: "Quote sent: £" + amount.toLocaleString("en-GB") }); note("quote", "Quote sent to " + p.name, pid); return q;
    },
    slots() { const out = []; for (let d = 1; out.length < 3 && d < 14; d++) for (const h of [9, 14]) { const t = at(S.now + d * DAY, h); if (working(t) === t && !S.visits.some(v => v.status === "booked" && Math.abs(v.t - t) < 2 * 36e5) && out.length < 3) out.push(t); } return out; },
    book(pid, t) {
      const p = person(pid); if (p.stopped || S.visits.some(v => v.status === "booked" && Math.abs(v.t - t) < 2 * 36e5)) return null;
      S.visits.filter(v => v.pid === pid && v.status === "booked").forEach(v => { v.status = "moved"; });
      const v = { id: id("v"), pid, t, status: "booked" }; S.visits.push(v); if (p.stage === "New" || p.stage === "Talking") p.stage = "Visit booked"; note("visit", "Visit booked with " + p.name + ", " + slotText(t), pid);
      queue(S.now, "vis:" + v.id, "visit", pid, { vid: v.id, x: { slot: slotText(t) } }); if (at(t - DAY, 17) > S.now) queue(at(t - DAY, 17), "rem:" + v.id, "remind", pid, { vid: v.id, x: { time: clock(t) } }); run(); return v;
    },
    reply(pid, text) {
      const p = person(pid), s = " " + text.toLowerCase().replace(/[^a-z' ]/g, " ").replace(/\s+/g, " ") + " "; S.msgs.push({ t: S.now, pid, dir: "in", text }); const has = r => r.test(s); let c;
      if (/^\s*(stop|unsubscribe)\W*$/i.test(text) || has(/ (stop (texting|messaging|contacting)|unsubscribe|leave me alone|don'?t (contact|text|message)) /)) c = "stop";
      else if (has(/ (change|reschedule|another time|can'?t make) /)) c = "change";
      else if (has(/ (not (yet|now|ready|sure)|next (month|year)|later|few (weeks|months)|still thinking|need (more )?time|wait) /)) c = "later";
      else if (has(/ (no thanks|no thank you|not interested|gone with|went with|someone else|too expensive|too much|over budget|cancel|close it) /)) c = "no";
      else if (has(/ (yes please go ahead|go ahead|let'?s do it|happy to proceed|accept|book (me|us) in|when can you start|yes) /) && !text.includes("?")) c = "yes";
      else c = "ask";
      note("reply", p.name + " replied", pid, { cls: c });
      if (c === "stop") { p.stopped = true; p.stage = "Opted out"; endQuotes(pid, "stopped", "Opted out"); S.visits.filter(v => v.pid === pid && v.status === "booked").forEach(() => task(p.name + " opted out but has a visit booked. Ring to check.", pid, "optv:" + pid)); queue(S.now, "stop:" + pid, "stop", pid); }
      else if (c === "yes") { const had = S.quotes.some(q => q.pid === pid && q.status === "open"); endQuotes(pid, "accepted", ""); p.stage = had ? "Wants to go ahead" : "Talking"; task((had ? p.name + " wants to go ahead. Ring to agree a start date and deposit." : p.name + " said yes. Ring them."), pid); }
      else if (c === "no") { endQuotes(pid, "lost", /expensive|too much|budget/i.test(text) ? "Price" : /gone with|went with|someone else/i.test(text) ? "Chose another firm" : "Not interested"); p.stage = "Lost"; }
      else if (c === "later") { endQuotes(pid, "waiting", "Asked for more time"); p.stage = "Waiting"; task(p.name + " needs more time. Agree a date to speak.", pid); }
      else if (c === "change") { S.visits.filter(v => v.pid === pid && v.status === "booked").forEach(v => { v.status = "change"; }); task(p.name + " needs a different visit time. Ring to rebook.", pid); }
      else { endQuotes(pid, "talking", "They asked a question"); if (p.stage !== "Visit booked") p.stage = "Talking"; task("Answer " + p.name + ": \"" + text.slice(0, 80) + "\"", pid); }
      run(); return c;
    },
    done(tid) { const t = S.tasks.find(x => x.id === tid); if (t) t.done = true; },
    pause(on) { S.paused = on; note("switch", on ? "Paused: nothing will be sent" : "Running again"); if (!on) { S.queue.filter(q => q.held).forEach(q => { q.t = S.now; q.held = 0; }); run(); } },
    outage(on) { S.down = on; note("switch", on ? "Text service down (test)" : "Text service working again"); },
    skip(ms) { const end = S.now + ms; for (let g = 0; g < 2000; g++) { S.queue.sort((a, b) => a.t - b.t); if (!S.queue.length || S.queue[0].t > end) break; S.now = Math.max(S.now, S.queue[0].t); run(); } S.now = end; run(); },
    report() {
      const c = f => S.log.filter(f).length, k = x => c(e => e.type === "sent" && e.kind === x), qs = s => S.quotes.filter(q => q.status === s).length;
      return { enquiries: c(e => e.type === "enquiry"), answered: k("enquiry"), missed: c(e => e.type === "missed"), textedBack: k("missed"), quotes: S.quotes.length, followUps: c(e => e.type === "sent" && /^follow/.test(e.kind)), replies: c(e => e.type === "reply"), ahead: qs("accepted"), lost: qs("lost"), waiting: qs("waiting") + qs("talking"), open: qs("open"), visits: S.visits.filter(v => v.status === "booked").length, optOuts: S.people.filter(p => p.stopped).length, failures: c(e => e.type === "failed") };
    }
  };
  return api;
}
if (typeof module !== "undefined") module.exports = RRS;
