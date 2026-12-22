do $mig$ begin
alter table restaurants add column if not exists zone text default 'IG1', add column if not exists radius int default 18 check(radius between 1 and 30),add column if not exists hours jsonb default '["00:00-24:00","00:00-24:00","00:00-24:00","00:00-24:00","00:00-24:00","00:00-24:00","00:00-24:00"]';
alter table orders add column if not exists zone text, add column if not exists promo text,add column if not exists legacy boolean default false,add column if not exists instructions text;
alter table notifications add column if not exists created timestamptz default now(),add column if not exists push_state text default 'pending',add column if not exists oid bigint;
alter table support_tickets add column if not exists reply text,add column if not exists kind text default 'Help';
create table if not exists pilot_applications(id bigint generated always as identity primary key,uid uuid unique references users,kind text check(kind in ('restaurant','rider')),name text,detail text,zone text,state text default 'Pending');
create table if not exists pilot_zones(area text primary key,lat numeric,lng numeric);
alter table pilot_applications enable row level security;
alter table pilot_zones enable row level security;
revoke all on pilot_applications,pilot_zones from authenticated,anonymous;
insert into pilot_zones values
('IG1',51.56,0.07),('IG2',51.58,0.086),('IG3',51.56,0.108),('IG4',51.578,0.048),('IG5',51.594,0.063),('IG6',51.59,0.09),('IG7',51.614,0.09),('IG8',51.605,0.033),('IG9',51.626,0.047),('IG10',51.646,0.055),('IG11',51.536,0.085),
('E1',51.518,-0.062),('E2',51.53,-0.059),('E3',51.527,-0.025),('E4',51.62,-0.01),('E5',51.56,-0.056),('E6',51.527,0.056),('E7',51.548,0.025),('E8',51.543,-0.062),('E9',51.543,-0.041),('E10',51.568,-0.015),('E11',51.566,0.013),('E12',51.55,0.052),('E13',51.53,0.02),('E14',51.507,-0.019),('E15',51.54,0.003),('E16',51.51,0.025),('E17',51.586,-0.018),('E18',51.592,0.024),('E20',51.545,-0.008),
('SW1',51.5,-0.14),('SW3',51.49,-0.167),('SW7',51.496,-0.175),('SW11',51.47,-0.168),('SE1',51.502,-0.099),('SE10',51.48,0),('SE15',51.47,-0.069),('W1',51.515,-0.143),('W2',51.515,-0.18),('W8',51.504,-0.19),('WC1',51.523,-0.122),('WC2',51.512,-0.124),('EC1',51.523,-0.102),('EC2',51.519,-0.091),('EC3',51.513,-0.079),('EC4',51.513,-0.099),('N1',51.538,-0.1),('N7',51.554,-0.115),('NW1',51.534,-0.14),('NW3',51.55,-0.17),('RM1',51.578,0.182),('RM6',51.57,0.13),('BR1',51.408,0.023),('HA1',51.58,-0.337),('UB1',51.515,-0.38) on conflict do nothing;
create or replace function public.pilot_area(pc text) returns text language sql immutable as $fn$ select substring(upper(regexp_replace(trim(pc),'\s','', 'g')) from '^([A-Z]{1,2}[0-9]{1,2})[A-Z]?[0-9][A-Z]{2}$') $fn$;
create or replace function public.pilot_rates(src text,base int,lim int) returns jsonb language sql stable set search_path=public,pg_temp as $fn$
 select jsonb_object_agg(area,jsonb_build_array(km,case when km<=lim then base+greatest(0,ceil(km-3)::int)*20 end)) from
 (select b.area,round(sqrt(((b.lat-a.lat)*111)^2+((b.lng-a.lng)*69)^2)::numeric,1) km from pilot_zones a cross join pilot_zones b where a.area=src) rates $fn$;
create or replace function public.pilot_open(h jsonb,ts timestamptz) returns bool language sql stable as $fn$
 with london as (select ts at time zone 'Europe/London' as t),slot as(select h->>(extract(isodow from t)::int-1) as hrs,to_char(t,'HH24:MI') tm from london)
 select coalesce(hrs<>'Closed' and tm>=left(hrs,5) and tm<right(hrs,5),false) from slot $fn$;
