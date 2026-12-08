-- =====================================================================
--  ממב״א 2026 · עדכון 08.12 (ב) · צל״ש מחלקתי צוותים
--  צוות אייל וצוות שוק ההון מתחרים יחד בקטגוריה אחת בהצבעה.
--  מעדכן רק את פונקציית ההצבעה. לא משנה הגשות, לא משנה פתקים ולא מאפס הצבעות.
--  להריץ *לפני* העלאת האתר החדש ל-GitHub. בטוח להריץ יותר מפעם אחת.
-- =====================================================================

begin;

create or replace function mmba_vote(p_user text, p_pass text, p_picks jsonb, p_confirm boolean default false) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v mmba_voters; v_open boolean; k text; val text; n mmba_noms; clean jsonb := '{}'::jsonb; v_done boolean;
begin
  select vote_open into v_open from mmba_settings where id = 1;
  if not v_open then raise exception 'closed'; end if;
  v := mmba_find_voter(p_user, p_pass);
  select confirmed into v_done from mmba_ballots where voter_id = v.id;
  if coalesce(v_done,false) then raise exception 'locked'; end if;
  for k, val in select * from jsonb_each_text(coalesce(p_picks,'{}'::jsonb)) loop
    n := null;
    select * into n from mmba_noms where id::text = val and status = 'approved' and deleted_at is null
      and (cat = k or (cat = 'commendation' and (k = 'commendation:' || dept
           or (k = 'commendation:צוותים' and dept in ('צוות אייל','צוות שוק ההון')))));
    if n.id is null then continue; end if;
    -- אי אפשר להצביע למועמדות של המחלקה שלך, בשום קטגוריה
    if n.dept = v.dept or n.joint ? v.dept then continue; end if;
    clean := clean || jsonb_build_object(k, val);
  end loop;
  insert into mmba_ballots (voter_id, picks, ts, started_at, confirmed, confirmed_at)
  values (v.id, clean, mmba_now(), mmba_now(), coalesce(p_confirm,false), case when p_confirm then mmba_now() end)
  on conflict (voter_id) do update set picks = excluded.picks, ts = excluded.ts,
     started_at = coalesce(mmba_ballots.started_at, excluded.started_at),
     confirmed = excluded.confirmed, confirmed_at = excluded.confirmed_at;
end $$;
grant execute on function mmba_vote(text,text,jsonb,boolean) to anon, authenticated;

commit;
