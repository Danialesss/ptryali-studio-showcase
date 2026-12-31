-- Optional configured floor. Existing quotes and disabled channels keep their behavior.
alter table studio.policy add column qr_minimum_sen integer not null default 0 check (qr_minimum_sen>=0);

create or replace function studio.quote(p_price integer,p_method text)
returns table(deposit bigint,surcharge bigint)
language sql stable set search_path='' as $$
  select d,case p_method
    when 'fpx' then fpx_sen::bigint
    when 'qr' then case when qr_basis_points is not null
      then greatest(qr_minimum_sen,(d*qr_basis_points+5000)/10000) end
  end
  from studio.policy cross join lateral (select (p_price::bigint*30+50)/100 as d) q
  where p_price>0
$$;
