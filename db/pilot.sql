do $outer$ begin
insert into users(id,name,email,role) select id::uuid,name,email,name from (values
('3767baeb-f8f7-46fc-8153-cc57b05a7305','customer'),
('b3afa76d-6a43-4508-9fa1-475609d861e9','restaurant'),
('d3fd4bd9-ae37-4972-b5b9-a5e3b12f9ca0','rider'),
('645f7c82-b93c-4517-add5-90cd5221f873','admin')) a(id,name) cross join lateral (select name||'@bitepilot.example.com' email) b on conflict do nothing;
insert into riders(user_id,approved,online) select id,true,true from users where email='rider@bitepilot.example.com' and not exists(select from riders where user_id=users.id);
update restaurants set owner_id='b3afa76d-6a43-4508-9fa1-475609d861e9' where id in (1,2,3) and owner_id is null;
insert into dishes(restaurant_id,name,description,price) select * from (values
(1,'Double smash','Two beef patties, cheddar and pickles',1250),(1,'Skin-on fries','Sea salt and rosemary',350),(1,'Crispy chicken','Buttermilk chicken and slaw',1049),
(2,'Butter chicken','Creamy tomato curry with basmati',1295),(2,'Garlic naan','Tandoor baked with coriander',295),(2,'Chana masala','Chickpeas, ginger and cumin',850),
(3,'Diavola','Spicy salami, chilli and mozzarella',1299),(3,'Garlic bread','Fresh parsley and olive oil',425),(3,'Funghi','Wild mushrooms and fresh thyme',1150)) v(r,n,d,p) where not exists(select from dishes where name=n and restaurant_id=r);
create table if not exists favourites(uid uuid references users, rid bigint references restaurants,primary key(uid,rid));
alter table favourites enable row level security;
alter table orders add column if not exists request_key uuid unique;
alter table orders add column if not exists discount int default 0;
alter table orders add column if not exists shipping int default 0;
revoke all on all tables in schema public from anonymous,authenticated;
grant usage on schema public to anonymous,authenticated;
create or replace function public.pilot(p jsonb) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $
declare
 u uuid:=auth.user_id()::uuid; k text; a text:=p->>'action'; i bigint:=(p->>'id')::bigint; r restaurants; d dishes; o orders; x jsonb; q int; s int:=0; v int:=0; z bigint; courier bigint; nxt text:=p->>'next'; codein text:=upper(trim(p->>'code')); pc text:=upper(trim(p->>'postcode'));
begin
 select role into k from users where id=u;
 if k is null and a is distinct from 'read' then raise exception 'Sign in with a pilot account'; end if;
 select id into courier from riders where user_id=u and approved;
 if a='save' then
 insert into favourites values(u,i) on conflict do nothing;
 elsif a='remove' then delete from favourites where uid=u and rid=i;
 elsif a='order' and k='customer' then
 select * into r from restaurants where id=i and approved and open for share;
 if r.id is null or coalesce(jsonb_array_length(p->'items'),0) not between 1 and 40 or p->>'key' is null then raise exception 'Check basket and restaurant'; end if;
 if coalesce(pc,'') !~ '^[A-Z]{1,2}[0-9][0-9A-Z]? ?[0-9][A-Z]{2}
