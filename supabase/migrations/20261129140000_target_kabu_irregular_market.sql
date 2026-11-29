BEGIN;
-- Freeze historical prices and activate the new generator at the next 10-minute boundary.
CREATE FUNCTION target_private.kabu_price_v1(p_seed text,p_tick bigint) RETURNS bigint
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

CREATE TABLE target_private.kabu_market_revision(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),start_tick bigint NOT NULL,anchor bigint NOT NULL CHECK(anchor BETWEEN 100 AND 10000));
INSERT INTO target_private.kabu_market_revision(singleton,start_tick,anchor)
SELECT true,t,target_private.kabu_price_v1(seed,t-1) FROM target_private.kabu_seed CROSS JOIN LATERAL (SELECT (floor(extract(epoch FROM clock_timestamp())/600)::bigint+1)*10 AS t) s WHERE singleton;
ALTER TABLE target_private.kabu_market_revision ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON target_private.kabu_market_revision FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION target_private.kabu_price_v2(p_seed text,p_tick bigint) RETURNS bigint
LANGUAGE plpgsql IMMUTABLE STRICT SET search_path TO 'pg_catalog' AS $$
DECLARE vol double precision; x double precision; shock double precision:=0; u double precision; mag double precision; i integer; k bigint;
BEGIN
 -- Multiple independent, secret-seeded irregular movements; not a fixed repeating wave.
 vol:=0.35+0.75*target_private.kabu_noise(p_seed,'v2-regime',p_tick/37);
 x:=ln(2500.0)
  +0.55*(2*target_private.kabu_noise(p_seed,'v2-long',p_tick/173)-1)
  +0.30*(2*target_private.kabu_noise(p_seed,'v2-mid',p_tick/43)-1)
  +0.18*(2*target_private.kabu_noise(p_seed,'v2-short',p_tick/11)-1);
 FOR i IN 0..7 LOOP
  x:=x+vol*(2*target_private.kabu_noise(p_seed,'v2-minute',p_tick-i)-1)*0.22*(1-i/10.0);
 END LOOP;
 -- Shocks start on arbitrary minutes, overlap, vary in direction, duration and amplitude.
 FOR i IN 0..23 LOOP
  k:=p_tick-i;u:=target_private.kabu_noise(p_seed,'v2-event',k);
  IF u<0.022 OR u>0.978 THEN
   mag:=0.22+0.75*target_private.kabu_noise(p_seed,'v2-size',k);
   IF i<6+floor(18*target_private.kabu_noise(p_seed,'v2-length',k)) THEN
    shock:=shock+(CASE WHEN u<0.5 THEN -1 ELSE 1 END)*mag*(0.65+0.35*target_private.kabu_noise(p_seed,'v2-after-'||k::text,p_tick));
   END IF;
  END IF;
 END LOOP;
 RETURN greatest(100,least(10000,round(exp(greatest(ln(100.0),least(ln(10000.0),x+shock)))/10)::bigint*10));
END $$;
CREATE OR REPLACE FUNCTION target_private.kabu_price(p_seed text,p_tick bigint) RETURNS bigint
LANGUAGE plpgsql STABLE STRICT SET search_path TO 'pg_catalog' AS $$
DECLARE start_at bigint; anchor_price bigint; v bigint; first_price bigint; offset_factor double precision;
BEGIN
 SELECT start_tick,anchor INTO start_at,anchor_price FROM target_private.kabu_market_revision WHERE singleton;
 IF start_at IS NULL OR p_tick<start_at THEN RETURN target_private.kabu_price_v1(p_seed,p_tick); END IF;
 IF p_tick=start_at THEN RETURN anchor_price; END IF;
 v:=target_private.kabu_price_v2(p_seed,p_tick);
 IF p_tick-start_at<30 THEN
  first_price:=target_private.kabu_price_v2(p_seed,start_at);
  offset_factor:=exp(ln(anchor_price::double precision/first_price)*(1-(p_tick-start_at)/30.0));
  v:=round(v*offset_factor/10)::bigint*10;
 END IF;
 RETURN greatest(100,least(10000,v));
END $$;
REVOKE ALL ON FUNCTION target_private.kabu_price_v1(text,bigint),target_private.kabu_price_v2(text,bigint),target_private.kabu_price(text,bigint) FROM PUBLIC,anon,authenticated,service_role;
COMMIT;
