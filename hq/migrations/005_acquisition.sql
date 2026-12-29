-- Acquisition engine. Additive only: new tables, new columns on hq.prospects, no change to public tables or existing rows' contact details.
INSERT INTO hq.settings (key,value) VALUES ('research_enabled','false'),('research_per_day','40'),('searches_per_day','20'),('places_month_cap','900'),('ai_month_cap_usd','5') ON CONFLICT DO NOTHING;
ALTER TABLE hq.prospects ADD contact_verified_by text, ADD manual_fields text[] NOT NULL DEFAULT '{}', ADD priority text CHECK (priority IN ('High priority','Medium priority','Low priority','Insufficient evidence','Contact eligibility review required')),
  ADD qualification jsonb NOT NULL DEFAULT '{}', ADD review_points int, ADD review_checked date, ADD company_checked_at timestamptz;

CREATE TABLE hq.discoveries (place_id text PRIMARY KEY, status text NOT NULL DEFAULT 'new' CHECK (status IN ('new','duplicate','rejected','added','unreadable')), reason text, lead_id int REFERENCES hq.prospects(lead_id), query text, area text,
  google jsonb, attempts int NOT NULL DEFAULT 0, next_try_at timestamptz NOT NULL DEFAULT now(), error text, found_at timestamptz NOT NULL DEFAULT now(), decided_at timestamptz);   -- google = working copy only, cleared as soon as the business is decided
CREATE INDEX ON hq.discoveries (status,next_try_at);
CREATE TABLE hq.research (lead_id int PRIMARY KEY REFERENCES hq.prospects(lead_id), status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','ok','unreadable')), facts jsonb NOT NULL DEFAULT '{}', sources jsonb NOT NULL DEFAULT '[]',
  attempts int NOT NULL DEFAULT 0, next_try_at timestamptz NOT NULL DEFAULT now(), error text, checked_at timestamptz);
