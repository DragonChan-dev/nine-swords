-- ===== 대상 판정 =====
create or replace function help_def(o lords) returns numeric language sql stable as $$
 select coalesce(sum(x.troops*.25*def_m(x)),0) from lords x where x.h=o.h and x.id<>o.id and x.alive $$;
create or replace function sword_def(o lords) returns int language sql stable as $$
 select round((o.troops*def_m(o)+hero_def(o)+help_def(o)+10)*case when war_time() then .5 else 1 end)::int $$;
create or replace function rally_pow(l lords) returns numeric language sql stable as $$
 select coalesce(sum(case when x.id=l.id then x.troops else x.troops*.6 end*atk_m(x)),0)+hero_atk(l) from lords x where x.h=l.h and x.alive $$;

create or replace function target_of(lid int, tid int, out k text, out def int, out cost int) language plpgsql stable as $$
declare l lords; t tiles; o lords; w world;
begin
 select * into l from lords where id=lid; select * into t from tiles where id=tid; select * into w from world where id=1;
 k:=null; def:=0; cost:=1;
 if w.demon_tile=tid then
  if exists(select 1 from tiles n where n.id=any(t.nb) and n.lord=lid) then k:='demon'; end if; return; end if;
 if t.ash or t.lord=lid or t.kind='capital' then return; end if;
 if t.kind='castle' then select * into o from lords where id=t.lord;
  if o.swords>0 and o.h<>l.h and w.act=1 then
   if exists(select 1 from tiles n join lords x on x.id=n.lord where n.id=any(t.nb) and x.h=l.h) then k:='sword'; def:=sword_def(o); cost:=2; end if;
   return; end if; end if;
 if not exists(select 1 from tiles n where n.id=any(t.nb) and n.lord=lid) then return; end if;
 if t.mon_lv is not null then k:='hunt'; def:=mon_pow(t.mon_lv); return; end if;
 if t.lord is null then k:='claim'; return; end if;
 select * into o from lords where id=t.lord;
 if o.h=l.h then return; end if;
 if o.shield_until>now() then k:='shield'; cost:=0; return; end if;
 if t.kind='castle' then k:='castle'; def:=round(o.troops*def_m(o)+hero_def(o))::int+10; return; end if;
 k:='tile'; def:=10+o.lv*6;
end $$;

create or replace function check_nine(h int) returns void language plpgsql as $$
begin
 if (select act from world where id=1)=1 and (select coalesce(sum(swords),0) from lords where lords.h=check_nine.h)>=9 then perform awaken(); end if;
end $$;

create or replace function take_sword(lid int, tid int) returns void language plpgsql as $$
declare t tiles; l lords; w world;
begin
 select * into t from tiles where id=tid; select * into w from world where id=1;
 if not (t.hid or t.sword) then return; end if;
 update tiles set hid=false, sword=false where id=tid;
 update lords set swords=swords+1, shield_until=case when w.act=1 then null else shield_until end where id=lid returning * into l;
 if t.hid then perform lg(format('🗡️ %s(%s)이(가) 숨겨진 검을 찾았어요! 이제 모두가 이 영주를 볼 수 있어요.',l.name,hname(l.h)),true,lid);
 else perform lg(format('🗡️ %s(%s)이(가) 떨어진 검을 주웠어요.',l.name,hname(l.h)),true,lid); end if;
 perform check_nine(l.h);
end $$;

create or replace function relocate(lid int) returns void language plpgsql as $$
declare l lords; v_c int;
begin
 select * into l from lords where id=lid;
 select id into v_c from tiles where lord=lid and not ash and kind<>'castle' order by random() limit 1;
 if v_c is null then select id into v_c from tiles where kind='plain' and lord is null and not ash and region=l.h order by random() limit 1; end if;
 if v_c is null then select id into v_c from tiles where kind='plain' and lord is null and not ash order by random() limit 1; end if;
 if v_c is null then update lords set alive=false where id=lid; return; end if;
 update tiles set kind='castle', lord=lid, mon_lv=null where id=v_c;
 update lords set castle=v_c, troops=troops/2 where id=lid;
end $$;

create or replace function burn(tid int) returns void language plpgsql as $$
declare t tiles; o lords; n int;
begin
 select * into t from tiles where id=tid;
 if t.kind='capital' then return; end if;
 update tiles set ash=true, lord=null, mon_lv=null, kind=case when kind='castle' then 'plain' else kind end, sword=false, hid=false where id=tid;
 if t.kind='castle' then select * into o from lords where id=t.lord; perform relocate(o.id); perform lg(format('🔥 마신이 %s의 성을 불태웠어요.',o.name),true,o.id); end if;
 if t.sword then select x into n from unnest(t.nb) x join tiles y on y.id=x where not y.ash and y.kind not in('capital','castle') limit 1; if n is not null then update tiles set sword=true where id=n; end if; end if;
