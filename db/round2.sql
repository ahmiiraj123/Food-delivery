do $migration$ begin
insert into users(id,name,email,role) select uid::uuid,n,n||'@bitepilot.example.com','restaurant' from (values
('5677883a-fdb6-4bc3-9846-8467a9d8d3bf','spice'),('c0d20038-6819-4cc8-9102-eeac1237c40e','napoli'),('8710801c-90db-4686-8fcf-c3eb03bcf112','sushi'),('aa10cc47-0f09-4aef-b8d2-a1b518ce3dd8','garden')) t(uid,n) on conflict do nothing;
update restaurants set owner_id='5677883a-fdb6-4bc3-9846-8467a9d8d3bf' where id=2;
update restaurants set owner_id='c0d20038-6819-4cc8-9102-eeac1237c40e' where id=3;
alter table users add column if not exists enabled boolean default true;
alter table addresses add column if not exists saved boolean default false;
alter table restaurants add column if not exists busy boolean default false,add column if not exists pickup text,add column if not exists eta int default 30;
alter table dishes add column if not exists section text default 'Mains',add column if not exists diet text;
alter table reviews add column if not exists reply text;
alter table orders add column if not exists service int default 0,add column if not exists tip int default 0,add column if not exists scheduled timestamptz,add column if not exists prep int default 20,add column if not exists pickup_code text,add column if not exists drop_code text,add column if not exists rate numeric default 15,add column if not exists eta_at timestamptz,add column if not exists attempts int default 0;
alter table deliveries add column if not exists completed timestamptz;
create table if not exists pilot_config(id int primary key,service int default 49);
insert into pilot_config values(1,49) on conflict do nothing;
create table if not exists pilot_passes(rid bigint,oid bigint,primary key(rid,oid));
alter table pilot_config enable row level security;
alter table pilot_passes enable row level security;
revoke all on pilot_config,pilot_passes from anonymous,authenticated;
insert into restaurants(owner_id,name,cuisine,approved,open,eta) select uid::uuid,n,c,ok,true,m from (values ('8710801c-90db-4686-8fcf-c3eb03bcf112','Nori Lane','Japanese',true,35),('aa10cc47-0f09-4aef-b8d2-a1b518ce3dd8','Garden Table','Salads',false,25)) l(uid,n,c,ok,m) where not exists(select from restaurants where name=n);
update restaurants set pickup=case name when 'Flame & Bun' then 'Ilford Station, London' when 'Spice District' then 'Gants Hill Station, London' when 'Little Napoli' then 'Barkingside Station, London' when 'Nori Lane' then 'Redbridge Station, London' else 'Wanstead Station, London' end where pickup is null;
insert into dishes(restaurant_id,name,price,description) select rr.id,n,c,descr from (values ('Nori Lane','Salmon sushi',1290,'Salmon nigiri, maki and ginger'),('Nori Lane','Avocado maki',650,'Avocado, rice and toasted sesame'),('Nori Lane','Edamame',375,'Salted soy beans'),('Garden Table','Harvest bowl',1050,'Greens, chickpeas and grains'),('Garden Table','Garden salad',725,'Tomatoes, cucumber and lemon'),('Garden Table','Tahini slaw',350,'Cabbage and sesame')) l(shop,n,c,descr) join restaurants rr on rr.name=shop where not exists(select from dishes where name=n and restaurant_id=rr.id);
update dishes set diet=l.diet,allergens=l.allerg,calories=l.cal,section=l.cat,photo=l.img::text from (values
('Classic burger','Beef','Wheat, milk, egg',610,'Mains',1),('Chicken biryani','Chicken','Milk',720,'Mains',2),('Margherita','Vegetarian','Wheat, milk',840,'Pizza',3),('Double smash','Beef','Wheat, milk, mustard',910,'Mains',1),('Skin-on fries','Vegan','Check shared fryer',325,'Sides',6),('Crispy chicken','Chicken','Wheat, milk, egg',680,'Mains',1),('Butter chicken','Chicken','Milk, nuts',750,'Mains',2),('Garlic naan','Vegetarian','Wheat, milk',330,'Sides',7),('Chana masala','Vegan','Check with kitchen',490,'Mains',2),('Diavola','Pork','Wheat, milk',920,'Pizza',9),('Garlic bread','Vegetarian','Wheat, milk',350,'Sides',9),('Funghi','Vegetarian','Wheat, milk',820,'Pizza',3),('Salmon sushi','Fish','Fish, soy, wheat',510,'Sushi',4),('Avocado maki','Vegan','Sesame, soy',310,'Sushi',4),('Edamame','Vegan','Soy',175,'Sides',5),('Harvest bowl','Vegan','Wheat',495,'Bowls',8),('Garden salad','Vegan','Check with kitchen',180,'Bowls',5),('Tahini slaw','Vegan','Sesame',230,'Sides',5)) l(n,diet,allerg,cal,cat,img) where dishes.name=l.n and dishes.diet is null;
create or replace function public.pilot(p jsonb) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare
 svc int; gratuity int:=coalesce((p->>'tip')::int,0); sched timestamptz:=(p->>'scheduled')::timestamptz; online_now boolean; problem text;
 u uuid:=auth.user_id()::uuid; k text; a text:=p->>'action'; i bigint:=(p->>'id')::bigint; r restaurants; d dishes; o orders; x jsonb; q int; s int:=0; v int:=0; z bigint; courier bigint; nxt text:=p->>'next'; codein text:=upper(trim(p->>'code')); pc text:=upper(trim(p->>'postcode'));
