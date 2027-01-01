-- Supersede the original profile-pin migration on databases where it already ran.
-- The app and all other social migrations use public.posts (Chirp is UI terminology).
-- Also maintain profiles.posts_count atomically instead of relying on client RPCs.

BEGIN;

-- If an earlier installation created a legacy public.chirps table, remove its
-- old trigger before replacing the shared function with the posts-backed one.
-- Do not drop or rename that table: its ownership/data history is unknown.
DO $migration$
DECLARE
  v_relkind "char";
BEGIN
  SELECT c.relkind INTO v_relkind
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'chirps';

  IF v_relkind IN ('r', 'p') THEN
    EXECUTE 'DROP TRIGGER IF EXISTS enforce_profile_chirp_pin_limit ON public.chirps';
  END IF;
END
$migration$;

alter table public.posts
  add column if not exists pinned_at timestamptz;

create index if not exists posts_profile_pinned_idx
  on public.posts (user_id, pinned_at desc)
  where pinned_at is not null;

create or replace function public.enforce_profile_chirp_pin_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_pinned_count integer;
begin
  if tg_op = 'INSERT' and new.pinned_at is null then
    return new;
  end if;
  if auth.uid() is null or auth.uid() is distinct from new.user_id then
    raise exception 'Only the chirp owner can pin it';
  end if;
  if new.pinned_at is null then
    return new;
  end if;

  perform 1 from public.profiles where id = new.user_id for update;
  select count(*) into v_pinned_count
  from public.posts
  where user_id = new.user_id
    and pinned_at is not null
    and id <> new.id;

  if v_pinned_count >= 3 then
    raise exception 'You can pin up to three chirps on your profile';
  end if;
  return new;
end;
$$;

drop trigger if exists enforce_profile_chirp_pin_limit on public.posts;
create trigger enforce_profile_chirp_pin_limit
  before insert or update of pinned_at on public.posts
  for each row execute function public.enforce_profile_chirp_pin_limit();
revoke all on function public.enforce_profile_chirp_pin_limit() from public;
grant execute on function public.enforce_profile_chirp_pin_limit() to authenticated, service_role;

create or replace function public.set_profile_chirp_pin(
  p_chirp_id uuid,
  p_is_pinned boolean
)
returns timestamptz
language plpgsql
security definer
set search_path = public
as $$
declare
  v_owner_id uuid;
  v_pinned_at timestamptz;
  v_pinned_count integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  -- Serialize pin changes per account so concurrent requests cannot exceed the cap.
  perform 1 from public.profiles where id = auth.uid() for update;

  select user_id into v_owner_id
  from public.posts
  where id = p_chirp_id;

  if v_owner_id is distinct from auth.uid() then
    raise exception 'You can only pin your own chirps';
  end if;

  if p_is_pinned then
    select count(*) into v_pinned_count
    from public.posts
    where user_id = auth.uid()
      and pinned_at is not null
      and id <> p_chirp_id;

    if v_pinned_count >= 3 then
      raise exception 'You can pin up to three chirps on your profile';
    end if;
    v_pinned_at := now();
  else
    v_pinned_at := null;
  end if;

  update public.posts
  set pinned_at = v_pinned_at
  where id = p_chirp_id and user_id = auth.uid();

  return v_pinned_at;
end;
$$;

revoke all on function public.set_profile_chirp_pin(uuid, boolean) from public;
grant execute on function public.set_profile_chirp_pin(uuid, boolean) to authenticated;


-- ---------------------------------------------------------------------------
-- Maintain stored profile post counts atomically.
-- ---------------------------------------------------------------------------
LOCK TABLE public.posts IN SHARE ROW EXCLUSIVE MODE;

UPDATE public.profiles AS profile
SET posts_count = counts.posts_count
FROM (
  SELECT owner.id, count(post.id)::integer AS posts_count
  FROM public.profiles owner
  LEFT JOIN public.posts post ON post.user_id = owner.id
  GROUP BY owner.id
) counts
WHERE profile.id = counts.id;

CREATE OR REPLACE FUNCTION public.sync_profile_posts_count()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    UPDATE public.profiles
    SET posts_count = GREATEST(COALESCE(posts_count, 0) + 1, 0),
        updated_at = now()
    WHERE id = NEW.user_id;
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    UPDATE public.profiles
    SET posts_count = GREATEST(COALESCE(posts_count, 0) - 1, 0),
        updated_at = now()
    WHERE id = OLD.user_id;
    RETURN OLD;
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_profile_posts_count() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.sync_profile_posts_count() TO authenticated, service_role;
DROP TRIGGER IF EXISTS posts_count_sync ON public.posts;
CREATE TRIGGER posts_count_sync
  AFTER INSERT OR DELETE ON public.posts
  FOR EACH ROW EXECUTE FUNCTION public.sync_profile_posts_count();

COMMIT;
