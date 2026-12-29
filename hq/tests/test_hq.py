import datetime as dt, json, os, sys
sys.path[:0] = [os.path.join(os.path.dirname(__file__), "..", "..")]
from hq import worker as w
from common import q, q1, x
import common, inbox as old
R = []
def ok(n, c, info=""): R.append((n, bool(c))); print("PASS" if c else "FAIL", n, "" if c else info)
def api(a, **d): return x("SELECT hq.api(%s,%s) AS r;", (a, json.dumps(d)), returning=True)["r"]
def err(f):
    try: f(); return ""
    except Exception as e: return str(e).split("\n")[0]
def P(i): return q1("SELECT * FROM hq.prospects WHERE lead_id=%s;", (i,))
def ago(sql, *a): x(sql, a)
SENT, NOTES = [], []
w.deliver = lambda inbox, to, s, b, mid, r: SENT.append((to, s, b, mid, r))
old.notify = lambda s, b: NOTES.append((s, b)) or True
x("CREATE OR REPLACE FUNCTION hq.working_time(t timestamptz) RETURNS timestamptz LANGUAGE sql STABLE AS 'SELECT t';")   # tests run at any hour; calendar tested separately below

n0 = q1("SELECT count(*) n FROM hq.prospects;")["n"]; ok("imported 74 core firms", n0 == 74, n0)
ok("nobody is emailable until checked", q1("SELECT count(*) n FROM hq.prospects p WHERE hq.block_reason(lead_id) IS NULL;")["n"] == 0)
s = api("snapshot"); ok("snapshot loads", len(s["prospects"]) == 74 and len(s["stages"]) == 15 and len(s["jobs"]) == 11)
ok("all jobs start switched off", not any(j["enabled"] for j in s["jobs"])); ok("sending starts off", s["settings"]["sending_enabled"] is False)

# duplicates
def add(name, email, **k): return api("add_prospect", name=name, email=email, niche=k.pop("niche", "Kitchens"), region=k.pop("region", "Croydon"), **k)["id"]
A = add("Alpha Kitchens Ltd", "info@alphak.co.uk", website="https://www.alphak.co.uk/", phone="020 8000 0001", source="Referral")
ok("duplicate name refused", "Already" in err(lambda: add("ALPHA Kitchens", "x@y.co")))
ok("duplicate website refused", "Already" in err(lambda: add("Other", "z@y.co", website="http://alphak.co.uk/about")))
ok("duplicate email refused", "Already" in err(lambda: add("Third", "INFO@alphak.co.uk")))
ok("old system can't pick new prospects up", q1("SELECT status FROM out_leads WHERE id=%s;", (A,))["status"] == "skipped")

# company classification
prof = {"type": "ltd", "company_status": "active", "company_name": "ALPHA KITCHENS LIMITED"}
ok("company confirmed when number is on site", w.classify_company("Alpha Kitchens", "01234567", "Registered in England 01234567", prof)[0] == "corporate")
ok("name match alone isn't enough", w.classify_company("Alpha Kitchens", "01234567", "call us", prof) is None)
ok("dissolved company refused", w.classify_company("Alpha Kitchens", "01234567", "01234567", {**prof, "company_status": "dissolved"}) is None)
ok("wrong company's number refused", w.classify_company("Alpha Kitchens", "01234567", "01234567", {**prof, "company_name": "ZED FISHING LTD"}) is None)
ok("sole trader word 'limited time' refused", w.classify_company("Bob Builder", None, "limited time offer", None) is None)
ok("corporate needs a company number", "8-character" in err(lambda: api("classify", id=A, type="corporate", evidence="looked")))
ok("classification needs evidence", "how you checked" in err(lambda: api("classify", id=A, type="corporate", evidence="", company_number="01234567")))

def ready(i, num="01234567"):
    api("classify", id=i, type="corporate", evidence="Companies House page", company_number=num); api("save_prospect", id=i, contact_verified="true"); api("stage", id=i, stage="Qualified"); api("stage", id=i, stage="Ready for outreach")
