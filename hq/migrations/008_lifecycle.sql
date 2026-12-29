-- Client lifecycle, internal notices, message drafts, payments, weekly report and daily snapshots. Additive; no client is contacted from here.
CREATE TABLE hq.lifecycle (key text PRIMARY KEY, pos int NOT NULL, title text NOT NULL, starts text NOT NULL, needs text NOT NULL, finishes text NOT NULL, fallback text NOT NULL);
INSERT INTO hq.lifecycle VALUES
('agreement',1,'Agreement','Deal moved to Won and a project started','Client name, contact, email, agreed scope and price','Signed agreement recorded, with where it is kept','Send the agreement yourself and record it here when it comes back signed'),
('payment',2,'First payment','Agreement signed','Stripe invoice or bank reference','First payment recorded in full','Check Stripe or your bank, then press Confirm'),
('onboarding',3,'Onboarding','Agreement and payment both recorded','Contact email','Welcome and questionnaire sent, kickoff booked','Copy the drafts and send them from your own inbox'),
('kickoff',4,'Kickoff meeting','Kickoff booked','Date and time. Google Meet link comes from Calendly','Kickoff marked as attended','Ring the client and mark the milestone done'),
('requirements',5,'Requirements and access','Kickoff held','Questionnaire answers, access invitations, data agreement, agreed scope','Every question, requirement and access item done, scope agreed','Go through the list with the client on a call'),
('implementation',6,'Implementation','Requirements complete','Approved wording and connected systems','Every build task done','Log what is blocked and give the client a new date'),
('testing',7,'Testing','Build finished','Test evidence','Every test passed','A failed test creates a fix task. Test again after the fix'),
('acceptance',8,'Client acceptance','All tests passed','Who accepted, and how','Acceptance recorded','If they reject it, record why. It goes back to the build stage'),
('golive',9,'Go-live','Client accepted','Go-live checklist','Checklist done and marked live','Keep it paused and tell the client the new date'),
('training',10,'Training and handover','Live','Guide and walkthrough','Training items done','Send the written guide and offer another call'),
('support',11,'Ongoing support and monthly reviews','Training finished','Client figures for the month','30 days before the term ends','Reviews and support can be logged by hand at any time'),
('renewal',12,'Renewal','30 days before the term ends','Client''s decision','Renewed, or notice given','Ring the client. Nothing renews or ends by itself'),
('offboarding',13,'Offboarding','Notice given or cancelled','Leaving date and reason','Offboarding checklist done','Work through the checklist by hand'),
('ended',14,'Ended','Offboarding finished','','','Records are kept');
ALTER TABLE hq.lifecycle ENABLE ROW LEVEL SECURITY;

ALTER TABLE hq.projects ADD contact_name text, ADD contact_email text, ADD contact_phone text, ADD setup_fee numeric, ADD monthly_fee numeric, ADD term_months int NOT NULL DEFAULT 3 CHECK (term_months BETWEEN 1 AND 36), ADD term_end date, ADD stage text NOT NULL DEFAULT 'agreement' REFERENCES hq.lifecycle(key), ADD stage_at timestamptz NOT NULL DEFAULT now(),
  ADD payment_failed_at timestamptz, ADD ending_at timestamptz, ADD end_reason text, ADD renewals int NOT NULL DEFAULT 0;
ALTER TABLE hq.project_items DROP CONSTRAINT project_items_kind_check, ADD CONSTRAINT project_items_kind_check CHECK (kind IN ('milestone','requirement','access','question','test','training','review','admin','build','golive','offboarding'));
ALTER TABLE hq.project_items DROP CONSTRAINT project_items_status_check, ADD CONSTRAINT project_items_status_check CHECK (status IN ('open','doing','blocked','failed','done','not needed'));
ALTER TABLE hq.project_items ADD created_at timestamptz NOT NULL DEFAULT now(), ADD updated_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hq.meetings DROP CONSTRAINT meetings_kind_check, ADD CONSTRAINT meetings_kind_check CHECK (kind IN ('discovery','demo','kickoff','review','training')), ADD link text;
ALTER TABLE hq.support_requests ADD detail text, ADD priority text NOT NULL DEFAULT 'normal' CHECK (priority IN ('urgent','normal','change')), ADD answer text;

CREATE TABLE hq.project_stages (id bigserial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), stage text NOT NULL, entered_at timestamptz NOT NULL DEFAULT now(), left_at timestamptz);
CREATE TABLE hq.acceptances (id serial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), accepted boolean NOT NULL, by_who text NOT NULL, how text, notes text, at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.payment_events (external_id text PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), kind text NOT NULL CHECK (kind IN ('paid','failed','refunded')), amount numeric NOT NULL, at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.client_messages (id serial PRIMARY KEY, project_id int NOT NULL REFERENCES hq.projects(id), template text NOT NULL, to_email text, subject text NOT NULL, body text NOT NULL, status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','sending','sent','failed','cancelled')),
  attempts int NOT NULL DEFAULT 0, error text, sent_how text, dedupe_key text NOT NULL UNIQUE, created_at timestamptz NOT NULL DEFAULT now(), approved_at timestamptz, claimed_at timestamptz, sent_at timestamptz);
CREATE TABLE hq.notices (id bigserial PRIMARY KEY, key text NOT NULL UNIQUE, title text NOT NULL, body text, level text NOT NULL DEFAULT 'info' CHECK (level IN ('info','action','problem')), tab text, project_id int, lead_id int, created_at timestamptz NOT NULL DEFAULT now(), read_at timestamptz);
CREATE TABLE hq.finance (day date PRIMARY KEY, body jsonb NOT NULL, at timestamptz NOT NULL DEFAULT now());
CREATE TABLE hq.snapshots (day date NOT NULL, tbl text NOT NULL, rows int NOT NULL, hash text NOT NULL, data jsonb NOT NULL, verified boolean NOT NULL DEFAULT false, at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (day,tbl));
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['project_stages','acceptances','payment_events','client_messages','notices','finance','snapshots'] LOOP EXECUTE format('ALTER TABLE hq.%I ENABLE ROW LEVEL SECURITY',t); END LOOP; END $$;
CREATE TRIGGER permanent BEFORE UPDATE OR DELETE ON hq.acceptances FOR EACH ROW EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER permanent BEFORE UPDATE OR DELETE ON hq.payment_events FOR EACH ROW EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.client_messages FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
INSERT INTO hq.settings (key,value) VALUES ('client_email_enabled','false') ON CONFLICT DO NOTHING;
INSERT INTO hq.jobs (name,title,every_minutes,external) VALUES ('lifecycle','Move client projects on, draft updates and reviews',120,false),('backup','Copy every record and check the copy',720,false),('client_email','Send approved client emails',60,true) ON CONFLICT DO NOTHING;

