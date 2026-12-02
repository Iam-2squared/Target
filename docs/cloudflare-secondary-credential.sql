-- Add a second, independently revocable credential; preserve the original.
ALTER TABLE target_private.server_credentials
  ADD COLUMN cloudflare_key_hash text CHECK (cloudflare_key_hash ~ '^[a-f0-9]{64}$');
DO $migration$
DECLARE
  r record; old_def text; new_def text; n integer:=0;
  needle constant text := 'key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex'')';
  replacement constant text := '(key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex'') OR cloudflare_key_hash=encode(sha256(convert_to(p_secret,''UTF8'')),''hex''))';
  fixture text := replace(gen_random_uuid()::text||gen_random_uuid()::text,'-','');
  result jsonb;
BEGIN
  IF (SELECT count(*) FROM target_private.server_credentials WHERE singleton)<>1 THEN RAISE EXCEPTION 'Unexpected credential row count'; END IF;
  FOR r IN SELECT p.oid,p.proname FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
    WHERE ns.nspname='public' AND p.proname=ANY(ARRAY['target_rpc','target_badge_rpc','target_battle_rpc','target_birthday_rpc','target_buzzer_rpc','target_calculus_rpc','target_challenge_rpc','target_games_rpc','target_map_rpc','target_sell_rpc','target_shop_rpc','target_sprint_rpc','target_territory_rpc','target_weight_rpc'])
    AND p.prosecdef AND pg_get_function_identity_arguments(p.oid)='p_secret text, p_action text, p_input jsonb'
  LOOP
    old_def:=pg_get_functiondef(r.oid);
    IF length(old_def)-length(replace(old_def,needle,''))<>length(needle) THEN RAISE EXCEPTION 'Unexpected guard for %',r.proname; END IF;
    new_def:=replace(old_def,needle,replacement);
    EXECUTE new_def;
    n:=n+1;
  END LOOP;
  IF n<>14 THEN RAISE EXCEPTION 'Unexpected RPC count %',n; END IF;
  IF has_table_privilege('anon','target_private.server_credentials','SELECT') OR has_table_privilege('authenticated','target_private.server_credentials','SELECT') THEN RAISE EXCEPTION 'Credential access unexpectedly exposed'; END IF;
  result:=public.target_shop_rpc(fixture,'__migration_check__','{}'::jsonb);
  IF result#>>'{error,code}' IS DISTINCT FROM 'RPC_FORBIDDEN' THEN RAISE EXCEPTION 'Invalid credential accepted'; END IF;
  UPDATE target_private.server_credentials SET cloudflare_key_hash=encode(sha256(convert_to(fixture,'UTF8')),'hex') WHERE singleton;
  result:=public.target_shop_rpc(fixture,'__migration_check__','{}'::jsonb);
  IF result#>>'{error,code}' IS DISTINCT FROM 'INVALID_REQUEST' THEN RAISE EXCEPTION 'Secondary credential rejected'; END IF;
  UPDATE target_private.server_credentials SET cloudflare_key_hash=NULL WHERE singleton;
  result:=public.target_shop_rpc(fixture,'__migration_check__','{}'::jsonb);
  IF result#>>'{error,code}' IS DISTINCT FROM 'RPC_FORBIDDEN' THEN RAISE EXCEPTION 'Revoked credential accepted'; END IF;
END $migration$;
