"""
Writing and sending emails, with a warm-up ramp and follow-ups.

- New inboxes start low and ramp up (about 8/day, +2 per day, up to OUTREACH_MAX_PER_INBOX),
  otherwise everything lands in spam.
- Sends only on weekdays, 08:00-17:00 UK time, spread across the day (the job runs hourly).
- Follow-ups go in the same thread 3 and 8 days later, only if there's been no reply,
  unsubscribe or bounce.
"""
import datetime as dt
import math
import random
import smtplib
import ssl
import time
from email.message import EmailMessage
from email.utils import make_msgid, formataddr
from zoneinfo import ZoneInfo

import compose
import variants
from common import (niche_of, TIER_SPLIT, COMPANY_NAME, DRY_RUN, INBOXES, MAX_PER_INBOX, SENDER_NAME, START_DATE, WARMUP_START,
                    WARMUP_STEP, event, log, q, q1, x)

UK = ZoneInfo("Europe/London")
FOLLOW_UP_DAYS = {1: 3, 2: 8}
STOP_STATUSES = ("replied", "interested", "booked", "won", "lost", "not_now", "unsubscribed", "bounced")


def daily_cap() -> int:
    if not START_DATE:
        days = 0
    else:
        days = max(0, (dt.date.today() - dt.date.fromisoformat(START_DATE)).days)
    return min(MAX_PER_INBOX, int(WARMUP_START + WARMUP_STEP * days))


def sent_today(inbox: str) -> int:
    row = q1("SELECT COUNT(*) AS n FROM out_messages WHERE inbox = %s AND status = 'sent' "
             "AND sent_at >= date_trunc('day', now() AT TIME ZONE 'Europe/London') AT TIME ZONE 'Europe/London';",
             (inbox,))
    return int(row["n"])


def _smtp_send(inbox: dict, to: str, subject: str, body: str, msg_id: str, in_reply_to: str | None) -> None:
    m = EmailMessage()
    m["From"] = formataddr((SENDER_NAME, inbox["email"]))      # a person's name looks like a person, not a mailing
    m["To"] = to
    m["Subject"] = subject
    m["Message-ID"] = msg_id
    m["List-Unsubscribe"] = f"<mailto:{inbox['email']}?subject=unsubscribe>"
    if in_reply_to:
        m["In-Reply-To"] = in_reply_to
        m["References"] = in_reply_to
    m.set_content(body)
    port = int(inbox.get("smtp_port", 465))
    if port == 465:
        with smtplib.SMTP_SSL(inbox["smtp_host"], port, context=ssl.create_default_context(), timeout=30) as s:
            s.login(inbox["email"], inbox["password"])
            s.send_message(m)
    else:
        with smtplib.SMTP(inbox["smtp_host"], port, timeout=30) as s:
            s.starttls(context=ssl.create_default_context())
            s.login(inbox["email"], inbox["password"])
            s.send_message(m)


def _due_follow_ups() -> list[dict]:
    rows = []
    for step, days in FOLLOW_UP_DAYS.items():
        rows += q(f"""
            SELECT l.*, m.id AS prev_id, m.subject AS prev_subject, m.body AS prev_body, m.message_id AS prev_msgid,
                   m.inbox AS prev_inbox, m.variant_id, {step} AS next_step
            FROM out_leads l JOIN out_messages m ON m.lead_id = l.id AND m.step = {step - 1} AND m.status = 'sent'
            WHERE l.status = 'contacted' AND m.sent_at < now() - interval '{days} days'
              AND NOT EXISTS (SELECT 1 FROM out_messages m2 WHERE m2.lead_id = l.id AND m2.step = {step})
            LIMIT 200;""")
    return rows