UPDATE hq.jobs SET every_minutes=720 WHERE name='weekly';
CREATE FUNCTION hq.notice(k text, ti text, b text DEFAULT NULL, lv text DEFAULT 'info', tb text DEFAULT NULL, proj int DEFAULT NULL, lead int DEFAULT NULL) RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  INSERT INTO hq.notices (key,title,body,level,tab,project_id,lead_id) VALUES (k,left(ti,200),left(b,3000),lv,tb,proj,lead) ON CONFLICT (key) DO NOTHING; RETURN FOUND; END $$;

-- a draft is made once per project and occasion. What can't be known stays in [brackets], and brackets block approval.
CREATE FUNCTION hq.draft(pid int, tkey text, dk text, extra jsonb DEFAULT '{}') RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$ DECLARE t hq.templates; p hq.projects; s text; b text; k text; v text; BEGIN
  SELECT * INTO p FROM hq.projects WHERE id=pid; SELECT * INTO t FROM hq.templates WHERE key=tkey ORDER BY variant LIMIT 1; IF t.id IS NULL OR p.id IS NULL THEN RETURN false; END IF; s:=t.subject; b:=t.body;
  extra:=jsonb_strip_nulls(jsonb_build_object('first name',split_part(nullif(p.contact_name,''),' ',1)))||extra;
  FOR k,v IN SELECT * FROM jsonb_each_text(extra) LOOP s:=replace(s,'['||k||']',v); b:=replace(b,'['||k||']',v); END LOOP;
  INSERT INTO hq.client_messages (project_id,template,to_email,subject,body,dedupe_key) VALUES (pid,tkey,p.contact_email,s,b,pid||':'||dk) ON CONFLICT DO NOTHING; RETURN FOUND; END $$;

CREATE FUNCTION hq.stage_of(p hq.projects) RETURNS text LANGUAGE sql STABLE SET search_path='' AS $$
 WITH i AS (SELECT kind,title,status IN ('done','not needed') ok FROM hq.project_items WHERE project_id=p.id), n AS (SELECT kind,count(*) FILTER (WHERE NOT ok) left_ FROM i GROUP BY 1)
 SELECT CASE WHEN p.status='ended' THEN 'ended' WHEN p.ending_at IS NOT NULL THEN CASE WHEN coalesce((SELECT left_ FROM n WHERE kind='offboarding'),1)=0 THEN 'ended' ELSE 'offboarding' END
  WHEN p.agreement_signed_at IS NULL THEN 'agreement' WHEN p.payment_confirmed_at IS NULL THEN 'payment'
  WHEN p.go_live_at IS NOT NULL THEN CASE WHEN (SELECT left_ FROM n WHERE kind='training')>0 THEN 'training' WHEN p.term_end IS NOT NULL AND p.term_end<=current_date+30 THEN 'renewal' ELSE 'support' END
  WHEN coalesce((SELECT left_ FROM n WHERE kind='admin'),1)>0 THEN 'onboarding' WHEN EXISTS (SELECT 1 FROM i WHERE title='Kickoff meeting held' AND NOT ok) THEN 'kickoff'
  WHEN (SELECT coalesce(sum(left_),0) FROM n WHERE kind IN ('question','requirement','access'))>0 OR p.scope_agreed_at IS NULL THEN 'requirements'
  WHEN coalesce((SELECT left_ FROM n WHERE kind='build'),1)>0 THEN 'implementation' WHEN (SELECT left_ FROM n WHERE kind='test')>0 THEN 'testing' WHEN p.accepted_at IS NULL THEN 'acceptance' ELSE 'golive' END $$;

