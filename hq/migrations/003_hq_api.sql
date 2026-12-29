-- One door for the HQ page: SELECT hq.api('action', '{...}'). Each change is checked and logged here.
CREATE FUNCTION hq.api(a text, d jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$
DECLARE i int:=nullif(d->>'id','')::int; r jsonb; n int; t text; e text; dom text; pr hq.projects; BEGIN
CASE a
WHEN 'snapshot' THEN
  SELECT jsonb_build_object(
   'prospects',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.score DESC NULLS LAST,x.name),'[]') FROM (SELECT p.*,l.name,l.website,l.address,l.rating,l.reviews,coalesce(p.contact_email,l.email) email,coalesce(p.contact_phone,l.phone) phone,l.email_source,hq.block_reason(p.lead_id,(SELECT coalesce(max(step)+1,0) FROM hq.messages m WHERE m.lead_id=p.lead_id AND m.status<>'cancelled')) block,(SELECT max(sent_at) FROM public.out_messages m WHERE m.lead_id=p.lead_id AND m.status='sent') old_email_at FROM hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id) x),
   'stages',(SELECT jsonb_agg(name ORDER BY pos) FROM hq.stages),
   'campaigns',(SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY id),'[]') FROM hq.campaigns c),
   'templates',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY kind,step,id),'[]') FROM hq.templates x WHERE status<>'retired'),
   'messages',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT m.id,m.lead_id,m.kind,m.step,m.subject,m.body,m.status,m.due_at,m.sent_at,m.error,m.to_email,m.approved_at FROM hq.messages m ORDER BY m.id DESC LIMIT 200) x),
   'replies',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT * FROM hq.replies ORDER BY id DESC LIMIT 100) x),
   'meetings',(SELECT coalesce(jsonb_agg(to_jsonb(m) ORDER BY starts_at DESC),'[]') FROM hq.meetings m),
   'projects',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY id DESC),'[]') FROM (SELECT p.*,(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY kind,sort,id),'[]') FROM hq.project_items q WHERE q.project_id=p.id) items,(SELECT coalesce(sum(minutes),0) FROM hq.time_entries q WHERE q.project_id=p.id) minutes,(SELECT coalesce(jsonb_agg(to_jsonb(q) ORDER BY id DESC),'[]') FROM hq.support_requests q WHERE q.project_id=p.id) support FROM hq.projects p) x),
   'jobs',(SELECT jsonb_agg(to_jsonb(x) ORDER BY name) FROM (SELECT j.*,(SELECT to_jsonb(z) FROM (SELECT status,started_at,error,detail FROM hq.job_runs q WHERE q.job=j.name ORDER BY id DESC LIMIT 1) z) last FROM hq.jobs j) x),
   'alerts',(SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY last_at DESC),'[]') FROM hq.alerts x WHERE resolved_at IS NULL),
   'settings',(SELECT jsonb_object_agg(key,value) FROM hq.settings),
   'suppressed',(SELECT count(*) FROM (SELECT lower(email) FROM public.out_suppression UNION SELECT lower(email) FROM hq.suppression WHERE email IS NOT NULL) z),
   'metrics',hq.metrics('{}'),'months',(SELECT coalesce(jsonb_agg(DISTINCT to_char(at AT TIME ZONE 'Europe/London','YYYY-MM')),'[]') FROM hq.events)) INTO r; RETURN r;
