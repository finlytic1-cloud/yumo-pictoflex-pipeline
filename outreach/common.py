"""
Shared bits for the Pictoflex outreach system: settings, database, Claude, logging.

Self-contained (doesn't import the content pipeline's config), so the outreach
jobs only need their own environment variables.
"""
import contextlib
import json
import logging
import os
import re
import sys
import time

import psycopg2
import psycopg2.extras
import requests
from dotenv import load_dotenv

load_dotenv()

logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s", stream=sys.stdout)
log = logging.getLogger("outreach")


def env(name: str, default: str | None = None, required: bool = False) -> str:
    val = os.environ.get(name, default)
    if required and not val:
        raise RuntimeError(f"Missing required environment variable: {name}")
    return val


# ---------------------------------------------------------------- settings
DRY_RUN = env("OUTREACH_DRY_RUN", "false").lower() in ("1", "true", "yes")   # build everything, send nothing
PUBLIC_URL = env("OUTREACH_PUBLIC_URL", "").rstrip("/")          # the tracker web service, e.g. https://go.pictoflexlabs.co.uk
CALENDLY_URL = env("CALENDLY_URL", "https://calendly.com/pictoflexlabs")
NOTIFY_EMAIL = env("NOTIFY_EMAIL", "pictoflex1@gmail.com")                            # where "interested" replies and reports go
DASHBOARD_KEY = env("DASHBOARD_KEY", "")                          # secret in the dashboard / logging links
SENDER_NAME = env("SENDER_NAME", "Ronak Parmar")
COMPANY_NAME = env("COMPANY_NAME", "Pictoflex Labs")
COMPANY_SITE = env("COMPANY_SITE", "pictoflexlabs.co.uk")
COMPANY_LOCATION = env("COMPANY_LOCATION", "London, UK")

GOOGLE_API_KEY = env("GOOGLE_API_KEY", "")                        # Places API (New) + PageSpeed Insights
COMPANIES_HOUSE_KEY = env("COMPANIES_HOUSE_KEY", "")              # free key from developer.company-information.service.gov.uk

ANTHROPIC_API_KEY = env("ANTHROPIC_API_KEY", "")
CLAUDE_MODEL = env("CLAUDE_MODEL", "claude-sonnet-4-6")
CLAUDE_MODEL_FAST = env("CLAUDE_MODEL_FAST", CLAUDE_MODEL)

# Sending inboxes, as JSON:
# [{"email": "...", "password": "...", "smtp_host": "...", "smtp_port": 465, "imap_host": "..."}]
# Simpler for one Gmail account: set OUTREACH_GMAIL + OUTREACH_GMAIL_APP_PASSWORD instead.
INBOXES = json.loads(env("OUTREACH_INBOXES", "[]") or "[]")
if not INBOXES and env("OUTREACH_GMAIL") and env("OUTREACH_GMAIL_APP_PASSWORD"):
    INBOXES = [{"email": env("OUTREACH_GMAIL"), "password": env("OUTREACH_GMAIL_APP_PASSWORD").replace(" ", ""),
                "smtp_host": "smtp.gmail.com", "smtp_port": 465, "imap_host": "imap.gmail.com"}]
START_DATE = env("OUTREACH_START_DATE", "")       # YYYY-MM-DD the inboxes started sending (drives warm-up)
MAX_PER_INBOX = int(env("OUTREACH_MAX_PER_INBOX", "20"))     # Gmail: keep it low
WARMUP_START = int(env("OUTREACH_WARMUP_START", "5"))         # emails/day on day one
WARMUP_STEP = float(env("OUTREACH_WARMUP_STEP", "1"))         # extra emails/day added each day
NEW_LEADS_PER_DAY = int(env("OUTREACH_NEW_LEADS_PER_DAY", "60"))
# share of new leads and emails per tier, e.g. "high:50,mid:40,low:10"
TIER_SPLIT = {k.strip(): float(v) for k, v in (p.split(":") for p in env("OUTREACH_TIER_SPLIT", "high:55,mid:40,low:5").split(","))}
WHATSAPP_NUMBER = env("WHATSAPP_NUMBER", "447405644371")      # international format, no +