-- looks at the facts and moves the project to the stage they add up to. Safe to run any number of times.
CREATE FUNCTION hq.advance(pid int) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.projects; s text; st text; l hq.lifecycle; BEGIN
  SELECT * INTO p FROM hq.projects WHERE id=pid FOR UPDATE; IF NOT FOUND THEN RETURN NULL; END IF;
  IF p.agreement_signed_at IS NOT NULL AND p.payment_confirmed_at IS NOT NULL AND p.ending_at IS NULL THEN
    IF p.status='waiting' THEN PERFORM hq.start_onboarding(pid,'system'); SELECT * INTO p FROM hq.projects WHERE id=pid; END IF;
    INSERT INTO hq.project_items (project_id,kind,title,owner,sort,due,client_visible) SELECT pid,v.k,v.t,v.o,v.s,coalesce(p.started_at::date,current_date)+v.d,v.vis FROM (VALUES
      ('admin','Welcome email sent','us',1,1,false),('admin','Questionnaire sent','us',2,1,false),('admin','Kickoff booked','client',3,3,true),
      ('build','Connect the enquiry source','us',1,11,true),('build','Connect missed-call text back','us',2,12,true),('build','Connect the quote list','us',3,13,true),('build','Connect the calendar','us',4,13,true),('build','Load approved wording and opt-out line','us',5,14,true),('build','Set up the weekly report and failure alerts','us',6,16,true),('build','Pause switch works and the client can use it','us',7,16,true),
      ('golive','Test records removed','us',1,22,false),('golive','Do-not-contact list loaded','us',2,22,true),('golive','Real phone number and mailbox switched on','us',3,22,true),('golive','First real message checked by a person','us',4,22,true),('golive','Client knows how to pause it','client',5,22,true),('golive','Daily checks booked for the first week','us',6,22,false)) v(k,t,o,s,d,vis)
      WHERE NOT EXISTS (SELECT 1 FROM hq.project_items z WHERE z.project_id=pid AND z.kind='admin') AND p.client_type='core' ON CONFLICT DO NOTHING;
    IF p.client_type='core' THEN PERFORM hq.draft(pid,'welcome','welcome'); PERFORM hq.draft(pid,'questionnaire','questionnaire'); END IF;
  END IF;
  SELECT * INTO p FROM hq.projects WHERE id=pid; s:=hq.stage_of(p);
  IF p.client_type='secondary' AND s IN ('onboarding','kickoff','requirements','implementation','testing','acceptance','golive','training') AND NOT EXISTS (SELECT 1 FROM hq.project_items WHERE project_id=pid AND kind='admin') THEN s:=CASE WHEN p.go_live_at IS NULL THEN 'implementation' ELSE 'support' END; END IF;
  IF s=p.stage THEN RETURN s; END IF;
  SELECT * INTO l FROM hq.lifecycle WHERE key=s;
  st:=CASE WHEN s IN ('agreement','payment') THEN 'waiting' WHEN s IN ('onboarding','kickoff','requirements') THEN 'onboarding' WHEN s='implementation' THEN 'building' WHEN s='testing' THEN 'testing' WHEN s IN ('acceptance','golive') THEN 'acceptance' WHEN s='ended' THEN 'ended' ELSE p.status END;
  IF s='offboarding' THEN st:=p.status; END IF;
  UPDATE hq.projects SET stage=s,stage_at=now(),status=st,ended_at=CASE WHEN s='ended' THEN coalesce(ended_at,now()) ELSE ended_at END,updated_at=now() WHERE id=pid;
  UPDATE hq.project_stages SET left_at=now() WHERE project_id=pid AND left_at IS NULL; INSERT INTO hq.project_stages (project_id,stage) VALUES (pid,s);
  PERFORM hq.log('project_stage',p.lead_id,'system',jsonb_build_object('from',p.stage,'to',s),NULL,NULL,pid);
  PERFORM hq.notice('stage:'||pid||':'||s||':'||to_char(now(),'YYYYMMDDHH24MISSUS'),p.client_name||': '||l.title,'Finished when: '||coalesce(nullif(l.finishes,''),'nothing left to do'),CASE WHEN s IN ('support','ended','training') THEN 'info' ELSE 'action' END,'delivery',pid);
  RETURN s; END $$;

CREATE FUNCTION hq.advance_trigger() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  IF pg_trigger_depth()>1 THEN RETURN NULL; END IF;
  IF TG_TABLE_NAME='projects' THEN PERFORM hq.advance(NEW.id); ELSIF NEW.project_id IS NOT NULL THEN PERFORM hq.advance(NEW.project_id); END IF; RETURN NULL; END $$;
CREATE TRIGGER advance AFTER INSERT OR UPDATE ON hq.projects FOR EACH ROW EXECUTE FUNCTION hq.advance_trigger();
CREATE TRIGGER advance AFTER UPDATE ON hq.project_items FOR EACH ROW EXECUTE FUNCTION hq.advance_trigger();

-- one payment event. The same Stripe invoice can arrive any number of times.
CREATE FUNCTION hq.payment(pid int, ext text, k text, amt numeric, at_ timestamptz) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.projects; got numeric; need numeric; BEGIN
  INSERT INTO hq.payment_events (external_id,project_id,kind,amount,at) VALUES (ext||':'||k,pid,k,amt,coalesce(at_,now())) ON CONFLICT DO NOTHING; IF NOT FOUND THEN RETURN 'already recorded'; END IF;
  SELECT * INTO p FROM hq.projects WHERE id=pid; PERFORM hq.log('payment_'||k,p.lead_id,'stripe',jsonb_build_object('amount',amt,'ref',ext),'pay:'||ext||':'||k,NULL,pid);
  IF k='failed' THEN
    IF EXISTS (SELECT 1 FROM hq.payment_events WHERE external_id=ext||':paid') THEN RETURN 'later paid'; END IF;
    UPDATE hq.projects SET payment_failed_at=coalesce(payment_failed_at,now()) WHERE id=pid; PERFORM hq.notice('payfail:'||ext,p.client_name||': a payment failed','£'||amt||'. Tell the client. If it isn''t fixed in 7 days you''ll be asked whether to pause.','problem','delivery',pid); RETURN 'failed'; END IF;
  IF k='refunded' THEN PERFORM hq.notice('refund:'||ext,p.client_name||': a payment was refunded','£'||amt,'problem','delivery',pid); RETURN 'refunded'; END IF;
  UPDATE hq.projects SET payment_failed_at=NULL WHERE id=pid;
  IF p.payment_confirmed_at IS NULL THEN need:=coalesce(p.setup_fee,0); SELECT sum(CASE kind WHEN 'paid' THEN amount ELSE -amount END) INTO got FROM hq.payment_events WHERE project_id=pid AND kind IN ('paid','refunded');
    IF got>=need AND got>0 THEN UPDATE hq.projects SET payment_confirmed_at=now(),payment_ref=ext WHERE id=pid; RETURN 'first payment confirmed'; END IF;
    PERFORM hq.notice('part:'||ext,p.client_name||': part payment only','£'||got||' of £'||need||' received. Onboarding waits for the rest.','action','delivery',pid); RETURN 'part payment'; END IF;
  RETURN 'paid'; END $$;

CREATE FUNCTION hq.project_metrics(pid int, m text) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$ SELECT jsonb_build_object('runs',count(*),'ok',count(*) FILTER (WHERE ok),'failed',count(*) FILTER (WHERE NOT ok),'by',coalesce((SELECT jsonb_object_agg(z.workflow,z.n) FROM (SELECT workflow,count(*) FILTER (WHERE ok) n FROM hq.workflow_runs WHERE project_id=pid AND to_char(at,'YYYY-MM')=m GROUP BY 1) z),'{}')) FROM hq.workflow_runs WHERE project_id=pid AND to_char(at,'YYYY-MM')=m $$;

