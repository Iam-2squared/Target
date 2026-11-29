BEGIN;
-- Fictional game market; no external financial data or real-money settlement.
CREATE TABLE target_private.kabu_seed(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),seed text NOT NULL);
INSERT INTO target_private.kabu_seed(singleton,seed) VALUES(true,gen_random_uuid()::text||gen_random_uuid()::text);
CREATE TABLE target_private.kabu_positions(member_id uuid PRIMARY KEY,name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 20),
 quantity bigint NOT NULL DEFAULT 0 CHECK(quantity BETWEEN 0 AND 1000000),
 cost bigint NOT NULL DEFAULT 0 CHECK(cost BETWEEN 0 AND 10000000000000),
 realized bigint NOT NULL DEFAULT 0 CHECK(realized BETWEEN -900000000000000 AND 900000000000000),
 CHECK(quantity>0 OR cost=0));
CREATE TABLE target_private.kabu_trades(member_id uuid NOT NULL,request_id uuid NOT NULL,name text NOT NULL,
 side text NOT NULL CHECK(side IN ('buy','sell')),quantity bigint NOT NULL CHECK(quantity BETWEEN 1 AND 1000000),
 price bigint NOT NULL CHECK(price BETWEEN 100 AND 10000 AND price%10=0),realized_delta bigint NOT NULL,
 traded_at timestamptz NOT NULL,PRIMARY KEY(member_id,request_id));
CREATE INDEX kabu_trades_time ON target_private.kabu_trades(traded_at DESC);
CREATE INDEX kabu_trades_member_time ON target_private.kabu_trades(member_id,traded_at DESC);
ALTER TABLE target_private.kabu_seed ENABLE ROW LEVEL SECURITY;
ALTER TABLE target_private.kabu_positions ENABLE ROW LEVEL SECURITY;
ALTER TABLE target_private.kabu_trades ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON target_private.kabu_seed,target_private.kabu_positions,target_private.kabu_trades FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION target_private.kabu_noise(p_seed text,p_channel text,p_tick bigint) RETURNS double precision
LANGUAGE sql IMMUTABLE STRICT SET search_path TO 'pg_catalog'
AS $$ SELECT (('x'||substr(md5(p_seed||':'||p_channel||':'||p_tick::text),1,8))::bit(32)::bigint/4294967295.0)::double precision $$;
CREATE FUNCTION target_private.kabu_price(p_seed text,p_tick bigint) RETURNS bigint
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path TO 'pg_catalog'
AS $$
DECLARE day_slot bigint:=p_tick/1440; day_frac double precision:=(p_tick%1440)/1440.0;
 medium_slot bigint:=p_tick/120; medium_frac double precision:=(p_tick%120)/120.0;
 block_slot bigint:=p_tick/10; shock double precision:=0; u double precision; magnitude double precision;
 base double precision; i integer;
BEGIN
 base:=1800+2200*((1-day_frac)*target_private.kabu_noise(p_seed,'day',day_slot)+day_frac*target_private.kabu_noise(p_seed,'day',day_slot+1))
 +1100*((1-medium_frac)*target_private.kabu_noise(p_seed,'trend',medium_slot)+medium_frac*target_private.kabu_noise(p_seed,'trend',medium_slot+1)-0.5)
 +600*(target_private.kabu_noise(p_seed,'minute',p_tick)-0.5);
 FOR i IN 0..5 LOOP
  u:=target_private.kabu_noise(p_seed,'shock',block_slot-i);
  IF u<0.035 OR u>0.965 THEN
   magnitude:=CASE WHEN u<0.008 OR u>0.992 THEN 2200 ELSE 900 END;
   shock:=shock+(CASE WHEN u<0.5 THEN -1 ELSE 1 END)*magnitude*(1-(i*10+p_tick%10)/60.0);
  END IF;
 END LOOP;
 RETURN greatest(100,least(10000,round((base+shock)/10)::bigint*10));
