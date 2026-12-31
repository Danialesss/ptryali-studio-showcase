-- Option B. Trusted backend only. The actor MUST come from verified Supabase Auth.
-- Do not assign accounts or infer write permissions from a dashboard role.
create table studio.dashboard_members (
  user_id uuid primary key,
  access_level text not null check (access_level in ('owner','staff')),
  active boolean not null default false
);
alter table studio.dashboard_members enable row level security;
revoke all on studio.dashboard_members from public,anon,authenticated,service_role;

create function studio.dashboard_day(p_actor uuid,p_day date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  level_name text;
  sessions jsonb;
begin
  select access_level into level_name from studio.dashboard_members
    where user_id=p_actor and active for share;
  if not found then raise exception 'Access denied' using errcode='42501'; end if;
  if p_day is null then raise exception 'Missing day' using errcode='22023'; end if;

  select coalesce(jsonb_agg(
    jsonb_build_object('reference',b.reference,'room',b.room_name,
      'start',to_char(i.starts_at at time zone 'Asia/Kuala_Lumpur','HH24:MI'),
      'name',g.full_name,'pax',g.pax)
    || case when level_name='owner' then jsonb_build_object(
      'priceSen',b.price_sen,'depositSen',b.deposit_sen,'quotedBalanceSen',b.balance_sen)
      else '{}'::jsonb end order by i.starts_at,b.room_name),'[]'::jsonb)
  into sessions
  from studio.inventory i join studio.bookings b using(id)
    join studio.guest_details g on g.booking_id=b.id
  where i.state='confirmed'
    and i.starts_at >= (p_day::timestamp at time zone 'Asia/Kuala_Lumpur')
    and i.starts_at < ((p_day+1)::timestamp at time zone 'Asia/Kuala_Lumpur');
  return jsonb_build_object('role',level_name,'sessions',sessions);
end $$;
revoke execute on function studio.dashboard_day(uuid,date) from public,anon,authenticated;
grant execute on function studio.dashboard_day(uuid,date) to service_role;