-- everything that depends on the calendar. Run by the lifecycle job.
CREATE FUNCTION hq.lifecycle_tick(today date) RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.projects; n int:=0; moved int:=0; mon text:=to_char(today,'YYYY-MM'); prev text:=to_char(date_trunc('month',today)-interval '1 day','YYYY-MM'); x jsonb; b text; BEGIN
  FOR p IN SELECT * FROM hq.projects WHERE stage<>'ended' ORDER BY id LOOP
    b:=p.stage; IF hq.advance(p.id) IS DISTINCT FROM b THEN moved:=moved+1; END IF; SELECT * INTO p FROM hq.projects WHERE id=p.id;
    IF p.client_type='core' AND p.stage IN ('kickoff','requirements','implementation','testing','acceptance','golive') AND extract(isodow FROM today)=5 THEN
      n:=n+hq.draft(p.id,'weekly_update','weekly:'||today,jsonb_build_object('what was finished',coalesce((SELECT string_agg(title,', ' ORDER BY done_at) FROM hq.project_items WHERE project_id=p.id AND client_visible AND status='done' AND done_at::date>today-7),'nothing completed this week'),
        'item and date, or "nothing"',coalesce((SELECT string_agg(title,', ' ORDER BY due) FROM (SELECT title,due FROM hq.project_items WHERE project_id=p.id AND owner='client' AND status IN ('open','blocked') ORDER BY due LIMIT 4) z),'nothing')))::int; END IF;
    IF p.go_live_at IS NOT NULL AND p.ending_at IS NULL AND p.client_type='core' AND p.go_live_at::date<date_trunc('month',today) THEN x:=hq.project_metrics(p.id,prev);
      n:=n+hq.draft(p.id,'monthly_report','report:'||prev,jsonb_build_object('month',to_char(date_trunc('month',today)-interval '1 day','FMMonth YYYY'))||CASE WHEN (x->>'runs')::int>0 THEN jsonb_build_object('list, or "none"',(x->>'failed')||' failed runs') ELSE '{}' END)::int;
      INSERT INTO hq.project_items (project_id,kind,title,owner,due) VALUES (p.id,'review','Monthly review for '||to_char(date_trunc('month',today)-interval '1 day','FMMonth YYYY'),'us',today+7) ON CONFLICT DO NOTHING; END IF;
    IF p.payment_failed_at<now()-interval '7 days' THEN n:=n+hq.notice('pay7:'||p.id||':'||p.payment_failed_at::date,p.client_name||': payment still failing after 7 days','Decide whether to pause the service. Nothing pauses by itself.','problem','delivery',p.id)::int; END IF;
    IF p.stage_at<now()-interval '10 days' AND p.stage NOT IN ('support','renewal') THEN n:=n+hq.notice('stuck:'||p.id||':'||p.stage||':'||to_char(today,'IYYYIW'),p.client_name||' has been stuck for 10 days',(SELECT title||'. If the automatic step fails: '||fallback FROM hq.lifecycle WHERE key=p.stage),'problem','delivery',p.id)::int; END IF;
    IF p.stage='renewal' THEN n:=n+hq.notice('renew:'||p.id||':'||p.term_end,p.client_name||': term ends '||to_char(p.term_end,'FMDD Mon'),'Agree with the client whether to renew.','action','delivery',p.id)::int; END IF;
  END LOOP;
  FOR p IN SELECT DISTINCT j.* FROM hq.projects j JOIN hq.meetings m ON m.project_id=j.id WHERE m.status='booked' AND m.starts_at<now()-interval '3 hours' LOOP n:=n+hq.notice('mres:'||(SELECT max(id) FROM hq.meetings WHERE project_id=p.id AND status='booked'),p.client_name||': how did the meeting go?','Mark it attended or missed.','action','delivery',p.id)::int; END LOOP;
  RETURN jsonb_build_object('moved',moved,'drafts_and_notices',n); END $$;

-- hands the (switched off) client email job what it may send. Needs approval, no blanks and the switch.
CREATE FUNCTION hq.claim_client_email() RETURNS SETOF hq.client_messages LANGUAGE sql SET search_path='' AS $$
  UPDATE hq.client_messages SET status='sending',claimed_at=now(),attempts=attempts+1 WHERE id IN (SELECT id FROM hq.client_messages WHERE status='approved' AND to_email IS NOT NULL AND hq.setting('client_email_enabled')='true' ORDER BY id LIMIT 3 FOR UPDATE SKIP LOCKED) RETURNING * $$;

