-- 단판 팀전 방 (mr_ = match room). 표는 직접 못 읽고, 아래 함수로만 드나듦.
create table if not exists public.mr_rooms(
 code text primary key, status text not null default 'lobby', cfg jsonb not null, host int not null default 0,
 ver int not null default 0, state text, deadline timestamptz, dur int not null default 30,
 created timestamptz not null default now(), updated timestamptz not null default now());
create table if not exists public.mr_seats(
 code text not null references public.mr_rooms(code), seat int not null, key uuid not null default gen_random_uuid(),
 team int not null, name text not null, cls text not null, face text not null,
 seen timestamptz not null default now(), away boolean not null default false,
 ready boolean not null default false, sver int not null default -1, slice text,
 primary key(code,seat));
create table if not exists public.mr_chat(id bigint generated always as identity primary key, code text not null, seat int not null, team int not null, lob boolean not null, s text not null, at timestamptz not null default now());
create index if not exists mr_chat_code on public.mr_chat(code,id);
create index if not exists mr_rooms_updated on public.mr_rooms(updated);
alter table public.mr_rooms enable row level security;
alter table public.mr_seats enable row level security;
alter table public.mr_chat enable row level security;
revoke all on public.mr_rooms, public.mr_seats, public.mr_chat from anon, authenticated;

create or replace function public.mr_sizes(m text) returns int[] language sql immutable set search_path='' as
$$ select case when m in ('1:1','2:2','3:3','4:4','5:5','1:1:1','2:2:2','3:3:3') then pg_catalog.string_to_array(m,':')::int[] end $$;
create or replace function public.mr_txt(s text,n int,d text) returns text language sql immutable set search_path='' as
$$ select coalesce(nullif(pg_catalog.btrim(pg_catalog.left(pg_catalog.regexp_replace(coalesce(s,''),'[<>&"''`\\[:cntrl:]]','','g'),n)),''),d) $$;
create or replace function public.mr_cls(s text) returns text language sql immutable set search_path='' as
$$ select case when s in ('knight','archer','builder','healer') then s else 'knight' end $$;

create or replace function public.mr_auth(p_code text,p_key uuid) returns public.mr_seats language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; begin
 select * into s from public.mr_seats where code=pg_catalog.upper(p_code) and key=p_key;
 if s.code is null then raise exception 'NOSEAT'; end if; return s; end $$;

-- 빈자리가 가장 많은 편의 번호 (없으면 null)
create or replace function public.mr_free(p_code text,p_mode text) returns int language sql stable security definer set search_path='' as $$
 select t from (select o.i::int-1 t, o.n-(select pg_catalog.count(*) from public.mr_seats s where s.code=p_code and s.team=o.i-1 and not s.away) f
  from pg_catalog.unnest(public.mr_sizes(p_mode)) with ordinality o(n,i)) q where f>0 order by f desc,t limit 1 $$;

create or replace function public.mr_create(p_name text,p_cls text,p_face text,p_mode text,p_houses int[],p_dur int) returns jsonb language plpgsql security definer set search_path='' as $$
declare c text; k uuid; n int; a constant text:='ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; begin
 if public.mr_sizes(p_mode) is null then raise exception 'BADMODE'; end if;
 if pg_catalog.cardinality(p_houses)<>3 or exists(select 1 from pg_catalog.unnest(p_houses) x where x is null or x<0 or x>8) or (select pg_catalog.count(distinct x) from pg_catalog.unnest(p_houses) x)<>3 then raise exception 'BADHOUSE'; end if;
 if (select pg_catalog.count(*) from public.mr_rooms where created>pg_catalog.now()-interval '1 hour')>=300 then raise exception 'BUSY'; end if;
 -- 하루 넘게 멈춘 방은 닫고 판 자료를 비움
 update public.mr_rooms set state=null,status='closed' where updated<pg_catalog.now()-interval '1 day' and status<>'closed';
 for n in 1..20 loop
  select pg_catalog.string_agg(pg_catalog.substr(a,1+pg_catalog.floor(pg_catalog.random()*32)::int,1),'') into c from pg_catalog.generate_series(1,5);
  insert into public.mr_rooms(code,cfg,dur) values(c,pg_catalog.jsonb_build_object('mode',p_mode,'houses',p_houses),case when p_dur in(30,60,120) then p_dur else 30 end) on conflict do nothing;
  if found then exit; end if; c:=null; end loop;
 if c is null then raise exception 'BUSY'; end if;
 insert into public.mr_seats(code,seat,team,name,cls,face) values(c,0,0,public.mr_txt(p_name,8,'영주'),public.mr_cls(p_cls),public.mr_txt(p_face,8,'🧔')) returning key into k;
 return pg_catalog.jsonb_build_object('code',c,'seat',0,'key',k); end $$;