end $$;

create or replace function awaken() returns void language plpgsql as $$
declare w world; got int[]:='{}'; t record;
begin
 select * into w from world where id=1 for update; if w.act=2 then return; end if;
 update world set act=2, demon_tile=w.center, demon_hp=30000, demon_max=30000 where id=1;
 update lords set swords=0 where swords>0; update tiles set sword=false, hid=false where sword or hid;
 for t in select * from tiles where kind='plain' and lord is null and not ash order by random() loop
  exit when coalesce(array_length(got,1),0)>=9;
  if not exists(select 1 from tiles g where g.id=any(got) and hd(g.c,g.r,t.c,t.r)<6) then got:=got||t.id; update tiles set sword=true where id=t.id; end if;
 end loop;
 update tiles set mon_lv=least(18,greatest(4,mon_lv+3)), mon_min=true where mon_lv is not null;
 perform lg('🔥 아홉 자루의 검이 한 가문에 모이는 순간 봉인이 풀렸어요. 열 번째 문장, 마신이 깨어났어요! 검은 다시 지도에 흩어졌어요.',true);
end $$;

-- ===== 행동 =====
create or replace function lord_of(p_secret uuid) returns int language plpgsql as $$
declare lid int;
begin
 select lord_id into lid from lord_keys where secret=p_secret;
 if lid is null then raise exception '영주를 찾을 수 없어요'; end if;
 update lords set last_seen=now() where id=lid;
 return lid;
end $$;

