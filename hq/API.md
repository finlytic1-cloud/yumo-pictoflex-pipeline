# Pictoflex HQ agent API

`POST https://hszxsjsofmerwhebyixi.supabase.co/rest/v1/rpc/hq_agent`

Headers: `apikey: <Supabase publishable key>`, `x-hq-key: <the agent's own key>`, `content-type: application/json`
Body: `{"action": "...", "d": {...}}`

Make and revoke keys in HQ under Sales, Research. A key is shown once, stored only as a hash, lasts 90 days and allows 60 calls a minute. Every call is logged.

| Action | Permission | Input (`d`) | Returns |
|---|---|---|---|
| `prospects.get` | read | `id` | `{prospects:[one record with its research and sources]}` |
| `prospects.search` | read | `q`, `niche`, `region`, `stage`, `priority`, `min_score`, `limit` (100 at most) | `{prospects:[...]}`, best score first |
| `campaign.stats` | read | `niche`, `region`, `month` (YYYY-MM) | counts and rates from logged events |
| `summary` | read | none | today's research report, the last 7 days, and priorities |
| `tasks.list` | read | `limit` | open tasks |
| `tasks.create` | tasks | `title`*, `detail`, `id` (prospect), `due` (YYYY-MM-DD) | `{id}` |
| `decisions.create` | decisions | `decision`*, `reason`, `id` (prospect) | `{id}`. Permanent: can't be edited or deleted |
| `research.update` | research | `id`*, `field`* (services, service_area, booking_process, crm, marketing, channels), `value`*, `source`* (http address) | `{ok:true}`. Saved beside the engine's own finding, never over it |

Email, phone, decision-maker and company details appear only when the key also has the `contacts` permission.

Errors: 401 wrong, expired or revoked key. 429 too many calls. Otherwise 200 with `{"error": "..."}`.

Not available to any agent: sending or approving messages, campaigns, moving stages, the do-not-contact list, contact details, billing, client projects, job switches.
