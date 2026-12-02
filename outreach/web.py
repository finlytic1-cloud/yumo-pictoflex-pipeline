"""
Small web service (Render free web service):
  /a/<token>   the lead's free audit page (logs a view)
  /b/<token>   booking link -> Calendly (logs a click)
  /u/<token>   unsubscribe (confirm button, so email scanners can't unsubscribe people by accident)
  /log/<token>/<outcome>?k=KEY   one-click logging for LinkedIn / calls / bookings / wins
  /dashboard?k=KEY               what's working, by tier and channel
"""
import hmac
import html
import json
import re
import secrets
from urllib.parse import quote

from flask import Flask, abort, redirect, request

import variants
from common import (CALENDLY_URL, COMPANY_NAME, COMPANY_SITE, DASHBOARD_KEY, SENDER_NAME, TIERS, WHATSAPP_NUMBER,
                    event, q, q1, x)

app = Flask(__name__)


@app.after_request
def _security_headers(resp):
    """Basic hardening. no-referrer stops private ?k= dashboard links leaking to other sites."""
    resp.headers.setdefault("Referrer-Policy", "no-referrer")
    resp.headers.setdefault("X-Content-Type-Options", "nosniff")
    resp.headers.setdefault("X-Frame-Options", "DENY")
    resp.headers.setdefault("Strict-Transport-Security", "max-age=31536000")
    if request.args.get("k") or request.path.startswith(("/log/", "/dashboard", "/drafts")):
        resp.headers["X-Robots-Tag"] = "noindex, nofollow"
        resp.headers["Cache-Control"] = "no-store"
    return resp
e = html.escape

STATUS_FOR = {"booked": "booked", "won": "won", "lost": "lost", "call_interested": "interested",
              "linkedin_reply": "replied", "call_no": "lost", "whatsapp_reply": "replied",
              "whatsapp_stop": "unsubscribed"}
OUTCOMES = {"linkedin_sent", "linkedin_reply", "call_made", "call_interested", "call_no", "booked", "won", "lost",
            "whatsapp_sent", "whatsapp_reply", "whatsapp_stop"}

# Real client work only - shown on /work and linked from emails and audit pages.
CASE_STUDIES = [
    {"name": "Anytime Mobile Tyres 24/7", "where": "Mobile tyre repair · Harrow & Wembley",
     "link": "https://anytimetyreslondon.co.uk",
     "result": "150% more calls and business since the new site and listings went live",
     "did": ["Designed and built a new website, live at anytimetyreslondon.co.uk",
             "Listed the business on Apple Maps, Bing, Yell and local directories so more searches find it",
             "Look after hosting, security and updates every month"]},
    {"name": "London Quality Cleaners", "where": "Dry cleaner · Thornton Heath",
     "link": None,
     "did": ["Designed and built a new website",
             "Set up automatic text messages that tell customers when their order is ready to collect"]},
]

BASE_CSS = """
:root{--bg:#0b0b12;--card:#14141f;--line:#26263a;--fg:#ececf5;--muted:#9a9ab3;--accent:#9666ff;--good:#3ce196;--warn:#ffb347}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font:16px/1.55 Inter,system-ui,sans-serif}
.wrap{max-width:760px;margin:0 auto;padding:28px max(16px,env(safe-area-inset-left))}
h1{font-size:28px;line-height:1.2;margin:0 0 6px}h2{font-size:18px;margin:28px 0 10px}
.muted{color:var(--muted)}.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:18px;margin:12px 0}
.item{display:flex;gap:12px;align-items:flex-start;padding:10px 0;border-top:1px solid var(--line)}.item:first-child{border-top:0}
.dot{width:10px;height:10px;border-radius:50%;margin-top:8px;flex:none;background:var(--warn)}
.btn{display:inline-block;background:var(--accent);color:#fff;text-decoration:none;padding:12px 18px;border-radius:10px;font-weight:600;border:0;font-size:16px;cursor:pointer}
table{width:100%;border-collapse:collapse;font-size:14px}td,th{padding:7px 6px;border-bottom:1px solid var(--line);text-align:left}
th{color:var(--muted);font-weight:500}.num{text-align:right;font-variant-numeric:tabular-nums}
.bar{height:6px;background:var(--line);border-radius:3px}.bar i{display:block;height:6px;background:var(--good);border-radius:3px}
"""


