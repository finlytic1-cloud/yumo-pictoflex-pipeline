"""
Hand-written cold emails, one set per niche. No AI writing: the earlier Claude-written emails read like
marketing copy ("just bumping this up in case it got buried", page-speed stats, HTTPS warnings) and got no replies.

What these are built to do:
- Short (under 80 words), plain text, read like one local person wrote them in two minutes.
- About the owner's real headache in their niche, not about us.
- Dec 2026 structure (styles 2 and 3): a one-sentence personalised compliment that proves we looked, then the
  offer as ideal outcome + time (30 days) + risk reversal (we keep working at no cost until it works).
- The goal is a booked 15-minute call. The ask names two days, so the reply can be one word ("Tuesday").
- Most addresses are info@ inboxes read by staff, so the email asks who the right person is.
- No links, no prices, no fake "Re:" on first emails. "Free" appears once, for the audit.
"""
import datetime as dt
import re

SIGN = "Ronak\nPictoflex Labs, Thornton Heath\n07405 644371"

# plural: how to name them; pain: the headache, as a plain observation; fix: what we set up, in one line;
# ask: the one-word question; job: the first thing we'd take off them (used in follow-ups); subj: subject lines
N = {
    "accountants": dict(
        outcome="your record chasing running on its own, so your team only deals with the clients who still haven't sent anything",
        plural="accountants", job="chasing clients for records",
        pain="January is close, and for most practices that means chasing clients for records by email and phone, one by one.",
        fix="I set that chasing up to run on its own: reminders go out, replies get logged, and your team only sees the clients who still haven't sent anything.",
        ask="Is chasing records a headache for you this year, or is it already sorted?",
        subj=["chasing records", "january chasing"]),
    "letting": dict(
        outcome="every repair chased and every certificate date flagged automatically, before anything lapses",
        plural="letting agents", job="repairs and certificate dates",
        pain="Most agents I speak to are juggling repairs, gas and electrical certificate dates and tenant messages across email, WhatsApp and spreadsheets.",
        fix="I set up the tracking and chasing so it runs on its own: contractors get chased, certificates get flagged before they lapse, landlords get updates.",
        ask="Is that a headache for you, or have you got it covered?",
        subj=["repairs and certificates", "certificate dates"]),
    "commercial": dict(
        outcome="maintenance jobs and compliance dates tracked and chased automatically, in one place",
        plural="property managers", job="maintenance jobs and compliance dates",
        pain="Block and commercial managers tend to have maintenance jobs, compliance dates and service charge chasing spread across inboxes and spreadsheets.",
        fix="I set that up to run on its own: jobs logged and chased, compliance dates flagged early, arrears reminders sent, all in one place.",
        ask="Is keeping on top of that a headache for you, or is it sorted?",
        subj=["compliance dates", "maintenance chasing"]),
    "trades": dict(
        outcome="every missed call texted back and every quote followed up automatically",
        plural="trade firms", job="enquiries and quote follow-ups",
        pain="Most firms lose work when they're on a job and can't answer the phone, and quotes go out but nobody has time to follow them up.",
        fix="I set up the follow-up so it runs on its own: missed calls get a text back, quotes get chased, booked customers get reminders and a review request.",
        ask="Do you lose jobs that way, or is it covered?",
        subj=["missed calls", "quote follow-ups"]),
    "waste": dict(
        outcome="bookings confirmed by text, permits tracked and unpaid invoices chased automatically",
        plural="waste and skip firms", job="bookings and paperwork",
        pain="Skip and waste firms seem to run on the phone: bookings, permits, waste transfer notes and chasing invoices, mostly by hand.",
        fix="I set up the admin so it runs on its own: bookings confirmed by text, permits and paperwork tracked, unpaid invoices chased.",
        ask="Is the paperwork side a headache for you, or is it sorted?",
        subj=["bookings and permits", "skip bookings"]),
    "brokers": dict(
        outcome="document requests and reminders going out on their own, with renewals flagged early",
        plural="brokers", job="chasing documents and renewals",
        pain="Most advisers I talk to lose hours chasing clients for payslips, ID and bank statements, and keeping on top of renewal dates.",
        fix="I set the chasing up to run on its own, so documents get requested and reminded and renewals get flagged early. Advice stays with you.",
        ask="Is document chasing a headache for you, or is it sorted?",
        subj=["chasing documents", "renewal dates"]),
    "fmcg": dict(
        outcome="trade orders landing in one place and unpaid invoices chased automatically",
        plural="wholesalers", job="orders by phone and WhatsApp",
        pain="Most wholesalers I see still take trade orders by phone, WhatsApp and paper, then type them up and chase payments by hand.",
        fix="I set that up so orders come in one place, get confirmed automatically, and unpaid invoices get chased without anyone remembering to.",
        ask="Is order taking a headache for you, or is it sorted?",
        subj=["trade orders", "whatsapp orders"]),
}
GENERIC = dict(
    outcome="the chasing, reminders and follow-ups running on their own",
    plural="local businesses", job="the admin",
    pain="Most owners I speak to lose hours every week to the same admin: chasing people, sending reminders and updating records.",
    fix="I set that up to run on its own, using the tools you already have, and you approve anything that matters.",
    ask="Is admin eating into your week, or have you got it sorted?",
    subj=["quick question", "admin question"])