# ---------------------------------------------------------------- tiers
# Each tier: who to look for, and what we offer them.
TIERS = {
    "low": {
        "label": "Local small businesses",
        "offer": "a free professional website (they just pay £20-40/month hosting & care), Google Business Profile "
                 "and review-request setup",
        "price_hint": "from £20/month",
        "queries": ["barber", "beauty salon", "nail salon", "takeaway", "plumber", "electrician", "dry cleaner",
                    "mobile tyre fitting", "cleaning company", "florist", "driving school", "car wash", "locksmith"],
    },
    "mid": {
        "label": "Established multi-staff businesses",
        "offer": "we set up and connect the tools they already use, then add AI on top that answers enquiries, "
                 "chases follow-ups and collects reviews, with the owner approving what matters "
                 "(setup from £500, plus a monthly plan)",
        "price_hint": "£500-£2,000 setup + retainer",
        "queries": ["dental practice", "physiotherapy clinic", "aesthetics clinic", "veterinary practice", "gym",
                    "estate agent", "letting agent", "car garage", "private tutoring centre", "opticians",
                    "wedding venue", "architects"],
    },
    "high": {
        "label": "Higher-revenue firms",
        "offer": "we set up and connect the tools they already use, then add AI on top that handles their biggest "
                 "repetitive job first - chasing clients, follow-ups, reminders or reporting - built on their own "
                 "accounts, they own it (setup from £750, plus a monthly plan)",
        "price_hint": "£2,000+ setup + retainer",
        "queries": ["law firm", "solicitors", "accountants", "financial advisers", "private medical clinic",
                    "property developer", "recruitment agency", "marketing agency", "logistics company",
                    "commercial cleaning company", "manufacturer", "e-commerce brand"],
    },
}
# ---------------------------------------------------------------- Road to £10k: the 3-niche test
# Most new leads come from these seven niches, and each WhatsApp opens with that niche's discovery question.
NICHE_SHARE = float(env("OUTREACH_NICHE_SHARE", "0.8"))     # share of lead searches spent on the test niches
NICHES = {
    "accountants": {
        "label": "Accountants", "tier": "high",
        "queries": ["accountants", "bookkeeping services", "tax advisers"],
        "match": ["accountan", "bookkeep", "tax adviser", "tax advisor"],
        "question": "How do you chase clients for their records and paperwork at the moment: practice software, "
                    "or more email, WhatsApp and spreadsheets?",
        "work": "chasing clients for records, deadline reminders and onboarding new clients",
    },
    "commercial": {
        "label": "Commercial property", "tier": "high",
        "queries": ["commercial property agent", "block management company", "commercial property management"],
        "match": ["commercial property", "commercial real estate", "block management", "commercial estate",
                  "chartered surveyor", "facilities management"],
        "question": "How do you track maintenance jobs and compliance dates at the moment: software like Qube or Fixflo, "
                    "or more spreadsheets, email and WhatsApp?",
        "work": "maintenance requests, compliance dates, service charge chasing and tenant queries",
    },
    "letting": {
        "label": "Letting & property agents", "tier": "mid",
        "queries": ["letting agent", "property management company", "estate agent"],
        "match": ["letting", "lettings", "estate agent", "property management", "property manager"],
        "question": "How do you keep track of repairs and certificate dates: letting software like Reapit or Alto, "
                    "or more spreadsheets, email and WhatsApp?",
        "work": "repairs, certificate renewals and tenant and landlord messages",
    },
    "trades": {
        "label": "Trade firms", "tier": "mid",
        "queries": ["plumber", "electrician", "builder", "roofer", "kitchen fitter", "bathroom fitter", "heating engineer"],
        "match": ["plumb", "electric", "builder", "building contractor", "roof", "kitchen", "bathroom", "heating",
                  "gas engineer", "boiler"],
        "question": "How do you handle enquiries, quotes and booking jobs: a system like Commusoft or Tradify, "
                    "or more phone, WhatsApp and spreadsheets?",
        "work": "enquiries, following up quotes, booking jobs and asking for reviews",
    },
    "waste": {
        "label": "Waste management", "tier": "mid",
        "queries": ["waste management company", "skip hire", "commercial waste collection"],
        "match": ["waste", "skip hire", "rubbish removal", "recycling"],
        "question": "How do you take bookings and keep track of skips, permits and paperwork: dedicated waste software, "
                    "or more phone, WhatsApp and spreadsheets?",
        "work": "bookings, permits, waste transfer notes and chasing invoices",
    },
    "brokers": {
        "label": "Mortgage & insurance brokers", "tier": "high",
        "queries": ["mortgage broker", "insurance broker"],
        "match": ["mortgage", "insurance broker", "insurance agency", "insurance agent"],
        "question": "How do you chase clients for documents and keep track of renewals: a system like Acre or Acturis, "
                    "or more spreadsheets and Outlook?",
        "work": "chasing documents, renewal reminders and keeping cases moving (advisers stay in charge of advice)",
    },
    "fmcg": {
        "label": "FMCG distributors", "tier": "mid",
        "queries": ["wholesaler", "food distributor", "drinks distributor", "cash and carry"],
        "match": ["wholesale", "distribut", "cash and carry", "cash & carry", "food supplier"],
        "question": "How do your trade customers place orders at the moment: an ordering app or website, "
                    "or more phone, WhatsApp and paper?",
        "work": "orders by phone and WhatsApp, stock questions, delivery runs and chasing invoices",
    },
}


