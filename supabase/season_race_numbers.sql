-- Apply in Supabase after creating races, race_entries and discipline_race_numbers.
-- These functions enforce permissions and keep closed-race numbers unchanged.
create or replace function public.save_season_race_numbers(
  p_discipline text, p_rows jsonb, p_sync boolean
) returns integer
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  item jsonb;
  name text;
  club text;
  number_text text;
  number_value integer;
  key text;
  seen_keys text[] := array[]::text[];
  seen_numbers integer[] := array[]::integer[];
  synced integer := 0;
begin
  if auth.uid() is null or p_discipline is null or p_discipline not in ('marathon', 'surfski', 'sprint', 'wild-water-racing')
     or not exists (
       select 1 from public.memberships m
       where m.user_id = auth.uid() and m.status = 'active'
         and (m.role = 'admin' or (m.role = 'committee' and m.club_id = p_discipline))
     ) then
    raise exception 'Only the discipline committee or an active administrator can change season numbers';
  end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 5000 then
    raise exception 'Provide between 1 and 5000 season-number rows';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('season-numbers:' || p_discipline, 0));
  for item in select value from jsonb_array_elements(p_rows) loop
    name := btrim(item->>'paddler_name');
    club := btrim(item->>'club_name');
    number_text := btrim(item->>'race_number');
    if coalesce(name, '') = '' or coalesce(club, '') = ''
       or coalesce(number_text, '') !~ '^[0-9]{1,10}$' then
      raise exception 'Each row needs a paddler, club and positive whole number';
    end if;
    if number_text::numeric < 1 or number_text::numeric > 2147483647 then
      raise exception 'Race number is outside the supported range';
    end if;
    number_value := number_text::integer;
    key := lower(name) || '|' || lower(club);
    if key = any(seen_keys) or number_value = any(seen_numbers) then
      raise exception 'Duplicate paddler or race number in the submitted rows';
    end if;
    if exists (select 1 from public.discipline_race_numbers n
               where n.discipline = p_discipline and n.race_number = number_value
                 and n.paddler_key <> key) then
      raise exception 'Race number % is already assigned to another paddler', number_value;
    end if;
    seen_keys := array_append(seen_keys, key);
    seen_numbers := array_append(seen_numbers, number_value);
    insert into public.discipline_race_numbers (discipline, paddler_key, paddler_name, club_name, race_number)
      values (p_discipline, key, name, club, number_value)
      on conflict (discipline, paddler_key) do update
      set paddler_name = excluded.paddler_name, club_name = excluded.club_name, race_number = excluded.race_number;
  end loop;
  if coalesce(p_sync, false) then
    perform 1 from public.races r
      where r.discipline = p_discipline and r.status = 'open'
      order by r.id for update;
    update public.race_entries e set race_number = n.race_number
      from public.races r, public.discipline_race_numbers n
      where e.race_id = r.id and r.discipline = p_discipline and r.status = 'open'
        and e.race_number is null and n.discipline = p_discipline
        and n.paddler_key = lower(btrim(e.paddler_name)) || '|' || lower(btrim(e.club_name))
        and n.paddler_key = any(seen_keys);
    get diagnostics synced = row_count;
  end if;
  return synced;
end;
$$;

create or replace function public.assign_pending_race_number(
  p_entry_id text, p_number integer, p_save_season boolean
) returns void
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  race_row public.races%rowtype;
  entry_row public.race_entries%rowtype;
  key text;
  discipline_id text;
begin
  if auth.uid() is null or p_number is null or p_number < 1 then
    raise exception 'Sign in and provide a positive race number';
  end if;
  select r.discipline into discipline_id from public.race_entries e
    join public.races r on r.id = e.race_id where e.id::text = p_entry_id;
  if not found then raise exception 'Entry not found'; end if;
  if coalesce(p_save_season, false) then
    perform pg_advisory_xact_lock(hashtextextended('season-numbers:' || discipline_id, 0));
  end if;
  select r.* into race_row from public.races r
    join public.race_entries e on e.race_id = r.id
    where e.id::text = p_entry_id for update of r;
  if not found or race_row.status is distinct from 'open' or race_row.discipline is distinct from discipline_id
     or not exists (select 1 from public.memberships m
       where m.user_id = auth.uid() and m.status = 'active'
         and (m.role = 'admin' or (m.role = 'committee' and m.club_id = race_row.host_club_id))) then
    raise exception 'Only the host committee or an active administrator can assign numbers in an open race';
  end if;
  select * into entry_row from public.race_entries where id::text = p_entry_id for update;
  if not found or entry_row.race_number is not null then
    raise exception 'This entry is no longer pending';
  end if;
  if coalesce(p_save_season, false) then
    if race_row.discipline not in ('marathon', 'surfski', 'sprint', 'wild-water-racing')
       or not exists (select 1 from public.memberships m
         where m.user_id = auth.uid() and m.status = 'active'
           and (m.role = 'admin' or (m.role = 'committee' and m.club_id = race_row.discipline))) then
      raise exception 'Only the discipline committee or an active administrator can change season numbers';
    end if;
    key := lower(btrim(entry_row.paddler_name)) || '|' || lower(btrim(entry_row.club_name));
    if exists (select 1 from public.discipline_race_numbers n
               where n.discipline = race_row.discipline and n.race_number = p_number and n.paddler_key <> key) then
      raise exception 'Race number % is already assigned to another paddler', p_number;
    end if;
    insert into public.discipline_race_numbers (discipline, paddler_key, paddler_name, club_name, race_number)
      values (race_row.discipline, key, btrim(entry_row.paddler_name), btrim(entry_row.club_name), p_number)
      on conflict (discipline, paddler_key) do update
      set paddler_name = excluded.paddler_name, club_name = excluded.club_name, race_number = excluded.race_number;
  end if;
  update public.race_entries set race_number = p_number where id = entry_row.id and race_number is null;
  if not found then raise exception 'This entry is no longer pending'; end if;
end;
$$;

revoke all on function public.save_season_race_numbers(text, jsonb, boolean) from public;
revoke all on function public.assign_pending_race_number(text, integer, boolean) from public;
grant execute on function public.save_season_race_numbers(text, jsonb, boolean) to authenticated;
grant execute on function public.assign_pending_race_number(text, integer, boolean) to authenticated;