WHEN 'history' THEN RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT at,type,actor,meta FROM hq.events WHERE lead_id=i ORDER BY id DESC LIMIT 60) x);
WHEN 'metrics' THEN RETURN hq.metrics(jsonb_strip_nulls(d));
WHEN 'add_prospect' THEN
  t:=btrim(d->>'name'); e:=nullif(lower(btrim(d->>'email')),''); dom:=nullif(regexp_replace(lower(coalesce(d->>'website','')),'^(https?://)?(www\.)?([^/?#]+).*$','\3'),'');
  IF coalesce(t,'')='' THEN RAISE EXCEPTION 'Add the business name'; END IF;
  SELECT l.id INTO n FROM public.out_leads l WHERE (d->>'place_id' IS NOT NULL AND l.place_id=d->>'place_id') OR lower(l.email)=e OR (dom IS NOT NULL AND regexp_replace(lower(coalesce(l.website,'')),'^(https?://)?(www\.)?([^/?#]+).*$','\3')=dom)
     OR regexp_replace(lower(l.name),'\m(ltd|limited|llp)\M|[^a-z0-9]','','g')=regexp_replace(lower(t),'\m(ltd|limited|llp)\M|[^a-z0-9]','','g') LIMIT 1;
  IF n IS NOT NULL AND EXISTS (SELECT 1 FROM hq.prospects WHERE lead_id=n) THEN RAISE EXCEPTION 'Already in your CRM'; END IF;
  -- status "skipped" keeps the old outreach system from ever picking it up
  IF n IS NULL THEN INSERT INTO public.out_leads (place_id,name,tier,category,area,website,phone,email,status) VALUES (d->>'place_id',t,'mid',d->>'niche',d->>'region',nullif(d->>'website',''),nullif(d->>'phone',''),e,'skipped') RETURNING id INTO n; END IF;
  INSERT INTO hq.prospects (lead_id,niche,region,source,campaign_id,company_number) VALUES (n,d->>'niche',d->>'region',coalesce(nullif(d->>'source',''),'Added by hand'),(SELECT min(id) FROM hq.campaigns),(SELECT nullif(company_number,'site') FROM public.out_leads WHERE id=n));
  PERFORM hq.log('researched',n,'Ronak'); PERFORM hq.rescore(n); RETURN jsonb_build_object('id',n);
WHEN 'save_prospect' THEN
  UPDATE hq.prospects SET niche=coalesce(d->>'niche',niche),region=coalesce(d->>'region',region),decision_maker=nullif(coalesce(d->>'decision_maker',decision_maker),''),dm_role=nullif(coalesce(d->>'dm_role',dm_role),''),
    personal_line=nullif(coalesce(d->>'personal_line',personal_line),''),notes=nullif(coalesce(d->>'notes',notes),''),next_action=nullif(coalesce(d->>'next_action',next_action),''),
    next_action_at=CASE WHEN d ? 'next_action_at' THEN nullif(d->>'next_action_at','')::date ELSE next_action_at END,lost_reason=nullif(coalesce(d->>'lost_reason',lost_reason),''),
    proposal_status=CASE WHEN d ? 'proposal_status' THEN nullif(d->>'proposal_status','') ELSE proposal_status END,proposal_setup=CASE WHEN d ? 'proposal_setup' THEN nullif(d->>'proposal_setup','')::numeric ELSE proposal_setup END,proposal_monthly=CASE WHEN d ? 'proposal_monthly' THEN nullif(d->>'proposal_monthly','')::numeric ELSE proposal_monthly END,
    score=CASE WHEN nullif(d->>'score','') IS NOT NULL THEN (d->>'score')::int ELSE score END,score_manual=CASE WHEN nullif(d->>'score','') IS NOT NULL THEN true ELSE score_manual END,score_reasons=CASE WHEN nullif(d->>'score','') IS NOT NULL THEN jsonb_build_array('Set by you: '||coalesce(nullif(d->>'score_reason',''),'no reason given')) ELSE score_reasons END,
    contact_email=CASE WHEN d ? 'email' THEN nullif(lower(btrim(d->>'email')),'') ELSE contact_email END,contact_phone=CASE WHEN d ? 'phone' THEN nullif(d->>'phone','') ELSE contact_phone END,
    contact_verified_at=CASE WHEN d ? 'email' AND lower(btrim(d->>'email')) IS DISTINCT FROM lower(coalesce(contact_email,(SELECT email FROM public.out_leads WHERE id=i))) THEN NULL WHEN d->>'contact_verified'='true' THEN coalesce(contact_verified_at,now()) WHEN d->>'contact_verified'='false' THEN NULL ELSE contact_verified_at END,
    updated_at=now() WHERE lead_id=i; IF NOT FOUND THEN RAISE EXCEPTION 'Prospect not found'; END IF;
  PERFORM hq.log('edited',i,'Ronak',jsonb_build_object('fields',(SELECT jsonb_agg(k) FROM jsonb_object_keys(d) k WHERE k<>'id'))); PERFORM hq.rescore(i);
  -- a proposal marked as sent moves the stage, so it's always counted
  IF d->>'proposal_status'='sent' AND (SELECT proposal_sent_at IS NULL FROM hq.prospects WHERE lead_id=i) THEN PERFORM hq.set_stage(i,'Proposal sent','Ronak'); END IF; RETURN '{"ok":true}';
