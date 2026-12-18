# KindLoop — Stage 1

This stage contains the repository foundation, Supabase database migrations, Chennai demo seed data, and the initial security guide.

## Apply locally

```bash
supabase start
supabase db reset
```

The migrations assume Supabase's standard `auth` schema and Storage schema. They use `pgcrypto` and `pg_cron` where available; expiry is also exposed as a callable database function so an Edge Function scheduler can invoke it if `pg_cron` is unavailable.

## Important security notes

- A newly created Auth user receives only the `donor` role.
- NGO applications are created through `submit_ngo_application`; approval/rejection/suspension is admin-only.
- Clients cannot directly write roles, verification state, pickup hashes, or audit records.
- The `get_approved_collection_contacts` RPC returns private contact data only to an approved NGO member or the assigned volunteer.
- The seed script is for a local/demo environment only. It creates demo records only when corresponding Auth users already exist; see `supabase/seed.sql`.

## Security tests

Run the pgTAP checks with the Supabase test runner after applying migrations and creating the demo Auth users:

```bash
supabase test db
```