END $$;
REVOKE ALL ON FUNCTION target_private.kabu_noise(text,text,bigint),target_private.kabu_price(text,bigint) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.two_player_kabu_rpc(p_secret text,p_action text,p_input jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
AS $$
DECLARE actor uuid; actor_name text; seed_value text; p target_private.profiles%ROWTYPE; pos target_private.kabu_positions%ROWTYPE;
 old_trade target_private.kabu_trades%ROWTYPE; req uuid; side_value text; qty bigint; price_value bigint;
 amount bigint; removed_cost bigint; pnl bigint:=0; delta bigint; stamp timestamptz; tick bigint;
 candles jsonb; marks jsonb; rankings jsonb; result_trade jsonb:=null;
BEGIN
 IF p_secret IS NULL OR length(p_secret) NOT BETWEEN 32 AND 256 OR NOT EXISTS(
 SELECT 1 FROM target_private.two_player_credentials WHERE singleton AND key_hash=encode(sha256(convert_to(p_secret,'UTF8')),'hex'))
 THEN RETURN target_private.error_result(403,'RPC_FORBIDDEN','この操作は許可されていません。'); END IF;
 IF p_action IS NULL OR p_action NOT IN ('state','trade') OR jsonb_typeof(p_input) IS DISTINCT FROM 'object' OR pg_column_size(p_input)>2048
 OR coalesce(p_input->>'memberId','')!~'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$'
 OR jsonb_typeof(p_input->'name') IS DISTINCT FROM 'string' OR length(btrim(p_input->>'name')) NOT BETWEEN 1 AND 20
 OR (SELECT count(*) FROM jsonb_object_keys(p_input))<>(CASE WHEN p_action='trade' THEN 5 ELSE 2 END)
 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','送信内容を確認してください。'); END IF;
 actor:=(p_input->>'memberId')::uuid; actor_name:=btrim(p_input->>'name');
 SELECT seed INTO seed_value FROM target_private.kabu_seed WHERE singleton;
 IF p_action='trade' THEN
  IF coalesce(p_input->>'requestId','')!~'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$'
  OR coalesce(p_input->>'side','') NOT IN ('buy','sell') OR jsonb_typeof(p_input->'quantity') IS DISTINCT FROM 'number'
  OR coalesce(p_input->>'quantity','')!~'^[0-9]{1,7}$'
  THEN RETURN target_private.error_result(400,'INVALID_REQUEST','注文内容を確認してください。'); END IF;
  req:=(p_input->>'requestId')::uuid; side_value:=p_input->>'side'; qty:=(p_input->>'quantity')::bigint;
  IF qty NOT BETWEEN 1 AND 1000000 THEN RETURN target_private.error_result(400,'INVALID_REQUEST','株数を確認してください。'); END IF;
  -- Serialize with all other shared wallet writers; debit, holdings and receipt commit together.
  SELECT * INTO p FROM target_private.profiles WHERE member_id=actor FOR UPDATE;
  IF NOT FOUND THEN RETURN target_private.error_result(404,'PROFILE_NOT_FOUND','プロフィールを作成してください。'); END IF;
  SELECT * INTO old_trade FROM target_private.kabu_trades WHERE member_id=actor AND request_id=req;
  IF FOUND THEN
   IF old_trade.side<>side_value OR old_trade.quantity<>qty THEN RETURN target_private.error_result(409,'REQUEST_CONFLICT','同じ注文IDは再利用できません。'); END IF;
   result_trade:=jsonb_build_object('side',old_trade.side,'quantity',old_trade.quantity,'price',old_trade.price,'realized',old_trade.realized_delta,'replayed',true);
  ELSE
   stamp:=clock_timestamp(); tick:=floor(extract(epoch FROM stamp)/60)::bigint; price_value:=target_private.kabu_price(seed_value,tick); amount:=price_value*qty;
   IF EXISTS(SELECT 1 FROM target_private.kabu_trades WHERE member_id=actor AND traded_at>stamp-interval '3 seconds')
   THEN RETURN target_private.error_result(429,'ORDER_RATE','3秒後に再注文してください。'); END IF;
   SELECT * INTO pos FROM target_private.kabu_positions WHERE member_id=actor FOR UPDATE;
   IF NOT FOUND THEN pos.quantity:=0;pos.cost:=0;pos.realized:=0; END IF;
   IF side_value='buy' THEN
    IF amount>p.total_points-p.spent_points THEN RETURN target_private.error_result(409,'INSUFFICIENT_BALANCE','轟の残高が不足しています。'); END IF;
    IF pos.quantity+qty>1000000 OR pos.cost+amount>10000000000000 THEN RETURN target_private.error_result(409,'POSITION_LIMIT','保有上限です。'); END IF;
    delta:=-amount;pos.quantity:=pos.quantity+qty;pos.cost:=pos.cost+amount;
   ELSE
    IF qty>pos.quantity THEN RETURN target_private.error_result(409,'INSUFFICIENT_SHARES','保有株数が不足しています。'); END IF;
    removed_cost:=CASE WHEN qty=pos.quantity THEN pos.cost ELSE floor(pos.cost::numeric*qty/pos.quantity)::bigint END;
    pnl:=amount-removed_cost;delta:=amount;pos.quantity:=pos.quantity-qty;pos.cost:=pos.cost-removed_cost;pos.realized:=pos.realized+pnl;
   END IF;
   IF p.total_points+delta NOT BETWEEN p.spent_points AND 10000000000000 OR p.casino_net+delta NOT BETWEEN -10000000000000 AND 10000000000000 OR p.wallet_revision>=10000000000000 OR abs(pos.realized)>900000000000000
   THEN RETURN target_private.error_result(409,'WALLET_LIMIT','共有ウォレット上限です。'); END IF;
   BEGIN
    UPDATE target_private.profiles SET total_points=total_points+delta,casino_net=casino_net+delta WHERE member_id=actor;
    INSERT INTO target_private.kabu_positions(member_id,name,quantity,cost,realized) VALUES(actor,actor_name,pos.quantity,pos.cost,pos.realized)
    ON CONFLICT(member_id) DO UPDATE SET name=excluded.name,quantity=excluded.quantity,cost=excluded.cost,realized=excluded.realized;
    INSERT INTO target_private.kabu_trades(member_id,request_id,name,side,quantity,price,realized_delta,traded_at)
    VALUES(actor,req,actor_name,side_value,qty,price_value,pnl,stamp);
   EXCEPTION WHEN check_violation THEN RETURN target_private.error_result(409,'WALLET_LIMIT','共有ウォレットの決済余力を確保してください。'); END;
   result_trade:=jsonb_build_object('side',side_value,'quantity',qty,'price',price_value,'realized',pnl,'replayed',false);
  END IF;
 END IF;
 stamp:=clock_timestamp();tick:=floor(extract(epoch FROM stamp)/60)::bigint;price_value:=target_private.kabu_price(seed_value,tick);
 -- Ten-minute candles from observed minute ticks only; no future high/low.
 WITH ticks AS (SELECT t,target_private.kabu_price(seed_value,t) AS price FROM generate_series((tick/10-47)*10,tick) t),
 grouped AS (SELECT (t/10)*600000 AS at,min(price) AS low,max(price) AS high,(array_agg(price ORDER BY t))[1] AS open,(array_agg(price ORDER BY t DESC))[1] AS close FROM ticks GROUP BY t/10)
 SELECT coalesce(jsonb_agg(jsonb_build_object('at',at,'open',open,'high',high,'low',low,'close',close) ORDER BY at),'[]'::jsonb) INTO candles FROM grouped;
 SELECT coalesce(jsonb_agg(jsonb_build_object('at',floor(extract(epoch FROM traded_at)*1000)::bigint,'name',name,'side',side,'price',price,'quantity',quantity) ORDER BY traded_at),'[]'::jsonb) INTO marks
 FROM (SELECT * FROM target_private.kabu_trades WHERE traded_at>=to_timestamp(((tick/10-47)*600)::double precision) ORDER BY traded_at DESC LIMIT 200) recent;
 WITH ranked AS (SELECT name,realized,member_id,row_number() OVER(ORDER BY realized DESC,member_id) rank FROM target_private.kabu_positions)
 SELECT coalesce(jsonb_agg(jsonb_build_object('rank',rank,'name',name,'profit',realized,'isYou',member_id=actor) ORDER BY rank),'[]'::jsonb) INTO rankings FROM (SELECT * FROM ranked WHERE rank<=500) r;
 SELECT * INTO pos FROM target_private.kabu_positions WHERE member_id=actor;
 RETURN jsonb_build_object('ok',true,'serverNow',floor(extract(epoch FROM stamp)*1000)::bigint,'price',price_value,'candles',candles,'trades',marks,'ranking',rankings,
 'wallet',target_private.games_wallet(actor),'position',jsonb_build_object('quantity',coalesce(pos.quantity,0),'cost',coalesce(pos.cost,0),'realized',coalesce(pos.realized,0)),'order',result_trade);
END $$;
REVOKE ALL ON FUNCTION public.two_player_kabu_rpc(text,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.two_player_kabu_rpc(text,text,jsonb) TO anon,authenticated,service_role;
COMMIT;