ready(A); ok("eligible after checks", q1("SELECT hq.block_reason(%s) r;", (A,))["r"] is None, q1("SELECT hq.block_reason(%s) r;", (A,)))
B = add("Bob the Builder", "bob@bob.co.uk"); api("classify", id=B, type="individual", evidence="Not on Companies House"); api("save_prospect", id=B, contact_verified="true"); api("stage", id=B, stage="Qualified"); api("stage", id=B, stage="Ready for outreach")
ok("sole trader blocked", "Sole trader" in q1("SELECT hq.block_reason(%s) r;", (B,))["r"])

# approvals
C = s["campaigns"][0]["id"]
ok("unapproved campaign schedules nothing", w.schedule()["queued"] == 0)
ok("can't approve before previews are checked", "previews" in err(lambda: api("approve_campaign", id=C))); api("campaign_tested", id=C)
ok("can't approve before wording", "four emails" in err(lambda: api("approve_campaign", id=C)))
seq = [t for t in s["templates"] if t["kind"] == "sequence"]; ok("cadence 0,4,9,15", [t["day_offset"] for t in seq] == [0, 4, 9, 15])
ok("sending can't start before approval", "Approve a campaign" in err(lambda: api("sending", on="true")))
for t in seq: api("approve_template", id=t["id"])
api("approve_campaign", id=C); ok("only the eligible firm is queued", w.schedule()["queued"] == 1); ok("scheduling twice adds nothing", w.schedule()["queued"] == 0)
w.send(); ok("pause switch stops sending", not SENT); api("sending", on="true"); w.send(); ok("first email sent", len(SENT) == 1 and SENT[0][0] == "info@alphak.co.uk")
ok("no blanks left in email", "{" not in SENT[0][2] and "Alpha Kitchens" in SENT[0][2] and "no thanks" in SENT[0][2] and "Pictoflex Labs" in SENT[0][2])
w.send(); ok("running again sends nothing", len(SENT) == 1); ok("stage moved to Contacted", P(A)["stage"] == "Contacted")
ok("sent wording is locked", "already been sent" in err(lambda: api("save_template", id=seq[0]["id"], subject="x", body="y")))
w.schedule(); d = q1("SELECT due_at-(SELECT sent_at FROM hq.messages WHERE lead_id=%s AND step=0) d FROM hq.messages WHERE lead_id=%s AND step=1;", (A, A))["d"]; ok("follow-up due on day 4", d == dt.timedelta(days=4), d); w.send(); ok("follow-up waits", len(SENT) == 1)
ago("UPDATE hq.messages SET due_at=now() WHERE lead_id=%s AND step=1;", A); w.send(); ok("follow-up threads", len(SENT) == 2 and SENT[1][4] == SENT[0][3])

# replies
def mail(frm, body, ref=None, subj="Re: quotes that go quiet", uid=None):
    raw = f"From: {frm}\r\nSubject: {subj}\r\n" + (f"In-Reply-To: {ref}\r\n" if ref else "") + f"\r\n{body}"
    return w.handle_mail(uid or os.urandom(4).hex(), raw.encode(), "test@example.com")
common.claude_json = lambda *a, **k: {"class": "positive", "summary": "Wants a call", "sure": True}
w.schedule(); mail("info@alphak.co.uk", "Yes, call me", SENT[0][3], uid="u1"); ok("reply stops follow-ups", q1("SELECT count(*) n FROM hq.messages WHERE lead_id=%s AND status='queued';", (A,))["n"] == 0 and P(A)["stage"] == "Replied"); w.schedule(); ok("nothing rescheduled after reply", q1("SELECT count(*) n FROM hq.messages WHERE lead_id=%s AND status='queued';", (A,))["n"] == 0)
mail("info@alphak.co.uk", "Yes, call me", SENT[0][3], uid="u1"); ok("same reply counted once", q1("SELECT count(*) n FROM hq.replies WHERE uid='u1';")["n"] == 1 and api("snapshot")["metrics"]["positive"] == 1)
api("draft_reply", id=A, key="positive"); w.send(); ok("reply draft waits for approval", len(SENT) == 2); rid = q1("SELECT id FROM hq.messages WHERE kind='reply' AND lead_id=%s;", (A,))["id"]; api("approve_reply", id=rid); w.send(); ok("approved reply sends", len(SENT) == 3 and "calendly" in SENT[2][2])

