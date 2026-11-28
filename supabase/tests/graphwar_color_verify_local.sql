\set ON_ERROR_STOP on
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE SCHEMA target_private;
CREATE TABLE target_private.two_player_credentials(singleton boolean PRIMARY KEY,key_hash text NOT NULL);
INSERT INTO target_private.two_player_credentials VALUES(true,encode(sha256(convert_to(repeat('x',40),'UTF8')),'hex'));
CREATE FUNCTION target_private.error_result(integer,text,text) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('error',jsonb_build_object('status',$1,'code',$2,'message',$3)) $$;
\ir ../migrations/20261128115000_target_graphwar_color.sql
DO $$
DECLARE a jsonb='{"memberId":"11111111-1111-4111-8111-111111111111","name":"A"}';
 b jsonb='{"memberId":"22222222-2222-4222-8222-222222222222","name":"B"}'; r jsonb; k text=repeat('x',40);
BEGIN
 IF public.two_player_color_ranking_rpc('bad','list',a)#>>'{error,status}' <> '403' THEN RAISE EXCEPTION 'credential guard'; END IF;
 IF public.two_player_color_ranking_rpc(k,'submit',a||'{"time_ms":-1}')#>>'{error,status}' <> '400' THEN RAISE EXCEPTION 'invalid score'; END IF;
 IF public.two_player_color_ranking_rpc(k,'submit',a||'{"time_ms":900001}')#>>'{error,status}' <> '400' THEN RAISE EXCEPTION 'time upper bound'; END IF;
 PERFORM public.two_player_color_ranking_rpc(k,'submit',a||'{"time_ms":10}');
 PERFORM public.two_player_color_ranking_rpc(k,'submit',b||'{"time_ms":25}');
 PERFORM public.two_player_color_ranking_rpc(k,'submit',b||'{"time_ms":40}');
 r=public.two_player_color_ranking_rpc(k,'list',a);
 IF r->'ranking' IS DISTINCT FROM '[{"rank":1,"name":"A","time_ms":10,"isYou":true},{"rank":2,"name":"B","time_ms":25,"isYou":false}]'::jsonb THEN RAISE EXCEPTION 'ranking mismatch %',r; END IF;
 PERFORM public.two_player_color_ranking_rpc(k,'submit',a||'{"time_ms":5}');
 IF (public.two_player_color_ranking_rpc(k,'list',a)#>>'{ranking,0,time_ms}')::int IS DISTINCT FROM 5 THEN RAISE EXCEPTION 'best score update'; END IF;
 IF has_table_privilege('anon','target_private.two_player_color_times','SELECT') OR has_table_privilege('authenticated','target_private.two_player_color_times','INSERT') OR has_table_privilege('service_role','target_private.two_player_color_times','UPDATE') THEN RAISE EXCEPTION 'direct access'; END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='target_private.two_player_color_times'::regclass) THEN RAISE EXCEPTION 'RLS absent'; END IF;
END $$;

DO $$
DECLARE a jsonb='{"memberId":"11111111-1111-4111-8111-111111111111","name":"A"}'; k text=repeat('x',40); r jsonb; s jsonb;
BEGIN
 IF public.two_player_war_rpc('bad','read',a)#>>'{error,status}' IS DISTINCT FROM '403' THEN RAISE EXCEPTION 'credential guard'; END IF;
 r=public.two_player_war_rpc(k,'read',a);
 IF r->>'revision' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'initial world'; END IF;
 s=r->'state';
 IF public.two_player_war_rpc(k,'cas',a||jsonb_build_object('revision',0,'state',s))->>'applied' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'CAS'; END IF;
 IF public.two_player_war_rpc(k,'cas',a||jsonb_build_object('revision',0,'state',s))->>'applied' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'stale CAS'; END IF;
 IF has_table_privilege('anon','target_private.two_player_war_world','SELECT') OR has_table_privilege('authenticated','target_private.two_player_war_world','UPDATE') THEN RAISE EXCEPTION 'direct access'; END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='target_private.two_player_war_world'::regclass) THEN RAISE EXCEPTION 'RLS absent'; END IF;
END $$;
