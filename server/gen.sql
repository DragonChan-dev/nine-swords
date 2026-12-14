create or replace function hd(c1 int,r1 int,c2 int,r2 int) returns int language sql immutable as $$
 select greatest(abs(dx),abs(dz),abs(dx+dz)) from (select (c1-(r1-(r1&1))/2)-(c2-(r2-(r2&1))/2) as dx, r1-r2 as dz) s $$;
create or replace function gen_map(p_cols int default 48, p_rows int default 36) returns void language plpgsql security definer set search_path=public as $$
declare caps int[]:='{}'; best int; i int; cen int; maxd int; got int[]:='{}'; t record;
begin
 if exists(select 1 from tiles) then raise exception 'map exists'; end if;
 insert into tiles(id,c,r,kind,region,dcap,nb,mbase)
 select gr*p_cols+gc, gc, gr, 'plain', 0, 0,
  array(select (gr+d.dr)*p_cols+(gc+d.dc) from (values (-1,0),(1,0),(case when gr%2=1 then 0 else -1 end,-1),(case when gr%2=1 then 1 else 0 end,-1),(case when gr%2=1 then 0 else -1 end,1),(case when gr%2=1 then 1 else 0 end,1)) d(dc,dr) where gc+d.dc>=0 and gr+d.dr>=0 and gc+d.dc<p_cols and gr+d.dr<p_rows), 1
 from generate_series(0,p_rows-1) gr, generate_series(0,p_cols-1) gc;
 select id into best from tiles where c between 3 and p_cols-4 and r between 3 and p_rows-4 order by random() limit 1;
 caps:=array[best];
 for i in 2..9 loop
  select a.id into best from tiles a where a.c between 3 and p_cols-4 and a.r between 3 and p_rows-4
   order by (select min(hd(a.c,a.r,b.c,b.r)) from tiles b where b.id=any(caps))+random()*.5 desc limit 1;
  caps:=caps||best;
 end loop;
 update tiles a set region=s.reg, dcap=s.d1, kind=case when s.d2-s.d1<=1 and s.d1>=3 and random()<.3 then 'mine' else 'plain' end
 from (select a2.id, (array_agg(u.k-1 order by hd(a2.c,a2.r,b.c,b.r), random()))[1] reg,
   (array_agg(hd(a2.c,a2.r,b.c,b.r) order by hd(a2.c,a2.r,b.c,b.r)))[1] d1,
   (array_agg(hd(a2.c,a2.r,b.c,b.r) order by hd(a2.c,a2.r,b.c,b.r)))[2] d2
  from tiles a2 cross join unnest(caps) with ordinality u(cid,k) join tiles b on b.id=u.cid group by a2.id) s where s.id=a.id;
 for i in 1..9 loop update tiles set kind='capital', region=i-1, dcap=0 where id=caps[i]; end loop;
 cen:=(p_rows/2)*p_cols+p_cols/2;
 select max(hd(a.c,a.r,b.c,b.r)) into maxd from tiles a, tiles b where b.id=cen;
 update tiles a set mbase=greatest(1,round((1-hd(a.c,a.r,b.c,b.r)::numeric/maxd)*12)) from tiles b where b.id=cen;
 update tiles set mon_lv=least(15,mbase+floor(random()*3)) where kind<>'capital' and random()<.42;
 for t in select * from tiles where kind='plain' and dcap>=5 order by random() loop
  exit when coalesce(array_length(got,1),0)>=9;
  if not exists(select 1 from tiles g where g.id=any(got) and hd(g.c,g.r,t.c,t.r)<8) then
   got:=got||t.id; update tiles set hid=true, mon_guard=true, mon_lv=least(14,greatest(6,mbase)+floor(random()*3)) where id=t.id;
  end if;
 end loop;
 if (select kind from tiles where id=cen)<>'plain' then select x into cen from unnest((select nb from tiles where id=cen)) x join tiles y on y.id=x where y.kind='plain' limit 1; end if;
 insert into world(id,act,cols,rows,center) values(1,1,p_cols,p_rows,cen);
 insert into logs(msg,hi) values('새 시즌이 시작됐어요. 아홉 자루의 검이 지도 어딘가에 숨어 있다고 전해져요.',true);
end $$;
