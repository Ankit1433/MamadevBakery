\set ON_ERROR_STOP on
begin;

-- Model the Storage service's table access while retaining production policies.
grant usage on schema storage to anon, authenticated;
grant select, insert, update, delete on storage.objects to anon, authenticated;
insert into auth.users (id, email, raw_user_meta_data) values
  ('91000000-0000-0000-0000-000000000011', 'storage-customer@example.invalid', '{"name":"Storage Customer"}'),
  ('91000000-0000-0000-0000-000000000012', 'storage-staff@example.invalid', '{"name":"Storage Staff"}');
insert into public.roles (user_id, role) values ('91000000-0000-0000-0000-000000000012', 'admin');
insert into storage.buckets (id, name) values ('qa-private-bucket', 'qa-private-bucket');

do $$
declare
  configured storage.buckets;
begin
  select * into strict configured from storage.buckets where id = 'product-images';
  if not configured.public or configured.file_size_limit is distinct from (5 * 1024 * 1024)::bigint
    or configured.allowed_mime_types is null
    or not (array['image/jpeg', 'image/png', 'image/webp'] <@ configured.allowed_mime_types
      and configured.allowed_mime_types <@ array['image/jpeg', 'image/png', 'image/webp', 'image/avif']) then
    raise exception 'Unexpected product-image bucket visibility, size or content-type policy';
  end if;
end $$;

set local role anon;
do $$
begin
  begin
    insert into storage.objects (bucket_id, name) values ('product-images', 'catalogue/qa-guest.jpg');
    raise exception 'Guests unexpectedly write to the product-image bucket';
  exception when insufficient_privilege then null;
  end;
end $$;

set local role authenticated;
set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000011';
do $$
begin
  begin
    insert into storage.objects (bucket_id, name) values ('product-images', 'catalogue/qa-customer.jpg');
    raise exception 'Customers unexpectedly write to the product-image bucket';
  exception when insufficient_privilege then null;
  end;
end $$;

set local request.jwt.claim.sub = '91000000-0000-0000-0000-000000000012';
do $$
declare
  object_id uuid;
begin
  insert into storage.objects (bucket_id, name) values ('product-images', 'catalogue/qa-staff.jpg') returning id into object_id;
  begin
    update storage.objects set bucket_id = 'qa-private-bucket' where id = object_id;
    raise exception 'Staff image permission unexpectedly applies outside the product-image bucket';
  exception when insufficient_privilege then null;
  end;
  delete from storage.objects where id = object_id;
  if not found then raise exception 'Staff could not remove a product image'; end if;
end $$;

rollback;
