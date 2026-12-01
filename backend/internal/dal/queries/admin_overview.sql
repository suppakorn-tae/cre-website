-- Admin overview (FR-58): totals across all users only, never per user or
-- per project (BR-21). Live data only: active accounts, non-deleted
-- projects, non-deleted versions of non-deleted projects.

-- name: AdminOverviewTotals :one
SELECT
  (SELECT count(*) FROM account a WHERE a.status = 'active')::int AS user_count,
  (SELECT count(*) FROM project p WHERE p.deleted_at IS NULL)::int AS project_count,
  (SELECT count(*) FROM assessment_version v
     JOIN project p ON p.id = v.project_id
    WHERE v.deleted_at IS NULL AND p.deleted_at IS NULL)::int AS version_count;

-- name: AdminActiveAccountIDs :many
-- The accounts whose sessions the overview counts as active now.
SELECT a.id FROM account a WHERE a.status = 'active';

-- name: AdminOverviewGrowth :many
-- The 12 calendar months (Asia/Bangkok) that end with the month of now,
-- oldest first, with what was created in each and still counts.
WITH here AS (
  SELECT date_trunc('month', timezone('Asia/Bangkok', sqlc.arg(now)::timestamptz)) AS cur
),
months AS (
  SELECT g::timestamp AS m
  FROM here, generate_series(here.cur - interval '11 months', here.cur, interval '1 month') AS g
),
u AS (
  SELECT date_trunc('month', timezone('Asia/Bangkok', a.created_at)) AS m, count(*) AS n
  FROM account a WHERE a.status = 'active' GROUP BY 1
),
p AS (
  SELECT date_trunc('month', timezone('Asia/Bangkok', p.created_at)) AS m, count(*) AS n
  FROM project p WHERE p.deleted_at IS NULL GROUP BY 1
),
v AS (
  SELECT date_trunc('month', timezone('Asia/Bangkok', v.created_at)) AS m, count(*) AS n
  FROM assessment_version v JOIN project p ON p.id = v.project_id
  WHERE v.deleted_at IS NULL AND p.deleted_at IS NULL GROUP BY 1
)
SELECT to_char(months.m, 'YYYY-MM')::text AS month,
       coalesce(u.n, 0)::int AS new_users,
       coalesce(p.n, 0)::int AS new_projects,
       coalesce(v.n, 0)::int AS new_versions
FROM months
LEFT JOIN u ON u.m = months.m
LEFT JOIN p ON p.m = months.m
LEFT JOIN v ON v.m = months.m
ORDER BY months.m;
