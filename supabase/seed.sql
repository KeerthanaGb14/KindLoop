-- Demo seed: create Auth users first in Supabase Studio or with the Auth API.
-- Set these user metadata/email values in local development:
-- donor.demo@kindloop.local, ngo.demo@kindloop.local, volunteer1.demo@kindloop.local,
-- volunteer2.demo@kindloop.local, admin.demo@kindloop.local
-- This script intentionally does not create or hard-code passwords.

do $$
declare
  donor_id uuid;
  ngo_user_id uuid;
  volunteer_one uuid;
  volunteer_two uuid;
  admin_id uuid;
  org_id uuid;
begin
  select id into donor_id from auth.users where email='donor.demo@kindloop.local' limit 1;
  select id into ngo_user_id from auth.users where email='ngo.demo@kindloop.local' limit 1;
  select id into volunteer_one from auth.users where email='volunteer1.demo@kindloop.local' limit 1;
  select id into volunteer_two from auth.users where email='volunteer2.demo@kindloop.local' limit 1;
  select id into admin_id from auth.users where email='admin.demo@kindloop.local' limit 1;

  insert into public.categories(id,name,description,sort_order,category_attributes,acceptance_rules) values
  ('food','Food','Prepared food and packaged food donations',1,
   '{"required":["preparation_time","prepared_on","consume_by","food_type","storage_condition","packaging","approximate_servings","allergens_note"]}',
   array['Donor confirms food information is accurate.','Donor confirms packaging and storage details.','KindLoop does not certify food safety.']),
  ('clothing','Clothing','Clean, usable clothing',2,
   '{"required":["type","sizes","condition","clean_confirmed","quantity"]}',
   array['Donor confirms items are clean and suitable for reuse.','No heavily damaged or unsafe items.']),
  ('education','Education supplies','Books, notebooks, stationery and school kits',3,
   '{"required":["item_type","quantity","condition","age_grade_group"]}',
   array['Donor confirms supplies are usable and appropriate for the stated age/grade.']),
  ('essentials','Essential supplies','Hygiene kits and daily necessities',4,
   '{"required":["item_type","quantity","sealed_unused","expiry_date"]}',
   array['Donor confirms applicable products are sealed and unused.','Expired products must not be listed.'])
  on conflict (id) do update set name=excluded.name,description=excluded.description,
    category_attributes=excluded.category_attributes,acceptance_rules=excluded.acceptance_rules;

  if donor_id is not null then
    update public.profiles set full_name='KindLoop Demo Donor',phone='+91 90000 10001',home_area='Adyar',city='Chennai' where id=donor_id;
    insert into public.user_roles(user_id,role) values(donor_id,'donor') on conflict do nothing;
  end if;

  if ngo_user_id is not null then
    update public.profiles set full_name='KindLoop NGO Coordinator',phone='+91 90000 10002',home_area='T. Nagar',city='Chennai' where id=ngo_user_id;
    insert into public.user_roles(user_id,role) values(ngo_user_id,'ngo') on conflict do nothing;
    insert into public.organizations(name,registration_number,description,email,phone,address,area,city,verification_status,submitted_by,reviewed_by,reviewed_at)
    values('Chennai Community Care','DEMO-NGO-001','Demo verified NGO for local KindLoop testing',
      'ngo.demo@kindloop.local','+91 90000 10002','T. Nagar, Chennai','T. Nagar','Chennai','verified',
      ngo_user_id,admin_id,now())
    on conflict do nothing;
    select id into org_id from public.organizations where name='Chennai Community Care' limit 1;
    if org_id is not null then
      insert into public.organization_members(organization_id,user_id,is_primary) values(org_id,ngo_user_id,true) on conflict do nothing;
    end if;
  end if;

  if volunteer_one is not null then
    update public.profiles set full_name='Demo Volunteer One',phone='+91 90000 10003',home_area='Adyar',city='Chennai' where id=volunteer_one;
    insert into public.user_roles(user_id,role) values(volunteer_one,'volunteer') on conflict do nothing;
    insert into public.volunteers(user_id,is_available,service_areas) values(volunteer_one,true,array['Adyar','Besant Nagar','Guindy']) on conflict do nothing;
  end if;
  if volunteer_two is not null then
    update public.profiles set full_name='Demo Volunteer Two',phone='+91 90000 10004',home_area='Velachery',city='Chennai' where id=volunteer_two;
    insert into public.user_roles(user_id,role) values(volunteer_two,'volunteer') on conflict do nothing;
    insert into public.volunteers(user_id,is_available,service_areas) values(volunteer_two,true,array['Velachery','Taramani','Guindy']) on conflict do nothing;
  end if;
  if admin_id is not null then
    insert into public.user_roles(user_id,role) values(admin_id,'admin') on conflict do nothing;
  end if;

  if donor_id is not null then
    insert into public.donations(donor_id,category_id,title,description,details,quantity,unit,pickup_address,pickup_area,pickup_city,collect_by,status)
    values
    (donor_id,'food','Fresh vegetarian lunch packs','Demo listing: freshly prepared vegetarian meals.',
     '{"preparation_time":"12:00","prepared_on":"2026-12-18T12:00:00+05:30","consume_by":"2026-12-18T20:00:00+05:30","food_type":"veg","storage_condition":"Refrigerated","packaging":"Sealed food-grade containers","approximate_servings":12,"allergens_note":"Contains dairy"}',
     12,'servings','12 Demo Street, Adyar, Chennai','Adyar','Chennai',now()+interval '2 days','available'),
    (donor_id,'clothing','Children''s clothing bundle','Clean, wearable children''s clothing.',
     '{"type":"kids","sizes":["6-8 years","8-10 years"],"condition":"good","clean_confirmed":true,"quantity":15}',
     15,'pieces','12 Demo Street, Adyar, Chennai','Adyar','Chennai',now()+interval '5 days','available'),
    (donor_id,'education','School notebooks and stationery','Unused notebooks and stationery supplies.',
     '{"item_type":"Notebooks and stationery","quantity":30,"condition":"new","age_grade_group":"Grades 4-8"}',
     30,'sets','12 Demo Street, Adyar, Chennai','Adyar','Chennai',now()+interval '7 days','available'),
    (donor_id,'essentials','Sealed hygiene kits','Unused personal hygiene kits.',
     '{"item_type":"Personal hygiene kits","quantity":10,"sealed_unused":true,"expiry_date":"2027-12-31"}',
     10,'kits','12 Demo Street, Adyar, Chennai','Adyar','Chennai',now()+interval '7 days','available')
    on conflict do nothing;
  end if;
end $$;
