create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role = 'admin')
$$;

create or replace function public.has_role(p_role public.app_role)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role = p_role)
$$;

create or replace function public.is_org_member(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.organization_members om where om.organization_id = p_org and om.user_id = auth.uid())
$$;

create or replace function public.is_verified_org_member(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.organization_members om
    join public.organizations o on o.id = om.organization_id
    where om.organization_id = p_org and om.user_id = auth.uid()
      and o.verification_status = 'verified'
  )
$$;


-- Security-definer predicates avoid recursive RLS evaluation when donations and
-- collection_requests refer to one another in their SELECT policies.
create or replace function public.is_donation_donor(p_donation_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.donations d where d.id=p_donation_id and d.donor_id=auth.uid())
$$;

create or replace function public.is_donation_participant(p_donation_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.collection_requests r
    where r.donation_id=p_donation_id
      and (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid()))
$$;

create or replace function public.validate_donation_details(p_category text, p_details jsonb)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare
  d jsonb := coalesce(p_details, '{}'::jsonb);
begin
  if jsonb_typeof(d) <> 'object' then return false; end if;
  if p_category = 'food' then
    return d ?& array['preparation_time','prepared_on','consume_by','food_type','storage_condition','packaging','approximate_servings','allergens_note']
      and nullif(d->>'preparation_time','') is not null
      and nullif(d->>'prepared_on','') is not null
      and nullif(d->>'consume_by','') is not null
      and (d->>'food_type') in ('veg','non_veg')
      and (d->>'approximate_servings') ~ '^[1-9][0-9]*$'
      and nullif(d->>'storage_condition','') is not null
      and nullif(d->>'packaging','') is not null;
  elsif p_category = 'clothing' then
    return d ?& array['type','sizes','condition','clean_confirmed','quantity']
      and (d->>'type') in ('men','women','kids')
      and jsonb_typeof(d->'sizes') = 'array'
      and (d->>'condition') in ('new','good','wearable')
      and (d->>'clean_confirmed') = 'true'
      and (d->>'quantity') ~ '^[1-9][0-9]*$';
  elsif p_category = 'education' then
    return d ?& array['item_type','quantity','condition','age_grade_group']
      and nullif(d->>'item_type','') is not null
      and (d->>'quantity') ~ '^[1-9][0-9]*$'
      and (d->>'condition') in ('new','good','wearable')
      and nullif(d->>'age_grade_group','') is not null;
  elsif p_category = 'essentials' then
    return d ?& array['item_type','quantity','sealed_unused']
      and nullif(d->>'item_type','') is not null
      and (d->>'quantity') ~ '^[1-9][0-9]*$'
      and (d->>'sealed_unused') = 'true'
      and (not (d ? 'expiry_date') or nullif(d->>'expiry_date','') is not null);
  end if;
  -- New categories can be added by defining category_attributes and extending
  -- this validator with a category-specific validator before activation.
  return exists(select 1 from public.categories c where c.id = p_category and c.is_active);
end $$;

create or replace function public.enforce_donation_details()
returns trigger language plpgsql set search_path = public as $$
begin
  if not public.validate_donation_details(new.category_id, new.details) then
    raise exception 'Donation details do not satisfy the category requirements';
  end if;
  if new.status = 'available' and new.published_at is null then new.published_at = now(); end if;
  return new;
end $$;
create trigger donations_validate_details before insert or update of category_id, details, status
on public.donations for each row execute function public.enforce_donation_details();

create or replace function public.write_status_history()
returns trigger language plpgsql security definer set search_path = public as $$
declare old_value text; new_value text; entity text;
begin
  entity := tg_argv[0];
  if tg_op = 'INSERT' then
    new_value := to_jsonb(new)->>'status';
    insert into public.status_history(entity_type, entity_id, old_status, new_status, changed_by)
    values(entity, (to_jsonb(new)->>'id')::uuid, null, new_value, auth.uid());
    return new;
  end if;
  old_value := to_jsonb(old)->>'status';
  new_value := to_jsonb(new)->>'status';
  if old_value is distinct from new_value then
    insert into public.status_history(entity_type, entity_id, old_status, new_status, changed_by)
    values(entity, (to_jsonb(new)->>'id')::uuid, old_value, new_value, auth.uid());
  end if;
  return new;
