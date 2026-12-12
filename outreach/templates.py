"""
Hand-written cold emails, one set per niche. No AI writing: the earlier Claude-written emails read like
marketing copy ("just bumping this up in case it got buried", page-speed stats, HTTPS warnings) and got no replies.

What these are built to do:
- Short (under 80 words), plain text, read like one local person wrote them in two minutes.
- About the owner's real headache in their niche, not about us.
- End on a question they can answer in one word, so replying costs nothing. "No" is a fine answer too.
- Most addresses are info@ inboxes read by staff, so the email asks who the right person is.
- No links, no prices, no "free", no fake "Re:" on first emails.
"""
import re

SIGN = "Ronak\nPictoflex Labs, Thornton Heath\n07405 644371"

# plural: how to name them; pain: the headache, as a plain observation; fix: what we set up, in one line;
# ask: the one-word question; job: the first thing we'd take off them (used in follow-ups); subj: subject lines
N = {
    "accountants": dict(
        plural="accountants", job="chasing clients for records",
        pain="January is close, and for most practices that means chasing clients for records by email and phone, one by one.",
        fix="I set that chasing up to run on its own: reminders go out, replies get logged, and your team only sees the clients who still haven't sent anything.",
        ask="Is chasing records a headache for you this year, or is it already sorted?",
        subj=["chasing records", "january chasing"]),
    "letting": dict(
        plural="letting agents", job="repairs and certificate dates",
        pain="Most agents I speak to are juggling repairs, gas and electrical certificate dates and tenant messages across email, WhatsApp and spreadsheets.",
        fix="I set up the tracking and chasing so it runs on its own: contractors get chased, certificates get flagged before they lapse, landlords get updates.",
        ask="Is that a headache for you, or have you got it covered?",
        subj=["repairs and certificates", "certificate dates"]),
    "commercial": dict(
        plural="property managers", job="maintenance jobs and compliance dates",
        pain="Block and commercial managers tend to have maintenance jobs, compliance dates and service charge chasing spread across inboxes and spreadsheets.",
        fix="I set that up to run on its own: jobs logged and chased, compliance dates flagged early, arrears reminders sent, all in one place.",
        ask="Is keeping on top of that a headache for you, or is it sorted?",
        subj=["compliance dates", "maintenance chasing"]),
    "trades": dict(
        plural="trade firms", job="enquiries and quote follow-ups",
        pain="Most firms lose work when they're on a job and can't answer the phone, and quotes go out but nobody has time to follow them up.",
        fix="I set up the follow-up so it runs on its own: missed calls get a text back, quotes get chased, booked customers get reminders and a review request.",
        ask="Do you lose jobs that way, or is it covered?",
        subj=["missed calls", "quote follow-ups"]),
    "waste": dict(
        plural="waste and skip firms", job="bookings and paperwork",
        pain="Skip and waste firms seem to run on the phone: bookings, permits, waste transfer notes and chasing invoices, mostly by hand.",
        fix="I set up the admin so it runs on its own: bookings confirmed by text, permits and paperwork tracked, unpaid invoices chased.",
        ask="Is the paperwork side a headache for you, or is it sorted?",
        subj=["bookings and permits", "skip bookings"]),
    "brokers": dict(
        plural="brokers", job="chasing documents and renewals",
        pain="Most advisers I talk to lose hours chasing clients for payslips, ID and bank statements, and keeping on top of renewal dates.",
        fix="I set the chasing up to run on its own, so documents get requested and reminded and renewals get flagged early. Advice stays with you.",
        ask="Is document chasing a headache for you, or is it sorted?",
        subj=["chasing documents", "renewal dates"]),
    "fmcg": dict(
        plural="wholesalers", job="orders by phone and WhatsApp",
        pain="Most wholesalers I see still take trade orders by phone, WhatsApp and paper, then type them up and chase payments by hand.",
        fix="I set that up so orders come in one place, get confirmed automatically, and unpaid invoices get chased without anyone remembering to.",
        ask="Is order taking a headache for you, or is it sorted?",
        subj=["trade orders", "whatsapp orders"]),
}
GENERIC = dict(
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


def first(lead: dict, key: str | None, style: int) -> dict:
    """style 0: problem question. style 1: very short yes/no."""
    d = niche(key)
    name = short_name(lead.get("name", ""))
    if style == 0:
        body = (f"Hi,\n\nQuick one for whoever runs things at {name}.\n\n{d['pain']}\n\n{d['fix']}\n\n{WHY}\n\n{d['ask']}\n\n"
                f"If that's not you, who would be best to ask?\n\n{SIGN}")
        subject = d["subj"][0]
    else:
        body = (f"Hi,\n\nI'm Ronak, I live in Thornton Heath and help {d['plural']} take the admin off their team.\n\n"
                f"For {name} I'd start with {d['job']}, set up to run on its own with the tools you already use.\n\n"
                f"Would it be worth me explaining how that would work for you? A yes or no is fine.\n\n{SIGN}")
        subject = d["subj"][1]
    return {"subject": subject, "body": body}


def follow_up(lead: dict, key: str | None, step: int) -> str:
    d = niche(key)
    if step == 1:
        return (f"Hi,\n\nDid this reach the right person? If {d['job']} isn't a problem for you, just say so "
                f"and I'll leave you be.\n\nRonak")
    return (f"Hi,\n\nLast one from me. If {d['job']} ever becomes a headache, reply \"later\" and I'll check back "
            f"in the new year.\n\nRonak")


WHY = ("Why me: I'm local, I set it up around the tools you already use, you own it, "
       "and I'm a phone call away once it's running.")

OPT_OUT = "\n\nNot relevant? Reply \"no thanks\" and I won't email again."
