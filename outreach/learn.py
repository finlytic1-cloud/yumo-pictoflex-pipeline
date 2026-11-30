"""
Weekly learning loop (Mondays).

1. Results per tier x channel x variant: tried, replies, positive replies/bookings.
2. Variants that have had a fair test (>= 40 leads) and are clearly behind the tier's
   best (their chance of being best < 5%) are switched off.
3. Claude studies what the winners have in common and writes 1-2 new challenger
   variants per tier/channel, so the system keeps improving instead of settling.
4. A plain-English report is saved and emailed to you.
"""
import json
import random

import variants
from common import claude_json, log, q, x
from inbox import notify

MIN_TESTS = 40


def prob_best(rows: list[dict], draws: int = 4000) -> dict:
    wins = {r["id"]: 0 for r in rows}
    for _ in range(draws):
        best = max(rows, key=lambda r: random.betavariate(1 + r["wins"], 1 + max(0, r["tried"] - r["wins"])))
        wins[best["id"]] += 1
    return {k: v / draws for k, v in wins.items()}


def run() -> None:
    variants.ensure_seeded()
    all_rows = variants.stats()
    report, summary_stats = [], {}
    for tier in ("high", "mid", "low"):
        for channel in ("email", "linkedin", "phone"):
            rows = [r for r in all_rows if r["tier"] == tier and r["channel"] == channel and r["active"]]
            if not rows:
                continue
            pb = prob_best(rows)
            lines = []
            for r in sorted(rows, key=lambda r: -pb[r["id"]]):
                rate = (r["wins"] / r["tried"] * 100) if r["tried"] else 0
                lines.append(f"  {r['name']}: {r['tried']} tried, {r['replies']} replies, {r['wins']} wins "
                             f"({rate:.1f}%), chance it's the best {pb[r['id']]*100:.0f}%")
                if r["tried"] >= MIN_TESTS and pb[r["id"]] < 0.05 and len(rows) > 2:
                    x("UPDATE out_variants SET active=FALSE WHERE id=%s;", (r["id"],))
                    lines[-1] += "  -> retired"
            summary_stats[f"{tier}/{channel}"] = [{k: (float(v) if isinstance(v, (int, float)) else v)
                                                   for k, v in r.items() if k != "spec"} for r in rows]
            report.append(f"{tier.upper()} / {channel}\n" + "\n".join(lines))

            tested = sum(r["tried"] for r in rows)
            if tested >= 20:     # enough data to learn from: write a challenger
                best = max(rows, key=lambda r: pb[r["id"]])
                try:
                    new = claude_json(
                        "You improve cold outreach for a UK software/web studio. Return ONLY JSON.",
                        f"Tier: {tier}. Channel: {channel}. Variant results (spec + numbers):\n"
                        + json.dumps([{"name": r["name"], "spec": r["spec"], "tried": r["tried"], "wins": r["wins"],
                                       "replies": r["replies"]} for r in rows], default=str)
                        + f"\nThe current leader is '{best['name']}'. Write ONE new challenger variant that keeps what "
                          "seems to work and changes one meaningful thing. Same keys as the specs: "
                          '{"name": "kebab-case", "angle": "...", "tone": "...", "cta": "...", "length": "...", '
                          '"subject_style": "...", "why": "one line hypothesis"}', max_tokens=500)
                    x("INSERT INTO out_variants (tier, channel, name, spec, parent_id) VALUES (%s,%s,%s,%s,%s);",
                      (tier, channel, new["name"][:60], json.dumps(new), best["id"]))
                    report.append(f"  + new challenger '{new['name']}': {new.get('why', '')}")
                except Exception as exc:  # noqa: BLE001
                    log.warning("Challenger generation failed for %s/%s: %s", tier, channel, exc)

    funnel = q("""SELECT tier, COUNT(*) FILTER (WHERE status<>'ready' AND status<>'new') AS contacted,
                         COUNT(*) FILTER (WHERE status IN ('interested','booked','won')) AS positive,
                         COUNT(*) FILTER (WHERE status IN ('booked','won')) AS booked,
                         COUNT(*) FILTER (WHERE status='won') AS won
                  FROM out_leads GROUP BY tier ORDER BY tier;""")
    head = "FUNNEL (all time)\n" + "\n".join(
        f"  {f['tier']}: {f['contacted']} contacted -> {f['positive']} positive -> {f['booked']} booked -> {f['won']} won"
        for f in funnel)
    text = head + "\n\n" + "\n\n".join(report)
    x("INSERT INTO out_learnings (summary, stats) VALUES (%s,%s);", (text, json.dumps(summary_stats, default=str)))
    notify("Weekly outreach report", text)
    log.info("Weekly report:\n%s", text)