-- daily copies inside the database: protects against mistakes, not against losing the whole project
CREATE FUNCTION hq.take_snapshot(d date) RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$ DECLARE t text; j jsonb; n int:=0; bad int:=0; h text; h2 text; tot int:=0; BEGIN
  FOR t IN SELECT schemaname||'.'||tablename FROM pg_catalog.pg_tables WHERE (schemaname='hq' AND tablename NOT IN ('snapshots','agent_log')) OR (schemaname='public' AND tablename LIKE 'out\_%') ORDER BY 1 LOOP
    EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(x)),''[]''),md5(coalesce(string_agg(to_jsonb(x)::text,'''' ORDER BY to_jsonb(x)::text COLLATE "C"),'''')) FROM %s x',t) INTO j,h;
    EXECUTE format('SELECT md5(coalesce(string_agg(to_jsonb(x)::text,'''' ORDER BY to_jsonb(x)::text COLLATE "C"),'''')) FROM jsonb_populate_recordset(NULL::%s,$1) x',t) INTO h2 USING j;      -- rebuilds the rows from the copy and compares
    INSERT INTO hq.snapshots VALUES (d,t,jsonb_array_length(j),h,j,h=h2) ON CONFLICT (day,tbl) DO UPDATE SET rows=excluded.rows,hash=excluded.hash,data=excluded.data,verified=excluded.verified,at=now(); n:=n+1; tot:=tot+jsonb_array_length(j); bad:=bad+(h<>h2)::int; END LOOP;
  DELETE FROM hq.snapshots WHERE day<d-14 AND tbl<>'dashboard'; DELETE FROM hq.snapshots WHERE tbl='dashboard' AND day<d-60;
  RETURN jsonb_build_object('tables',n,'rows',tot,'failed_check',bad); END $$;
CREATE FUNCTION hq.restore_copy(d date, t text) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$ DECLARE nm text:='hq.restored_'||replace(split_part(t,'.',2),'"','')||'_'||to_char(d,'YYYYMMDD'); n int; BEGIN      -- never touches the live table
  IF NOT EXISTS (SELECT 1 FROM hq.snapshots WHERE day=d AND tbl=t AND t<>'dashboard') THEN RAISE EXCEPTION 'No copy of % for %',t,d; END IF;
  EXECUTE format('CREATE TABLE %s AS SELECT x.* FROM hq.snapshots s,jsonb_populate_recordset(NULL::%s,s.data) x WHERE s.day=%L AND s.tbl=%L',nm,t,d,t); EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY',nm); EXECUTE 'SELECT count(*) FROM '||nm INTO n; RETURN nm||': '||n||' rows'; END $$;

-- only what one client may ever see. The future portal reads nothing else.
CREATE FUNCTION hq.client_view(pid int) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
  SELECT jsonb_build_object('name',p.client_name,'stage',l.title,'scope',p.scope,'go_live',p.go_live_at,'term_end',p.term_end,'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('kind',i.kind,'title',i.title,'owner',i.owner,'status',i.status,'due',i.due) ORDER BY i.kind,i.sort),'[]') FROM hq.project_items i WHERE i.project_id=p.id AND i.client_visible),
   'support',(SELECT coalesce(jsonb_agg(jsonb_build_object('title',s.title,'status',s.status,'opened',s.opened_at,'answer',s.answer) ORDER BY s.id DESC),'[]') FROM hq.support_requests s WHERE s.project_id=p.id),'messages',(SELECT coalesce(jsonb_agg(jsonb_build_object('subject',m.subject,'body',m.body,'sent',m.sent_at) ORDER BY m.id DESC),'[]') FROM hq.client_messages m WHERE m.project_id=p.id AND m.status='sent')) FROM hq.projects p JOIN hq.lifecycle l ON l.key=p.stage WHERE p.id=pid $$;

CREATE FUNCTION hq.weekly_report(monday date) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 WITH e AS (SELECT * FROM hq.events WHERE at>=monday::timestamp AT TIME ZONE 'Europe/London' AND at<(monday+7)::timestamp AT TIME ZONE 'Europe/London'), c AS (SELECT type,meta,lead_id FROM e)
 SELECT jsonb_build_object('week',monday,'researched',(SELECT count(DISTINCT lead_id) FROM c WHERE type='site_read'),'added',(SELECT count(*) FROM c WHERE type='researched'),'qualified',(SELECT count(DISTINCT lead_id) FROM c WHERE type='stage' AND meta->>'to'='Qualified'),'sent',(SELECT count(*) FROM c WHERE type='sent'),
  'replies',(SELECT count(*) FROM c WHERE type='reply'),'positive',(SELECT count(DISTINCT lead_id) FROM c WHERE type='reply' AND meta->>'class'='positive'),'calls',(SELECT count(*) FROM c WHERE type='discovery_attended'),'demos',(SELECT count(*) FROM c WHERE type='demo_attended'),'proposals',(SELECT count(DISTINCT lead_id) FROM c WHERE type='stage' AND meta->>'to'='Proposal sent'),
  'won',(SELECT count(DISTINCT lead_id) FROM c WHERE type='stage' AND meta->>'to'='Won'),'lost',(SELECT count(DISTINCT lead_id) FROM c WHERE type='stage' AND meta->>'to'='Lost'),'ready',(SELECT count(*) FROM hq.prospects WHERE hq.block_reason(lead_id) IS NULL OR hq.block_reason(lead_id)='Not at the outreach stage'),
  'active_projects',(SELECT count(*) FROM hq.projects WHERE stage NOT IN ('agreement','payment','ended')),'hours',(SELECT coalesce(round(sum(minutes)/60.0,1),0) FROM hq.time_entries WHERE day>=monday AND day<monday+7),'job_failures',(SELECT count(*) FROM hq.job_runs WHERE status='failed' AND started_at>=monday AND started_at<monday+7),
  'api_cost_usd',(SELECT coalesce(round(sum(cost_usd),2),0) FROM hq.api_usage WHERE day>=monday AND day<monday+7),'money',(SELECT body||jsonb_build_object('as_of',day) FROM hq.finance WHERE day<monday+7 ORDER BY day DESC LIMIT 1)) $$;

CREATE FUNCTION hq.life(a text, d jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$ DECLARE i int:=nullif(d->>'id','')::int; p hq.projects; n int; r jsonb; t text; m hq.meetings; e text; BEGIN CASE a
WHEN 'snapshot' THEN RETURN jsonb_build_object('stages',(SELECT jsonb_agg(to_jsonb(l) ORDER BY pos) FROM hq.lifecycle l),'notices',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT * FROM hq.notices WHERE read_at IS NULL ORDER BY (level='problem') DESC,(level='action') DESC,id DESC LIMIT 30) x),
  'messages',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.id),'[]') FROM hq.client_messages x WHERE status IN ('draft','approved','failed') OR created_at>now()-interval '60 days'),'history',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.id),'[]') FROM hq.project_stages x),'acceptances',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.id DESC),'[]') FROM hq.acceptances x),
  'payments',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.at DESC),'[]') FROM hq.payment_events x),'reports',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT * FROM hq.reports ORDER BY week_start DESC LIMIT 12) x),'this_week',hq.weekly_report(date_trunc('week',now() AT TIME ZONE 'Europe/London')::date),
  'backup',(SELECT jsonb_build_object('day',day,'tables',count(*),'rows',sum(rows),'verified',bool_and(verified)) FROM hq.snapshots WHERE tbl<>'dashboard' GROUP BY day ORDER BY day DESC LIMIT 1),'dash_backup',(SELECT max(day) FROM hq.snapshots WHERE tbl='dashboard'),'client_email',hq.setting('client_email_enabled'),
  'ready',(SELECT count(*) FROM hq.prospects WHERE hq.block_reason(lead_id) IS NULL OR hq.block_reason(lead_id)='Not at the outreach stage'));