def page(title: str, body: str) -> str:
    return (f"<!doctype html><html lang='en'><head><meta charset='utf-8'><meta name='viewport' "
            f"content='width=device-width,initial-scale=1'><title>{e(title)}</title><style>{BASE_CSS}</style></head>"
            f"<body><div class='wrap'>{body}</div></body></html>")


def lead_by_token(token: str) -> dict:
    lead = q1("SELECT * FROM out_leads WHERE token=%s;", (token,))
    if not lead:
        abort(404)
    return lead


@app.get("/health")
def health():
    return "ok"


@app.get("/a/<token>")
def audit_page(token):
    lead = lead_by_token(token)
    event(lead["id"], "audit_view", meta={"ua": request.headers.get("User-Agent", "")[:200]})
    a = lead.get("audit") or {}
    items = "".join(f"<div class='item'><span class='dot'></span><div>{e(f)}</div></div>" for f in a.get("findings", []))
    score = (f"<p class='muted'>Mobile speed score: <b>{a['mobile_score']}/100</b></p>"
             if a.get("mobile_score") is not None else "")
    body = f"""
<p class='muted'>{e(COMPANY_NAME)} · free audit</p>
<h1>{e(lead['name'])}</h1>
<p class='muted'>{e(lead['category'] or '')} · {e(lead['area'] or '')}</p>
<div class='card'><h2 style='margin-top:0'>What we found</h2>{items or '<p>Your basics look solid - the gains are in automation.</p>'}{score}</div>
<div class='card'><h2 style='margin-top:0'>What we'd do</h2>
<p>Fix the above, then set up the automations that answer enquiries instantly, book people in and ask happy
customers for reviews - so you win more work without more admin. Fixed price, agreed up front.</p>
<p style='display:flex;gap:10px;flex-wrap:wrap'><a class='btn' href='/b/{e(token)}'>Book a free 15-minute call</a>
<a class='btn' style='background:#1f9d55' href='/w/{e(token)}'>Chat on WhatsApp</a></p></div>
<p class='muted'>See what we've done for other local businesses: <a style='color:var(--accent)' href='/work'>recent work</a></p>
<p class='muted'>{e(SENDER_NAME)} · {e(COMPANY_NAME)} · {e(COMPANY_SITE)} ·
<a class='muted' href='/u/{e(token)}'>Don't contact me again</a></p>"""
    return page(f"{lead['name']} - free audit", body)


@app.get("/b/<token>")
def book(token):
    lead = lead_by_token(token)
    event(lead["id"], "booking_click")
    return redirect(f"{CALENDLY_URL}?utm_source=outreach&utm_content={quote(token)}", code=302)


@app.get("/w/<token>")
def whatsapp(token):
    lead = lead_by_token(token)
    event(lead["id"], "whatsapp_click")
    text = f"Hi {SENDER_NAME.split()[0]}, I've seen the free audit for {lead['name']} and I'd like to talk about it."
    return redirect(f"https://wa.me/{WHATSAPP_NUMBER}?text={quote(text)}", code=302)


@app.get("/work")
def work():
    cards = "".join(
        f"<div class='card'><h2 style='margin-top:0'>{e(c['name'])}</h2><p class='muted'>{e(c['where'])}</p>"
        + (f"<p style='font-size:22px;font-weight:700;color:var(--good);margin:4px 0 8px'>{e(c['result'])}</p>"
           if c.get("result") else "")
        + "".join(f"<div class='item'><span class='dot' style='background:var(--good)'></span><div>{e(d)}</div></div>"
                  for d in c["did"])
        + (f"<p style='margin-bottom:0'><a style='color:var(--accent)' href='{e(c['link'])}'>See the site</a></p>"
           if c["link"] else "") + "</div>"
        for c in CASE_STUDIES)
    body = (f"<p class='muted'>{e(COMPANY_NAME)} · recent work</p><h1>Local businesses we work with</h1>"
            f"<p class='muted'>Websites, listings and small automations that bring in and keep customers.</p>{cards}"
            f"<div class='card'><h2 style='margin-top:0'>Want the same for your business?</h2>"
            f"<p>Get a free audit of your website and Google listing. No obligation.</p>"
            f"<p><a class='btn' href='/free-audit?src=work'>Get my free audit</a></p></div>"
            f"<p class='muted'>{e(SENDER_NAME)} · {e(COMPANY_NAME)} · {e(COMPANY_SITE)}</p>")
    return page(f"{COMPANY_NAME} - recent work", body)