end $$;
create trigger donation_status_history after insert or update of status on public.donations
for each row execute function public.write_status_history('donation');
create trigger request_status_history after insert or update of status on public.collection_requests
for each row execute function public.write_status_history('collection_request');
create trigger pickup_status_history after insert or update of status on public.pickup_records
for each row execute function public.write_status_history('pickup');

create or replace function public.add_notification(
  p_user uuid, p_kind public.notification_kind, p_title text, p_body text,
  p_entity_type text default null, p_entity_id uuid default null
) returns uuid language plpgsql security definer set search_path = public as $$
declare nid uuid;
begin
  insert into public.notifications(user_id, kind, title, body, entity_type, entity_id)
  values(p_user,p_kind,p_title,p_body,p_entity_type,p_entity_id) returning id into nid;
  return nid;
end $$;

create or replace function public.submit_ngo_application(
  p_name text, p_registration_number text, p_description text, p_email text,
  p_phone text, p_website text, p_address text, p_area text
) returns uuid language plpgsql security definer set search_path = public as $$
declare oid uuid;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  if exists(select 1 from public.profiles where id = auth.uid() and is_suspended) then raise exception 'Account suspended'; end if;
  insert into public.organizations(name,registration_number,description,email,phone,website,address,area,submitted_by)
  values(trim(p_name),p_registration_number,p_description,p_email,p_phone,p_website,p_address,trim(p_area),auth.uid())
  returning id into oid;
  insert into public.organization_members(organization_id,user_id,is_primary) values(oid,auth.uid(),true);
  insert into public.user_roles(user_id,role) values(auth.uid(),'ngo') on conflict do nothing;
  return oid;
end $$;

create or replace function public.admin_review_ngo(
  p_organization_id uuid, p_status public.ngo_verification_status, p_notes text default null
) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  if p_status not in ('verified','rejected','suspended') then raise exception 'Invalid review status'; end if;
  update public.organizations set verification_status=p_status, verification_notes=p_notes,
    reviewed_by=auth.uid(), reviewed_at=now() where id=p_organization_id;
  if not found then raise exception 'Organization not found'; end if;
  insert into public.audit_log(actor_id,action,table_name,record_id,metadata)
  values(auth.uid(),'ngo_verification_'||p_status::text,'organizations',p_organization_id,jsonb_build_object('notes',p_notes));
  perform public.add_notification(
    (select submitted_by from public.organizations where id=p_organization_id),
    'ngo_verification','NGO application update',
    'Your organization application status is now '||p_status::text||'.','organization',p_organization_id
  );
end $$;