revoke execute on function pilot_rates(text,int,int) from public;
update restaurants set zone=case id when 1 then 'E1' when 2 then 'IG2' when 3 then 'WC2' when 4 then 'E11' when 5 then 'E14' end,pickup=case id when 1 then 'Brick Lane, London E1' when 2 then 'Gants Hill, Ilford IG2' when 3 then 'Covent Garden, London WC2' when 4 then 'Wanstead, London E11' when 5 then 'Canary Wharf, London E14' end where id<=5;
update orders b set zone=pilot_area(ad.postcode),legacy=(b.id in (1,2) and b.service=0) from addresses ad where ad.id=b.address_id and b.zone is null;
create or replace function public.pilot_keep_pin() returns trigger language plpgsql as $fn$ begin if old.pickup_code is not null and new.pickup_code is distinct from old.pickup_code then raise exception 'Pickup code is permanent';end if;return new;end $fn$;
create or replace trigger stable_pickup before update of pickup_code on orders for each row execute function pilot_keep_pin();
create or replace function public.pilot_event() returns trigger language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $fn$
begin
 if tg_op='INSERT' or new.status is distinct from old.status or new.scheduled is distinct from old.scheduled or new.instructions is distinct from old.instructions then
 insert into notifications(user_id,oid,message)
 select distinct recipient,new.id,'Order #'||new.id||' · '||case when tg_op='UPDATE' and old.status=new.status then 'Order amended' else new.status end
 from (select new.user_id recipient union select owner_id from restaurants where id=new.restaurant_id union select rd.user_id from deliveries dl join riders rd on rd.id=dl.rider_id where dl.order_id=new.id union select user_id from riders where approved and online and new.status='Ready') n where recipient is not null;
 end if;return new;end $fn$;
create or replace trigger pilot_order_updates after insert or update of status,scheduled,instructions on orders for each row execute function pilot_event();
insert into notifications(user_id,oid,message,created,push_state) select user_id,id,'Order #'||id||' · '||status,created_at,'historical' from orders b where not exists(select from notifications where oid=b.id);