WHEN 'start' THEN IF coalesce(btrim(d->>'client_name'),'')='' OR coalesce(btrim(d->>'contact_email'),'')='' THEN RAISE EXCEPTION 'Add the client name and contact email'; END IF;
  r:=hq.api('project',d); UPDATE hq.projects SET contact_name=nullif(d->>'contact_name',''),contact_email=lower(btrim(d->>'contact_email')),contact_phone=nullif(d->>'contact_phone',''),setup_fee=nullif(d->>'setup_fee','')::numeric,monthly_fee=nullif(d->>'monthly_fee','')::numeric,term_months=coalesce(nullif(d->>'term_months','')::int,3) WHERE id=(r->>'id')::int; PERFORM hq.log('project_started',nullif(d->>'lead_id','')::int,'Ronak','{}',NULL,NULL,(r->>'id')::int); RETURN r;
WHEN 'contact' THEN UPDATE hq.projects SET contact_name=nullif(d->>'contact_name',''),contact_email=nullif(lower(btrim(d->>'contact_email')),''),contact_phone=nullif(d->>'contact_phone',''),setup_fee=coalesce(nullif(d->>'setup_fee','')::numeric,setup_fee),monthly_fee=coalesce(nullif(d->>'monthly_fee','')::numeric,monthly_fee) WHERE id=i;
  UPDATE hq.client_messages SET to_email=nullif(lower(btrim(d->>'contact_email')),''),body=replace(body,'[first name]',split_part(coalesce(nullif(d->>'contact_name',''),'[first name]'),' ',1)) WHERE project_id=i AND status='draft'; RETURN '{"ok":true}';
WHEN 'item' THEN IF d->>'status' IN ('blocked','failed') AND coalesce(btrim(d->>'result'),'')='' THEN RAISE EXCEPTION 'Say what went wrong'; END IF;
  UPDATE hq.project_items SET status=coalesce(d->>'status',status),result=coalesce(nullif(d->>'result',''),result),due=coalesce(nullif(d->>'due','')::date,due),done_at=CASE WHEN d->>'status' IN ('done','not needed') THEN now() WHEN d ? 'status' THEN NULL ELSE done_at END,updated_at=now() WHERE id=i RETURNING project_id,title INTO n,t; IF n IS NULL THEN RAISE EXCEPTION 'Item not found'; END IF;
  PERFORM hq.log('item',NULL,'Ronak',d||jsonb_build_object('title',t),NULL,NULL,n);
  IF d->>'status' IN ('blocked','failed') THEN SELECT * INTO p FROM hq.projects WHERE id=n; PERFORM hq.notice('item:'||i||':'||(d->>'status')||':'||to_char(now(),'YYYYMMDDHH24MISS'),p.client_name||': '||t||CASE d->>'status' WHEN 'failed' THEN ' failed' ELSE ' is blocked' END,d->>'result','problem','delivery',n);
    IF d->>'status'='failed' AND (SELECT kind FROM hq.project_items WHERE id=i)='test' THEN INSERT INTO hq.project_items (project_id,kind,title,owner,due,sort) SELECT n,'build','Fix: '||t||' (attempt '||(1+(SELECT count(*) FROM hq.project_items z WHERE z.project_id=n AND z.title LIKE 'Fix: '||t||'%'))||')','us',current_date+2,90; PERFORM hq.advance(n); END IF; END IF; RETURN '{"ok":true}';
WHEN 'add_item' THEN IF coalesce(btrim(d->>'title'),'')='' THEN RAISE EXCEPTION 'Add a title'; END IF; INSERT INTO hq.project_items (project_id,kind,title,owner,due,client_visible) VALUES (i,coalesce(d->>'kind','build'),btrim(d->>'title'),coalesce(d->>'owner','us'),nullif(d->>'due','')::date,true) ON CONFLICT DO NOTHING; IF NOT FOUND THEN RAISE EXCEPTION 'That task is already there'; END IF; PERFORM hq.advance(i); RETURN '{"ok":true}';
WHEN 'accept' THEN SELECT * INTO p FROM hq.projects WHERE id=i; IF coalesce(btrim(d->>'by'),'')='' THEN RAISE EXCEPTION 'Add who decided, and how'; END IF; IF p.stage<>'acceptance' THEN RAISE EXCEPTION 'Every test has to pass before the client is asked to accept'; END IF;
  IF d->>'accepted'='false' AND coalesce(btrim(d->>'notes'),'')='' THEN RAISE EXCEPTION 'Say what they were unhappy with'; END IF;
  INSERT INTO hq.acceptances (project_id,accepted,by_who,how,notes) VALUES (i,d->>'accepted'<>'false',d->>'by',d->>'how',d->>'notes'); PERFORM hq.log(CASE WHEN d->>'accepted'='false' THEN 'rejected' ELSE 'accepted' END,p.lead_id,'Ronak',d-'id',NULL,NULL,i);
  IF d->>'accepted'='false' THEN INSERT INTO hq.project_items (project_id,kind,title,owner,due,sort) VALUES (i,'build','Client changes '||(SELECT count(*) FROM hq.acceptances WHERE project_id=i AND NOT accepted)||': '||left(d->>'notes',150),'us',current_date+3,95) ON CONFLICT DO NOTHING; UPDATE hq.project_items SET status='open',done_at=NULL,result=NULL,updated_at=now() WHERE project_id=i AND kind='test' AND status<>'not needed'; PERFORM hq.advance(i);
  ELSE UPDATE hq.projects SET accepted_at=now(),accepted_by=d->>'by' WHERE id=i; END IF; RETURN '{"ok":true}';
