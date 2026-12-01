"""
Reading replies (hourly).

Each inbox is checked over IMAP. Replies are matched to the lead (thread headers or
sender address), classified by Claude, and the lead is updated:
  interested -> you get an email straight away, sequence stops
  not now    -> follow up again in 60 days
  not interested / unsubscribe -> suppressed forever
Bounces suppress the address. Out-of-office replies are ignored.
"""
import datetime as dt
import json
import email
import imaplib
import re
from email.header import decode_header, make_header
from email.utils import parseaddr

from common import (COMPANY_NAME, INBOXES, NOTIFY_EMAIL, PUBLIC_URL, DASHBOARD_KEY, claude_json, event, log, q1, x)

CLASSIFY = """Classify this reply to a cold sales email. Return ONLY JSON:
{"label": "interested|question|not_now|not_interested|unsubscribe|out_of_office|other", "summary": "one line"}
"interested" = wants a call/quote/the audit. "question" = engaged, asked something. "not_now" = maybe later."""


def _text(msg) -> str:
    if msg.is_multipart():
        for part in msg.walk():
            if part.get_content_type() == "text/plain" and "attachment" not in str(part.get("Content-Disposition")):
                return part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
        return ""
    return msg.get_payload(decode=True).decode(msg.get_content_charset() or "utf-8", "replace")


def _strip_quote(body: str) -> str:
    out = []
    for line in body.splitlines():
        if line.startswith(">") or re.match(r"^On .+ wrote:$", line.strip()):
            break
        out.append(line)
    return "\n".join(out).strip()[:2000]


def notify(subject: str, body: str) -> bool:
    if not NOTIFY_EMAIL or not INBOXES:
        log.info("NOTIFY: %s\n%s", subject, body)
        return False
    import sender
    from email.utils import make_msgid
    inbox = INBOXES[0]
    try:
        sender._smtp_send(inbox, NOTIFY_EMAIL, f"[{COMPANY_NAME} outreach] {subject}", body,
                          make_msgid(domain=inbox["email"].split("@")[1]), None)
        return True
    except Exception as exc:  # noqa: BLE001
        log.error("Notify failed: %s", exc)
        return False


def check_inbox(inbox: dict) -> int:
    handled = 0
    M = imaplib.IMAP4_SSL(inbox["imap_host"], int(inbox.get("imap_port", 993)))
    M.login(inbox["email"], inbox["password"])
    M.select("INBOX", readonly=True)       # never marks Ronak's own mail as read
    key = f"imap_uid:{inbox['email']}"
    state = q1("SELECT value FROM out_state WHERE key=%s;", (key,))
    if state:
        last = int(state["value"]["uid"])
        typ, data = M.uid("SEARCH", None, f"UID {last + 1}:*")
    else:   # first run: only look at the last 2 days, not the whole mailbox
        last = 0
        since = (dt.date.today() - dt.timedelta(days=2)).strftime("%d-%b-%Y")
        typ, data = M.uid("SEARCH", None, f"SINCE {since}")
    uids = sorted(int(u) for u in data[0].split() if int(u) > last)
    for uid in uids:
        x("INSERT INTO out_state (key, value) VALUES (%s, %s) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;",
          (key, json.dumps({"uid": uid})))
        typ, raw = M.uid("FETCH", str(uid), "(BODY.PEEK[])")
        if not raw or not isinstance(raw[0], tuple):
            continue
        msg = email.message_from_bytes(raw[0][1])
        sender_addr = parseaddr(msg.get("From", ""))[1].lower()
        subject = str(make_header(decode_header(msg.get("Subject", ""))))
        body = _strip_quote(_text(msg))

        # bounces
        if "mailer-daemon" in sender_addr or "postmaster" in sender_addr or "undeliver" in subject.lower():
            failed = re.search(r"[\w.+-]+@[\w-]+\.[\w.-]+", _text(msg) or "")
            if failed:
                addr = failed.group(0).lower()
                x("INSERT INTO out_suppression (email, reason) VALUES (%s,'bounce') ON CONFLICT DO NOTHING;", (addr,))
                lead = q1("SELECT id FROM out_leads WHERE email=%s;", (addr,))
                if lead:
                    x("UPDATE out_leads SET status='bounced', updated_at=now() WHERE id=%s;", (lead["id"],))
                    event(lead["id"], "bounce")
            handled += 1
            continue

        refs = " ".join(filter(None, [msg.get("In-Reply-To"), msg.get("References")]))
        row = None
        for mid in re.findall(r"<[^>]+>", refs):
            row = q1("SELECT m.id AS mid, l.* FROM out_messages m JOIN out_leads l ON l.id=m.lead_id "
                     "WHERE m.message_id=%s;", (mid,))
            if row:
                break
        if not row:
            row = q1("SELECT NULL AS mid, * FROM out_leads WHERE lower(email)=%s ORDER BY id DESC LIMIT 1;", (sender_addr,))
        if not row:
            continue          # not an outreach reply - leave it for a human

        try:
            c = claude_json(CLASSIFY, f"Subject: {subject}\n\n{body}", max_tokens=200, fast=True)
        except Exception:  # noqa: BLE001
            c = {"label": "other", "summary": body[:120]}
        label = c.get("label", "other")
        lead_id = row["id"]
        if label == "out_of_office":
            handled += 1
            continue
        if label in ("interested", "question"):
            x("UPDATE out_leads SET status='interested', updated_at=now() WHERE id=%s;", (lead_id,))
            event(lead_id, "reply_positive", row["mid"], c)
            notify(f"{row['name']} replied ({row['tier']} tier)",
                   f"{row['name']} - {row['category']}, {row['area']}\n{row.get('website') or ''}\n"
                   f"Email: {sender_addr}  Phone: {row.get('phone') or '-'}\n\nThey said:\n{body}\n\n"
                   f"Reply from {inbox['email']} to keep the thread.\n"
                   + (f"Mark as booked: {PUBLIC_URL}/log/{row['token']}/booked?k={DASHBOARD_KEY}" if PUBLIC_URL else ""))
        elif label == "not_now":
            x("UPDATE out_leads SET status='not_now', next_action_at=now() + interval '60 days', updated_at=now() "
              "WHERE id=%s;", (lead_id,))
            event(lead_id, "reply_neutral", row["mid"], c)
        elif label in ("not_interested", "unsubscribe"):
            x("UPDATE out_leads SET status=%s, updated_at=now() WHERE id=%s;",
              ("unsubscribed" if label == "unsubscribe" else "lost", lead_id))
            x("INSERT INTO out_suppression (email, reason) VALUES (%s,%s) ON CONFLICT DO NOTHING;", (sender_addr, label))
            event(lead_id, "unsubscribe" if label == "unsubscribe" else "reply_negative", row["mid"], c)
        else:
            x("UPDATE out_leads SET status='replied', updated_at=now() WHERE id=%s;", (lead_id,))
            event(lead_id, "reply_neutral", row["mid"], c)
            notify(f"{row['name']} replied", f"{body}\n\n(classified: {label})")
        handled += 1
    M.logout()
    return handled


def run() -> None:
    for inbox in INBOXES:
        try:
            n = check_inbox(inbox)
            log.info("%s: handled %d messages", inbox["email"], n)
        except Exception as exc:  # noqa: BLE001
            log.error("Inbox check failed for %s: %s", inbox["email"], exc)
    # "not now" leads whose 60 days are up go back into the queue
    x("UPDATE out_leads SET status='ready', updated_at=now() WHERE status='not_now' AND next_action_at < now();")