create or replace function public.mr_join(p_code text,p_name text,p_cls text,p_face text) returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.mr_rooms; t int; n int; k uuid; begin
 select * into r from public.mr_rooms where code=pg_catalog.upper(pg_catalog.btrim(p_code)) for update;
 if r.code is null or r.status='closed' then raise exception 'NOROOM'; end if;
 if r.status<>'lobby' then raise exception 'STARTED'; end if;
 t:=public.mr_free(r.code,r.cfg->>'mode'); if t is null then raise exception 'FULL'; end if;
 select coalesce(pg_catalog.max(seat),-1)+1 into n from public.mr_seats where code=r.code;
 if n>=200 then raise exception 'FULL'; end if;
 insert into public.mr_seats(code,seat,team,name,cls,face) values(r.code,n,t,public.mr_txt(p_name,8,'영주'),public.mr_cls(p_cls),public.mr_txt(p_face,8,'🧔')) returning key into k;
 update public.mr_rooms set updated=pg_catalog.now() where code=r.code;
 return pg_catalog.jsonb_build_object('code',r.code,'seat',n,'key',k); end $$;

-- 대기실에서 내 설정 바꾸기 (편·이름·직업·얼굴·우리 편 문장)
create or replace function public.mr_me(p_code text,p_key uuid,p_team int,p_name text,p_cls text,p_face text,p_house int) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; z int[]; h int[]; begin
 s:=public.mr_auth(p_code,p_key); select * into r from public.mr_rooms where code=s.code for update;
 if r.status<>'lobby' then raise exception 'STARTED'; end if; z:=public.mr_sizes(r.cfg->>'mode');
 if p_team is not null and p_team<>s.team then
  if p_team<0 or p_team>=pg_catalog.cardinality(z) or (select pg_catalog.count(*) from public.mr_seats where code=s.code and team=p_team and not away)>=z[p_team+1] then raise exception 'TEAMFULL'; end if;
  update public.mr_seats set team=p_team where code=s.code and seat=s.seat; end if;
 update public.mr_seats set name=case when p_name is null then name else public.mr_txt(p_name,8,'영주') end,cls=case when p_cls is null then cls else public.mr_cls(p_cls) end,face=case when p_face is null then face else public.mr_txt(p_face,8,'🧔') end where code=s.code and seat=s.seat;
 if p_house between 0 and 8 then select pg_catalog.array_agg(x::int order by i) into h from pg_catalog.jsonb_array_elements_text(r.cfg->'houses') with ordinality q(x,i);
  if h[s.team+1]<>p_house then
   if p_house=any(h[1:pg_catalog.cardinality(z)]) then raise exception 'HOUSETAKEN'; end if;
   if h[3]=p_house then h[3]:=h[s.team+1]; end if; h[s.team+1]:=p_house;
   update public.mr_rooms set cfg=pg_catalog.jsonb_set(cfg,'{houses}',pg_catalog.to_jsonb(h)) where code=s.code; end if; end if;
end $$;

