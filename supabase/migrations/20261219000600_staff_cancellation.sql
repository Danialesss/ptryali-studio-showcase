-- No grants are provisioned by default. The future authenticated server must
-- derive the actor from its verified session, never from request data.
create table studio.cancellation_staff (
  user_id uuid primary key,
  active boolean not null default false
);
create table studio.customer_cancellations (
  booking_id uuid primary key references studio.bookings,
  cancelled_by uuid not null references studio.cancellation_staff,
  channel text not null check (channel in ('email','phone','text')),
  cancelled_at timestamptz not null default clock_timestamp()
);
alter table studio.cancellation_staff enable row level security;
alter table studio.customer_cancellations enable row level security;
revoke all on studio.cancellation_staff, studio.customer_cancellations
  from public,anon,authenticated,service_role;

-- Ordinary customer requests only. No payment mutations or refund instructions.
-- Returns true only on the first successful cancellation.
create function studio.cancel_customer_booking(p_reference uuid, p_actor uuid, p_channel text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  target uuid;
  room uuid;
  current_state text;
begin
  perform from studio.cancellation_staff where user_id=p_actor and active for share;
  if not found then
    raise exception 'staff permission required' using errcode='42501';
  end if;
  if p_channel is null or p_channel not in ('email','phone','text') then
    raise exception 'invalid contact channel' using errcode='22023';
  end if;
  select id,room_id into target,room from studio.bookings where reference=p_reference;
  if not found then raise exception 'booking not found' using errcode='22023'; end if;
  -- Match the lock order of holds and closures. Never release by room/time alone.
  perform from studio.rooms where id=room for update;
  select state into current_state from studio.inventory where id=target and room_id=room for update;
  if exists(select from studio.customer_cancellations where booking_id=target) then
    return false;
  end if;
  if current_state is distinct from 'confirmed' then
    raise exception 'booking requires separate review' using errcode='22023';
  end if;
  insert into studio.customer_cancellations(booking_id,cancelled_by,channel)
    values(target,p_actor,p_channel);
  update studio.inventory set state='released' where id=target;
  return true;
end
$$;
revoke execute on function studio.cancel_customer_booking(uuid,uuid,text) from public,anon,authenticated;
grant execute on function studio.cancel_customer_booking(uuid,uuid,text) to service_role;
