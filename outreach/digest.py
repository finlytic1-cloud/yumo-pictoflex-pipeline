"""
Morning digest (weekdays): today's LinkedIn messages and phone calls for you to do,
each with a one-click link to log what happened so the system can learn from it.
"""
import re
from urllib.parse import quote, quote_plus

import compose
import variants
from common import DASHBOARD_KEY, PUBLIC_URL, log, q, x
from inbox import notify

LINKEDIN_PER_DAY = 8
CALLS_PER_DAY = 8
WHATSAPP_PER_DAY = 6
WHATSAPP_SOLE_TRADERS_PER_DAY = 3     # Ronak's choice: allowed, but kept low (needs consent under PECR; risk accepted)


def uk_mobile(phone: str | None) -> str | None:
    """'07405 644371' -> '447405644371'; None for landlines."""
    d = re.sub(r"\D", "", phone or "")
    if d.startswith("447") and len(d) == 12:
        return d
    if d.startswith("07") and len(d) == 11:
        return "44" + d[1:]
    return None


def _log_links(lead: dict, outcomes: list[str]) -> str:
    if not PUBLIC_URL:
        return ""
    return "  Log: " + " | ".join(f"{o}: {PUBLIC_URL}/log/{lead['token']}/{o}?k={DASHBOARD_KEY}" for o in outcomes)


def _try(fn, lead):
    try:
        return fn()
    except Exception as exc:  # noqa: BLE001  one bad lead must never sink the whole list
        log.error("Digest: skipped %s: %s", lead["name"], exc)
        return None


def build() -> tuple[str, list]:
    """Returns the email text and the database writes to make once it has actually been delivered."""
    variants.ensure_seeded()
    parts, writes = [], []

    def remember(lead, channel, v, body):
        writes.append((lead["id"], channel, v["id"], body))

    li = q("""SELECT * FROM out_leads WHERE status='ready' AND channel_hint='linkedin'
              ORDER BY CASE tier WHEN 'high' THEN 0 WHEN 'mid' THEN 1 ELSE 2 END, created_at LIMIT %s;""",
           (LINKEDIN_PER_DAY,))
    items = []
    for lead in li:
        v = variants.pick(lead["tier"], "linkedin")
        note = _try(lambda: compose.linkedin(lead, v), lead)
        if not note:
            continue
        search = "https://www.google.com/search?q=" + quote_plus(f'site:linkedin.com/in "{lead["name"]}" (owner OR director OR founder OR partner)')
        remember(lead, "linkedin", v, note)
        items.append(f"• {lead['name']} ({lead['tier']}, {lead['category']}, {lead['area']})\n  Find them: {search}\n"
                     f"  Note: {note}\n{_log_links(lead, ['linkedin_sent', 'linkedin_reply', 'booked'])}\n")
    if items:
        parts += ["LINKEDIN - send these connection notes to the owner/director\n"] + items

    # WhatsApp: registered companies first, plus a few sole traders a day (kept low on purpose).
    taken = {w[0] for w in writes}
    pool = [l for l in q("""SELECT * FROM out_leads WHERE status='ready'
                            AND channel_hint IN ('phone','linkedin') AND phone IS NOT NULL
                            ORDER BY CASE tier WHEN 'high' THEN 0 WHEN 'mid' THEN 1 ELSE 2 END, created_at LIMIT 200;""")
            if uk_mobile(l["phone"]) and l["id"] not in taken]
    companies = [l for l in pool if l.get("company_number")]
    sole = [l for l in pool if not l.get("company_number")][:WHATSAPP_SOLE_TRADERS_PER_DAY]
    wa = (companies + sole)[:WHATSAPP_PER_DAY + WHATSAPP_SOLE_TRADERS_PER_DAY]
    items = []
    for lead in wa:
        v = variants.pick(lead["tier"], "whatsapp")
        msg = _try(lambda: compose.whatsapp(lead, v), lead)
        if not msg:
            continue
        remember(lead, "whatsapp", v, msg)
        items.append(f"• {lead['name']} ({lead['tier']}, {lead['category']}, {lead['area']})\n"
                     f"  Open WhatsApp: https://wa.me/{uk_mobile(lead['phone'])}?text={quote(msg)}\n"
                     f"  Message: {msg}\n{_log_links(lead, ['whatsapp_sent', 'whatsapp_reply', 'whatsapp_stop', 'booked'])}\n")
    if items:
        parts += ["\nWHATSAPP - tap the link, check the message, press send\n"] + items

    calls = [l for l in q("""SELECT * FROM out_leads WHERE status='ready' AND channel_hint='phone' AND phone IS NOT NULL
                             ORDER BY created_at LIMIT %s;""", (CALLS_PER_DAY + WHATSAPP_PER_DAY,))
             if l["id"] not in {w[0] for w in writes}][:CALLS_PER_DAY]
    items = []
    for lead in calls:
        v = variants.pick(lead["tier"], "phone")
        script = _try(lambda: compose.call_script(lead, v), lead)
        if not script:
            continue
        remember(lead, "phone", v, script)
        follow = ""
        mob = uk_mobile(lead["phone"])
        if mob and PUBLIC_URL:   # only once they've said "send me the details" on the call - that's their consent
            wa_text = (f"Hi, it's Ronak from Pictoflex Labs - thanks for the chat. As promised, here's the free audit "
                       f"for {lead['name']}: {PUBLIC_URL}/a/{lead['token']}\nHappy to talk it through whenever suits.")
            follow = f"  If they say 'send me details', WhatsApp it: https://wa.me/{mob}?text={quote(wa_text)}\n"
        items.append(f"• {lead['name']} - {lead['phone']} ({lead['category']}, {lead['area']})\n{script}\n{follow}"
                     f"{_log_links(lead, ['call_made', 'call_interested', 'call_no', 'whatsapp_sent', 'booked'])}\n")
    if items:
        parts += ["\nCALLS - best between 10-12 or 2-4\n"] + items
    return "\n".join(parts), writes


def run() -> None:
    text, writes = build()
    if not text.strip():
        log.info("Digest: nothing to send today")
        return
    if not notify("Today's LinkedIn, WhatsApp & calls", text):
        log.error("Digest not delivered - leads stay in the queue for tomorrow")
        return
    for lead_id, channel, variant_id, body in writes:      # only now: you actually have the list
        x("""INSERT INTO out_messages (lead_id, channel, variant_id, step, body, status)
             VALUES (%s,%s,%s,0,%s,'drafted');""", (lead_id, channel, variant_id, body))
        x("UPDATE out_leads SET status='contacted', updated_at=now() WHERE id=%s;", (lead_id,))
    import datetime as dt, json
    x("INSERT INTO out_state (key, value) VALUES ('digest_date', %s) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;",
      (json.dumps({"date": dt.date.today().isoformat()}),))
    log.info("Digest delivered: %d items (%d chars)", len(writes), len(text))


def sent_today() -> bool:
    import datetime as dt
    from common import q1
    row = q1("SELECT value FROM out_state WHERE key='digest_date';")
    return bool(row and row["value"].get("date") == dt.date.today().isoformat())