CREATE TABLE hq.api_usage (day date NOT NULL, service text NOT NULL, calls int NOT NULL DEFAULT 0, tokens_in bigint NOT NULL DEFAULT 0, tokens_out bigint NOT NULL DEFAULT 0, cost_usd numeric NOT NULL DEFAULT 0, PRIMARY KEY (day,service));
CREATE TABLE hq.daily_reports (day date PRIMARY KEY, body jsonb NOT NULL, updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.tasks (id serial PRIMARY KEY, title text NOT NULL CHECK (length(title) BETWEEN 1 AND 300), detail text, lead_id int REFERENCES hq.prospects(lead_id), due date, status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','done')), created_by text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), done_at timestamptz);
CREATE TABLE hq.decisions (id serial PRIMARY KEY, decision text NOT NULL CHECK (length(decision) BETWEEN 1 AND 1000), reason text, lead_id int REFERENCES hq.prospects(lead_id), made_by text NOT NULL, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.agents (id serial PRIMARY KEY, name text NOT NULL UNIQUE, key_hash text NOT NULL UNIQUE, scopes text[] NOT NULL, active boolean NOT NULL DEFAULT true, expires_at timestamptz NOT NULL DEFAULT now()+interval '90 days', last_used_at timestamptz, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.agent_log (id bigserial PRIMARY KEY, agent_id int NOT NULL REFERENCES hq.agents(id), action text, ok boolean, at timestamptz NOT NULL DEFAULT now());
CREATE INDEX ON hq.agent_log (agent_id,at);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['discoveries','research','api_usage','daily_reports','tasks','decisions','agents','agent_log'] LOOP EXECUTE format('ALTER TABLE hq.%I ENABLE ROW LEVEL SECURITY',t); END LOOP; END $$;
CREATE TRIGGER permanent BEFORE UPDATE OR DELETE ON hq.decisions FOR EACH ROW EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.tasks FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
CREATE TRIGGER no_secrets BEFORE INSERT ON hq.decisions FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();

INSERT INTO hq.jobs (name,title,every_minutes) VALUES ('discover','Find new businesses',120),('daily','Daily research report',120) ON CONFLICT DO NOTHING;
UPDATE hq.jobs SET title='Read websites, find and check contact details',every_minutes=120 WHERE name='enrich';
UPDATE hq.jobs SET title='Check company type, then score and sort',every_minutes=120 WHERE name='qualify';

-- What Ronak types always wins. Automation (hq.actor = worker or agent) can fill these fields but never change one he set or checked.
CREATE FUNCTION hq.keep_manual() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
DECLARE bot boolean:=coalesce(current_setting('hq.actor',true),'')<>''; n jsonb:=to_jsonb(NEW); o jsonb:=to_jsonb(OLD); f text; keep jsonb:='{}'; was text; BEGIN
  IF bot THEN
    FOREACH f IN ARRAY OLD.manual_fields LOOP keep:=keep||jsonb_build_object(f,o->f); END LOOP;
    IF OLD.contact_verified_by='Ronak' THEN keep:=keep||jsonb_build_object('contact_email',o->'contact_email','contact_verified_at',o->'contact_verified_at','contact_verified_by',o->'contact_verified_by'); END IF;
    IF OLD.class_verified_by='Ronak' THEN FOREACH f IN ARRAY ARRAY['subscriber_type','class_evidence','class_verified_at','class_verified_by','company_number','company_type','company_status','legal_name'] LOOP keep:=keep||jsonb_build_object(f,o->f); END LOOP; END IF;
    IF 'contact_email'=ANY(OLD.manual_fields) AND n->>'contact_email' IS DISTINCT FROM o->>'contact_email' THEN keep:=keep||jsonb_build_object('contact_verified_at',o->'contact_verified_at','contact_verified_by',o->'contact_verified_by'); END IF;
    keep:=keep||jsonb_build_object('manual_fields',o->'manual_fields','opted_out',o->'opted_out');
    NEW:=jsonb_populate_record(NEW,keep);
    IF NEW.contact_verified_at IS NOT NULL AND OLD.contact_verified_at IS NULL THEN NEW.contact_verified_by:='worker'; END IF;
  ELSE
    FOREACH f IN ARRAY ARRAY['contact_email','contact_phone','decision_maker','dm_role','legal_name','company_number','niche','region','personal_line'] LOOP
      was:=o->>f; IF was IS NULL AND f='contact_email' THEN SELECT lower(email) INTO was FROM public.out_leads WHERE id=NEW.lead_id; ELSIF was IS NULL AND f='contact_phone' THEN SELECT phone INTO was FROM public.out_leads WHERE id=NEW.lead_id; END IF;
      IF n->>f IS DISTINCT FROM was AND NOT (n->>f IS NULL AND o->>f IS NULL) AND NOT f=ANY(NEW.manual_fields) THEN NEW.manual_fields:=NEW.manual_fields||f; END IF; END LOOP;
    IF NEW.contact_verified_at IS NOT NULL AND OLD.contact_verified_at IS NULL THEN NEW.contact_verified_by:='Ronak'; END IF;
  END IF;
  IF NEW.contact_verified_at IS NULL THEN NEW.contact_verified_by:=NULL; END IF; RETURN NEW; END $$;
CREATE TRIGGER keep_manual BEFORE UPDATE ON hq.prospects FOR EACH ROW EXECUTE FUNCTION hq.keep_manual();

CREATE FUNCTION hq.use_api(s text, c int, ti bigint DEFAULT 0, tout bigint DEFAULT 0, usd numeric DEFAULT 0) RETURNS void LANGUAGE sql SET search_path='' AS $$
  INSERT INTO hq.api_usage VALUES ((now() AT TIME ZONE 'Europe/London')::date,s,c,ti,tout,usd) ON CONFLICT (day,service) DO UPDATE SET calls=hq.api_usage.calls+excluded.calls,tokens_in=hq.api_usage.tokens_in+excluded.tokens_in,tokens_out=hq.api_usage.tokens_out+excluded.tokens_out,cost_usd=hq.api_usage.cost_usd+excluded.cost_usd $$;

-- a business is new only if its website, email and name are all unknown
CREATE FUNCTION hq.find_duplicate(nm text, site text, e text) RETURNS int LANGUAGE sql STABLE SET search_path='' AS $$
  SELECT l.id FROM public.out_leads l LEFT JOIN hq.prospects p ON p.lead_id=l.id WHERE
    (site<>'' AND regexp_replace(lower(coalesce(l.website,'')),'^(https?://)?(www\.)?([^/?#:]+).*$','\3')=regexp_replace(lower(site),'^(https?://)?(www\.)?([^/?#:]+).*$','\3'))
    OR (e<>'' AND lower(e) IN (lower(l.email),lower(p.contact_email)))
    OR (length(regexp_replace(lower(nm),'[^a-z0-9]','','g'))>3 AND regexp_replace(lower(l.name),'\m(ltd|limited|llp)\M|[^a-z0-9]','','g')=regexp_replace(lower(nm),'\m(ltd|limited|llp)\M|[^a-z0-9]','','g')) ORDER BY p.lead_id NULLS LAST LIMIT 1 $$;

CREATE FUNCTION hq.add_found(pid text, nm text, site text, niche_ text, area_ text, e text, rp int) RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE n int; BEGIN
  PERFORM pg_advisory_xact_lock(740022); n:=hq.find_duplicate(nm,site,e);
  IF n IS NOT NULL THEN UPDATE hq.discoveries SET status='duplicate',reason='Already have this business',google=NULL,decided_at=now() WHERE place_id=pid; RETURN NULL; END IF;
  INSERT INTO public.out_leads (place_id,name,tier,category,area,website,status) VALUES (pid,nm,'mid',niche_,area_,site,'skipped') RETURNING id INTO n;   -- "skipped" keeps the old outreach away
  INSERT INTO hq.prospects (lead_id,niche,region,source,campaign_id,review_points,review_checked) VALUES (n,niche_,area_,'Automatic discovery',(SELECT min(id) FROM hq.campaigns),rp,current_date);
  UPDATE hq.discoveries SET status='added',lead_id=n,google=NULL,decided_at=now() WHERE place_id=pid; PERFORM hq.log('researched',n,'worker','{}','found:'||n); RETURN n; END $$;

-- the only way research gets written
CREATE FUNCTION hq.research_save(lead int, f jsonb, src jsonb, who text DEFAULT 'worker') RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  PERFORM set_config('hq.actor',who,true);
  INSERT INTO hq.research (lead_id,status,facts,sources,checked_at) VALUES (lead,'ok',f,src,now()) ON CONFLICT (lead_id) DO UPDATE SET status='ok',facts=hq.research.facts||excluded.facts,sources=excluded.sources,checked_at=now(),attempts=0,error=NULL,next_try_at=now();
  UPDATE hq.prospects SET contact_email=coalesce(f->'email'->>'v',contact_email),contact_phone=coalesce(f->'phone'->>'v',contact_phone),
    contact_verified_at=CASE WHEN (f->'email'->>'ok')::boolean THEN now() WHEN f->'email'->>'v' IS NOT NULL THEN NULL ELSE contact_verified_at END, updated_at=now() WHERE lead_id=lead;
  PERFORM hq.log('site_read',lead,who,jsonb_build_object('pages',jsonb_array_length(src),'email_checked',coalesce((f->'email'->>'ok')::boolean,false)));
  PERFORM set_config('hq.actor','',true); END $$;

CREATE FUNCTION hq.company_save(lead int, c jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  PERFORM set_config('hq.actor','worker',true);
  INSERT INTO hq.research (lead_id,facts) VALUES (lead,jsonb_build_object('company',c)) ON CONFLICT (lead_id) DO UPDATE SET facts=hq.research.facts||excluded.facts;
  UPDATE hq.prospects SET company_checked_at=now(),company_number=coalesce(c->>'number',company_number),legal_name=coalesce(c->>'name',legal_name),company_type=coalesce(c->>'type',company_type),company_status=coalesce(c->>'status',company_status),
    subscriber_type=CASE WHEN (c->>'verified')::boolean THEN 'corporate' ELSE subscriber_type END,class_evidence=CASE WHEN (c->>'verified')::boolean THEN c->>'evidence' ELSE class_evidence END,
    class_verified_at=CASE WHEN (c->>'verified')::boolean THEN now() ELSE class_verified_at END,class_verified_by=CASE WHEN (c->>'verified')::boolean THEN 'worker' ELSE class_verified_by END,
    decision_maker=coalesce(c->'decision_maker'->>'name',decision_maker),dm_role=coalesce(c->'decision_maker'->>'role',dm_role),updated_at=now() WHERE lead_id=lead;
  PERFORM hq.log('class_checked',lead,'worker',jsonb_build_object('verified',c->'verified','number',c->'number'));
  PERFORM set_config('hq.actor','',true); END $$;

-- same ten points as before, now each with its evidence
CREATE OR REPLACE FUNCTION hq.rescore(lead int) RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE l public.out_leads; p hq.prospects; f jsonb; r jsonb:='[]'; s int:=0; e text; rp int; BEGIN
  SELECT * INTO l FROM public.out_leads WHERE id=lead; SELECT * INTO p FROM hq.prospects WHERE lead_id=lead; SELECT facts INTO f FROM hq.research WHERE lead_id=lead; f:=coalesce(f,'{}'); e:=coalesce(p.contact_email,l.email);
  IF p.score_manual THEN RETURN p.score; END IF;
  IF p.niche IN ('Kitchens','Bathrooms','Extensions & renovations') THEN s:=s+3; r:=r||jsonb_build_array('+3 core niche'||coalesce(': "'||(f->'fit'->>'q')||'" ('||(f->'fit'->>'src')||')','')); END IF;
  rp:=coalesce(p.review_points,CASE WHEN l.reviews>=50 THEN 2 WHEN l.reviews>=15 THEN 1 ELSE 0 END);
  IF rp=2 THEN s:=s+2; r:=r||jsonb_build_array('+2 50 or more Google reviews'||coalesce(' when checked '||to_char(p.review_checked,'DD Mon YYYY'),'')); ELSIF rp=1 THEN s:=s+1; r:=r||jsonb_build_array('+1 15 or more Google reviews'||coalesce(' when checked '||to_char(p.review_checked,'DD Mon YYYY'),'')); END IF;
  IF l.website IS NOT NULL THEN s:=s+1; r:=r||jsonb_build_array('+1 has a website: '||l.website); END IF;
  IF e IS NOT NULL AND l.website ILIKE '%'||split_part(e,'@',2)||'%' THEN s:=s+1; r:=r||jsonb_build_array('+1 email on their own domain: '||e); END IF;
  IF p.subscriber_type='corporate' THEN s:=s+2; r:=r||jsonb_build_array('+2 registered company confirmed: '||p.class_evidence); END IF;
  IF p.decision_maker IS NOT NULL THEN s:=s+1; r:=r||jsonb_build_array('+1 decision-maker known: '||p.decision_maker||coalesce(', '||p.dm_role,'')); END IF;
  UPDATE hq.prospects SET score=s,score_reasons=r,updated_at=now() WHERE lead_id=lead; RETURN s; END $$;

CREATE FUNCTION hq.qualify(lead int, moves boolean DEFAULT true) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.prospects; r hq.research; s int; pr text; why text; BEGIN
  PERFORM set_config('hq.actor','worker',true); s:=hq.rescore(lead); SELECT * INTO p FROM hq.prospects WHERE lead_id=lead; SELECT * INTO r FROM hq.research WHERE lead_id=lead; s:=p.score;
  IF r.lead_id IS NULL OR r.status<>'ok' THEN pr:='Insufficient evidence'; why:=CASE r.status WHEN 'unreadable' THEN 'Their website could not be read' ELSE 'Not researched yet' END;
  ELSIF r.facts->'fit'->>'v'='none' THEN pr:='Low priority'; why:='Their website does not show this kind of work: check by hand';
  ELSIF r.facts->'fit' IS NULL THEN pr:='Insufficient evidence'; why:='No clear statement of what they do on the pages read';
  ELSIF p.subscriber_type<>'corporate' THEN pr:='Contact eligibility review required'; why:=CASE p.subscriber_type WHEN 'individual' THEN 'Sole trader or partnership: needs consent before email' ELSE coalesce(r.facts->'company'->>'evidence','Company type not confirmed') END;
  ELSE pr:=CASE WHEN s>=8 THEN 'High priority' WHEN s>=6 THEN 'Medium priority' ELSE 'Low priority' END; why:='Score '||s||' of 10'; END IF;
  UPDATE hq.prospects SET priority=pr,qualification=jsonb_build_object('why',why,'at',now(),'opportunities',coalesce(r.facts->'opportunities','[]')) WHERE lead_id=lead;
  IF p.priority IS DISTINCT FROM pr THEN PERFORM hq.log('priority',lead,'worker',jsonb_build_object('from',p.priority,'to',pr,'summary',pr||': '||why)); END IF;
  IF moves AND p.stage='Researching' AND pr IN ('High priority','Medium priority') THEN PERFORM hq.set_stage(lead,'Qualified','worker','Automatic: '||why); END IF;
  PERFORM set_config('hq.actor','',true); RETURN pr; END $$;

CREATE FUNCTION hq.daily_report(d date) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 WITH b AS (SELECT d::timestamp AT TIME ZONE 'Europe/London' a,(d+1)::timestamp AT TIME ZONE 'Europe/London' z), e AS (SELECT e.* FROM hq.events e,b WHERE at>=a AND at<z), g AS (SELECT * FROM hq.discoveries,b WHERE found_at>=a AND found_at<z), h AS (SELECT * FROM hq.discoveries,b WHERE decided_at>=a AND decided_at<z)
 SELECT jsonb_build_object('discovered',(SELECT count(*) FROM g),'added',(SELECT count(*) FROM h WHERE status='added'),'researched',(SELECT count(DISTINCT lead_id) FROM e WHERE type='site_read'),'duplicates',(SELECT count(*) FROM h WHERE status='duplicate'),'rejected',(SELECT count(*) FROM h WHERE status='rejected'),
  'reasons',(SELECT coalesce(jsonb_object_agg(reason,n),'{}') FROM (SELECT coalesce(split_part(reason,':',1),'?') reason,count(*) n FROM h WHERE status IN ('rejected','unreadable') GROUP BY 1) z),
  'qualified',(SELECT count(DISTINCT lead_id) FROM e WHERE type='stage' AND meta->>'to'='Qualified'),'high_new',(SELECT count(DISTINCT lead_id) FROM e WHERE type='priority' AND meta->>'to'='High priority'),'high_total',(SELECT count(*) FROM hq.prospects WHERE priority='High priority'),
  'contacts_verified',(SELECT count(DISTINCT lead_id) FROM e WHERE type='site_read' AND (meta->>'email_checked')::boolean),'companies_verified',(SELECT count(DISTINCT lead_id) FROM e WHERE type='class_checked' AND (meta->>'verified')::boolean),
  'legal_review',(SELECT count(*) FROM hq.prospects WHERE priority='Contact eligibility review required'),'unreadable',(SELECT count(*) FROM h WHERE status='unreadable')+(SELECT count(*) FROM hq.research,b WHERE status='unreadable' AND checked_at>=a AND checked_at<z),
  'errors',(SELECT count(*) FROM hq.job_runs,b WHERE status='failed' AND started_at>=a AND started_at<z),'runs',(SELECT count(*) FROM hq.job_runs,b WHERE started_at>=a AND started_at<z AND job IN ('discover','enrich','qualify')),
  'cost_usd',(SELECT coalesce(round(sum(cost_usd),4),0) FROM hq.api_usage WHERE day=d),'usage',(SELECT coalesce(jsonb_object_agg(service,jsonb_build_object('calls',calls,'cost_usd',round(cost_usd,4))),'{}') FROM hq.api_usage WHERE day=d),'emails_sent',(SELECT count(*) FROM e WHERE type='sent')) $$;

-- second door for the HQ page
CREATE FUNCTION hq.acq(a text, d jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$ DECLARE k text; n int; v numeric; today date:=(now() AT TIME ZONE 'Europe/London')::date; BEGIN CASE a
WHEN 'snapshot' THEN RETURN jsonb_build_object('today',hq.daily_report(today),'reports',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT day,body FROM hq.daily_reports WHERE day<today ORDER BY day DESC LIMIT 14) x),
  'settings',(SELECT jsonb_object_agg(key,value) FROM hq.settings WHERE key IN ('research_enabled','research_per_day','searches_per_day','places_month_cap','ai_month_cap_usd')),
  'priorities',(SELECT coalesce(jsonb_object_agg(coalesce(z.priority,'Not checked yet'),z.n),'{}') FROM (SELECT priority,count(*) n FROM hq.prospects GROUP BY 1) z),'waiting',(SELECT count(*) FROM hq.discoveries WHERE status='new'),
  'month',(SELECT coalesce(jsonb_object_agg(service,jsonb_build_object('calls',c,'cost_usd',u)),'{}') FROM (SELECT service,sum(calls) c,round(sum(cost_usd),3) u FROM hq.api_usage WHERE day>=date_trunc('month',today) GROUP BY 1) z),
  'runs',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT job,started_at,ended_at,status,attempt,detail,error FROM hq.job_runs WHERE job IN ('discover','enrich','qualify','daily') ORDER BY id DESC LIMIT 12) x),
  'tasks',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT t.*,l.name FROM hq.tasks t LEFT JOIN public.out_leads l ON l.id=t.lead_id ORDER BY (t.status='open') DESC,t.due NULLS LAST,t.id DESC LIMIT 60) x),
  'decisions',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT * FROM hq.decisions ORDER BY id DESC LIMIT 30) x),'agents',(SELECT coalesce(jsonb_agg(to_jsonb(x)-'key_hash'),'[]') FROM hq.agents x));