create or replace function do_act(p_secret uuid, p_tile int) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; t tiles; g record; w world; a numeric; ar numeric; win boolean; lft numeric; o lords; before int;
 mlv int; xm numeric; lm numeric; gx int; fd int; ir int; p int; fl int; il int; d int; hdmg int; hp int; heal int; x record;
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
 if g.k='claim' then update tiles set lord=lid where id=p_tile; perform gain_xp(lid,3); perform take_sword(lid,p_tile); return ''; end if;
 a:=l.troops*atk_m(l)+hero_atk(l);
 if g.k='demon' then
  d:=round(a*(0.6+random()*.4)*(1+.5*l.swords)*1.5);
  update world set demon_hp=demon_hp-d where id=1 returning * into w;
  update lords set dmg=dmg+d, troops=troops/2 where id=lid;
  perform gain_xp(lid,d/20);
  perform lg(format('%s이(가) 마신에게 %s 피해를 줬어요.',l.name,d),false,lid);
  if w.demon_hp<=0 then update world set over='seal' where id=1; perform lg('✨ 아홉 가문이 힘을 합쳐 마신을 다시 봉인했어요!',true); end if;
 else
  if g.k='sword' then a:=rally_pow(l); end if;
  ar:=a*(0.85+random()*.3);
  win:=ar>g.def; lft:=case when win then sqrt(1-power(g.def/ar,2)) else 0 end;
  if not win then
   if g.k='sword' then update lords set troops=round(troops*.75) where h=l.h and alive and id<>lid; end if;
   update lords set troops=round(troops*.35) where id=lid;
   if g.k='castle' then update lords set troops=round(troops*.8) where id=t.lord; end if;
   if g.k in('sword','castle','tile') then perform lg(format('%s의 공격이 실패했어요.',l.name),g.k='sword',lid); end if;
  else
   update lords set troops=greatest(0,round(troops*lft)) where id=lid;
   if g.k='sword' then update lords set troops=greatest(0,round(troops*(1-(1-lft)*.6))) where h=l.h and alive and id<>lid; end if;
   if g.k in('tile','castle') then update lords set shield_until=null where id=lid; end if;
   if g.k='hunt' then
    mlv:=t.mon_lv; xm:=1+eq_st(l,'xp')/100.0; lm:=1+eq_st(l,'loot')/100.0;
    gx:=round((10+mlv*mlv*4)*xm); fd:=round(mlv*25*lm); ir:=round(mlv*6*lm);
    update lords set food=food+fd, iron=iron+ir where id=lid; perform gain_xp(lid,gx);
    update tiles set mon_lv=null, mon_min=false, mon_guard=false where id=p_tile;
    perform drop_item2(lid, mlv+case when t.hid then 3 else 0 end, case when t.hid then case when mlv>=13 then 3 else 2 end end);
    perform take_sword(lid,p_tile);
   elsif g.k='tile' then
    select * into o from lords where id=t.lord;
    update tiles set lord=case when (select count(*) from tiles where lord=lid)<tile_cap(l) then lid else null end where id=p_tile;
    perform gain_xp(lid,15*case when war_time() then 2 else 1 end);
    perform lg(format('%s이(가) %s의 땅을 빼앗았어요.',l.name,o.name),false,lid);
   elsif g.k='castle' then
    select * into o from lords where id=t.lord; p:=100+150*(o.b->>'store')::int;
    fl:=round(greatest(0,o.food-p)*.3); il:=round(greatest(0,o.iron-p)*.3);
    update lords set food=food-fl, iron=iron-il, troops=0, shield_until=now()+interval '30 minutes' where id=o.id;
    update lords set food=food+fl, iron=iron+il where id=lid;
    perform gain_xp(lid,(30+o.lv*10)*case when war_time() then 2 else 1 end);
    perform lg(format('%s이(가) %s의 성을 털었어요! 식량 %s, 철 %s 약탈.',l.name,o.name,fl,il),true,lid);
   elsif g.k='sword' then
    select * into o from lords where id=t.lord; p:=100+150*(o.b->>'store')::int; fl:=round(greatest(0,o.food-p)*.3);
    update lords set troops=0, swords=swords-1, food=food-fl where id=o.id;
    update lords set swords=swords+1, shield_until=null, food=food+fl where id=lid;
    for x in select id from lords where h=l.h and alive loop perform gain_xp(x.id,80*case when war_time() then 2 else 1 end); end loop;
    perform lg(format('⚔️ %s 가문이 집결해 %s의 성을 무너뜨리고 검을 빼앗았어요! (%s 검 %s자루)',hname(l.h),o.name,hname(l.h),(select sum(swords) from lords where h=l.h)),true,lid);
    perform check_nine(l.h);
   end if;
  end if;
 end if;
 -- 주인공 부상
 select * into l from lords where id=lid;
 if g.k<>'claim' and hero_up(l) then
  hdmg:=greatest(2,round(least(2,greatest(.05,(case when g.k='demon' then 2500 else g.def end)/greatest(a,1)))*45*(0.7+random()*.6)-hst(l,'def')*.6));
  hp:=(l.hero->>'hp')::int-hdmg;
  if hp<=0 then update lords set hero=hero||jsonb_build_object('hp',0,'inj_until',now()+interval '20 minutes') where id=lid;
   perform lg(format('🤕 %s이(가) 크게 다쳤어요. 20분 동안 싸움에 못 나가요.',l.name),false,lid);
  else update lords set hero=jsonb_set(hero,'{hp}',to_jsonb(hp)) where id=lid; end if;
 end if;
 -- 보조사 치유
 if l.hero->>'cls'='healer' and l.troops<before then heal:=round((before-l.troops)*.3); update lords set troops=troops+heal where id=lid; end if;
 return '';
end $$;