begin
 if u is not null and not exists(select from users where id=u) then
 insert into users(id,name,email,role) select au.id::uuid,left(au.name,60),au.email,'customer' from neon_auth."user" au where au.id::text=u::text on conflict do nothing;
 end if;
 if exists(select from users where id=u and not enabled) then raise exception 'Account paused'; end if;
 select role into k from users where id=u;
 select service into svc from pilot_config where id=1;
 if k is null and a is distinct from 'read' then raise exception 'Sign in with a pilot account'; end if;
 select id,(online and approved) into courier,online_now from riders where user_id=u;
 if a='profile' and k='customer' and length(trim(p->>'name')) between 1 and 60 then
 update users set name=trim(p->>'name'),phone=left(p->>'phone',24) where id=u;
 elsif a='address' and k='customer' and pc ~ '^[A-Z]{1,2}[0-9][0-9A-Z]? ?[0-9][A-Z]{2}$' and length(trim(p->>'address')) between 5 and 150 then
 insert into addresses(user_id,postcode,address,saved) values(u,pc,p->>'address',true);
 elsif a='forget' then update addresses set saved=false where user_id=u and id=i;
 elsif a='store' and k='restaurant' then
 update restaurants set open=(p->>'open')::boolean,busy=(p->>'busy')::boolean where owner_id=u and approved;
 elsif a='reply' and k='restaurant' then
 update reviews set reply=left(p->>'reply',300) where order_id=i and exists(select from orders b join restaurants rr on rr.id=b.restaurant_id where b.id=i and rr.owner_id=u and rr.approved);
 elsif a='online' and k='rider' then update riders set online=(p->>'value')::boolean where id=courier and approved;
 elsif a='pass' and k='rider' and courier is not null and exists(select from orders where id=i and status='Ready') then insert into pilot_passes values(courier,i) on conflict do nothing;
 elsif a='settings' and k='admin' and (p->>'service')::int between 0 and 2000 and (p->>'fee')::int between 0 and 2000 and (p->>'rate')::int between 0 and 100 then
 update pilot_config set service=(p->>'service')::int where id=1;
 update restaurants set fee=(p->>'fee')::int,commission=(p->>'rate')::int;
 elsif a='user' and k='admin' then
 update users set enabled=(p->>'value')::boolean where id=(p->>'uid')::uuid and role='customer' and email<>'customer@bitepilot.example.com';
 elsif a='refund' and k='admin' then
 update payments set status='Refund recorded' where order_id=i and method='Cash' and status='Collected';
 elsif a='save' then
 insert into favourites values(u,i) on conflict do nothing;
 elsif a='remove' then delete from favourites where uid=u and rid=i;
 elsif a='order' and k='customer' then
 select * into r from restaurants where id=i and approved and open for share;
 if r.id is null or coalesce(jsonb_array_length(p->'items'),0) not between 1 and 40 or p->>'key' is null then raise exception 'Check basket and restaurant'; end if;
 if coalesce(pc,'') !~ '^[A-Z]{1,2}[0-9][0-9A-Z]? ?[0-9][A-Z]{2}$' or coalesce(length(trim(p->>'address')),0) not between 5 and 150 then raise exception 'Enter a street address and UK postcode'; end if;
 insert into addresses(user_id,address,postcode) values(u,p->>'address',pc) returning id into z;
 insert into orders(user_id,restaurant_id,address_id,status,total,request_key,shipping) values(u,i,z,case when p->>'method'='Stripe' then 'Awaiting payment' else 'Placed' end,0,(p->>'key')::uuid,r.fee) returning id into z;
 if gratuity not in (0,100,200,300) or sched<now()+interval '30 minutes' or sched>now()+interval '7 days' then raise exception 'Check tip or schedule 30 minutes to 7 days ahead'; end if;
 update orders set service=svc,tip=gratuity,scheduled=sched,rate=r.commission,eta_at=coalesce(sched,now()+make_interval(mins=>r.eta+case when r.busy then 15 else 0 end)),pickup_code=left(replace(gen_random_uuid()::text,'-',''),6),drop_code=left(replace(gen_random_uuid()::text,'-',''),6) where id=z;
 for x in select value from jsonb_array_elements(p->'items') loop
 select * into d from dishes where id=(x->>'id')::bigint and restaurant_id=i and available for share;
 q:=(x->>'qty')::int;
 if d.id is null or coalesce(q,0) not between 1 and 20 then raise exception 'Item unavailable or quantity invalid'; end if;
 if x->>'large'='true' then d.price:=d.price+200; end if;
 s:=s+q*d.price;
 insert into order_items(order_id,dish_id,quantity,unit_price,options) values(z,d.id,q,d.price,jsonb_build_object('name',d.name,'large',x->>'large'='true','note',left(x->>'note',100)));
 end loop;
 if s<r.minimum then raise exception 'Minimum spend not reached'; end if;
 if coalesce(codein,'')<>'' then select percent into v from promos where code=codein and active; if not found then raise exception 'Invalid promo'; end if; end if;
 v:=round(s*v/100.0);
 if (p->>'total')::int is distinct from s-v+r.fee+svc+gratuity then raise exception 'Price changed. Refresh and review your basket'; end if;
 update orders set total=s-v+r.fee+svc+gratuity,discount=v where id=z;
 insert into payments(order_id,amount,method,status) values(z,s-v+r.fee+svc+gratuity,case when p->>'method'='Stripe' then 'Stripe' else 'Cash' end,'Due');
 elsif a='step' then
 select * into o from orders where id=i for update;
 if k='restaurant' and exists(select from restaurants where id=o.restaurant_id and owner_id=u and approved) and (o.status,nxt) in (('Placed','Accepted'),('Accepted','Preparing'),('Preparing','Ready'),('Placed','Cancelled')) then
 if nxt='Accepted' then
 q:=coalesce((p->>'prep')::int,20);
 if q not between 5 and 90 then raise exception 'Choose 5–90 minutes'; end if;
 update orders set prep=q,eta_at=greatest(scheduled,now()+make_interval(mins=>q+10)) where id=i;
 end if;
 if nxt='Ready' and o.scheduled>now()+interval '20 minutes' then raise exception 'Dispatch opens 20 minutes before scheduled delivery'; end if;
 elsif k='rider' and courier is not null and online_now and not exists(select from pilot_passes where rid=courier and oid=i) and o.status='Ready' and nxt='Assigned' then
 insert into deliveries(order_id,rider_id,status) values(i,courier,nxt);
 elsif k='rider' and exists(select from deliveries where order_id=i and rider_id=courier) and (o.status,nxt) in (('Assigned','Picked up'),('Picked up','Delivered')) then
 if o.attempts>=8 or lower(trim(p->>'pin')) is distinct from (case when nxt='Picked up' then o.pickup_code else o.drop_code end) then
 update orders set attempts=attempts+1 where id=i;
 return jsonb_build_object('error',case when o.attempts>=8 then 'Too many attempts. Contact admin.' else 'Incorrect confirmation code' end);
 end if;
 update orders set attempts=0,eta_at=case when nxt='Picked up' then now()+interval '10 minutes' else eta_at end where id=i;
 update deliveries set status=nxt,completed=case when nxt='Delivered' then now() end where order_id=i;
 if nxt='Delivered' then update payments set status='Collected' where order_id=i and method='Cash'; end if;
 elsif k='admin' and o.status in ('Placed','Accepted','Preparing','Ready') and nxt='Cancelled' then null;
 else raise exception 'That change is unavailable'; end if;
 update orders set status=nxt where id=i;
 if nxt='Cancelled' then update payments set status='Void' where order_id=i; end if;
 elsif a='review' and k='customer' then
 perform from orders where id=i and user_id=u and status='Delivered' for update;
 if not found or exists(select from reviews where order_id=i) or p->>'rating' is null then raise exception 'Review unavailable'; end if;
 insert into reviews(order_id,rating,comment) values(i,(p->>'rating')::int,left(p->>'comment',300));
 elsif a='dish' and k='restaurant' then
 if not exists(select from restaurants where id=i and owner_id=u and approved) or coalesce(length(trim(p->>'name')),0) not between 1 and 60 or coalesce((p->>'price')::int,0) not between 1 and 99999 then raise exception 'Check menu details'; end if;
 if p->>'dish' is null then insert into dishes(restaurant_id,name,price,description) values(i,p->>'name',(p->>'price')::int,left(p->>'description',180)) returning id into z; update dishes set available=coalesce((p->>'available')::boolean,true) where id=z;
 else update dishes set name=p->>'name',price=(p->>'price')::int,description=left(p->>'description',180),available=(p->>'available')::boolean where id=(p->>'dish')::bigint and restaurant_id=i; end if;
  z:=coalesce(z,(p->>'dish')::bigint);
 update dishes set photo=greatest(1,least(9,(p->>'photo')::int))::text,section=coalesce(nullif(left(trim(p->>'section'),35),''),'Mains'),diet=left(p->>'diet',50),allergens=left(p->>'allergens',150),calories=(p->>'calories')::int where id=z and restaurant_id=i;
 elsif a='resetcodes' and k='admin' then update orders set attempts=0,pickup_code=left(gen_random_uuid()::text,6),drop_code=left(gen_random_uuid()::text,6) where id=i and status in ('Assigned','Picked up');
 elsif a='approve' and k='admin' then
 if p->>'type'='rider' then update riders set approved=(p->>'value')::boolean where id=i;
 else update restaurants set approved=(p->>'value')::boolean where id=i; end if;
 elsif a='promo' and k='admin' and codein ~ '^[A-Z0-9]{3,20}$' then
 insert into promos(code,percent,active) values(codein,(p->>'percent')::int,(p->>'active')::boolean) on conflict(code) do update set percent=excluded.percent,active=excluded.active;
 elsif a is distinct from 'read' then raise exception 'Action unavailable'; end if;
 return jsonb_build_object('uid',u,'role',k,'created',z,'service',svc,
 'profile',(select jsonb_build_object('name',name,'phone',phone,'email',email) from users where id=u),
 'addresses',(select jsonb_agg(jsonb_build_object('id',id,'address',address,'postcode',postcode) order by id desc) from addresses where user_id=u and saved),
 'people',(select jsonb_agg(jsonb_build_object('uid',id,'name',name,'role',role,'enabled',enabled,'demo',email='customer@bitepilot.example.com') order by name) from users where k='admin'),
 'restaurants',(select jsonb_agg(jsonb_build_object('id',id,'name',name,'fee',fee,'minimum',minimum,'cuisine',cuisine,'approved',approved,'open',open,'busy',busy,'eta',eta,'pickup',pickup,'rate',commission) order by id) from restaurants where case when k='restaurant' then owner_id=u else approved or k in ('admin','rider') end),
 'dishes',(select jsonb_agg(dd order by dd.id) from dishes dd join restaurants dr on dr.id=dd.restaurant_id where case when k='restaurant' then dr.owner_id=u else dd.available and dr.approved end),
 'saved',(select jsonb_agg(rid) from favourites where uid=u),
 'promos',(select jsonb_agg(t) from promos t where active or k='admin'),
 'riders',(select jsonb_agg(jsonb_build_object('id',id,'approved',approved,'online',online)) from riders where k='admin' or user_id=u),
 'reviews',(select jsonb_agg(jsonb_build_object('rid',b.restaurant_id,'rating',t.rating,'comment',t.comment,'reply',t.reply,'order',case when b.user_id=u or k='restaurant' then b.id end)) from reviews t join orders b on b.id=t.order_id join restaurants rv on rv.id=b.restaurant_id where case when k='restaurant' then rv.owner_id=u else rv.approved end),
 'orders',(select jsonb_agg(jsonb_build_object('id',b.id,'rid',b.restaurant_id,'status',b.status,'shop',rr.name,'pickup',rr.pickup,'eta',b.eta_at,'prep',b.prep,'scheduled',b.scheduled,'tip',b.tip,'service',b.service,'rate',b.rate,'completed',dl.completed,'rider',case when dl.id is not null then 'Alex · Bicycle' end,'review',(select jsonb_build_object('rating',vr.rating,'comment',vr.comment,'reply',vr.reply) from reviews vr where vr.order_id=b.id),'pin',case when k='restaurant' and b.status in ('Ready','Assigned') then upper(b.pickup_code) when b.user_id=u and b.status in ('Assigned','Picked up') then upper(b.drop_code) end,'total',b.total,'date',b.created_at,'discount',b.discount,'shipping',b.shipping,'method',pay.method,'payment',pay.status,'address',case when k='customer' or (k='rider' and dl.rider_id=courier and b.status in ('Assigned','Picked up')) then ad.address||', '||ad.postcode else split_part(ad.postcode,' ',1) end,'items',(select jsonb_agg(jsonb_build_object('id',l.dish_id,'qty',l.quantity,'price',l.unit_price,'options',l.options)) from order_items l where l.order_id=b.id)) order by b.id desc)
 from orders b join restaurants rr on rr.id=b.restaurant_id join addresses ad on ad.id=b.address_id join payments pay on pay.order_id=b.id left join deliveries dl on dl.order_id=b.id
 where b.request_key is not null and (b.user_id=u or k='admin' or (k='restaurant' and rr.owner_id=u and b.status<>'Awaiting payment') or (k='rider' and courier is not null and ((b.status='Ready' and online_now and not exists(select from pilot_passes where rid=courier and oid=b.id)) or dl.rider_id=courier)))));
end $$;
notify pgrst,'reload schema';end $migration$;