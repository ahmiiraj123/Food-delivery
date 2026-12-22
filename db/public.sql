alter table restaurants add column if not exists internal_only boolean default false;
update restaurants set internal_only=true where id<=8 or owner_id in(select id from users where email like '%@bitepilot.example.com');
create table if not exists action_log(actor uuid,action text,target text,at timestamptz default now());
create table if not exists action_limits(actor uuid,minute timestamptz,hits int,primary key(actor,minute));
create table if not exists trip_location(oid bigint primary key,rid bigint,lat float not null check(lat between -90 and 90),lng float not null check(lng between -180 and 180),accuracy float not null check(accuracy between 0 and 100000),seen timestamptz);
create table if not exists web_devices(actor uuid,endpoint text primary key,keys jsonb not null);
create table if not exists push_queue(id bigserial primary key,actor uuid,created timestamptz default now());
alter table trip_location enable row level security;
alter table web_devices enable row level security;
alter table action_log enable row level security;
alter table action_limits enable row level security;
alter table push_queue enable row level security;
revoke all on trip_location,web_devices,action_log,action_limits,push_queue from public,authenticated;
create or replace function trip_cleanup() returns trigger language plpgsql set search_path=pg_catalog,public as $body$ begin
if new.status not in ('Assigned','Picked up') then delete from trip_location where oid=new.id;end if;
if old.status is distinct from new.status and exists(select from web_devices where actor=new.user_id) then insert into push_queue(actor) values(new.user_id);end if;return new;end $body$;
drop trigger if exists trip_cleanup on orders;
create trigger trip_cleanup after update of status on orders for each row execute function trip_cleanup();
CREATE OR REPLACE FUNCTION public.pilot(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'pg_temp'
AS $function$
declare ticket support_tickets; requested_pence int; selected_price int; app pilot_applications; area_code text; extras jsonb;
 svc int; gratuity int:=coalesce((p->>'tip')::int,0); sched timestamptz:=(p->>'scheduled')::timestamptz; online_now boolean; problem text;
 u uuid:=auth.user_id()::uuid; k text; a text:=p->>'action'; i bigint:=(p->>'id')::bigint; r restaurants; d dishes; o orders; x jsonb; q int; s int:=0; v int:=0; z bigint; courier bigint; nxt text:=p->>'next'; codein text:=upper(trim(p->>'code')); pc text:=upper(trim(p->>'postcode'));
begin
 if u is not null and not exists(select from users where id=u) then
 insert into users(id,name,email,role) select au.id::uuid,left(au.name,60),au.email,'customer' from neon_auth."user" au where au.id::text=u::text on conflict do nothing;
 end if;
 if exists(select from users where id=u and not enabled) then raise exception 'Account paused'; end if;
 if u is not null and not exists(select from neon_auth.session ss join neon_auth."user" au on au.id=ss."userId" where au.id=u and ss."expiresAt">now() and not coalesce(au.banned,false)) then raise exception 'Session ended';end if;
 select role into k from users where id=u;
 select service into svc from pilot_config where id=1;
 if k is null and a is distinct from 'read' then raise exception 'Sign in first'; end if;
 select id,(online and approved) into courier,online_now from riders where user_id=u;
 if octet_length(p::text)>32000 then raise exception 'Request too large';end if;
 if a<>'read' then
 delete from action_limits where minute<now()-interval '2 hours';delete from trip_location where seen<now()-interval '120 seconds';
 insert into action_limits(actor,minute,hits) values(u,date_trunc('minute',now()),1) on conflict(actor,minute) do update set hits=action_limits.hits+1 returning hits into q;
 if q>45 then raise exception 'Please slow down';end if;q:=0;
 if k='admin' or a in ('apply','support','vehicle','hours','online','store') then insert into action_log(actor,action,target) values(u,a,coalesce(i::text,p->>'uid'));end if;
 end if;
 if a='gps' and k='rider' then
 perform 1 from orders b join deliveries dl on dl.order_id=b.id join riders rd on rd.id=dl.rider_id where b.id=i and rd.approved and rd.user_id=u and b.status in ('Assigned','Picked up') for update of b;
 if not found then raise exception 'No active assignment';end if;
 delete from trip_location where oid=i or seen<now()-interval '120 seconds';
 if not coalesce((p->>'stop')::boolean,false) then insert into trip_location values(i,courier,(p->>'lat')::float,(p->>'lng')::float,(p->>'accuracy')::float,clock_timestamp()); end if;
 return '{"ok":true}'::jsonb;
 elsif a='subscribe' then
 if p->>'endpoint' !~ '^https://(fcm.googleapis.com|updates.push.services.mozilla.com|[a-z0-9.-]+.push.apple.com)/' or length(p->>'endpoint')>1500 then raise exception 'Unsupported endpoint';end if;
 insert into web_devices values(u,p->>'endpoint',p->'keys') on conflict(endpoint) do update set keys=excluded.keys where web_devices.actor=u;return '{"ok":true}'::jsonb;
 elsif a='unsubscribe' then delete from web_devices where actor=u and endpoint=p->>'endpoint';return '{"ok":true}'::jsonb;
 elsif a='hours' and k='restaurant' then
 if jsonb_array_length(p->'hours')<>7 or exists(select from jsonb_array_elements_text(p->'hours') h where h<>'Closed' and (h !~ '^([01][0-9]|2[0-3]):[0-5][0-9]-(([01][0-9]|2[0-3]):[0-5][0-9]|24:00)$' or left(h,5)>=right(h,5))) then raise exception 'Invalid opening hours'; end if;
 update restaurants set hours=p->'hours',radius=(p->>'radius')::int where owner_id=u and approved;
 elsif a='seen' then update notifications set read_at=now() where user_id=u and read_at is null;
 elsif a='apply' and p->>'kind' in ('restaurant','rider') and k='customer' and length(trim(p->>'name')) between 2 and 60 and length(trim(p->>'detail')) between 2 and 80 and exists(select from pilot_zones where area=p->>'zone') then
 if exists(select from users where id=u and email='customer@bitepilot.example.com') then raise exception 'Create a dedicated customer account to apply'; end if;
 if p->>'kind'='restaurant' and (coalesce(length(trim(p->>'pickup')),0) not between 5 and 120 or coalesce((p->>'radius')::int,0) not between 1 and 30) then raise exception 'Enter a pickup location and radius';end if;
 delete from pilot_applications where uid=u and state='Declined';
 insert into pilot_applications(uid,kind,name,detail,zone,pickup,radius) values(u,p->>'kind',trim(p->>'name'),trim(p->>'detail'),p->>'zone',left(p->>'pickup',120),(p->>'radius')::int);
 elsif a='decision' and k='admin' then
 select * into app from pilot_applications where id=i and state='Pending' for update;
 if not found or app.kind not in ('rider','restaurant') then raise exception 'Application unavailable'; end if;
 if p->>'value'='true' then
 if exists(select from orders where user_id=app.uid and status not in ('Delivered','Cancelled')) then raise exception 'Finish active deliveries first'; end if;
 update users set role=app.kind,name=app.name where id=app.uid and role='customer';
 if not found then raise exception 'Account unavailable';end if;
 if app.kind='restaurant' then insert into restaurants(owner_id,internal_only,name,cuisine,approved,open,zone,pickup,radius,hours) values(app.uid,exists(select from users where id=app.uid and email like '%@bitepilot.example.com'),app.name,app.detail,true,false,app.zone,coalesce(app.pickup,app.name)||', London '||app.zone,coalesce(app.radius,10),to_jsonb(array_fill('09:00-21:00'::text,array[7])));
 else insert into riders(user_id,approved,online) values(app.uid,true,false); end if;
 end if;
 update pilot_applications set state=case when p->>'value'='true' then 'Approved' else 'Declined' end where id=i;
 insert into notifications(user_id,message) values(app.uid, 'Application · '||case when p->>'value'='true' then 'Approved' else 'Declined' end);
 elsif a='help' and k='customer' and length(trim(p->>'message')) between 3 and 400 and exists(select from orders where id=i and user_id=u) then
 if p->>'kind'='Refund' then
 requested_pence:=(p->>'amount')::int;
 perform from orders where id=i and user_id=u for update;
 if not exists(select from payments where order_id=i and status in ('Collected','Paid') and requested_pence between 1 and amount-coalesce(returned,0)) then raise exception 'Enter an amount within the remaining paid balance'; end if;
 if exists(select from support_tickets where order_id=i and kind='Refund' and status in ('open','Approved')) then raise exception 'A refund is already in progress';end if;
 end if;
 insert into support_tickets(user_id,order_id,message,kind,requested) values(u,i,p->>'message',case when p->>'kind'='Refund' then 'Refund' else 'Help' end,requested_pence);
 elsif a='resolve' and k='admin' and length(trim(p->>'reply')) between 2 and 300 then
 select * into ticket from support_tickets where id=i and status='open' for update;
 if not found then raise exception 'Request already closed';end if;
 if ticket.kind='Refund' and ticket.requested is not null then
 if p->>'decision'='Approved' then
 requested_pence:=(p->>'amount')::int;
 if not exists(select from payments where order_id=ticket.order_id and status in ('Collected','Paid') and requested_pence between 1 and least(ticket.requested,amount-coalesce(returned,0))) then raise exception 'Check approved amount';end if;
 elsif p->>'decision' is distinct from 'Declined' then raise exception 'Choose a refund decision';end if;
 update support_tickets set reply=p->>'reply',status=p->>'decision',decided_by=u,decided_at=now(),granted=requested_pence where id=i;
 else update support_tickets set reply=p->>'reply',status='Answered',decided_by=u,decided_at=now() where id=i;end if;
 insert into notifications(user_id,oid,message) select user_id,order_id,'Support · '||status||' · Order #'||order_id from support_tickets where id=i;
 elsif a='returned' and k='admin' then
 select * into ticket from support_tickets where id=i and status='Approved' and granted>0 for update;
 update payments set returned=coalesce(returned,0)+ticket.granted,status=case when coalesce(returned,0)+ticket.granted=amount then 'Refund recorded' else status end where order_id=ticket.order_id and method='Cash' and status='Collected' and coalesce(returned,0)+ticket.granted<=amount;
 if not found then raise exception 'No approved cash refund available';end if;
 update support_tickets set status='Cash returned' where id=i;
 insert into notifications(user_id,oid,message) values(ticket.user_id,ticket.order_id,'Cash refund recorded · Order #'||ticket.order_id);
 elsif a='cancel' and k='customer' then
 update orders set status='Cancelled' where id=i and user_id=u and status='Placed' and exists(select from payments where order_id=i and method='Cash');
 if not found then raise exception 'Contact support for cancellation';end if;
 update payments set status='Void' where order_id=i;
 elsif a='amend' and k='customer' then
 select * into o from orders where id=i and user_id=u and status='Placed' for update;
 if not found then raise exception 'Order already accepted';end if;
 select * into r from restaurants where id=o.restaurant_id;
 if not r.open or not pilot_open(r.hours,coalesce(sched,now())) or sched<now()+interval '30 minutes' or sched>now()+interval '7 days' then raise exception 'Choose an open delivery time 30 minutes to 7 days ahead';end if;
 if p->'lines' is not null and p->'lines'<>'null'::jsonb then
 if not exists(select from payments where order_id=i and method='Cash' and status='Due') then raise exception 'Only unpaid cash orders can change items';end if;
 if p->>'postcode' is not null then
 area_code:=pilot_area(pc);
 selected_price:=(pilot_rates(r.zone,r.fee,r.radius)->area_code->>1)::int;
 if selected_price is null or coalesce(length(trim(p->>'address')),0) not between 5 and 150 then raise exception 'Check street and delivery area';end if;
 if area_code<>o.zone then o.shipping:=selected_price; end if;
 o.zone:=area_code;
 insert into addresses(user_id,address,postcode) values(u,p->>'address',pc) returning id into o.address_id;
 end if;
 if (select count(*) from order_items where order_id=i)<>jsonb_array_length(p->'lines') or (select count(distinct value->>'line') from jsonb_array_elements(p->'lines'))<>jsonb_array_length(p->'lines') then raise exception 'Refresh the order before editing';end if;
 for x in select value from jsonb_array_elements(p->'lines') loop
 q:=(x->>'qty')::int;
 if coalesce(q,-1) not between 0 and 20 then raise exception 'Choose quantities between 0 and 20';end if;
 if q=0 then delete from order_items where order_id=i and id=(x->>'line')::bigint;
 elsif x->>'dish' is not null and exists(select from order_items where order_id=i and id=(x->>'line')::bigint and dish_id<>(x->>'dish')::bigint) then
 select * into d from dishes where id=(x->>'dish')::bigint and restaurant_id=o.restaurant_id and available for share;
 if not found then raise exception 'Replacement unavailable';end if;
 update order_items set quantity=q,dish_id=d.id,unit_price=d.price,options=jsonb_build_object('name',d.name,'large',false,'extras','[]'::jsonb,'note','') where order_id=i and id=(x->>'line')::bigint;
 else update order_items set quantity=q where order_id=i and id=(x->>'line')::bigint and (quantity>=q or exists(select from dishes where dishes.id=order_items.dish_id and available));end if;
 if not found then raise exception 'Item unavailable';end if;
 end loop;
 select sum(unit_price*quantity) into s from order_items where order_id=i;
 if s is null or s<r.minimum then raise exception 'Minimum spend not reached';end if;
 v:=round(s*o.discount_rate/100.0);
 s:=s-v+o.shipping+o.service+o.tip;
 if s is distinct from (p->>'total')::int then raise exception 'Review updated total';end if;
 update payments set amount=s where order_id=i;
 o.total:=s;o.discount:=v;
 end if;
 update orders set address_id=o.address_id,zone=o.zone,shipping=o.shipping,total=o.total,discount=o.discount,instructions=left(p->>'instructions',180),scheduled=sched,eta_at=case when sched is not distinct from o.scheduled then o.eta_at else coalesce(sched,now()+make_interval(mins=>r.eta+case when r.busy then 15 else 0 end)) end where id=i;
 elsif a='profile' and k='customer' and length(trim(p->>'name')) between 1 and 60 then
 update users set name=trim(p->>'name'),phone=left(p->>'phone',24) where id=u;
 elsif a='address' and k='customer' and pc ~ '^[A-Z]{1,2}[0-9][0-9A-Z]? ?[0-9][A-Z]{2}$' and length(trim(p->>'address')) between 5 and 150 then
 insert into addresses(user_id,postcode,address,saved) values(u,pc,p->>'address',true);
 elsif a='forget' then update addresses set saved=false where user_id=u and id=i;
 elsif a='store' and k='restaurant' then
 if p->>'open'='true' and not exists(select from dishes dm join restaurants rm on rm.id=dm.restaurant_id where rm.owner_id=u and dm.available) then raise exception 'Add an available dish before opening';end if;
 update restaurants set open=(p->>'open')::boolean,busy=(p->>'busy')::boolean where owner_id=u and approved;
 elsif a='reply' and k='restaurant' then
 update reviews set reply=left(p->>'reply',300) where order_id=i and exists(select from orders b join restaurants rr on rr.id=b.restaurant_id where b.id=i and rr.owner_id=u and rr.approved);
 elsif a='vehicle' and k='rider' and p->>'vehicle' in ('Bicycle','Car','Scooter') then update riders set vehicle=p->>'vehicle' where user_id=u and approved;
 elsif a='online' and k='rider' then update riders set online=(p->>'value')::boolean where id=courier and approved and (vehicle is not null or not (p->>'value')::boolean);
 elsif a='pass' and k='rider' and courier is not null and exists(select from orders where id=i and status='Ready') then insert into pilot_passes values(courier,i) on conflict do nothing;
 elsif a='settings' and k='admin' and (p->>'service')::int between 0 and 2000 and (p->>'fee')::int between 0 and 2000 and (p->>'rate')::int between 0 and 100 then
 update pilot_config set service=(p->>'service')::int where id=1;
 update restaurants set fee=(p->>'fee')::int,commission=(p->>'rate')::int;
 elsif a='user' and k='admin' then
 update users set enabled=(p->>'value')::boolean where id=(p->>'uid')::uuid and role='customer' and email not like '%@bitepilot.example.com';
 elsif a='refund' and k='admin' then
 update payments set status='Refund recorded',returned=amount where order_id=i and method='Cash' and status='Collected' and coalesce(returned,0)=0 and not exists(select from support_tickets where order_id=i and kind='Refund' and status in ('open','Approved'));
 if not found then raise exception 'Resolve open requests in Inbox or check the refund balance';end if;
 elsif a='save' then
 insert into favourites values(u,i) on conflict do nothing;
 elsif a='remove' then delete from favourites where uid=u and rid=i;
 elsif a='order' and k='customer' then
 select * into r from restaurants where id=i and approved and open and (not internal_only or exists(select from users where id=u and email like '%@bitepilot.example.com')) for share;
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
 update orders set zone=area_code,promo=codein,service=svc,tip=gratuity,scheduled=sched,rate=r.commission,eta_at=coalesce(sched,now()+make_interval(mins=>r.eta+case when r.busy then 15 else 0 end)) where id=z;
 for x in select value from jsonb_array_elements(p->'items') loop
 select * into d from dishes where id=(x->>'id')::bigint and restaurant_id=i and available for share;
 q:=(x->>'qty')::int;
 if d.id is null or coalesce(q,0) not between 1 and 20 then raise exception 'Item unavailable or quantity invalid'; end if;
 if x->>'large'='true' then d.price:=d.price+200; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'price',m.price)),'[]'),d.price+coalesce(sum(m.price),0) into extras,d.price from modifiers m where m.specific and m.dish_id=d.id and m.id in(select value::bigint from jsonb_array_elements_text(x->'extras'));
 if jsonb_array_length(extras)<>coalesce(jsonb_array_length(x->'extras'),0) then raise exception 'Invalid extras';end if;
 s:=s+q*d.price;
 insert into order_items(order_id,dish_id,quantity,unit_price,options) values(z,d.id,q,d.price,jsonb_build_object('extras',extras,'name',d.name,'large',x->>'large'='true','note',left(x->>'note',100)));
 end loop;
 if s<r.minimum then raise exception 'Minimum spend not reached'; end if;
 if coalesce(codein,'')<>'' then select percent into v from promos where code=codein and active; if not found then raise exception 'Invalid promo'; end if; end if;
 v:=round(s*v/100.0);
 if (p->>'total')::int is distinct from s-v+r.fee+svc+gratuity then raise exception 'Price changed. Refresh and review your basket'; end if;
 update orders set discount_rate=coalesce((select percent from promos where code=codein),0),total=s-v+r.fee+svc+gratuity,discount=v where id=z;
 insert into payments(order_id,amount,method,status) values(z,s-v+r.fee+svc+gratuity,case when p->>'method'='Stripe' then 'Stripe' else 'Cash' end,'Due');
 elsif a='step' then
 select * into o from orders where id=i for update;
 if k='restaurant' and exists(select from restaurants where id=o.restaurant_id and owner_id=u and approved) and (o.status,nxt) in (('Placed','Accepted'),('Accepted','Preparing'),('Preparing','Ready'),('Placed','Cancelled')) then
 if nxt='Accepted' then
 q:=coalesce((p->>'prep')::int,20);
 if q not between 5 and 90 then raise exception 'Choose 5–90 minutes'; end if;
 update orders set prep=q,eta_at=case when q=prep then eta_at else greatest(eta_at,scheduled,now()+make_interval(mins=>q+10)) end where id=i;
 end if;
 if nxt='Ready' and o.scheduled>now()+interval '20 minutes' then raise exception 'Dispatch opens 20 minutes before scheduled delivery'; end if;
 elsif k='rider' and courier is not null and online_now and not exists(select from pilot_passes where rid=courier and oid=i) and o.status='Ready' and nxt='Assigned' then
 insert into deliveries(order_id,rider_id,status) values(i,courier,nxt);
 elsif k='rider' and exists(select from deliveries where order_id=i and rider_id=courier) and (o.status,nxt) in (('Assigned','Picked up'),('Picked up','Delivered')) then
 if o.attempts>=8 or lower(trim(p->>'pin')) is distinct from (case when nxt='Picked up' then o.pickup_code else o.drop_code end) then
 update orders set attempts=attempts+1 where id=i;
 return jsonb_build_object('error',case when o.attempts>=8 then 'Too many attempts. Contact admin.' else 'Incorrect confirmation code' end);
 end if;
 update orders set attempts=0 where id=i;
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
 if p->>'type'='rider' then update riders set approved=(p->>'value')::boolean where id=i and exists(select from users where id=riders.user_id and enabled);
 else update restaurants set approved=(p->>'value')::boolean where id=i and not internal_only; end if;
 elsif a='promo' and k='admin' and codein ~ '^[A-Z0-9]{3,20}$' then
 insert into promos(code,percent,active) values(codein,(p->>'percent')::int,(p->>'active')::boolean) on conflict(code) do update set percent=excluded.percent,active=excluded.active;
 elsif a is distinct from 'read' then raise exception 'Action unavailable'; end if;
 return jsonb_build_object('uid',u,'role',k,'created',z,'service',svc,
 'zones',(select jsonb_object_agg(area,jsonb_build_array(lat,lng)) from pilot_zones),
 'extras',(select jsonb_agg(m order by m.id) from modifiers m join dishes md on md.id=m.dish_id join restaurants mr on mr.id=md.restaurant_id where m.specific and case when k='restaurant' then mr.owner_id=u else mr.approved end),
 'alerts',(select jsonb_agg(jsonb_build_object('id',nt.id,'message',nt.message,'read',nt.read_at,'date',nt.created) order by nt.id desc) from (select distinct on (nn.oid,nn.message,nn.created) nn.* from notifications nn where nn.user_id=u and not exists(select from orders bo where bo.id=nn.oid and bo.created_at=nn.created and nn.message like '%Order amended') order by nn.oid,nn.message,nn.created,nn.id desc) nt),
 'refunds',(select jsonb_agg(to_jsonb(t)||jsonb_build_object('customer',c.name,'agent',m.name,'orderTotal',ord.total,'paidTotal',pay.amount,'returned',coalesce(pay.returned,0)) order by t.id desc) from support_tickets t join orders ord on ord.id=t.order_id join users c on c.id=t.user_id left join users m on m.id=t.decided_by left join payments pay on pay.order_id=ord.id where k='admin' and t.kind='Refund'),
 'locations',(select jsonb_agg(t) from trip_location t join orders b on b.id=t.oid join deliveries dl on dl.order_id=b.id and dl.rider_id=t.rid where b.user_id=u and k='customer' and b.status in ('Assigned','Picked up') and t.seen>now()-interval '120 seconds'),
 'tickets',(select jsonb_agg(t order by t.id desc) from support_tickets t where user_id=u or k='admin'),
 'applications',(select jsonb_agg(t order by t.id desc) from pilot_applications t where uid=u or k='admin'),
 'profile',(select jsonb_build_object('name',name,'phone',phone,'email',email) from users where id=u),
 'addresses',(select jsonb_agg(jsonb_build_object('id',id,'address',address,'postcode',postcode) order by id desc) from addresses where user_id=u and saved),
 'people',(select jsonb_agg(jsonb_build_object('uid',id,'name',name,'role',role,'enabled',enabled,'demo',email='customer@bitepilot.example.com') order by name) from users where k='admin'),
 'restaurants',(select jsonb_agg(jsonb_build_object('id',id,'name',name,'fee',fee,'minimum',minimum,'cuisine',cuisine,'approved',approved,'manual',open,'open',open and pilot_open(hours,now()),'hours',hours,'zone',zone,'radius',radius,'rates',pilot_rates(zone,fee,radius),'busy',busy,'eta',eta,'pickup',pickup,'rate',commission) order by id) from restaurants where (not internal_only or exists(select from users where id=u and email like '%@bitepilot.example.com')) and case when k='restaurant' then owner_id=u else approved or k='admin' end),
 'dishes',(select jsonb_agg(dd order by dd.id) from dishes dd join restaurants dr on dr.id=dd.restaurant_id where (not dr.internal_only or exists(select from users where id=u and email like '%@bitepilot.example.com')) and case when k='restaurant' then dr.owner_id=u else dd.available and dr.approved end),
 'saved',(select jsonb_agg(rid) from favourites where uid=u),
 'promos',(select jsonb_agg(t) from promos t where active or k='admin'),
 'riders',(select jsonb_agg(jsonb_build_object('id',id,'approved',approved,'online',online,'vehicle',vehicle)) from riders where k='admin' or user_id=u),
 'reviews',coalesce((select jsonb_agg(jsonb_build_object('rid',b.restaurant_id,'rating',t.rating,'comment',t.comment,'reply',t.reply,'order',case when b.user_id=u or k='restaurant' then b.id end)) from reviews t join orders b on b.id=t.order_id join restaurants rv on rv.id=b.restaurant_id where case when k='restaurant' then rv.owner_id=u else rv.approved end),'[]'::jsonb),
 'orders',(select jsonb_agg(jsonb_build_object('id',b.id,'rid',b.restaurant_id,'returned',coalesce(pay.returned,0),'street',case when b.user_id=u then ad.address end,'postcode',case when b.user_id=u then ad.postcode end,'status',b.status,'zone',b.zone,'discountRate',b.discount_rate,'legacy',b.legacy,'instructions',b.instructions,'shop',rr.name,'pickup',rr.pickup,'eta',b.eta_at,'prep',b.prep,'scheduled',b.scheduled,'tip',b.tip,'service',b.service,'rate',b.rate,'completed',dl.completed,'rider',case when dl.id is not null then (select case when ru.email='rider@bitepilot.example.com' then 'Alex · Bicycle' else ru.name||' · '||coalesce(ra.detail,'Rider') end from riders rd join users ru on ru.id=rd.user_id left join pilot_applications ra on ra.uid=ru.id where rd.id=dl.rider_id) end,'review',(select jsonb_build_object('rating',vr.rating,'comment',vr.comment,'reply',vr.reply) from reviews vr where vr.order_id=b.id),'pin',case when k='restaurant' and b.status in ('Ready','Assigned') then upper(b.pickup_code) when b.user_id=u and b.status not in ('Cancelled','Delivered') then upper(b.drop_code) end,'total',b.total,'date',b.created_at,'discount',b.discount,'shipping',b.shipping,'method',pay.method,'payment',pay.status,'address',case when k='customer' or (k='rider' and dl.rider_id=courier and b.status in ('Assigned','Picked up')) then ad.address||', '||ad.postcode else split_part(ad.postcode,' ',1) end,'items',(select jsonb_agg(jsonb_build_object('line',l.id,'id',l.dish_id,'qty',l.quantity,'price',l.unit_price,'options',l.options)) from order_items l where l.order_id=b.id)) order by b.id desc)
 from orders b join restaurants rr on rr.id=b.restaurant_id join addresses ad on ad.id=b.address_id join payments pay on pay.order_id=b.id left join deliveries dl on dl.order_id=b.id
 where b.request_key is not null and ((k='customer' and b.user_id=u) or k='admin' or (k='restaurant' and rr.owner_id=u and b.status<>'Awaiting payment') or (k='rider' and courier is not null and exists(select from riders where id=courier and approved) and ((b.status='Ready' and online_now and not exists(select from pilot_passes where rid=courier and oid=b.id)) or dl.rider_id=courier)))));
end $function$
;