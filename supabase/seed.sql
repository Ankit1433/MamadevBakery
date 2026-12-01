-- Sample catalogue for local development. Replace products, prices and areas before going live.
insert into public.categories (id, name, image) values
  ('10000000-0000-0000-0000-000000000001', 'Bread & buns', 'assets/images/bread.webp'),
  ('10000000-0000-0000-0000-000000000002', 'Biscuits & cookies', 'assets/images/cookies.webp'),
  ('10000000-0000-0000-0000-000000000003', 'Khari & toast', 'assets/images/khari.webp'),
  ('10000000-0000-0000-0000-000000000004', 'Cakes & pastries', 'assets/images/cake.webp'),
  ('10000000-0000-0000-0000-000000000005', 'Namkeen', 'assets/images/namkeen.webp'),
  ('10000000-0000-0000-0000-000000000006', 'Chocolates', 'assets/images/chocolate.webp'),
  ('10000000-0000-0000-0000-000000000007', 'Cold drinks', 'assets/images/drinks.webp'),
  ('10000000-0000-0000-0000-000000000008', 'Packaged snacks', 'assets/images/toast.webp'),
  ('10000000-0000-0000-0000-000000000009', 'Celebration essentials', 'assets/images/celebration.webp'),
  ('10000000-0000-0000-0000-000000000010', 'Combos & offers', 'assets/images/combos.webp')
on conflict (id) do nothing;

insert into public.delivery_zones (id, name, minimum, fee, areas, preorder_only) values
  ('30000000-0000-0000-0000-000000000001', 'Zone A · 0–1 km', 19900, 3000, 'Udhna Teen Rasta, Udhna Gam', false),
  ('30000000-0000-0000-0000-000000000002', 'Zone B · 1–2 km', 29900, 4500, 'Bamroli Road, Pandesara', false),
  ('30000000-0000-0000-0000-000000000003', 'Zone C · Bulk preorder', 49900, 6000, 'Bhestan, Althan', true)
on conflict (id) do nothing;

insert into public.products (
  id, category_id, name, price, mrp, cost, low_stock, description, brand, size,
  image, ingredients, allergens, vegetarian, featured
) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001',
   'Fresh milk bread', 4500, 5000, 3000, 8,
   'A soft golden loaf for morning toast and everyday sandwiches.', 'House Bakery', '400 g',
   'assets/images/bread.webp', 'Wheat flour, milk, sugar, yeast, salt', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002',
   'Jeera butter cookies', 9500, 11000, 5500, 6,
   'Crisp, buttery cookies with a pinch of roasted cumin.', 'House Bakery', '200 g',
   'assets/images/cookies.webp', 'Wheat flour, butter, sugar, cumin', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000003',
   'Classic butter khari', 8500, 9900, 5000, 6,
   'Flaky puff pastry twists made for dunking in a hot cup of chai.', 'House Bakery', '200 g',
   'assets/images/khari.webp', 'Wheat flour, butter, salt', 'Wheat, milk', true, true),
  ('20000000-0000-0000-0000-000000000004', '10000000-0000-0000-0000-000000000004',
   'Chocolate truffle cake', 49900, 54900, 31000, 3,
   'Eggless chocolate sponge layered with rich chocolate ganache.', 'House Bakery', '500 g',
   'assets/images/cake.webp', 'Wheat flour, cream, cocoa, chocolate, sugar', 'Wheat, milk, soy', true, true),
  ('20000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000005',
   'Surti masala chevdo', 10500, 11500, 6200, 5,
   'A crunchy Surti-style mix with mild spices and roasted peanuts.', 'House Bakery', '250 g',
   'assets/images/namkeen.webp', 'Rice flakes, gram flour, peanuts, spices', 'Peanuts', true, false),
  ('20000000-0000-0000-0000-000000000006', '10000000-0000-0000-0000-000000000006',
   'Almond dark chocolate', 12000, 13000, 7700, 5,
   'Roasted almond pieces in a smooth, dark chocolate bar.', 'House Bakery', '80 g',
   'assets/images/chocolate.webp', 'Cocoa, sugar, almonds', 'Almonds, milk, soy', true, false),
  ('20000000-0000-0000-0000-000000000007', '10000000-0000-0000-0000-000000000007',
   'Lime soda', 3500, 3500, 2600, 10,
   'A chilled, sparkling lime drink to have with your snacks.', 'Bakery Select', '300 ml',
   'assets/images/drinks.webp', 'Carbonated water, sugar, lime flavour', '', true, false),
  ('20000000-0000-0000-0000-000000000008', '10000000-0000-0000-0000-000000000010',
   'Family chai-time box', 28900, 33000, 18000, 4,
   'A pre-packed assortment of khari, cumin cookies and savoury chevdo for evening chai.',
   'House Bakery', '3 packs',
   'assets/images/combos.webp', '', 'Wheat, milk, peanuts', true, true),
  ('20000000-0000-0000-0000-000000000009', '10000000-0000-0000-0000-000000000001',
   'Soft pav buns', 4000, 4500, 2600, 6,
   'Pillowy pav buns for bhaji, vada pav or a swipe of butter.', 'House Bakery', '6 pieces',
   'assets/images/buns.webp', 'Wheat flour, yeast, milk, sugar, salt', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000010', '10000000-0000-0000-0000-000000000004',
   'Black forest pastry', 8500, 9500, 4900, 4,
   'Chocolate sponge and whipped cream finished with a cherry.', 'House Bakery', '1 piece',
   'assets/images/pastry.webp', 'Wheat flour, cream, cocoa, cherry, sugar', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000011', '10000000-0000-0000-0000-000000000008',
   'Cardamom tea rusk', 7500, 8000, 4200, 5,
   'Twice-baked crisp toast with fragrant cardamom.', 'Bakery Select', '250 g',
   'assets/images/toast.webp', 'Wheat flour, milk, sugar, cardamom', 'Wheat, milk', true, false),
  ('20000000-0000-0000-0000-000000000012', '10000000-0000-0000-0000-000000000009',
   'Birthday candle set', 6900, 7900, 3300, 5,
   'Colourful birthday candles to add to a celebration cake.', 'Bakery Select', '12 pieces',
   'assets/images/celebration.webp', '', '', true, false)
on conflict (id) do nothing;

with fixture(suffix, quantity, shelf_days) as (
  values ('000000000001', 32, 3), ('000000000002', 45, 40), ('000000000003', 50, 14),
    ('000000000004', 8, 3), ('000000000005', 17, 21), ('000000000006', 20, 90),
    ('000000000007', 28, 60), ('000000000008', 9, 10), ('000000000009', 24, 2),
    ('000000000010', 7, 2), ('000000000011', 15, 45), ('000000000012', 12, null)
), inserted as (
  insert into public.inventory_batches (id, product_id, quantity, expires_at)
  select ('40000000-0000-0000-0000-' || suffix)::uuid,
    ('20000000-0000-0000-0000-' || suffix)::uuid, quantity,
    date_trunc('day', now(), 'Asia/Kolkata') + make_interval(days => shelf_days)
  from fixture on conflict (id) do nothing
  returning id, product_id, quantity
)
insert into public.inventory_movements (batch_id, product_id, delta, kind, reason)
select id, product_id, quantity, 'adjustment', 'Sample opening stock' from inserted;

insert into public.coupons (code, minimum, amount)
values ('CHAITIME', 25000, 2500) on conflict (code) do nothing;