WHEN 'classify' THEN
  IF coalesce(btrim(d->>'evidence'),'')='' THEN RAISE EXCEPTION 'Say how you checked, for example the Companies House page'; END IF;
  IF d->>'type'='corporate' AND coalesce(d->>'company_number','') !~* '^([0-9]{8}|(SC|NI|OC|SO|NC)[0-9]{6})$' THEN RAISE EXCEPTION 'A company needs its 8-character Companies House number'; END IF;
  UPDATE hq.prospects SET subscriber_type=d->>'type',legal_name=coalesce(nullif(d->>'legal_name',''),legal_name),company_number=coalesce(upper(nullif(d->>'company_number','')),company_number),company_type=coalesce(nullif(d->>'company_type',''),company_type),company_status=CASE WHEN d->>'type'='corporate' THEN coalesce(nullif(d->>'company_status',''),'active') END,
    class_evidence=d->>'evidence',class_verified_at=now(),class_verified_by=coalesce(d->>'by','Ronak') WHERE lead_id=i;
  PERFORM hq.log('classified',i,coalesce(d->>'by','Ronak'),jsonb_build_object('type',d->>'type')); PERFORM hq.rescore(i); RETURN '{"ok":true}';
WHEN 'stage' THEN IF d->>'stage'='Suppressed' THEN PERFORM hq.suppress(i,coalesce(nullif(d->>'why',''),'suppressed by hand'),'Ronak'); ELSE PERFORM hq.set_stage(i,d->>'stage','Ronak',nullif(d->>'why','')); END IF; RETURN '{"ok":true}';
WHEN 'suppress' THEN PERFORM hq.suppress(i,coalesce(nullif(d->>'why',''),'opt-out'),'Ronak'); RETURN '{"ok":true}';
WHEN 'stop' THEN PERFORM hq.stop_sequence(i,'stopped by hand'); PERFORM hq.log('sequence_stopped',i,'Ronak'); RETURN '{"ok":true}';
WHEN 'meeting' THEN RETURN jsonb_build_object('id',hq.book(i,d->>'kind',(d->>'at')::timestamptz,coalesce(d->>'external_id','manual:'||i||':'||(d->>'kind')||':'||(d->>'at')),coalesce(d->>'by','Ronak')));
WHEN 'meeting_result' THEN PERFORM hq.meeting_result(i,d->>'status',d->'answers',(d->>'qualified')::boolean,d->>'notes','Ronak'); RETURN '{"ok":true}';
WHEN 'save_template' THEN UPDATE hq.templates SET subject=d->>'subject',body=d->>'body' WHERE id=i AND NOT EXISTS (SELECT 1 FROM hq.messages m WHERE m.template_id=i AND m.status IN ('sending','accepted')); IF NOT FOUND THEN RAISE EXCEPTION 'This wording has already been sent, so it is kept as a record. Add a new version instead.'; END IF; UPDATE hq.messages SET status='cancelled',error='wording changed' WHERE template_id=i AND status='queued'; RETURN '{"ok":true}';
WHEN 'new_variant' THEN INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,variant,title,subject,body) SELECT campaign_id,kind,key,step,day_offset,chr(ascii((SELECT max(variant) FROM hq.templates z WHERE z.key=x.key))+1),title,d->>'subject',d->>'body' FROM hq.templates x WHERE id=i RETURNING id INTO n; RETURN jsonb_build_object('id',n);
WHEN 'approve_template' THEN UPDATE hq.templates SET status=CASE WHEN d->>'on'='false' THEN 'draft' ELSE 'approved' END,approved_at=CASE WHEN d->>'on'='false' THEN NULL ELSE now() END WHERE id=i; PERFORM hq.log('template_approval',NULL,'Ronak',jsonb_build_object('template',i,'on',coalesce(d->>'on','true'))); RETURN '{"ok":true}';
WHEN 'campaign_tested' THEN UPDATE hq.campaigns SET tests_passed_at=now() WHERE id=i; PERFORM hq.log('campaign_tested',NULL,'Ronak',jsonb_build_object('campaign',i)); RETURN '{"ok":true}';
WHEN 'approve_campaign' THEN
  IF (SELECT tests_passed_at FROM hq.campaigns WHERE id=i) IS NULL THEN RAISE EXCEPTION 'Check the email previews first'; END IF;
  IF (SELECT count(DISTINCT step) FROM hq.templates WHERE campaign_id=i AND kind='sequence' AND status='approved')<4 THEN RAISE EXCEPTION 'Approve all four emails first'; END IF;
  UPDATE hq.campaigns SET status='approved',approved_at=now(),approved_by='Ronak' WHERE id=i; PERFORM hq.log('campaign_approved',NULL,'Ronak',jsonb_build_object('campaign',i)); RETURN '{"ok":true}';
