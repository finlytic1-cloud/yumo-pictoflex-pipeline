import os,sys,json,psycopg2
c=psycopg2.connect(host="localhost",port=5499,user="postgres",dbname=os.environ["SUPABASE_DB_NAME"]);c.autocommit=True;k=c.cursor();R=[]
def ok(n,t,x=""): R.append((n,bool(t)));print("PASS" if t else "FAIL",n,"" if t else x)
def q(s,a=()): k.execute(s,a);return k.fetchone()[0]
def go(a,**d): return q("SELECT hq.reach(%s,%s)",(a,json.dumps(d)))
def err(a,**d):
    try: go(a,**d);return ""
    except Exception as e: return str(e).split("\n")[0]
ids=[]
for n,p in (("Reach A","020 7946 0001"),("Reach B","+44 20 7946 0002"),("Reach C","020 7946 0003")):
    k.execute("INSERT INTO out_leads (name,phone,email,place_id,tier) VALUES (%s,%s,%s,%s,'core') RETURNING id",(n,p,n[-1]+"@reach.co.uk",n)) ;i=k.fetchone()[0];k.execute("INSERT INTO hq.prospects (lead_id,stage) VALUES (%s,'Researching')",(i,));ids.append(i)
A,B,C=ids
ok("unchecked number can't be called","do not call lists first" in err("log",id=A,channel="call",result="No answer"))
ok("a visit needs no check",err("log",id=A,channel="visit",result="Not in")=="")
ok("check needs the service named","which checking" in err("tps_bulk",listed=""))
r=go("tps_bulk",by="Test",listed="02079460002\nother");ok("listed number found in another format",q("SELECT hq.can_call(%s)",(B,))=="On the do not call list" and q("SELECT hq.can_call(%s)",(A,))=="ok",r)
ok("listed number can't be called","do not call list" in err("log",id=B,channel="call",result="No answer"))
ok("unless they asked for the call",err("log",id=B,channel="call",result="Interested",asked="true")=="")
ok("checked number can be called",err("log",id=A,channel="call",result="Asked me to call back",note="Ring Martin",next="2027-01-06")=="")
ok("next step saved",q("SELECT next_action||next_action_at::text FROM hq.prospects WHERE lead_id=%s",(A,)).startswith("Ring Martin2027-01-06"))
stg=lambda i:q("SELECT stage FROM hq.prospects WHERE lead_id=%s",(i,))
ok("first contact moves the stage",stg(A)=="Contacted",stg(A));k.execute("UPDATE hq.reach_firm SET tps_ok=false WHERE lead_id=%s",(A,));ok("they asked for a call back, so it's allowed",q("SELECT hq.can_call(%s)",(A,))=="ok")
go("log",id=A,channel="visit",result="Meeting booked");go("log",id=A,channel="call",result="No answer");ok("stage follows and never slides back",stg(A)=="Discovery booked",stg(A));go("log",id=A,channel="visit",result="Not interested",note="Too dear");ok("not interested closes it with the reason",stg(A)=="Lost" and q("SELECT lost_reason FROM hq.prospects WHERE lead_id=%s",(A,))=="Too dear");go("log",id=A,channel="visit",result="Signed");ok("signed is a win",stg(A)=="Won")
D=B;k.execute("DELETE FROM hq.touches WHERE lead_id=%s",(A,));k.execute("UPDATE hq.reach_firm SET tps_ok=true,tps_at=now()-interval '29 days' WHERE lead_id=%s",(A,));ok("check runs out after 28 days","over 28 days" in err("log",id=A,channel="call",result="No answer"))
go("log",id=C,channel="call",result="Don't contact again");ok("don't contact again suppresses everything",q("SELECT hq.can_call(%s)",(C,))=="Asked not to be contacted" and "asked not" in err("log",id=C,channel="letter",result="Letter posted") and q("SELECT count(*) FROM out_suppression WHERE email='c@reach.co.uk'")==1)
go("tps_bulk",by="Test",listed="");ok("a later check can't undo that",q("SELECT hq.can_call(%s)",(C,))=="Asked not to be contacted")
go("partner_add",name="Tile Co",area="X",what="Tiles");p=q("SELECT id FROM hq.partners WHERE name='Tile Co'");go("partner_log",id=p,status="Talking",contact="Jo");ok("supplier progress saved",q("SELECT status||contact FROM hq.partners WHERE id=%s",(p,))=="TalkingJo" and "already" in err("partner_add",name="Tile Co"))
w=q("SELECT hq.weekly_report(date_trunc('week',now() AT TIME ZONE 'Europe/London')::date)");ok("weekly report counts them",w["calls_made"]>=1 and w["partners"]==1 and "old_sent" in w and "won" in w,w)
s=go("snapshot");ok("page data loads",len(s["firms"])>=3 and "log" in s["firms"][0])
b=q("SELECT hq.take_snapshot(current_date)");ok("new tables are backed up",b["failed_check"]==0 and q("SELECT count(*) FROM hq.snapshots WHERE tbl IN ('hq.touches','hq.partners','hq.reach_firm')")==3)
try: k.execute("SET ROLE anon");k.execute("SELECT hq.reach('snapshot')");z=0
except Exception: z=1
k.execute("RESET ROLE");ok("outsiders can't call it",z)
print(f"\n{sum(t for _,t in R)}/{len(R)} passed");sys.exit(any(not t for _,t in R))
