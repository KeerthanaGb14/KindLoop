create extension if not exists pgcrypto with schema extensions;

do $$ begin
  create type public.app_role as enum ('donor', 'ngo', 'volunteer', 'admin');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.ngo_verification_status as enum ('pending', 'verified', 'rejected', 'suspended');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.donation_status as enum ('draft', 'available', 'requested', 'allocated', 'picked_up', 'received', 'cancelled', 'expired');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.collection_mode as enum ('self', 'volunteer');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.collection_request_status as enum ('pending', 'approved', 'rejected', 'withdrawn', 'completed');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.pickup_status as enum ('awaiting_verification', 'verified', 'receipt_confirmed', 'cancelled');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.notification_kind as enum ('request_received', 'request_approved', 'request_rejected', 'request_withdrawn', 'volunteer_requested', 'volunteer_assigned', 'pickup_verified', 'receipt_confirmed', 'donation_cancelled', 'donation_expired', 'ngo_verification', 'system');
exception when duplicate_object then null; end $$;

create or replace function public.set_updated_at()
returns trigger language plpgsql set search_path = public as $$
begin new.updated_at = now(); return new; end $$;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  phone text,
  email text,
  avatar_path text,
  home_area text,
  city text not null default 'Chennai',
  is_suspended boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint profiles_phone_length check (phone is null or length(phone) between 7 and 25)
);

create table if not exists public.user_roles (
  user_id uuid not null references auth.users(id) on delete cascade,
  role public.app_role not null,
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (user_id, role)
);

create table if not exists public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  registration_number text,
  description text,
  email text,
  phone text,
  website text,
  address text,
  area text not null,
  city text not null default 'Chennai',
  verification_status public.ngo_verification_status not null default 'pending',
  verification_notes text,
  submitted_by uuid not null references auth.users(id) on delete restrict,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint organizations_name_nonempty check (length(trim(name)) > 1)
);

create table if not exists public.organization_members (
  organization_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  member_title text,
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (organization_id, user_id)
);
create index if not exists organization_members_user_idx on public.organization_members(user_id);

create table if not exists public.ngo_documents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations(id) on delete cascade,
  storage_path text not null unique,
  document_type text not null,
  uploaded_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);

create table if not exists public.volunteers (
  user_id uuid primary key references auth.users(id) on delete cascade,
  is_available boolean not null default false,
  service_areas text[] not null default '{}',
  notes text,
  updated_at timestamptz not null default now()
);