def _guess_tier(text: str) -> str:
    t = (text or "").lower()
    for tier in ("high", "mid", "low"):
        if any(qr in t for qr in TIERS[tier]["queries"]):
            return tier
    return "mid"


# One question at a time - much more likely to be finished than a full form.
# Without JavaScript every step shows at once, so it still works as a normal form.
QUIZ_HTML = """
<style>
.qz-bar{height:6px;background:var(--line);border-radius:3px;margin:4px 0 22px;overflow:hidden}
.qz-bar i{display:block;height:100%;width:0;background:var(--accent);transition:width .25s}
.qz-step h1{font-size:26px;margin-bottom:8px}
.qz-in{width:100%;padding:14px;border-radius:12px;border:1px solid var(--line);background:var(--bg);color:var(--fg);
  font:inherit;font-size:18px;margin:12px 0 6px}
.qz-chips{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:10px;margin:14px 0}
.qz-chip{padding:14px;border-radius:12px;border:1px solid var(--line);background:var(--card);color:var(--fg);
  font:inherit;text-align:left;cursor:pointer}
.qz-chip:hover,.qz-chip:focus-visible{border-color:var(--accent)}
.qz-nav{display:flex;gap:10px;align-items:center;flex-wrap:wrap;margin-top:12px}
.qz-back{background:none;border:0;color:var(--muted);font:inherit;cursor:pointer;padding:10px 4px}
.qz-skip{background:none;border:0;color:var(--accent);font:inherit;cursor:pointer;padding:10px 4px}
.qz-err{color:var(--warn);min-height:1.4em;margin:2px 0 0;font-size:14px}
.js .qz-step{display:none}.js .qz-step.on{display:block}
.qz-step{margin-bottom:26px}
</style>
<form method="post" id="qz" novalidate>
<input type="hidden" name="src" value="__SRC__">
<input name="company_url" tabindex="-1" autocomplete="off" style="position:absolute;left:-9999px" aria-hidden="true">
<div class="qz-bar" aria-hidden="true"><i id="qz-bar"></i></div>

<div class="qz-step" data-q="name">
  <h1>Get a free audit of your business</h1>
  <p class="muted">4 quick questions. We check your website, Google listing and reviews, then send you what we'd fix first.</p>
  <label for="qz-name"><b>What's your business called?</b></label>
  <input class="qz-in" id="qz-name" name="name" autocomplete="organization" required>
  <p class="qz-err"></p>
  <div class="qz-nav"><button class="btn" type="button" data-next>Next</button></div>
</div>

<div class="qz-step" data-q="category">
  <h1>What does it do?</h1>
  <p class="muted">Tap one, or type your own.</p>
  <div class="qz-chips">
    <button class="qz-chip" type="button" data-pick="trades">Trades &amp; repairs</button>
    <button class="qz-chip" type="button" data-pick="salon">Salon, barber or beauty</button>
    <button class="qz-chip" type="button" data-pick="dental practice">Dental or health clinic</button>
    <button class="qz-chip" type="button" data-pick="takeaway">Restaurant or takeaway</button>
    <button class="qz-chip" type="button" data-pick="solicitors">Law or accounting firm</button>
    <button class="qz-chip" type="button" data-pick="estate agent">Property or estate agent</button>
  </div>
  <input class="qz-in" id="qz-cat" name="category" placeholder="Something else? Type it here">
  <p class="qz-err"></p>
  <div class="qz-nav"><button class="btn" type="button" data-next>Next</button><button class="qz-back" type="button" data-back>Back</button></div>
</div>

<div class="qz-step" data-q="website">
  <h1>Do you have a website?</h1>
  <p class="muted">Just the address is fine, like yourbusiness.co.uk</p>
  <input class="qz-in" id="qz-site" name="website" inputmode="url" autocomplete="url" placeholder="yourbusiness.co.uk">
  <p class="qz-err"></p>
  <div class="qz-nav"><button class="btn" type="button" data-next>Next</button><button class="qz-skip" type="button" data-skip>I don't have one</button><button class="qz-back" type="button" data-back>Back</button></div>
</div>

<div class="qz-step" data-q="email">
  <h1>Where should we send it?</h1>
  <p class="muted">Your audit arrives within the hour. No spam, no obligation.</p>
  <input class="qz-in" id="qz-email" name="email" type="email" autocomplete="email" placeholder="you@yourbusiness.co.uk" required>
  <input class="qz-in" id="qz-phone" name="phone" type="tel" autocomplete="tel" placeholder="Mobile (optional, for WhatsApp)">
  <p class="qz-err"></p>
  <div class="qz-nav"><button class="btn" type="submit">Send my free audit</button><button class="qz-back" type="button" data-back>Back</button></div>
</div>
</form>
<p class="muted"><a style="color:var(--accent)" href="__WORK__">See what we've done for other local businesses</a> · __SITE__</p>
<script>
(function(){
  var f=document.getElementById('qz'),steps=[].slice.call(f.querySelectorAll('.qz-step')),i=0,bar=document.getElementById('qz-bar');
  document.documentElement.classList.add('js');
  function show(n){i=Math.max(0,Math.min(n,steps.length-1));steps.forEach(function(s,k){s.classList.toggle('on',k===i)});
    bar.style.width=((i+1)/steps.length*100)+'%';var inp=steps[i].querySelector('.qz-in');if(inp)setTimeout(function(){inp.focus()},30)}
  function err(msg){steps[i].querySelector('.qz-err').textContent=msg||''}
  function ok(){var q=steps[i].dataset.q;
    if(q==='name'&&!f.name.value.trim()){err('Please add your business name.');return false}
    if(q==='email'&&!/^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$/.test(f.email.value.trim())){err('Please check your email address.');return false}
    err('');return true}
  f.addEventListener('click',function(ev){var t=ev.target;
    if(t.dataset.pick){f.category.value=t.dataset.pick;show(i+1)}
    else if(t.hasAttribute('data-next')){if(ok())show(i+1)}
    else if(t.hasAttribute('data-skip')){f.website.value='';show(i+1)}
    else if(t.hasAttribute('data-back')){show(i-1)}});
  f.addEventListener('keydown',function(ev){if(ev.key==='Enter'&&ev.target.classList.contains('qz-in')&&i<steps.length-1){ev.preventDefault();if(ok())show(i+1)}});
  f.addEventListener('submit',function(ev){if(!ok()){ev.preventDefault();return}
    if(!f.name.value.trim()){ev.preventDefault();show(0);err('Please add your business name.')}});
  show(0);
})();
</script>
"""


