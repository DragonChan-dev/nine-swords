-- ===== 루틴 RPG 기본 요소 (12-14) =====
-- 주인공 레벨(성 레벨과 따로), 능력치 4개, 골드·상점, 대장간, 저주, 칭호, 주간 기록, 초보자 보호 7일, 복귀 보상
alter table lords add column if not exists hlv int not null default 1,
 add column if not exists hxp int not null default 0,
 add column if not exists gold int not null default 100,
 add column if not exists sk jsonb not null default '{"str":0,"int":0,"mnd":0,"rom":0}',
 add column if not exists cnt jsonb not null default '{}',
 add column if not exists ach jsonb not null default '[]',
 add column if not exists title text,
 add column if not exists pot jsonb not null default '{}',
 add column if not exists curse jsonb,
 add column if not exists ward boolean not null default false,
 add column if not exists forge_n int not null default 0,
 add column if not exists wk jsonb not null default '{}',
 add column if not exists ret_until timestamptz,
 add column if not exists away jsonb,
 add column if not exists seen_tiles int not null default 0,
 add column if not exists sk_at timestamptz,
 add column if not exists buff jsonb,
 add column if not exists quest jsonb,
 add column if not exists streak int not null default 0;

-- 주인공 레벨 곡선 (루틴 RPG와 같음): Lv.l+1이 되는 누적 경험치
create or replace function h_need(l int) returns int language sql immutable as $$ select round(100*l+2.65*l*(l-1))::int $$;

-- 능력치 레벨: 루틴 RPG 비용 [10,12,14,16,18,21,24,27,30,35] 그 뒤 38+3씩(최대 60)
create or replace function sk_cost(i int) returns int language sql immutable as $$
 select case when i<10 then (array[10,12,14,16,18,21,24,27,30,35])[i+1] else least(60,38+3*(i-10)) end $$;
create or replace function sk_lv(p int) returns int language plpgsql immutable as $$
declare n int:=0; begin while p>=sk_cost(n) loop p:=p-sk_cost(n); n:=n+1; end loop; return n; end $$;
create or replace function skl(l lords, k text) returns int language sql stable as $$ select sk_lv(coalesce((l.sk->>k)::int,0)) $$;
create or replace function cursed(l lords, k text) returns boolean language sql stable as $$
 select l.curse is not null and l.curse->>'k'=k and (l.curse->>'until')::timestamptz>now() $$;
create or replace function newbie(l lords) returns boolean language sql stable as $$ select l.created_at>now()-interval '7 days' $$;
create or replace function boost(l lords) returns numeric language sql stable as $$ select case when l.ret_until>now() then 1.5 else 1 end $$;

-- 능력치 반영: 힘=공격, 정신=체력·방어, 지능=건물비, 낭만=집결·방어 지원·전리품
create or replace function hst(l lords, k text) returns int language sql stable as $$
 select base_st(l.hero->>'cls',k)+eq_st(l,k)
  +case when k in('atk','def') then l.hlv/2 when k='hp' then l.hlv*8 else 0 end
  +case k when 'atk' then skl(l,'str') when 'def' then skl(l,'mnd')/2 when 'hp' then skl(l,'mnd')*6 else 0 end $$;
create or replace function atk_m(l lords) returns numeric language sql stable as $$
 select (1+0.1*(l.b->>'smith')::int+case when l.hero->>'cls'='archer' then .15 else 0 end)*case when cursed(l,'rust') then .8 else 1 end $$;
create or replace function help_def(o lords) returns numeric language sql stable as $$
 select coalesce(sum(x.troops*.25*def_m(x)*(1+.03*skl(x,'rom'))),0) from lords x where x.h=o.h and x.id<>o.id and x.alive $$;
create or replace function rally_pow(l lords) returns numeric language sql stable as $$
 select (coalesce(sum(case when x.id=l.id then x.troops else x.troops*.6 end*atk_m(x)),0)+hero_atk(l))*(1+.03*skl(l,'rom')) from lords x where x.h=l.h and x.alive $$;
create or replace function bdisc(l lords) returns numeric language sql stable as $$
 select case when l.hero->>'cls'='builder' then .75 else 1 end*(1-least(.4,.02*skl(l,'int'))) $$;

-- 작은 도우미
create or replace function bump(lid int, k text, n int) returns void language sql as $$
 update lords set cnt=jsonb_set(cnt,array[k],to_jsonb(coalesce((cnt->>k)::int,0)+n)) where id=lid $$;
create or replace function add_sk(lid int, k text, n int) returns void language sql as $$
 update lords set sk=jsonb_set(sk,array[k],to_jsonb(coalesce((sk->>k)::int,0)+n)) where id=lid $$;
create or replace function add_gold(lid int, n int) returns void language plpgsql as $$
declare l lords; g int;
begin
 if n<=0 then return; end if;
 select * into l from lords where id=lid; g:=round(n*boost(l));
 update lords set gold=gold+g where id=lid; perform bump(lid,'gold',g);
end $$;

