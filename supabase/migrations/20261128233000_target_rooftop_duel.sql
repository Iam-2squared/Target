BEGIN;
CREATE TABLE target_private.two_player_rooftop_world (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), revision bigint NOT NULL DEFAULT 0,
 state jsonb NOT NULL DEFAULT '{"players":[],"invites":[],"matches":[]}'::jsonb
);
INSERT INTO target_private.two_player_rooftop_world(singleton) VALUES(true);
ALTER TABLE target_private.two_player_rooftop_world ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON target_private.two_player_rooftop_world FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.two_player_rooftop_rpc(p_secret text,p_action text,p_input jsonb)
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
 SELECT revision,state INTO v_revision,v_state FROM target_private.two_player_rooftop_world WHERE singleton;
 RETURN jsonb_build_object('ok',true,'revision',v_revision,'state',v_state);
 END IF;
 IF coalesce(p_input->>'revision','')!~'^[0-9]{1,15}$'
 OR jsonb_typeof(p_input->'state') IS DISTINCT FROM 'object'
 OR jsonb_typeof(p_input#>'{state,players}') IS DISTINCT FROM 'array' OR jsonb_typeof(p_input#>'{state,invites}') IS DISTINCT FROM 'array'
 OR jsonb_typeof(p_input#>'{state,matches}') IS DISTINCT FROM 'array'
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','状態を確認してください。'); END IF;
 IF jsonb_array_length(p_input#>'{state,players}')>41 OR jsonb_array_length(p_input#>'{state,invites}')>41 OR jsonb_array_length(p_input#>'{state,matches}')>20
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','状態を確認してください。'); END IF;
 UPDATE target_private.two_player_rooftop_world SET revision=revision+1,state=p_input->'state' WHERE singleton AND revision=(p_input->>'revision')::bigint;
 GET DIAGNOSTICS updated=ROW_COUNT;
 RETURN jsonb_build_object('ok',true,'applied',updated=1);
END $war$;
REVOKE ALL ON FUNCTION public.two_player_rooftop_rpc(text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.two_player_rooftop_rpc(text,text,jsonb) TO anon,authenticated,service_role;
COMMIT;
