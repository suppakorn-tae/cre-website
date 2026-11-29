-- Postgres cannot remove an enum value, and audit_log rows may use it (the
-- table is append-only). The up migration uses IF NOT EXISTS, so running it
-- again after this is safe. The enums migration's down drops the type.
SELECT 1;
