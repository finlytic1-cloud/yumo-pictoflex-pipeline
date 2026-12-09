"""
Finding and researching leads.

1. Google Places (Text Search) for "<business type> in <area>", rotating through every
   tier / type / area over time so the same searches aren't repeated.
2. For each new business: read its website for a contact email, check Companies House
   (UK rules: cold email only to registered companies - others go to the phone /
   LinkedIn lists instead), and run a quick audit (mobile speed, HTTPS, online booking,
   Google rating) that the email links to.
"""
import html
import json
import random
import re
import secrets
import time
from difflib import SequenceMatcher
from urllib.parse import urljoin, urlparse

import requests

from common import (AREAS, COMPANIES_HOUSE_KEY, GOOGLE_API_KEY, NICHE_SHARE, NICHES, TIER_SPLIT, TIERS, log, q, q1, x)

UA = {"User-Agent": "Mozilla/5.0 (compatible; PictoflexAuditBot/1.0; +https://pictoflexlabs.co.uk)"}
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
BAD_EMAIL = re.compile(r"\.(png|jpe?g|gif|svg|webp)$|example\.|sentry|wixpress|godaddy|domain\.com|yourname|@2x",
                       re.I)
ROLE_PREFIX = ("info", "hello", "contact", "enquiries", "enquiry", "office", "admin", "reception", "bookings",
               "team", "mail", "sales", "studio")
BOOKING_WORDS = ("book now", "book online", "book an appointment", "booking", "schedule", "calendly", "fresha",
                 "treatwell", "setmore", "acuity", "simplybook", "opentable", "resdiary")