WHEN 'pause_campaign' THEN UPDATE hq.campaigns SET status='paused' WHERE id=i AND status='approved'; PERFORM hq.log('campaign_paused',NULL,'Ronak',jsonb_build_object('campaign',i)); RETURN '{"ok":true}';
WHEN 'sending' THEN
  IF d->>'on'='true' AND NOT EXISTS (SELECT 1 FROM hq.campaigns WHERE status='approved') THEN RAISE EXCEPTION 'Approve a campaign before turning sending on'; END IF;
  UPDATE hq.settings SET value=to_jsonb(d->>'on'='true'),updated_at=now() WHERE key='sending_enabled'; PERFORM hq.log('sending_switch',NULL,'Ronak',jsonb_build_object('on',d->>'on')); RETURN '{"ok":true}';
WHEN 'daily_limit' THEN IF (d->>'value')::int NOT BETWEEN 0 AND 20 THEN RAISE EXCEPTION 'Keep the daily limit between 0 and 20 for this inbox'; END IF; UPDATE hq.settings SET value=to_jsonb((d->>'value')::int),updated_at=now() WHERE key='daily_limit'; UPDATE hq.campaigns SET daily_limit=(d->>'value')::int; RETURN '{"ok":true}';
WHEN 'draft_reply' THEN SELECT p.lead_id INTO n FROM hq.prospects p WHERE p.lead_id=i; INSERT INTO hq.messages (lead_id,kind,template_id,to_email,subject,body,status,dedupe_key,in_reply_to) SELECT i,'reply',x.id,lower(coalesce((SELECT from_email FROM hq.replies WHERE lead_id=i ORDER BY id DESC LIMIT 1),p.contact_email,l.email)),hq.fill(x.subject,i),hq.fill(x.body,i),'draft','reply:'||i||':'||x.key||':'||coalesce((SELECT max(id) FROM hq.replies WHERE lead_id=i),0),(SELECT m.message_id FROM hq.messages m WHERE m.lead_id=i AND m.message_id IS NOT NULL ORDER BY id DESC LIMIT 1) FROM hq.templates x,hq.prospects p JOIN public.out_leads l ON l.id=p.lead_id WHERE p.lead_id=i AND x.key=d->>'key' ON CONFLICT DO NOTHING; RETURN '{"ok":true}';
WHEN 'approve_reply' THEN UPDATE hq.messages SET body=coalesce(d->>'body',body),status='queued',approved_at=now(),due_at=now() WHERE id=i AND kind='reply' AND status='draft'; RETURN '{"ok":true}';
WHEN 'reply_handled' THEN UPDATE hq.replies SET handled_at=now(),needs_review=false WHERE id=i; RETURN '{"ok":true}';
WHEN 'job' THEN UPDATE hq.jobs SET enabled=(d->>'on'='true') WHERE name=d->>'name'; PERFORM hq.log('job_switch',NULL,'Ronak',d); RETURN '{"ok":true}';
WHEN 'resolve_alert' THEN UPDATE hq.alerts SET resolved_at=now() WHERE id=i; RETURN '{"ok":true}';
WHEN 'project' THEN INSERT INTO hq.projects (client_key,client_name,client_type,lead_id,scope) VALUES (d->>'client_key',d->>'client_name',coalesce(d->>'client_type','core'),nullif(d->>'lead_id','')::int,
   CASE WHEN coalesce(d->>'client_type','core')='core' THEN '["Fast replies to new enquiries","Missed calls texted back","Quote follow-up until yes or no","Visit booking","Weekly results report"]'::jsonb ELSE '[]' END) ON CONFLICT (client_key) DO NOTHING RETURNING id INTO n; IF n IS NULL THEN RAISE EXCEPTION 'This client already has a project'; END IF; RETURN jsonb_build_object('id',n);
