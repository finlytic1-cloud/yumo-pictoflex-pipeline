-- Pictoflex outreach system. Safe to re-run.

CREATE TABLE IF NOT EXISTS out_leads (
    id              SERIAL PRIMARY KEY,
    place_id        TEXT UNIQUE,
    name            TEXT NOT NULL,
    tier            TEXT NOT NULL,              -- low | mid | high
    category        TEXT,                       -- the search that found it, e.g. "dental practice"
    area            TEXT,
    address         TEXT,
    website         TEXT,
    phone           TEXT,
    email           TEXT,
    email_source    TEXT,
    company_number  TEXT,                       -- Companies House match (needed before cold email)
    email_ok        BOOLEAN DEFAULT FALSE,      -- legal + deliverable to email
    rating          NUMERIC,
    reviews         INTEGER,
    audit           JSONB,
    token           TEXT UNIQUE,                -- public id used in links
    status          TEXT NOT NULL DEFAULT 'new',
        -- new | ready | contacted | replied | interested | booked | won | lost | not_now | unsubscribed | bounced | skipped
    channel_hint    TEXT,                       -- email | linkedin | phone
    next_action_at  TIMESTAMPTZ,
    notes           TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_out_leads_status ON out_leads (status, tier);

CREATE TABLE IF NOT EXISTS out_variants (
    id          SERIAL PRIMARY KEY,
    tier        TEXT NOT NULL,
    channel     TEXT NOT NULL,                  -- email | linkedin | phone
    name        TEXT NOT NULL,
    spec        JSONB NOT NULL,                 -- angle, tone, cta, length, subject_style, notes
    active      BOOLEAN NOT NULL DEFAULT TRUE,
    parent_id   INTEGER REFERENCES out_variants(id),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS out_messages (
    id          SERIAL PRIMARY KEY,
    lead_id     INTEGER NOT NULL REFERENCES out_leads(id),
    channel     TEXT NOT NULL,
    variant_id  INTEGER REFERENCES out_variants(id),
    step        INTEGER NOT NULL DEFAULT 0,     -- 0 = first touch, 1/2 = follow-ups
    inbox       TEXT,
    to_email    TEXT,
    subject     TEXT,
    body        TEXT,
    message_id  TEXT,                           -- RFC Message-ID, for threading + reply matching
    status      TEXT NOT NULL DEFAULT 'queued', -- queued | sent | failed | drafted
    sent_at     TIMESTAMPTZ,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_out_messages_lead ON out_messages (lead_id);

CREATE TABLE IF NOT EXISTS out_events (
    id          SERIAL PRIMARY KEY,
    lead_id     INTEGER REFERENCES out_leads(id),
    message_id  INTEGER REFERENCES out_messages(id),
    type        TEXT NOT NULL,
        -- sent | audit_view | booking_click | reply_positive | reply_neutral | reply_negative | unsubscribe | bounce
        -- | booked | won | lost | linkedin_sent | linkedin_reply | call_made | call_interested | call_no
    meta        JSONB,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_out_events_lead ON out_events (lead_id, type);

CREATE TABLE IF NOT EXISTS out_suppression (
    email       TEXT PRIMARY KEY,
    reason      TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS out_learnings (
    id          SERIAL PRIMARY KEY,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    summary     TEXT,
    stats       JSONB
);

CREATE TABLE IF NOT EXISTS out_state (
    key         TEXT PRIMARY KEY,
    value       JSONB
);
