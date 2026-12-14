-- ===== 힘의 균형 · 몰락과 재기 · 숙적 (12-14) =====
-- 목표: 전쟁은 자주, 가문끼리 견제, 몰락한 가문의 잔재가 다시 일어설 수 있게. 그래도 결국 한 가문이 9검을 모아야 함.
alter table world add column if not exists hs jsonb not null default '{}';

-- 검의 시간: 처음 2주는 1시간(21~22시), 그 뒤 2주마다 1시간씩 늘어 최대 3시간(21~24시). 시간이 갈수록 검이 잘 옮겨 다님.
create or replace function war_hours() returns int language sql stable as $$
 select least(3,1+floor(extract(epoch from now()-coalesce((select created_at from world where id=1),now()))/86400/14)::int) $$;
create or replace function war_time() returns boolean language sql stable as $$
 select extract(hour from now() at time zone 'Asia/Seoul') between 21 and 20+war_hours() $$;

-- 가문 상태 계산 (1분마다): 힘, 몰락(잔재), 패권, 오늘의 숙적
create or replace function house_state() returns void language plpgsql as $$
declare w world; tl int[]:=array[0,0,0,0,0,0,0,0,0]; sw int[]:=array[0,0,0,0,0,0,0,0,0]; mem int[]:=array[0,0,0,0,0,0,0,0,0];
 pw int[]:=array[0,0,0,0,0,0,0,0,0]; em jsonb:='[]'; old jsonb; r record; avg numeric; act int; i int; dom int; odom int; ord int[]; riv int[]:=array[-1,-1,-1,-1,-1,-1,-1,-1,-1]; d text; e boolean; oe boolean;
begin
 select * into w from world where id=1; old:=w.hs;
 for r in select l.h, count(*) c, sum(l.swords) s from lords l where l.alive group by l.h loop mem[r.h+1]:=r.c; sw[r.h+1]:=r.s; end loop;
 for r in select l.h, count(*) c from tiles t join lords l on l.id=t.lord group by l.h loop tl[r.h+1]:=r.c; end loop;
 act:=0; avg:=0; for i in 1..9 loop pw[i]:=tl[i]+25*sw[i]; if mem[i]>0 then act:=act+1; avg:=avg+tl[i]; end if; end loop;
 if act>0 then avg:=avg/act; end if;
 for i in 1..9 loop
  e:=mem[i]>0 and act>=2 and tl[i]<avg*.4; oe:=coalesce((old->'ember'->>(i-1))::boolean,false);
  em:=em||to_jsonb(e);
  if e and not oe then perform lg(format('🥀 %s 가문이 무너지고 있어요. 남은 가문원에게 재기의 불씨(병사 회복 2배, 경험치 +30%%, 공격 +20%%)가 붙어요.',hname(i-1)),true); end if;
  if oe and not e then perform lg(format('🔥 %s 가문의 잔재가 다시 일어섰어요!',hname(i-1)),true); end if;
 end loop;
 dom:=null; for i in 1..9 loop if sw[i]>=5 then dom:=i-1; end if; end loop;
 odom:=(old->>'dom')::int;
 if dom is not null and dom is distinct from odom then perform lg(format('👑 %s 가문이 검 %s자루로 패권을 쥐었어요. 다른 가문이 이 가문을 칠 때 힘 +25%%.',hname(dom),sw[dom+1]),true); end if;
 d:=today_kst();
 if old->>'rd'=d and old ? 'rival' then
  select array_agg(x::int order by o) into riv from jsonb_array_elements_text(old->'rival') with ordinality a(x,o);
 else
  -- 힘이 비슷한 가문끼리 짝(1-2위, 3-4위 …), 남는 가문은 1위와
  select array_agg(h order by p desc, random()) into ord from (select gs.k-1 h, pw[gs.k] p from generate_series(1,9) gs(k) where mem[gs.k]>0) s;
  if coalesce(array_length(ord,1),0)>=2 then
   i:=1; while i<array_length(ord,1) loop riv[ord[i]+1]:=ord[i+1]; riv[ord[i+1]+1]:=ord[i]; i:=i+2; end loop;
   if array_length(ord,1)%2=1 then riv[ord[array_length(ord,1)]+1]:=ord[1]; end if;
   perform lg('⚔️ 오늘의 숙적이 정해졌어요. 숙적 가문과 싸워 이기면 경험치·골드가 2배예요.',false);
  end if;
 end if;
 update world set hs=jsonb_build_object('pow',to_jsonb(pw),'tiles',to_jsonb(tl),'sw',to_jsonb(sw),'mem',to_jsonb(mem),'ember',em,'dom',dom,'rival',to_jsonb(riv),'rd',case when riv <@ array[-1] then null else d end,'wh',war_hours()) where id=1;