-- 방장: 몇 대 몇, 턴 시간
create or replace function public.mr_cfg(p_code text,p_key uuid,p_mode text,p_dur int) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; z int[]; q record; c int[]:=array[0,0,0]; t int; begin
 s:=public.mr_auth(p_code,p_key); select * into r from public.mr_rooms where code=s.code for update;
 if r.host<>s.seat then raise exception 'NOTHOST'; end if; if r.status<>'lobby' then raise exception 'STARTED'; end if;
 if p_dur in(30,60,120) then update public.mr_rooms set dur=p_dur where code=s.code; end if;
 if p_mode is not null then z:=public.mr_sizes(p_mode); if z is null then raise exception 'BADMODE'; end if;
  if (select pg_catalog.count(*) from public.mr_seats where code=s.code and not away)>(select pg_catalog.sum(x) from pg_catalog.unnest(z) x) then raise exception 'TOOMANY'; end if;
  for q in select seat,team from public.mr_seats where code=s.code and not away order by seat loop
   t:=q.team; if t>=pg_catalog.cardinality(z) or c[t+1]>=z[t+1] then select i-1 into t from pg_catalog.generate_series(1,pg_catalog.cardinality(z)) i where c[i]<z[i] order by c[i],i limit 1; end if;
   c[t+1]:=c[t+1]+1; update public.mr_seats set team=t where code=s.code and seat=q.seat; end loop;
  update public.mr_rooms set cfg=pg_catalog.jsonb_set(cfg,'{mode}',pg_catalog.to_jsonb(p_mode)) where code=s.code; end if; end $$;

create or replace function public.mr_start(p_code text,p_key uuid,p_n int,p_state text) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; begin
 s:=public.mr_auth(p_code,p_key); select * into r from public.mr_rooms where code=s.code for update;
 if r.host<>s.seat then raise exception 'NOTHOST'; end if; if r.status<>'lobby' then raise exception 'STARTED'; end if;
 if p_state is null or pg_catalog.length(p_state)>600000 then raise exception 'TOOBIG'; end if;
 if (select pg_catalog.count(*) from public.mr_seats where code=s.code and not away)<>p_n then raise exception 'CHANGED'; end if; -- 그새 누가 들어오거나 나감
 update public.mr_seats set ready=false,sver=-1,slice=null where code=s.code;
 update public.mr_rooms set status='play',ver=ver+1,state=p_state,updated=pg_catalog.now(),deadline=pg_catalog.now()+pg_catalog.make_interval(secs=>dur+5) where code=s.code; end $$;

-- 내 명령 보내기 (이번 턴 것만 받음)
create or replace function public.mr_send(p_code text,p_key uuid,p_ver int,p_slice text,p_ready boolean) returns boolean language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; begin
 s:=public.mr_auth(p_code,p_key); select * into r from public.mr_rooms where code=s.code for share;
 if r.status<>'play' or r.ver<>p_ver then return false; end if;
 if pg_catalog.length(p_slice)>120000 then raise exception 'TOOBIG'; end if;
 update public.mr_seats set sver=p_ver,slice=coalesce(p_slice,slice),ready=p_ready,seen=pg_catalog.now(),away=false where code=s.code and seat=s.seat; return true; end $$;

-- 진행 맡은 사람이 계산한 다음 턴 올리기 (한 턴에 한 번만 통함)
create or replace function public.mr_push(p_code text,p_key uuid,p_ver int,p_state text,p_over boolean) returns boolean language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; begin
 s:=public.mr_auth(p_code,p_key); select * into r from public.mr_rooms where code=s.code for update;
 if r.status<>'play' or r.ver<>p_ver or r.host<>s.seat then return false; end if;
 if p_state is null or pg_catalog.length(p_state)>600000 then raise exception 'TOOBIG'; end if;
 if r.deadline>pg_catalog.now() and exists(select 1 from public.mr_seats where code=s.code and not away and seen>pg_catalog.now()-interval '12 seconds' and not(ready and sver=r.ver)) then return false; end if;
 update public.mr_seats set ready=false,slice=null where code=s.code;
 update public.mr_rooms set ver=ver+1,state=p_state,status=case when p_over then 'over' else 'play' end,updated=pg_catalog.now(),deadline=pg_catalog.now()+pg_catalog.make_interval(secs=>dur+1) where code=s.code; return true; end $$;

create or replace function public.mr_back(p_code text,p_key uuid) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; begin s:=public.mr_auth(p_code,p_key);
 update public.mr_rooms set status='lobby',state=null,deadline=null,updated=pg_catalog.now() where code=s.code and status='over'; end $$;

create or replace function public.mr_leave(p_code text,p_key uuid) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; begin s:=public.mr_auth(p_code,p_key);
 update public.mr_seats set away=true,ready=false,seen=pg_catalog.now()-interval '1 hour' where code=s.code and seat=s.seat; end $$;

