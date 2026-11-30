"""
Small web service (Render free web service):
  /a/<token>   the lead's free audit page (logs a view)
  /b/<token>   booking link -> Calendly (logs a click)
  /u/<token>   unsubscribe (confirm button, so email scanners can't unsubscribe people by accident)
  /log/<token>/<outcome>?k=KEY   one-click logging for LinkedIn / calls / bookings / wins
  /dashboard?k=KEY               what's working, by tier and channel
"""
import html
import json
from urllib.parse import quote

from flask import Flask, abort, redirect, request

import variants
from common import (CALENDLY_URL, COMPANY_NAME, COMPANY_SITE, DASHBOARD_KEY, SENDER_NAME, event, q, q1, x)

app = Flask(__name__)
e = html.escape

STATUS_FOR = {"booked": "booked", "won": "won", "lost": "lost", "call_interested": "interested",
              "linkedin_reply": "replied", "call_no": "lost"}
OUTCOMES = {"linkedin_sent", "linkedin_reply", "call_made", "call_interested", "call_no", "booked", "won", "lost"}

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
<p><a class='btn' href='/b/{e(token)}'>Book a free 15-minute call</a></p></div>
<p class='muted'>{e(SENDER_NAME)} · {e(COMPANY_NAME)} · {e(COMPANY_SITE)} ·
<a class='muted' href='/u/{e(token)}'>Don't contact me again</a></p>"""
    return page(f"{lead['name']} - free audit", body)


@app.get("/b/<token>")
def book(token):
    lead = lead_by_token(token)
    event(lead["id"], "booking_click")
    return redirect(f"{CALENDLY_URL}?utm_source=outreach&utm_content={quote(token)}", code=302)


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
    if not DASHBOARD_KEY or request.args.get("k") != DASHBOARD_KEY or outcome not in OUTCOMES:
        abort(403)
    lead = lead_by_token(token)
    event(lead["id"], outcome)
    if outcome in STATUS_FOR:
        x("UPDATE out_leads SET status=%s, updated_at=now() WHERE id=%s;", (STATUS_FOR[outcome], lead["id"]))
    return page("Logged", f"<h1>Logged: {e(outcome.replace('_', ' '))}</h1><p>{e(lead['name'])}</p>"
                f"<p><a class='btn' href='/dashboard?k={e(DASHBOARD_KEY)}'>Open dashboard</a></p>")


@app.get("/dashboard")
def dashboard():
    if not DASHBOARD_KEY or request.args.get("k") != DASHBOARD_KEY:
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
    html_parts = [f"<h1>Outreach</h1><p class='muted'>What's working, by tier and channel.</p>"
                  f"<div class='card'><table><tr><th>Tier</th><th class='num'>Leads</th><th class='num'>Contacted</th>"
                  f"<th class='num'>Positive</th><th class='num'>Booked</th><th class='num'>Won</th></tr>{rows}</table></div>"]
    stats = variants.stats()
    for tier in ("high", "mid", "low"):
        for channel in ("email", "linkedin", "phone"):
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
