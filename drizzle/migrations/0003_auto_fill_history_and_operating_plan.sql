CREATE OR REPLACE FUNCTION public._fill_demo_history(p_bid uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare s_from date; w_from date;
begin
  select coalesce(max(sold_on)+1, current_date-90) into s_from from sales_records where business_id=p_bid;
  if s_from <= current_date then
    insert into sales_records(business_id,location_id,product_id,sold_on,quantity,revenue)
    select p_bid, l.id, p.id, d::date, q, q*p.price
    from locations l cross join products p cross join generate_series(s_from, current_date, interval '1 day') d
    cross join lateral (select greatest(1, round(p.base_daily_demand
      * case when extract(dow from d) in (0,6) then 1.2 else 1 end
      * case when l.name ilike '%kalamaja%' then 0.8 else 1 end
      * (0.8 + random()*0.4))::int) q) z
    where l.business_id=p_bid and p.business_id=p_bid and p.active;
  end if;
  select coalesce(max(occurred_at)::date+1, current_date-30) into w_from from waste_records where business_id=p_bid;
  if w_from <= current_date then
    insert into waste_records(business_id,location_id,product_id,quantity,cost,reason,occurred_at)
    select p_bid, l.id, p.id, q, q*p.unit_cost,
      (array['Overproduction','Expired','Damaged','Overproduction','Incorrect preparation'])[1+floor(random()*5)::int],
      d + interval '17 hours'
    from locations l cross join generate_series(w_from, current_date, interval '1 day') d
    cross join lateral (select * from products where business_id=p_bid and active and l.id is not null order by random() limit 2) p
    cross join lateral (select 1+floor(random()*5)::int q) z
    where l.business_id=p_bid;
  end if;
end $$;

CREATE OR REPLACE FUNCTION public._ensure_recommendations(p_location uuid, p_date date, p_plan uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare bid uuid; lname text; total int; baristas int; dname text := to_char(p_date,'FMDay');
begin
  if exists (select 1 from recommendations where location_id=p_location and rec_date=p_date) then return; end if;
  select business_id, name into bid, lname from locations where id=p_location;
  insert into recommendations(business_id,location_id,rec_date,category,title,detail,reason,status)
  select bid, p_location, p_date, 'production', 'Prepare '||i.recommended_qty||' '||lower(p.name),
    'Recommended for '||dname||' at '||lname, i.reason, 'system'
  from production_items i join products p on p.id=i.product_id
  where i.plan_id=p_plan order by i.recommended_qty desc limit 3;

  select coalesce(sum(expected_demand),0) into total from production_items where plan_id=p_plan;
  baristas := greatest(2, least(4, ceil(total/110.0)::int));
  insert into recommendations(business_id,location_id,rec_date,category,title,detail,reason,status)
  values (bid,p_location,p_date,'staffing','Schedule '||baristas||' baristas from 08:00–11:00','Morning peak cover',
    'About '||total||' items are expected on this '||dname||'; roughly one barista per 110 items covers the morning rush.','system');

  insert into recommendations(business_id,location_id,rec_date,category,title,detail,reason,status)
  select bid,p_location,p_date,'inventory','Order '||ceil(greatest(g.min_stock*1.5, g.avg_daily_usage*3)-g.current_stock)||' '||g.unit||' of '||lower(g.name),
    'Suggested order for '||to_char(p_date+1,'FMDay'),
    'Current stock of '||g.current_stock||' '||g.unit||' is below the '||g.min_stock||' '||g.unit||' minimum; daily use averages '||g.avg_daily_usage||' '||g.unit||'.','system'
  from ingredients g where g.business_id=bid and (g.location_id=p_location or g.location_id is null) and g.current_stock < g.min_stock
  order by g.current_stock/nullif(g.min_stock,0) limit 2;

  insert into recommendations(business_id,location_id,rec_date,category,title,detail,reason,status)
  select bid,p_location,p_date,'production','Reduce sandwich production after 15:00','Afternoon adjustment',
    w.n||' sandwiches were thrown away here in the last 14 days, mostly late in the day.','system'
  from (select sum(r.quantity)::int n from waste_records r join products p on p.id=r.product_id
        where r.location_id=p_location and p.category='Sandwiches' and r.occurred_at >= p_date-14 and r.occurred_at < p_date+1) w
  where w.n > 0;
end $$;

ALTER FUNCTION public.ensure_production_plan(uuid, date) RENAME TO _build_production_plan;

CREATE OR REPLACE FUNCTION public.ensure_production_plan(p_location uuid, p_date date)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
declare pid uuid; bid uuid;
begin
  if auth.uid() is null then raise exception 'Not signed in'; end if;
  select business_id into bid from locations where id=p_location;
  if bid is null then raise exception 'Unknown location'; end if;
  perform public._fill_demo_history(bid);
  pid := public._build_production_plan(p_location, p_date);
  perform public._ensure_recommendations(p_location, p_date, pid);
  return pid;
end $$;

REVOKE EXECUTE ON FUNCTION public._fill_demo_history(uuid) FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public._ensure_recommendations(uuid, date, uuid) FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public._build_production_plan(uuid, date) FROM public, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.ensure_production_plan(uuid, date) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.ensure_production_plan(uuid, date) TO authenticated;