WHEN 'live' THEN SELECT * INTO p FROM hq.projects WHERE id=i; IF p.stage<>'golive' THEN RAISE EXCEPTION 'The client has to accept the work first'; END IF; IF EXISTS (SELECT 1 FROM hq.project_items WHERE project_id=i AND kind='golive' AND status NOT IN ('done','not needed')) THEN RAISE EXCEPTION 'Finish the go-live checklist first'; END IF; IF p.payment_failed_at IS NOT NULL THEN RAISE EXCEPTION 'A payment has failed. Sort that out before going live'; END IF;
  UPDATE hq.project_items SET status='done',done_at=now() WHERE project_id=i AND kind='milestone' AND status<>'done'; UPDATE hq.projects SET status='live',go_live_at=now(),term_end=coalesce(term_end,(coalesce(started_at,now())+make_interval(months=>term_months))::date) WHERE id=i;
  PERFORM hq.draft(i,'go_live','golive',jsonb_build_object('System','Your Revenue Recovery System','date',to_char(now(),'FMDD Month YYYY'))); PERFORM hq.draft(i,'training','training'); PERFORM hq.draft(i,'support','support'); PERFORM hq.log('went_live',p.lead_id,'Ronak','{}','live:'||i,NULL,i); RETURN '{"ok":true}';
WHEN 'renew' THEN UPDATE hq.projects SET term_end=(greatest(term_end,current_date)+make_interval(months=>coalesce(nullif(d->>'months','')::int,1)))::date,renewals=renewals+1 WHERE id=i AND go_live_at IS NOT NULL AND ending_at IS NULL; IF NOT FOUND THEN RAISE EXCEPTION 'Only a live client can be renewed'; END IF; PERFORM hq.log('renewed',NULL,'Ronak',d-'id',NULL,NULL,i); RETURN '{"ok":true}';
WHEN 'cancel' THEN IF coalesce(btrim(d->>'reason'),'')='' THEN RAISE EXCEPTION 'Add the reason'; END IF; SELECT * INTO p FROM hq.projects WHERE id=i; IF p.ending_at IS NOT NULL THEN RAISE EXCEPTION 'Already leaving'; END IF;
  UPDATE hq.client_messages SET status='cancelled' WHERE project_id=i AND status IN ('draft','approved');
  INSERT INTO hq.project_items (project_id,kind,title,owner,due,sort) SELECT i,'offboarding',v.t,v.o,current_date+v.dd,v.s FROM (VALUES ('Leaving date agreed in writing','us',2,1),('All messages and workflows stopped','us',3,2),('Final invoice checked in Stripe, subscription ended by hand','us',5,3),('Client has a copy of their data','us',7,4),('Our access removed from every system','client',7,5),('Client data deleted or returned as the data agreement says','us',14,6),('Reason for leaving recorded','us',2,7)) v(t,o,dd,s) ON CONFLICT DO NOTHING;
  UPDATE hq.projects SET ending_at=now(),end_reason=d->>'reason' WHERE id=i; PERFORM hq.log('cancelled',p.lead_id,'Ronak',jsonb_build_object('why',d->>'reason'),'cancel:'||i,NULL,i); RETURN '{"ok":true}';
WHEN 'payment' THEN SELECT id INTO n FROM hq.projects WHERE id=i OR client_key=d->>'client_key'; IF n IS NULL THEN RETURN '{"result":"no project"}'; END IF; RETURN jsonb_build_object('result',hq.payment(n,d->>'ref',d->>'kind',(d->>'amount')::numeric,nullif(d->>'at','')::timestamptz));
WHEN 'meeting' THEN INSERT INTO hq.meetings (project_id,kind,starts_at,external_id,link) VALUES (i,d->>'kind',(d->>'at')::timestamptz,coalesce(d->>'external_id','manual:p'||i||':'||(d->>'kind')||':'||(d->>'at')),nullif(d->>'link','')) ON CONFLICT (external_id) DO UPDATE SET starts_at=excluded.starts_at,link=coalesce(excluded.link,hq.meetings.link),status=CASE WHEN hq.meetings.status='cancelled' THEN 'booked' ELSE hq.meetings.status END;
  IF d->>'kind'='kickoff' THEN UPDATE hq.project_items SET status='done',done_at=now(),result='Booked for '||to_char((d->>'at')::timestamptz AT TIME ZONE 'Europe/London','FMDD Mon HH24:MI') WHERE project_id=i AND title='Kickoff booked' AND status<>'done'; END IF; RETURN '{"ok":true}';
WHEN 'meeting_result' THEN UPDATE hq.meetings SET status=d->>'status',notes=coalesce(nullif(d->>'notes',''),notes),updated_at=now() WHERE id=i RETURNING * INTO m; IF m.id IS NULL THEN RAISE EXCEPTION 'Meeting not found'; END IF; PERFORM hq.log(m.kind||'_'||replace(m.status,' ','_'),NULL,'Ronak','{}','pmeet:'||i||':'||m.status,NULL,m.project_id); SELECT * INTO p FROM hq.projects WHERE id=m.project_id;
  IF m.kind='kickoff' AND m.status='attended' THEN UPDATE hq.project_items SET status='done',done_at=now() WHERE project_id=m.project_id AND title='Kickoff meeting held'; END IF;
  IF m.status IN ('no show','cancelled') THEN IF m.kind='kickoff' THEN UPDATE hq.project_items SET status='open',done_at=NULL,due=current_date+2,result='Last one: '||m.status WHERE project_id=m.project_id AND title='Kickoff booked'; END IF; PERFORM hq.notice('missed:'||i||':'||m.status,p.client_name||': '||m.kind||CASE m.status WHEN 'no show' THEN ' missed' ELSE ' cancelled' END,'Offer another time today.','problem','delivery',m.project_id); END IF; RETURN '{"ok":true}';
