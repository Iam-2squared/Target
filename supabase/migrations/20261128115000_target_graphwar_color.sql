-- Additive leaderboard for server-replayed Color? runs.
-- Separate from profiles, wallet ledger, soccer matches and rankings.
BEGIN;
CREATE TABLE target_private.two_player_color_times (
 member_id uuid PRIMARY KEY,
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 20),
 time_ms integer NOT NULL CHECK(time_ms BETWEEN 1 AND 900000),
 achieved_at timestamptz NOT NULL DEFAULT statement_timestamp()
);
ALTER TABLE target_private.two_player_color_times ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON target_private.two_player_color_times FROM PUBLIC, anon, authenticated, service_role;
CREATE FUNCTION public.two_player_color_ranking_rpc(p_secret text,p_action text,p_input jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
AS $function$
DECLARE actor_id uuid; actor_name text; new_time_ms integer; result_rows jsonb;
BEGIN
 IF p_secret IS NULL OR length(p_secret) NOT BETWEEN 32 AND 256 OR NOT EXISTS(
  SELECT 1 FROM target_private.two_player_credentials
  WHERE singleton AND key_hash=encode(sha256(convert_to(p_secret,'UTF8')),'hex')
 ) THEN RETURN target_private.error_result(403,'RPC_FORBIDDEN','この操作は許可されていません。'); END IF;
 IF p_action IS NULL OR p_action NOT IN ('list','submit') OR p_input IS NULL OR jsonb_typeof(p_input)<>'object'
 OR pg_column_size(p_input)>4096 OR (SELECT count(*) FROM jsonb_object_keys(p_input))<>(CASE WHEN p_action='submit' THEN 3 ELSE 2 END)
 OR NOT(p_input?'memberId' AND p_input?'name')
 OR coalesce(p_input->>'memberId','')!~'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$'
 OR jsonb_typeof(p_input->'name') IS DISTINCT FROM 'string' OR length(btrim(p_input->>'name')) NOT BETWEEN 1 AND 20
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','送信内容を確認してください。'); END IF;
 actor_id=(p_input->>'memberId')::uuid; actor_name=btrim(p_input->>'name');
 IF p_action='submit' THEN
  IF jsonb_typeof(p_input->'time_ms') IS DISTINCT FROM 'number' OR coalesce(p_input->>'time_ms','')!~'^[0-9]{1,8}$'
  THEN RETURN target_private.error_result(400,'INVALID_REQUEST','得点を確認してください。'); END IF;
  new_time_ms=(p_input->>'time_ms')::integer;
  IF new_time_ms<1 OR new_time_ms>900000 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','得点を確認してください。'); END IF;
  IF new_time_ms>0 THEN
   -- A feature-specific lock bounds the row count, without locking wallet operations.
   PERFORM pg_advisory_xact_lock(991128,3);
   IF NOT EXISTS(SELECT 1 FROM target_private.two_player_color_times WHERE member_id=actor_id)
   AND (SELECT count(*) FROM target_private.two_player_color_times)>=500
   THEN RETURN target_private.error_result(507,'RANKING_FULL','ランキングの登録上限です。'); END IF;
   INSERT INTO target_private.two_player_color_times AS old(member_id,name,time_ms)
   VALUES(actor_id,actor_name,new_time_ms)
   ON CONFLICT(member_id) DO UPDATE SET name=excluded.name,
   time_ms=least(old.time_ms,excluded.time_ms),
   achieved_at=CASE WHEN excluded.time_ms<old.time_ms THEN excluded.achieved_at ELSE old.achieved_at END
   WHERE excluded.time_ms<old.time_ms OR excluded.name<>old.name;
  END IF;
 END IF;
 WITH ranked AS (
  SELECT s.*,row_number() OVER(ORDER BY time_ms ASC,achieved_at ASC,member_id ASC) AS place
  FROM target_private.two_player_color_times s
 )
 SELECT coalesce(jsonb_agg(jsonb_build_object('rank',place,'name',name,'time_ms',time_ms,'isYou',member_id=actor_id) ORDER BY place),'[]'::jsonb)
 INTO result_rows FROM ranked;
 RETURN jsonb_build_object('ok',true,'ranking',result_rows);
END $function$;
REVOKE ALL ON FUNCTION public.two_player_color_ranking_rpc(text,text,jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.two_player_color_ranking_rpc(text,text,jsonb) TO anon,authenticated,service_role;

CREATE TABLE target_private.two_player_war_world (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), revision bigint NOT NULL DEFAULT 0,
 state jsonb NOT NULL DEFAULT '{"players":[],"obstacles":[],"queue":[],"deadline":0,"shot":null,"serial":0}'::jsonb
);
INSERT INTO target_private.two_player_war_world(singleton) VALUES(true);
ALTER TABLE target_private.two_player_war_world ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON target_private.two_player_war_world FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.two_player_war_rpc(p_secret text,p_action text,p_input jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
AS $war$
DECLARE v_revision bigint; v_state jsonb; updated integer;
BEGIN
 IF p_secret IS NULL OR length(p_secret) NOT BETWEEN 32 AND 256 OR NOT EXISTS(
 SELECT 1 FROM target_private.two_player_credentials WHERE singleton AND key_hash=encode(sha256(convert_to(p_secret,'UTF8')),'hex'))
 THEN RETURN target_private.error_result(403,'RPC_FORBIDDEN','この操作は許可されていません。'); END IF;
 IF p_action IS NULL OR p_action NOT IN ('read','cas') OR p_input IS NULL OR jsonb_typeof(p_input)<>'object' OR pg_column_size(p_input)>262144
 OR coalesce(p_input->>'memberId','')!~'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$'
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','送信内容を確認してください。'); END IF;
 IF p_action='read' THEN
 SELECT revision,state INTO v_revision,v_state FROM target_private.two_player_war_world WHERE singleton;
 RETURN jsonb_build_object('ok',true,'revision',v_revision,'state',v_state);
 END IF;
 IF coalesce(p_input->>'revision','')!~'^[0-9]{1,15}$'
 OR jsonb_typeof(p_input->'state') IS DISTINCT FROM 'object'
 OR jsonb_typeof(p_input#>'{state,players}') IS DISTINCT FROM 'array' OR jsonb_typeof(p_input#>'{state,obstacles}') IS DISTINCT FROM 'array'
 OR jsonb_typeof(p_input#>'{state,queue}') IS DISTINCT FROM 'array'
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','状態を確認してください。'); END IF;
 IF jsonb_array_length(p_input#>'{state,players}')>41 OR jsonb_array_length(p_input#>'{state,obstacles}')>128 OR jsonb_array_length(p_input#>'{state,queue}')>41
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','状態を確認してください。'); END IF;
 UPDATE target_private.two_player_war_world SET revision=revision+1,state=p_input->'state' WHERE singleton AND revision=(p_input->>'revision')::bigint;
 GET DIAGNOSTICS updated=ROW_COUNT;
 RETURN jsonb_build_object('ok',true,'applied',updated=1);
END $war$;
REVOKE ALL ON FUNCTION public.two_player_war_rpc(text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.two_player_war_rpc(text,text,jsonb) TO anon,authenticated,service_role;
COMMIT;
