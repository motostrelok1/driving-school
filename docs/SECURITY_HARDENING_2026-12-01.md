# Security hardening — release checklist (2026-12-01)

Apply migration 0063 on the isolated test Supabase stack first. The frontend password recovery change and database migration must be deployed together (the previous frontend uses the retired RPC). The automatic frontend deployment workflow does not execute SQL migrations. Apply the SQL explicitly using the established database migration procedure, not by resetting the production database.

Before production:
- Confirm a current backup and restore procedure.
- Review existing admin/instructor profiles against the authorized staff list; do not automatically demote existing staff. Review authentication and access logs for suspicious activity; if unauthorized access is identified, revoke affected sessions and follow incident response.
- Run scripts/supabase-test-rls-roles.sh and scripts/supabase-test-rls-data.sh on the test stack after the migration, including signup, password lookup permissions, profile access fields, instructor assignments, slot booking/cancellation and visibility.
- Run npm ci, npm run lint and npm run build. Test recovery for an existing and an unknown address; the UI message must be identical on success. Confirm delivery to the existing account.
- Verify student booking with an assigned instructor, administrator booking, instructor scheduling, 24-hour cancellation rule, chat archival and notification delivery.
- After production rollout verify live function definition and grants, and smoke test the updated frontend. Avoid reverting the database to the unsafe signup function.

Remaining separate tasks: refresh npm audit results against the actual lockfile and update dependencies with a regenerated lockfile; confirm Nginx headers and validate CSP in report-only mode; assess instructor contact visibility (currently shown deliberately by the instructor card), and deploy the updated Edge functions after verifying their secret checks on the isolated runtime. Dependabot configuration is added for weekly npm and GitHub Actions updates; this does not itself remediate the current lockfile. Review legacy SECURITY DEFINER functions individually. The current get_my_messages definition in migration 0018 already has a fixed search_path. A global sign-out is not automatically required for a normal current-session sign-out.