-- 경험치: 성과 주인공이 같이 받음 (복귀 보상 중 1.5배)
create or replace function gain_xp(lid int, x int) returns void language plpgsql as $$
declare l lords; old int;
begin
 select * into l from lords where id=lid; x:=round(x*boost(l)); l.xp:=l.xp+x;
 while l.lv<20 and l.xp>=need_xp(l.lv) loop l.xp:=l.xp-need_xp(l.lv); l.lv:=l.lv+1;
  perform lg(format('🏰 %s의 성이 %s레벨이 됐어요.',l.name,l.lv),false,lid); end loop;
 old:=l.hlv; l.hxp:=l.hxp+x;
 while l.hxp>=h_need(l.hlv) loop l.hlv:=l.hlv+1; end loop;
 if l.hlv/10>old/10 then perform lg(format('⭐ %s의 주인공이 Lv.%s가 됐어요.',l.name,l.hlv),false,lid); end if;
 update lords set xp=l.xp, lv=l.lv, hxp=l.hxp, hlv=l.hlv where id=lid;
end $$;

-- 장비 드롭 (확정 없음 · 전설 0.1 · 영웅 7 · 희귀 30 · 일반 62.9)
create or replace function roll_rar() returns int language sql volatile as $$
 select case when r<0.1 then 3 when r<7.1 then 2 when r<37.1 then 1 else 0 end from (select random()*100 r) s $$;
create or replace function drop_item2(lid int, p_lv int, p_grade int) returns void language plpgsql as $$
declare rar int; it jsonb; l lords; slot text;
begin
 if p_grade is null and random()>.35+p_lv*.03 then return; end if;
 rar:=coalesce(p_grade, roll_rar());
 slot:=(array['head','chest','arms','legs','weapon','shield','neck','ear','ring'])[1+floor(random()*9)::int];
 it:=mk_item(slot,p_lv,rar); select * into l from lords where id=lid;
 if jsonb_array_length(l.hero->'bag')>=20 then update lords set food=food+20+p_lv*10*(rar+1) where id=lid; return; end if;
 update lords set hero=jsonb_set(hero,'{bag}',jsonb_build_array(it)||(hero->'bag')) where id=lid;
 if rar=3 then perform bump(lid,'legend',1); end if;
 if rar>=2 then perform lg(format('🎁 %s이(가) [%s] %s을(를) 얻었어요.',l.name,(array['일반','희귀','영웅','전설'])[rar+1],it->>'name'),rar>=3,lid); end if;
end $$;

-- ===== 저주 =====
-- 산적 떼(4~6) 녹슨 칼날, 동굴 곰(7~9) 출혈, 망령 기사단(10~12) 공포, 고룡(13+) 굶주림, 불탄 망자 아무거나. 3시간.
create or replace function curse_name(k text) returns text language sql immutable as $$
 select case k when 'rust' then '🟤 녹슨 칼날' when 'bleed' then '🩸 출혈' when 'fear' then '😱 공포' when 'hunger' then '🍂 굶주림' end $$;
create or replace function maybe_curse(lid int, mlv int, mmin boolean) returns void language plpgsql as $$
declare l lords; k text;
begin
 select * into l from lords where id=lid;
 if mlv<4 or newbie(l) or random()>=.12 then return; end if;
 if l.curse is not null and (l.curse->>'until')::timestamptz>now() then return; end if;
 if l.ward then update lords set ward=false where id=lid; perform lg(format('🛡️ %s의 수호 물약이 저주를 막았어요.',l.name),false,lid); return; end if;
 k:=case when mmin then (array['rust','bleed','fear','hunger'])[1+floor(random()*4)::int] when mlv<=6 then 'rust' when mlv<=9 then 'bleed' when mlv<=12 then 'fear' else 'hunger' end;
 update lords set curse=jsonb_build_object('k',k,'until',now()+interval '3 hours') where id=lid;
end $$;
-- 약점 행동으로 풀기: 녹슨 칼날=건물 올리기, 출혈=병사 훈련, 공포=땅 차지·빼앗기, 굶주림=사냥 이기기
create or replace function cure(lid int, act text) returns void language sql as $$
 update lords set curse=null where id=lid and curse is not null and curse->>'k'=case act when 'build' then 'rust' when 'train' then 'bleed' when 'land' then 'fear' when 'hunt' then 'hunger' end $$;

-- ===== 칭호 =====
create or replace function ach_list() returns table(k text, nm text, tier text, ck text, need int) language sql immutable as $$
 values ('h1','숲의 사냥꾼','b','hunt',10),('h2','늑대 잡이','s','hunt',50),('h3','괴물 사냥꾼','g','hunt',200),('h4','전설의 사냥꾼','d','hunt',1000),
  ('c1','개척자','b','claim',10),('c2','영지 확장자','s','claim',30),('c3','대영주','g','claim',80),
  ('w1','첫 정복','b','win',5),('w2','정복자','s','win',30),('w3','피의 군주','g','win',100),
  ('r1','약탈자','b','raid',1),('r2','성 파괴자','s','raid',10),('r3','공포의 군주','d','raid',50),
  ('b1','주춧돌','b','build',5),('b2','건축의 달인','s','build',20),('b3','위대한 건설자','g','build',50),
  ('l1','성주','b','lv',5),('l2','견고한 성','s','lv',10),('l3','철옹성','g','lv',15),('l4','왕국의 기둥','d','lv',20),
  ('e1','떠오르는 영웅','b','hlv',10),('e2','이름난 영웅','s','hlv',30),('e3','전설의 영웅','g','hlv',60),('e4','살아있는 신화','d','hlv',100),
  ('d1','버티는 자','b','defend',5),('d2','불굴의 성벽','s','defend',30),('d3','함락되지 않는 성','g','defend',100),
  ('a1','가문의 칼날','s','rally',1),('a2','가문의 영웅','g','rally',5),
  ('g1','부유한 영주','b','gold',1000),('g2','황금 영주','g','gold',10000),
  ('p1','성실한 영주','b','perfect',1),('p2','일주일의 맹세','s','streak',7),('p3','한 달의 맹세','g','streak',30),
  ('u1','첫 강화','b','up',1),('u2','+7의 무게','g','up7',1),('u3','+10 명장','d','up10',1),
  ('x1','검을 찾은 자','r','sword',1),('x2','전설을 손에 쥔 자','r','legend',1),('x3','마신과 맞선 자','r','dmg',1000),('x4','봉인자','r','seal',1) $$;
