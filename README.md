# Eddylines2

## Supabase setup

The site initializes the Supabase JavaScript client from `index.html`. Noticeboard
posts and ads are stored as JSON objects in the `data` column of the `posts`
table. Attachments are uploaded to the public `photos` storage bucket.

Before hosting, replace `YOUR_ANON_KEY_HERE` in `index.html` with the project's
anon public JWT (`eyJ...`) from the Supabase dashboard. Configure Row Level
Security policies for the `posts` table and storage policies for the `photos`
bucket; access must be restricted by these policies rather than by hiding the
key. The bucket must allow public reads for the public URLs used to display
uploaded images.

### Email verification and club selection

Enable **Confirm email** in Supabase Auth before accepting registrations and
allow the site's origin and path in the Auth redirect URL allow list. Configure
email delivery and the confirmation template to use the redirect URL. The app
blocks sessions without `email_confirmed_at` and offers a resend button, but
client-side checks do not replace Supabase Auth configuration or RLS. If email
confirmation is disabled, Supabase may automatically confirm users and grant
API access; the app cannot enforce email ownership in that configuration.

The sign-up and account club selection is stored in Auth user metadata as
`home_club`. Choosing **Other** does not create a club or a membership; users
can subscribe to disciplines separately. Club memberships still require the
usual request and approval. Account lists memberships across all pages and
provides discipline subscription controls and a separate club-request menu.

### Race results from photos

Deploy an authenticated `rapid-task` Supabase Edge Function. It receives
`{ images: [{ base64, mimeType: "image/jpeg" }, ...] }` and should transcribe
all supplied photos into one response:
`{ race_title, divisions: [{ heading, results: [{ position, name, club, time, notes }] }] }`.
Fields may be empty, and `pos` is also accepted instead of `position`. The
previous flat `results` format (including `class`), a bare results array, or a
JSON string containing any of these formats is also accepted. Configure
function authorization and any transcription service it uses on the server;
the selected images are sent to that function. Members review and edit the
transcription before it is saved as a Race Results post in `posts`. Grouped
results are stored as structured `race_divisions` alongside searchable plain
text and rendered as escaped tables. Editing the post text later replaces the
tables with plain text. Tables with more than five results or multiple
divisions show a preview by default; searching result names or clubs expands
matching tables. The original photos are not attached to the post.
Publishing results requires an active club membership and a selected event
type and race date. The result post is saved before ranking rows; if ranking
insertion fails, the post remains published and an error is shown so the
rankings can be corrected separately. New photo-generated results use the usual `club` and `disc` fields plus
`race_cross_scope: true`: they appear to active members of that club and,
for discipline results, active subscribers of that discipline. Club-event
results appear only to members of the selected club. Existing post and event
visibility rules are unchanged. Configure Supabase `posts` RLS policies to
enforce these same rules for cross-scoped results and require an active club
membership when inserting them; client-side checks do not protect database
rows.

### Race entries

The race entry UI uses `races`, `race_entries`, and the existing
`trg_assign_race_number` trigger. It does not assign numbers in the browser.
The trigger identifies a paddler by discipline and their trimmed, lowercase
name and club, so changing either name or club can result in a different
number. If no season number exists, the entry is confirmed with a Pending
number. Payment confirmation is self-reported, not payment verification.
Open races and start lists refresh every 30 seconds while the Noticeboard is
visible. Closed races remain available to the host page's
committee for export and reopening. On the Noticeboard, race entries appear
among posts in creation order and can be found with the Race Entry filter or
by searching their title or discipline.
On club and discipline pages, open races follow the upcoming-event scope;
host committees can also manage their own races. The Calendar is read-only;
committee members can add calendar events from the Noticeboard and edit them
from their event details.
When opening race entries, committee members can pre-fill editable race details
from relevant upcoming calendar events. Existing Open events require a new
discipline to be selected.

On the Marathon page, the discipline committee and active global administrators
can open **Season Race Numbers** from the Rankings tab in Members
corner. Import a UTF-8 CSV with
headers `paddler_name,club_name,race_number`; quoted CSV fields are supported,
the last row for a paddler wins, and duplicate numbers must be resolved before
saving. Numbers already assigned to a different paddler must first be freed in
a separate save. Existing rows can be edited in the preview. The optional sync
updates only pending entries in open races; assigned numbers and closed races
are unchanged. Host committees and administrators can also assign pending
numbers from open start lists. Only the discipline committee or an active global
administrator can save those assignments to the season list.

