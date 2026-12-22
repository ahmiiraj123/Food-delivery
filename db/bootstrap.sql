-- Neon SQL editor only. Replace the UUID with your own verified Neon Auth user ID after signing up and opening Profile.
do $$ declare owner_id uuid:='00000000-0000-0000-0000-000000000000';begin
lock table public.users in share row exclusive mode;
if exists(select from public.users where role='admin' and enabled) then raise exception 'Already provisioned';end if;
update public.users u set role='admin' from neon_auth."user" a where u.id=owner_id and a.id=u.id and a."emailVerified" and not coalesce(a.banned,false) and u.enabled and u.role='customer' and a.email not like '%@bitepilot.example.com';
if not found then raise exception 'Verified account required';end if;
insert into action_log(actor,action) values(owner_id,'bootstrap');end $$;