def niche(key: str | None) -> dict:
    return N.get(key or "", GENERIC)


DESCRIPTORS = {"ltd", "limited", "llp", "plc", "uk", "chartered", "accountant", "accountants", "tax", "adviser",
               "advisers", "solicitor", "solicitors", "mortgage", "mortgages", "insurance", "broker", "brokers",
               "services", "financial", "&", "and", "croydon", "norbury", "mitcham", "sutton", "purley",
               "thornton", "heath", "london", "streatham"}


def short_name(name: str) -> str:
    """Trims trailing descriptors and places: 'Taxaccolega Chartered Accountants & Tax Advisers - Croydon' ->
    'Taxaccolega', but 'Just Mortgages Croydon' -> 'Just Mortgages' (never down to one short word)."""
    words = re.split(r"\s[-–|(]\s?|,", name or "")[0].split()
    while len(words) > 1 and words[-1].lower().strip(".") in DESCRIPTORS | {w.rstrip(".") for w in DESCRIPTORS}:
        if len(words) == 2 and len(words[0]) <= 5 and words[-1] != "&":
            break
        words.pop()
    while words and words[-1] in ("&", "and"):
        words.pop()
    return " ".join(words) or (name or "").strip()


def two_days(today: dt.date | None = None) -> str:
    """Two weekdays, 2 and 3 working days ahead: 'Tuesday or Wednesday'."""
    d, out = today or dt.date.today(), []
    while len(out) < 3:
        d += dt.timedelta(days=1)
        if d.weekday() < 5:
            out.append(d.strftime("%A"))
    return f"{out[1]} or {out[2]}"


AUDIT = ("I'd like to offer you a free 20-minute audit: I look at how you handle it now and show you "
         "the two or three things worth automating.")