Apply [`supabase/season_race_numbers.sql`](supabase/season_race_numbers.sql)
in Supabase before using these controls. Its security-definer functions check
the caller's active memberships and perform changes atomically; review the SQL
and restrict direct table writes with RLS so they cannot bypass these checks.
Keep authenticated reads of season numbers available to authorised users.
The entry-enforcement trigger below locks the race during insertion and should
also be installed so syncing and race closure are coordinated with new entries.
Changes to a season number do not rewrite previously assigned race entries.

The provided authenticated-insert policy alone permits entries after a race
closes or its deadline passes. To enforce both rules on the server and prevent
users from inserting entries under another account, run this SQL in Supabase:

```sql
create or replace function public.enforce_race_entry_open()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  race_status text;
  deadline timestamptz;
begin
  if auth.uid() is null or new.entered_by is distinct from auth.uid() then
    raise exception 'The entry must belong to the signed-in user';
  end if;
  select status, entry_deadline into race_status, deadline
    from public.races where id = new.race_id for share;
  if not found or race_status is distinct from 'open'
     or (deadline is not null and deadline <= clock_timestamp()) then
    raise exception 'Race entries are closed or the deadline has passed';
  end if;
  return new;
end;
$$;

revoke all on function public.enforce_race_entry_open() from public;
drop trigger if exists trg_enforce_race_entry_open on public.race_entries;
create trigger trg_enforce_race_entry_open
  before insert on public.race_entries
  for each row execute function public.enforce_race_entry_open();
```

Keep the existing numbering trigger in place. Race status changes must remain
restricted by RLS to active committee members of `host_club_id` or active global
administrators. The supplied
SELECT policies make race entries and names publicly readable through the API;
review those policies if that is not intended. Client-side checks do not
replace RLS.

Club and discipline header photos are uploaded to the `photos` bucket. Their
public URLs are stored in `public.club_settings`, keyed by `club_id`, and loaded
when a club or discipline is selected. Create the table with:

```sql
create table public.club_settings (
  club_id text primary key,
  photo_url text not null
);

alter table public.club_settings enable row level security;
```

Allow the app's anon role to read these rows. Header photo changes, Members
corner edits, and committee notice creation or modification require an active
`memberships` row for the signed-in user with either an `admin` role in any
entity or a `committee` role for the current club or discipline. An inactive
membership or a committee role in another entity does not grant access.

Configure Supabase RLS to enforce the same check for writes to `club_settings`
(`club_id`), `members_corner_sections` (`page_slug`), and committee notices
in `posts` (including updates to their JSON data). Restrict the `photos` bucket
upload and removal policies appropriately as well. Client-side checks alone
do not protect these operations; do not use unrestricted write policies.

Club channels and post comments use a `messages` table with `id` (uuid,
generated by default), `thread_id` (text), `user_name` (text), `text` (text),
and `created_at` (timestamptz, defaulting to `now()`). Direct and group DMs use
`dm_threads` (`id`, `title`, `is_group`, `created_by`, `created_at`),
`dm_participants` (`thread_id`, `user_id`, `last_read_at`), and `dm_messages`
(`id`, `thread_id`, `sender_id`, `text`, `created_at`, `edited_at`). Add the
per-user read position and message edit timestamp columns to existing tables:

```sql
alter table public.dm_participants
  add column if not exists last_read_at timestamptz;

alter table public.dm_messages
  add column if not exists edited_at timestamptz;
```

Configure policies so users can only read and send messages in conversations
where they are participants, and can update or delete only their own
`dm_messages` rows while they are participants. Allow authenticated users to
update only their own participant row so read positions stay private:

```sql
grant update (last_read_at) on public.dm_participants to authenticated;

create policy "Users update own DM read position"
on public.dm_participants for update to authenticated
using (user_id = auth.uid())
with check (user_id = auth.uid());
```

Users must also be able to select their own participant rows so the app can
load read positions and receive their updates.

The `dm_threads.title` value is the required subject for group chats; group
chat entries show the subject instead of listing participants. One-to-one chat
entries show only the other participant's name.
Enable `messages`, `dm_messages`, and `dm_participants` in the
`supabase_realtime` publication for live messages and cross-device read-state
updates. Event discussions are only displayed to users with an active
membership or subscription in the relevant scope. Enforce the same membership
checks in Supabase Row Level Security:
client-side visibility checks do not protect rows returned by the API or
Realtime. New Chat calls `get_active_chat_members(p_club text)`,
which should return active members' `user_id`, `full_name`, and `email`.
