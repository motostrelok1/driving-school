-- Harden signup and student-facing access. Do not rewrite existing user roles.
BEGIN;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.profiles (id, role, full_name, phone, email)
  VALUES (NEW.id, 'student',
          coalesce(NEW.raw_user_meta_data->>'full_name', ''),
          nullif(btrim(coalesce(NEW.raw_user_meta_data->>'phone', '')), ''),
          NEW.email)
  ON CONFLICT (id) DO UPDATE SET
    full_name = EXCLUDED.full_name,
    phone = EXCLUDED.phone,
    email = EXCLUDED.email,
    updated_at = now();
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

-- Public recovery no longer calls this legacy RPC. Disable all client grants.
REVOKE ALL ON FUNCTION public.account_email_exists(text) FROM PUBLIC, anon, authenticated;

-- Self-service profile edits must not change administrator-controlled access.
CREATE OR REPLACE FUNCTION public.protect_profile_access_fields()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_admin(auth.uid())
     AND (NEW.driving_enabled IS DISTINCT FROM OLD.driving_enabled
          OR NEW.group_id IS DISTINCT FROM OLD.group_id) THEN
    RAISE EXCEPTION 'Only administrators can change access or group assignment' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.protect_profile_access_fields() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS trg_protect_profile_access_fields ON public.profiles;
CREATE TRIGGER trg_protect_profile_access_fields
BEFORE UPDATE OF driving_enabled, group_id ON public.profiles
FOR EACH ROW EXECUTE FUNCTION public.protect_profile_access_fields();

-- Assignment changes go through the existing validated, atomic RPCs.
DROP POLICY IF EXISTS "Students can choose own instructor" ON public.instructor_students;
DROP POLICY IF EXISTS "Students can change own instructor" ON public.instructor_students;

-- Only open slots and one's own bookings/schedule are visible to non-admins.
-- The existing admin ALL policy still grants full access.
DROP POLICY IF EXISTS "Authenticated users can read driving slots" ON public.driving_slots;
CREATE POLICY "Authenticated users can read available and own driving slots"
  ON public.driving_slots FOR SELECT TO authenticated
  USING ((status = 'open' AND student_id IS NULL AND start_at > now())
         OR student_id = auth.uid() OR instructor_id = auth.uid());

DROP POLICY IF EXISTS "Students can book open driving slots" ON public.driving_slots;
CREATE POLICY "Students can book open driving slots"
  ON public.driving_slots FOR UPDATE TO authenticated
  USING (status = 'open' AND student_id IS NULL AND start_at > now())
  WITH CHECK (auth.uid() = student_id AND status = 'booked');

-- RLS alone cannot compare OLD and NEW values. Keep the existing UI update
-- and 0036 cancellation RPC, but restrict student changes to the two fields.
CREATE OR REPLACE FUNCTION public.protect_student_driving_slot_update()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE actor uuid := auth.uid();
BEGIN
  -- Database maintenance/service operations are not client student updates.
  IF actor IS NULL OR public.is_admin(actor) THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = actor AND role = 'student') THEN
    RAISE EXCEPTION 'Student or administrator required' USING ERRCODE = '42501';
  END IF;

  IF (to_jsonb(NEW) - ARRAY['status','student_id','updated_at'])
       IS DISTINCT FROM (to_jsonb(OLD) - ARRAY['status','student_id','updated_at']) THEN
    RAISE EXCEPTION 'Only booking status and student may change' USING ERRCODE = '42501';
  END IF;

  IF OLD.status = 'open' AND OLD.student_id IS NULL
     AND OLD.start_at > now() AND NEW.status = 'booked' AND NEW.student_id = actor THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = actor AND role = 'student' AND driving_enabled)
       OR NOT EXISTS (SELECT 1 FROM public.instructor_students
                      WHERE student_id = actor AND instructor_id = OLD.instructor_id) THEN
      RAISE EXCEPTION 'Driving access or instructor assignment required' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status = 'booked' AND OLD.student_id = actor
     AND OLD.start_at > now() + interval '24 hours'
     AND NEW.status = 'open' AND NEW.student_id IS NULL THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'Invalid student booking transition' USING ERRCODE = '42501';
END;
$$;
REVOKE ALL ON FUNCTION public.protect_student_driving_slot_update() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS trg_protect_student_driving_slot_update ON public.driving_slots;
CREATE TRIGGER trg_protect_student_driving_slot_update
BEFORE UPDATE ON public.driving_slots
FOR EACH ROW EXECUTE FUNCTION public.protect_student_driving_slot_update();

COMMIT;
