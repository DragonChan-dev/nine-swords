-- ===== 시즌 없이 한 세계 (12-14 Chan 결정) =====
-- 마신이 봉인되거나(seal) 세상 3분의 1을 태우면(doom) 세계는 끝나지 않고 다시 1막으로 돌아감.
-- 검 9자루는 다시 수호 몬스터와 함께 숨고, 잿더미는 천천히 되살아남. 영주·레벨·장비는 그대로.
create or replace function end_cycle(k text) returns void language plpgsql as $$
declare got int[]:='{}'; t record;
begin
 update world set act=1, over=null, demon_tile=null, demon_hp=null where id=1;
 update lords set swords=0 where swords>0;
 update tiles set sword=false, hid=false, mon_guard=false where sword or hid;
 update tiles set mon_min=false where mon_min;
 for t in select * from tiles where kind='plain' and lord is null and not ash order by random() loop
  exit when coalesce(array_length(got,1),0)>=9;
  if not exists(select 1 from tiles g where g.id=any(got) and hd(g.c,g.r,t.c,t.r)<6) then
   got:=got||t.id; update tiles set hid=true, mon_guard=true, mon_lv=least(14,greatest(6,mbase)+floor(random()*3)) where id=t.id; end if;
 end loop;
 perform lg(case when k='seal' then '✨ 마신이 다시 잠들었어요. 아홉 자루의 검은 빛을 잃고 세상 곳곳으로 흩어져 숨었어요. 다시 찾아 나서세요.'
  else '🌑 마신은 세상의 3분의 1을 태우고 깊은 잠에 들었어요. 검은 다시 흩어져 숨었고, 잿더미는 천천히 되살아나요.' end,true);
end $$;
revoke execute on function end_cycle(text) from public, anon, authenticated;
