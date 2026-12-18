-- Run after `supabase db reset` and creating the demo Auth users described in seed.sql.
-- Requires the pgTAP extension available in Supabase local development.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;
select plan(6);

select ok(
  not has_column_privilege('authenticated','public.donations','pickup_address','select'),
  'authenticated users cannot select exact pickup addresses from donations'
);

-- Use the NGO account for the following RLS checks.
select set_config('request.jwt.claim.sub',
  coalesce((select id::text from auth.users where email='ngo.demo@kindloop.local' limit 1),'00000000-0000-0000-0000-000000000000'), true);
set local role authenticated;

select throws_ok(
  $$ insert into public.user_roles(user_id,role)
     values (auth.uid(),'admin') $$,
  '42501',
  null,
  'users cannot assign themselves the admin role'
);

select lives_ok(
  $$ update public.organizations set verification_status='suspended'
     where name='Chennai Community Care' $$,
  'non-admin organization update is blocked by RLS'
);
select is(
  (select verification_status::text from public.organizations where name='Chennai Community Care'),
  'verified',
  'an NGO member cannot change its own verification status'
);

select lives_ok(
  $$ update public.donations set title='Unauthorized NGO edit'
     where title='Fresh vegetarian lunch packs' $$,
  'NGO update against a donor-owned donation is blocked by RLS'
);
select is(
  (select title from public.donations where title='Fresh vegetarian lunch packs' limit 1),
  'Fresh vegetarian lunch packs',
  'an NGO cannot modify a donor-owned donation'
);

reset role;
select * from finish();
rollback;