@app.route("/free-audit", methods=["GET", "POST"])
def free_audit():
    src = re.sub(r"[^a-z0-9_-]", "", (request.values.get("src") or "")[:30].lower())
    if request.method == "POST":
        f = request.form
        name, site, mail = (f.get("name") or "").strip()[:120], (f.get("website") or "").strip()[:200], (f.get("email") or "").strip()[:200]
        if f.get("company_url"):        # honeypot - bots fill every field
            return page("Thanks", "<h1>Thanks.</h1>")
        if not name or not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", mail):
            return page("Free audit", "<h1>Almost there</h1><p>Please add your business name and a valid email.</p>"
                        "<p><a class='btn' href='/free-audit'>Back</a></p>"), 400
        if site and not site.startswith("http"):
            site = "https://" + site
        token = secrets.token_urlsafe(9)
        what = (f.get("category") or "").strip()[:120]
        x("""INSERT INTO out_leads (place_id, name, tier, category, area, website, phone, email, email_ok, audit, token,
                                    status, channel_hint)
             VALUES (%s,%s,%s,%s,'Inbound',%s,%s,%s,FALSE,%s,%s,'inbound','inbound');""",
          ("inbound:" + token, name, _guess_tier(what), what, site or None, (f.get("phone") or "").strip()[:40] or None,
           mail.lower(), json.dumps({"source": src or "direct"}), token))
        return page("Thanks", f"<h1>Thanks, {e(name)}.</h1><p>Your free audit will be in your inbox within the hour, "
                    f"from {e(SENDER_NAME)} at {e(COMPANY_NAME)}.</p>")
    body = (f"<p class='muted'>{e(COMPANY_NAME)} · free audit</p>"
            + QUIZ_HTML.replace("__SRC__", e(src)).replace("__WORK__", "/work").replace("__SITE__", e(COMPANY_SITE)))
    return page(f"Free audit - {COMPANY_NAME}", body)


