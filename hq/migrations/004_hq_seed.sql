-- First campaign (draft), message wording (draft), and the home-improvement prospects already in out_leads.
INSERT INTO hq.campaigns (name,daily_limit) VALUES ('Home improvement: quotes that go quiet',10) ON CONFLICT DO NOTHING;
INSERT INTO hq.settings (key,value) VALUES ('bank_holidays','["2027-01-01","2027-03-26","2027-03-29","2027-05-03","2027-05-31","2027-08-30","2027-12-27","2027-12-28"]') ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$sequence$q$,$q$day0$q$,0,0,$q$First email$q$,$q$quotes that go quiet$q$,$q${greeting}

{personal_line}I'm Ronak. I run Pictoflex Labs, a small firm in Thornton Heath. I'm setting up a service for kitchen, bathroom and renovation companies. It's designed to answer new enquiries quickly, text back missed calls and follow up quotes that go quiet.

When you send a {job} quote and hear nothing back, who follows it up at the moment?

If that's something you'd like to improve, I can show you how it would work on a short call. If you've already got it covered, that's fine too.

Ronak Parmar
Pictoflex Labs, Thornton Heath, London
pictoflexlabs.co.uk | 07405 644371

This is a marketing email to {business}. Reply "no thanks" and I won't email again.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$sequence$q$,$q$day4$q$,1,4,$q$First follow-up$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

I wrote a few days ago about following up quotes. The question I'm asking {job} firms is simple: after a quote goes out, does someone chase every one, or only when there's time?

If you're the wrong person to ask, who looks after quotes at {business}?

Ronak Parmar
Pictoflex Labs, Thornton Heath, London
pictoflexlabs.co.uk | 07405 644371

This is a marketing email to {business}. Reply "no thanks" and I won't email again.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$sequence$q$,$q$day9$q$,2,9,$q$Second follow-up$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

A bit more detail in case it's useful. The service would do three things: reply to new enquiries, text back calls you miss on site, and follow up each quote until you get a yes or a no. You set the wording, and you can pause it at any time.

It's new, so I'd be setting it up with you as one of the first firms. Would a short call be worth it?

Ronak Parmar
Pictoflex Labs, Thornton Heath, London
pictoflexlabs.co.uk | 07405 644371

This is a marketing email to {business}. Reply "no thanks" and I won't email again.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$sequence$q$,$q$day15$q$,3,15,$q$Final follow-up$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

This is my last email about this. If following up quotes becomes a problem later, you can reach me on the number below.

All the best with the work you've got on.

Ronak Parmar
Pictoflex Labs, Thornton Heath, London
pictoflexlabs.co.uk | 07405 644371

This is a marketing email to {business}. Reply "no thanks" and I won't email again.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$reply$q$,$q$positive$q$,NULL,NULL,$q$Positive reply$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

Thanks for getting back to me. You can pick a time that suits you here: https://calendly.com/pictoflexlabs/30min

I'll ask how enquiries and quotes run now, then show you how the service would handle them. It helps to know roughly how many quotes you send a month.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$reply$q$,$q$not_ready$q$,NULL,NULL,$q$Interested but not ready$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

That makes sense. When would be a better time for me to get in touch? I won't email you again before then.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$reply$q$,$q$not_interested$q$,NULL,NULL,$q$Not interested$q$,$q$Re: quotes that go quiet$q$,$q${greeting}

Thanks for letting me know. I won't contact you about this again. All the best.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES ((SELECT id FROM hq.campaigns LIMIT 1),$q$reply$q$,$q$opt_out$q$,NULL,NULL,$q$Opt-out confirmation$q$,$q$Re: quotes that go quiet$q$,$q$Hi,

You've been removed. You won't get any more marketing emails from Pictoflex Labs.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$onboarding$q$,$q$welcome$q$,NULL,NULL,$q$Welcome email$q$,$q$Welcome to Pictoflex Labs$q$,$q$Hi [first name],

Thank you for choosing Pictoflex Labs. Your agreement and first payment are both confirmed.

Next steps:
1. Book the kickoff meeting: https://calendly.com/pictoflexlabs/30min
2. Answer the short questionnaire I'll send with this email.
3. Have a look at the access list. Please invite me to each system. Never send me a password.

I'll be your contact throughout. Call or message me on 07405 644371.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$onboarding$q$,$q$questionnaire$q$,NULL,NULL,$q$Onboarding questionnaire$q$,$q$A few questions before we start$q$,$q$Hi [first name],

Please reply with a line or two for each:

1. What services do you sell, and which do you want more of?
2. Which areas do you cover?
3. Who answers enquiries now, and during what hours?
4. How are quotes prepared, sent and followed up?
5. What must never be said or promised to a customer?
6. Who should be told about urgent enquiries?
7. Last month: how many enquiries, missed calls, quotes sent and jobs won? Estimates are fine, just mark them as estimates.

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$update$q$,$q$weekly_update$q$,NULL,NULL,$q$Project update$q$,$q$Your project this week$q$,$q$Hi [first name],

Done this week: [what was finished]
Next: [what happens next, with a date]
Needed from you: [item and date, or "nothing"]
Go-live date: [date, and whether it has moved]

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$update$q$,$q$go_live$q$,NULL,NULL,$q$Go-live confirmation$q$,$q$Your system is live$q$,$q$Hi [first name],

[System] went live on [date], after you approved it on [date].

What's running: [agreed workflows]
How to pause it: [steps]
What to do if something looks wrong: call 07405 644371.