insert into users(id,name,email,role) values('15b1c91a-c7a0-4cd4-ac85-2e4afdd42f33','Crumb House','crumb@bitepilot.example.com','restaurant'),('d0b4143f-3080-4887-b5a3-44f90eedefe5','Taco Yard','taco@bitepilot.example.com','restaurant') on conflict do nothing;
insert into restaurants(owner_id,name,cuisine,approved,open,zone,pickup,eta) select uid::uuid,n,c,true,true,area,addr,m from (values ('15b1c91a-c7a0-4cd4-ac85-2e4afdd42f33','Crumb House','Dessert','W1','Soho Square, London W1',20),('d0b4143f-3080-4887-b5a3-44f90eedefe5','Taco Yard','Mexican','SE1','Borough Market, London SE1',25)) l(uid,n,c,area,addr,m) where not exists(select from restaurants where name=n);
insert into dishes(restaurant_id,name,price,description,section,diet,allergens,calories) select rr.id,n,c,descr,sect,diet,allg,cal from (values
('Taco Yard','Beef tacos',1095,'Slow-cooked beef, lime and coriander','Tacos','Beef','Wheat',620),('Taco Yard','Chips & guacamole',475,'Corn tortilla chips and avocado','Sides','Vegan','Check with kitchen',350),('Taco Yard','Cheese quesadilla',890,'Cheddar, chilli and peppers','Mains','Vegetarian','Milk, wheat',595),
('Crumb House','Dark chocolate brownie',445,'Fudge centre and dark chocolate chunks','Bakery','Vegetarian','Milk, wheat, egg, soy',410),('Crumb House','Strawberry cheesecake',595,'Vanilla cream cheese and berry compote','Bakery','Vegetarian','Milk, egg, wheat',490),('Crumb House','Blueberry pancakes',1045,'Maple syrup and fresh berries','Brunch','Vegetarian','Egg, milk, wheat',610),('Crumb House','Iced coffee',350,'Double espresso over ice with milk','Drinks','Vegetarian','Milk',130)
) l(shop,n,c,descr,sect,diet,allg,cal) join restaurants rr on rr.name=shop where not exists(select from dishes where name=n and restaurant_id=rr.id);
alter table dishes add column if not exists tile int,add column if not exists halal boolean default false;
update dishes set tile=array_position(array['Classic burger','Double smash','Skin-on fries','Crispy chicken','Chicken biryani','Butter chicken','Garlic naan','Chana masala','Margherita','Diavola','Garlic bread','Funghi','Salmon sushi','Avocado maki','Edamame','Harvest bowl','Garden salad','Tahini slaw','Beef tacos','Chips & guacamole','Cheese quesadilla','Dark chocolate brownie','Strawberry cheesecake','Blueberry pancakes','Iced coffee'],name),halal=(restaurant_id=2) where tile is null;
insert into modifiers(dish_id,name,price) select dd.id,case when dd.restaurant_id=2 then 'Mango chutney' when dd.restaurant_id=3 then 'Extra mozzarella (milk)' when dd.restaurant_id=5 then 'Soy sauce (soy, wheat)' when dd.restaurant_id=4 then 'Avocado' when dd.restaurant_id=(select id from restaurants where name='Crumb House') then 'Whipped cream (milk)' else 'Chilli sauce' end,75 from dishes dd where not exists(select from modifiers m where m.dish_id=dd.id);
insert into modifiers(dish_id,name,price) select dd.id,'Still water',125 from dishes dd where not exists(select from modifiers m where m.dish_id=dd.id and m.name='Still water');
create or replace function public.pilot(p jsonb) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare app pilot_applications; area_code text; extras jsonb;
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
 if a='hours' and k='restaurant' then
 if jsonb_array_length(p->'hours')<>7 or exists(select from jsonb_array_elements_text(p->'hours') h where h<>'Closed' and (h !~ '^([01][0-9]|2[0-3]):[0-5][0-9]-(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$' or left(h,5)>=right(h,5))) then raise exception 'Invalid opening hours'; end if;
 update restaurants set hours=p->'hours',radius=(p->>'radius')::int where owner_id=u and approved;
 elsif a='seen' then update notifications set read_at=now() where user_id=u and read_at is null;
 elsif a='apply' and k='customer' and length(trim(p->>'name')) between 2 and 60 and length(trim(p->>'detail')) between 2 and 80 and exists(select from pilot_zones where area=p->>'zone') then
 insert into pilot_applications(uid,kind,name,detail,zone) values(u,p->>'kind',trim(p->>'name'),trim(p->>'detail'),p->>'zone');
 elsif a='decision' and k='admin' then
 select * into app from pilot_applications where id=i and state='Pending' for update;
 if not found then raise exception 'Application unavailable'; end if;
 if p->>'value'='true' then
 if exists(select from orders where user_id=app.uid and status not in ('Delivered','Cancelled')) then raise exception 'Finish active deliveries first'; end if;
 update users set role=app.kind,name=app.name where id=app.uid and role='customer';
 if not found then raise exception 'Account unavailable';end if;
 if app.kind='restaurant' then insert into restaurants(owner_id,name,cuisine,approved,open,zone,pickup) values(app.uid,app.name,app.detail,true,true,app.zone,app.name||', London '||app.zone);
 else insert into riders(user_id,approved,online) values(app.uid,true,false); end if;
 end if;
 update pilot_applications set state=case when p->>'value'='true' then 'Approved' else 'Declined' end where id=i;
 insert into notifications(user_id,message) values(app.uid, 'Application · '||case when p->>'value'='true' then 'Approved' else 'Declined' end);
 elsif a='help' and k='customer' and length(trim(p->>'message')) between 3 and 400 and exists(select from orders where id=i and user_id=u) then
 insert into support_tickets(user_id,order_id,message,kind) values(u,i,p->>'message',case when p->>'kind'='Refund' then 'Refund' else 'Help' end);
 elsif a='resolve' and k='admin' and length(trim(p->>'reply')) between 2 and 300 then
 update support_tickets set reply=p->>'reply',status='Answered' where id=i;
 insert into notifications(user_id,oid,message) select user_id,order_id,'Support replied · Order #'||order_id from support_tickets where id=i;
 elsif a='cancel' and k='customer' then
 update orders set status='Cancelled' where id=i and user_id=u and status='Placed' and exists(select from payments where order_id=i and method='Cash');
 if not found then raise exception 'Contact support for cancellation';end if;
 update payments set status='Void' where order_id=i;
 elsif a='amend' and k='customer' then
 select * into o from orders where id=i and user_id=u and status='Placed' for update;
 if not found then raise exception 'Order already accepted';end if;
 select * into r from restaurants where id=o.restaurant_id;
 if not r.open or not pilot_open(r.hours,coalesce(sched,now())) or sched<now()+interval '30 minutes' or sched>now()+interval '7 days' then raise exception 'Choose an open delivery time 30 minutes to 7 days ahead';end if;
 update orders set instructions=left(p->>'instructions',180),scheduled=sched,eta_at=coalesce(sched,now()+make_interval(mins=>r.eta)) where id=i;
 elsif a='profile' and k='customer' and length(trim(p->>'name')) between 1 and 60 then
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
 area_code:=pilot_area(pc);
 if not pilot_open(r.hours,coalesce(sched,now())) then raise exception 'Closed at that time';end if;
 r.fee:=(pilot_rates(r.zone,r.fee,r.radius)->area_code->>1)::int;
 if r.fee is null then raise exception 'Outside delivery area';end if;
 if (p->>'shipping')::int is distinct from r.fee or (p->>'service')::int is distinct from svc then raise exception 'Fees changed. Refresh and check your basket.';end if;
 insert into addresses(user_id,address,postcode) values(u,p->>'address',pc) returning id into z;
 insert into orders(user_id,restaurant_id,address_id,status,total,request_key,shipping) values(u,i,z,case when p->>'method'='Stripe' then 'Awaiting payment' else 'Placed' end,0,(p->>'key')::uuid,r.fee) returning id into z;
 if gratuity not in (0,100,200,300) or sched<now()+interval '30 minutes' or sched>now()+interval '7 days' then raise exception 'Check tip or schedule 30 minutes to 7 days ahead'; end if;
 update orders set zone=area_code,promo=codein,service=svc,tip=gratuity,scheduled=sched,rate=r.commission,eta_at=coalesce(sched,now()+make_interval(mins=>r.eta+case when r.busy then 15 else 0 end)),pickup_code=left(replace(gen_random_uuid()::text,'-',''),6),drop_code=left(replace(gen_random_uuid()::text,'-',''),6) where id=z;
 for x in select value from jsonb_array_elements(p->'items') loop
 select * into d from dishes where id=(x->>'id')::bigint and restaurant_id=i and available for share;
 q:=(x->>'qty')::int;
 if d.id is null or coalesce(q,0) not between 1 and 20 then raise exception 'Item unavailable or quantity invalid'; end if;
 if x->>'large'='true' then d.price:=d.price+200; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'price',m.price)),'[]'),d.price+coalesce(sum(m.price),0) into extras,d.price from modifiers m where m.dish_id=d.id and m.id in(select value::bigint from jsonb_array_elements_text(x->'extras'));
 if jsonb_array_length(extras)<>coalesce(jsonb_array_length(x->'extras'),0) then raise exception 'Invalid extras';end if;
 s:=s+q*d.price;
 insert into order_items(order_id,dish_id,quantity,unit_price,options) values(z,d.id,q,d.price,jsonb_build_object('extras',extras,'name',d.name,'large',x->>'large'='true','note',left(x->>'note',100)));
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
 update dishes set tile=case when p->>'tile' is not null then least(25,greatest(1,(p->>'tile')::int)) else tile end,photo=greatest(1,least(9,(p->>'photo')::int))::text,section=coalesce(nullif(left(trim(p->>'section'),35),''),'Mains'),diet=left(p->>'diet',50),allergens=left(p->>'allergens',150),calories=(p->>'calories')::int where id=z and restaurant_id=i;
 elsif a='resetcodes' and k='admin' then update orders set attempts=0 where id=i and status in ('Assigned','Picked up');
 elsif a='approve' and k='admin' then
 if p->>'type'='rider' then update riders set approved=(p->>'value')::boolean where id=i;
 else update restaurants set approved=(p->>'value')::boolean where id=i; end if;
 elsif a='promo' and k='admin' and codein ~ '^[A-Z0-9]{3,20}$' then
 insert into promos(code,percent,active) values(codein,(p->>'percent')::int,(p->>'active')::boolean) on conflict(code) do update set percent=excluded.percent,active=excluded.active;
 elsif a is distinct from 'read' then raise exception 'Action unavailable'; end if;
 return jsonb_build_object('uid',u,'role',k,'created',z,'service',svc,
 'zones',(select jsonb_object_agg(area,jsonb_build_array(lat,lng)) from pilot_zones),
 'extras',(select jsonb_agg(m order by m.id) from modifiers m join dishes md on md.id=m.dish_id join restaurants mr on mr.id=md.restaurant_id where case when k='restaurant' then mr.owner_id=u else mr.approved end),
 'alerts',(select jsonb_agg(jsonb_build_object('id',nt.id,'message',nt.message,'read',nt.read_at,'date',nt.created) order by nt.id desc) from notifications nt where nt.user_id=u),
 'tickets',(select jsonb_agg(t order by t.id desc) from support_tickets t where user_id=u or k='admin'),
 'applications',(select jsonb_agg(t order by t.id desc) from pilot_applications t where uid=u or k='admin'),
 'profile',(select jsonb_build_object('name',name,'phone',phone,'email',email) from users where id=u),
 'addresses',(select jsonb_agg(jsonb_build_object('id',id,'address',address,'postcode',postcode) order by id desc) from addresses where user_id=u and saved),
 'people',(select jsonb_agg(jsonb_build_object('uid',id,'name',name,'role',role,'enabled',enabled,'demo',email='customer@bitepilot.example.com') order by name) from users where k='admin'),
 'restaurants',(select jsonb_agg(jsonb_build_object('id',id,'name',name,'fee',fee,'minimum',minimum,'cuisine',cuisine,'approved',approved,'manual',open,'open',open and pilot_open(hours,now()),'hours',hours,'zone',zone,'radius',radius,'rates',pilot_rates(zone,fee,radius),'busy',busy,'eta',eta,'pickup',pickup,'rate',commission) order by id) from restaurants where case when k='restaurant' then owner_id=u else approved or k in ('admin','rider') end),
 'dishes',(select jsonb_agg(dd order by dd.id) from dishes dd join restaurants dr on dr.id=dd.restaurant_id where case when k='restaurant' then dr.owner_id=u else dd.available and dr.approved end),
 'saved',(select jsonb_agg(rid) from favourites where uid=u),
 'promos',(select jsonb_agg(t) from promos t where active or k='admin'),
 'riders',(select jsonb_agg(jsonb_build_object('id',id,'approved',approved,'online',online)) from riders where k='admin' or user_id=u),
 'reviews',(select jsonb_agg(jsonb_build_object('rid',b.restaurant_id,'rating',t.rating,'comment',t.comment,'reply',t.reply,'order',case when b.user_id=u or k='restaurant' then b.id end)) from reviews t join orders b on b.id=t.order_id join restaurants rv on rv.id=b.restaurant_id where case when k='restaurant' then rv.owner_id=u else rv.approved end),
 'orders',(select jsonb_agg(jsonb_build_object('id',b.id,'rid',b.restaurant_id,'status',b.status,'zone',b.zone,'legacy',b.legacy,'instructions',b.instructions,'shop',rr.name,'pickup',rr.pickup,'eta',b.eta_at,'prep',b.prep,'scheduled',b.scheduled,'tip',b.tip,'service',b.service,'rate',b.rate,'completed',dl.completed,'rider',case when dl.id is not null then (select case when ru.email='rider@bitepilot.example.com' then 'Alex · Bicycle' else ru.name||' · '||coalesce(ra.detail,'Rider') end from riders rd join users ru on ru.id=rd.user_id left join pilot_applications ra on ra.uid=ru.id where rd.id=dl.rider_id) end,'review',(select jsonb_build_object('rating',vr.rating,'comment',vr.comment,'reply',vr.reply) from reviews vr where vr.order_id=b.id),'pin',case when k='restaurant' and b.status in ('Ready','Assigned') then upper(b.pickup_code) when b.user_id=u and b.status in ('Assigned','Picked up') then upper(b.drop_code) end,'total',b.total,'date',b.created_at,'discount',b.discount,'shipping',b.shipping,'method',pay.method,'payment',pay.status,'address',case when k='customer' or (k='rider' and dl.rider_id=courier and b.status in ('Assigned','Picked up')) then ad.address||', '||ad.postcode else split_part(ad.postcode,' ',1) end,'items',(select jsonb_agg(jsonb_build_object('id',l.dish_id,'qty',l.quantity,'price',l.unit_price,'options',l.options)) from order_items l where l.order_id=b.id)) order by b.id desc)
 from orders b join restaurants rr on rr.id=b.restaurant_id join addresses ad on ad.id=b.address_id join payments pay on pay.order_id=b.id left join deliveries dl on dl.order_id=b.id
 where b.request_key is not null and ((k='customer' and b.user_id=u) or k='admin' or (k='restaurant' and rr.owner_id=u and b.status<>'Awaiting payment') or (k='rider' and courier is not null and ((b.status='Ready' and online_now and not exists(select from pilot_passes where rid=courier and oid=b.id)) or dl.rider_id=courier)))));
end $$;

notify pgrst,'reload schema';end $mig$;