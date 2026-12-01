"""
Inbound audit requests (from the /free-audit page that Reels and the website link to).

The web page only saves the request. The hourly job picks it up here: runs the same
audit as outreach leads, emails the business their audit link (they asked for it),
and tells Ronak straight away - these are warm leads.
"""
import json

import leads
from common import COMPANY_NAME, DASHBOARD_KEY, INBOXES, PUBLIC_URL, SENDER_NAME, event, log, q, x
from inbox import notify


def run() -> int:
    done = 0
    for lead in q("SELECT * FROM out_leads WHERE status='inbound' ORDER BY created_at LIMIT 10;"):
        source = (lead.get("audit") or {}).get("source", "")
        home = leads._get(lead["website"]) if lead.get("website") else ""
        a = leads.audit(lead.get("website"), home, None, None)
        a["source"] = source
        x("UPDATE out_leads SET audit=%s, status='interested', updated_at=now() WHERE id=%s;", (json.dumps(a), lead["id"]))
        event(lead["id"], "reply_positive", meta={"inbound": True, "source": source})
        audit_link = f"{PUBLIC_URL}/a/{lead['token']}"
        if INBOXES and lead.get("email"):
            import sender   # late import: sender pulls in compose/variants
            body = (f"Hi,\n\nThanks for asking for a free audit of {lead['name']}. Here it is:\n{audit_link}\n\n"
                    f"It shows what we found and what we'd fix first. If you'd like to talk it through, "
                    f"just reply to this email or book 15 minutes here: {PUBLIC_URL}/b/{lead['token']}\n\n"
                    f"{SENDER_NAME}\n{COMPANY_NAME}")
            try:
                from email.utils import make_msgid
                sender._smtp_send(INBOXES[0], lead["email"], f"Your free audit: {lead['name']}", body,
                                  make_msgid(domain=INBOXES[0]["email"].split("@")[1]), None)
            except Exception as exc:  # noqa: BLE001
                log.error("Inbound audit email to %s failed: %s", lead["email"], exc)
        notify(f"New audit request: {lead['name']}",
               f"{lead['name']} asked for a free audit{(' (from ' + source + ')') if source else ''}.\n"
               f"Website: {lead.get('website') or '-'}\nEmail: {lead.get('email') or '-'}  Phone: {lead.get('phone') or '-'}\n"
               f"What they need: {lead.get('category') or '-'}\n\nTheir audit: {audit_link}\n"
               f"Mark as booked: {PUBLIC_URL}/log/{lead['token']}/booked?k={DASHBOARD_KEY}")
        done += 1
    if done:
        log.info("Handled %d inbound audit requests", done)
    return done
