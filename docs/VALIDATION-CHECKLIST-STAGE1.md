# KindLoop Stage 1 validation checklist

- **YES — Can an NGO collect without a volunteer?** `collection_mode='self'` is supported and does not require a volunteer assignment.
- **YES — Can an NGO request a volunteer?** `collection_mode='volunteer'` sets `volunteer_help_requested`; volunteers accept through an atomic RPC.
- **YES — Can multiple NGOs request the same donation without double allocation?** Multiple pending requests are allowed; approval locks the donation and a unique partial index permits only one approved request.
- **YES — Can donors cancel/expire safely?** Cancellation and expiry lock donation rows, withdraw active requests, cancel unverified pickups and notify participants while preserving history.
- **YES — Can pickup and delivery be verified?** An approved request receives a hashed six-digit OTP; authorized collectors verify handover, and the NGO separately confirms receipt.
- **YES — Are private contact details protected?** The public listing projection excludes exact address and contacts; the contact RPC checks approved request participation. See the additional production hardening note in SECURITY.md.
- **YES — Do web and Android share the same accounts/data?** Both will use the same Supabase Auth project, PostgreSQL database and Storage buckets.
- **YES — Can new categories be added without redesigning the DB?** Categories are rows with JSONB `category_attributes`; donations store JSONB `details`. A new category requires a validator rule and client schema, not a table redesign.
