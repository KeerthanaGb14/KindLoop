# KindLoop Security Model — Stage 1

## Security boundary

Supabase Auth identifies users. PostgreSQL Row Level Security (RLS), security-definer RPCs, constraints and private Storage buckets enforce access. Client-side role checks are only a user-experience aid and are never the authorization boundary.

## Role assignment

- `handle_new_user()` assigns the `donor` role at account creation.
- NGO onboarding uses `submit_ngo_application()`, which creates a pending organization, its primary membership and the NGO role in one trusted transaction.
- Volunteer and admin role grants are not exposed as direct table writes. `admin_grant_role()` is administrator-only.
- `user_roles` has RLS read policies but no client write policies. A trigger rejects non-admin direct mutations. Trusted `SECURITY DEFINER` onboarding/signup functions are the only controlled exceptions.
- NGO verification fields are protected by a trigger and can only be changed by `admin_review_ngo()`.

## Table policies

| Table | Read | Write |
|---|---|---|
| `profiles` | Owner and admin | Owner profile fields; admin can manage; suspension field protected |
| `user_roles` | Owner and admin | Trusted functions/admin only |
| `organizations` | Organization members and admin | Pending application via RPC; admin verification via RPC |
| `organization_members` | Member and admin | Trusted onboarding/admin only |
| `ngo_documents` | Organization members and admin | Organization members upload metadata |
| `volunteers` | Authenticated users can see availability/areas | Volunteer edits own row; admin manages |
| `categories` | Authenticated users see active categories | Admin only |
| `donations` | Donor, admin, verified NGO browsing active listings, request participants | Donor owns listing; workflow RPC controls state |
| `donation_photos` | Donor, admin, eligible verified NGO, request participants | Donor uploads metadata for own donation |
| `collection_requests` | Donor, requesting NGO, assigned volunteer, admin | Verified NGO creates; workflow RPC controls changes |
| `pickup_records` | Donor, NGO participants, assigned volunteer, admin | OTP RPC only |
| `status_history` | Related participants and admin | Trigger only; append-only |
| `notifications` | Recipient and admin | Trusted functions insert; recipient marks read |
| `impact_records` | NGO, donor and admin | NGO records outcome after completed receipt |
| `audit_log` | Admin only | Trusted functions only |

## Private contact information

Exact pickup addresses are not included in `public_donation_listings`. The general donation browsing policy is not a grant to read donor profiles. The `get_approved_collection_contacts(request_id)` RPC returns donor phone/email/name and exact pickup address only if the request is approved and the caller is a member of that NGO or its assigned volunteer. The OTP hash is not exposed by any client-facing view or RPC.

The base donation row is readable to eligible verified NGOs for the purpose of listing discovery; production web/mobile clients must browse through `public_donation_listings`, not select the base table. The base table contains the exact address, so an additional hardened deployment option is to revoke direct `SELECT` on `donations` from `authenticated` and expose donor/request details through purpose-built RPCs. The migration keeps RLS for operational joins and Stage 2 will use the public projection for browsing.

## Atomicity and race conditions

- `create_donation_request()` locks the donation row before checking availability.
- `approve_collection_request()` locks the request and donation rows and relies on the partial unique index `one_approved_request_per_donation`. Concurrent approvals cannot allocate the same donation twice.
- `accept_volunteer_request()` locks the request and updates only if `assigned_volunteer_id` is still null.
- `cancel_donation()` locks the donation, withdraws active requests, cancels outstanding pickup records, releases assignments and notifies participants.
- `expire_donations()` uses row locks with `SKIP LOCKED` and safely expires eligible listings.

## Storage

All three buckets (`donation-photos`, `ngo-documents`, `impact-photos`) are private. Objects are scoped to the uploader's first path segment for writes. Reads require ownership, organization membership, approved request participation, or administrator access as appropriate. Use short-lived signed URLs in clients.

## Operational hardening before public launch

1. Configure Supabase Auth email confirmation, rate limits and CAPTCHA appropriate to the deployment.
2. Create the first admin role through a trusted SQL migration or service-role-only operational procedure; never expose the service-role key.
3. Configure a scheduled Edge Function or `pg_cron` invocation of `public.expire_donations()`.
4. Review Storage upload MIME validation and malware scanning requirements.
5. Add abuse reporting, retention policy and incident-response contacts before public launch.
6. Restrict direct table grants further for production. In particular, revoke direct `SELECT` on `donations` and expose a dedicated private-detail RPC only to donor/request participants. Do not use client-side hiding as a substitute.

## Stage 1 security boundary

The database enforces column-level protection for the exact pickup address, private profile contact fields, role writes, NGO verification, request allocation and pickup OTP state. Stage 2 and later clients must continue to use `public_donation_listings` for discovery and `get_approved_collection_contacts()` for approved handovers. Never widen table grants to simplify client queries.
