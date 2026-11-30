"""
Morning digest (weekdays): today's LinkedIn messages and phone calls for you to do,
each with a one-click link to log what happened so the system can learn from it.
"""
from urllib.parse import quote_plus

import compose
import variants
from common import DASHBOARD_KEY, PUBLIC_URL, log, q, x
from inbox import notify

LINKEDIN_PER_DAY = 8
CALLS_PER_DAY = 8


def _log_links(lead: dict, outcomes: list[str]) -> str:
    if not PUBLIC_URL:
        return ""
    return "  Log: " + " | ".join(f"{o}: {PUBLIC_URL}/log/{lead['token']}/{o}?k={DASHBOARD_KEY}" for o in outcomes)


def build() -> str:
    variants.ensure_seeded()
    parts = []
    li = q("""SELECT * FROM out_leads WHERE status='ready' AND channel_hint='linkedin'
              ORDER BY CASE tier WHEN 'high' THEN 0 WHEN 'mid' THEN 1 ELSE 2 END, created_at LIMIT %s;""",
           (LINKEDIN_PER_DAY,))
    if li:
        parts.append("LINKEDIN - send these connection notes to the owner/director\n")
    for lead in li:
        v = variants.pick(lead["tier"], "linkedin")
        note = compose.linkedin(lead, v)
        search = "https://www.google.com/search?q=" + quote_plus(f'site:linkedin.com/in "{lead["name"]}" (owner OR director OR founder OR partner)')
        x("""INSERT INTO out_messages (lead_id, channel, variant_id, step, body, status)
             VALUES (%s,'linkedin',%s,0,%s,'drafted');""", (lead["id"], v["id"], note))
        x("UPDATE out_leads SET status='contacted', updated_at=now() WHERE id=%s;", (lead["id"],))
        parts.append(f"• {lead['name']} ({lead['tier']}, {lead['category']}, {lead['area']})\n  Find them: {search}\n"
                     f"  Note: {note}\n{_log_links(lead, ['linkedin_sent', 'linkedin_reply', 'booked'])}\n")

    calls = q("""SELECT * FROM out_leads WHERE status='ready' AND channel_hint='phone' AND phone IS NOT NULL
                 ORDER BY created_at LIMIT %s;""", (CALLS_PER_DAY,))
    if calls:
        parts.append("\nCALLS - best between 10-12 or 2-4\n")
    for lead in calls:
        v = variants.pick(lead["tier"], "phone")
        script = compose.call_script(lead, v)
        x("""INSERT INTO out_messages (lead_id, channel, variant_id, step, body, status)
             VALUES (%s,'phone',%s,0,%s,'drafted');""", (lead["id"], v["id"], script))
        x("UPDATE out_leads SET status='contacted', updated_at=now() WHERE id=%s;", (lead["id"],))
        parts.append(f"• {lead['name']} - {lead['phone']} ({lead['category']}, {lead['area']})\n{script}\n"
                     f"{_log_links(lead, ['call_made', 'call_interested', 'call_no', 'booked'])}\n")
    return "\n".join(parts)


def run() -> None:
    text = build()
    if text.strip():
        notify("Today's LinkedIn & calls", text)
    log.info("Digest built (%d chars)", len(text))
