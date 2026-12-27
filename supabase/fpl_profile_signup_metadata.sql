create or replace function public.fpl_create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  profile_name text;
  profile_username text;
begin
  profile_name := left(coalesce(
    nullif(btrim(new.raw_user_meta_data ->> 'display_name'), ''),
    nullif(split_part(coalesce(new.email, ''), '@', 1), ''),
    'Manager'
  ), 30);
  profile_username := lower(regexp_replace(coalesce(
    nullif(btrim(new.raw_user_meta_data ->> 'username'), ''),
    'manager-' || substring(replace(new.id::text, '-', '') from 1 for 8)
  ), '[^a-zA-Z0-9_.]+', '', 'g'));

  insert into public.fpl_profiles (id, username, display_name)
  values (new.id, profile_username, profile_name)
  on conflict (id) do update set
    username = case when public.fpl_profiles.username like 'manager-%'
      then excluded.username else public.fpl_profiles.username end,
    display_name = excluded.display_name,
    updated_at = now();

  return new;
end;
$$;

drop trigger if exists fpl_create_profile_after_signup on auth.users;
create trigger fpl_create_profile_after_signup
  after insert on auth.users
  for each row execute function public.fpl_create_profile_for_new_user();
