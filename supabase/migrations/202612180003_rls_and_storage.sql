-- Enable RLS on every application table.
alter table public.profiles enable row level security;
alter table public.user_roles enable row level security;
alter table public.organizations enable row level security;
alter table public.organization_members enable row level security;
alter table public.ngo_documents enable row level security;
alter table public.volunteers enable row level security;
alter table public.categories enable row level security;
alter table public.donations enable row level security;
alter table public.donation_photos enable row level security;
alter table public.collection_requests enable row level security;
alter table public.pickup_records enable row level security;
alter table public.status_history enable row level security;
alter table public.notifications enable row level security;
alter table public.impact_records enable row level security;
alter table public.audit_log enable row level security;

-- Profiles: users read/update their own profile; admins can read/update all.
create policy profiles_select_self_or_admin on public.profiles for select to authenticated
using (id=auth.uid() or public.is_admin());
create policy profiles_update_self on public.profiles for update to authenticated
using (id=auth.uid()) with check (id=auth.uid());
create policy profiles_admin_all on public.profiles for all to authenticated
using (public.is_admin()) with check (public.is_admin());

-- Roles are readable only by the account owner and admins. No client write policies.
create policy roles_select_self_or_admin on public.user_roles for select to authenticated
using (user_id=auth.uid() or public.is_admin());

-- Organization details: public-safe summary is provided by a view later; full rows to members/admins.
create policy organizations_select_members_admin on public.organizations for select to authenticated
using (public.is_org_member(id) or public.is_admin());
create policy organizations_insert_application on public.organizations for insert to authenticated
with check (submitted_by=auth.uid() and verification_status='pending');
create policy organizations_update_member_profile on public.organizations for update to authenticated
using (public.is_org_member(id) and verification_status='pending')
with check (public.is_org_member(id) and verification_status='pending');
create policy organizations_admin_update on public.organizations for update to authenticated
using (public.is_admin()) with check (public.is_admin());

create policy org_members_select_member_admin on public.organization_members for select to authenticated
using (user_id=auth.uid() or public.is_org_member(organization_id) or public.is_admin());
-- Membership writes are performed by trusted application RPCs / administrators only.

create policy ngo_documents_select_org_admin on public.ngo_documents for select to authenticated
using (public.is_org_member(organization_id) or public.is_admin());
create policy ngo_documents_insert_org_member on public.ngo_documents for insert to authenticated
with check (public.is_org_member(organization_id) and uploaded_by=auth.uid());

create policy volunteers_select_authenticated on public.volunteers for select to authenticated
using (true);
create policy volunteers_insert_self on public.volunteers for insert to authenticated
with check (user_id=auth.uid() and public.has_role('volunteer'));
create policy volunteers_update_self on public.volunteers for update to authenticated
using (user_id=auth.uid()) with check (user_id=auth.uid());
create policy volunteers_admin_all on public.volunteers for all to authenticated
using (public.is_admin()) with check (public.is_admin());

create policy categories_select_active on public.categories for select to authenticated
using (is_active or public.is_admin());
create policy categories_admin_manage on public.categories for all to authenticated
using (public.is_admin()) with check (public.is_admin());

-- Verified NGOs and admins can browse active listings. Donors can see their own.
create policy donations_select_browse on public.donations for select to authenticated
using (
  donor_id=auth.uid() or public.is_admin() or
  (status in ('available','requested') and exists(
    select 1 from public.organizations o join public.organization_members om on om.organization_id=o.id
    where om.user_id=auth.uid() and o.verification_status='verified'
  )) or exists(
    select 1 from public.collection_requests r
    where r.donation_id=donations.id and
      (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid())
  )
);
create policy donations_insert_own on public.donations for insert to authenticated
with check (donor_id=auth.uid() and public.has_role('donor'));
create policy donations_update_own on public.donations for update to authenticated
using (donor_id=auth.uid() and status in ('draft','available','requested'))
with check (donor_id=auth.uid());
create policy donations_admin_all on public.donations for all to authenticated
using (public.is_admin()) with check (public.is_admin());

create policy donation_photos_select_related on public.donation_photos for select to authenticated
using (
  public.is_donation_donor(donation_id)
  or public.is_admin()
  or public.is_donation_participant(donation_id)
  or exists(select 1 from public.organizations o join public.organization_members om on om.organization_id=o.id
    join public.donations d on d.id=donation_photos.donation_id
    where om.user_id=auth.uid() and o.verification_status='verified' and d.status in ('available','requested'))
);
create policy donation_photos_insert_donor on public.donation_photos for insert to authenticated
with check (uploaded_by=auth.uid() and exists(select 1 from public.donations d where d.id=donation_id and d.donor_id=auth.uid()));

create policy requests_select_participants_admin on public.collection_requests for select to authenticated
using (public.is_org_member(ngo_id) or public.is_admin()
  or public.is_donation_donor(donation_id)
  or assigned_volunteer_id=auth.uid());
create policy requests_insert_verified_ngo on public.collection_requests for insert to authenticated
with check (requested_by=auth.uid() and status='pending' and assigned_volunteer_id is null
  and public.is_verified_org_member(ngo_id));
-- Workflow RPCs use security definer; no direct client update/delete policies.

create policy pickup_select_participants on public.pickup_records for select to authenticated
using (
  public.is_admin() or exists(select 1 from public.collection_requests r join public.donations d on d.id=r.donation_id
    where r.id=collection_request_id and (d.donor_id=auth.uid() or public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid()))
);
-- No direct insert/update policy: OTP hashes and pickup states are RPC-managed.

