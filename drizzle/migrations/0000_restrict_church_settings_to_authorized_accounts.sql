ALTER POLICY "Authenticated users can read church settings"
ON public.church_settings
TO authenticated
USING (
  public.is_active_staff((SELECT auth.uid()))
  OR EXISTS (
    SELECT 1 FROM public.members m
    WHERE m.user_id = (SELECT auth.uid())
      AND m.status = 'active'
      AND NOT m.archived
  )
);

DO $test$
DECLARE
  original_role text := current_user;
  original_claims text := current_setting('request.jwt.claims', true);
  original_sub text := current_setting('request.jwt.claim.sub', true);
  staff_id uuid;
  member_id uuid;
  stranger_id uuid := gen_random_uuid();
  total_rows bigint;
  visible_rows bigint;
  caller uuid;
BEGIN
  SELECT count(*) INTO total_rows FROM public.church_settings;
  IF total_rows = 0 THEN
    RAISE EXCEPTION 'Access tests require an existing church settings record';
  END IF;
  SELECT ur.user_id INTO staff_id
  FROM public.user_roles ur JOIN public.user_profiles up USING (user_id)
  WHERE up.status = 'active'
    AND ur.role IN ('super_admin', 'admin', 'church_admin', 'finance_manager')
  LIMIT 1;
  SELECT m.user_id INTO member_id FROM public.members m
  WHERE m.user_id IS NOT NULL AND m.status = 'active' AND NOT m.archived
    AND NOT public.is_active_staff(m.user_id)
  LIMIT 1;
  IF staff_id IS NULL OR member_id IS NULL THEN
    RAISE EXCEPTION 'Access tests require existing active staff and member accounts';
  END IF;
  IF EXISTS (SELECT 1 FROM public.members WHERE user_id = stranger_id)
    OR EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = stranger_id) THEN
    RAISE EXCEPTION 'Unlinked account fixture must not belong to the church';
  END IF;

  FOREACH caller IN ARRAY ARRAY[NULL::uuid, stranger_id, staff_id, member_id]
  LOOP
    PERFORM set_config('request.jwt.claim.sub', coalesce(caller::text, ''), true);
    PERFORM set_config('request.jwt.claims',
      jsonb_build_object('sub', caller, 'role', 'authenticated')::text, true);
    EXECUTE 'SET LOCAL ROLE authenticated';
    SELECT count(*) INTO visible_rows FROM public.church_settings;
    EXECUTE format('SET LOCAL ROLE %I', original_role);
    IF caller IS NULL OR caller = stranger_id THEN
      IF visible_rows <> 0 THEN
        RAISE EXCEPTION 'Unaffiliated accounts must see zero church settings rows';
      END IF;
    ELSIF visible_rows <> total_rows THEN
      RAISE EXCEPTION 'Authorized staff and active members must retain settings access';
    END IF;
  END LOOP;
  PERFORM set_config('request.jwt.claims', coalesce(original_claims, ''), true);
  PERFORM set_config('request.jwt.claim.sub', coalesce(original_sub, ''), true);
END
$test$;