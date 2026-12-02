-- =====================================================================
--  ממב״א 2026 · עדכון 02.12
--  1. "צוות נוי" נקרא עכשיו "צוות שוק ההון" (רק שם המחלקה משתנה בהגשות קיימות).
--  2. מגבלת הצל״ש: צוות אייל וצוות שוק ההון עד 2 הגשות, שאר המחלקות עד 3.
--  3. "מחלקות מטה-כספים-משברים" מצביעות בלבד ולא יכולות להגיש.
--  שום הגשה לא נמחקת, לא זזה ולא משתנה מעבר לשם המחלקה.
--  להדביק ב-SQL Editor ולהריץ (Run). בטוח להריץ יותר מפעם אחת.
-- =====================================================================

begin;

-- ---------- שינוי שם: צוות נוי ← צוות שוק ההון (רק שם המחלקה משתנה) ----------
update mmba_noms set dept = 'צוות שוק ההון' where dept = 'צוות נוי';
update mmba_noms set joint = (select jsonb_agg(case when x = 'צוות נוי' then 'צוות שוק ההון' else x end) from jsonb_array_elements_text(joint) x)
 where joint ? 'צוות נוי';
update mmba_voters set dept = 'צוות שוק ההון' where dept = 'צוות נוי';
update mmba_hof set dept = 'צוות שוק ההון' where dept = 'צוות נוי';

create or replace function mmba_submit(p_code text, p jsonb) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_open boolean; v_id uuid;
  v_cat text := p->>'cat'; v_dept text := p->>'dept';
  v_joint jsonb := coalesce(p->'joint','[]'::jsonb);
  v_start date; v_action date;
begin
  select sub_open into v_open from mmba_settings where id = 1;
  if not v_open then raise exception 'closed'; end if;
  if not mmba_check('submit', p_code) then raise exception 'bad_code'; end if;
  if coalesce(v_cat,'') = '' or coalesce(p->>'title','') = '' or coalesce(v_dept,'') = ''
     or coalesce(p->>'client','') = '' or coalesce(p->>'desc','') = '' or coalesce(p->>'by','') = '' then
    raise exception 'missing';
  end if;
  if length(p->>'desc') > 1250 then raise exception 'too_long'; end if;
  -- מחלקות מטה-כספים-משברים מצביעות בלבד ולא מגישות
  if v_dept = 'מחלקות מטה-כספים-משברים' or v_joint ? 'מחלקות מטה-כספים-משברים' then raise exception 'missing'; end if;
  -- Rising Star: רק מהלך מחצי השנה הראשונה של היועץ/ת במשרד
  if v_cat = 'surprise' then
    if coalesce(p->'extra'->>'consultant','') = '' or coalesce(p->'extra'->>'startDate','') = ''
       or coalesce(p->'extra'->>'actionDate','') = '' then
      raise exception 'missing';
    end if;
    begin
      v_start := (p->'extra'->>'startDate')::date;
      v_action := (p->'extra'->>'actionDate')::date;
    exception when others then raise exception 'missing';
    end;
    if v_action < v_start or v_action > (v_start + interval '6 months')::date then
      raise exception 'not_rising';
    end if;
  end if;
  -- מכסה לכל מחלקה מגישה בכל קטגוריה: 1. בצל״ש 3 (צוות אייל וצוות שוק ההון: 2).
  -- מחלקה שותפה בהגשה משותפת לא נספרת במכסה. המכסה נפתחת מחדש רק כשמנהל מוחק הגשה.
  if (select count(*) from mmba_noms where cat = v_cat and dept = v_dept and deleted_at is null)
     >= (case when v_cat <> 'commendation' then 1
              when v_dept in ('צוות אייל','צוות שוק ההון') then 2 else 3 end) then
    raise exception 'quota';
  end if;
  insert into mmba_noms (ts, cat, title, client, dept, joint, team, descr, link, by_name, imgs, video, extra)
  values (mmba_now(), v_cat, left(p->>'title',120), left(p->>'client',80), v_dept,
          v_joint, left(coalesce(p->>'team',''),80), left(p->>'desc',1250),
          left(coalesce(p->>'link',''),500), left(p->>'by',60),
          (select coalesce(jsonb_agg(x), '[]'::jsonb) from (select x from jsonb_array_elements(coalesce(p->'imgs','[]'::jsonb)) x limit 5) t),
          left(coalesce(p->>'video',''),500),
          case when v_cat = 'surprise' then jsonb_build_object(
            'consultant', left(p->'extra'->>'consultant',60),
            'startDate', v_start::text, 'actionDate', v_action::text) else '{}'::jsonb end)
  returning id into v_id;
  return v_id;
end $$;

commit;

-- בדיקה: מציג כמה הגשות יש לכל מחלקה אחרי העדכון
select dept as "מחלקה", count(*) as "הגשות" from mmba_noms group by dept order by 2 desc;
