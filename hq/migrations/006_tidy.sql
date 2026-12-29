-- Phone spacing for numbers the engine found itself, and another look at firms whose website names the owner. Nothing typed by hand is touched.
CREATE FUNCTION hq.tidy_phone(p text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path='' AS $$ SELECT CASE WHEN d ~ '^02' THEN left(d,3)||' '||substr(d,4,4)||' '||substr(d,8) WHEN d ~ '^(01[0-9]1|011|03|08)' THEN left(d,4)||' '||substr(d,5,length(d)-8)||' '||right(d,4) ELSE left(d,5)||' '||substr(d,6) END FROM (SELECT regexp_replace(p,'[^0-9]','','g') d) z $$;
DO $$ BEGIN PERFORM set_config('hq.actor','worker',true);
  UPDATE hq.prospects p SET contact_phone=hq.tidy_phone(contact_phone) FROM hq.research r WHERE r.lead_id=p.lead_id AND p.contact_phone=r.facts->'phone'->>'v';
  UPDATE hq.research SET facts=jsonb_set(facts,'{phone,v}',to_jsonb(hq.tidy_phone(facts->'phone'->>'v'))) WHERE facts->'phone' ? 'v';
  UPDATE hq.prospects p SET company_checked_at=NULL FROM hq.research r WHERE r.lead_id=p.lead_id AND p.decision_maker IS NULL AND r.facts ? 'owner'; PERFORM set_config('hq.actor','',true); END $$;
REVOKE ALL ON FUNCTION hq.tidy_phone(text) FROM PUBLIC;
