#!/usr/bin/env python3
"""
Entry point for the Render cron jobs:
  python run.py setup     create tables + seed variants (safe to re-run)
  python run.py daily     find + research new leads, send the LinkedIn/phone digest   (weekdays ~07:30)
  python run.py hourly    send this hour's slice of emails + follow-ups, then read replies (every hour)
  python run.py weekly    learning loop + weekly report                               (Mondays)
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
    import inbox
    import sender
    sender.run_hour()
    inbox.run()


def weekly():
    import learn
    learn.run()


if __name__ == "__main__":
    {"setup": setup, "daily": daily, "hourly": hourly, "weekly": weekly}[sys.argv[1]]()
