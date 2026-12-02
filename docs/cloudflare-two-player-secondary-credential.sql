-- Add a second independently revocable credential while retaining Vercel authentication.
ALTER TABLE target_private.two_player_credentials
 ADD COLUMN cloudflare_key_hash text CHECK (cloudflare_key_hash ~ '^[a-f0-9]{64}$');
DO $migration$
DECLARE
 r record; old_def text; n integer:=0;
 needle constant text := 'key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex'')';
 replacement constant text := '(key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex'') OR cloudflare_key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex''))';
 fixture text := replace(gen_random_uuid()::text||gen_random_uuid()::text,'-','');
 result jsonb;
BEGIN
 IF (SELECT count(*) FROM target_private.two_player_credentials WHERE singleton)<>1 THEN RAISE EXCEPTION 'Unexpected credential row count'; END IF;
 FOR r IN SELECT p.oid,p.proname FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace WHERE ns.nspname='public' AND p.proname=ANY(ARRAY['two_player_rpc','two_player_lobby_rpc','two_player_ranking_rpc','two_player_social_rpc','two_player_solo_ranking_rpc','two_player_sky_ranking_rpc','two_player_color_ranking_rpc','two_player_war_rpc','two_player_rooftop_rpc','two_player_trace_ranking_rpc','two_player_submarine_rpc','two_player_kabu_rpc']) AND p.prosecdef AND pg_get_function_identity_arguments(p.oid)='p_secret text, p_action text, p_input jsonb'
 LOOP
  old_def:=pg_get_functiondef(r.oid);
  IF length(old_def)-length(replace(old_def,needle,''))<>length(needle) THEN RAISE EXCEPTION 'Unexpected guard for %',r.proname; END IF;
  EXECUTE replace(old_def,needle,replacement);
  n:=n+1;
 END LOOP;
 IF n<>12 THEN RAISE EXCEPTION 'Unexpected RPC count %',n; END IF;
 IF has_table_privilege('anon','target_private.two_player_credentials','SELECT') OR has_table_privilege('authenticated','target_private.two_player_credentials','SELECT') THEN RAISE EXCEPTION 'Credential access unexpectedly exposed'; END IF;
 result:=public.two_player_rpc(fixture,'__migration_check__','{}'::jsonb);
 IF (result#>>'{error,code}') IS DISTINCT FROM 'RPC_FORBIDDEN' THEN RAISE EXCEPTION 'Invalid credential not rejected'; END IF;
 UPDATE target_private.two_player_credentials SET cloudflare_key_hash=encode(sha256(convert_to(fixture,'UTF8')),'hex') WHERE singleton;
 result:=public.two_player_rpc(fixture,'__migration_check__','{}'::jsonb);
 IF (result#>>'{error,code}') IS DISTINCT FROM 'INVALID_REQUEST' THEN RAISE EXCEPTION 'Authenticated invalid action not rejected'; END IF;
 UPDATE target_private.two_player_credentials SET cloudflare_key_hash=NULL WHERE singleton;
 result:=public.two_player_rpc(fixture,'__migration_check__','{}'::jsonb);
 IF (result#>>'{error,code}') IS DISTINCT FROM 'RPC_FORBIDDEN' THEN RAISE EXCEPTION 'Revoked credential not rejected'; END IF;
END $migration$;
