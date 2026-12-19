-- squawk-ignore-file ban-drop-function -- retired delete_* function aliases replaced by purge_*
SET local check_function_bodies = off;

DROP FUNCTION "api"."delete_deal"(uuid);

DROP FUNCTION "api"."delete_maintenance_request"(uuid);

DROP FUNCTION "api"."delete_maintenance_requests"(uuid[]);

DROP FUNCTION "api"."delete_work_item"(uuid);

DROP FUNCTION "api"."delete_work_items"(uuid[]);

DROP FUNCTION "better_supabase"."delete_deal"(uuid);

DROP FUNCTION "better_supabase"."delete_maintenance_request"(uuid);

DROP FUNCTION "better_supabase"."delete_maintenance_requests"(uuid[]);

DROP FUNCTION "better_supabase"."delete_work_item"(uuid);

DROP FUNCTION "better_supabase"."delete_work_items"(uuid[]);