end $$;
create or replace function hs_ember(h int) returns boolean language sql stable as $$ select coalesce((select (hs->'ember'->>h)::boolean from world where id=1),false) $$;
create or replace function hs_rival(a int, b int) returns boolean language sql stable as $$ select coalesce((select (hs->'rival'->>a)::int=b from world where id=1),false) $$;

-- 싸움 힘 보정: 약자 보너스 · 패권 견제 · 재기의 불씨
create or replace function bal_m(l lords, o lords) returns numeric language plpgsql stable as $$
declare hs jsonb; m numeric:=1; ms int; os int; mp int; op int;
begin
 select w.hs into hs from world w where id=1; if hs is null or not hs ? 'sw' then return 1; end if;
 ms:=(hs->'sw'->>l.h)::int; os:=(hs->'sw'->>o.h)::int; mp:=(hs->'pow'->>l.h)::int; op:=(hs->'pow'->>o.h)::int;
 if os>ms then m:=m+least(.5,.1*(os-ms)); end if;                 -- 검이 더 많은 가문을 치면 차이 1자루당 +10% (최대 +50%)
 if op>mp*1.5 then m:=m+.15; end if;                               -- 나보다 훨씬 강한 가문을 치면 +15%
 if (hs->>'dom')::int=o.h then m:=m+.25; end if;                   -- 패권 가문(검 5자루 이상)을 치면 +25%
 if coalesce((hs->'ember'->>l.h)::boolean,false) then m:=m+.2; end if;  -- 재기의 불씨
 if coalesce((hs->'ember'->>o.h)::boolean,false) and not coalesce((hs->'ember'->>l.h)::boolean,false) then m:=m/1.2; end if; -- 무너진 가문은 더 끈질기게 버팀
 return least(m,2);
end $$;

-- 재기 중인 가문은 경험치 +30% (복귀 보상과 곱해짐)
create or replace function boost(l lords) returns numeric language sql stable as $$
 select case when l.ret_until>now() then 1.5 else 1 end*case when hs_ember(l.h) then 1.3 else 1 end $$;

-- 재기 중인 가문 병사 회복 2배
create or replace function settle(lid int) returns void language plpgsql as $$
declare l lords; m int; g int; pl int; mi int; hp int; mx int; cap int; iv int; fm numeric; rg numeric; tm int;
begin
 select * into l from lords where id=lid for update;
 m:=floor(extract(epoch from now()-l.upd)/60);
 fm:=case when cursed(l,'hunger') then .5 else 1 end; rg:=case when cursed(l,'bleed') then .5 else 1 end;
 tm:=case when hs_ember(l.h) then 2 else 1 end;
 if m>0 then
  select count(*) filter(where kind='plain'), count(*) filter(where kind='mine') into pl,mi from tiles where lord=lid;
  cap:=troop_cap(l);
  l.food:=l.food+floor(m*(2+3*(l.b->>'farm')::int+floor(pl*.5)::int+case when l.hero->>'cls'='builder' then 3 else 0 end)*fm)::int;
  l.iron:=l.iron+m*2*mi;
  if l.troops<cap then l.troops:=least(cap,l.troops+m*tm*(1+(l.b->>'barracks')::int+case when l.hero->>'cls'='healer' then 2 else 0 end)); end if;
  mx:=hst(l,'hp'); hp:=(l.hero->>'hp')::int;
  if l.hero ? 'inj_until' and (l.hero->>'inj_until')::timestamptz<now() then
   l.hero:=(l.hero-'inj_until')||jsonb_build_object('hp',mx/2);
  elsif not (l.hero ? 'inj_until') then
   l.hero:=jsonb_set(l.hero,'{hp}',to_jsonb(least(mx,hp+floor(m*case when l.hero->>'cls'='healer' then 10 else 4 end*rg)::int)));
  end if;
  l.upd:=l.upd+make_interval(mins=>m);
 end if;
 iv:=case when cursed(l,'fear') then 300 else 180 end;
 g:=floor(extract(epoch from now()-l.st_at)/iv);
 if g>0 then l.st:=least(10,l.st+g); l.st_at:=case when l.st>=10 then now() else l.st_at+make_interval(secs=>g*iv) end; end if;
 if l.st>=10 then l.st_at:=now(); end if;
 update lords set food=l.food,iron=l.iron,troops=l.troops,hero=l.hero,upd=l.upd,st=l.st,st_at=l.st_at where id=lid;