# ---------------------------------------------------------------- search
def _next_search() -> tuple[str, str, str]:
    """Rotate (tier, query, area). Most searches go to the three test niches (Road to £10k);
    the rest keep the old tier rotation so other leads still come in."""
    if NICHES and random.random() < NICHE_SHARE:
        return _next_niche_search()
    state = q1("SELECT value FROM out_state WHERE key = 'search_cursor';")
    st = dict(state["value"]) if state else {}
    # tier by the split (OUTREACH_TIER_SPLIT), then that tier's own counter walks its queries and areas
    tiers = [t for t in TIERS if TIER_SPLIT.get(t, 0) > 0] or list(TIERS)
    tier = random.choices(tiers, weights=[TIER_SPLIT.get(t, 1) for t in tiers])[0]
    k = int(st.get(tier, int(st.get("n", 0)) // 3))   # carry on from the old even rotation
    st[tier] = k + 1
    st["n"] = int(st.get("n", 0)) + 1
    x("INSERT INTO out_state (key, value) VALUES ('search_cursor', %s) "
      "ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;", (json.dumps(st),))
    queries = TIERS[tier]["queries"]
    query = queries[k % len(queries)]
    area = AREAS[(k // len(queries)) % len(AREAS)]
    return tier, query, area


def _next_niche_search() -> tuple[str, str, str]:
    combos = [(n["tier"], qy) for n in NICHES.values() for qy in n["queries"]]
    state = q1("SELECT value FROM out_state WHERE key = 'niche_cursor';")
    k = int((state or {}).get("value", {}).get("n", 0)) if state else 0
    x("INSERT INTO out_state (key, value) VALUES ('niche_cursor', %s) "
      "ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;", (json.dumps({"n": k + 1}),))
    tier, query = combos[k % len(combos)]
    area = AREAS[(k // len(combos)) % len(AREAS)]
    return tier, query, area


def places_search(query: str, area: str) -> list[dict]:
    resp = requests.post(
        "https://places.googleapis.com/v1/places:searchText",
        headers={"X-Goog-Api-Key": GOOGLE_API_KEY, "Content-Type": "application/json",
                 "X-Goog-FieldMask": "places.id,places.displayName,places.formattedAddress,places.websiteUri,"
                                     "places.nationalPhoneNumber,places.rating,places.userRatingCount,"
                                     "places.businessStatus,places.primaryTypeDisplayName"},
        json={"textQuery": f"{query} in {area}, UK", "regionCode": "GB", "pageSize": 20},
        timeout=30,
    )
    if resp.status_code != 200:
        log.error("Places %s: %s", resp.status_code, resp.text[:300])
        return []
    return resp.json().get("places", [])


# ---------------------------------------------------------------- enrichment
def _get(url: str) -> str:
    try:
        r = requests.get(url, headers=UA, timeout=15, allow_redirects=True)
        if r.status_code == 200 and "text/html" in r.headers.get("content-type", ""):
            return r.text[:600_000]
    except requests.RequestException:
        pass
    return ""


def find_email(website: str) -> tuple[str | None, str | None, str]:
    """Returns (email, page it was found on, homepage html)."""
    home = _get(website)
    pages = [(website, home)]
    for path in ("/contact", "/contact-us", "/contact/", "/about", "/get-in-touch"):
        if len(pages) >= 4:
            break
        page = _get(urljoin(website, path))
        if page:
            pages.append((urljoin(website, path), page))
    domain = urlparse(website).netloc.lower().removeprefix("www.")
    found = []
    for url, page in pages:
        text = html.unescape(page)
        for e in set(EMAIL_RE.findall(text)):
            e = e.strip(".").lower()
            if not BAD_EMAIL.search(e):
                found.append((e, url))
    if not found:
        return None, None, home

    def score(item):
        e = item[0]
        local, _, dom = e.partition("@")
        s = 0
        s += 4 if domain and dom.endswith(domain.split(":")[0]) else 0
        s += 2 if local.startswith(ROLE_PREFIX) else 0
        s -= 3 if any(w in local for w in ("noreply", "no-reply", "privacy", "gdpr", "accounts", "careers", "jobs")) else 0
        return s
    best = max(found, key=score)
    return best[0], best[1], home


def companies_house(name: str) -> str | None:
    """Company number if an active registered company matches the business name."""
    if not COMPANIES_HOUSE_KEY:
        return None
    try:
        r = requests.get("https://api.company-information.service.gov.uk/search/companies",
                         params={"q": name, "items_per_page": 5}, auth=(COMPANIES_HOUSE_KEY, ""), timeout=20)
        if r.status_code != 200:
            return None
        clean = re.sub(r"\b(ltd|limited|llp|plc)\b\.?", "", name.lower()).strip()
        for item in r.json().get("items", []):
            title = re.sub(r"\b(ltd|limited|llp|plc)\b\.?", "", item.get("title", "").lower()).strip()
            if item.get("company_status") == "active" and SequenceMatcher(None, clean, title).ratio() >= 0.82:
                return item.get("company_number")
    except requests.RequestException:
        pass
    return None


REG_RE = re.compile(r"(company\s*(no|number|reg(istration)?)\.?\s*:?\s*\d{6,8})|registered in england|"
                    r"registered in scotland|registered office|\b(ltd|limited|llp)\b\.?", re.I)


def registered_on_site(name: str, home_html: str) -> str | None:
    """Without a Companies House key: UK companies must show their registered details on their
    website, so 'Ltd' / 'Company No. 12345678' / 'Registered in England' counts as a company."""
    text = (name or "") + " " + re.sub(r"<[^>]+>", " ", home_html or "")[-40000:]
    m = REG_RE.search(text)
    if not m:
        return None
    num = re.search(r"\b(\d{8}|SC\d{6}|OC\d{6})\b", text)
    return num.group(1) if num and m.group(1) else "site"


def audit(website: str | None, home_html: str, rating, reviews) -> dict:
    """Quick, honest checks a business owner will recognise."""
    a = {"has_website": bool(website), "findings": []}
    if website:
        a["https"] = website.startswith("https://")
        low = home_html.lower()
        a["online_booking"] = any(w in low for w in BOOKING_WORDS)
        a["chat_or_instant_reply"] = any(w in low for w in ("whatsapp", "livechat", "tawk.to", "intercom", "chat with us"))
        a["mobile_score"] = None
        if GOOGLE_API_KEY:
            try:
                r = requests.get("https://www.googleapis.com/pagespeedonline/v5/runPagespeed",
                                 params={"url": website, "strategy": "mobile", "category": "performance",
                                         "key": GOOGLE_API_KEY}, timeout=90)
                if r.status_code == 200:
                    lh = r.json()["lighthouseResult"]
                    a["mobile_score"] = round(lh["categories"]["performance"]["score"] * 100)
                    a["load_seconds"] = round(lh["audits"]["largest-contentful-paint"]["numericValue"] / 1000, 1)
            except Exception:  # noqa: BLE001
                pass
    a["rating"], a["reviews"] = rating, reviews

    f = a["findings"]
    if not website:
        f.append("No website - customers searching for you on Google have nowhere to go.")
    else:
        if a.get("mobile_score") is not None and a["mobile_score"] < 50:
            f.append(f"Your site scores {a['mobile_score']}/100 for speed on mobile"
                     + (f" (about {a['load_seconds']}s to load)" if a.get("load_seconds") else "")
                     + " - most visitors give up after 3 seconds.")
        if not a.get("https"):
            f.append("Your site isn't secure (no HTTPS) - browsers warn visitors away.")
        if home_html:   # only judge what we could actually read
            if not a.get("online_booking"):
                f.append("No way to book or buy online - every enquiry depends on someone answering the phone.")
            if not a.get("chat_or_instant_reply"):
                f.append("No instant reply for after-hours enquiries.")
    if reviews is not None and reviews < 40:
        f.append(f"{reviews or 0} Google reviews - competitors with more reviews win the map listings.")
    if rating is not None and rating < 4.3:
        f.append(f"{rating}★ on Google - an automatic review request after each job lifts this quickly.")
    return a


def recheck_companies(limit: int = 40) -> int:
    """Leads found before the Companies House key existed: check them now, and let the
    registered companies with an email address join the email queue."""
    if not COMPANIES_HOUSE_KEY:
        return 0
    rows = q("""SELECT id, name, email, tier FROM out_leads WHERE status='ready' AND company_number IS NULL
                AND email IS NOT NULL AND NOT email_ok AND NOT (audit ? 'ch_checked') ORDER BY created_at LIMIT %s;""", (limit,))
    moved = 0
    for r in rows:
        num = companies_house(r["name"])
        if num:
            x("UPDATE out_leads SET company_number=%s, email_ok=TRUE, channel_hint='email', updated_at=now() WHERE id=%s;",
              (num, r["id"]))
            moved += 1
        x("UPDATE out_leads SET audit = coalesce(audit,'{}'::jsonb) || '{\"ch_checked\": true}'::jsonb WHERE id=%s;", (r["id"],))
        time.sleep(0.6)     # Companies House allows 600 requests / 5 minutes
    log.info("Companies House recheck: %d of %d leads now verified for email", moved, len(rows))
    return moved


# ---------------------------------------------------------------- main
def find_new_leads(target: int) -> int:
    added, searches = 0, 0
    while added < target and searches < 25:
        tier, query, area = _next_search()
        searches += 1
        for p in places_search(query, area):
            if added >= target:
                break
            if p.get("businessStatus") not in (None, "OPERATIONAL"):
                continue
            if q1("SELECT 1 FROM out_leads WHERE place_id = %s;", (p["id"],)):
                continue
            name = p.get("displayName", {}).get("text", "")
            website = p.get("websiteUri")
            # chains and duplicate listings: one lead per business name / website
            domain = urlparse(website).netloc.lower().removeprefix("www.") if website else None
            if q1("SELECT 1 FROM out_leads WHERE lower(name) = lower(%s) OR (%s IS NOT NULL AND website ILIKE %s);",
                  (name, domain, f"%{domain}%")):
                continue
            email, src, home = find_email(website) if website else (None, None, "")
            if email and q1("SELECT 1 FROM out_suppression WHERE email = %s;", (email,)):
                email = None
            company = companies_house(name) or registered_on_site(name, home)
            email_ok = bool(email and company)
            a = audit(website, home, p.get("rating"), p.get("userRatingCount"))
            channel = "email" if email_ok else ("linkedin" if tier != "low" else "phone")
            x("""INSERT INTO out_leads (place_id, name, tier, category, area, address, website, phone, email,
                     email_source, company_number, email_ok, rating, reviews, audit, token, status, channel_hint)
                 VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,'ready',%s)
                 ON CONFLICT (place_id) DO NOTHING;""",
              (p["id"], name, tier, query, area, p.get("formattedAddress"), website, p.get("nationalPhoneNumber"),
               email, src, company, email_ok, p.get("rating"), p.get("userRatingCount"), json.dumps(a),
               secrets.token_urlsafe(9), channel))
            added += 1
            log.info("Lead: %s [%s/%s] email=%s company=%s -> %s", name, tier, query, bool(email), company, channel)
            time.sleep(0.5)
    log.info("Added %d new leads from %d searches", added, searches)
    return added