create or replace function public.mr_say(p_code text,p_key uuid,p_s text) returns void language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; t text; begin s:=public.mr_auth(p_code,p_key); t:=public.mr_txt(p_s,80,''); if t='' then return; end if;
 if (select pg_catalog.count(*) from public.mr_chat where code=s.code and seat=s.seat and at>pg_catalog.now()-interval '10 seconds')>=8 then raise exception 'SLOW'; end if;
 insert into public.mr_chat(code,seat,team,lob,s) select s.code,s.seat,s.team,status<>'play',t from public.mr_rooms where code=s.code; end $$;

-- 1초마다 부르는 함수: 방 상태, 새 턴, 채팅. 진행 맡은 사람이 사라지면 부른 사람이 이어받음
create or replace function public.mr_poll(p_code text,p_key uuid,p_ver int,p_chat bigint) returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.mr_seats; r public.mr_rooms; go boolean:=false; o jsonb; t int; begin
 s:=public.mr_auth(p_code,p_key);
 select * into r from public.mr_rooms where code=s.code;
 if r.status='lobby' and s.away then -- 나갔다가 대기실로 돌아옴: 자리가 있어야 함
  select * into r from public.mr_rooms where code=s.code for update;
  t:=public.mr_free(s.code,r.cfg->>'mode'); if t is null then raise exception 'FULL'; end if;
  update public.mr_seats set team=t,away=false,seen=pg_catalog.now() where code=s.code and seat=s.seat; s.team:=t;
 else update public.mr_seats set seen=pg_catalog.now(),away=false where code=s.code and seat=s.seat; end if;
 if r.status='lobby' then update public.mr_seats set away=true where code=s.code and not away and seen<pg_catalog.now()-interval '40 seconds'; end if;
 if r.host<>s.seat and r.status<>'closed' and not exists(select 1 from public.mr_seats where code=s.code and seat=r.host and not away and seen>pg_catalog.now()-interval '12 seconds') then
  update public.mr_rooms set host=s.seat where code=s.code and host=r.host; select * into r from public.mr_rooms where code=s.code; end if;
 if r.status='play' and r.host=s.seat and p_ver=r.ver then
  go:=pg_catalog.now()>r.deadline+interval '1.5 seconds' or not exists(select 1 from public.mr_seats where code=s.code and not away and seen>pg_catalog.now()-interval '12 seconds' and not(ready and sver=r.ver)); end if;
 o:=pg_catalog.jsonb_build_object('status',r.status,'cfg',r.cfg,'dur',r.dur,'host',r.host,'me',s.seat,'ver',r.ver,'go',go,
  'left',case when r.deadline is null then null else pg_catalog.round(extract(epoch from r.deadline-pg_catalog.now())*1000) end,
  'seats',(select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('seat',seat,'team',team,'name',name,'cls',cls,'face',face,'away',away,'on',seen>pg_catalog.now()-interval '12 seconds','gone',away or seen<pg_catalog.now()-interval '60 seconds','ready',ready and sver=r.ver) order by seat) from public.mr_seats where code=s.code and (not away or r.status<>'lobby')),
  'chat',(select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('id',id,'seat',seat,'s',m.s) order by id),'[]'::jsonb) from (select * from public.mr_chat where code=s.code and id>coalesce(p_chat,0) and (lob or team=s.team) order by id desc limit 30) m));
 if r.ver<>p_ver and r.state is not null then o:=o||pg_catalog.jsonb_build_object('state',r.state); end if;
 if go then o:=o||pg_catalog.jsonb_build_object('slices',(select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('seat',seat,'slice',slice)) from public.mr_seats where code=s.code and sver=r.ver and slice is not null)); end if;
 return o; end $$;

revoke all on function public.mr_auth(text,uuid),public.mr_free(text,text),public.mr_sizes(text),public.mr_txt(text,int,text),public.mr_cls(text) from public,anon,authenticated;
grant execute on function public.mr_create(text,text,text,text,int[],int),public.mr_join(text,text,text,text),public.mr_me(text,uuid,int,text,text,text,int),public.mr_cfg(text,uuid,text,int),public.mr_start(text,uuid,int,text),public.mr_send(text,uuid,int,text,boolean),public.mr_push(text,uuid,int,text,boolean),public.mr_back(text,uuid),public.mr_leave(text,uuid),public.mr_say(text,uuid,text),public.mr_poll(text,uuid,int,bigint) to anon,authenticated;
