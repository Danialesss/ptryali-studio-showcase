alter table studio.sandbox_bills
  add column reconcile_after timestamptz,
  add column reconcile_token uuid,
  add column final_failures smallint not null default 0 check (final_failures between 0 and 3),
  add column review_reason text check (review_reason in ('lookup-failed','provider-pending'));

update studio.sandbox_bills s set reconcile_after=greatest(s.requested_at+interval '1 minute',statement_timestamp())
where s.bill_code is not null and not exists(select from studio.sandbox_transactions t where t.booking_id=s.booking_id);

create index sandbox_reconcile_due on studio.sandbox_bills(reconcile_after,booking_id)
  where reconcile_after is not null;

create or replace function studio.sandbox_attach_bill(p_order uuid,p_bill text) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if p_bill is null then return false; end if;
  update studio.sandbox_bills s set bill_code=p_bill,
    reconcile_after=case when s.bill_code is null then clock_timestamp()+interval '1 minute' else s.reconcile_after end
  from studio.bookings b
  where b.reference=p_order and b.id=s.booking_id and (s.bill_code is null or s.bill_code=p_bill);
  return found;
end $$;

-- Acquire a short lease before network I/O. If a worker stops, another can retry the same bill.
create function studio.sandbox_claim_reconciliation() returns jsonb
language sql security definer set search_path='' as $$
  with due as (
    select s.booking_id from studio.sandbox_bills s where s.reconcile_after<=statement_timestamp()
      and s.bill_code is not null
      and not exists(select from studio.sandbox_transactions t where t.booking_id=s.booking_id)
    order by s.reconcile_after,s.booking_id limit 5 for update of s skip locked
  ), leased as (
    update studio.sandbox_bills s set reconcile_after=statement_timestamp()+interval '45 seconds',
      reconcile_token=gen_random_uuid()
    from due,studio.bookings b where s.booking_id=due.booking_id and b.id=s.booking_id
    returning jsonb_build_object('order',b.reference,'bill',s.bill_code,'token',s.reconcile_token) as item
  ) select coalesce(jsonb_agg(item),'[]'::jsonb) from leased
$$;

create function studio.sandbox_finish_reconciliation(p_token uuid,p_result text) returns void
language plpgsql security definer set search_path='' as $$
declare
  bill studio.sandbox_bills%rowtype;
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
  select * into bill from studio.sandbox_bills where reconcile_token=p_token for update;
  if not found then return; end if;
  select expires_at into strict expiry from studio.inventory where id=bill.booking_id;
  final_check:=expiry+interval '15 minutes';
  recorded:=exists(select from studio.sandbox_transactions t where t.booking_id=bill.booking_id);
  failures:=case when not recorded and checked_at>=final_check and p_result='failed' then bill.final_failures+1 else 0 end;
  reason:=case when failures=3 then 'lookup-failed'
    when not recorded and checked_at>=final_check and p_result='pending' then 'provider-pending' end;
  next_check:=case
    when recorded then null
    when checked_at<expiry then least(checked_at+interval '1 minute',expiry)
    when checked_at<final_check then final_check
    when failures between 1 and 2 then checked_at+interval '5 minutes'
    else null end;
  update studio.sandbox_bills set reconcile_token=null,reconcile_after=next_check,
    final_failures=failures,review_reason=reason where booking_id=bill.booking_id;
end $$;

create unique index sandbox_reconcile_token on studio.sandbox_bills(reconcile_token)
  where reconcile_token is not null;

create function studio.sandbox_stop_checks() returns trigger
language plpgsql set search_path='' as $$
begin
  update studio.sandbox_bills set reconcile_after=null,reconcile_token=null,final_failures=0,review_reason=null
    where booking_id=new.booking_id and (reconcile_after is not null or review_reason is not null);
  return new;
end $$;
revoke execute on function studio.sandbox_stop_checks() from public,anon,authenticated,service_role;
create trigger sandbox_payment_recorded after insert on studio.sandbox_transactions
  for each row execute function studio.sandbox_stop_checks();

create function public.studio_owner_sandbox_review(p_page integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare review jsonb;
begin
  perform studio.require_reschedule_owner();
  if p_page is null or p_page not between 0 and 10000 then
    raise exception 'Invalid review page' using errcode='22023';
  end if;
  with issues as (
    select s.booking_id,t.invoice,t.amount_sen,t.currency,t.channel,t.outcome as reason,t.verified_at as noted_at
    from studio.sandbox_transactions t join studio.sandbox_bills s using(booking_id)
    where t.outcome<>'confirmed'
    union all
    select s.booking_id,null,null,null,null,coalesce(s.review_reason,'unlinked-bill'),s.requested_at
    from studio.sandbox_bills s
    where (s.review_reason is not null or (s.bill_code is null and s.requested_at<=statement_timestamp()-interval '2 minutes'))
      and not exists(select from studio.sandbox_transactions t where t.booking_id=s.booking_id)
  ), page as (
    select issues.*,b.reference,b.room_name,b.online_sen,s.bill_code,i.starts_at
    from issues join studio.bookings b on b.id=issues.booking_id
    join studio.sandbox_bills s on s.booking_id=b.id join studio.inventory i on i.id=b.id
    order by noted_at desc,booking_id,invoice limit 25 offset p_page*25
  ) select jsonb_build_object('total',(select count(*) from issues),
    'items',coalesce(jsonb_agg(jsonb_build_object('reference',reference,'room',room_name,'startsAt',starts_at,
      'expectedSen',online_sen,'amountSen',amount_sen,'currency',currency,'channel',channel,'reason',reason,
      'bill',bill_code,'invoice',invoice) order by noted_at desc,booking_id,invoice),'[]'::jsonb))
  into review from page;
  return review;
end $$;

revoke execute on function studio.sandbox_claim_reconciliation(),studio.sandbox_finish_reconciliation(uuid,text),
  public.studio_owner_sandbox_review(integer) from public,anon,authenticated,service_role;
grant execute on function studio.sandbox_claim_reconciliation(),studio.sandbox_finish_reconciliation(uuid,text) to service_role;
grant execute on function public.studio_owner_sandbox_review(integer) to authenticated;