create policy status_history_select_related on public.status_history for select to authenticated
using (
  public.is_admin() or
  (entity_type='donation' and exists(select 1 from public.donations d where d.id=entity_id and d.donor_id=auth.uid())) or
  (entity_type='collection_request' and exists(select 1 from public.collection_requests r where r.id=entity_id and
    (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid() or exists(select 1 from public.donations d where d.id=r.donation_id and d.donor_id=auth.uid())))) or
  (entity_type='pickup' and exists(select 1 from public.pickup_records p join public.collection_requests r on r.id=p.collection_request_id
    where p.id=entity_id and (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid())))
);
-- Status history is append-only via triggers; clients cannot insert/update/delete.

create policy notifications_select_own on public.notifications for select to authenticated
using (user_id=auth.uid() or public.is_admin());
create policy notifications_update_own on public.notifications for update to authenticated
using (user_id=auth.uid()) with check (user_id=auth.uid());
-- Inserts are trusted-function-only.

create policy impact_select_participants on public.impact_records for select to authenticated
using (public.is_admin() or public.is_org_member(organization_id)
  or exists(select 1 from public.donations d where d.id=donation_id and d.donor_id=auth.uid()));
create policy impact_insert_verified_collection on public.impact_records for insert to authenticated
with check (recorded_by=auth.uid() and public.is_org_member(organization_id)
  and exists(select 1 from public.collection_requests r where r.id=collection_request_id and r.status='completed' and r.ngo_id=organization_id));
create policy impact_update_org on public.impact_records for update to authenticated
using (public.is_org_member(organization_id) and recorded_by=auth.uid())
with check (public.is_org_member(organization_id) and recorded_by=auth.uid());

create policy audit_log_admin_read on public.audit_log for select to authenticated using (public.is_admin());
-- Audit log is written only by trusted database functions.

-- Public-facing browse projection deliberately excludes exact address and contact information.
create or replace view public.public_donation_listings
with (security_invoker = true) as
select d.id,d.category_id,d.title,d.description,d.details,d.quantity,d.unit,
       d.pickup_area,d.pickup_city,d.collect_by,d.status,d.created_at,
       (select jsonb_agg(jsonb_build_object('id',p.id,'storage_path',p.storage_path))
        from public.donation_photos p where p.donation_id=d.id) as photos
from public.donations d
where d.status in ('available','requested');

-- Storage buckets: private by default.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values
 ('donation-photos','donation-photos',false,5242880,array['image/jpeg','image/png','image/webp']),
 ('ngo-documents','ngo-documents',false,10485760,array['application/pdf','image/jpeg','image/png']),
 ('impact-photos','impact-photos',false,5242880,array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

create policy donation_photo_storage_read on storage.objects for select to authenticated
using (bucket_id='donation-photos' and (
  public.is_admin() or
  exists(select 1 from public.donation_photos p join public.donations d on d.id=p.donation_id
    where p.storage_path=name and (public.is_donation_donor(d.id) or public.is_donation_participant(d.id)
      or (d.status in ('available','requested') and exists(
        select 1 from public.organizations o join public.organization_members om on om.organization_id=o.id
        where om.user_id=auth.uid() and o.verification_status='verified'
      )))
)));
create policy donation_photo_storage_insert on storage.objects for insert to authenticated
with check (bucket_id='donation-photos' and (storage.foldername(name))[1]=auth.uid()::text);
create policy donation_photo_storage_delete on storage.objects for delete to authenticated
using (bucket_id='donation-photos' and (storage.foldername(name))[1]=auth.uid()::text);

create policy ngo_document_storage_read on storage.objects for select to authenticated
using (bucket_id='ngo-documents' and (
  public.is_admin() or exists(select 1 from public.ngo_documents nd
    where nd.storage_path=name and public.is_org_member(nd.organization_id))
));
create policy ngo_document_storage_insert on storage.objects for insert to authenticated
with check (bucket_id='ngo-documents' and (storage.foldername(name))[1]=auth.uid()::text);
create policy ngo_document_storage_delete on storage.objects for delete to authenticated
using (bucket_id='ngo-documents' and (storage.foldername(name))[1]=auth.uid()::text);

create policy impact_photo_storage_read on storage.objects for select to authenticated
using (bucket_id='impact-photos' and (
  public.is_admin() or exists(select 1 from public.impact_records i
    where name = any(i.photo_paths) and (public.is_org_member(i.organization_id)
      or exists(select 1 from public.donations d where d.id=i.donation_id and d.donor_id=auth.uid())))
));
create policy impact_photo_storage_insert on storage.objects for insert to authenticated
with check (bucket_id='impact-photos' and (storage.foldername(name))[1]=auth.uid()::text);
create policy impact_photo_storage_delete on storage.objects for delete to authenticated
using (bucket_id='impact-photos' and (storage.foldername(name))[1]=auth.uid()::text);

-- Realtime: notifications are the only table required for v1 live updates.
alter publication supabase_realtime add table public.notifications;

-- Column-level SELECT grants prevent verified NGO browsing from reading pickup_address.
-- RLS still applies to these permitted columns. Private address is available only through
-- get_approved_collection_contacts() after an approved request.
revoke select on public.donations from anon, authenticated;
grant select (
  id, donor_id, category_id, title, description, details, quantity, unit,
  pickup_area, pickup_city, collect_by, status, published_at, created_at, updated_at
) on public.donations to authenticated;
grant select on public.public_donation_listings to authenticated;
