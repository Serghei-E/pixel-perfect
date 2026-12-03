do $$ declare t text; begin
  foreach t in array array['shifts','shift_swap_requests','staff_availability','waste_records','stockout_reports','sales_records','suppliers','recommendations'] loop
    execute format('drop policy if exists "team read %1$s" on public.%1$I', t);
    execute format('drop policy if exists "team write %1$s" on public.%1$I', t);
    execute format('drop policy if exists "team update %1$s" on public.%1$I', t);
    execute format('drop policy if exists "team delete %1$s" on public.%1$I', t);
  end loop;
  foreach t in array array['shifts','waste_records','stockout_reports','sales_records','suppliers','recommendations'] loop
    execute format('create policy "members read %1$s" on public.%1$I for select to authenticated using (business_id = public.my_business_id())', t);
    execute format('create policy "managers delete %1$s" on public.%1$I for delete to authenticated using (business_id = public.my_business_id() and public.is_cafe_manager())', t);
  end loop;
  foreach t in array array['shifts','sales_records','suppliers','recommendations'] loop
    execute format('create policy "managers add %1$s" on public.%1$I for insert to authenticated with check (business_id = public.my_business_id() and public.is_cafe_manager())', t);
    execute format('create policy "managers update %1$s" on public.%1$I for update to authenticated using (business_id = public.my_business_id() and public.is_cafe_manager()) with check (business_id = public.my_business_id())', t);
  end loop;
  foreach t in array array['waste_records','stockout_reports'] loop
    execute format('create policy "members add %1$s" on public.%1$I for insert to authenticated with check (business_id = public.my_business_id())', t);
    execute format('create policy "managers update %1$s" on public.%1$I for update to authenticated using (business_id = public.my_business_id() and public.is_cafe_manager()) with check (business_id = public.my_business_id())', t);
  end loop;
end $$;

create policy "staff confirm own shifts" on public.shifts for update to authenticated
  using (business_id = public.my_business_id() and profile_id = public.my_profile_id())
  with check (business_id = public.my_business_id() and profile_id = public.my_profile_id());

create policy "members read swaps" on public.shift_swap_requests for select to authenticated
  using (exists (select 1 from public.shifts s where s.id = shift_id and s.business_id = public.my_business_id()));
create policy "members request swaps" on public.shift_swap_requests for insert to authenticated
  with check (requested_by = public.my_profile_id() and exists (select 1 from public.shifts s where s.id = shift_id and s.business_id = public.my_business_id()));
create policy "managers decide swaps" on public.shift_swap_requests for update to authenticated
  using (public.is_cafe_manager() and exists (select 1 from public.shifts s where s.id = shift_id and s.business_id = public.my_business_id()));
create policy "managers delete swaps" on public.shift_swap_requests for delete to authenticated
  using (public.is_cafe_manager() and exists (select 1 from public.shifts s where s.id = shift_id and s.business_id = public.my_business_id()));

create policy "members read availability" on public.staff_availability for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = profile_id and p.business_id = public.my_business_id()));
create policy "self or managers add availability" on public.staff_availability for insert to authenticated
  with check (profile_id = public.my_profile_id() or (public.is_cafe_manager() and exists (select 1 from public.profiles p where p.id = profile_id and p.business_id = public.my_business_id())));
create policy "self or managers update availability" on public.staff_availability for update to authenticated
  using (profile_id = public.my_profile_id() or (public.is_cafe_manager() and exists (select 1 from public.profiles p where p.id = profile_id and p.business_id = public.my_business_id())));
create policy "self or managers delete availability" on public.staff_availability for delete to authenticated
  using (profile_id = public.my_profile_id() or (public.is_cafe_manager() and exists (select 1 from public.profiles p where p.id = profile_id and p.business_id = public.my_business_id())));

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
declare b_id uuid; l_id uuid; r public.app_role; sr public.staff_role;
begin
  select id into b_id from public.businesses order by created_at limit 1;
  select id into l_id from public.locations where business_id = b_id order by created_at limit 1;
  r := case new.email when 'owner@cafeflow.demo' then 'owner' when 'manager@cafeflow.demo' then 'manager' else 'staff' end::public.app_role;
  sr := case r when 'staff' then 'barista' else 'manager' end::public.staff_role;
  insert into public.profiles (user_id, business_id, location_id, full_name, email, staff_role, hourly_cost)
  values (new.id, b_id, l_id, coalesce(nullif(new.raw_user_meta_data->>'full_name',''), split_part(new.email,'@',1)),
          new.email, sr, case when r = 'staff' then 14 else 22 end)
  on conflict (user_id) do nothing;
  insert into public.user_roles (user_id, role) values (new.id, r) on conflict do nothing;
  return new;
end; $$;