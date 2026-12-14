-- 12-14 장비칸 변경: 귀걸이 1칸, 반지 2칸, 목걸이 1칸 (기존 ear1→ear, ear2는 가방으로)
update lords set hero=jsonb_set(hero,'{eq}',((hero->'eq')-'ear1'-'ear2')||jsonb_build_object('ear',hero->'eq'->'ear1','ring1',null,'ring2',null))
 ||case when jsonb_typeof(hero->'eq'->'ear2')='object' then jsonb_build_object('bag',jsonb_build_array(hero->'eq'->'ear2')||(hero->'bag')) else '{}'::jsonb end
 where hero->'eq' ? 'ear1';