@app.route("/u/<token>", methods=["GET", "POST"])
def unsubscribe(token):
    lead = lead_by_token(token)
    if request.method == "POST":
        if lead.get("email"):
            x("INSERT INTO out_suppression (email, reason) VALUES (%s,'unsubscribe') ON CONFLICT DO NOTHING;",
              (lead["email"],))
        x("UPDATE out_leads SET status='unsubscribed', updated_at=now() WHERE id=%s;", (lead["id"],))
        event(lead["id"], "unsubscribe")
        return page("Unsubscribed", "<h1>Done.</h1><p>You won't hear from us again. Sorry for the interruption.</p>")
    return page("Unsubscribe", f"<h1>Stop emails to {e(lead['name'])}?</h1>"
                f"<form method='post'><button class='btn' type='submit'>Yes, unsubscribe</button></form>")


@app.get("/log/<token>/<outcome>")
def log_outcome(token, outcome):
    if not DASHBOARD_KEY or not hmac.compare_digest(request.args.get("k", ""), DASHBOARD_KEY) or outcome not in OUTCOMES:
        abort(403)
    lead = lead_by_token(token)
    event(lead["id"], outcome)
    if outcome in STATUS_FOR:
        x("UPDATE out_leads SET status=%s, updated_at=now() WHERE id=%s;", (STATUS_FOR[outcome], lead["id"]))
    return page("Logged", f"<h1>Logged: {e(outcome.replace('_', ' '))}</h1><p>{e(lead['name'])}</p>"
                f"<p><a class='btn' href='/dashboard?k={e(DASHBOARD_KEY)}'>Open dashboard</a></p>")


