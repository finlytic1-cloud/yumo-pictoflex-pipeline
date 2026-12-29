-- The engine can take back its own company check (never one of Ronak's), and moves the prospect back when it does.
CREATE OR REPLACE FUNCTION hq.company_save(lead int, c jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$ BEGIN
  PERFORM set_config('hq.actor','worker',true);
  INSERT INTO hq.research (lead_id,facts) VALUES (lead,jsonb_build_object('company',c)) ON CONFLICT (lead_id) DO UPDATE SET facts=hq.research.facts||excluded.facts;
  IF NOT (c->>'verified')::boolean THEN UPDATE hq.prospects SET subscriber_type='unknown',class_evidence=NULL,class_verified_at=NULL,class_verified_by=NULL,legal_name=NULL,company_number=NULL,company_type=NULL,company_status=NULL WHERE lead_id=lead AND class_verified_by='worker'; END IF;   -- a check that no longer holds is withdrawn
  UPDATE hq.prospects SET company_checked_at=now(),company_number=coalesce(c->>'number',company_number),legal_name=coalesce(c->>'name',legal_name),company_type=coalesce(c->>'type',company_type),company_status=coalesce(c->>'status',company_status),
    subscriber_type=CASE WHEN (c->>'verified')::boolean THEN 'corporate' ELSE subscriber_type END,class_evidence=CASE WHEN (c->>'verified')::boolean THEN c->>'evidence' ELSE class_evidence END,
    class_verified_at=CASE WHEN (c->>'verified')::boolean THEN now() ELSE class_verified_at END,class_verified_by=CASE WHEN (c->>'verified')::boolean THEN 'worker' ELSE class_verified_by END,
    decision_maker=coalesce(c->'decision_maker'->>'name',decision_maker),dm_role=coalesce(c->'decision_maker'->>'role',dm_role),updated_at=now() WHERE lead_id=lead;
  PERFORM hq.log('class_checked',lead,'worker',jsonb_build_object('verified',c->'verified','number',c->'number'));
  PERFORM set_config('hq.actor','',true); END $$;


CREATE OR REPLACE FUNCTION hq.qualify(lead int, moves boolean DEFAULT true) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$ DECLARE p hq.prospects; r hq.research; s int; pr text; why text; BEGIN
  PERFORM set_config('hq.actor','worker',true); s:=hq.rescore(lead); SELECT * INTO p FROM hq.prospects WHERE lead_id=lead; SELECT * INTO r FROM hq.research WHERE lead_id=lead; s:=p.score;
  IF r.lead_id IS NULL OR r.status<>'ok' THEN pr:='Insufficient evidence'; why:=CASE r.status WHEN 'unreadable' THEN 'Their website could not be read' ELSE 'Not researched yet' END;
  ELSIF r.facts->'fit'->>'v'='none' THEN pr:='Low priority'; why:='Their website does not show this kind of work: check by hand';
  ELSIF r.facts->'fit' IS NULL THEN pr:='Insufficient evidence'; why:='No clear statement of what they do on the pages read';
  ELSIF p.subscriber_type<>'corporate' THEN pr:='Contact eligibility review required'; why:=CASE p.subscriber_type WHEN 'individual' THEN 'Sole trader or partnership: needs consent before email' ELSE coalesce(r.facts->'company'->>'evidence','Company type not confirmed') END;
  ELSE pr:=CASE WHEN s>=8 THEN 'High priority' WHEN s>=6 THEN 'Medium priority' ELSE 'Low priority' END; why:='Score '||s||' of 10'; END IF;
  UPDATE hq.prospects SET priority=pr,qualification=jsonb_build_object('why',why,'at',now(),'opportunities',coalesce(r.facts->'opportunities','[]')) WHERE lead_id=lead;
  IF p.priority IS DISTINCT FROM pr THEN PERFORM hq.log('priority',lead,'worker',jsonb_build_object('from',p.priority,'to',pr,'summary',pr||': '||why)); END IF;
  IF moves AND p.stage='Researching' AND pr IN ('High priority','Medium priority') THEN PERFORM hq.set_stage(lead,'Qualified','worker','Automatic: '||why); END IF;
  IF moves AND p.stage='Qualified' AND pr NOT IN ('High priority','Medium priority') AND (SELECT e.actor FROM hq.events e WHERE e.lead_id=lead AND e.type='stage' ORDER BY e.id DESC LIMIT 1)='worker' THEN PERFORM hq.set_stage(lead,'Researching','worker','Automatic: '||why); END IF;
  PERFORM set_config('hq.actor','',true); RETURN pr; END $$;


-- Dream Doors Croydon was matched to the franchisor: read and check it again
UPDATE hq.research r SET status='pending',next_try_at=now() FROM public.out_leads l WHERE l.id=r.lead_id AND l.website ILIKE '%dreamdoors.co.uk%';
UPDATE hq.prospects p SET company_checked_at=NULL FROM public.out_leads l WHERE l.id=p.lead_id AND l.website ILIKE '%dreamdoors.co.uk%';