WHEN 'research' THEN RETURN coalesce((SELECT to_jsonb(r) FROM hq.research r WHERE lead_id=(d->>'id')::int),'{}');
WHEN 'pause' THEN UPDATE hq.settings SET value=to_jsonb(d->>'on'='true'),updated_at=now() WHERE key='research_enabled'; PERFORM hq.log('research_switch',NULL,'Ronak',d); RETURN '{"ok":true}';
WHEN 'limit' THEN k:=d->>'key'; v:=(d->>'value')::numeric; IF k NOT IN ('research_per_day','searches_per_day','ai_month_cap_usd') THEN RAISE EXCEPTION 'Unknown limit'; END IF;
  IF v<0 OR v>(CASE k WHEN 'research_per_day' THEN 100 WHEN 'searches_per_day' THEN 29 ELSE 25 END) THEN RAISE EXCEPTION 'That limit is too high'; END IF; UPDATE hq.settings SET value=to_jsonb(v),updated_at=now() WHERE key=k; RETURN '{"ok":true}';
WHEN 'task' THEN INSERT INTO hq.tasks (title,detail,lead_id,due,created_by) VALUES (d->>'title',nullif(d->>'detail',''),nullif(d->>'lead_id','')::int,nullif(d->>'due','')::date,'Ronak') RETURNING id INTO n; RETURN jsonb_build_object('id',n);
WHEN 'task_done' THEN UPDATE hq.tasks SET status='done',done_at=now() WHERE id=(d->>'id')::int; RETURN '{"ok":true}';
WHEN 'decision' THEN INSERT INTO hq.decisions (decision,reason,made_by) VALUES (d->>'decision',nullif(d->>'reason',''),'Ronak') RETURNING id INTO n; RETURN jsonb_build_object('id',n);
WHEN 'new_key' THEN IF coalesce(btrim(d->>'name'),'')='' THEN RAISE EXCEPTION 'Name the agent'; END IF; IF NOT (SELECT coalesce(bool_and(s IN ('read','contacts','research','tasks','decisions')),false) FROM jsonb_array_elements_text(d->'scopes') s) THEN RAISE EXCEPTION 'Choose what it may do'; END IF;
  k:='hqa_'||replace(gen_random_uuid()::text||gen_random_uuid()::text,'-',''); INSERT INTO hq.agents (name,key_hash,scopes) VALUES (btrim(d->>'name'),encode(sha256(convert_to(k,'UTF8')),'hex'),ARRAY(SELECT jsonb_array_elements_text(d->'scopes'))); RETURN jsonb_build_object('key',k);