def _new_email_leads(limit: int) -> list[dict]:
    """Pick leads by the tier split (OUTREACH_TIER_SPLIT), falling back to any tier that has leads waiting."""
    pool = {}
    for row in q("""SELECT l.* FROM out_leads l
                    WHERE status = 'ready' AND email_ok AND email IS NOT NULL
                      AND NOT EXISTS (SELECT 1 FROM out_suppression s WHERE s.email = l.email)
                    ORDER BY created_at LIMIT 300;"""):
        if niche_of(row.get("category")):      # emails only go to the niches we are testing
            pool.setdefault(row["tier"], []).append(row)
    picked = []
    while len(picked) < limit:
        tiers = [t for t in pool if pool[t]]
        if not tiers:
            break
        weights = [TIER_SPLIT.get(t, 1) or 0.01 for t in tiers]
        t = random.choices(tiers, weights=weights)[0]
        picked.append(pool[t].pop(0))
    return picked


def run_hour() -> int:
    """One hourly slice of sending."""
    now = dt.datetime.now(UK)
    if now.weekday() >= 5 or not (8 <= now.hour < 17):
        log.info("Outside sending hours (%s) - nothing sent.", now.strftime("%a %H:%M"))
        return 0
    if not INBOXES:
        log.warning("No OUTREACH_INBOXES configured.")
        return 0
    hours_left = max(1, 17 - now.hour)
    variants.ensure_seeded()
    total = 0
    follow_ups = _due_follow_ups()
    for inbox in INBOXES:
        remaining = daily_cap() - sent_today(inbox["email"])
        slice_n = math.ceil(remaining / hours_left) if remaining > 0 else 0
        if slice_n <= 0:
            continue
        # follow-ups first (they go from the inbox that sent the first email)
        mine = [f for f in follow_ups if f["prev_inbox"] == inbox["email"]][:slice_n]
        for f in mine:
            body = compose.follow_up(f, f["prev_subject"], f["prev_body"], f["next_step"]) + "\n" + compose.footer(f, f["next_step"])
            subj = f["prev_subject"] if f["prev_subject"].lower().startswith("re:") else "Re: " + f["prev_subject"]
            total += _send(inbox, f, f["next_step"], f["variant_id"], subj, body, f["prev_msgid"])
        for lead in _new_email_leads(slice_n - len(mine)):
            v = variants.pick(lead["tier"], "email")
            try:
                msg = compose.email(lead, v)
            except Exception as exc:  # noqa: BLE001
                log.error("Compose failed for %s: %s", lead["name"], exc)
                continue
            total += _send(inbox, lead, 0, v["id"], msg["subject"], msg["body"] + "\n" + compose.footer(lead, 0), None)
    log.info("Sent %d emails this hour (cap %d/inbox/day).", total, daily_cap())
    return total


def _send(inbox: dict, lead: dict, step: int, variant_id: int, subject: str, body: str, in_reply_to: str | None) -> int:
    msg_id = make_msgid(domain=inbox["email"].split("@")[1])
    row = x("""INSERT INTO out_messages (lead_id, channel, variant_id, step, inbox, to_email, subject, body, message_id, status)
               VALUES (%s,'email',%s,%s,%s,%s,%s,%s,%s,'queued') RETURNING id;""",
            (lead["id"], variant_id, step, inbox["email"], lead["email"], subject, body, msg_id), returning=True)
    if DRY_RUN:
        log.info("[dry run] would email %s <%s>: %s", lead["name"], lead["email"], subject)
        x("UPDATE out_messages SET status='drafted' WHERE id=%s;", (row["id"],))
        if step == 0:
            x("UPDATE out_leads SET status='contacted', updated_at=now() WHERE id=%s;", (lead["id"],))
        return 0
    try:
        _smtp_send(inbox, lead["email"], subject, body, msg_id, in_reply_to)
    except Exception as exc:  # noqa: BLE001
        log.error("Send failed to %s: %s", lead["email"], exc)
        x("UPDATE out_messages SET status='failed' WHERE id=%s;", (row["id"],))
        return 0
    x("UPDATE out_messages SET status='sent', sent_at=now() WHERE id=%s;", (row["id"],))
    if step == 0:
        x("UPDATE out_leads SET status='contacted', updated_at=now() WHERE id=%s;", (lead["id"],))
    event(lead["id"], "sent", row["id"], {"step": step})
    log.info("Sent step %d to %s (%s)", step, lead["name"], lead["tier"])
    time.sleep(random.uniform(40, 110))      # look human, avoid bursts
    return 1
