-- =====================================================================
--  ממב״א 2026 · עדכון 08.12 · צל״ש לפי מחלקה בהצבעה
--  1. הקלפי מקבלת בחירה נפרדת בצל״ש לכל מחלקה (מפתח commendation:<מחלקה>).
--  2. גיבוי של כל הפתקים לטבלה mmba_ballots_backup_0812 (לפני כל שינוי).
--  3. מי שכבר אישר/ה הצבעה: רק הבחירה הישנה בצל״ש מתאפסת, והפתק נפתח מחדש כדי לבחור בקטגוריות הצל״ש החדשות.
--     כל שאר הבחירות שלהם נשמרות. מצביעים באמצע הצבעה לא משתנים. ההגשות לא משתנות בכלל.
--  להריץ את הקובץ הזה *לפני* העלאת האתר החדש ל-GitHub.
-- =====================================================================

begin;

-- גיבוי (נוצר רק בהרצה הראשונה)
create table if not exists mmba_ballots_backup_0812 as select now() as backed_up_at, b.* from mmba_ballots b;
alter table mmba_ballots_backup_0812 enable row level security;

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

-- מי שאישר/ה לפני העדכון: מוחקים רק את בחירת הצל״ש הישנה ופותחים את הפתק (הרצה חוזרת לא נוגעת בהצבעות חדשות)
update mmba_ballots set picks = picks - 'commendation', confirmed = false, confirmed_at = null, ts = mmba_now()
 where confirmed
   and confirmed_at <= (select (extract(epoch from max(backed_up_at)) * 1000)::bigint from mmba_ballots_backup_0812);

commit;

-- מי כבר אישר/ה הצבעה לפני העדכון: הפתק שלהם נפתח מחדש, וצריך להיכנס שוב ולבחור בצל״ש של כל מחלקה ולאשר
select v.name as שם, v.username as משתמש, v.dept as מחלקה,
       to_char(to_timestamp(b.confirmed_at/1000.0) at time zone 'Asia/Jerusalem','DD.MM HH24:MI') as אישר_ב,
       (b.picks ? 'commendation') as בחר_בצלש
from mmba_ballots_backup_0812 b join mmba_voters v on v.id = b.voter_id
where b.confirmed order by b.confirmed_at;