create or replace function check_ach(lid int) returns void language plpgsql as $$
declare l lords; a record; v int; got jsonb:='[]'; g int:=0;
begin
 select * into l from lords where id=lid;
 for a in select * from ach_list() loop
  if l.ach ? a.k then continue; end if;
  v:=case a.ck when 'lv' then l.lv when 'hlv' then l.hlv when 'streak' then l.streak when 'dmg' then l.dmg else coalesce((l.cnt->>a.ck)::int,0) end;
  if v>=a.need then got:=got||to_jsonb(a.k); g:=g+case a.tier when 'b' then 5 when 's' then 15 when 'g' then 30 else 60 end;
   if a.tier in('g','d','r') then perform lg(format('🏅 %s이(가) 칭호 「%s」을(를) 얻었어요.',l.name,a.nm),a.tier in('d','r'),lid); end if;
  end if;
 end loop;
 if jsonb_array_length(got)>0 then update lords set ach=ach||got, gold=gold+g, title=coalesce(title,got->>0) where id=lid; end if;
end $$;
create or replace function do_title(p_secret uuid, p_k text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords;
begin
 lid:=lord_of(p_secret); select * into l from lords where id=lid;
 if p_k is not null and p_k<>'' and not (l.ach ? p_k) then return '아직 없는 칭호예요.'; end if;
 update lords set title=nullif(p_k,'') where id=lid; return '';
end $$;

-- ===== 상점 · 대장간 =====
create or replace function do_buy(p_secret uuid, p_k text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; p int;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 p:=case p_k when 'hp20' then 50 when 'hp50' then 110 when 'clean' then 80 when 'ward' then 100 end;
 if p is null then return '없는 물건이에요.'; end if;
 if l.gold<p then return '골드가 모자라요.'; end if;
 update lords set gold=gold-p, pot=jsonb_set(pot,array[p_k],to_jsonb(coalesce((pot->>p_k)::int,0)+1)) where id=lid; return '';
end $$;
create or replace function do_use(p_secret uuid, p_k text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; mx int; hp int; inj boolean;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 if coalesce((l.pot->>p_k)::int,0)<=0 then return '물약이 없어요.'; end if;
 mx:=hst(l,'hp'); hp:=(l.hero->>'hp')::int; inj:=coalesce((l.hero->>'inj_until')::timestamptz>now(),false);
 if p_k='hp20' then
  if inj then return '부상 중엔 큰 체력 물약이 필요해요.'; end if;
  if hp>=mx then return '체력이 가득 차 있어요.'; end if;
  update lords set hero=jsonb_set(hero,'{hp}',to_jsonb(least(mx,hp+round(mx*.2)::int))) where id=lid;
 elsif p_k='hp50' then
  if hp>=mx and not inj then return '체력이 가득 차 있어요.'; end if;
  update lords set hero=(hero-'inj_until')||jsonb_build_object('hp',least(mx,greatest(hp,0)+round(mx*.5)::int)) where id=lid;
 elsif p_k='clean' then
  if not (l.curse is not null and (l.curse->>'until')::timestamptz>now()) then return '지금 걸린 저주가 없어요.'; end if;
  update lords set curse=null where id=lid;
 elsif p_k='ward' then
  if l.ward then return '이미 수호 물약을 마셨어요.'; end if;
  update lords set ward=true where id=lid;
 else return '없는 물약이에요.'; end if;
 update lords set pot=jsonb_set(pot,array[p_k],to_jsonb((pot->>p_k)::int-1)) where id=lid; return '';
end $$;
-- 대장간: 무작위 120 · 부위 지정 180 골드 · 20번째까지 영웅 이상이 안 나오면 20번째는 영웅 확정(천장)
create or replace function do_forge(p_secret uuid, p_slot text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; cost int; rar int; slot text; it jsonb;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 slot:=nullif(p_slot,'');
 if slot is not null and slot not in('head','chest','arms','legs','weapon','shield','neck','ear','ring') then return '없는 부위예요.'; end if;
 cost:=case when slot is null then 120 else 180 end;
 if l.gold<cost then return '골드가 모자라요.'; end if;
 if jsonb_array_length(l.hero->'bag')>=20 then return '가방이 가득 찼어요.'; end if;
 rar:=roll_rar(); if rar<2 and l.forge_n+1>=20 then rar:=2; end if;
 if slot is null then slot:=(array['head','chest','arms','legs','weapon','shield','neck','ear','ring'])[1+floor(random()*9)::int]; end if;
 it:=mk_item(slot,greatest(l.lv,l.hlv/3),rar);
 update lords set gold=gold-cost, forge_n=case when rar>=2 then 0 else forge_n+1 end, hero=jsonb_set(hero,'{bag}',jsonb_build_array(it)||(hero->'bag')) where id=lid;
 if rar=3 then perform bump(lid,'legend',1); perform check_ach(lid); end if;
 if rar>=2 then perform lg(format('⚒️ %s이(가) 대장간에서 [%s] %s을(를) 만들었어요.',l.name,(array['일반','희귀','영웅','전설'])[rar+1],it->>'name'),rar>=3,lid); end if;
 return format('⚒️ [%s] %s',(array['일반','희귀','영웅','전설'])[rar+1],it->>'name');
end $$;

-- ===== 정산 (저주 반영) =====
create or replace function settle(lid int) returns void language plpgsql as $$
declare l lords; m int; g int; pl int; mi int; hp int; mx int; cap int; iv int; fm numeric; rg numeric;
begin
 select * into l from lords where id=lid for update;
 m:=floor(extract(epoch from now()-l.upd)/60);
 fm:=case when cursed(l,'hunger') then .5 else 1 end; rg:=case when cursed(l,'bleed') then .5 else 1 end;
 if m>0 then
  select count(*) filter(where kind='plain'), count(*) filter(where kind='mine') into pl,mi from tiles where lord=lid;
  cap:=troop_cap(l);
  l.food:=l.food+floor(m*(2+3*(l.b->>'farm')::int+floor(pl*.5)::int+case when l.hero->>'cls'='builder' then 3 else 0 end)*fm)::int;
  l.iron:=l.iron+m*2*mi;
  if l.troops<cap then l.troops:=least(cap,l.troops+m*(1+(l.b->>'barracks')::int+case when l.hero->>'cls'='healer' then 2 else 0 end)); end if;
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

-- ===== 접속 확인 + 복귀 보상 (7일 넘게 쉬면 잃은 것 알려 주고 3일 동안 경험치·골드 1.5배) =====
create or replace function lord_of(p_secret uuid) returns int language plpgsql as $$
declare lid int; l lords; n int;
begin
 select lord_id into lid from lord_keys where secret=p_secret;
 if lid is null then raise exception '영주를 찾을 수 없어요'; end if;
 select * into l from lords where id=lid; select count(*) into n from tiles where lord=lid;
 if l.last_seen<now()-interval '7 days' then
  update lords set ret_until=now()+interval '3 days', away=jsonb_build_object('at',now(),'days',floor(extract(epoch from now()-l.last_seen)/86400),'lost',greatest(0,l.seen_tiles-n)) where id=lid;
  perform lg(format('🕯️ %s이(가) 오랜만에 돌아왔어요.',l.name),false,lid);
 end if;
 update lords set last_seen=now(), seen_tiles=n where id=lid;
 return lid;
end $$;

create or replace function take_sword(lid int, tid int) returns void language plpgsql as $$
declare t tiles; l lords; w world;
begin
 select * into t from tiles where id=tid; select * into w from world where id=1;
 if not (t.hid or t.sword) then return; end if;
 update tiles set hid=false, sword=false where id=tid;
 update lords set swords=swords+1, shield_until=case when w.act=1 then null else shield_until end where id=lid returning * into l;
 perform bump(lid,'sword',1); perform add_gold(lid,30);
 if t.hid then perform lg(format('🗡️ %s(%s)이(가) 숨겨진 검을 찾았어요! 이제 모두가 이 영주를 볼 수 있어요.',l.name,hname(l.h)),true,lid);
 else perform lg(format('🗡️ %s(%s)이(가) 떨어진 검을 주웠어요.',l.name,hname(l.h)),true,lid); end if;
 perform check_nine(l.h);
end $$;


-- ===== 장비 강화 (+1~+10) : 강화 1번마다 장비 능력치 +10% =====
create or replace function eq_st(l lords, k text) returns int language sql stable as $$
 select coalesce(sum(round((v->'st'->>k)::int*(1+.1*coalesce((v->>'up')::int,0)))),0)::int from jsonb_each(l.hero->'eq') e(s,v) where jsonb_typeof(v)='object' $$;
create or replace function up_rate(n int) returns int language sql immutable as $$ select (array[100,95,90,80,70,60,50,40,30,20])[n+1] $$;
create or replace function up_cost(n int, rar int) returns int language sql immutable as $$ select 20*(n+1)*(rar+1) $$;
-- 실패하면 골드만 사라지고 장비는 그대로(부서지지 않음). 대장간 건물 1단계마다 성공률 +2%.
create or replace function do_enhance(p_secret uuid, p_slot text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; it jsonb; n int; c int; rate int; ok boolean;
begin
 lid:=lord_of(p_secret); select * into l from lords where id=lid;
 it:=l.hero->'eq'->p_slot; if jsonb_typeof(it) is distinct from 'object' then return '장착한 장비만 강화할 수 있어요.'; end if;
 n:=coalesce((it->>'up')::int,0); if n>=10 then return '이미 +10이에요.'; end if;
 c:=up_cost(n,(it->>'rar')::int); if l.gold<c then return '골드가 모자라요.'; end if;
 rate:=least(100,up_rate(n)+2*(l.b->>'smith')::int); ok:=random()*100<rate;
 update lords set gold=gold-c where id=lid;
 if not ok then return format('🔨 강화 실패… (성공 확률 %s%%) 장비는 그대로예요.',rate); end if;
 update lords set hero=jsonb_set(hero,array['eq',p_slot,'up'],to_jsonb(n+1)) where id=lid;
 perform bump(lid,'up',1); if n+1>=7 then perform bump(lid,'up7',1); end if; if n+1>=10 then perform bump(lid,'up10',1);
  perform lg(format('🔨 %s이(가) %s을(를) +10까지 강화했어요!',l.name,it->>'name'),true,lid); end if;
 perform check_ach(lid);
 return format('🔨 강화 성공! %s +%s',it->>'name',n+1);
end $$;

-- ===== 직업 스킬 (1시간에 한 번) =====
-- 기사 방패의 맹세: 30분 성 방어 +50% · 궁사 화살비: 다음 공격 힘 +60% · 건축가 긴급 공사: 다음 건물 비용 절반 · 보조사 치유의 빛: 주인공 체력 가득, 병사 +30%
create or replace function def_m(l lords) returns numeric language sql stable as $$
 select (1+0.15*(l.b->>'wall')::int+case when l.hero->>'cls'='knight' then .15 else 0 end)
  *case when l.buff->>'k'='guard' and (l.buff->>'until')::timestamptz>now() then 1.5 else 1 end $$;
create or replace function do_skill(p_secret uuid) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; c text;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid; c:=l.hero->>'cls';
 if l.sk_at>now()-interval '1 hour' then return format('스킬은 %s분 뒤에 다시 쓸 수 있어요.',ceil(extract(epoch from l.sk_at+interval '1 hour'-now())/60)); end if;
 if c='knight' then update lords set buff=jsonb_build_object('k','guard','until',now()+interval '30 minutes') where id=lid;
 elsif c='archer' then update lords set buff=jsonb_build_object('k','volley') where id=lid;
 elsif c='builder' then update lords set buff=jsonb_build_object('k','repair') where id=lid;
 else
  if coalesce((l.hero->>'inj_until')::timestamptz>now(),false) then return '부상 중엔 쓸 수 없어요.'; end if;
  update lords set hero=jsonb_set(hero,'{hp}',to_jsonb(hst(l,'hp'))), troops=least(troop_cap(l),round(troops*1.3)) where id=lid;
 end if;
 update lords set sk_at=now() where id=lid;
 return case c when 'knight' then '🛡️ 방패의 맹세! 30분 동안 성 방어 +50%' when 'archer' then '🏹 화살비 준비! 다음 공격 힘 +60%' when 'builder' then '🔨 긴급 공사! 다음 건물 비용 절반' else '💚 치유의 빛! 주인공 체력 가득, 병사 +30%' end;
end $$;

-- ===== 오늘의 의뢰 (루틴 RPG의 퀘스트) : 매일 3개, 다 하면 퍼펙트 데이 =====
create or replace function today_kst() returns text language sql stable as $$ select to_char(now() at time zone 'Asia/Seoul','YYYY-MM-DD') $$;
create or replace function ensure_quest(lid int) returns void language plpgsql as $$
declare l lords; d text; pool text[]:=array['hunt','hunt5','claim','build','train','win']; ns int[]:=array[5,2,2,1,1,1]; q jsonb:='[]'; i int; pick int[]:='{}';
begin
 select * into l from lords where id=lid; d:=today_kst();
 if l.quest is not null and l.quest->>'d'=d then return; end if;
 pick:=array[1]; -- 사냥은 매일
 while array_length(pick,1)<3 loop i:=2+floor(random()*5)::int; if not i=any(pick) then pick:=pick||i; end if; end loop;
 foreach i in array pick loop q:=q||jsonb_build_array(jsonb_build_array(pool[i],ns[i],0)); end loop;
 update lords set quest=jsonb_build_object('d',d,'q',q,'done',false) where id=lid;
end $$;
create or replace function qtick(lid int, k text, n int) returns void language plpgsql as $$
declare l lords; q jsonb; i int; all_ok boolean:=true; e jsonb; y text;
begin
 perform ensure_quest(lid); select * into l from lords where id=lid; q:=l.quest->'q';
 if (l.quest->>'done')::boolean then return; end if;
 for i in 0..jsonb_array_length(q)-1 loop e:=q->i;
  if e->>0=k then q:=jsonb_set(q,array[i::text,'2'],to_jsonb(least((e->>1)::int,(e->>2)::int+n))); end if;
  if (q->i->>2)::int<(q->i->>1)::int then all_ok:=false; end if;
 end loop;
 update lords set quest=jsonb_set(jsonb_set(quest,'{q}',q),'{done}',to_jsonb(all_ok)) where id=lid;
 if all_ok then
  y:=to_char((now() at time zone 'Asia/Seoul')-interval '1 day','YYYY-MM-DD');
  update lords set streak=case when cnt->>'pd'=y then streak+1 else 1 end, cnt=jsonb_set(cnt,'{pd}',to_jsonb(today_kst())) where id=lid;
  perform bump(lid,'perfect',1); perform add_gold(lid,30); perform gain_xp(lid,50+l.hlv*5);
  perform drop_item2(lid,greatest(l.lv,l.hlv/3),roll_rar()); -- 의뢰 보상 상자: 장비 1개(등급은 드롭과 같은 확률)
  perform check_ach(lid);
 end if;
end $$;
create or replace function do_me(p_secret uuid) returns int language plpgsql security definer set search_path=public as $$
declare lid int; begin lid:=lord_of(p_secret); perform settle(lid); perform ensure_quest(lid); return lid; end $$;

-- ===== 행동 =====
create or replace function do_act(p_secret uuid, p_tile int) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; t tiles; g record; w world; a numeric; ar numeric; win boolean; lft numeric; o lords; before int;
 mlv int; xm numeric; lm numeric; gx int; fd int; ir int; p int; fl int; il int; d int; hdmg int; hp int; heal int; x record; wkey text; crit boolean:=false; rv int:=1;
begin
 lid:=lord_of(p_secret); perform settle(lid);
 select * into t from tiles where id=p_tile; if t is null then return '없는 칸이에요.'; end if;
 if t.lord is not null and t.lord<>lid then perform settle(t.lord); end if;
 select * into w from world where id=1; if w.over is not null then return '시즌이 끝났어요.'; end if;
 select * into g from target_of(lid,p_tile);
 select * into l from lords where id=lid;
 if g.k is null then return '그 칸은 칠 수 없어요.'; end if;
 if g.k='shield' then return '보호막이 있는 영주예요.'; end if;
 if l.st<g.cost then return '행동력이 모자라요.'; end if;
 if g.k<>'claim' and l.troops<5 and not hero_up(l) then return '병사가 모자라요.'; end if;
 if g.k='claim' and (select count(*) from tiles where lord=lid)>=tile_cap(l) then return format('땅은 %s칸까지예요. 성 레벨을 올리세요.',tile_cap(l)); end if;
 update lords set st=st-g.cost, st_at=case when st>=10 then now() else st_at end where id=lid;
 before:=l.troops;
 if g.k='claim' then update tiles set lord=lid where id=p_tile; perform gain_xp(lid,3); perform add_gold(lid,1); perform bump(lid,'claim',1); perform add_sk(lid,'int',1); perform cure(lid,'land'); perform qtick(lid,'claim',1);
  perform take_sword(lid,p_tile); perform check_ach(lid); return ''; end if;
 a:=l.troops*atk_m(l)+hero_atk(l);
 if l.buff->>'k'='volley' then a:=a*1.6; update lords set buff=null where id=lid; end if;
 if random()<(.05+(case when l.hero->>'cls'='archer' then .10 else 0 end)) then a:=a*1.5; crit:=true; end if;
 if g.k='demon' then
  d:=round(a*(0.6+random()*.4)*(1+.5*l.swords)*1.5);
  update world set demon_hp=demon_hp-d where id=1 returning * into w;
  update lords set dmg=dmg+d, troops=troops/2 where id=lid;
  perform gain_xp(lid,d/20); perform add_gold(lid,d/50); perform add_sk(lid,'str',2); perform add_sk(lid,'rom',2);
  perform lg(format('%s이(가) 마신에게 %s 피해를 줬어요.',l.name,d),false,lid);
  if w.demon_hp<=0 then update world set over='seal' where id=1;
   update lords set cnt=jsonb_set(cnt,'{seal}','1') where dmg>0;
   perform lg('✨ 아홉 가문이 힘을 합쳐 마신을 다시 봉인했어요!',true); end if;
 else
  if g.k='sword' then a:=rally_pow(l); end if;
  if g.k in('tile','castle','sword') then select * into o from lords where id=t.lord; a:=a*bal_m(l,o); if hs_rival(l.h,o.h) then rv:=2; end if; end if;
  ar:=a*(0.85+random()*.3);
  win:=ar>g.def; lft:=case when win then sqrt(1-power(g.def/ar,2)) else 0 end;
  if not win then
   if g.k='sword' then update lords set troops=round(troops*.75) where h=l.h and alive and id<>lid; end if;
   update lords set troops=round(troops*.35) where id=lid;
   if g.k='castle' then update lords set troops=round(troops*.8) where id=t.lord; end if;
   if g.k in('sword','castle','tile') then
    perform bump(t.lord,'defend',1); perform add_sk(t.lord,'mnd',2); perform check_ach(t.lord);
    if g.k='sword' then select * into o from lords where id=t.lord;
     update lords set sk=jsonb_set(sk,'{rom}',to_jsonb(coalesce((sk->>'rom')::int,0)+2)) where h=o.h and alive and id<>o.id; end if;
    perform lg(format('%s의 공격이 실패했어요.',l.name),g.k='sword',lid); end if;
   if g.k='hunt' then perform maybe_curse(lid,t.mon_lv,t.mon_min); end if;
  else
   update lords set troops=greatest(0,round(troops*lft)) where id=lid;
   if g.k='sword' then update lords set troops=greatest(0,round(troops*(1-(1-lft)*.6))) where h=l.h and alive and id<>lid; end if;
   if g.k in('tile','castle') then update lords set shield_until=null where id=lid; end if;
   if g.k='hunt' then
    mlv:=t.mon_lv; xm:=1+eq_st(l,'xp')/100.0; lm:=1+(eq_st(l,'loot')+2*skl(l,'rom'))/100.0;
    gx:=round((10+mlv*mlv*4)*xm); fd:=round(mlv*25*lm); ir:=round(mlv*6*lm);
    update lords set food=food+fd, iron=iron+ir where id=lid; perform gain_xp(lid,gx);
    perform add_gold(lid,round(mlv*2*lm)::int); perform bump(lid,'hunt',1); perform add_sk(lid,'str',1+mlv/3); perform cure(lid,'hunt'); perform qtick(lid,'hunt',1); if mlv>=5 then perform qtick(lid,'hunt5',1); end if;
    wkey:=to_char(now() at time zone 'Asia/Seoul','IYYY-IW');
    update lords set wk=case when wk->>'w'=wkey then jsonb_set(wk,'{n}',to_jsonb((wk->>'n')::int+1)) else jsonb_build_object('w',wkey,'n',1) end where id=lid;
    update tiles set mon_lv=null, mon_min=false, mon_guard=false where id=p_tile;
    perform drop_item2(lid, mlv, null);
    perform maybe_curse(lid,mlv,t.mon_min);
    perform take_sword(lid,p_tile);
   elsif g.k='tile' then
    select * into o from lords where id=t.lord;
    update tiles set lord=case when (select count(*) from tiles where lord=lid)<tile_cap(l) then lid else null end where id=p_tile;
    perform gain_xp(lid,15*rv*case when war_time() then 2 else 1 end); perform add_gold(lid,5*rv);
    perform bump(lid,'win',1); perform add_sk(lid,'str',3); perform cure(lid,'land'); perform qtick(lid,'win',1);
    perform lg(format('%s이(가) %s의 땅을 빼앗았어요.',l.name,o.name),false,lid);
   elsif g.k='castle' then
    select * into o from lords where id=t.lord; p:=100+150*(o.b->>'store')::int;
    fl:=round(greatest(0,o.food-p)*.3); il:=round(greatest(0,o.iron-p)*.3);
    update lords set food=food-fl, iron=iron-il, troops=0, shield_until=now()+interval '30 minutes' where id=o.id;
    update lords set food=food+fl, iron=iron+il where id=lid;
    perform gain_xp(lid,(30+o.lv*10)*rv*case when war_time() then 2 else 1 end); perform add_gold(lid,(20+o.lv*2)*rv);
    perform bump(lid,'win',1); perform bump(lid,'raid',1); perform add_sk(lid,'str',3); perform qtick(lid,'win',1);
    perform lg(format('%s이(가) %s의 성을 털었어요! 식량 %s, 철 %s 약탈.',l.name,o.name,fl,il),true,lid);
   elsif g.k='sword' then
    select * into o from lords where id=t.lord; p:=100+150*(o.b->>'store')::int; fl:=round(greatest(0,o.food-p)*.3);
    update lords set troops=0, swords=swords-1, food=food-fl where id=o.id;
    update lords set swords=swords+1, shield_until=null, food=food+fl where id=lid;
    perform add_gold(lid,50*rv);
    for x in select id from lords where h=l.h and alive loop perform gain_xp(x.id,80*rv*case when war_time() then 2 else 1 end);
     perform bump(x.id,'rally',1); perform add_sk(x.id,'rom',5); perform add_gold(x.id,10); perform check_ach(x.id); end loop;
    perform lg(format('⚔️ %s 가문이 집결해 %s의 성을 무너뜨리고 검을 빼앗았어요! (%s 검 %s자루)',hname(l.h),o.name,hname(l.h),(select sum(swords) from lords where h=l.h)),true,lid);
    perform check_nine(l.h);
   end if;
  end if;
 end if;
 -- 주인공 부상 (초보자 7일은 절반)
 select * into l from lords where id=lid;
 if g.k<>'claim' and hero_up(l) then
  hdmg:=greatest(2,round(least(2,greatest(.05,(case when g.k='demon' then 2500 else g.def end)/greatest(a,1)))*45*(0.7+random()*.6)-hst(l,'def')*.6));
  if newbie(l) then hdmg:=greatest(1,hdmg/2); end if;
  hp:=(l.hero->>'hp')::int-hdmg;
  if hp<=0 then update lords set hero=hero||jsonb_build_object('hp',0,'inj_until',now()+interval '20 minutes') where id=lid;
   perform lg(format('🤕 %s이(가) 크게 다쳤어요. 20분 동안 싸움에 못 나가요.',l.name),false,lid);
  else update lords set hero=jsonb_set(hero,'{hp}',to_jsonb(hp)) where id=lid; end if;
 end if;
 if l.hero->>'cls'='healer' and l.troops<before then heal:=round((before-l.troops)*.3); update lords set troops=troops+heal where id=lid; end if;
 perform check_ach(lid);
 return case when crit then '💥 치명타! 힘이 1.5배로 들어갔어요.' else '' end;
end $$;

create or replace function do_build(p_secret uuid, p_b text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; n int; f int; i int; bf int; bi int; disc numeric;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 if p_b not in('farm','barracks','smith','wall','store') then return '없는 건물이에요.'; end if;
 n:=(l.b->>p_b)::int; if n>=l.lv then return '성 레벨보다 높게 지을 수 없어요.'; end if;
 bf:=case p_b when 'farm' then 40 when 'barracks' then 60 when 'smith' then 40 when 'wall' then 60 else 50 end;
 bi:=case p_b when 'smith' then 20 when 'wall' then 15 else 0 end;
 disc:=bdisc(l)*case when l.buff->>'k'='repair' then .5 else 1 end;
 f:=round(round(bf*power(n+1,1.6))*disc); i:=round(round(bi*power(n+1,1.6))*disc);
 if l.food<f or l.iron<i then return '자원이 모자라요.'; end if;
 update lords set food=food-f, iron=iron-i, b=jsonb_set(b,array[p_b],to_jsonb(n+1)), buff=case when buff->>'k'='repair' then null else buff end where id=lid;
 perform qtick(lid,'build',1); perform gain_xp(lid,10+n*8); perform bump(lid,'build',1); perform add_sk(lid,'int',2+n); perform cure(lid,'build'); perform check_ach(lid); return '';
end $$;

create or replace function do_train(p_secret uuid, p_n int) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; n int;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 n:=least(p_n,troop_cap(l)-l.troops,l.food/2);
 if n<=0 then return case when l.troops>=troop_cap(l) then '병사가 가득 찼어요.' else '식량이 모자라요.' end; end if;
 update lords set troops=troops+n, food=food-n*2 where id=lid;
 perform add_sk(lid,'mnd',greatest(1,n/20)); perform cure(lid,'train'); perform qtick(lid,'train',1); return '';
end $$;

-- 신규 영주: 보호막 7일
create or replace function do_join(p_name text, p_house int, p_cls text, p_face text) returns json language plpgsql security definer set search_path=public as $$
declare v_c int; lid int; s uuid; v_hero jsonb; first text;
begin
 p_name:=left(trim(coalesce(p_name,'')),12); if p_name='' then p_name:='이름 없는 영주'; end if;
 if p_house<0 or p_house>8 then raise exception '없는 가문'; end if;
 if p_cls not in('knight','archer','builder','healer') then raise exception '없는 직업'; end if;
 if (select count(*) from lords)>=2000 then raise exception '이번 시즌은 자리가 가득 찼어요'; end if;
 select a.id into v_c from tiles a where a.region=p_house and a.kind='plain' and a.lord is null and not a.ash and not a.hid and a.dcap between 2 and 9
  and not exists(select 1 from tiles b where b.kind='castle' and hd(a.c,a.r,b.c,b.r)<3) order by random() limit 1;
 if v_c is null then select a.id into v_c from tiles a where a.kind='plain' and a.lord is null and not a.ash and not a.hid order by random() limit 1; end if;
 first:=case p_cls when 'knight' then 'shield' when 'archer' then 'arms' when 'builder' then 'head' else 'neck' end;
 v_hero:=jsonb_build_object('cls',p_cls,'face',left(coalesce(p_face,'🧔'),4),'hp',base_st(p_cls,'hp'),
  'eq',jsonb_build_object('head',null,'chest',null,'arms',null,'legs',null,'weapon',mk_item('weapon',1,0),'shield',null,'neck',null,'ear',null,'ring1',null,'ring2',null),
  'bag',jsonb_build_array(mk_item(first,1,0)));
 insert into lords(name,h,castle,hero,shield_until,pot) values(p_name,p_house,v_c,v_hero,now()+interval '7 days','{"hp20":2}') returning id into lid;
 insert into lord_keys(lord_id) values(lid) returning secret into s;
 update tiles set kind='castle', lord=lid, mon_lv=null, mon_min=false where id=v_c;
 update tiles set lord=lid, mon_lv=null where id in (select x from unnest((select nb from tiles where id=v_c)) x join tiles y on y.id=x where y.kind='plain' and y.lord is null and not y.hid and not y.ash limit 3);
 update tiles set mon_lv=1+floor(random()*2)::int where id in (select y.id from tiles y, tiles cc where cc.id=v_c and hd(y.c,y.r,cc.c,cc.r) between 2 and 3 and y.lord is null and y.mon_lv is null and y.kind='plain' and not y.hid and random()<.4);
 update lords set seen_tiles=(select count(*) from tiles where lord=lid) where id=lid;
 perform join_bonus(lid,p_house);
 perform lg(format('%s 가문에 새 영주 %s이(가) 성을 세웠어요.',hname(p_house),p_name),false,lid);
 return json_build_object('id',lid,'secret',s);
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function do_act(uuid,int), do_build(uuid,text), do_train(uuid,int), do_equip(uuid,bigint), do_unequip(uuid,text), do_salvage(uuid,bigint), do_me(uuid), do_join(text,int,text,text),
 do_title(uuid,text), do_buy(uuid,text), do_use(uuid,text), do_forge(uuid,text), do_enhance(uuid,text), do_skill(uuid) to anon, authenticated;