create table if not exists public.categories (
  id text primary key,
  name text not null unique,
  description text not null default '',
  is_active boolean not null default true,
  sort_order integer not null default 0,
  category_attributes jsonb not null default '{}'::jsonb,
  acceptance_rules text[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint categories_id_format check (id ~ '^[a-z][a-z0-9_]{1,40}$'),
  constraint categories_attributes_object check (jsonb_typeof(category_attributes) = 'object')
);

create table if not exists public.donations (
  id uuid primary key default gen_random_uuid(),
  donor_id uuid not null references auth.users(id) on delete restrict,
  category_id text not null references public.categories(id) on update cascade on delete restrict,
  title text not null,
  description text not null default '',
  details jsonb not null default '{}'::jsonb,
  quantity numeric(12,2) not null,
  unit text not null,
  pickup_address text not null,
  pickup_area text not null,
  pickup_city text not null default 'Chennai',
  collect_by timestamptz not null,
  status public.donation_status not null default 'draft',
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint donations_title_nonempty check (length(trim(title)) > 2),
  constraint donations_quantity_positive check (quantity > 0),
  constraint donations_unit_nonempty check (length(trim(unit)) > 0),
  constraint donations_collect_by_future check (collect_by > created_at),
  constraint donations_details_object check (jsonb_typeof(details) = 'object')
);
create index if not exists donations_browse_idx on public.donations(status, category_id, pickup_city, pickup_area, collect_by);
create index if not exists donations_donor_idx on public.donations(donor_id, created_at desc);
create index if not exists donations_deadline_idx on public.donations(collect_by) where status in ('available', 'requested', 'allocated');

create table if not exists public.donation_photos (
  id uuid primary key default gen_random_uuid(),
  donation_id uuid not null references public.donations(id) on delete cascade,
  storage_path text not null unique,
  uploaded_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);
create index if not exists donation_photos_donation_idx on public.donation_photos(donation_id);

create table if not exists public.collection_requests (
  id uuid primary key default gen_random_uuid(),
  donation_id uuid not null references public.donations(id) on delete restrict,
  ngo_id uuid not null references public.organizations(id) on delete restrict,
  requested_by uuid not null references auth.users(id) on delete restrict,
  collection_mode public.collection_mode not null,
  status public.collection_request_status not null default 'pending',
  volunteer_help_requested boolean not null default false,
  assigned_volunteer_id uuid references auth.users(id) on delete set null,
  message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint collection_volunteer_mode_consistency check (
    (collection_mode = 'self' and volunteer_help_requested = false)
    or (collection_mode = 'volunteer' and volunteer_help_requested = true)
  )
);
create index if not exists collection_requests_donation_idx on public.collection_requests(donation_id, status);
create index if not exists collection_requests_ngo_idx on public.collection_requests(ngo_id, created_at desc);
create unique index if not exists one_approved_request_per_donation
  on public.collection_requests(donation_id) where status = 'approved';
create unique index if not exists one_active_volunteer_per_request
  on public.collection_requests(id) where assigned_volunteer_id is not null and status = 'approved';

create table if not exists public.pickup_records (
  id uuid primary key default gen_random_uuid(),
  collection_request_id uuid not null unique references public.collection_requests(id) on delete restrict,
  otp_hash text not null,
  otp_expires_at timestamptz not null,
  status public.pickup_status not null default 'awaiting_verification',
  verified_by uuid references auth.users(id) on delete set null,
  verified_quantity numeric(12,2),
  verified_at timestamptz,
  pickup_photo_path text,
  receipt_confirmed_by uuid references auth.users(id) on delete set null,
  receipt_confirmed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint pickup_verified_quantity_positive check (verified_quantity is null or verified_quantity > 0)
);

create table if not exists public.status_history (
  id bigint generated always as identity primary key,
  entity_type text not null check (entity_type in ('donation', 'collection_request', 'pickup')),
  entity_id uuid not null,
  old_status text,
  new_status text not null,
  changed_by uuid references auth.users(id) on delete set null,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists status_history_entity_idx on public.status_history(entity_type, entity_id, created_at);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind public.notification_kind not null,
  title text not null,
  body text not null,
  entity_type text,
  entity_id uuid,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_unread_idx on public.notifications(user_id, created_at desc) where read_at is null;

create table if not exists public.impact_records (
  id uuid primary key default gen_random_uuid(),
  donation_id uuid not null unique references public.donations(id) on delete restrict,
  collection_request_id uuid not null unique references public.collection_requests(id) on delete restrict,
  organization_id uuid not null references public.organizations(id) on delete restrict,
  recorded_by uuid not null references auth.users(id) on delete restrict,
  beneficiaries_served integer not null default 0 check (beneficiaries_served >= 0),
  notes text not null default '',
  photo_paths text[] not null default '{}',
  created_at timestamptz not null default now()
);

create table if not exists public.audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  table_name text not null,
  record_id uuid,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists audit_log_created_idx on public.audit_log(created_at desc);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public, auth as $$
begin
  insert into public.profiles(id, full_name, email)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), new.email)
  on conflict (id) do nothing;
  insert into public.user_roles(user_id, role) values (new.id, 'donor')
  on conflict do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created_kindloop on auth.users;
create trigger on_auth_user_created_kindloop after insert on auth.users
for each row execute function public.handle_new_user();

create trigger profiles_updated_at before update on public.profiles for each row execute function public.set_updated_at();
create trigger organizations_updated_at before update on public.organizations for each row execute function public.set_updated_at();
create trigger categories_updated_at before update on public.categories for each row execute function public.set_updated_at();
create trigger donations_updated_at before update on public.donations for each row execute function public.set_updated_at();
create trigger collection_requests_updated_at before update on public.collection_requests for each row execute function public.set_updated_at();
create trigger pickup_records_updated_at before update on public.pickup_records for each row execute function public.set_updated_at();
create trigger volunteers_updated_at before update on public.volunteers for each row execute function public.set_updated_at();
