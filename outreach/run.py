#!/usr/bin/env python3
"""
Entry point for the Render cron jobs:
  python run.py setup     create tables + seed variants (safe to re-run)
  python run.py daily     find + research new leads, send the LinkedIn/phone digest   (weekdays ~07:30)
  python run.py hourly    send this hour's slice of emails + follow-ups, then read replies (every hour)
  python run.py weekly    learning loop + weekly report                               (Mondays)
  python run.py auto      run every hour: does "hourly", plus "daily" at 06:00 UK on weekdays and "weekly"
                          on Monday 06:00 - so one Render cron job runs the whole system
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from common import NEW_LEADS_PER_DAY, cursor, log  # noqa: E402


def setup():
    with open(os.path.join(os.path.dirname(__file__), "schema.sql"), encoding="utf-8") as fh:
        sql = fh.read()
    with cursor(commit=True) as cur:
        cur.execute(sql)
    import variants
    variants.ensure_seeded()
    log.info("Outreach tables ready.")


def daily():
    setup()
    import digest
    import leads
    leads.find_new_leads(NEW_LEADS_PER_DAY)
    digest.run()


def hourly():
    import inbound
    import inbox
    import sender
    inbound.run()
    import leads
    leads.recheck_companies()
    sender.run_hour()
    inbox.run()


def digest_only():
    setup()
    import digest
    digest.run()


def weekly():
    import learn
    learn.run()


def auto():
    import datetime as dt
    from zoneinfo import ZoneInfo
    now = dt.datetime.now(ZoneInfo("Europe/London"))
    setup()
    from common import q1
    first_run = not q1("SELECT 1 FROM out_leads LIMIT 1;")
    if first_run or (now.hour == 6 and now.weekday() < 5):     # leads + digest early, done before 08:00 sending
        if now.weekday() == 0:
            weekly()
        daily()
    elif now.weekday() < 5 and 7 <= now.hour < 17:
        import digest              # the 6am list didn't arrive (e.g. email was down) - try again
        if not digest.sent_today():
            digest.run()
    hourly()


if __name__ == "__main__":
    {"setup": setup, "daily": daily, "digest": digest_only, "hourly": hourly, "weekly": weekly, "auto": auto}[sys.argv[1]]()