WHEN 'calendly' THEN      -- one Calendly booking, matched by the invitee's email
  e:=lower(btrim(d->>'email')); SELECT * INTO m FROM hq.meetings WHERE external_id=d->>'external_id';
  IF d->>'status'='cancelled' THEN IF m.id IS NULL OR m.status<>'booked' THEN RETURN '{"result":"nothing to cancel"}'; END IF; IF m.project_id IS NOT NULL THEN PERFORM hq.life('meeting_result',jsonb_build_object('id',m.id,'status','cancelled')); ELSE PERFORM hq.meeting_result(m.id,'cancelled',NULL,NULL,NULL,'Calendly'); UPDATE hq.prospects SET next_action='Cancelled the '||m.kind||': offer another time',next_action_at=current_date WHERE lead_id=m.lead_id; END IF; RETURN '{"result":"cancelled"}'; END IF;
  IF m.id IS NOT NULL AND m.starts_at=(d->>'at')::timestamptz THEN RETURN '{"result":"already recorded"}'; END IF;
  SELECT id INTO n FROM hq.projects WHERE contact_email=e AND stage NOT IN ('ended') ORDER BY id DESC LIMIT 1;
  IF n IS NOT NULL THEN SELECT * INTO p FROM hq.projects WHERE id=n; PERFORM hq.life('meeting',jsonb_build_object('id',n,'at',d->>'at','external_id',d->>'external_id','link',d->>'link','kind',coalesce(m.kind,CASE WHEN p.go_live_at IS NULL THEN 'kickoff' WHEN p.stage='training' THEN 'training' ELSE 'review' END))); RETURN '{"result":"client"}'; END IF;
  SELECT q.lead_id INTO n FROM hq.prospects q JOIN public.out_leads l ON l.id=q.lead_id WHERE lower(coalesce(q.contact_email,l.email))=e LIMIT 1;
  IF n IS NOT NULL THEN PERFORM hq.book(n,coalesce(m.kind,CASE WHEN (SELECT s.pos FROM hq.prospects q JOIN hq.stages s ON s.name=q.stage WHERE q.lead_id=n) BETWEEN 7 AND 13 THEN 'demo' ELSE 'discovery' END),(d->>'at')::timestamptz,d->>'external_id','Calendly'); UPDATE hq.meetings SET link=d->>'link' WHERE external_id=d->>'external_id'; RETURN '{"result":"prospect"}'; END IF;
  PERFORM hq.notice('cal:'||(d->>'external_id'),'New booking from '||coalesce(nullif(d->>'name',''),e),'Not matched to a prospect or client: '||e,'action','today'); RETURN '{"result":"not matched"}';
WHEN 'save_message' THEN UPDATE hq.client_messages SET subject=d->>'subject',body=d->>'body',status='draft',approved_at=NULL WHERE id=i AND status IN ('draft','approved','failed'); IF NOT FOUND THEN RAISE EXCEPTION 'That message has already gone'; END IF; RETURN '{"ok":true}';
WHEN 'approve_message' THEN IF (SELECT subject||body ~ '\[[^\]]+\]' FROM hq.client_messages WHERE id=i) THEN RAISE EXCEPTION 'Fill in the parts in [brackets] first'; END IF; UPDATE hq.client_messages SET status='approved',approved_at=now() WHERE id=i AND status IN ('draft','failed'); RETURN '{"ok":true}';
WHEN 'message_sent' THEN UPDATE hq.client_messages SET status='sent',sent_at=now(),sent_how='by hand' WHERE id=i AND status='approved' RETURNING project_id,template INTO n,t; IF n IS NULL THEN RAISE EXCEPTION 'Approve it first'; END IF; PERFORM hq.log('client_message',NULL,'Ronak',jsonb_build_object('template',t,'how','by hand'),'cm:'||i,NULL,n);
  UPDATE hq.project_items SET status='done',done_at=now() WHERE project_id=n AND title=CASE t WHEN 'welcome' THEN 'Welcome email sent' WHEN 'questionnaire' THEN 'Questionnaire sent' WHEN 'training' THEN 'Written guide sent' WHEN 'support' THEN 'How to ask for support' END; RETURN '{"ok":true}';
WHEN 'support' THEN IF d ? 'answer' THEN UPDATE hq.support_requests SET status='closed',closed_at=now(),answer=d->>'answer' WHERE id=i; ELSE INSERT INTO hq.support_requests (project_id,title,detail,priority) VALUES (i,d->>'title',nullif(d->>'detail',''),coalesce(d->>'priority','normal')) RETURNING id INTO n; SELECT * INTO p FROM hq.projects WHERE id=i; IF d->>'priority'='urgent' THEN PERFORM hq.notice('sup:'||n,p.client_name||': urgent support',d->>'title','problem','delivery',i); END IF; END IF; RETURN '{"ok":true}';
WHEN 'read' THEN UPDATE hq.notices SET read_at=now() WHERE id=i OR (d->>'all'='true' AND read_at IS NULL AND level='info'); RETURN '{"ok":true}';
WHEN 'finance' THEN INSERT INTO hq.finance (day,body) VALUES ((now() AT TIME ZONE 'Europe/London')::date,d-'id') ON CONFLICT (day) DO UPDATE SET body=excluded.body,at=now(); RETURN '{"ok":true}';
WHEN 'dash_backup' THEN IF jsonb_typeof(d->'data')<>'object' OR d->'data'='{}' THEN RAISE EXCEPTION 'Nothing to copy'; END IF; INSERT INTO hq.snapshots VALUES ((now() AT TIME ZONE 'Europe/London')::date,'dashboard',(SELECT sum(jsonb_array_length(value))::int FROM jsonb_each(d->'data')),md5((d->'data')::text),d->'data',true) ON CONFLICT (day,tbl) DO UPDATE SET rows=excluded.rows,hash=excluded.hash,data=excluded.data,at=now(); RETURN '{"ok":true}';
WHEN 'client_view' THEN RETURN hq.client_view(i);
ELSE RAISE EXCEPTION 'Unknown action %',a; END CASE; END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA hq FROM PUBLIC;