revoke all on function public.pilot(jsonb) from public;grant execute on function public.pilot(jsonb) to authenticated,anonymous; notify pgrst,'reload schema'; end $outer$; or coalesce(length(trim(p->>'address')),0) not between 5 and 150 then raise exception 'Enter a street address and UK postcode'; end if;
 insert into addresses(user_id,address,postcode) values(u,p->>'address',pc) returning id into z;
 insert into orders(user_id,restaurant_id,address_id,status,total,request_key,shipping) values(u,i,z,case when p->>'method'='Stripe' then 'Awaiting payment' else 'Placed' end,0,(p->>'key')::uuid,r.fee) returning id into z;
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
 if (p->>'total')::int is distinct from s-v+r.fee then raise exception 'Price changed. Refresh and review your basket'; end if;
 update orders set total=s-v+r.fee,discount=v where id=z;
 insert into payments(order_id,amount,method,status) values(z,s-v+r.fee,case when p->>'method'='Stripe' then 'Stripe' else 'Cash' end,'Due');
 elsif a='step' then
 select * into o from orders where id=i for update;
 if k='restaurant' and exists(select from restaurants where id=o.restaurant_id and owner_id=u and approved) and (o.status,nxt) in (('Placed','Accepted'),('Accepted','Preparing'),('Preparing','Ready'),('Placed','Cancelled')) then null;
 elsif k='rider' and courier is not null and o.status='Ready' and nxt='Assigned' then
 insert into deliveries(order_id,rider_id,status) values(i,courier,nxt);
 elsif k='rider' and exists(select from deliveries where order_id=i and rider_id=courier) and (o.status,nxt) in (('Assigned','Picked up'),('Picked up','Delivered')) then
 update deliveries set status=nxt where order_id=i;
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
 elsif a='approve' and k='admin' then
 if p->>'type'='rider' then update riders set approved=(p->>'value')::boolean where id=i;
 else update restaurants set approved=(p->>'value')::boolean where id=i; end if;
 elsif a='promo' and k='admin' and codein ~ '^[A-Z0-9]{3,20}
revoke all on function public.pilot(jsonb) from public;grant execute on function public.pilot(jsonb) to authenticated,anonymous; notify pgrst,'reload schema'; end $outer$; then
 insert into promos(code,percent,active) values(codein,(p->>'percent')::int,(p->>'active')::boolean) on conflict(code) do update set percent=excluded.percent,active=excluded.active;
 elsif a is distinct from 'read' then raise exception 'Action unavailable'; end if;
 return jsonb_build_object('role',k,'created',z,
 'restaurants',(select jsonb_agg(jsonb_build_object('id',id,'name',name,'fee',fee,'minimum',minimum,'cuisine',cuisine,'approved',approved,'open',open) order by id) from restaurants where approved or k='admin' or owner_id=u),
 'dishes',(select jsonb_agg(dd order by dd.id) from dishes dd where dd.available or k='restaurant'),
 'saved',(select jsonb_agg(rid) from favourites where uid=u),
 'promos',(select jsonb_agg(t) from promos t where active or k='admin'),
 'riders',(select jsonb_agg(jsonb_build_object('id',id,'approved',approved)) from riders where k='admin' or user_id=u),
 'reviews',(select jsonb_agg(jsonb_build_object('rid',b.restaurant_id,'rating',t.rating,'comment',t.comment,'order',b.id)) from reviews t join orders b on b.id=t.order_id),
 'orders',(select jsonb_agg(jsonb_build_object('id',b.id,'rid',b.restaurant_id,'status',b.status,'total',b.total,'date',b.created_at,'discount',b.discount,'shipping',b.shipping,'method',pay.method,'payment',pay.status,'address',case when k='customer' or (k='rider' and dl.rider_id=courier and b.status in ('Assigned','Picked up')) then ad.address||', '||ad.postcode else split_part(ad.postcode,' ',1) end,'items',(select jsonb_agg(jsonb_build_object('qty',l.quantity,'price',l.unit_price,'options',l.options)) from order_items l where l.order_id=b.id)) order by b.id desc)
 from orders b join restaurants rr on rr.id=b.restaurant_id join addresses ad on ad.id=b.address_id join payments pay on pay.order_id=b.id left join deliveries dl on dl.order_id=b.id
 where b.request_key is not null and (b.user_id=u or k='admin' or (k='restaurant' and rr.owner_id=u and b.status<>'Awaiting payment') or (k='rider' and courier is not null and (b.status='Ready' or dl.rider_id=courier)))));
end $;
revoke all on function public.pilot(jsonb) from public;grant execute on function public.pilot(jsonb) to authenticated,anonymous; notify pgrst,'reload schema'; end $outer$;