def compliment(lead: dict) -> str:
    """One personalised sentence that proves we looked at them. Only uses facts we hold; falls back to a safe line."""
    name = short_name(lead.get("name", ""))
    a = lead.get("audit") or {}
    rating, reviews = a.get("rating") or lead.get("rating"), a.get("reviews") or lead.get("reviews")
    facts = [f"Business name: {name}", f"Category: {lead.get('category')}", f"Area: {lead.get('area')}",
             f"Website: {'yes' if lead.get('website') else 'no'}"]
    if rating is not None and reviews is not None:
        facts.append(f"Google: {rating} stars from {reviews} reviews")
    if a.get("online_booking"):
        facts.append("Their website already lets customers book or buy online")
    if a.get("chat_or_instant_reply"):
        facts.append("Their website has WhatsApp or live chat")
    try:
        from common import claude_json
        out = claude_json(
            "You write ONE opening sentence for a cold email from Ronak, a local business owner in Thornton Heath. "
            "It is a genuine, specific compliment that proves he looked at their business. Rules: use ONLY the facts "
            "given, never invent anything (no claims about their team, history, service or that he visited). "
            "Only praise a rating of 4.5 or more, or 30 or more reviews; if the facts give nothing worth praising, "
            "compliment something neutral and true (e.g. that they've built a practice in their area). British English, "
            "plain and warm, no hype, no exclamation marks, no emojis, under 25 words, mention the business by name.",
            "\n".join(facts) + '\n\nReturn ONLY JSON: {"sentence": "..."}', max_tokens=150, fast=True)
        line = re.sub(r"\s+", " ", out["sentence"]).strip()
        if 20 <= len(line) <= 200 and "!" not in line and name.split()[0].lower() in line.lower():
            return line
    except Exception:  # noqa: BLE001
        pass
    if rating and reviews and float(rating) >= 4.5 and int(reviews) >= 20:
        return f"{rating} stars from {reviews} Google reviews says a lot about how {name} looks after people."
    return f"I came across {name} while looking at local businesses around {lead.get('area') or 'Croydon'}."


def offer(d: dict) -> str:
    """Ideal outcome + in what time + risk reversal."""
    return (f"Within 30 days you'll have {d['outcome']}. "
            f"If it isn't working by then, I keep working on it at no cost until it is.")


def first(lead: dict, key: str | None, style: int) -> dict:
    """style 0: their headache, the fix, why us, then book the audit. style 1: very short, straight to the audit."""
    d = niche(key)
    name = short_name(lead.get("name", ""))
    days = two_days()
    if style == 0:
        body = (f"Hi,\n\nQuick one for whoever runs things at {name}.\n\n{d['pain']}\n\n{d['fix']}\n\n{WHY}\n\n"
                f"{AUDIT}\n\nWould {days} suit for a quick call? If that's not you, who would be best to ask?\n\n{SIGN}")
        subject = d["subj"][0]
    elif style == 2:   # compliment, who I am, outcome + 30 days + risk reversal, two-day ask
        body = (f"Hi,\n\n{compliment(lead)}\n\nI'm Ronak, I run Pictoflex Labs in Thornton Heath and help "
                f"{d['plural']} take {d['job']} off their team.\n\n{offer(d)}\n\n"
                f"Worth a 15-minute call on {days}? If that's not you, who would be best to ask?\n\n{SIGN}")
        subject = d["subj"][0]
    elif style == 3:   # same structure, shortest version
        body = (f"Hi,\n\n{compliment(lead)}\n\n{offer(d)}\n\nWorth a quick call on {days}?\n\n{SIGN}")
        subject = d["subj"][1]
    else:
        body = (f"Hi,\n\nI'm Ronak, I live in Thornton Heath and help {d['plural']} take the admin off their team.\n\n"
                f"For {name} I'd start with {d['job']}, set up to run on its own with the tools you already use.\n\n"
                f"Could I do a free 20-minute audit of how you handle it now and show you what I'd automate? "
                f"{days}, by phone or I can pop in.\n\n{SIGN}")
        subject = d["subj"][1]
    return {"subject": subject, "body": body}


def follow_up(lead: dict, key: str | None, step: int) -> str:
    d = niche(key)
    if step == 1:
        return (f"Hi,\n\nDid this reach the right person? The offer stands: within 30 days you'll have {d['outcome']}, "
                f"or I keep working at no cost until it is. Would {two_days()} work for 15 minutes?\n\nRonak")
    return (f"Hi,\n\nLast one from me. If the timing's wrong, reply \"later\" and I'll get in touch in the new year.\n\nRonak")


WHY = ("Why me: I'm local, I set it up around the tools you already use, you own it, "
       "and I'm a phone call away once it's running.")

OPT_OUT = "\n\nNot relevant? Reply \"no thanks\" and I won't email again."
