-- Pictoflex HQ operating system. Additive only: everything lives in its own schema "hq".
-- No existing table is altered. Rollback: DROP SCHEMA hq CASCADE;
CREATE SCHEMA IF NOT EXISTS hq;
REVOKE ALL ON SCHEMA hq FROM PUBLIC;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN REVOKE ALL ON SCHEMA hq FROM anon; END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN REVOKE ALL ON SCHEMA hq FROM authenticated; END IF;
END $$;

CREATE TABLE hq.settings (key text PRIMARY KEY, value jsonb NOT NULL, updated_at timestamptz NOT NULL DEFAULT now());
INSERT INTO hq.settings (key,value) VALUES
  ('sending_enabled','false'), ('daily_limit','10'), ('contact_gap_days','30');

CREATE TABLE hq.stages (name text PRIMARY KEY, pos int NOT NULL, sendable boolean NOT NULL DEFAULT false, open boolean NOT NULL DEFAULT true);
INSERT INTO hq.stages VALUES
 ('Researching',1,false,true),('Qualified',2,false,true),('Ready for outreach',3,true,true),('Contacted',4,true,true),
 ('Replied',5,false,true),('Discovery booked',6,false,true),('Discovery completed',7,false,true),('Demo booked',8,false,true),
 ('Demo completed',9,false,true),('Proposal sent',10,false,true),('Negotiation',11,false,true),('Won',12,false,false),
 ('Lost',13,false,false),('Nurture',14,false,true),('Suppressed',15,false,false);