D = add("Delta Bathrooms", "hi@delta.co.uk", niche="Bathrooms", region="Sutton"); ready(D, "07654321"); w.schedule(); w.send(); mid = SENT[-1][3]; w.schedule()
common.claude_json = lambda *a, **k: 1 / 0
mail("other.person@delta.co.uk", "No thanks", mid); ok("opt-out works without AI", P(D)["stage"] == "Suppressed" and P(D)["opted_out"])
ok("both addresses suppressed", all(q1("SELECT hq.is_suppressed(%s) r;", (e,))["r"] for e in ("hi@delta.co.uk", "other.person@delta.co.uk", "HI@DELTA.CO.UK"))); ok("old system's list updated too", q1("SELECT 1 FROM out_suppression WHERE email='hi@delta.co.uk';"))
ok("suppressed firm can't be moved", "cannot be moved" in err(lambda: api("stage", id=D, stage="Contacted"))); ok("suppression can't be deleted", "permanent" in err(lambda: x("DELETE FROM hq.suppression;"))); ok("suppression can't be edited", "permanent" in err(lambda: x("UPDATE hq.suppression SET email='a';"))); ok("event log can't be edited", "permanent" in err(lambda: x("DELETE FROM hq.events;")))

E_ = add("Echo Extensions", "team@echo.co.uk", niche="Extensions & renovations"); ready(E_, "00000005"); w.schedule(); x("INSERT INTO out_suppression VALUES ('team@echo.co.uk','added late');"); n = len(SENT); w.send(); ok("suppressed after queueing is not sent", len(SENT) == n and q1("SELECT status FROM hq.messages WHERE lead_id=%s;", (E_,))["status"] == "cancelled")
F = add("Foxtrot Kitchens", "a@fox.co.uk"); ready(F, "00000006"); w.schedule(); w.send(); w.schedule(); api("meeting", id=F, kind="discovery", at="2027-01-06T10:00:00Z", external_id="cal1"); ok("booking stops follow-ups", q1("SELECT count(*) n FROM hq.messages WHERE lead_id=%s AND status='queued';", (F,))["n"] == 0 and P(F)["stage"] == "Discovery booked")
api("meeting", id=F, kind="discovery", at="2027-01-06T10:00:00Z", external_id="cal1"); ok("same booking counted once", api("metrics")["disc_booked"] == 1)
G = add("Golf Kitchens", "a@golf.co.uk"); ready(G, "00000007"); w.schedule(); w.send(); common.claude_json = lambda *a, **k: {"class": "other"}; mail("a@golf.co.uk", "hmm", SENT[-1][3]); ok("unclear reply goes to a person", q1("SELECT needs_review r FROM hq.replies WHERE lead_id=%s;", (G,))["r"])
H = add("Hotel Kitchens", "a@hotel.co.uk"); ready(H, "00000008"); w.schedule(); w.send(); w.handle_mail("b1", f"From: mailer-daemon@googlemail.com\r\nSubject: Delivery failed\r\n\r\nsomeone@else.com\r\nMessage-ID: {SENT[-1][3]}".encode(), "test@example.com"); ok("bounce matched to the right email", q1("SELECT status FROM hq.messages WHERE lead_id=%s AND step=0;", (H,))["status"] == "bounced" and not q1("SELECT 1 FROM out_suppression WHERE email='someone@else.com';"))
ok("out of office doesn't stop sequence", w.sort_reply("Automatic reply: hi", "I am away")[0] == "out of office")
ok("stranger's email ignored", mail("random@nowhere.com", "hello") == "ignored")