WHEN 'project_gate' THEN
  IF coalesce(btrim(d->>'ref'),'')='' THEN RAISE EXCEPTION 'Add where the proof is, for example the agreement file or Stripe invoice number'; END IF;
  IF d->>'gate'='agreement' THEN UPDATE hq.projects SET agreement_signed_at=coalesce(agreement_signed_at,now()),agreement_ref=d->>'ref' WHERE id=i; ELSIF d->>'gate'='payment' THEN UPDATE hq.projects SET payment_confirmed_at=coalesce(payment_confirmed_at,now()),payment_ref=d->>'ref' WHERE id=i; ELSE RAISE EXCEPTION 'Unknown gate'; END IF;
  PERFORM hq.log('gate_'||(d->>'gate'),NULL,'Ronak',jsonb_build_object('ref',d->>'ref'),NULL,NULL,i); RETURN jsonb_build_object('started',hq.start_onboarding(i,'Ronak'));
WHEN 'project_save' THEN SELECT * INTO pr FROM hq.projects WHERE id=i;
  IF d->>'status'='live' THEN
    IF pr.accepted_at IS NULL THEN RAISE EXCEPTION 'The client has to accept the work before it goes live'; END IF;
    IF EXISTS (SELECT 1 FROM hq.project_items WHERE project_id=i AND kind='test' AND status NOT IN ('done','not needed')) THEN RAISE EXCEPTION 'Finish every test before going live'; END IF; END IF;
  UPDATE hq.projects SET status=coalesce(d->>'status',status),scope=coalesce(d->'scope',scope),integrations=coalesce(d->'integrations',integrations),go_live_at=CASE WHEN d->>'status'='live' THEN coalesce(go_live_at,now()) ELSE go_live_at END,ended_at=CASE WHEN d->>'status'='ended' THEN now() ELSE ended_at END,scope_agreed_at=CASE WHEN d ? 'scope' THEN NULL WHEN d->>'scope_agreed'='true' THEN now() ELSE scope_agreed_at END,updated_at=now() WHERE id=i;
  PERFORM hq.log('project_update',NULL,'Ronak',d-'id',NULL,NULL,i); RETURN '{"ok":true}';
WHEN 'accept' THEN IF coalesce(btrim(d->>'by'),'')='' THEN RAISE EXCEPTION 'Add who accepted it'; END IF; UPDATE hq.projects SET accepted_at=now(),accepted_by=d->>'by' WHERE id=i; PERFORM hq.log('accepted',NULL,'Ronak',jsonb_build_object('by',d->>'by'),NULL,NULL,i); RETURN '{"ok":true}';
WHEN 'item' THEN UPDATE hq.project_items SET status=coalesce(d->>'status',status),result=coalesce(d->>'result',result),due=coalesce(nullif(d->>'due','')::date,due),done_at=CASE WHEN d->>'status'='done' THEN now() WHEN d ? 'status' THEN NULL ELSE done_at END WHERE id=i RETURNING project_id INTO n; PERFORM hq.log('item',NULL,'Ronak',d,NULL,NULL,n); RETURN '{"ok":true}';
WHEN 'time' THEN INSERT INTO hq.time_entries (project_id,minutes,note) VALUES (i,(d->>'minutes')::int,d->>'note'); RETURN '{"ok":true}';
WHEN 'support' THEN IF d->>'close' IS NOT NULL THEN UPDATE hq.support_requests SET status='closed',closed_at=now() WHERE id=(d->>'close')::int; ELSE INSERT INTO hq.support_requests (project_id,title) VALUES (i,d->>'title'); END IF; RETURN '{"ok":true}';
WHEN 'cost' THEN INSERT INTO hq.costs (month,category,amount,note) VALUES (((d->>'month')||'-01')::date,d->>'category',(d->>'amount')::numeric,d->>'note'); RETURN '{"ok":true}';
ELSE RAISE EXCEPTION 'Unknown action %',a; END CASE; END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA hq FROM PUBLIC;
