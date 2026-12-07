ALTER POLICY "Avatars are publicly viewable" ON storage.objects
TO authenticated
USING (bucket_id = 'avatars' AND (
  (SELECT auth.uid())::text = (storage.foldername(name))[1]
  OR public.is_active_staff((SELECT auth.uid()))
));

ALTER POLICY "Public can view checkin photos" ON storage.objects
TO authenticated
USING (bucket_id = 'checkin-photos' AND (
  (SELECT auth.uid())::text = (storage.foldername(name))[1]
  OR public.is_active_staff((SELECT auth.uid()))
));

ALTER POLICY "Public read engagement proofs" ON storage.objects
TO authenticated
USING (bucket_id = 'engagement-proofs' AND (
  (SELECT auth.uid())::text = (storage.foldername(name))[1]
  OR public.is_active_staff((SELECT auth.uid()))
));

DO $test$
DECLARE
  original_role text := current_user;
  original_claims text := current_setting('request.jwt.claims', true);
  original_sub text := current_setting('request.jwt.claim.sub', true);
  staff_id uuid;
  owner_uid uuid;
  stranger_id uuid := gen_random_uuid();
  bucket text;
  total_files bigint;
  own_files bigint;
  visible_files bigint;
BEGIN
  SELECT ur.user_id INTO staff_id
  FROM public.user_roles ur JOIN public.user_profiles up USING (user_id)
  WHERE up.status = 'active'
    AND ur.role IN ('super_admin', 'admin', 'church_admin', 'finance_manager')
  LIMIT 1;
  IF staff_id IS NULL THEN
    RAISE EXCEPTION 'Storage access tests require existing active staff';
  END IF;
  IF EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = stranger_id)
    OR EXISTS (SELECT 1 FROM storage.objects
      WHERE (storage.foldername(name))[1] = stranger_id::text) THEN
    RAISE EXCEPTION 'Stranger fixture must not own any files or roles';
  END IF;

  FOREACH bucket IN ARRAY ARRAY['avatars', 'checkin-photos', 'engagement-proofs']
  LOOP
    SELECT count(*) INTO total_files FROM storage.objects WHERE bucket_id = bucket;
    SELECT (storage.foldername(name))[1]::uuid INTO owner_uid
    FROM storage.objects
    WHERE bucket_id = bucket
      AND NOT public.is_active_staff((storage.foldername(name))[1]::uuid)
    LIMIT 1;
    IF owner_uid IS NULL THEN
      RAISE EXCEPTION 'Storage access tests require a non-staff owner in %', bucket;
    END IF;
    SELECT count(*) INTO own_files FROM storage.objects
    WHERE bucket_id = bucket AND (storage.foldername(name))[1] = owner_uid::text;

    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claims', '{"role":"anon"}', true);
    EXECUTE 'SET LOCAL ROLE anon';
    SELECT count(*) INTO visible_files FROM storage.objects WHERE bucket_id = bucket;
    EXECUTE format('SET LOCAL ROLE %I', original_role);
    IF visible_files <> 0 THEN
      RAISE EXCEPTION 'Anonymous visitors must list zero files in %', bucket;
    END IF;

    PERFORM set_config('request.jwt.claim.sub', stranger_id::text, true);
    PERFORM set_config('request.jwt.claims',
      jsonb_build_object('sub', stranger_id, 'role', 'authenticated')::text, true);
    EXECUTE 'SET LOCAL ROLE authenticated';
    SELECT count(*) INTO visible_files FROM storage.objects WHERE bucket_id = bucket;
    EXECUTE format('SET LOCAL ROLE %I', original_role);
    IF visible_files <> 0 THEN
      RAISE EXCEPTION 'Unrelated users must list zero files in %', bucket;
    END IF;

    PERFORM set_config('request.jwt.claim.sub', owner_uid::text, true);
    PERFORM set_config('request.jwt.claims',
      jsonb_build_object('sub', owner_uid, 'role', 'authenticated')::text, true);
    EXECUTE 'SET LOCAL ROLE authenticated';
    SELECT count(*) INTO visible_files FROM storage.objects WHERE bucket_id = bucket;
    EXECUTE format('SET LOCAL ROLE %I', original_role);
    IF own_files = 0 OR visible_files <> own_files THEN
      RAISE EXCEPTION 'Owners must list exactly their own files in %', bucket;
    END IF;

    PERFORM set_config('request.jwt.claim.sub', staff_id::text, true);
    PERFORM set_config('request.jwt.claims',
      jsonb_build_object('sub', staff_id, 'role', 'authenticated')::text, true);
    EXECUTE 'SET LOCAL ROLE authenticated';
    SELECT count(*) INTO visible_files FROM storage.objects WHERE bucket_id = bucket;
    EXECUTE format('SET LOCAL ROLE %I', original_role);
    IF visible_files <> total_files THEN
      RAISE EXCEPTION 'Active staff must retain file access in %', bucket;
    END IF;
  END LOOP;
  PERFORM set_config('request.jwt.claims', coalesce(original_claims, ''), true);
  PERFORM set_config('request.jwt.claim.sub', coalesce(original_sub, ''), true);
END
$test$;