CREATE TABLE hq.campaigns (
  id serial PRIMARY KEY, name text NOT NULL UNIQUE, status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','paused','finished')),
  daily_limit int NOT NULL DEFAULT 10 CHECK (daily_limit BETWEEN 0 AND 50),
  tests_passed_at timestamptz, approved_at timestamptz, approved_by text, created_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE hq.templates (
  id serial PRIMARY KEY, campaign_id int REFERENCES hq.campaigns(id), kind text NOT NULL,   -- sequence | reply | onboarding | update
  key text NOT NULL, step int, day_offset int, variant text NOT NULL DEFAULT 'A', title text NOT NULL,
  subject text NOT NULL DEFAULT '', body text NOT NULL,
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','retired')), approved_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE (key,variant));

CREATE TABLE hq.prospects (
  lead_id int PRIMARY KEY REFERENCES public.out_leads(id),
  stage text NOT NULL DEFAULT 'Researching' REFERENCES hq.stages(name), niche text, region text, source text,
  researched_at timestamptz DEFAULT now(),
  legal_name text, company_number text, company_type text, company_status text,
  subscriber_type text NOT NULL DEFAULT 'unknown' CHECK (subscriber_type IN ('unknown','corporate','individual')),
  class_evidence text, class_verified_at timestamptz, class_verified_by text,
  decision_maker text, dm_role text, contact_email text, contact_phone text, contact_verified_at timestamptz,
  score int CHECK (score BETWEEN 0 AND 10), score_reasons jsonb NOT NULL DEFAULT '[]', score_manual boolean NOT NULL DEFAULT false,
  personal_line text, notes text, campaign_id int REFERENCES hq.campaigns(id),
  outreach_status text NOT NULL DEFAULT 'none' CHECK (outreach_status IN ('none','scheduled','in sequence','finished','stopped')),
  stop_reason text, last_contact_at timestamptz, next_action text, next_action_at date,
  reply_class text, opted_out boolean NOT NULL DEFAULT false,
  proposal_status text CHECK (proposal_status IN ('draft','sent','accepted','declined')), proposal_sent_at timestamptz, proposal_setup numeric, proposal_monthly numeric,
  outcome text CHECK (outcome IN ('won','lost')), outcome_at timestamptz, lost_reason text,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (subscriber_type='unknown' OR (class_verified_at IS NOT NULL AND class_evidence IS NOT NULL)));
CREATE INDEX ON hq.prospects (stage); CREATE INDEX ON hq.prospects (campaign_id);

-- Permanent do-not-contact list. Works with the existing out_suppression table; rows can never be edited or removed.
CREATE TABLE hq.suppression (id serial PRIMARY KEY, email text, domain text, phone text, reason text NOT NULL, source text, created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (coalesce(email,domain,phone) IS NOT NULL));
CREATE UNIQUE INDEX ON hq.suppression (lower(email)) WHERE email IS NOT NULL;
CREATE UNIQUE INDEX ON hq.suppression (lower(domain)) WHERE domain IS NOT NULL;

CREATE TABLE hq.messages (
  id serial PRIMARY KEY, lead_id int NOT NULL REFERENCES hq.prospects(lead_id), campaign_id int REFERENCES hq.campaigns(id),
  template_id int REFERENCES hq.templates(id), kind text NOT NULL DEFAULT 'sequence' CHECK (kind IN ('sequence','reply')), step int,
  to_email text NOT NULL, subject text NOT NULL, body text NOT NULL,
  status text NOT NULL DEFAULT 'queued' CHECK (status IN ('draft','queued','sending','accepted','bounced','failed','cancelled')),
  due_at timestamptz NOT NULL DEFAULT now(), attempts int NOT NULL DEFAULT 0, claimed_at timestamptz, sent_at timestamptz,
  approved_at timestamptz, message_id text UNIQUE, in_reply_to text, error text, dedupe_key text NOT NULL UNIQUE, created_at timestamptz NOT NULL DEFAULT now());
CREATE INDEX ON hq.messages (status,due_at);

CREATE TABLE hq.replies (id serial PRIMARY KEY, uid text NOT NULL UNIQUE, lead_id int REFERENCES hq.prospects(lead_id), message_id int REFERENCES hq.messages(id),
  from_email text, subject text, body text, class text, summary text, needs_review boolean NOT NULL DEFAULT false, handled_at timestamptz, received_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE hq.meetings (id serial PRIMARY KEY, lead_id int REFERENCES hq.prospects(lead_id), project_id int, kind text NOT NULL CHECK (kind IN ('discovery','demo','kickoff')),
  starts_at timestamptz, status text NOT NULL DEFAULT 'booked' CHECK (status IN ('booked','attended','no show','cancelled')), external_id text UNIQUE,
  answers jsonb NOT NULL DEFAULT '{}', qualified boolean, notes text, reminded_at timestamptz, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now());

-- Append-only event log: every dashboard number comes from here or from the source rows.
CREATE TABLE hq.events (id bigserial PRIMARY KEY, at timestamptz NOT NULL DEFAULT now(), type text NOT NULL, lead_id int, project_id int, message_id int,
  actor text NOT NULL DEFAULT 'system', meta jsonb NOT NULL DEFAULT '{}', dedupe_key text UNIQUE);
CREATE INDEX ON hq.events (type,at); CREATE INDEX ON hq.events (lead_id);

CREATE TABLE hq.projects (id serial PRIMARY KEY, client_key text NOT NULL UNIQUE, client_name text NOT NULL, client_type text NOT NULL DEFAULT 'core' CHECK (client_type IN ('core','secondary')),
  lead_id int REFERENCES hq.prospects(lead_id), status text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting','onboarding','building','testing','acceptance','live','ended')),
  agreement_signed_at timestamptz, agreement_ref text, payment_confirmed_at timestamptz, payment_ref text, started_at timestamptz,
  scope jsonb NOT NULL DEFAULT '[]', scope_agreed_at timestamptz, integrations jsonb NOT NULL DEFAULT '[]', accepted_at timestamptz, accepted_by text, go_live_at timestamptz, ended_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (status='waiting' OR (agreement_signed_at IS NOT NULL AND payment_confirmed_at IS NOT NULL)),
  CHECK (go_live_at IS NULL OR accepted_at IS NOT NULL));
ALTER TABLE hq.meetings ADD FOREIGN KEY (project_id) REFERENCES hq.projects(id);
CREATE TABLE hq.project_items (id serial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), kind text NOT NULL CHECK (kind IN ('milestone','requirement','access','question','test','training','review')),
  title text NOT NULL, owner text NOT NULL DEFAULT 'us' CHECK (owner IN ('us','client')), status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','done','blocked','not needed')),
  result text, due date, done_at timestamptz, sort int NOT NULL DEFAULT 0, client_visible boolean NOT NULL DEFAULT true, UNIQUE (project_id,kind,title));
CREATE TABLE hq.time_entries (id serial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), minutes int NOT NULL CHECK (minutes>0), note text, day date NOT NULL DEFAULT current_date);
CREATE TABLE hq.support_requests (id serial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), title text NOT NULL, status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')), opened_at timestamptz NOT NULL DEFAULT now(), closed_at timestamptz);
CREATE TABLE hq.workflow_runs (id bigserial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), workflow text NOT NULL, ok boolean NOT NULL, ref text, at timestamptz NOT NULL DEFAULT now(), UNIQUE (project_id,workflow,ref));
CREATE TABLE hq.costs (id serial PRIMARY KEY, month date NOT NULL, category text NOT NULL CHECK (category IN ('messaging','contractor','acquisition')), amount numeric NOT NULL CHECK (amount>=0), note text, campaign_id int REFERENCES hq.campaigns(id), created_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE hq.jobs (name text PRIMARY KEY, title text NOT NULL, enabled boolean NOT NULL DEFAULT false, every_minutes int NOT NULL, external boolean NOT NULL DEFAULT false, last_ok_at timestamptz);
INSERT INTO hq.jobs (name,title,every_minutes,external) VALUES
 ('enrich','Find missing contact details',1440,false),('qualify','Check company type and score prospects',1440,false),
 ('schedule','Schedule approved emails and follow-ups',60,false),('send','Send approved emails',60,true),
 ('replies','Read and sort replies',60,false),('meetings','Meeting reminders',60,false),('sales_tasks','Sales task reminders',1440,false),
 ('onboarding','Create onboarding tasks',60,false),('implementation','Implementation reminders',1440,false),
 ('health','Check every job is working',60,false),('weekly','Weekly management report',10080,false);
CREATE TABLE hq.job_runs (id bigserial PRIMARY KEY, job text NOT NULL REFERENCES hq.jobs(name), started_at timestamptz NOT NULL DEFAULT now(), ended_at timestamptz,
  status text NOT NULL DEFAULT 'running' CHECK (status IN ('running','ok','failed')), attempt int NOT NULL DEFAULT 1, detail jsonb NOT NULL DEFAULT '{}', error text);
CREATE INDEX ON hq.job_runs (job,started_at DESC);
CREATE TABLE hq.alerts (id bigserial PRIMARY KEY, key text NOT NULL, source text NOT NULL, message text NOT NULL, seen int NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(), last_at timestamptz NOT NULL DEFAULT now(), resolved_at timestamptz);
CREATE UNIQUE INDEX ON hq.alerts (key) WHERE resolved_at IS NULL;
CREATE TABLE hq.reports (id serial PRIMARY KEY, week_start date NOT NULL UNIQUE, body jsonb NOT NULL, created_at timestamptz NOT NULL DEFAULT now());

DO $$ DECLARE t text; BEGIN FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='hq' LOOP EXECUTE format('ALTER TABLE hq.%I ENABLE ROW LEVEL SECURITY',t); END LOOP; END $$;
