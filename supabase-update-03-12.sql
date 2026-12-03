-- =====================================================================
--  ממב״א 2026 · עדכון 03.12
--  1. עריכת מועמדויות ע״י המנהל (טקסטים וקטגוריה). כל עריכה שומרת את הנוסח הקודם.
--  2. שם המגיש/ה כבר לא נגיש בקריאה הציבורית. רק אזור הניהול רואה אותו.
--  לא נמחקת שום הגשה, לא משתנה שום שדה בהגשות קיימות, ולא משתנות הצבעות.
--  חשוב: להריץ רק אחרי שהאתר החדש עלה ל-GitHub (אזור הניהול ← סקירה מציג "גרסת האתר: 03.12.2026").
--  להדביק ב-SQL Editor ולהריץ (Run). בטוח להריץ יותר מפעם אחת.
-- =====================================================================

begin;

-- עמודה חדשה ריקה להיסטוריית עריכות (לא נוגעת בנתונים קיימים)
alter table mmba_noms add column if not exists edits jsonb not null default '[]'::jsonb;

-- עריכת מועמדות ע״י המנהל: טקסטים וקטגוריה בלבד.
-- התמונות, הסרטון, המחלקה, הסטטוס ושם המגיש/ה לא משתנים. הנוסח הקודם נשמר ב-edits.
create or replace function mmba_admin_edit_nom(p_admin text, p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare
  n mmba_noms;
  v_cat text := p->>'cat';
  v_extra jsonb;
  v_start date; v_action date;
begin
  perform mmba_require_admin(p_admin);
  select * into n from mmba_noms where id = p_id for update;
  if not found then raise exception 'missing'; end if;
  if v_cat is null or v_cat not in ('golden','creative','diamond','strategic','social','film','swag','smart','combi','collab','probono','surprise','commendation')
     or coalesce(trim(p->>'title'),'') = '' or coalesce(trim(p->>'client'),'') = '' or coalesce(trim(p->>'desc'),'') = '' then
    raise exception 'missing';
  end if;
  if length(p->>'desc') > 1250 then raise exception 'too_long'; end if;
  v_extra := n.extra;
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
    v_extra := coalesce(n.extra,'{}'::jsonb) || jsonb_build_object(
      'consultant', left(p->'extra'->>'consultant',60), 'startDate', v_start::text, 'actionDate', v_action::text);
  end if;
  update mmba_noms set
    edits  = coalesce(n.edits,'[]'::jsonb) || jsonb_build_array(jsonb_build_object(
               'ts', mmba_now(), 'cat', n.cat, 'title', n.title, 'client', n.client, 'team', n.team,
               'desc', n.descr, 'link', n.link, 'extra', n.extra)),
    cat    = v_cat,
    title  = left(trim(p->>'title'),120),
    client = left(trim(p->>'client'),80),
    team   = left(trim(coalesce(p->>'team','')),80),
    descr  = left(trim(p->>'desc'),1250),
    link   = left(trim(coalesce(p->>'link','')),500),
    extra  = v_extra
  where id = p_id;
  -- אם הקטגוריה השתנתה: בחירה במהלך הזה בקטגוריה הקודמת מתבטלת (אחרת הקול נספר בקטגוריה הלא נכונה)
  if v_cat <> n.cat then
    update mmba_ballots set picks = picks - n.cat where picks->>n.cat = p_id::text;
  end if;
end $$;

revoke all on function mmba_admin_edit_nom(text,uuid,jsonb) from public;
grant execute on function mmba_admin_edit_nom(text,uuid,jsonb) to anon, authenticated;

-- קריאה ציבורית של מועמדויות מאושרות: בלי שם המגיש/ה ובלי היסטוריית העריכות
revoke select on mmba_noms from anon, authenticated;
grant select (id, ts, cat, title, client, dept, joint, team, descr, link, status, imgs, video, extra, deleted_at)
  on mmba_noms to anon, authenticated;

commit;

-- בדיקה: מספר ההגשות לפי קטגוריה (אמור להיות זהה למה שהיה לפני ההרצה)
select cat, count(*) as הגשות, count(*) filter (where deleted_at is null) as פעילות from mmba_noms group by cat order by cat;
