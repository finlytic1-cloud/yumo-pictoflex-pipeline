# Client portal: design (not built)

Build it when the first core client is close to signing. Until then HQ's "What the client may see" button shows the same data.

- **Sign-in:** Supabase Auth, one-time email link, invited users only. No passwords.
- **Link between person and project:** new table `hq.portal_users (user_id uuid primary key, project_id int)`. One row per person, added only by Ronak.
- **One door:** `public.portal(action, d)`, SECURITY DEFINER, callable by `authenticated` only. It reads the project from `portal_users` using `auth.uid()`. It never accepts a project id from the browser, so asking for someone else's isn't possible.
- **Read:** `hq.client_view(project_id)` and nothing else. Prices, hours, notes, payments and other clients aren't in it.
- **Write:** answer a questionnaire item, add a support request, accept or reject the work. Each is checked against the caller's own project and logged.
- **Tables:** row-level security stays on with no policies, and `anon`/`authenticated` keep no access to schema `hq`.
- **Pages:** a small static site at `portal.pictoflexlabs.co.uk`, using the publishable key.
- **Tests before release:** two made-up clients. Each tries to read, answer, accept and guess ids belonging to the other. Expired link, removed user, and signed-out access all refused.
- **Cost:** none on the current Supabase plan. Supabase Pro is advised first, for daily off-project backups.
