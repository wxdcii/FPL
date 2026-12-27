create table if not exists public.fpl_matchmaking_queue (
  queue_id text primary key,
  name text not null,
  matches integer not null default 0,
  points integer not null default 0,
  status text not null default 'searching' check (status in ('searching', 'matched')),
  room_code text,
  partner_queue_id text,
  queued_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '2 minutes'
);

create index if not exists fpl_matchmaking_queue_search_idx
  on public.fpl_matchmaking_queue(status, queued_at);

create or replace function public.fpl_matchmaking_join(
  p_queue_id text,
  p_name text,
  p_matches integer default 0,
  p_points integer default 0
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_partner public.fpl_matchmaking_queue%rowtype;
  v_self public.fpl_matchmaking_queue%rowtype;
  v_room text;
  v_ids text[];
begin
  perform pg_advisory_xact_lock(hashtext('fpl_matchmaking'));
  delete from public.fpl_matchmaking_queue where expires_at < now();

  select * into v_self from public.fpl_matchmaking_queue where queue_id = p_queue_id;
  if found and v_self.status = 'matched' then
    select * into v_partner from public.fpl_matchmaking_queue where queue_id = v_self.partner_queue_id;
    if found then
      return jsonb_build_object(
        'matched', true,
        'room_code', v_self.room_code,
        'host_id', (select id from unnest(array[p_queue_id, v_self.partner_queue_id]) id order by id limit 1),
        'partner_queue_id', v_partner.queue_id,
        'partner_name', v_partner.name,
        'partner_matches', v_partner.matches,
        'partner_points', v_partner.points
      );
    end if;
  end if;

  insert into public.fpl_matchmaking_queue(queue_id, name, matches, points, status, queued_at, updated_at, expires_at)
  values (p_queue_id, left(p_name, 24), greatest(0, p_matches), greatest(0, p_points), 'searching', now(), now(), now() + interval '2 minutes')
  on conflict (queue_id) do update set
    name = excluded.name,
    matches = excluded.matches,
    points = excluded.points,
    status = 'searching',
    room_code = null,
    partner_queue_id = null,
    queued_at = now(),
    updated_at = now(),
    expires_at = now() + interval '2 minutes';

  select * into v_partner
  from public.fpl_matchmaking_queue
  where status = 'searching' and queue_id <> p_queue_id
  order by queued_at, queue_id
  limit 1
  for update;

  if not found then
    return jsonb_build_object('matched', false, 'queue_count', (select count(*) from public.fpl_matchmaking_queue where status = 'searching'));
  end if;

  v_ids := array(select id from unnest(array[p_queue_id, v_partner.queue_id]) id order by id);
  v_room := upper(substr(md5(v_ids[1] || ':' || v_ids[2]), 1, 6));
  update public.fpl_matchmaking_queue set status = 'matched', room_code = v_room, partner_queue_id = v_partner.queue_id, updated_at = now()
  where queue_id = p_queue_id;
  update public.fpl_matchmaking_queue set status = 'matched', room_code = v_room, partner_queue_id = p_queue_id, updated_at = now()
  where queue_id = v_partner.queue_id;

  return jsonb_build_object(
    'matched', true,
    'room_code', v_room,
    'host_id', v_ids[1],
    'partner_queue_id', v_partner.queue_id,
    'partner_name', v_partner.name,
    'partner_matches', v_partner.matches,
    'partner_points', v_partner.points
  );
end;
$$;

create or replace function public.fpl_matchmaking_cancel(p_queue_id text)
returns void
language sql
security definer
set search_path = ''
as $$
  delete from public.fpl_matchmaking_queue where queue_id = p_queue_id;
$$;

revoke all on table public.fpl_matchmaking_queue from public, anon, authenticated;
revoke all on function public.fpl_matchmaking_join(text,text,integer,integer) from public;
revoke all on function public.fpl_matchmaking_cancel(text) from public;
grant execute on function public.fpl_matchmaking_join(text,text,integer,integer) to anon, authenticated;
grant execute on function public.fpl_matchmaking_cancel(text) to anon, authenticated;
