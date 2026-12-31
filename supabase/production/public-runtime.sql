-- Apply after the customer payment, reconciliation and mail files.
create table studio.public_checkout_config (
  singleton boolean primary key default true check(singleton),
  checkout_hash bytea check(octet_length(checkout_hash)=32),
  mail_hash bytea check(octet_length(mail_hash)=32),
  accepting boolean not null default false,
  constraint separate_checkout_credentials check (checkout_hash is distinct from mail_hash or checkout_hash is null)
);
insert into studio.public_checkout_config default values;

create table studio.public_customer_holds (
  booking_id uuid primary key references studio.bookings,
  allow_fpx_alternative boolean not null default false
);
alter table studio.public_checkout_config enable row level security;
alter table studio.public_customer_holds enable row level security;
revoke all on studio.public_checkout_config,studio.public_customer_holds from public,anon,authenticated,service_role;
revoke execute on function studio.public_claim_reconciliation(),studio.public_finish_reconciliation(uuid,text)
  from public,anon,authenticated,service_role;

create function public.studio_checkout_gateway(p_token text,p_action text,p_values jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  cfg studio.public_checkout_config%rowtype;
  active boolean;
  request_key uuid;
  method text;
  quoted jsonb;
  allow_fpx boolean;
  existing_hold boolean:=false;
begin
  if p_token is null or p_token !~ '^[a-f0-9]{64}$' then raise insufficient_privilege; end if;
  select * into cfg from studio.public_checkout_config
    where singleton and checkout_hash=sha256(convert_to(p_token,'UTF8')) for share;
  if not found then raise insufficient_privilege; end if;
  active:=cfg.accepting and exists (select from studio.policy p where
    clock_timestamp()>=((p.booking_opens + time '08:00') at time zone 'Asia/Kuala_Lumpur'));
  if p_action in ('status','emailProgress','claim','lookup') and p_values->>0 is not null then
    request_key:=(p_values->>0)::uuid;
    if not exists(select from studio.public_customer_holds h join studio.bookings b on b.id=h.booking_id
      where b.request_id=request_key) then return null; end if;
  end if;

  case p_action
    when 'catalog' then
      return (select coalesce(jsonb_agg(c.room || jsonb_build_object('checkoutEnabled',active
        and (c.room#>>'{fees,fpxSen}' is not null or c.room#>>'{fees,qrBasisPoints}' is not null))),'[]'::jsonb)
        from studio.catalog() as c(room));
    when 'quote','hold' then
      method:=p_values->>'method';
      if jsonb_typeof(p_values->'nonInfants') is distinct from 'number'
        or jsonb_typeof(p_values->'infants') is distinct from 'number'
        or coalesce(method,'') not in ('fpx','qr') then raise invalid_parameter_value; end if;
      if p_action='hold' then
        if not active then raise insufficient_privilege; end if;
        request_key:=(p_values->>'key')::uuid;
        if request_key is null then raise invalid_parameter_value; end if;
        -- Use the same lock order as create_package_hold.
        perform pg_advisory_xact_lock(hashtextextended(request_key::text,0));
        select exists(select from studio.public_customer_holds h join studio.bookings b on b.id=h.booking_id
          where b.request_id=request_key) into existing_hold;
        if not existing_hold and exists(select from studio.bookings where request_id=request_key)
          then raise insufficient_privilege; end if;
        if not existing_hold and method='qr' then perform from studio.policy for share; end if;
      end if;
      if p_action='quote' or (method='qr' and not existing_hold) then
        quoted:=studio.package_quote((p_values->>'room')::uuid,p_values->>'packageCode',
          (p_values->>'rateVersion')::uuid,(p_values->>'ruleVersion')::uuid,
          (p_values->>'nonInfants')::integer,(p_values->>'infants')::integer,method);
        if method='qr' and quoted is not null then
          select surcharge=(quoted->>'feeSen')::bigint into allow_fpx
            from studio.quote((quoted->>'totalSen')::integer,'fpx');
          if allow_fpx is distinct from true then
            raise exception 'DuitNow QR unavailable for this quote' using errcode='P0413';
          end if;
        end if;
        if p_action='quote' then return quoted; end if;
      end if;
      if p_values->'accepted' is distinct from 'true'::jsonb
        or jsonb_typeof(p_values->'total') is distinct from 'number'
        or jsonb_typeof(p_values->'fee') is distinct from 'number'
        or coalesce(p_values->>'email','') ~* '@example\.invalid$' then raise invalid_parameter_value; end if;
      perform studio.create_package_hold(request_key,(p_values->>'room')::uuid,p_values->>'packageCode',
        (p_values->>'rateVersion')::uuid,(p_values->>'ruleVersion')::uuid,
        ((p_values->>'date')||'T'||(p_values->>'time')||':00+08:00')::timestamptz,
        (p_values->>'terms')::uuid,true,method,(p_values->>'total')::integer,(p_values->>'fee')::integer,
        (p_values->>'nonInfants')::integer,(p_values->>'infants')::integer,
        p_values->>'name',p_values->>'phone',p_values->>'email',p_values->>'notes');
      insert into studio.public_customer_holds(booking_id,allow_fpx_alternative)
        select b.id,allow_fpx is true from studio.bookings b where b.request_id=request_key on conflict do nothing;
      return studio.hold_status(request_key);
    when 'status' then return studio.public_payment_status(request_key);
    when 'emailProgress' then return studio.public_confirmation_status(request_key);
    when 'claim' then
      if not active then return null; end if;
      if not exists(select from studio.bookings b cross join studio.policy p where b.request_id=request_key and
        ((b.method='qr' and p.qr_basis_points is not null) or (b.method='fpx' and p.fpx_sen is not null)))
        then return null; end if;
      select h.allow_fpx_alternative into allow_fpx from studio.public_customer_holds h
        join studio.bookings b on b.id=h.booking_id where b.request_id=request_key;
      return studio.public_claim_bill(request_key,allow_fpx);
    when 'attach' then return to_jsonb(studio.public_attach_bill((p_values->>0)::uuid,p_values->>1));
    when 'lookup' then return studio.public_payment_lookup(request_key,(p_values->>1)::uuid,p_values->>2);
    when 'record' then perform studio.public_record_payment((p_values->>0)::uuid,p_values->>1,(p_values->>2)::jsonb);
    when 'claimReconciliation' then return studio.public_claim_reconciliation();
    when 'finishReconciliation' then perform studio.public_finish_reconciliation((p_values->>0)::uuid,p_values->>1);
    else raise invalid_parameter_value;
  end case;
  return null;
end $$;
revoke all on function public.studio_checkout_gateway(text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.studio_checkout_gateway(text,text,jsonb) to anon;

create function public.studio_checkout_mail_gateway(p_token text,p_action text,p_values jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  recipient text;
  claim_id uuid;
begin
  if p_token is null or p_token !~ '^[a-f0-9]{64}$' or not exists (
    select from studio.public_checkout_config
    where singleton and mail_hash=sha256(convert_to(p_token,'UTF8'))) then raise insufficient_privilege; end if;
  case p_action
    when 'claim' then
      perform studio.public_schedule_summary(time '09:00');
      return studio.public_claim_gmail(100,(p_values->>0)::integer);
    when 'begin' then
      claim_id:=(p_values->>0)::uuid;
      select case when j.summary_day is not null then 'studio@example.invalid' else g.email end into recipient
      from studio.public_confirmation_jobs j left join studio.guest_details g on g.booking_id=j.booking_id
      where j.claim=claim_id;
      if recipient is null or p_values#>>'{2,to}' is distinct from recipient
        or jsonb_typeof(p_values#>'{2,subject}') is distinct from 'string'
        or jsonb_typeof(p_values#>'{2,body}') is distinct from 'string' then return null; end if;
      return studio.public_begin_gmail(claim_id,(p_values->>1)::integer,p_values->2);
    when 'finish' then
      if jsonb_typeof(p_values->1) is distinct from 'boolean' then raise invalid_parameter_value; end if;
      return to_jsonb(studio.public_finish_gmail((p_values->>0)::uuid,(p_values->>1)::boolean));
    else raise invalid_parameter_value;
  end case;
end $$;
revoke all on function public.studio_checkout_mail_gateway(text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.studio_checkout_mail_gateway(text,text,jsonb) to anon;

-- Review metadata only. The provider's records and customer details remain private.
create function public.studio_owner_checkout_review(p_page integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare review jsonb;
begin
  perform studio.require_reschedule_owner();
  if p_page is null or p_page not between 0 and 10000 then
    raise exception 'Invalid review page' using errcode='22023';
  end if;
  with issues as (
    select s.booking_id,t.invoice,t.amount_sen,t.currency,t.channel,t.outcome as reason,t.verified_at as noted_at
    from studio.public_transactions t join studio.public_bills s using(booking_id)
    where t.outcome<>'confirmed'
    union all
    select s.booking_id,null,null,null,null,coalesce(s.review_reason,'unlinked-bill'),s.requested_at
    from studio.public_bills s
    where (s.review_reason is not null or (s.bill_code is null and s.requested_at<=statement_timestamp()-interval '2 minutes'))
      and not exists(select from studio.public_transactions t where t.booking_id=s.booking_id)
  ), page as (
    select issues.*,b.reference,b.room_name,b.online_sen,s.bill_code,i.starts_at
    from issues join studio.bookings b on b.id=issues.booking_id
    join studio.public_bills s on s.booking_id=b.id join studio.inventory i on i.id=b.id
    order by noted_at desc,booking_id,invoice limit 25 offset p_page*25
  ) select jsonb_build_object('total',(select count(*) from issues),
    'items',coalesce(jsonb_agg(jsonb_build_object('reference',reference,'room',room_name,'startsAt',starts_at,
      'expectedSen',online_sen,'amountSen',amount_sen,'currency',currency,'channel',channel,'reason',reason,
      'bill',bill_code,'invoice',invoice) order by noted_at desc,booking_id,invoice),'[]'::jsonb))
  into review from page;
  return review;
end $$;
revoke all on function public.studio_owner_checkout_review(integer) from public,anon,authenticated,service_role;
grant execute on function public.studio_owner_checkout_review(integer) to authenticated;
notify pgrst, 'reload schema';
