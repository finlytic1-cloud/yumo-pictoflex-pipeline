"""
Morning digest (weekdays): today's WhatsApp messages only - the one part of the email Ronak actually uses.
Leads from the three Road to £10k test niches (accountants, letting & property agents, trade firms) come first,
and each message opens with that niche's discovery question. Every lead has one-tap links to log what happened,
so the system learns which openers work.
"""
import os
import re
from urllib.parse import quote

import compose
import variants
from common import DASHBOARD_KEY, NICHES, PUBLIC_URL, log, niche_of, q, x
from inbox import notify

WHATSAPP_PER_DAY = int(os.environ.get("OUTREACH_WHATSAPP_PER_DAY", "20"))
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


def _rank(lead: dict) -> tuple:
    # test niches first, then registered companies, then by tier and age
    return (niche_of(lead["category"]) is None, not lead.get("company_number"),
            {"high": 0, "mid": 1}.get(lead["tier"], 2), lead["created_at"])


def build() -> tuple[str, list]:
    """Returns the email text and the database writes to make once it has actually been delivered."""
    variants.ensure_seeded()
    writes = []
    # Email leads are left to the email sequence so nobody is contacted twice.
    pool = sorted((l for l in q("""SELECT * FROM out_leads WHERE status='ready'
                                   AND channel_hint IN ('phone','linkedin') AND phone IS NOT NULL
                                   ORDER BY created_at LIMIT 500;""") if uk_mobile(l["phone"])), key=_rank)
    companies = [l for l in pool if l.get("company_number")]
    sole = [l for l in pool if not l.get("company_number")][:WHATSAPP_SOLE_TRADERS_PER_DAY]
    wa = sorted(companies[:WHATSAPP_PER_DAY] + sole, key=_rank)
    groups: dict[str, list[str]] = {}
    for lead in wa:
        v = variants.pick(lead["tier"], "whatsapp")
        msg = _try(lambda: compose.whatsapp(lead, v), lead)
        if not msg:
            continue
        writes.append((lead["id"], "whatsapp", v["id"], msg))
        key = niche_of(lead["category"])
        label = NICHES[key]["label"] if key else "Other businesses"
        groups.setdefault(label, []).append(
            f"• {lead['name']} ({lead['category']}, {lead['area']})\n"
            f"  Open WhatsApp: https://wa.me/{uk_mobile(lead['phone'])}?text={quote(msg)}\n"
            f"  Message: {msg}\n{_log_links(lead, ['whatsapp_sent', 'whatsapp_reply', 'whatsapp_stop', 'booked'])}\n")
    if not writes:
        return "", writes
    order = [n["label"] for n in NICHES.values()] + ["Other businesses"]
    parts = [f"{len(writes)} WhatsApp messages for today. Tap the link, check the message, press send, then tap "
             "'whatsapp_sent'. When someone replies, note how they do it today (spreadsheets, some software, sorted) "
             "in Field Sales: that's the niche test.\n"]
    for label in order:
        if label in groups:
            parts += [f"\n{label.upper()}\n"] + groups[label]
    return "\n".join(parts), writes


def run() -> None:
    text, writes = build()
    if not text.strip():
        log.info("Digest: nothing to send today")
        return
    if not notify("Today's WhatsApp messages", text):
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
