-- the weekly report also counts emails the old campaign sent, so a week it was running doesn't read as zero
ALTER FUNCTION hq.weekly_report(date) RENAME TO weekly_core;
CREATE FUNCTION hq.weekly_report(monday date) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT hq.weekly_core(monday)||jsonb_build_object('old_sent',(SELECT count(*) FROM public.out_messages WHERE status='sent' AND channel='email' AND sent_at>=monday::timestamp AT TIME ZONE 'Europe/London' AND sent_at<(monday+7)::timestamp AT TIME ZONE 'Europe/London')) $$;
REVOKE ALL ON FUNCTION hq.weekly_report(date) FROM PUBLIC;
DELETE FROM hq.notices WHERE key LIKE 'weekly:%';   -- machine-written, made again correctly on the next run
