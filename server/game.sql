-- ===== 기본 도우미 =====
create or replace function war_time() returns boolean language sql stable as $$ select extract(hour from now() at time zone 'Asia/Seoul')=21 $$;

create or replace function base_st(cls text, k text) returns int language sql immutable as $$
 select case cls when 'knight' then case k when 'atk' then 8 when 'def' then 10 else 160 end
  when 'archer' then case k when 'atk' then 16 when 'def' then 4 else 110 end
  when 'builder' then case k when 'atk' then 9 when 'def' then 6 else 120 end
  else case k when 'atk' then 7 when 'def' then 6 else 130 end end $$;

-- 장비 능력치 합
create or replace function eq_st(l lords, k text) returns int language sql stable as $$
 select coalesce(sum((v->'st'->>k)::int),0)::int from jsonb_each(l.hero->'eq') e(s,v) where jsonb_typeof(v)='object' $$;
create or replace function hst(l lords, k text) returns int language sql stable as $$
 select base_st(l.hero->>'cls',k)+eq_st(l,k)+case when k in('atk','def') then l.lv/2 when k='hp' then l.lv*8 else 0 end $$;
create or replace function hero_up(l lords) returns boolean language sql stable as $$
 select coalesce((l.hero->>'inj_until')::timestamptz < now(), true) and coalesce((l.hero->>'hp')::int,1)>0 $$;
create or replace function hero_atk(l lords) returns int language sql stable as $$ select case when hero_up(l) then hst(l,'atk')*4 else 0 end $$;
create or replace function hero_def(l lords) returns int language sql stable as $$ select case when hero_up(l) then hst(l,'def')*4 else 0 end $$;
create or replace function atk_m(l lords) returns numeric language sql stable as $$ select 1+0.1*(l.b->>'smith')::int+case when l.hero->>'cls'='archer' then .15 else 0 end $$;
create or replace function def_m(l lords) returns numeric language sql stable as $$ select 1+0.15*(l.b->>'wall')::int+case when l.hero->>'cls'='knight' then .15 else 0 end $$;
create or replace function troop_cap(l lords) returns int language sql stable as $$ select 60+30*(l.b->>'barracks')::int+20*l.lv+eq_st(l,'cap') $$;
create or replace function tile_cap(l lords) returns int language sql stable as $$ select 3+2*l.lv $$;
create or replace function need_xp(lv int) returns int language sql immutable as $$ select round(60*power(lv,1.6))::int $$;
create or replace function mon_pow(lv int) returns int language sql immutable as $$ select 8+lv*lv*3 $$;
create or replace function hname(h int) returns text language sql immutable as $$ select (array['카르마인','프로스타','소른','아우룸','카테나','루나리스','실바','레갈리아','애셴'])[h+1] $$;
create or replace function lg(m text, hi boolean default false, lid int default null) returns void language sql as $$ insert into logs(msg,hi,lord) values(m,hi,lid) $$;

-- 시간에 따라 쌓인 자원·병사·행동력·체력 정산
create or replace function settle(lid int) returns void language plpgsql as $$
declare l lords; m int; g int; pl int; mi int; hp int; mx int; cap int;
begin
 select * into l from lords where id=lid for update;
 m:=floor(extract(epoch from now()-l.upd)/60);
 if m>0 then
  select count(*) filter(where kind='plain'), count(*) filter(where kind='mine') into pl,mi from tiles where lord=lid;
  cap:=troop_cap(l);
  l.food:=l.food+m*(2+3*(l.b->>'farm')::int+floor(pl*.5)::int+case when l.hero->>'cls'='builder' then 3 else 0 end);
  l.iron:=l.iron+m*2*mi;
  if l.troops<cap then l.troops:=least(cap,l.troops+m*(1+(l.b->>'barracks')::int+case when l.hero->>'cls'='healer' then 2 else 0 end)); end if;
  mx:=hst(l,'hp'); hp:=(l.hero->>'hp')::int;
  if l.hero ? 'inj_until' and (l.hero->>'inj_until')::timestamptz<now() then
   l.hero:=(l.hero-'inj_until')||jsonb_build_object('hp',mx/2);
  elsif not (l.hero ? 'inj_until') then
   l.hero:=jsonb_set(l.hero,'{hp}',to_jsonb(least(mx,hp+m*case when l.hero->>'cls'='healer' then 10 else 4 end)));
  end if;
  l.upd:=l.upd+make_interval(mins=>m);
 end if;
 g:=floor(extract(epoch from now()-l.st_at)/180);
 if g>0 then l.st:=least(10,l.st+g); l.st_at:=case when l.st>=10 then now() else l.st_at+make_interval(secs=>g*180) end; end if;
 if l.st>=10 then l.st_at:=now(); end if;
 update lords set food=l.food,iron=l.iron,troops=l.troops,hero=l.hero,upd=l.upd,st=l.st,st_at=l.st_at where id=lid;
