-- ---------- guards ----------
CREATE FUNCTION hq.forbid() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$ BEGIN RAISE EXCEPTION '% rows are permanent and cannot be changed or deleted', TG_TABLE_NAME; END $$;
CREATE TRIGGER permanent BEFORE UPDATE OR DELETE ON hq.suppression FOR EACH ROW EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER permanent BEFORE UPDATE OR DELETE ON hq.events FOR EACH ROW EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER permanent_t BEFORE TRUNCATE ON hq.suppression EXECUTE FUNCTION hq.forbid();
CREATE TRIGGER permanent_t BEFORE TRUNCATE ON hq.events EXECUTE FUNCTION hq.forbid();

CREATE FUNCTION hq.setting(k text) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$ SELECT value FROM hq.settings WHERE key=k $$;
CREATE FUNCTION hq.phone_key(p text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path='' AS $$ SELECT nullif(regexp_replace(regexp_replace(coalesce(p,''),'[^0-9]','','g'),'^(44|0)',''),'') $$;
CREATE FUNCTION hq.is_suppressed(e text, p text DEFAULT NULL) RETURNS boolean LANGUAGE sql STABLE SET search_path='' AS $$
  SELECT EXISTS (SELECT 1 FROM public.out_suppression s WHERE lower(s.email)=lower(e))
      OR EXISTS (SELECT 1 FROM hq.suppression s WHERE lower(s.email)=lower(e) OR lower(s.domain)=lower(split_part(e,'@',2)) OR (s.phone IS NOT NULL AND hq.phone_key(s.phone)=hq.phone_key(p))) $$;

CREATE FUNCTION hq.log(t text, lead int, actor text, meta jsonb DEFAULT '{}', dedupe text DEFAULT NULL, msg int DEFAULT NULL, proj int DEFAULT NULL) RETURNS void
LANGUAGE sql SET search_path='' AS $$ INSERT INTO hq.events (type,lead_id,actor,meta,dedupe_key,message_id,project_id) VALUES (t,lead,actor,coalesce(meta,'{}'),dedupe,msg,proj) ON CONFLICT (dedupe_key) DO NOTHING $$;

CREATE FUNCTION hq.alert(k text, src text, m text) RETURNS void LANGUAGE sql SET search_path='' AS $$
  INSERT INTO hq.alerts (key,source,message) VALUES (k,src,m) ON CONFLICT (key) WHERE resolved_at IS NULL DO UPDATE SET seen=hq.alerts.seen+1,last_at=now(),message=excluded.message $$;

-- editing wording takes away its approval
CREATE FUNCTION hq.template_edit() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  IF (NEW.subject,NEW.body) IS DISTINCT FROM (OLD.subject,OLD.body) THEN NEW.status:='draft'; NEW.approved_at:=NULL; NEW.updated_at:=now(); END IF; RETURN NEW; END $$;
CREATE TRIGGER edit BEFORE UPDATE ON hq.templates FOR EACH ROW EXECUTE FUNCTION hq.template_edit();

CREATE FUNCTION hq.stop_sequence(lead int, why text) RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE n int; BEGIN
  UPDATE hq.messages SET status='cancelled',error=why WHERE lead_id=lead AND kind='sequence' AND status IN ('draft','queued'); GET DIAGNOSTICS n=ROW_COUNT;
  UPDATE hq.prospects SET outreach_status='stopped',stop_reason=why,updated_at=now() WHERE lead_id=lead AND outreach_status IN ('scheduled','in sequence','finished','none'); RETURN n; END $$;

CREATE FUNCTION hq.suppress(lead int, why text, actor text) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ DECLARE e text; ph text; BEGIN
  SELECT coalesce(p.contact_email,l.email),coalesce(p.contact_phone,l.phone) INTO e,ph FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id WHERE p.lead_id=lead;
  IF coalesce(e,ph) IS NULL THEN RAISE EXCEPTION 'No contact details to suppress'; END IF;
  INSERT INTO hq.suppression (email,phone,reason,source) VALUES (lower(e),ph,why,actor) ON CONFLICT DO NOTHING;
  IF e IS NOT NULL THEN INSERT INTO public.out_suppression (email,reason) VALUES (lower(e),why) ON CONFLICT DO NOTHING; END IF;
  PERFORM hq.stop_sequence(lead,why);
  UPDATE hq.prospects SET opted_out=(why='opt-out') OR opted_out WHERE lead_id=lead; PERFORM hq.set_stage(lead,'Suppressed',actor,why); END $$;

CREATE FUNCTION hq.set_stage(lead int, s text, actor text, why text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.prospects; BEGIN
  SELECT * INTO p FROM hq.prospects WHERE lead_id=lead FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  IF p.stage=s THEN RETURN; END IF;
  IF p.stage='Suppressed' THEN RAISE EXCEPTION 'This business opted out or is suppressed. It cannot be moved.'; END IF;
  IF s IN ('Qualified','Ready for outreach') AND p.score IS NULL THEN RAISE EXCEPTION 'Score this prospect first'; END IF;
  IF s='Lost' AND coalesce(why,p.lost_reason,'')='' THEN RAISE EXCEPTION 'Add a reason for losing this deal'; END IF;
  UPDATE hq.prospects SET stage=s,updated_at=now(),
    outcome=CASE s WHEN 'Won' THEN 'won' WHEN 'Lost' THEN 'lost' END, outcome_at=CASE WHEN s IN ('Won','Lost') THEN now() END,
    lost_reason=CASE WHEN s='Lost' THEN coalesce(why,lost_reason) ELSE lost_reason END,
    proposal_status=CASE WHEN s='Proposal sent' THEN 'sent' WHEN s='Won' AND proposal_status='sent' THEN 'accepted' WHEN s='Lost' AND proposal_status='sent' THEN 'declined' ELSE proposal_status END,
    proposal_sent_at=CASE WHEN s='Proposal sent' THEN coalesce(proposal_sent_at,now()) ELSE proposal_sent_at END WHERE lead_id=lead;
  IF NOT (SELECT sendable FROM hq.stages WHERE name=s) AND s<>'Qualified' AND s<>'Researching' THEN PERFORM hq.stop_sequence(lead,'moved to '||s); END IF;
  PERFORM hq.log('stage',lead,actor,jsonb_build_object('from',p.stage,'to',s,'why',why)); END $$;

-- ---------- scoring: fixed, explainable points ----------
CREATE FUNCTION hq.rescore(lead int) RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE l public.out_leads; p hq.prospects; r jsonb:='[]'; s int:=0; e text; BEGIN
  SELECT * INTO l FROM public.out_leads WHERE id=lead; SELECT * INTO p FROM hq.prospects WHERE lead_id=lead; e:=coalesce(p.contact_email,l.email);
  IF p.score_manual THEN RETURN p.score; END IF;
  IF p.niche IN ('Kitchens','Bathrooms','Extensions & renovations') THEN s:=s+3; r:=r||'["+3 core niche"]'; END IF;
  IF coalesce(l.reviews,0)>=50 THEN s:=s+2; r:=r||'["+2 50 or more Google reviews"]'; ELSIF coalesce(l.reviews,0)>=15 THEN s:=s+1; r:=r||'["+1 15 or more Google reviews"]'; END IF;
  IF l.website IS NOT NULL THEN s:=s+1; r:=r||'["+1 has a website"]'; END IF;
  IF e IS NOT NULL AND l.website ILIKE '%'||split_part(e,'@',2)||'%' THEN s:=s+1; r:=r||'["+1 email on their own domain"]'; END IF;
  IF p.subscriber_type='corporate' THEN s:=s+2; r:=r||'["+2 registered company confirmed"]'; END IF;
  IF p.decision_maker IS NOT NULL THEN s:=s+1; r:=r||'["+1 decision-maker known"]'; END IF;
  UPDATE hq.prospects SET score=s,score_reasons=r,updated_at=now() WHERE lead_id=lead; RETURN s; END $$;

-- why a prospect can't be emailed (NULL = eligible)
CREATE FUNCTION hq.block_reason(lead int, st int DEFAULT 0) RETURNS text LANGUAGE sql STABLE SET search_path='' AS $$
  SELECT CASE
    WHEN p.opted_out OR hq.is_suppressed(coalesce(p.contact_email,l.email),coalesce(p.contact_phone,l.phone)) THEN 'On the do-not-contact list'
    WHEN coalesce(p.contact_email,l.email) IS NULL THEN 'No email address'
    WHEN p.contact_verified_at IS NULL THEN 'Email address not checked'
    WHEN p.subscriber_type='individual' THEN 'Sole trader or partnership: needs consent'
    WHEN p.subscriber_type<>'corporate' THEN 'Company type not verified'
    WHEN coalesce(p.company_status,'')<>'active' THEN 'Company not active'
    WHEN NOT (SELECT sendable FROM hq.stages WHERE name=p.stage) THEN 'Not at the outreach stage'
    WHEN p.outreach_status='stopped' THEN 'Sequence stopped: '||coalesce(p.stop_reason,'')
    WHEN EXISTS (SELECT 1 FROM hq.replies r WHERE r.lead_id=lead AND coalesce(r.class,'')<>'out of office') THEN 'They replied'
    WHEN EXISTS (SELECT 1 FROM hq.meetings m WHERE m.lead_id=lead AND m.status IN ('booked','attended')) THEN 'Meeting booked'
    WHEN st=0 AND EXISTS (SELECT 1 FROM public.out_messages m WHERE m.lead_id=lead AND m.channel='email' AND m.status='sent' AND m.sent_at>now()-((hq.setting('contact_gap_days'))::text||' days')::interval) THEN 'Had an old campaign email in the last 30 days'
    WHEN EXISTS (SELECT 1 FROM hq.prospects p2 JOIN public.out_leads l2 ON l2.id=p2.lead_id JOIN hq.messages m2 ON m2.lead_id=p2.lead_id WHERE p2.lead_id<>lead AND lower(coalesce(p2.contact_email,l2.email))=lower(coalesce(p.contact_email,l.email)) AND m2.status IN ('queued','sending','accepted')) THEN 'Same address already in a sequence'
  END FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id WHERE p.lead_id=lead $$;

CREATE FUNCTION hq.fill(t text, lead int) RETURNS text LANGUAGE sql STABLE SET search_path='' AS $$
  SELECT regexp_replace(replace(replace(replace(replace(t,'{business}',coalesce(l.name,'')),'{greeting}',CASE WHEN p.decision_maker IS NULL THEN 'Hi,' ELSE 'Hi '||split_part(p.decision_maker,' ',1)||',' END),
    '{personal_line}',coalesce(p.personal_line||E'\n\n','')),'{job}',CASE p.niche WHEN 'Kitchens' THEN 'kitchen' WHEN 'Bathrooms' THEN 'bathroom' ELSE 'building' END),E'\n{3,}',E'\n\n','g')
  FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id WHERE p.lead_id=lead $$;

-- next working day at a UK sending hour
CREATE FUNCTION hq.working_time(t timestamptz) RETURNS timestamptz LANGUAGE plpgsql STABLE SET search_path='' AS $$ DECLARE d timestamp:=t AT TIME ZONE 'Europe/London'; BEGIN
  IF d::time>='17:00' THEN d:=d::date+1+time '09:00'; ELSIF d::time<'08:00' THEN d:=d::date+time '09:00'; END IF;
  WHILE extract(isodow FROM d)>5 OR d::date IN (SELECT (jsonb_array_elements_text(coalesce(hq.setting('bank_holidays'),'[]')))::date) LOOP d:=d::date+1+time '09:00'; END LOOP;
  RETURN d AT TIME ZONE 'Europe/London'; END $$;

-- puts the next due step of each eligible prospect in the queue. Safe to run any number of times.
CREATE FUNCTION hq.schedule() RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE r record; t hq.templates; n int:=0; base timestamptz; e text; tid int; BEGIN
  FOR r IN SELECT p.*,c.id cid,coalesce(p.contact_email,l.email) em FROM hq.prospects p JOIN hq.campaigns c ON c.id=p.campaign_id AND c.status='approved' JOIN public.out_leads l ON l.id=p.lead_id
           WHERE p.stage IN ('Ready for outreach','Contacted') ORDER BY p.score DESC NULLS LAST,p.lead_id FOR UPDATE OF p LOOP
    SELECT coalesce(max(step)+1,0),max(sent_at) INTO tid,base FROM hq.messages WHERE lead_id=r.lead_id AND kind='sequence' AND campaign_id=r.cid AND status<>'cancelled';
    IF EXISTS (SELECT 1 FROM hq.messages WHERE lead_id=r.lead_id AND kind='sequence' AND campaign_id=r.cid AND status IN ('draft','queued','sending','failed','bounced')) THEN CONTINUE; END IF;
    IF hq.block_reason(r.lead_id,tid) IS NOT NULL THEN CONTINUE; END IF;
    SELECT * INTO t FROM hq.templates WHERE campaign_id=r.cid AND kind='sequence' AND step=tid AND status='approved' ORDER BY md5(r.lead_id||variant) LIMIT 1;
    IF NOT FOUND THEN
      IF tid>0 AND NOT EXISTS (SELECT 1 FROM hq.templates WHERE campaign_id=r.cid AND kind='sequence' AND step=tid AND status<>'retired') THEN UPDATE hq.prospects SET outreach_status='finished',next_action='Sequence finished: decide next step',next_action_at=current_date WHERE lead_id=r.lead_id AND outreach_status<>'finished'; END IF; CONTINUE; END IF;
    IF tid>0 THEN SELECT min(sent_at) INTO base FROM hq.messages WHERE lead_id=r.lead_id AND kind='sequence' AND campaign_id=r.cid AND step=0; END IF;
    INSERT INTO hq.messages (lead_id,campaign_id,template_id,step,to_email,subject,body,due_at,dedupe_key)
      VALUES (r.lead_id,r.cid,t.id,tid,lower(r.em),hq.fill(t.subject,r.lead_id),hq.fill(t.body,r.lead_id),hq.working_time(CASE WHEN tid=0 THEN now() ELSE base+(t.day_offset||' days')::interval END),'seq:'||r.cid||':'||r.lead_id||':'||tid) ON CONFLICT DO NOTHING;
    IF FOUND THEN n:=n+1; UPDATE hq.prospects SET outreach_status=CASE WHEN tid=0 THEN 'scheduled' ELSE 'in sequence' END WHERE lead_id=r.lead_id; END IF;
  END LOOP; RETURN n; END $$;

-- hands the worker messages it may send right now. Every rule is checked again here, inside the database.
CREATE FUNCTION hq.claim(lim int DEFAULT 5) RETURNS SETOF hq.messages LANGUAGE plpgsql SET search_path='' AS $$ DECLARE m hq.messages; why text; used int; cap int; dstart timestamptz; got int:=0; BEGIN
  IF hq.setting('sending_enabled') IS DISTINCT FROM 'true' THEN RETURN; END IF;
  IF hq.working_time(now())<>now() THEN RETURN; END IF;
  PERFORM pg_advisory_xact_lock(740021);
  dstart:=date_trunc('day',now() AT TIME ZONE 'Europe/London') AT TIME ZONE 'Europe/London';
  FOR m IN SELECT q.* FROM hq.messages q WHERE q.status='queued' AND q.due_at<=now() ORDER BY (q.kind='reply') DESC,q.step DESC NULLS LAST,q.due_at FOR UPDATE SKIP LOCKED LOOP
    EXIT WHEN got>=lim;
    SELECT count(*) INTO used FROM hq.messages WHERE claimed_at>=dstart AND status IN ('sending','accepted','bounced'); EXIT WHEN used>=(hq.setting('daily_limit'))::text::int;
    IF hq.is_suppressed(m.to_email) THEN UPDATE hq.messages SET status='cancelled',error='On the do-not-contact list' WHERE id=m.id; CONTINUE; END IF;
    IF m.kind='sequence' THEN
      SELECT daily_limit INTO cap FROM hq.campaigns WHERE id=m.campaign_id AND status='approved'; IF NOT FOUND THEN CONTINUE; END IF;
      SELECT count(*) INTO used FROM hq.messages WHERE campaign_id=m.campaign_id AND claimed_at>=dstart AND status IN ('sending','accepted','bounced'); IF used>=cap THEN CONTINUE; END IF;
      IF NOT EXISTS (SELECT 1 FROM hq.templates WHERE id=m.template_id AND status='approved') THEN CONTINUE; END IF;
      why:=hq.block_reason(m.lead_id,m.step); IF why IS NULL AND lower((SELECT coalesce(p.contact_email,l.email) FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id WHERE p.lead_id=m.lead_id))<>m.to_email THEN why:='Contact address changed'; END IF;
      IF why IS NOT NULL THEN UPDATE hq.messages SET status='cancelled',error=why WHERE id=m.id; CONTINUE; END IF;
    ELSIF m.approved_at IS NULL THEN CONTINUE; END IF;
    UPDATE hq.messages SET status='sending',claimed_at=now(),attempts=attempts+1 WHERE id=m.id RETURNING * INTO m;
    PERFORM hq.log('attempted',m.lead_id,'worker',jsonb_build_object('step',m.step),'attempt:'||m.id||':'||m.attempts,m.id); got:=got+1; RETURN NEXT m;
  END LOOP; END $$;

CREATE FUNCTION hq.sent(mid int, rfc text, ok boolean, err text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ DECLARE m hq.messages; BEGIN
  SELECT * INTO m FROM hq.messages WHERE id=mid AND status='sending' FOR UPDATE; IF NOT FOUND THEN RETURN; END IF;
  IF ok THEN UPDATE hq.messages SET status='accepted',sent_at=now(),message_id=rfc,error=NULL WHERE id=mid; PERFORM hq.log('sent',m.lead_id,'worker',jsonb_build_object('step',m.step),'sent:'||mid,mid);
    UPDATE hq.prospects SET last_contact_at=now(),outreach_status=CASE WHEN m.kind='sequence' THEN 'in sequence' ELSE outreach_status END WHERE lead_id=m.lead_id;
    IF m.kind='sequence' AND m.step=0 AND (SELECT stage FROM hq.prospects WHERE lead_id=m.lead_id)='Ready for outreach' THEN PERFORM hq.set_stage(m.lead_id,'Contacted','worker'); END IF;
  ELSIF m.attempts<3 THEN UPDATE hq.messages SET status='queued',due_at=now()+interval '1 hour',error=err WHERE id=mid; PERFORM hq.log('send_error',m.lead_id,'worker',jsonb_build_object('error',err),NULL,mid);
  ELSE UPDATE hq.messages SET status='failed',error=err WHERE id=mid; PERFORM hq.log('failed',m.lead_id,'worker',jsonb_build_object('error',err),'failed:'||mid,mid); PERFORM hq.alert('send:'||mid,'send','An email failed three times: '||coalesce(err,'')); END IF; END $$;

-- one incoming email. uid makes it safe to process twice.
CREATE FUNCTION hq.receive(u text, lead int, mid int, frm text, subj text, bod text, cls text, summ text, review boolean) RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$ DECLARE st text; BEGIN
  INSERT INTO hq.replies (uid,lead_id,message_id,from_email,subject,body,class,summary,needs_review) VALUES (u,lead,mid,lower(frm),subj,left(bod,4000),cls,summ,review) ON CONFLICT (uid) DO NOTHING; IF NOT FOUND THEN RETURN false; END IF;
  IF lead IS NULL THEN RETURN true; END IF;
  SELECT stage INTO st FROM hq.prospects WHERE lead_id=lead FOR UPDATE;
  IF cls='bounce' THEN UPDATE hq.messages SET status='bounced' WHERE id=mid AND status='accepted'; PERFORM hq.log('bounced',lead,'worker','{}','bounce:'||coalesce(mid::text,u),mid);
    PERFORM hq.stop_sequence(lead,'bounced'); INSERT INTO public.out_suppression (email,reason) SELECT to_email,'bounce' FROM hq.messages WHERE id=mid ON CONFLICT DO NOTHING;
    UPDATE hq.prospects SET contact_verified_at=NULL,next_action='Email bounced: find a working address',next_action_at=current_date WHERE lead_id=lead; RETURN true; END IF;
  IF cls='out of office' THEN PERFORM hq.log('auto_reply',lead,'worker','{}','reply:'||u,mid); RETURN true; END IF;
  PERFORM hq.stop_sequence(lead,'replied'); PERFORM hq.log('reply',lead,'worker',jsonb_build_object('class',cls,'summary',summ),'reply:'||u,mid);
  UPDATE hq.prospects SET reply_class=cls WHERE lead_id=lead;
  IF cls='opt-out' THEN PERFORM hq.suppress(lead,'opt-out','reply'); INSERT INTO hq.suppression (email,reason,source) VALUES (lower(frm),'opt-out','reply') ON CONFLICT DO NOTHING; INSERT INTO public.out_suppression (email,reason) VALUES (lower(frm),'opt-out') ON CONFLICT DO NOTHING;
  ELSIF st IN ('Suppressed','Won','Lost') THEN NULL;
  ELSIF cls='not interested' THEN PERFORM hq.suppress(lead,'not interested','reply');
  ELSIF cls='not now' THEN PERFORM hq.set_stage(lead,'Nurture','reply','asked to talk later'); UPDATE hq.prospects SET next_action='Asked to talk later: agree when',next_action_at=current_date+60 WHERE lead_id=lead;
  ELSE IF (SELECT pos FROM hq.stages WHERE name=st)<5 OR st='Nurture' THEN PERFORM hq.set_stage(lead,'Replied','reply'); END IF; UPDATE hq.prospects SET next_action=CASE WHEN cls='positive' THEN 'Positive reply: answer today' ELSE 'Read their reply' END,next_action_at=current_date WHERE lead_id=lead; END IF;
  RETURN true; END $$;

CREATE FUNCTION hq.book(lead int, k text, at_ timestamptz, ext text, actor text, proj int DEFAULT NULL) RETURNS int LANGUAGE plpgsql SET search_path='' AS $$ DECLARE i int; cur int; BEGIN
  INSERT INTO hq.meetings (lead_id,project_id,kind,starts_at,external_id) VALUES (lead,proj,k,at_,ext) ON CONFLICT (external_id) DO UPDATE SET starts_at=excluded.starts_at,reminded_at=CASE WHEN hq.meetings.starts_at=excluded.starts_at THEN hq.meetings.reminded_at END RETURNING id INTO i;
  IF lead IS NOT NULL AND k<>'kickoff' THEN PERFORM hq.stop_sequence(lead,'meeting booked'); PERFORM hq.log(k||'_booked',lead,actor,jsonb_build_object('at',at_),'meet:'||i);
    SELECT s.pos INTO cur FROM hq.prospects p JOIN hq.stages s ON s.name=p.stage WHERE p.lead_id=lead;
    IF cur<(CASE k WHEN 'discovery' THEN 6 ELSE 8 END) OR cur=14 THEN PERFORM hq.set_stage(lead,CASE k WHEN 'discovery' THEN 'Discovery booked' ELSE 'Demo booked' END,actor); END IF; END IF; RETURN i; END $$;

CREATE FUNCTION hq.meeting_result(i int, s text, a jsonb, q boolean, n text, actor text) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ DECLARE m hq.meetings; cur int; BEGIN
  UPDATE hq.meetings SET status=s,answers=coalesce(a,answers),qualified=coalesce(q,qualified),notes=coalesce(n,notes),updated_at=now() WHERE id=i RETURNING * INTO m; IF NOT FOUND THEN RAISE EXCEPTION 'Meeting not found'; END IF;
  IF m.lead_id IS NULL OR m.kind='kickoff' THEN RETURN; END IF;
  IF s<>'booked' THEN PERFORM hq.log(m.kind||'_'||replace(s,' ','_'),m.lead_id,actor,jsonb_build_object('qualified',m.qualified),'meetres:'||i||':'||s); END IF;
  SELECT st.pos INTO cur FROM hq.prospects p JOIN hq.stages st ON st.name=p.stage WHERE p.lead_id=m.lead_id;
  IF s='attended' AND cur<(CASE m.kind WHEN 'discovery' THEN 7 ELSE 9 END) THEN PERFORM hq.set_stage(m.lead_id,CASE m.kind WHEN 'discovery' THEN 'Discovery completed' ELSE 'Demo completed' END,actor); END IF;
  IF s='no show' THEN UPDATE hq.prospects SET next_action='Missed the '||m.kind||': offer another time',next_action_at=current_date WHERE lead_id=m.lead_id; END IF; END $$;

-- ---------- onboarding: starts only with a signed agreement AND a confirmed payment ----------
CREATE FUNCTION hq.start_onboarding(pid int, actor text) RETURNS boolean LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.projects; BEGIN
  SELECT * INTO p FROM hq.projects WHERE id=pid FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Project not found'; END IF;
  IF p.agreement_signed_at IS NULL OR p.payment_confirmed_at IS NULL THEN RETURN false; END IF;
  INSERT INTO hq.project_items (project_id,kind,title,owner,sort,due,client_visible) SELECT pid,v.k,v.t,v.o,v.s,(current_date+v.d),v.vis FROM (VALUES
   ('milestone','Kickoff meeting held','us',1,5,true),('milestone','Scope signed off','client',2,7,true),('milestone','Access and integrations ready','client',3,9,true),('milestone','Workflows built','us',4,16,true),('milestone','Testing passed','us',5,19,true),('milestone','Client acceptance signed','client',6,21,true),('milestone','Live','us',7,22,true),
   ('question','What services do you sell and which do you want more of?','client',1,4,true),('question','Which areas do you cover?','client',2,4,true),('question','Who answers enquiries now, and during what hours?','client',3,4,true),('question','How are quotes prepared, sent and followed up?','client',4,4,true),('question','What must never be said or promised to a customer?','client',5,4,true),('question','Who should be told about urgent enquiries?','client',6,4,true),
   ('requirement','Data processing agreement signed','client',1,5,true),('requirement','List of services, areas and opening hours','client',2,5,true),('requirement','Approved wording for replies and follow-ups','client',3,8,true),('requirement','Baseline: enquiries, missed calls, quotes sent and won last month','client',4,7,true),('requirement','Confirmed rules for contacting past quotes','client',5,8,true),
   ('access','Website enquiry form (invite, no passwords)','client',1,7,true),('access','Business email (delegated access)','client',2,7,true),('access','Phone provider for missed calls','client',3,7,true),('access','Calendar for visits','client',4,7,true),('access','CRM or quote software','client',5,7,true),
   ('test','New enquiry gets the right reply','us',1,18,true),('test','Missed call sends one text only','us',2,18,true),('test','Quote follow-up stops when the customer replies','us',3,18,true),('test','Opt-out is respected everywhere','us',4,18,true),('test','Visit appears in the right calendar','us',5,18,true),('test','Failures alert Pictoflex','us',6,18,false),('test','Weekly report matches source records','us',7,18,true),
   ('training','Walkthrough of replies, follow-ups and the pause switch','us',1,21,true),('training','Written guide sent','us',2,21,true),('training','How to ask for support','us',3,21,true),
   ('review','First monthly review','us',1,50,true)) v(k,t,o,s,d,vis) ON CONFLICT DO NOTHING;
  IF p.status='waiting' THEN UPDATE hq.projects SET status='onboarding',started_at=now(),updated_at=now() WHERE id=pid; PERFORM hq.log('onboarding_started',p.lead_id,actor,'{}','onb:'||pid,NULL,pid); RETURN true; END IF; RETURN false; END $$;

CREATE FUNCTION hq.no_secrets() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$ DECLARE t text:=to_jsonb(NEW)::text; BEGIN
  IF t ~ '(sk|rk)_live_[A-Za-z0-9]{8}|sk-ant-|sb_secret_|AKIA[0-9A-Z]{12}|ghp_[A-Za-z0-9]{20}|-----BEGIN' OR t ~* '(password|passwd|passcode|api[ _-]?key|secret)\s*(is|:|=)\s*[^\s"\\]{4,}' THEN
    RAISE EXCEPTION 'That looks like a password or key. Keep those in the password manager, not here.'; END IF; RETURN NEW; END $$;
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.prospects FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.project_items FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.projects FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.meetings FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();
CREATE TRIGGER no_secrets BEFORE INSERT OR UPDATE ON hq.support_requests FOR EACH ROW EXECUTE FUNCTION hq.no_secrets();

-- ---------- management numbers, always counted from events and source rows ----------
CREATE FUNCTION hq.metrics(f jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 WITH p AS (SELECT p.* FROM hq.prospects p WHERE (f->>'campaign' IS NULL OR p.campaign_id=(f->>'campaign')::int) AND (f->>'niche' IS NULL OR p.niche=f->>'niche') AND (f->>'region' IS NULL OR p.region=f->>'region') AND (f->>'source' IS NULL OR p.source=f->>'source')
   AND (f->>'variant' IS NULL OR EXISTS (SELECT 1 FROM hq.messages m JOIN hq.templates t ON t.id=m.template_id WHERE m.lead_id=p.lead_id AND m.step=0 AND t.variant=f->>'variant'))),
 e AS (SELECT e.* FROM hq.events e JOIN p USING (lead_id) WHERE (f->>'month' IS NULL OR to_char(e.at AT TIME ZONE 'Europe/London','YYYY-MM')=f->>'month')),
 c AS (SELECT (SELECT count(*) FROM p WHERE f->>'month' IS NULL OR to_char(researched_at AT TIME ZONE 'Europe/London','YYYY-MM')=f->>'month') researched,
  count(DISTINCT lead_id) FILTER (WHERE type='stage' AND meta->>'to'='Qualified') qualified,
  count(DISTINCT lead_id) FILTER (WHERE type='attempted' AND (meta->>'step')='0') first_touch,
  count(*) FILTER (WHERE type='sent') sent, count(*) FILTER (WHERE type='bounced') bounced,
  count(DISTINCT lead_id) FILTER (WHERE type='sent') contacted,
  count(DISTINCT lead_id) FILTER (WHERE type='reply' AND meta->>'class'='positive') positive,
  count(DISTINCT lead_id) FILTER (WHERE type='reply' AND meta->>'class' IN ('not interested','opt-out')) negative,
  count(DISTINCT lead_id) FILTER (WHERE type='reply' AND meta->>'class'='opt-out') opt_outs,
  count(*) FILTER (WHERE type='discovery_booked') disc_booked, count(*) FILTER (WHERE type='discovery_attended') disc_attended, count(*) FILTER (WHERE type='discovery_no_show') disc_noshow,
  count(*) FILTER (WHERE type='demo_attended') demos, count(DISTINCT lead_id) FILTER (WHERE type='stage' AND meta->>'to'='Proposal sent') proposals,
  count(DISTINCT lead_id) FILTER (WHERE type='stage' AND meta->>'to'='Won') won, count(DISTINCT lead_id) FILTER (WHERE type='stage' AND meta->>'to'='Lost') lost,
  count(DISTINCT lead_id) FILTER (WHERE type='discovery_booked') booked_leads FROM e),
 d AS (SELECT avg(extract(epoch FROM w.at-s.at)/86400) days FROM (SELECT lead_id,min(at) at FROM e WHERE type='stage' AND meta->>'to'='Won' GROUP BY 1) w JOIN (SELECT lead_id,min(at) at FROM hq.events WHERE type IN ('sent','discovery_booked') GROUP BY 1) s USING (lead_id)),
 k AS (SELECT coalesce(sum(amount) FILTER (WHERE category='acquisition' AND (f->>'campaign' IS NULL OR campaign_id=(f->>'campaign')::int)),0) acq,coalesce(sum(amount) FILTER (WHERE category='messaging'),0) messaging,coalesce(sum(amount) FILTER (WHERE category='contractor'),0) contractor FROM hq.costs WHERE f->>'month' IS NULL OR to_char(month,'YYYY-MM')=f->>'month'),
 j AS (SELECT * FROM hq.projects x WHERE (f->>'client_type' IS NULL OR client_type=f->>'client_type')),
 dl AS (SELECT count(*) FILTER (WHERE status IN ('onboarding','building','testing','acceptance')) active, count(*) FILTER (WHERE status='live') live, count(*) FILTER (WHERE status='ended') ended,
   avg(extract(epoch FROM go_live_at-started_at)/86400) FILTER (WHERE go_live_at IS NOT NULL) days_live,
   1 AS one FROM j),
 hrs AS (SELECT avg(h) h FROM (SELECT sum(t.minutes)/60.0 h FROM hq.time_entries t JOIN j ON j.id=t.project_id GROUP BY t.project_id) z),
 wf AS (SELECT count(*) n,count(*) FILTER (WHERE ok) good FROM hq.workflow_runs w JOIN j ON j.id=w.project_id WHERE f->>'month' IS NULL OR to_char(w.at,'YYYY-MM')=f->>'month'),
 sp AS (SELECT count(*) n FROM hq.support_requests s JOIN j ON j.id=s.project_id WHERE f->>'month' IS NULL OR to_char(s.opened_at,'YYYY-MM')=f->>'month')
 SELECT jsonb_build_object('researched',researched,'qualified',qualified,'first_touch',first_touch,'sent',sent,'bounced',bounced,'positive',positive,'negative',negative,'opt_outs',opt_outs,'disc_booked',disc_booked,'disc_attended',disc_attended,'demos',demos,'proposals',proposals,'won',won,'lost',lost,
  'r_positive',round(positive::numeric/nullif(contacted,0),4),'r_booking',round(booked_leads::numeric/nullif(contacted,0),4),'r_attend',round(disc_attended::numeric/nullif(disc_attended+disc_noshow,0),4),'r_proposal',round(proposals::numeric/nullif(disc_attended,0),4),'r_close',round(won::numeric/nullif(proposals,0),4),
  'days_to_close',round(d.days::numeric,1),'cac',round(acq/nullif(won,0),2),'c_acquisition',acq,'c_messaging',messaging,'c_contractor',contractor,
  'active',active,'hours',round(hrs.h,1),'days_to_live',round(days_live::numeric,1),'workflow_rate',round(wf.good::numeric/nullif(wf.n,0),4),'support',sp.n,'retention',round(live::numeric/nullif(live+ended,0),4),'churned',ended) FROM c,d,k,dl,hrs,wf,sp $$;