create or replace function do_build(p_secret uuid, p_b text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; n int; f int; i int; bf int; bi int; disc numeric;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 if p_b not in('farm','barracks','smith','wall','store') then return '없는 건물이에요.'; end if;
 n:=(l.b->>p_b)::int; if n>=l.lv then return '성 레벨보다 높게 지을 수 없어요.'; end if;
 bf:=case p_b when 'farm' then 40 when 'barracks' then 60 when 'smith' then 40 when 'wall' then 60 else 50 end;
 bi:=case p_b when 'smith' then 20 when 'wall' then 15 else 0 end;
 disc:=case when l.hero->>'cls'='builder' then .75 else 1 end;
 f:=round(round(bf*power(n+1,1.6))*disc); i:=round(round(bi*power(n+1,1.6))*disc);
 if l.food<f or l.iron<i then return '자원이 모자라요.'; end if;
 update lords set food=food-f, iron=iron-i, b=jsonb_set(b,array[p_b],to_jsonb(n+1)) where id=lid;
 perform gain_xp(lid,10+n*8); return '';
end $$;

create or replace function do_train(p_secret uuid, p_n int) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; n int;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid;
 n:=least(p_n,troop_cap(l)-l.troops,l.food/2);
 if n<=0 then return case when l.troops>=troop_cap(l) then '병사가 가득 찼어요.' else '식량이 모자라요.' end; end if;
 update lords set troops=troops+n, food=food-n*2 where id=lid; return '';
end $$;

create or replace function do_equip(p_secret uuid, p_item bigint) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; bag jsonb; it jsonb; k text; idx int;
begin
 lid:=lord_of(p_secret); perform settle(lid); select * into l from lords where id=lid; bag:=l.hero->'bag';
 select v, o-1 into it, idx from jsonb_array_elements(bag) with ordinality e(v,o) where (v->>'id')::bigint=p_item;
 if it is null then return '가방에 없는 장비예요.'; end if;
 k:=it->>'slot'; if k='ear' then k:=case when jsonb_typeof(l.hero->'eq'->'ear1')<>'object' then 'ear1' when jsonb_typeof(l.hero->'eq'->'ear2')<>'object' then 'ear2' else 'ear1' end; end if;
 bag:=bag-idx;
 if jsonb_typeof(l.hero->'eq'->k)='object' then bag:=jsonb_build_array(l.hero->'eq'->k)||bag; end if;
 update lords set hero=jsonb_set(jsonb_set(hero,'{bag}',bag),array['eq',k],it) where id=lid; return '';
end $$;

create or replace function do_unequip(p_secret uuid, p_slot text) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords;
begin
 lid:=lord_of(p_secret); select * into l from lords where id=lid;
 if jsonb_typeof(l.hero->'eq'->p_slot) is distinct from 'object' then return ''; end if;
 if jsonb_array_length(l.hero->'bag')>=20 then return '가방이 가득 찼어요.'; end if;
 update lords set hero=jsonb_set(jsonb_set(hero,'{bag}',jsonb_build_array(hero->'eq'->p_slot)||(hero->'bag')),array['eq',p_slot],'null') where id=lid; return '';
end $$;

create or replace function do_salvage(p_secret uuid, p_item bigint) returns text language plpgsql security definer set search_path=public as $$
declare lid int; l lords; it jsonb; idx int;
begin
 lid:=lord_of(p_secret); select * into l from lords where id=lid;
 select v, o-1 into it, idx from jsonb_array_elements(l.hero->'bag') with ordinality e(v,o) where (v->>'id')::bigint=p_item;
 if it is null then return '가방에 없는 장비예요.'; end if;
 update lords set food=food+20+(it->>'lv')::int*10*((it->>'rar')::int+1), hero=jsonb_set(hero,'{bag}',(hero->'bag')-idx) where id=lid; return '';
end $$;

create or replace function do_me(p_secret uuid) returns int language plpgsql security definer set search_path=public as $$
declare lid int; begin lid:=lord_of(p_secret); perform settle(lid); return lid; end $$;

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
  'eq',jsonb_build_object('head',null,'chest',null,'arms',null,'legs',null,'weapon',mk_item('weapon',1,0),'shield',null,'neck',null,'ear1',null,'ear2',null),
  'bag',jsonb_build_array(mk_item(first,1,0)));
 insert into lords(name,h,castle,hero,shield_until) values(p_name,p_house,v_c,v_hero,now()+interval '3 hours') returning id into lid;
 insert into lord_keys(lord_id) values(lid) returning secret into s;
 update tiles set kind='castle', lord=lid, mon_lv=null, mon_min=false where id=v_c;
 update tiles set lord=lid, mon_lv=null where id in (select x from unnest((select nb from tiles where id=v_c)) x join tiles y on y.id=x where y.kind='plain' and y.lord is null and not y.hid and not y.ash limit 3);
 update tiles set mon_lv=1+floor(random()*2)::int where id in (select y.id from tiles y, tiles cc where cc.id=v_c and hd(y.c,y.r,cc.c,cc.r) between 2 and 3 and y.lord is null and y.mon_lv is null and y.kind='plain' and not y.hid and random()<.4);
 perform lg(format('%s 가문에 새 영주 %s이(가) 성을 세웠어요.',hname(p_house),p_name),false,lid);
 return json_build_object('id',lid,'secret',s);
end $$;

-- ===== 1분 정비 =====
create or replace function world_tick() returns void language plpgsql security definer set search_path=public as $$
declare w world; l record; n int; best int; bd int; dd int; spots int[]; n_ash int; tot int; t tiles;
begin
 select * into w from world where id=1; if w is null or w.over is not null then return; end if;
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

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function do_act(uuid,int), do_build(uuid,text), do_train(uuid,int), do_equip(uuid,bigint), do_unequip(uuid,text), do_salvage(uuid,bigint), do_me(uuid), do_join(text,int,text,text) to anon, authenticated;