create or replace function public.admin_set_user_suspended(p_user_id uuid, p_suspended boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  update public.profiles set is_suspended=p_suspended where id=p_user_id;
  if not found then raise exception 'User not found'; end if;
  insert into public.audit_log(actor_id,action,table_name,metadata)
  values(auth.uid(),case when p_suspended then 'user_suspended' else 'user_unsuspended' end,'profiles',jsonb_build_object('target_user',p_user_id));
end $$;

create or replace function public.admin_grant_role(p_user_id uuid, p_role public.app_role)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Administrator access required'; end if;
  insert into public.user_roles(user_id,role,granted_by) values(p_user_id,p_role,auth.uid()) on conflict do nothing;
  insert into public.audit_log(actor_id,action,table_name,metadata)
  values(auth.uid(),'role_granted','user_roles',jsonb_build_object('target_user',p_user_id,'role',p_role));
end $$;


create or replace function public.publish_donation(p_donation_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare d public.donations%rowtype;
begin
  select * into d from public.donations where id=p_donation_id for update;
  if not found or d.donor_id <> auth.uid() then raise exception 'Donation not found or access denied'; end if;
  if d.status <> 'draft' then raise exception 'Only draft donations can be published'; end if;
  if d.collect_by <= now() then raise exception 'Collection deadline must be in the future'; end if;
  if not public.validate_donation_details(d.category_id,d.details) then raise exception 'Category details are incomplete'; end if;
  update public.donations set status='available',published_at=now() where id=d.id;
end $$;

create or replace function public.create_donation_request(
  p_donation_id uuid, p_ngo_id uuid, p_mode public.collection_mode, p_message text default null
) returns uuid language plpgsql security definer set search_path = public as $$
declare rid uuid; d public.donations%rowtype;
begin
  if auth.uid() is null or not public.is_verified_org_member(p_ngo_id) then raise exception 'Verified NGO membership required'; end if;
  if exists(select 1 from public.profiles where id=auth.uid() and is_suspended) then raise exception 'Account suspended'; end if;
  select * into d from public.donations where id=p_donation_id for update;
  if not found or d.status not in ('available','requested') or d.collect_by <= now() then raise exception 'Donation is not available'; end if;
  insert into public.collection_requests(donation_id,ngo_id,requested_by,collection_mode,volunteer_help_requested,message)
  values(p_donation_id,p_ngo_id,auth.uid(),p_mode,p_mode='volunteer',p_message)
  returning id into rid;
  update public.donations set status='requested' where id=p_donation_id and status='available';
  perform public.add_notification(d.donor_id,'request_received','New donation request','An NGO has requested your donation.','donation',p_donation_id);
  return rid;
end $$;

create or replace function public.approve_collection_request(p_request_id uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare r public.collection_requests%rowtype; d public.donations%rowtype; raw_otp text; collector uuid;
begin
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found then raise exception 'Request not found'; end if;
  if not public.is_org_member(r.ngo_id) then raise exception 'Only the requesting NGO can act on this request'; end if;
  select * into d from public.donations where id=r.donation_id for update;
  if d.donor_id <> auth.uid() then raise exception 'Only the donor can approve'; end if;
  if d.status not in ('available','requested') or d.collect_by <= now() then raise exception 'Donation is no longer available'; end if;
  if r.status <> 'pending' then raise exception 'Request is not pending'; end if;
  if exists(select 1 from public.collection_requests where donation_id=r.donation_id and status='approved') then
    raise exception 'Another request has already been approved';
  end if;
  update public.collection_requests set status='approved' where id=p_request_id;
  update public.donations set status='allocated' where id=d.id;
  raw_otp := lpad((floor(random()*1000000))::int::text,6,'0');
  insert into public.pickup_records(collection_request_id,otp_hash,otp_expires_at)
  values(p_request_id,extensions.crypt(raw_otp,extensions.gen_salt('bf')),least(d.collect_by,now()+interval '48 hours'));
  perform public.add_notification(r.requested_by,'request_approved','Donation request approved','Your donation request has been approved. Coordinate collection in KindLoop.','collection_request',p_request_id);
  perform public.add_notification(d.donor_id,'request_approved','A request was approved','A verified NGO has been allocated your donation.','donation',d.id);
  insert into public.audit_log(actor_id,action,table_name,record_id)
  values(auth.uid(),'collection_request_approved','collection_requests',p_request_id);
  return raw_otp;
end $$;

create or replace function public.reject_collection_request(p_request_id uuid, p_reason text default null)
returns void language plpgsql security definer set search_path = public as $$
declare r public.collection_requests%rowtype; d public.donations%rowtype;
begin
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found then raise exception 'Request not found'; end if;
  select * into d from public.donations where id=r.donation_id for update;
  if d.donor_id <> auth.uid() then raise exception 'Only the donor can reject'; end if;
  if r.status <> 'pending' then raise exception 'Only pending requests can be rejected'; end if;
  update public.collection_requests set status='rejected' where id=p_request_id;
  perform public.add_notification(r.requested_by,'request_rejected','Request not approved',coalesce(p_reason,'The donor selected another arrangement.'),'collection_request',p_request_id);
  if not exists(select 1 from public.collection_requests where donation_id=d.id and status='pending') then
    update public.donations set status='available' where id=d.id and status='requested';
  end if;
end $$;

create or replace function public.withdraw_collection_request(p_request_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r public.collection_requests%rowtype; d public.donations%rowtype;
begin
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found or not public.is_org_member(r.ngo_id) then raise exception 'Request not found or access denied'; end if;
  if r.status not in ('pending','approved') then raise exception 'Request cannot be withdrawn'; end if;
  select * into d from public.donations where id=r.donation_id for update;
  update public.collection_requests set status='withdrawn' where id=p_request_id;
  update public.pickup_records set status='cancelled' where collection_request_id=p_request_id and status='awaiting_verification';
  if r.status='approved' then
    update public.donations set status='available' where id=d.id and status='allocated';
  elsif not exists(select 1 from public.collection_requests where donation_id=d.id and status='pending') then
    update public.donations set status='available' where id=d.id and status='requested';
  end if;
  perform public.add_notification(d.donor_id,'request_withdrawn','NGO withdrew its request','The NGO has withdrawn its collection request.','donation',d.id);
end $$;

create or replace function public.accept_volunteer_request(p_request_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r public.collection_requests%rowtype;
begin
  if not public.has_role('volunteer') then raise exception 'Volunteer role required'; end if;
  if exists(select 1 from public.profiles where id=auth.uid() and is_suspended) then raise exception 'Account suspended'; end if;
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found or r.status <> 'approved' or not r.volunteer_help_requested then raise exception 'Volunteer request is not open'; end if;
  if r.assigned_volunteer_id is not null then raise exception 'A volunteer has already accepted this request'; end if;
  if not exists(select 1 from public.volunteers v where v.user_id=auth.uid() and v.is_available) then raise exception 'Set volunteer availability before accepting'; end if;
  update public.collection_requests set assigned_volunteer_id=auth.uid() where id=p_request_id and assigned_volunteer_id is null;
  if not found then raise exception 'A volunteer has already accepted this request'; end if;
  perform public.add_notification(r.requested_by,'volunteer_assigned','Volunteer assigned','A volunteer has accepted the collection.','collection_request',p_request_id);
end $$;

create or replace function public.verify_pickup_otp(
  p_request_id uuid, p_otp text, p_verified_quantity numeric, p_photo_path text default null
) returns void language plpgsql security definer set search_path = public, extensions as $$
declare p public.pickup_records%rowtype; r public.collection_requests%rowtype; d public.donations%rowtype;
begin
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found or r.status <> 'approved' then raise exception 'Approved request required'; end if;
  if not (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid()) then raise exception 'Collector access required'; end if;
  select * into d from public.donations where id=r.donation_id for update;
  select * into p from public.pickup_records where collection_request_id=p_request_id for update;
  if not found or p.status <> 'awaiting_verification' or p.otp_expires_at < now() then raise exception 'Pickup OTP expired or already used'; end if;
  if p_otp !~ '^[0-9]{6}$' or extensions.crypt(p_otp,p.otp_hash) <> p.otp_hash then raise exception 'Invalid pickup OTP'; end if;
  if p_verified_quantity <= 0 then raise exception 'Verified quantity must be positive'; end if;
  update public.pickup_records set status='verified',verified_by=auth.uid(),verified_quantity=p_verified_quantity,
    verified_at=now(),pickup_photo_path=p_photo_path where id=p.id;
  update public.donations set status='picked_up' where id=d.id;
  perform public.add_notification(d.donor_id,'pickup_verified','Pickup verified','The collection handover has been verified.','donation',d.id);
  perform public.add_notification(r.requested_by,'pickup_verified','Pickup verified','The collection handover has been verified. Confirm receipt when the items arrive.','collection_request',r.id);
end $$;

create or replace function public.confirm_donation_receipt(p_request_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r public.collection_requests%rowtype; d public.donations%rowtype;
begin
  select * into r from public.collection_requests where id=p_request_id for update;
  if not found or not public.is_org_member(r.ngo_id) then raise exception 'NGO membership required'; end if;
  if r.status <> 'approved' then raise exception 'Request is not active'; end if;
  select * into d from public.donations where id=r.donation_id for update;
  if not exists(select 1 from public.pickup_records where collection_request_id=r.id and status='verified') then raise exception 'Pickup must be verified first'; end if;
  update public.pickup_records set status='receipt_confirmed',receipt_confirmed_by=auth.uid(),receipt_confirmed_at=now()
    where collection_request_id=r.id;
  update public.collection_requests set status='completed' where id=r.id;
  update public.donations set status='received' where id=d.id;
  perform public.add_notification(d.donor_id,'receipt_confirmed','Donation received','The NGO confirmed receipt of your donation.','donation',d.id);
end $$;

create or replace function public.record_impact(
  p_request_id uuid, p_beneficiaries integer, p_notes text default '', p_photo_paths text[] default '{}'
) returns uuid language plpgsql security definer set search_path = public as $$
declare r public.collection_requests%rowtype; d public.donations%rowtype; iid uuid;
begin
  select * into r from public.collection_requests where id=p_request_id;
  if not found or not public.is_org_member(r.ngo_id) or r.status <> 'completed' then raise exception 'Completed NGO collection required'; end if;
  select * into d from public.donations where id=r.donation_id;
  insert into public.impact_records(donation_id,collection_request_id,organization_id,recorded_by,beneficiaries_served,notes,photo_paths)
  values(d.id,r.id,r.ngo_id,auth.uid(),p_beneficiaries,coalesce(p_notes,''),coalesce(p_photo_paths,'{}'))
  on conflict (donation_id) do update set beneficiaries_served=excluded.beneficiaries_served,notes=excluded.notes,
    photo_paths=excluded.photo_paths,recorded_by=excluded.recorded_by
  returning id into iid;
  return iid;
end $$;

create or replace function public.cancel_donation(p_donation_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare d public.donations%rowtype; r record;
begin
  select * into d from public.donations where id=p_donation_id for update;
  if not found or (d.donor_id <> auth.uid() and not public.is_admin()) then raise exception 'Donation not found or access denied'; end if;
  if d.status in ('picked_up','received','cancelled','expired') then raise exception 'Donation can no longer be cancelled'; end if;
  for r in select * from public.collection_requests where donation_id=d.id and status in ('pending','approved') for update loop
    update public.collection_requests set status='withdrawn' where id=r.id;
    update public.pickup_records set status='cancelled' where collection_request_id=r.id and status='awaiting_verification';
    perform public.add_notification(r.requested_by,'donation_cancelled','Donation cancelled','The donor cancelled this listing.','donation',d.id);
    if r.assigned_volunteer_id is not null then
      perform public.add_notification(r.assigned_volunteer_id,'donation_cancelled','Collection cancelled','The donation you were assigned to collect was cancelled.','donation',d.id);
    end if;
  end loop;
  update public.donations set status='cancelled' where id=d.id;
  insert into public.audit_log(actor_id,action,table_name,record_id) values(auth.uid(),'donation_cancelled','donations',d.id);
end $$;

create or replace function public.expire_donations()
returns integer language plpgsql security definer set search_path = public as $$
declare r record; changed integer := 0; req record;
begin
  for r in select * from public.donations where status in ('available','requested','allocated') and collect_by <= now() for update skip locked loop
    for req in select * from public.collection_requests where donation_id=r.id and status in ('pending','approved') for update loop
      update public.collection_requests set status='withdrawn' where id=req.id;
      update public.pickup_records set status='cancelled' where collection_request_id=req.id and status='awaiting_verification';
      perform public.add_notification(req.requested_by,'donation_expired','Donation expired','The collection deadline passed.','donation',r.id);
    end loop;
    update public.donations set status='expired' where id=r.id;
    changed := changed + 1;
  end loop;
  return changed;
end $$;

create or replace function public.get_approved_collection_contacts(p_request_id uuid)
returns table(donor_name text, donor_phone text, donor_email text, pickup_address text, ngo_name text, ngo_phone text)
language plpgsql stable security definer set search_path = public as $$
begin
  return query
  select dp.full_name,dp.phone,dp.email,d.pickup_address,o.name,o.phone
  from public.collection_requests r
  join public.donations d on d.id=r.donation_id
  join public.profiles dp on dp.id=d.donor_id
  join public.organizations o on o.id=r.ngo_id
  where r.id=p_request_id and r.status='approved'
    and (public.is_org_member(r.ngo_id) or r.assigned_volunteer_id=auth.uid());
end $$;

create or replace function public.mark_notification_read(p_notification_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.notifications set read_at=now() where id=p_notification_id and user_id=auth.uid();
end $$;

create or replace function public.protect_organization_verification()
returns trigger language plpgsql set search_path = public as $$
begin
  if (new.verification_status is distinct from old.verification_status
      or new.reviewed_by is distinct from old.reviewed_by
      or new.reviewed_at is distinct from old.reviewed_at)
     and not public.is_admin() then
    raise exception 'Only administrators can change NGO verification';
  end if;
  return new;
end $$;
create trigger organizations_protect_verification before update on public.organizations
for each row execute function public.protect_organization_verification();

create or replace function public.protect_user_roles()
returns trigger language plpgsql set search_path = public as $$
begin
  -- Trusted SECURITY DEFINER routines execute as the migration owner.
  if current_user not in ('postgres','supabase_admin','service_role') and not public.is_admin() then
    raise exception 'Roles can only be managed by administrators or trusted signup/application functions';
  end if;
  return coalesce(new,old);
end $$;
create trigger user_roles_protect before insert or update or delete on public.user_roles
for each row execute function public.protect_user_roles();

create or replace function public.prevent_profile_privilege_escalation()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.is_suspended is distinct from old.is_suspended and not public.is_admin() then raise exception 'Only administrators can suspend accounts'; end if;
  return new;
end $$;
create trigger profiles_protect_suspension before update on public.profiles
for each row execute function public.prevent_profile_privilege_escalation();

create or replace function public.protect_collection_request_fields()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op='UPDATE' and current_user not in ('postgres','supabase_admin','service_role') and not public.is_admin() then
    if new.donation_id is distinct from old.donation_id or new.ngo_id is distinct from old.ngo_id
       or new.requested_by is distinct from old.requested_by or new.assigned_volunteer_id is distinct from old.assigned_volunteer_id
       or new.status is distinct from old.status then
      raise exception 'Use the approved KindLoop workflow functions to change request allocation or status';
    end if;
  end if;
  return new;
end $$;
create trigger collection_requests_protect before update on public.collection_requests
for each row execute function public.protect_collection_request_fields();


create or replace function public.protect_donation_status()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.status is distinct from old.status
     and current_user not in ('postgres','supabase_admin','service_role')
     and not public.is_admin() then
    raise exception 'Use KindLoop workflow functions to change donation status';
  end if;
  return new;
end $$;
create trigger donations_protect_status before update of status on public.donations
for each row execute function public.protect_donation_status();

-- Only RPC functions intended for signed-in clients are executable.
revoke all on function public.approve_collection_request(uuid) from public;
revoke all on function public.admin_review_ngo(uuid,public.ngo_verification_status,text) from public;
revoke all on function public.admin_set_user_suspended(uuid,boolean) from public;
revoke all on function public.admin_grant_role(uuid,public.app_role) from public;
grant execute on function public.submit_ngo_application(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.publish_donation(uuid) to authenticated;
grant execute on function public.create_donation_request(uuid,uuid,public.collection_mode,text) to authenticated;
grant execute on function public.approve_collection_request(uuid) to authenticated;
grant execute on function public.reject_collection_request(uuid,text) to authenticated;
grant execute on function public.withdraw_collection_request(uuid) to authenticated;
grant execute on function public.accept_volunteer_request(uuid) to authenticated;
grant execute on function public.verify_pickup_otp(uuid,text,numeric,text) to authenticated;
grant execute on function public.confirm_donation_receipt(uuid) to authenticated;
grant execute on function public.record_impact(uuid,integer,text,text[]) to authenticated;
grant execute on function public.cancel_donation(uuid) to authenticated;
grant execute on function public.get_approved_collection_contacts(uuid) to authenticated;
grant execute on function public.mark_notification_read(uuid) to authenticated;
grant execute on function public.admin_review_ngo(uuid,public.ngo_verification_status,text) to authenticated;
grant execute on function public.admin_set_user_suspended(uuid,boolean) to authenticated;
grant execute on function public.admin_grant_role(uuid,public.app_role) to authenticated;
