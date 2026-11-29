\set ON_ERROR_STOP on
CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
CREATE SCHEMA target_private;
CREATE TABLE target_private.two_player_credentials(singleton boolean PRIMARY KEY,key_hash text NOT NULL);
INSERT INTO target_private.two_player_credentials VALUES(true,encode(sha256(convert_to(repeat('x',40),'UTF8')),'hex'));
CREATE FUNCTION target_private.error_result(integer,text,text) RETURNS jsonb LANGUAGE sql AS $$ SELECT jsonb_build_object('error',jsonb_build_object('status',$1,'code',$2,'message',$3)) $$;
CREATE TABLE target_private.profiles(member_id uuid PRIMARY KEY,name text,total_points bigint NOT NULL,spent_points bigint NOT NULL DEFAULT 0,casino_net bigint NOT NULL DEFAULT 0,wallet_revision bigint NOT NULL DEFAULT 0,
 CHECK(total_points>=spent_points AND total_points<=10000000000000),CHECK(total_points%10=0 AND casino_net%10=0),CHECK(spent_points%100=0),CHECK(casino_net BETWEEN -10000000000000 AND 10000000000000));
CREATE FUNCTION target_private.bump() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.wallet_revision:=OLD.wallet_revision+1;RETURN NEW;END $$;
CREATE TRIGGER bump BEFORE UPDATE ON target_private.profiles FOR EACH ROW EXECUTE FUNCTION target_private.bump();
CREATE FUNCTION target_private.games_wallet(p_member uuid) RETURNS jsonb LANGUAGE sql STABLE AS $$ SELECT jsonb_build_object('balance',total_points-spent_points,'walletRevision',wallet_revision,'gameNet',casino_net) FROM target_private.profiles WHERE member_id=p_member $$;
\ir ../migrations/20261129100000_target_kabu_demo.sql
INSERT INTO target_private.profiles(member_id,name,total_points,spent_points) VALUES('11111111-1111-4111-8111-111111111111','A',1000000,10000),('22222222-2222-4222-8222-222222222222','B',0,0);
DO $$
DECLARE k text=repeat('x',40); a jsonb='{"memberId":"11111111-1111-4111-8111-111111111111","name":"A"}'; b jsonb='{"memberId":"22222222-2222-4222-8222-222222222222","name":"B"}'; req jsonb='{"requestId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","side":"buy","quantity":5}'; sell_req jsonb='{"requestId":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","side":"sell","quantity":5}'; r jsonb; initial_price bigint; sale_price bigint; buy_cost bigint; seed_value text; n bigint; min_price bigint; max_price bigint;
BEGIN
 IF public.two_player_kabu_rpc('bad','state',a)#>>'{error,status}' IS DISTINCT FROM '403' THEN RAISE EXCEPTION 'secret guard'; END IF;
 IF public.two_player_kabu_rpc(k,'trade',b||req)#>>'{error,code}' IS DISTINCT FROM 'INSUFFICIENT_BALANCE' THEN RAISE EXCEPTION 'balance guard'; END IF;
 IF public.two_player_kabu_rpc(k,'trade',a||sell_req)#>>'{error,code}' IS DISTINCT FROM 'INSUFFICIENT_SHARES' THEN RAISE EXCEPTION 'short guard'; END IF;
 r:=public.two_player_kabu_rpc(k,'state',a);
 IF jsonb_array_length(r->'candles')<>48 OR (r->'candles'->47->>'close')::bigint<>(r->>'price')::bigint THEN RAISE EXCEPTION 'candle current close'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(r->'candles') c WHERE (c->>'low')::bigint>least((c->>'open')::bigint,(c->>'close')::bigint) OR (c->>'high')::bigint<greatest((c->>'open')::bigint,(c->>'close')::bigint)) THEN RAISE EXCEPTION 'invalid OHLC'; END IF;
 r:=public.two_player_kabu_rpc(k,'trade',a||req);initial_price:=(r#>>'{order,price}')::bigint;buy_cost:=initial_price*5;
 IF (r#>>'{position,quantity}')::bigint<>5 OR (r#>>'{wallet,balance}')::bigint<>990000-buy_cost OR (r#>>'{position,cost}')::bigint<>buy_cost THEN RAISE EXCEPTION 'buy accounting %',r; END IF;
 r:=public.two_player_kabu_rpc(k,'trade',a||req);
 IF r#>>'{order,replayed}' IS DISTINCT FROM 'true' OR (r#>>'{position,quantity}')::bigint<>5 OR (r#>>'{wallet,walletRevision}')::bigint<>1 THEN RAISE EXCEPTION 'idempotency'; END IF;
 IF public.two_player_kabu_rpc(k,'trade',a||req||'{"quantity":6}')#>>'{error,code}' IS DISTINCT FROM 'REQUEST_CONFLICT' THEN RAISE EXCEPTION 'id collision'; END IF;
 IF public.two_player_kabu_rpc(k,'trade',a||sell_req)#>>'{error,code}' IS DISTINCT FROM 'ORDER_RATE' THEN RAISE EXCEPTION 'rate limit'; END IF;
 UPDATE target_private.kabu_trades SET traded_at=traded_at-interval '4 seconds' WHERE member_id=(a->>'memberId')::uuid;
 r:=public.two_player_kabu_rpc(k,'trade',a||sell_req);sale_price:=(r#>>'{order,price}')::bigint;
 IF (r#>>'{position,quantity}')::bigint<>0 OR (r#>>'{position,cost}')::bigint<>0 OR (r#>>'{position,realized}')::bigint<>5*sale_price-buy_cost OR (r#>>'{wallet,balance}')::bigint<>990000+5*sale_price-buy_cost OR (r#>>'{ranking,0,profit}')::bigint<>5*sale_price-buy_cost THEN RAISE EXCEPTION 'sell accounting'; END IF;
 IF (SELECT total_points-casino_net FROM target_private.profiles WHERE member_id=(a->>'memberId')::uuid)<>1000000 THEN RAISE EXCEPTION 'study income changed'; END IF;
 IF (SELECT count(*) FROM target_private.kabu_trades)<>2 THEN RAISE EXCEPTION 'duplicate ledger'; END IF;
 IF has_table_privilege('anon','target_private.kabu_seed','SELECT') OR has_table_privilege('authenticated','target_private.kabu_positions','UPDATE') OR has_function_privilege('anon','target_private.kabu_price(text,bigint)','EXECUTE') THEN RAISE EXCEPTION 'private access'; END IF;
 SELECT seed INTO seed_value FROM target_private.kabu_seed; SELECT min(target_private.kabu_price(seed_value,t)),max(target_private.kabu_price(seed_value,t)),count(DISTINCT target_private.kabu_price(seed_value,t)) INTO min_price,max_price,n FROM generate_series(29000000,29001440) t;
 IF min_price<100 OR max_price>10000 OR n<20 THEN RAISE EXCEPTION 'price bounds/volatility'; END IF;
END $$;
