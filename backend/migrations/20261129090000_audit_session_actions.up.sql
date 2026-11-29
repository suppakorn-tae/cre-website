-- Session sign-outs from the sessions page are audited (architecture
-- decisions v2.16). The actor is the account owner, stored in admin_id.
ALTER TYPE audit_action ADD VALUE IF NOT EXISTS 'session_revoke';
ALTER TYPE audit_action ADD VALUE IF NOT EXISTS 'session_revoke_others';
