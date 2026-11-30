# Pictoflex outreach

Automated outreach for low / mid / high-end clients that learns what works.

| Job | Command (Render, root `outreach`) | When |
|---|---|---|
| setup | `python run.py setup` | once (also runs inside `daily`) |
| daily | `python run.py daily` - find + research ~60 leads, email you the LinkedIn/call digest | weekdays 07:30 UK |
| hourly | `python run.py hourly` - send this hour's emails + follow-ups, read replies | every hour |
| weekly | `python run.py weekly` - learning loop + report | Mondays 07:00 |
| web | `gunicorn web:app` - audit pages, booking/unsubscribe links, logging, `/dashboard?k=KEY` | always on |

Environment: `SUPABASE_*`, `ANTHROPIC_API_KEY`, `GOOGLE_API_KEY` (Places API (New) + PageSpeed Insights),
`COMPANIES_HOUSE_KEY`, `OUTREACH_GMAIL` + `OUTREACH_GMAIL_APP_PASSWORD` (or `OUTREACH_INBOXES` JSON for several inboxes), `OUTREACH_START_DATE` (YYYY-MM-DD),
`OUTREACH_PUBLIC_URL` (the web service URL), `DASHBOARD_KEY`, `NOTIFY_EMAIL`, `CALENDLY_URL`.
Set `OUTREACH_DRY_RUN=true` to write everything without sending.

Rules built in: cold email only to Companies-House-registered businesses (others go to the call / LinkedIn lists),
unsubscribe link in every email + suppression list, warm-up ramp (5/day, +1/day, max 20 per inbox - Gmail-safe),
weekday 08:00-17:00 sending, stop on any reply.