@app.get("/dashboard")
def dashboard():
    if not DASHBOARD_KEY or not hmac.compare_digest(request.args.get("k", ""), DASHBOARD_KEY):
        abort(403)
    funnel = q("""SELECT tier,
            COUNT(*) AS leads,
            COUNT(*) FILTER (WHERE status NOT IN ('new','ready','skipped')) AS contacted,
            COUNT(*) FILTER (WHERE status IN ('interested','booked','won')) AS positive,
            COUNT(*) FILTER (WHERE status IN ('booked','won')) AS booked,
            COUNT(*) FILTER (WHERE status='won') AS won
        FROM out_leads GROUP BY tier ORDER BY CASE tier WHEN 'high' THEN 0 WHEN 'mid' THEN 1 ELSE 2 END;""")
    rows = "".join(f"<tr><td>{e(f['tier'])}</td><td class='num'>{f['leads']}</td><td class='num'>{f['contacted']}</td>"
                   f"<td class='num'>{f['positive']}</td><td class='num'>{f['booked']}</td><td class='num'>{f['won']}</td></tr>"
                   for f in funnel)
    html_parts = [f"<h1>Outreach</h1><p class='muted'>What's working, by tier and channel. <a href='/drafts?k={e(DASHBOARD_KEY)}' style='color:var(--accent)'>Read the emails</a></p>"
                  f"<div class='card'><table><tr><th>Tier</th><th class='num'>Leads</th><th class='num'>Contacted</th>"
                  f"<th class='num'>Positive</th><th class='num'>Booked</th><th class='num'>Won</th></tr>{rows}</table></div>"]
    stats = variants.stats()
    for tier in ("high", "mid", "low"):
        for channel in ("email", "whatsapp", "linkedin", "phone"):
            vs = [s for s in stats if s["tier"] == tier and s["channel"] == channel]
            if not vs or not any(s["tried"] for s in vs):
                continue
            best = max((s["wins"] / s["tried"]) if s["tried"] else 0 for s in vs) or 1
            trs = "".join(
                f"<tr><td>{e(s['name'])}{'' if s['active'] else ' <span class=muted>(retired)</span>'}"
                f"<div class='muted' style='font-size:12px'>{e((s['spec'] or {}).get('angle', ''))}</div></td>"
                f"<td class='num'>{s['tried']}</td><td class='num'>{s['replies']}</td><td class='num'>{s['wins']}</td>"
                f"<td style='width:90px'><div class='bar'><i style='width:{(s['wins']/s['tried'] if s['tried'] else 0)/best*100:.0f}%'></i></div></td></tr>"
                for s in sorted(vs, key=lambda s: -((s['wins'] / s['tried']) if s['tried'] else 0)))
            html_parts.append(f"<h2>{tier.title()} · {channel}</h2><div class='card'><table><tr><th>Approach</th>"
                              f"<th class='num'>Tried</th><th class='num'>Replies</th><th class='num'>Wins</th><th></th></tr>"
                              f"{trs}</table></div>")
    hot = q("""SELECT name, tier, category, area, status, email, phone, updated_at FROM out_leads
               WHERE status IN ('interested','booked') ORDER BY updated_at DESC LIMIT 20;""")
    if hot:
        html_parts.append("<h2>Hot leads</h2><div class='card'>" + "".join(
            f"<div class='item'><span class='dot' style='background:var(--good)'></span><div><b>{e(h['name'])}</b> "
            f"<span class='muted'>· {e(h['tier'])} · {e(h['category'] or '')}, {e(h['area'] or '')} · {e(h['status'])}</span>"
            f"<div class='muted'>{e(h['email'] or '')} {e(h['phone'] or '')}</div></div></div>" for h in hot) + "</div>")
    learn = q1("SELECT summary, created_at FROM out_learnings ORDER BY id DESC LIMIT 1;")
    if learn:
        html_parts.append(f"<h2>Latest weekly report</h2><div class='card'><pre style='white-space:pre-wrap;"
                          f"font:13px/1.5 ui-monospace,monospace;margin:0'>{e(learn['summary'])}</pre></div>")
    return page("Outreach dashboard", "".join(html_parts))


@app.get("/drafts")
def drafts():
    """Every email the system has written (drafted in test mode, or sent), newest first."""
    if not DASHBOARD_KEY or not hmac.compare_digest(request.args.get("k", ""), DASHBOARD_KEY):
        abort(403)
    rows = q("""SELECT m.subject, m.body, m.status, m.step, m.to_email, m.created_at, l.name, l.tier, l.category,
                       l.area, l.token, v.name AS variant
                FROM out_messages m JOIN out_leads l ON l.id = m.lead_id LEFT JOIN out_variants v ON v.id = m.variant_id
                WHERE m.channel = 'email' ORDER BY m.id DESC LIMIT 50;""")
    cards = "".join(
        f"<div class='card'><div class='muted' style='font-size:13px'>{e(r['tier'])} · {e(r['category'] or '')}, "
        f"{e(r['area'] or '')} · style: <b>{e(r['variant'] or '-')}</b> · {e(r['status'])}"
        f"{' · follow-up ' + str(r['step']) if r['step'] else ''}</div>"
        f"<h2 style='margin:8px 0 2px'>{e(r['name'])}</h2>"
        f"<div class='muted'>To: {e(r['to_email'] or '')}</div>"
        f"<p><b>Subject:</b> {e(r['subject'] or '')}</p>"
        f"<pre style='white-space:pre-wrap;font:15px/1.55 Inter,system-ui,sans-serif;margin:0'>{e(r['body'] or '')}</pre>"
        f"<p style='margin-bottom:0'><a href='/a/{e(r['token'])}' style='color:var(--accent)'>Their audit page</a></p></div>"
        for r in rows)
    return page("Outreach drafts", f"<h1>Emails</h1><p class='muted'>Newest first. In test mode these are drafts "
                f"only - nothing has been sent. <a href='/dashboard?k={e(DASHBOARD_KEY)}' style='color:var(--accent)'>"
                f"Dashboard</a></p>{cards or '<p>No emails yet.</p>'}")
