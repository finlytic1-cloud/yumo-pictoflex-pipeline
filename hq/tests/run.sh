#!/bin/sh
# Staging: a throwaway local Postgres with the real table definitions. Nothing here touches Supabase or sends email.
set -e
cd "$(dirname "$0")/../.."; D=/tmp/hqpg; BIN=$(ls -d /usr/lib/postgresql/*/bin | tail -1)
if ! su postgres -c "$BIN/pg_ctl -D $D status" >/dev/null 2>&1; then rm -rf $D; mkdir $D; chown postgres $D; su postgres -c "$BIN/initdb -D $D -A trust >/dev/null && $BIN/pg_ctl -D $D -o '-p 5499 -k /tmp' -w start >/dev/null"; fi
P="psql -h localhost -p 5499 -U postgres -q -v ON_ERROR_STOP=1"
$P -c "DROP DATABASE IF EXISTS hqtest" -c "CREATE DATABASE hqtest"
$P -c "DO \$\$ BEGIN CREATE ROLE anon; CREATE ROLE authenticated; EXCEPTION WHEN duplicate_object THEN NULL; END \$\$"
$P -d hqtest -f outreach/schema.sql
[ -f /tmp/core_leads.sql ] && $P -d hqtest -f /tmp/core_leads.sql
for f in hq/migrations/00[1-4]*.sql; do $P -d hqtest -f "$f" >/dev/null; done
export SUPABASE_DB_HOST=localhost SUPABASE_DB_PORT=5499 SUPABASE_DB_USER=postgres SUPABASE_DB_PASSWORD=x SUPABASE_DB_NAME=hqtest SUPABASE_SSLMODE=disable OUTREACH_GMAIL=test@example.com OUTREACH_GMAIL_APP_PASSWORD=x NOTIFY_EMAIL=ronak@example.com COMPANIES_HOUSE_KEY=x GOOGLE_API_KEY=x ANTHROPIC_API_KEY=x
python3 -c "from hq import worker,acquire;print(acquire.migrate(),acquire.migrate())"
python3 hq/tests/test_hq.py
python3 hq/tests/test_acquire.py
python3 hq/tests/test_life.py
python3 hq/tests/test_reach.py