# limits, failures, duplicates
I_ = [add(f"India {k} Kitchens", f"a@india{k}.co.uk") for k in range(4)]
for k, i in enumerate(I_): ready(i, f"0000001{k}")
used = q1("SELECT count(*) n FROM hq.messages WHERE claimed_at>now()-interval '1 day';")["n"]; api("daily_limit", value=used + 2); w.schedule(); n = len(SENT); w.send(); w.send(); ok("daily limit holds", len(SENT) == n + 2, len(SENT) - n); ok("limit capped at 20", "between 0 and 20" in err(lambda: api("daily_limit", value=50))); api("daily_limit", value=20)
good = w.deliver
def boom(*a): raise OSError("mail server down")
w.deliver = boom; w.run_job("send"); r = q1("SELECT * FROM hq.messages WHERE error LIKE '%%server down%%' LIMIT 1;"); ok("failed send is retried later", r and r["status"] == "queued" and r["due_at"] > dt.datetime.now(dt.timezone.utc))
for _ in range(2): x("UPDATE hq.messages SET due_at=now() WHERE id=%s;", (r["id"],)); w.run_job("send")
ok("three failures raise an alert", q1("SELECT status FROM hq.messages WHERE id=%s;", (r["id"],))["status"] == "failed" and q1("SELECT 1 FROM hq.alerts WHERE key=%s;", (f"send:{r['id']}",))); w.deliver = good
x("UPDATE hq.messages SET status='sending',claimed_at=now()-interval '1 hour' WHERE id=%s;", (r["id"],)); n = len(SENT); w.send(); ok("half-sent email is never re-sent", len(SENT) == n and q1("SELECT 1 FROM hq.alerts WHERE key=%s;", (f"stuck:{r['id']}",)))
api("pause_campaign", id=C); K = add("Kilo Kitchens", "a@kilo.co.uk"); ready(K, "00000020"); ok("paused campaign schedules nothing", w.schedule()["queued"] == 0)
L_ = add("Lima Kitchens", "a@lima.co.uk"); ready(L_, "00000021"); x("INSERT INTO out_messages (lead_id,channel,status,sent_at) VALUES (%s,'email','sent',now()-interval '5 days');", (L_,)); ok("recent old-campaign contact blocks", "old campaign" in q1("SELECT hq.block_reason(%s) r;", (L_,))["r"])

# jobs
def bad(): raise ValueError("nope")
w.JOBS["weekly"] = bad
for _ in range(3): w.run_job("weekly")
ok("job failure alert after three", q1("SELECT 1 FROM hq.alerts WHERE key='job:weekly' AND resolved_at IS NULL;")); w.JOBS["weekly"] = w.weekly; ok("job recovers", w.run_job("weekly") == "ok" and not q1("SELECT 1 FROM hq.alerts WHERE key='job:weekly' AND resolved_at IS NULL;")); k = len(NOTES); w.run_job("weekly"); ok("weekly report sent once", len(NOTES) == k)
ok("switched-off jobs never run", w.due() == []); api("job", name="schedule", on="true"); ok("one job can run alone", w.due() == ["schedule"])
c = common._conn(); cu = c.cursor(); cu.execute("SELECT pg_advisory_lock(hashtext('hq:schedule'))"); ok("two copies can't overlap", w.run_job("schedule") == "busy"); c.close()

# pipeline
mt = q1("SELECT id FROM hq.meetings WHERE lead_id=%s;", (F,))["id"]; api("meeting_result", id=mt, status="attended", answers={"quotes": "20"}, qualified=True, notes="Good fit"); ok("attended moves stage", P(F)["stage"] == "Discovery completed")
api("save_prospect", id=F, proposal_setup=1500, proposal_monthly=1000); api("save_prospect", id=F, proposal_status="sent"); api("save_prospect", id=F, proposal_status="sent"); ok("proposal form is counted once", api("metrics")["proposals"] == 1 and P(F)["stage"] == "Proposal sent"); ok("proposal tracked", P(F)["proposal_status"] == "sent" and P(F)["proposal_sent_at"]); ok("lost needs a reason", "reason" in err(lambda: api("stage", id=G, stage="Lost"))); api("stage", id=G, stage="Lost", why="Price"); api("stage", id=F, stage="Won"); ok("won recorded", P(F)["outcome"] == "won" and P(F)["proposal_status"] == "accepted")
ok("passwords refused", "password" in err(lambda: api("save_prospect", id=A, notes="login password: hunter22"))); ok("normal notes allowed", not err(lambda: api("save_prospect", id=A, notes="Asked about password resets for staff")))