end $$;

create or replace function gain_xp(lid int, x int) returns void language plpgsql as $$
declare l lords;
begin
 select * into l from lords where id=lid; l.xp:=l.xp+x;
 while l.lv<20 and l.xp>=need_xp(l.lv) loop l.xp:=l.xp-need_xp(l.lv); l.lv:=l.lv+1;
  perform lg(format('🏰 %s의 성이 %s레벨이 됐어요.',l.name,l.lv),false,lid); end loop;
 update lords set xp=l.xp, lv=l.lv where id=lid;
end $$;

-- 장비 만들기
create or replace function mk_item(slot text, lv int, rar int) returns jsonb language plpgsql as $$
declare a text; b text; st jsonb:='{}'; nm text; k text; m numeric; base int; names text[]; ks text[]; ms numeric[]; i int;
begin
 select x[1],x[2] into a,b from (select case slot when 'head' then array['def','hp'] when 'chest' then array['hp','def'] when 'arms' then array['atk','def'] when 'legs' then array['hp','def'] when 'weapon' then array['atk','atk'] when 'shield' then array['def','hp'] when 'neck' then array['xp','loot'] when 'ring' then array['atk','hp'] else array['atk','xp'] end x) s;
 ks:=array[a]; ms:=array[1.0];
 if rar>=1 then ks:=ks||b; ms:=ms||0.6; end if;
 if rar>=3 then ks:=ks||(array['atk','def','cap','xp'])[1+floor(random()*4)::int]; ms:=ms||0.5; end if;
 for i in 1..array_length(ks,1) loop k:=ks[i]; m:=ms[i];
  base:=case when k='hp' then 10+lv*5 when k='cap' then 4+lv*2 when k in('xp','loot') then 3+lv else 2+lv end;
  st:=jsonb_set(st,array[k],to_jsonb(coalesce((st->>k)::int,0)+round(base*m*(1+rar*.6))::int));
 end loop;
 names:=case slot when 'head' then array['가죽 투구','철 투구','뿔 투구','왕관 투구'] when 'chest' then array['누비 갑옷','사슬 갑옷','판금 갑옷','용비늘 갑옷'] when 'arms' then array['가죽 팔보호대','철 팔갑','가시 팔갑','불꽃 팔갑'] when 'legs' then array['천 각반','가죽 다리갑','철 다리갑','그림자 다리갑'] when 'weapon' then array['낡은 검','강철 검','룬 검','봉인의 대검'] when 'shield' then array['나무 방패','철 방패','문장 방패','거인의 방패'] when 'neck' then array['조개 목걸이','은 목걸이','달빛 목걸이','태고의 목걸이'] when 'ring' then array['구리 반지','은 반지','룬 반지','왕의 인장 반지'] else array['구리 귀걸이','은 귀걸이','핏빛 귀걸이','고룡의 귀걸이'] end;
 nm:=names[1+least(3,lv/4+case when rar>=2 then 1 else 0 end)];
 return jsonb_build_object('id',(extract(epoch from clock_timestamp())*1000000)::bigint+floor(random()*1000)::int,'slot',slot,'lv',lv,'rar',rar,'name',nm,'st',st);
end $$;

create or replace function drop_item(lid int, p_lv int) returns void language plpgsql as $$ begin perform drop_item2(lid,p_lv,null); end $$;
-- 등급 확률은 루틴 RPG와 같음: 일반 60%, 희귀 30%, 영웅 9%, 전설 1%. 검 수호 몬스터(보스)는 반드시 영웅 이상.
create or replace function drop_item2(lid int, p_lv int, p_grade int) returns void language plpgsql as $$
declare r numeric; rar int; it jsonb; l lords; slot text;
begin
 if p_grade is null and random()>.35+p_lv*.03 then return; end if;
 r:=random()*100; rar:=coalesce(p_grade, case when r<0.1 then 3 when r<7.1 then 2 when r<37.1 then 1 else 0 end);
 slot:=(array['head','chest','arms','legs','weapon','shield','neck','ear','ring'])[1+floor(random()*9)::int];
 it:=mk_item(slot,p_lv,rar); select * into l from lords where id=lid;
 if jsonb_array_length(l.hero->'bag')>=20 then update lords set food=food+20+p_lv*10*(rar+1) where id=lid; return; end if;
 update lords set hero=jsonb_set(hero,'{bag}',jsonb_build_array(it)||(hero->'bag')) where id=lid;
 if rar>=2 then perform lg(format('🎁 %s이(가) [%s] %s을(를) 얻었어요.',l.name,(array['일반','희귀','영웅','전설'])[rar+1],it->>'name'),rar>=3,lid); end if;
end $$;