WHEN 'revoke' THEN UPDATE hq.agents SET active=false WHERE id=(d->>'id')::int; RETURN '{"ok":true}';
ELSE RAISE EXCEPTION 'Unknown action %',a; END CASE; END $$;

-- the door for other AI agents: POST /rest/v1/rpc/hq_agent with the agent's own key in the x-hq-key header. See hq/API.md.
CREATE FUNCTION public.hq_agent(action text, d jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE k text:=nullif(current_setting('request.headers',true),'')::jsonb->>'x-hq-key'; g hq.agents; need text; r jsonb; n int; i int; lim int; t text; BEGIN
  SELECT * INTO g FROM hq.agents WHERE key_hash=encode(sha256(convert_to(coalesce(k,''),'UTF8')),'hex') AND active AND expires_at>now();
  IF NOT FOUND THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE='PT401'; END IF;
  IF (SELECT count(*) FROM hq.agent_log WHERE agent_id=g.id AND at>now()-interval '1 minute')>=60 THEN RAISE EXCEPTION 'Too many requests' USING ERRCODE='PT429'; END IF;
  need:=CASE action WHEN 'prospects.get' THEN 'read' WHEN 'prospects.search' THEN 'read' WHEN 'campaign.stats' THEN 'read' WHEN 'summary' THEN 'read' WHEN 'tasks.list' THEN 'read' WHEN 'research.update' THEN 'research' WHEN 'tasks.create' THEN 'tasks' WHEN 'decisions.create' THEN 'decisions' END;
  UPDATE hq.agents SET last_used_at=now() WHERE id=g.id; INSERT INTO hq.agent_log (agent_id,action,ok) VALUES (g.id,left(action,40),need IS NOT NULL AND need=ANY(g.scopes));
  IF need IS NULL THEN RETURN '{"error":"unknown action"}'; END IF; IF NOT need=ANY(g.scopes) THEN RETURN jsonb_build_object('error','this key does not have the '||need||' permission'); END IF;
  i:=CASE WHEN d->>'id' ~ '^\d{1,9}$' THEN (d->>'id')::int END; lim:=least(greatest(CASE WHEN d->>'limit' ~ '^\d{1,4}$' THEN (d->>'limit')::int ELSE 25 END,1),100);
  CASE action
  WHEN 'prospects.get','prospects.search' THEN
    SELECT coalesce(jsonb_agg(to_jsonb(x)-CASE WHEN 'contacts'=ANY(g.scopes) THEN '{}'::text[] ELSE ARRAY['email','phone','decision_maker','dm_role'] END),'[]') INTO r FROM (SELECT p.lead_id id,l.name,l.website,p.niche,p.region,p.stage,p.score,CASE WHEN 'contacts'=ANY(g.scopes) THEN p.score_reasons ELSE (SELECT jsonb_agg(split_part(z.v,':',1)) FROM jsonb_array_elements_text(p.score_reasons) z(v)) END score_reasons,p.priority,p.qualification,p.legal_name,p.company_number,p.company_type,p.company_status,p.subscriber_type,hq.block_reason(p.lead_id) email_block,
      coalesce(p.contact_email,l.email) email,coalesce(p.contact_phone,l.phone) phone,p.decision_maker,p.dm_role,p.next_action,p.next_action_at,CASE WHEN action='prospects.get' THEN CASE WHEN 'contacts'=ANY(g.scopes) THEN s.facts ELSE s.facts-'email'-'phone'-'company'-'owner' END END research,s.checked_at researched_at,s.sources
      FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id LEFT JOIN hq.research s ON s.lead_id=p.lead_id
      WHERE CASE WHEN action='prospects.get' THEN p.lead_id=i ELSE (d->>'q' IS NULL OR l.name ILIKE '%'||(d->>'q')||'%' OR (s.facts-'email'-'phone'-'company'-'owner')::text ILIKE '%'||(d->>'q')||'%') AND (d->>'niche' IS NULL OR p.niche=d->>'niche') AND (d->>'region' IS NULL OR p.region=d->>'region') AND (d->>'stage' IS NULL OR p.stage=d->>'stage') AND (d->>'priority' IS NULL OR p.priority=d->>'priority')
        AND (d->>'min_score' IS NULL OR p.score>=(CASE WHEN d->>'min_score' ~ '^\d{1,2}$' THEN (d->>'min_score')::int END)) END ORDER BY p.score DESC NULLS LAST,p.lead_id LIMIT lim) x; RETURN jsonb_build_object('prospects',r);
  WHEN 'campaign.stats' THEN RETURN hq.metrics(jsonb_strip_nulls(jsonb_build_object('niche',d->>'niche','region',d->>'region','month',d->>'month')));
  WHEN 'summary' THEN RETURN jsonb_build_object('today',hq.daily_report((now() AT TIME ZONE 'Europe/London')::date),'recent_days',(SELECT coalesce(jsonb_agg(jsonb_build_object('day',day)||body),'[]') FROM (SELECT * FROM hq.daily_reports ORDER BY day DESC LIMIT 7) z),'priorities',(SELECT jsonb_object_agg(coalesce(z.priority,'Not checked yet'),z.n) FROM (SELECT priority,count(*) n FROM hq.prospects GROUP BY 1) z));
  WHEN 'tasks.list' THEN RETURN jsonb_build_object('tasks',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT * FROM hq.tasks WHERE status='open' ORDER BY due NULLS LAST,id LIMIT lim) x));
  WHEN 'tasks.create' THEN IF coalesce(btrim(d->>'title'),'')='' THEN RETURN '{"error":"title is required"}'; END IF; INSERT INTO hq.tasks (title,detail,lead_id,due,created_by) VALUES (left(d->>'title',300),left(d->>'detail',2000),(SELECT lead_id FROM hq.prospects WHERE lead_id=i),CASE WHEN d->>'due' ~ '^\d{4}-\d\d-\d\d$' THEN (d->>'due')::date END,'agent: '||g.name) RETURNING id INTO n; RETURN jsonb_build_object('id',n);
  WHEN 'decisions.create' THEN IF coalesce(btrim(d->>'decision'),'')='' THEN RETURN '{"error":"decision is required"}'; END IF; INSERT INTO hq.decisions (decision,reason,lead_id,made_by) VALUES (left(d->>'decision',1000),left(d->>'reason',2000),(SELECT lead_id FROM hq.prospects WHERE lead_id=i),'agent: '||g.name) RETURNING id INTO n; RETURN jsonb_build_object('id',n);
  WHEN 'research.update' THEN t:=d->>'field'; IF t IS NULL OR t NOT IN ('services','service_area','booking_process','crm','marketing','channels') THEN RETURN '{"error":"that field cannot be changed by an agent"}'; END IF;
    IF coalesce(d->>'source','') !~ '^https?://' OR coalesce(btrim(d->>'value'),'')='' THEN RETURN '{"error":"a value and an http source are required"}'; END IF; IF NOT EXISTS (SELECT 1 FROM hq.prospects WHERE lead_id=i) THEN RETURN '{"error":"prospect not found"}'; END IF;
    INSERT INTO hq.research (lead_id) VALUES (i) ON CONFLICT DO NOTHING; UPDATE hq.research SET facts=facts||jsonb_build_object('agent_'||t,jsonb_build_object('v',left(d->>'value',1000),'src',left(d->>'source',500),'by',g.name,'at',now())) WHERE lead_id=i; PERFORM hq.log('edited',i,'agent: '||g.name,jsonb_build_object('summary',t)); RETURN '{"ok":true}';
  END CASE; END $$;
REVOKE ALL ON FUNCTION public.hq_agent(text,jsonb) FROM PUBLIC;
DO $$ BEGIN IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN GRANT EXECUTE ON FUNCTION public.hq_agent(text,jsonb) TO anon; END IF; IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN REVOKE ALL ON FUNCTION public.hq_agent(text,jsonb) FROM authenticated; END IF; END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA hq FROM PUBLIC;
