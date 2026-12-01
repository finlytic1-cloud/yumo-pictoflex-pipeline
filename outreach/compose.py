"""
Claude writes each message from the lead's research + the chosen variant.
"""
from common import (CALENDLY_URL, COMPANY_NAME, COMPANY_SITE, PUBLIC_URL, SENDER_NAME, TIERS, claude_json)

RULES = f"""
You write cold outreach for {COMPANY_NAME} ({COMPANY_SITE}), a small UK studio run by {SENDER_NAME} that builds
websites, automations and custom software for businesses. Rules:
- Sound like one real person who looked at their business, not a marketing team. British English. No hype words
  ("revolutionise", "game-changer", "skyrocket"), no exclamation marks, no emojis, no fake familiarity.
- Use ONLY the facts given about the business. Never invent numbers, clients, results or testimonials about
  {COMPANY_NAME}. Estimates must be framed as rough ("roughly", "could be") and conservative.
- Every sentence must agree with the facts. Don't praise something the facts don't support (35 reviews is not
  "strong"), don't contradict yourself, and don't guess what the business does beyond its category.
- One clear call to action. Plain text, short paragraphs.
- Don't include links, sign-off or unsubscribe line - they are added automatically.
""".strip()


def _facts(lead: dict) -> str:
    a = lead.get("audit") or {}
    return "\n".join(filter(None, [
        f"Business: {lead['name']} ({lead['category']}) in {lead['area']}",
        f"Website: {lead.get('website') or 'none'}",
        f"Google: {a.get('rating')}★ from {a.get('reviews')} reviews" if a.get("reviews") is not None else "",
        "Audit findings:\n- " + "\n- ".join(a.get("findings") or ["(nothing major found)"]),
    ]))


def email(lead: dict, variant: dict) -> dict:
    t = TIERS[lead["tier"]]
    spec = variant["spec"]
    out = claude_json(RULES, f"""
{_facts(lead)}

Tier: {t['label']}. What we can offer them: {t['offer']}.
Variant to use - angle: {spec['angle']} | tone: {spec['tone']} | call to action: {spec['cta']} |
length: {spec['length']} | subject style: {spec['subject_style']}

Write the first cold email. Return ONLY JSON: {{"subject": "...", "body": "..."}}""", max_tokens=700)
    return {"subject": out["subject"].strip()[:120], "body": out["body"].strip()}


def follow_up(lead: dict, first_subject: str, first_body: str, step: int) -> str:
    kind = ("a short, friendly bump (2-3 sentences) adding ONE new useful point from the findings"
            if step == 1 else "a polite final note (2 sentences) that you won't chase again, leaving the door open")
    out = claude_json(RULES, f"""
{_facts(lead)}

Your first email (subject "{first_subject}"):
{first_body}

They haven't replied. Write {kind}. Return ONLY JSON: {{"body": "..."}}""", max_tokens=400, fast=True)
    return out["body"].strip()


def linkedin(lead: dict, variant: dict) -> str:
    spec = variant["spec"]
    out = claude_json(RULES, f"""
{_facts(lead)}
Write a LinkedIn connection note to the owner/director. Angle: {spec['angle']}. Tone: {spec['tone']}.
CTA: {spec['cta']}. Max 280 characters. Return ONLY JSON: {{"note": "..."}}""", max_tokens=300, fast=True)
    return out["note"].strip()[:300]


def call_script(lead: dict, variant: dict) -> str:
    spec = variant["spec"]
    out = claude_json(RULES, f"""
{_facts(lead)}
Write a phone script for {SENDER_NAME}. Angle: {spec['angle']}. CTA: {spec['cta']}.
Include: a 30-second opener, then answers to "how much?", "we're fine thanks", "send me an email".
Return ONLY JSON: {{"script": "..."}}""", max_tokens=600, fast=True)
    return out["script"].strip()


def whatsapp(lead: dict, variant: dict) -> str:
    spec = variant["spec"]
    out = claude_json(RULES, f"""
{_facts(lead)}
Write a first WhatsApp message to this business from {SENDER_NAME}. Angle: {spec['angle']}. Tone: {spec['tone']}.
CTA: {spec['cta']}. 2-4 short sentences, under 400 characters, no links. Say who you are in the first line.
End with: "Reply STOP and I won't message again." Return ONLY JSON: {{"message": "..."}}""", max_tokens=300, fast=True)
    return out["message"].strip()[:600]


def footer(lead: dict) -> str:
    audit_link = f"{PUBLIC_URL}/a/{lead['token']}" if PUBLIC_URL else ""
    book_link = f"{PUBLIC_URL}/b/{lead['token']}" if PUBLIC_URL else CALENDLY_URL
    unsub = f"{PUBLIC_URL}/u/{lead['token']}" if PUBLIC_URL else "reply 'stop'"
    lines = [""]
    if audit_link:
        lines.append(f"Your free audit: {audit_link}")
    lines.append(f"Book 15 minutes: {book_link}")
    if PUBLIC_URL:
        lines.append(f"Recent local work: https://{COMPANY_SITE}/work")
    lines += ["", f"{SENDER_NAME}", f"{COMPANY_NAME} · {COMPANY_SITE}", "",
              f"Not relevant? {('Unsubscribe: ' + unsub) if PUBLIC_URL else 'Reply stop'} and I won't contact you again."]
    return "\n".join(lines)
