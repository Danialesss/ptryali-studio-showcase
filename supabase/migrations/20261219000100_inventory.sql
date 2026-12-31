-- Private server-only schema. No rooms, operating days, fees or terms are published by migration.
create schema if not exists extensions;
create extension if not exists btree_gist with schema extensions;
create schema studio;
revoke all on schema studio from public, anon, authenticated, service_role;
alter default privileges in schema studio revoke all on tables from public, anon, authenticated, service_role;

create table studio.rooms (
  id uuid primary key default gen_random_uuid(),
  name text not null check (btrim(name) <> ''),
  active boolean not null default false
);

create table studio.packages (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references studio.rooms,
  name text not null check (btrim(name) <> ''),
  price_sen integer not null check (price_sen > 0),
  active boolean not null default false,
  unique (room_id, id)
);

-- A date must be opened explicitly. Each window resets its own start grid.
create table studio.operating_windows (
  room_id uuid not null references studio.rooms,
  local_day date not null check (isfinite(local_day)),
  opens time not null,
  closes time not null,
  primary key (room_id, local_day, opens),
  check ((opens, closes) in ((time '09:00', time '13:00'),
                             (time '14:30', time '18:00'),
                             (time '20:00', time '23:00')))
);

create table studio.terms_versions (
  id uuid primary key default gen_random_uuid(),
  content text not null check (btrim(content) <> '')
);

-- Empty by default. Install test policy only in a disposable database.
create table studio.policy (
  singleton boolean primary key default true check (singleton),
  terms_id uuid not null references studio.terms_versions,
  hold_seconds integer not null check (hold_seconds > 0),
  fpx_sen integer check (fpx_sen >= 0),
  qr_basis_points integer check (qr_basis_points between 0 and 10000)
);

-- All occupants share ONE exclusion constraint, even blocks with arbitrary starts.
create table studio.inventory (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references studio.rooms,
  state text not null check (state in ('held','confirmed','expired','blocked','released')),
  starts_at timestamptz not null check (isfinite(starts_at)),
  occupied_until timestamptz not null check (isfinite(occupied_until)),
  expires_at timestamptz,
  block_reason text,
  created_at timestamptz not null default clock_timestamp(),
  check (starts_at < occupied_until),
  check (case when state = 'blocked' then block_reason is not null and expires_at is null
              when state = 'released' then true
              else occupied_until = starts_at + interval '40 minutes' and block_reason is null
                   and expires_at is not null and expires_at <= starts_at end),
  unique (room_id, id),
  constraint room_occupancy exclude using gist
    (room_id with =, tstzrange(starts_at, occupied_until, '[)') with &&)
    where (state in ('held', 'confirmed', 'blocked'))
);
create index due_holds on studio.inventory (room_id, expires_at) where state = 'held';

-- One immutable quote per reservation. Customer fields and provider attempts follow in later phases.
create table studio.bookings (
  id uuid primary key,
  request_id uuid not null unique,
  reference uuid not null unique default gen_random_uuid(),
  room_id uuid not null,
  package_id uuid not null,
  room_name text not null,
  package_name text not null,
  terms_id uuid not null references studio.terms_versions,
  accepted_at timestamptz not null,
  method text not null check (method in ('fpx','qr')),
  price_sen integer not null check (price_sen > 0),
  deposit_sen bigint not null check (deposit_sen = (price_sen::bigint * 30 + 50) / 100),
  surcharge_sen bigint not null check (surcharge_sen >= 0),
  online_sen bigint generated always as (deposit_sen + surcharge_sen) stored,
  balance_sen bigint generated always as (price_sen - deposit_sen) stored,
  foreign key (room_id, id) references studio.inventory (room_id, id),
  foreign key (room_id, package_id) references studio.packages (room_id, id)
);

alter table studio.rooms enable row level security;
alter table studio.packages enable row level security;
alter table studio.operating_windows enable row level security;
alter table studio.terms_versions enable row level security;
alter table studio.policy enable row level security;
alter table studio.inventory enable row level security;
alter table studio.bookings enable row level security;
revoke all on all tables in schema studio from public, anon, authenticated, service_role;