I'll check it every day for the first week. Your first monthly review is on [date].

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$update$q$,$q$training$q$,NULL,NULL,$q$Training guide$q$,$q$How your system works$q$,$q$1. What happens when an enquiry arrives: [steps]
2. What happens when you miss a call: [steps]
3. How quote follow-up works, and what stops it: [steps]
4. How to pause everything: [steps]
5. How to change wording: ask us, and we'll confirm before it changes.
6. How to get help: 07405 644371 or reply to any of our emails.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$update$q$,$q$support$q$,NULL,NULL,$q$Support process$q$,$q$Getting support$q$,$q$Urgent (messages wrong, or nothing working): call 07405 644371.
Everything else: reply to any of our emails with what happened and when.

Included: fixing faults and small wording changes within the agreed scope.
Not included: new features or systems. We'll quote for those first.$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.templates (campaign_id,kind,key,step,day_offset,title,subject,body) VALUES (NULL,$q$update$q$,$q$monthly_report$q$,NULL,NULL,$q$Monthly performance report$q$,$q$Your report for [month]$q$,$q$Hi [first name],

New enquiries answered: [number from the system]
Missed calls texted back: [number]
Quotes followed up: [number]
Visits booked: [number]
Jobs you've told us were won: [number]
Faults and fixes: [list, or "none"]

Every figure comes from your own system records. Next review: [date].

Ronak Parmar
Pictoflex Labs | pictoflexlabs.co.uk | 07405 644371$q$) ON CONFLICT DO NOTHING;
INSERT INTO hq.prospects (lead_id,niche,region,source,researched_at,company_number,last_contact_at,campaign_id)
SELECT l.id,v.n,l.area,'Google Maps search',l.created_at,CASE WHEN l.company_number ~* '^([0-9]{8}|[A-Z]{2}[0-9]{6})$' THEN l.company_number END,(SELECT max(sent_at) FROM public.out_messages m WHERE m.lead_id=l.id AND m.status='sent'),(SELECT id FROM hq.campaigns LIMIT 1)
FROM (VALUES (918,$q$Bathrooms$q$),
(601,$q$Extensions & renovations$q$),
(922,$q$Bathrooms$q$),
(606,$q$Bathrooms$q$),
(602,$q$Bathrooms$q$),
(921,$q$Bathrooms$q$),
(605,$q$Extensions & renovations$q$),
(919,$q$Bathrooms$q$),
(917,$q$Bathrooms$q$),
(607,$q$Bathrooms$q$),
(561,$q$Extensions & renovations$q$),
(563,$q$Extensions & renovations$q$),
(1199,$q$Extensions & renovations$q$),
(566,$q$Extensions & renovations$q$),
(571,$q$Extensions & renovations$q$),
(1200,$q$Extensions & renovations$q$),
(572,$q$Extensions & renovations$q$),
(559,$q$Extensions & renovations$q$),
(557,$q$Extensions & renovations$q$),
(565,$q$Extensions & renovations$q$),
(562,$q$Extensions & renovations$q$),
(883,$q$Extensions & renovations$q$),
(881,$q$Extensions & renovations$q$),
(558,$q$Extensions & renovations$q$),
(888,$q$Extensions & renovations$q$),
(887,$q$Extensions & renovations$q$),
(1198,$q$Extensions & renovations$q$),
(886,$q$Extensions & renovations$q$),
(564,$q$Extensions & renovations$q$),
(568,$q$Extensions & renovations$q$),
(884,$q$Extensions & renovations$q$),
(890,$q$Extensions & renovations$q$),
(567,$q$Extensions & renovations$q$),
(569,$q$Extensions & renovations$q$),
(882,$q$Extensions & renovations$q$),
(893,$q$Extensions & renovations$q$),
(885,$q$Extensions & renovations$q$),
(560,$q$Extensions & renovations$q$),
(573,$q$Extensions & renovations$q$),
(889,$q$Extensions & renovations$q$),
(895,$q$Extensions & renovations$q$),
(896,$q$Extensions & renovations$q$),
(570,$q$Extensions & renovations$q$),
(556,$q$Extensions & renovations$q$),
(891,$q$Extensions & renovations$q$),
(892,$q$Extensions & renovations$q$),
(894,$q$Extensions & renovations$q$),
(1255,$q$Kitchens$q$),
(595,$q$Kitchens$q$),
(912,$q$Kitchens$q$),
(1247,$q$Kitchens$q$),
(1250,$q$Extensions & renovations$q$),
(1239,$q$Kitchens$q$),
(598,$q$Kitchens$q$),
(1248,$q$Kitchens$q$),
(596,$q$Kitchens$q$),
(908,$q$Extensions & renovations$q$),
(909,$q$Kitchens$q$),
(1240,$q$Extensions & renovations$q$),
(1252,$q$Kitchens$q$),
(597,$q$Kitchens$q$),
(904,$q$Kitchens$q$),
(1249,$q$Kitchens$q$),
(913,$q$Kitchens$q$),
(1241,$q$Kitchens$q$),
(916,$q$Kitchens$q$),
(599,$q$Kitchens$q$),
(907,$q$Kitchens$q$),
(901,$q$Kitchens$q$),
(1243,$q$Kitchens$q$),
(910,$q$Kitchens$q$),
(903,$q$Kitchens$q$),
(905,$q$Kitchens$q$),
(1251,$q$Kitchens$q$)) v(id,n) JOIN public.out_leads l ON l.id=v.id ON CONFLICT DO NOTHING;
SELECT hq.log('researched',lead_id,'import','{}','import:'||lead_id) FROM hq.prospects;
SELECT hq.rescore(lead_id) FROM hq.prospects;