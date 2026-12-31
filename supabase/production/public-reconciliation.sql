alter table studio.public_bills
  add column reconcile_after timestamptz,
  add column reconcile_token uuid,
  add column final_failures smallint not null default 0 check (final_failures between 0 and 3),
  add column review_reason text check (review_reason in ('lookup-failed','provider-pending'));

create index public_reconcile_due on studio.public_bills(reconcile_after,booking_id)
  where reconcile_after is not null;

create or replace function studio.public_attach_bill(p_order uuid,p_bill text) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if p_bill is null then return false; end if;
  update studio.public_bills s set bill_code=p_bill,
    reconcile_after=case when s.bill_code is null then clock_timestamp()+interval '1 minute' else s.reconcile_after end
  from studio.bookings b
  where b.reference=p_order and b.id=s.booking_id and (s.bill_code is null or s.bill_code=p_bill);
  return found;
end $$;

-- Acquire a short lease before network I/O. If a worker stops, another can retry the same bill.
create function studio.public_claim_reconciliation() returns jsonb
language sql security definer set search_path='' as $$
  with due as (
    select s.booking_id from studio.public_bills s where s.reconcile_after<=statement_timestamp()
      and s.bill_code is not null
      and not exists(select from studio.public_transactions t where t.booking_id=s.booking_id)
    order by s.reconcile_after,s.booking_id limit 5 for update of s skip locked
  ), leased as (
    update studio.public_bills s set reconcile_after=statement_timestamp()+interval '45 seconds',
      reconcile_token=gen_random_uuid()
    from due,studio.bookings b where s.booking_id=due.booking_id and b.id=s.booking_id
    returning jsonb_build_object('order',b.reference,'bill',s.bill_code,'token',s.reconcile_token) as item
  ) select coalesce(jsonb_agg(item),'[]'::jsonb) from leased
$$;

create function studio.public_finish_reconciliation(p_token uuid,p_result text) returns void
language plpgsql security definer set search_path='' as $$
declare
  bill studio.public_bills%rowtype;
  expiry timestamptz;
  checked_at timestamptz := clock_timestamp();
  final_check timestamptz;
  recorded boolean;
  failures smallint;
  reason text;
  next_check timestamptz;
begin
  if p_result is null or p_result not in ('clear','pending','failed') then
    raise exception 'Invalid payment lookup result' using errcode='22023';
  end if;
  select * into bill from studio.public_bills where reconcile_token=p_token for update;
  if not found then return; end if;
  select expires_at into strict expiry from studio.inventory where id=bill.booking_id;
  final_check:=expiry+interval '15 minutes';
  recorded:=exists(select from studio.public_transactions t where t.booking_id=bill.booking_id);
  failures:=case when not recorded and checked_at>=final_check and p_result='failed' then bill.final_failures+1 else 0 end;
  reason:=case when failures=3 then 'lookup-failed'
    when not recorded and checked_at>=final_check and p_result='pending' then 'provider-pending' end;
  next_check:=case
    when recorded then null
    when checked_at<expiry then least(checked_at+interval '1 minute',expiry)
    when checked_at<final_check then final_check
    when failures between 1 and 2 then checked_at+interval '5 minutes'
    else null end;
  update studio.public_bills set reconcile_token=null,reconcile_after=next_check,
    final_failures=failures,review_reason=reason where booking_id=bill.booking_id;
end $$;

create unique index public_reconcile_token on studio.public_bills(reconcile_token)
  where reconcile_token is not null;

create function studio.public_stop_checks() returns trigger
language plpgsql set search_path='' as $$
begin
  update studio.public_bills set reconcile_after=null,reconcile_token=null,final_failures=0,review_reason=null
    where booking_id=new.booking_id and (reconcile_after is not null or review_reason is not null);
  return new;
end $$;
revoke execute on function studio.public_stop_checks() from public,anon,authenticated,service_role;
create trigger public_payment_recorded after insert on studio.public_transactions
  for each row execute function studio.public_stop_checks();
