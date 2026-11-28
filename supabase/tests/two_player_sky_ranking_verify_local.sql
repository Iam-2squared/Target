\set ON_ERROR_STOP on
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE SCHEMA target_private;
CREATE TABLE target_private.two_player_credentials(singleton boolean PRIMARY KEY,key_hash text NOT NULL);
INSERT INTO target_private.two_player_credentials VALUES(true,encode(sha256(convert_to(repeat('x',40),'UTF8')),'hex'));
CREATE FUNCTION target_private.error_result(integer,text,text) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('error',jsonb_build_object('status',$1,'code',$2,'message',$3)) $$;
\ir ../migrations/20261128113000_target_two_player_sky_ranking.sql
DO $$
DECLARE a jsonb='{"memberId":"11111111-1111-4111-8111-111111111111","name":"A"}';
 b jsonb='{"memberId":"22222222-2222-4222-8222-222222222222","name":"B"}'; r jsonb; k text=repeat('x',40);
BEGIN
 IF public.two_player_sky_ranking_rpc('bad','list',a)#>>'{error,status}' <> '403' THEN RAISE EXCEPTION 'credential guard'; END IF;
 IF public.two_player_sky_ranking_rpc(k,'submit',a||'{"score":-1}')#>>'{error,status}' <> '400' THEN RAISE EXCEPTION 'invalid score'; END IF;
 IF public.two_player_sky_ranking_rpc(k,'submit',a||'{"score":73}')#>>'{error,status}' <> '400' THEN RAISE EXCEPTION 'score upper bound'; END IF;
 PERFORM public.two_player_sky_ranking_rpc(k,'submit',a||'{"score":10}');
 PERFORM public.two_player_sky_ranking_rpc(k,'submit',b||'{"score":25}');
 PERFORM public.two_player_sky_ranking_rpc(k,'submit',b||'{"score":1}');
 r=public.two_player_sky_ranking_rpc(k,'list',a);
 IF r->'ranking' IS DISTINCT FROM '[{"rank":1,"name":"B","score":25,"isYou":false},{"rank":2,"name":"A","score":10,"isYou":true}]'::jsonb THEN RAISE EXCEPTION 'ranking mismatch %',r; END IF;
 PERFORM public.two_player_sky_ranking_rpc(k,'submit',a||'{"score":30}');
 IF (public.two_player_sky_ranking_rpc(k,'list',a)#>>'{ranking,0,score}')::int IS DISTINCT FROM 30 THEN RAISE EXCEPTION 'best score update'; END IF;
 IF has_table_privilege('anon','target_private.two_player_sky_scores','SELECT') OR has_table_privilege('authenticated','target_private.two_player_sky_scores','INSERT') OR has_table_privilege('service_role','target_private.two_player_sky_scores','UPDATE') THEN RAISE EXCEPTION 'direct access'; END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='target_private.two_player_sky_scores'::regclass) THEN RAISE EXCEPTION 'RLS absent'; END IF;
END $$;