def niche_of(category: str | None) -> str | None:
    c = (category or "").lower()
    for key, n in NICHES.items():
        if any(m in c for m in n["match"]):
            return key
    return None


# London boroughs first, then other big UK cities. The lead finder walks through these over time.
AREAS = [a.strip() for a in env("OUTREACH_AREAS", (
    "Croydon,Sutton,Bromley,Merton,Kingston upon Thames,Wandsworth,Lambeth,Southwark,Westminster,Camden,"
    "Islington,Hackney,Barnet,Harrow,Brent,Ealing,Hounslow,Richmond,Greenwich,Lewisham,"
    "Manchester,Birmingham,Leeds,Bristol,Reading,Brighton,Guildford,Oxford,Cambridge,Milton Keynes"
)).split(",") if a.strip()]


# ---------------------------------------------------------------- database
def _conn():
    return psycopg2.connect(
        host=env("SUPABASE_DB_HOST", required=True), port=env("SUPABASE_DB_PORT", "5432"),
        user=env("SUPABASE_DB_USER", required=True), password=env("SUPABASE_DB_PASSWORD", required=True),
        dbname=env("SUPABASE_DB_NAME", "postgres"), sslmode=env("SUPABASE_SSLMODE", "require"), connect_timeout=15,
    )


@contextlib.contextmanager
def cursor(commit: bool = False):
    conn = _conn()
    try:
        with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
            yield cur
        if commit:
            conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def q(sql: str, params: tuple = ()) -> list[dict]:
    with cursor() as cur:
        cur.execute(sql, params)
        return cur.fetchall() if cur.description else []


def q1(sql: str, params: tuple = ()) -> dict | None:
    rows = q(sql, params)
    return rows[0] if rows else None


def x(sql: str, params: tuple = (), returning: bool = False):
    with cursor(commit=True) as cur:
        cur.execute(sql, params)
        return cur.fetchone() if returning else None


SCANNABLE = ("audit_view", "booking_click", "whatsapp_click")


def event(lead_id: int | None, kind: str, message_id: int | None = None, meta: dict | None = None) -> None:
    meta = dict(meta or {})
    # Corporate email security scanners open every link within seconds of delivery.
    # Tag those so they never count as interest (and never steer variant learning).
    if lead_id and kind in SCANNABLE and not any(k in (meta.get("ua") or "").lower() for k in ("iphone", "android")):
        recent = q("SELECT 1 FROM out_messages WHERE lead_id=%s AND sent_at > now() - interval '5 minutes' LIMIT 1;",
                   (lead_id,))
        if recent:
            meta.update(bot=True, why="security scanner: within 5 min of send")
    x("INSERT INTO out_events (lead_id, message_id, type, meta) VALUES (%s, %s, %s, %s);",
      (lead_id, message_id, kind, json.dumps(meta)))


# ---------------------------------------------------------------- Claude
def claude(system: str, user: str, max_tokens: int = 1500, fast: bool = False) -> str:
    for attempt in range(3):
        resp = requests.post(
            "https://api.anthropic.com/v1/messages",
            headers={"x-api-key": ANTHROPIC_API_KEY, "anthropic-version": "2023-06-01",
                     "content-type": "application/json"},
            json={"model": CLAUDE_MODEL_FAST if fast else CLAUDE_MODEL, "max_tokens": max_tokens,
                  "system": system, "messages": [{"role": "user", "content": user}]},
            timeout=120,
        )
        if resp.status_code == 429 or resp.status_code >= 500:
            time.sleep(5 * (attempt + 1))
            continue
        if resp.status_code >= 400:
            raise RuntimeError(f"Anthropic {resp.status_code}: {resp.text[:300]}")
        return "\n".join(b.get("text", "") for b in resp.json().get("content", []) if b.get("type") == "text")
    raise RuntimeError("Anthropic kept failing")


def claude_json(system: str, user: str, max_tokens: int = 1500, fast: bool = False) -> dict:
    last = None
    for attempt in range(2):
        raw = claude(system, user + ("" if not attempt else "\n\nReturn valid JSON only, with newlines escaped as \\n."),
                     max_tokens + 400 * attempt, fast)
        m = re.search(r"```(?:json)?\s*([\s\S]*?)```", raw)
        text = m.group(1) if m else raw
        i, j = text.find("{"), text.rfind("}")
        try:
            return json.loads(text[i:j + 1], strict=False)
        except ValueError as exc:
            last = exc
    raise ValueError(f"Claude didn't return valid JSON: {last}")
