"""
Message variants and how the system picks between them.

Every first message uses one variant (an angle + tone + call to action) for its
tier and channel. Picking uses Thompson sampling: each variant's success rate is
a Beta(1 + wins, 1 + losses) guess, we draw from each and send the highest draw.
Winners get more traffic automatically; new variants still get tried.

A "win" = the lead replied positively, clicked to book, or booked/was marked won.
"""
import json
import random

from common import q, x

SEED = {
    "email": [
        {"name": "audit-findings", "angle": "Lead with the 1-2 most striking findings from their audit, then offer to fix them.",
         "tone": "friendly, direct, plain English", "cta": "Reply 'yes' and I'll send the full audit / book a 15-min call",
         "length": "70-100 words", "subject_style": "lowercase, specific to their business, e.g. 'quick thing on {name}'s site'"},
        {"name": "lost-revenue", "angle": "Estimate the enquiries/bookings they likely lose after hours or from slow replies, in £, conservatively.",
         "tone": "calm, numbers-first", "cta": "Worth a 15-minute call to see if it applies to you?",
         "length": "80-110 words", "subject_style": "question about missed enquiries"},
        {"name": "competitor-gap", "angle": "Point out what better-ranked local competitors do that they don't (reviews, booking, speed) - no names.",
         "tone": "helpful, slightly provocative", "cta": "Want me to show you what they're doing differently?",
         "length": "70-100 words", "subject_style": "'{area} {category}s' + curiosity"},
        {"name": "done-for-you-offer", "angle": "Lead with the concrete offer for their tier and a no-risk element (fixed price, they own it).",
         "tone": "confident, concise", "cta": "Shall I send over what it would look like for you?",
         "length": "60-90 words", "subject_style": "the offer in 4-6 words"},
    ],
    "linkedin": [
        {"name": "peer-observation", "angle": "Short connection note: one genuine observation about their business, no pitch.",
         "tone": "human, curious", "cta": "Open question", "length": "under 280 characters", "subject_style": ""},
        {"name": "value-first", "angle": "Offer the free audit you've already done for them.",
         "tone": "generous", "cta": "Happy to send it over?", "length": "under 280 characters", "subject_style": ""},
    ],
    "whatsapp": [
        {"name": "wa-discovery", "angle": "Say who you are and that you're local. Ask their niche's discovery question "
         "word for word. One short line on what you do: set up and connect the tools they already use, then add AI on top "
         "that does the repetitive work.", "tone": "local, friendly, brief, curious - not salesy",
         "cta": "Ask them to reply with how they do it now", "length": "2-4 sentences", "subject_style": ""},
        {"name": "wa-finding-question", "angle": "Mention ONE specific finding from their audit (skip it if there are none), "
         "then ask their niche's discovery question.", "tone": "helpful, plain English",
         "cta": "Worth a quick 10-minute call?", "length": "2-4 sentences", "subject_style": ""},
        {"name": "wa-demo-offer", "angle": "Offer to show a 2-minute demo of how the repetitive work in their niche could run "
         "itself, using their existing tools.", "tone": "confident, concise",
         "cta": "Shall I send you a quick demo?", "length": "2-3 sentences", "subject_style": ""},
    ],
    "phone": [
        {"name": "audit-call", "angle": "Call about one specific finding, offer to fix it this week.",
         "tone": "local, friendly", "cta": "Book a 15-minute look", "length": "30-second opener + 3 objection answers",
         "subject_style": ""},
        {"name": "free-website", "angle": "Free website, they only pay monthly care.",
         "tone": "straightforward", "cta": "Can I send you a mock-up?", "length": "30-second opener + 3 objection answers",
         "subject_style": ""},
    ],
}


RETIRED = {"whatsapp": ["wa-audit-finding", "wa-free-website"]}   # replaced by the Road to £10k openers


def ensure_seeded() -> None:
    for tier in ("low", "mid", "high"):
        for channel, items in SEED.items():
            for v in items:
                exists = q("SELECT 1 FROM out_variants WHERE tier=%s AND channel=%s AND name=%s;", (tier, channel, v["name"]))
                if not exists:
                    x("INSERT INTO out_variants (tier, channel, name, spec) VALUES (%s,%s,%s,%s);",
                      (tier, channel, v["name"], json.dumps(v)))
    for channel, names in RETIRED.items():
        x("UPDATE out_variants SET active = FALSE WHERE channel = %s AND name = ANY(%s) AND active;", (channel, names))


WIN_TYPES = ("reply_positive", "booking_click", "booked", "won", "linkedin_reply", "call_interested",
             "whatsapp_reply", "whatsapp_click")


def stats(tier: str | None = None, channel: str | None = None) -> list[dict]:
    """Per-variant counts: leads tried and leads won (first-touch attribution)."""
    return q(f"""
        SELECT v.id, v.tier, v.channel, v.name, v.spec, v.active,
               COUNT(DISTINCT m.lead_id) AS tried,
               COUNT(DISTINCT m.lead_id) FILTER (WHERE EXISTS (
                   SELECT 1 FROM out_events e WHERE e.lead_id = m.lead_id AND NOT COALESCE((e.meta->>'bot')::boolean, false) AND e.type IN %s)) AS wins,
               COUNT(DISTINCT m.lead_id) FILTER (WHERE EXISTS (
                   SELECT 1 FROM out_events e WHERE e.lead_id = m.lead_id AND NOT COALESCE((e.meta->>'bot')::boolean, false) AND e.type LIKE 'reply_%%')) AS replies,
               COUNT(DISTINCT m.lead_id) FILTER (WHERE EXISTS (
                   SELECT 1 FROM out_events e WHERE e.lead_id = m.lead_id AND NOT COALESCE((e.meta->>'bot')::boolean, false) AND e.type = 'audit_view')) AS views
        FROM out_variants v
        LEFT JOIN out_messages m ON m.variant_id = v.id AND m.step = 0 AND m.status IN ('sent', 'drafted')
        WHERE (%s IS NULL OR v.tier = %s) AND (%s IS NULL OR v.channel = %s)
        GROUP BY v.id ORDER BY v.tier, v.channel, v.id;""", (WIN_TYPES, tier, tier, channel, channel))


def pick(tier: str, channel: str) -> dict:
    rows = [r for r in stats(tier, channel) if r["active"]]
    best, best_draw = None, -1.0
    for r in rows:
        draw = random.betavariate(1 + r["wins"], 1 + max(0, r["tried"] - r["wins"]))
        if draw > best_draw:
            best, best_draw = r, draw
    return best