end $$;

-- 약한 가문에 새로 들어오면 합류 보너스 (골드 300 + 수호 물약)
create or replace function join_bonus(lid int, h int) returns void language plpgsql as $$
declare hs jsonb; mn int; i int;
begin
 select w.hs into hs from world w where id=1; if hs is null or not hs ? 'mem' then return; end if;
 select min((hs->'mem'->>gs.k)::int) into mn from generate_series(0,8) gs(k) where (hs->'mem'->>gs.k)::int>0;
 if hs_ember(h) or (hs->'mem'->>h)::int<=mn then
  update lords set gold=gold+300, pot=jsonb_set(pot,'{ward}',to_jsonb(coalesce((pot->>'ward')::int,0)+1)) where id=lid;
  perform lg(format('🤝 %s 가문에 힘이 되어 줄 새 영주가 왔어요. 합류 보너스를 받았어요.',hname(h)),false,lid);
 end if;
end $$;

create or replace function world_tick() returns void language plpgsql security definer set search_path=public as $$
declare w world; l record; n int; best int; bd int; dd int; spots int[]; n_ash int; tot int; t tiles;
begin
 select * into w from world where id=1; if w is null then return; end if;
 if w.over is not null then perform end_cycle(w.over); return; end if;
 perform house_state();
 -- 잿더미 되살아남 (1분에 30% 확률로 1칸)
 if w.act=1 and random()<.3 then update tiles set ash=false where id=(select id from tiles where ash order by random() limit 1); end if;
 -- 몬스터 다시 나타남
 update tiles set mon_lv=least(15,mbase+floor(random()*3)::int), mon_min=(w.act=2 and random()<.5)
  where id in (select id from tiles where lord is null and mon_lv is null and not ash and kind in('plain','mine') order by random() limit 12) and random()<.6;
 -- 2일 미접속 검 떨어뜨리기
 if w.act=1 then
  for l in select * from lords where swords>0 and last_seen<now()-interval '2 days' loop
   n:=l.swords; update lords set swords=0 where id=l.id;
   select array_agg(y.id) into spots from (select y.id from tiles y, tiles cc where cc.id=l.castle and hd(y.c,y.r,cc.c,cc.r) between 1 and 3 and y.kind not in('castle','capital') and not y.ash and not y.sword and not y.hid order by hd(y.c,y.r,cc.c,cc.r), random() limit n) y;
   update tiles set sword=true, lord=null where id=any(spots);
   perform lg(format('💤 %s이(가) 2일 동안 접속하지 않아 검을 성 앞에 떨어뜨렸어요! 먼저 줍는 사람이 가져가요.',l.name),true,l.id);
  end loop;
 end if;
 -- 마신
 if w.act=2 and w.demon_tile is not null then
  select * into t from tiles where id=w.demon_tile;
  best:=w.demon_tile; bd:=1000000;
  for n in select unnest(t.nb) loop
   select coalesce(min(hd(a.c,a.r,b.c,b.r)),999) into dd from tiles a, tiles b where a.id=n and b.kind='castle';
   if dd<bd or (dd=bd and random()<.3) then bd:=dd; best:=n; end if;
  end loop;
  update world set demon_tile=best where id=1;
  perform burn(best);
  select * into t from tiles where id=best;
  update lords set troops=round(troops*.8) where castle=any(t.nb);
  update tiles set mon_lv=greatest(4,least(18,mbase+3)), mon_min=true where id=any(t.nb) and not ash and lord is null and mon_lv is null and kind<>'capital' and random()<.35;
  select count(*) filter(where tiles.ash), count(*) into n_ash, tot from tiles;
  if n_ash>=tot*.35 then update world set over='doom' where id=1; perform lg('🔥 세상의 3분의 1 넘게 잿더미가 됐어요. 마신을 막지 못했어요.',true); end if;
 end if;
end $$;
revoke execute on function house_state(), hs_ember(int), hs_rival(int,int), bal_m(lords,lords), join_bonus(int,int), war_hours() from public, anon, authenticated;