# onboarding and delivery
pj = api("project", client_key="foxtrot", client_name="Foxtrot Kitchens", lead_id=F)["id"]; pr = lambda: q1("SELECT * FROM hq.projects WHERE id=%s;", (pj,)); cnt = lambda: q1("SELECT count(*) n FROM hq.project_items WHERE project_id=%s;", (pj,))["n"]
ok("agreement alone doesn't start onboarding", api("project_gate", id=pj, gate="agreement", ref="signed.pdf")["started"] is False and cnt() == 0); ok("agreement and payment start it", api("project_gate", id=pj, gate="payment", ref="in_123")["started"] and pr()["status"] == "onboarding" and cnt() > 25); n = cnt(); w.onboarding(); x("SELECT hq.start_onboarding(%s,'again');", (pj,)); ok("onboarding never duplicates tasks", cnt() == n)
ok("can't go live before acceptance", "accept" in err(lambda: api("project_save", id=pj, status="live"))); api("accept", id=pj, by="Owner"); ok("can't go live before tests", "every test" in err(lambda: api("project_save", id=pj, status="live"))); x("UPDATE hq.project_items SET status='done' WHERE project_id=%s AND kind='test';", (pj,)); api("project_save", id=pj, status="live"); ok("goes live after both", pr()["go_live_at"])
api("time", id=pj, minutes=90, note="build"); api("time", id=pj, minutes=30, note="test"); api("support", id=pj, title="Change wording"); api("cost", month="2026-12", category="acquisition", amount=50)

# dashboard totals against source records
M = api("metrics"); src = lambda s: q1(s)["n"]
ok("sent total matches messages", M["sent"] == src("SELECT count(*) n FROM hq.messages WHERE sent_at IS NOT NULL") == len(SENT), (M["sent"], len(SENT))); ok("bounces match", M["bounced"] == src("SELECT count(*) n FROM hq.messages WHERE status='bounced'")); ok("researched matches", M["researched"] == src("SELECT count(*) n FROM hq.prospects")); ok("won/lost match", (M["won"], M["lost"]) == (src("SELECT count(*) n FROM hq.prospects WHERE outcome='won'"), src("SELECT count(*) n FROM hq.prospects WHERE outcome='lost'"))); ok("opt-outs match", M["opt_outs"] == src("SELECT count(*) n FROM hq.prospects WHERE opted_out")); ok("hours match", M["hours"] == 2.0, M["hours"]); ok("acquisition cost", M["cac"] == 50); ok("filter by niche", api("metrics", niche="Bathrooms")["sent"] == 1); ok("filter by region", api("metrics", region="Sutton")["sent"] == 1); ok("filter by month", api("metrics", month="2020-01")["sent"] == 0); ok("filter by variant", api("metrics", variant="B")["sent"] == 0 and api("metrics", variant="A")["sent"] > 0); ok("no rate invented from nothing", api("metrics", month="2020-01")["r_positive"] is None)

# access
for role in ("anon", "authenticated"):
    ok(f"{role} can't read", "permission denied" in err(lambda: x(f"SET LOCAL ROLE {role}; SELECT * FROM hq.prospects;"))); ok(f"{role} can't call", "permission denied" in err(lambda: x(f"SET LOCAL ROLE {role}; SELECT hq.api('snapshot');")))
k = len(SENT); w.send_tests(); ok("test emails only go to Ronak", len(SENT) == k + 4 and {m[0] for m in SENT[k:]} == {"ronak@example.com"})
# calendar (real function)
import re; sql = open(os.path.join(os.path.dirname(__file__), "..", "migrations", "002_hq_functions.sql")).read(); x(re.search(r"CREATE FUNCTION hq\.working_time.*?END \$\$;", sql, re.S).group(0).replace("CREATE FUNCTION", "CREATE OR REPLACE FUNCTION"))
wt = lambda t: q1("SELECT to_char(hq.working_time(%s::timestamptz) AT TIME ZONE 'Europe/London','YYYY-MM-DD HH24:MI') r;", (t,))["r"]
ok("bank holiday and weekend skipped", wt("2027-01-01 10:00Z") == "2027-01-04 09:00", wt("2027-01-01 10:00Z")); ok("evening moves to next morning", wt("2027-01-05 20:00Z") == "2027-01-06 09:00"); ok("working hours unchanged", wt("2027-01-05 11:00Z") == "2027-01-05 11:00"); ok("Good Friday to Tuesday", wt("2027-03-26 11:00Z") == "2027-03-30 09:00", wt("2027-03-26 11:00Z"))
print(f"\n{sum(c for _, c in R)}/{len(R)} passed", [n for n, c in R if not c] or "")
sys.exit(any(not c for _, c in R))
