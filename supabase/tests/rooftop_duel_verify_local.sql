\set ON_ERROR_STOP on
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE SCHEMA target_private;
CREATE TABLE target_private.two_player_credentials(singleton boolean PRIMARY KEY,key_hash text NOT NULL);
INSERT INTO target_private.two_player_credentials VALUES(true,encode(sha256(convert_to(repeat('x',40),'UTF8')),'hex'));
CREATE FUNCTION target_private.error_result(integer,text,text) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('error',jsonb_build_object('status',$1,'code',$2,'message',$3)) $$;
\ir ../migrations/20261128233000_target_rooftop_duel.sql
DO $$
DECLARE a jsonb='{"memberId":"11111111-1111-4111-8111-111111111111","name":"A"}'; k text=repeat('x',40); r jsonb; s jsonb;
BEGIN
 IF public.two_player_rooftop_rpc('bad','read',a)#>>'{error,status}' IS DISTINCT FROM '403' THEN RAISE EXCEPTION 'credential guard'; END IF;
 r=public.two_player_rooftop_rpc(k,'read',a);
 IF r->>'revision' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'initial world'; END IF;
 s=r->'state';
 IF public.two_player_rooftop_rpc(k,'cas',a||jsonb_build_object('revision',0,'state',s))->>'applied' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'CAS'; END IF;
 IF public.two_player_rooftop_rpc(k,'cas',a||jsonb_build_object('revision',0,'state',s))->>'applied' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'stale CAS'; END IF;
 IF has_table_privilege('anon','target_private.two_player_rooftop_world','SELECT') OR has_table_privilege('authenticated','target_private.two_player_rooftop_world','UPDATE') THEN RAISE EXCEPTION 'direct access'; END IF;
 IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='target_private.two_player_rooftop_world'::regclass) THEN RAISE EXCEPTION 'RLS absent'; END IF;
END $$;
