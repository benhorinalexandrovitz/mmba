-- =====================================================================
--  ממב״א 2026 · הקמת מסד הנתונים ב-Supabase
--  להדביק את כל הקובץ ב-SQL Editor ולהריץ פעם אחת (Run).
--  אבטחה: אף טבלה רגישה לא נגישה ישירות מהאתר. כל כתיבה עוברת דרך
--  פונקציות בשרת שבודקות סיסמה. סיסמאות נשמרות מוצפנות (bcrypt).
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- סיסמאות כלליות (קוד הגשה + סיסמת ניהול) ----------
create table if not exists mmba_secrets (name text primary key, hash text not null);
insert into mmba_secrets (name, hash) values
  ('submit', extensions.crypt('102030',     extensions.gen_salt('bf'))),
  ('admin',  extensions.crypt('1020304050', extensions.gen_salt('bf')))
on conflict (name) do nothing;

-- ---------- טבלאות ----------
create table if not exists mmba_settings (
  id int primary key default 1 check (id = 1),
  sub_open boolean not null default true,
  vote_open boolean not null default true
);
insert into mmba_settings (id) values (1) on conflict do nothing;

create table if not exists mmba_content (
  id int primary key default 1 check (id = 1),
  texts jsonb not null default '{}'::jsonb,
  ts bigint not null default 0
);
insert into mmba_content (id) values (1) on conflict do nothing;

create table if not exists mmba_history (
  id uuid primary key default gen_random_uuid(),
  texts jsonb not null default '{}'::jsonb,
  ts bigint not null,
  label text
);

create table if not exists mmba_noms (
  id uuid primary key default gen_random_uuid(),
  ts bigint not null,
  cat text not null,
  title text not null,
  client text not null,
  dept text not null,
  joint jsonb not null default '[]'::jsonb,
  team text not null default '',
  descr text not null,
  link text not null default '',
  by_name text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  imgs jsonb not null default '[]'::jsonb
);

create table if not exists mmba_voters (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  username text not null unique,
  hash text not null,
  dept text not null,
  role text not null default 'emp' check (role in ('emp','ceo'))
);

create table if not exists mmba_ballots (
  voter_id uuid primary key references mmba_voters(id) on delete cascade,
  picks jsonb not null default '{}'::jsonb,
  ts bigint not null
);

create table if not exists mmba_hof (
  id uuid primary key default gen_random_uuid(),
  year int not null,
  cat text not null,
  dept text not null,
  title text not null,
  imgs jsonb not null default '[]'::jsonb,
  ord bigint not null default 0
);

-- ---------- עדכונים לטבלאות קיימות (בטוח להריץ שוב) ----------
alter table mmba_noms    add column if not exists video text not null default '';
alter table mmba_noms    add column if not exists extra jsonb not null default '{}'::jsonb;
alter table mmba_ballots add column if not exists started_at bigint;
alter table mmba_ballots add column if not exists confirmed boolean not null default false;
alter table mmba_ballots add column if not exists confirmed_at bigint;
alter table mmba_noms    add column if not exists deleted_at bigint;
alter table mmba_settings add column if not exists log_url text not null default '';
alter table mmba_settings add column if not exists log_token text not null default '';

-- ---------- שינוי שם: צוות נוי ← צוות שוק ההון (רק שם המחלקה משתנה) ----------
update mmba_noms set dept = 'צוות שוק ההון' where dept = 'צוות נוי';
update mmba_noms set joint = (select jsonb_agg(case when x = 'צוות נוי' then 'צוות שוק ההון' else x end) from jsonb_array_elements_text(joint) x)
 where joint ? 'צוות נוי';
update mmba_voters set dept = 'צוות שוק ההון' where dept = 'צוות נוי';
update mmba_hof set dept = 'צוות שוק ההון' where dept = 'צוות נוי';

-- ---------- הרשאות: רק קריאה ציבורית למה שמוצג באתר ----------
alter table mmba_secrets  enable row level security;
alter table mmba_settings enable row level security;
alter table mmba_content  enable row level security;
alter table mmba_history  enable row level security;
alter table mmba_noms     enable row level security;
alter table mmba_voters   enable row level security;
alter table mmba_ballots  enable row level security;
alter table mmba_hof      enable row level security;

drop policy if exists mmba_read_settings on mmba_settings;
create policy mmba_read_settings on mmba_settings for select to anon, authenticated using (true);
drop policy if exists mmba_read_content on mmba_content;
create policy mmba_read_content on mmba_content for select to anon, authenticated using (true);
drop policy if exists mmba_read_hof on mmba_hof;
create policy mmba_read_hof on mmba_hof for select to anon, authenticated using (true);
drop policy if exists mmba_read_noms on mmba_noms;
create policy mmba_read_noms on mmba_noms for select to anon, authenticated using (status = 'approved' and deleted_at is null);
-- mmba_secrets / mmba_voters / mmba_ballots / mmba_history: אין גישה ישירה בכלל.

-- ---------- פונקציות פנימיות ----------
create or replace function mmba_check(p_name text, p_pass text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select hash = extensions.crypt(coalesce(p_pass,''), hash) from mmba_secrets where name = p_name), false);
$$;

create or replace function mmba_require_admin(p_admin text) returns void
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not mmba_check('admin', p_admin) then raise exception 'bad_admin'; end if;
end $$;

create or replace function mmba_now() returns bigint language sql stable as $$
  select (extract(epoch from clock_timestamp()) * 1000)::bigint;
$$;

create or replace function mmba_find_voter(p_user text, p_pass text) returns mmba_voters
language plpgsql stable security definer set search_path = public, extensions as $$
declare v mmba_voters;
begin
  select * into v from mmba_voters
   where lower(username) = lower(trim(p_user)) or name = trim(p_user)
   limit 1;
  if v.id is null or v.hash <> extensions.crypt(coalesce(p_pass,''), v.hash) then
    raise exception 'bad_login';
  end if;
  return v;
end $$;

-- ---------- פונקציות ציבוריות (הגשה והצבעה) ----------
create or replace function mmba_check_code(p_code text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select mmba_check('submit', p_code);
$$;

create or replace function mmba_taken(p_code text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not mmba_check('submit', p_code) then raise exception 'bad_code'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('cat', cat, 'dept', dept, 'joint', joint)) from mmba_noms where deleted_at is null), '[]'::jsonb);
end $$;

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

create or replace function mmba_login(p_user text, p_pass text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v mmba_voters; v_open boolean; bl mmba_ballots;
begin
  select vote_open into v_open from mmba_settings where id = 1;
  if not v_open then raise exception 'closed'; end if;
  v := mmba_find_voter(p_user, p_pass);
  insert into mmba_ballots (voter_id, picks, ts, started_at) values (v.id, '{}'::jsonb, mmba_now(), mmba_now())
  on conflict (voter_id) do update set started_at = coalesce(mmba_ballots.started_at, excluded.started_at);
  select * into bl from mmba_ballots where voter_id = v.id;
  return jsonb_build_object('id', v.id, 'name', v.name, 'dept', v.dept, 'role', v.role,
                            'picks', bl.picks, 'confirmed', bl.confirmed);
end $$;

drop function if exists mmba_vote(text,text,jsonb);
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

-- ---------- פונקציות ניהול (כולן דורשות את סיסמת הניהול) ----------
create or replace function mmba_admin_dump(p_admin text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  return jsonb_build_object(
    'noms',    coalesce((select jsonb_agg(to_jsonb(x) order by x.ts desc) from mmba_noms x), '[]'::jsonb),
    'voters',  coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name,'user',username,'dept',dept,'role',role)) from mmba_voters), '[]'::jsonb),
    'ballots', coalesce((select jsonb_agg(jsonb_build_object('id',voter_id,'picks',picks,'ts',ts,'startedAt',started_at,'confirmed',confirmed,'confirmedAt',confirmed_at)) from mmba_ballots), '[]'::jsonb),
    'history', coalesce((select jsonb_agg(to_jsonb(h) order by h.ts desc) from (select * from mmba_history order by ts desc limit 80) h), '[]'::jsonb)
  );
end $$;

create or replace function mmba_admin_nom_status(p_admin text, p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  update mmba_noms set status = p_status where id = p_id;
end $$;

create or replace function mmba_admin_delete_nom(p_admin text, p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  -- מחיקה רכה: ההגשה עוברת לארכיון "נמחקו" ומשחררת את המכסה
  update mmba_noms set deleted_at = mmba_now() where id = p_id;
  update mmba_ballots b
     set picks = coalesce((select jsonb_object_agg(key, value) from jsonb_each(b.picks) where value <> to_jsonb(p_id::text)), '{}'::jsonb)
   where b.picks::text like '%' || p_id::text || '%';
end $$;

create or replace function mmba_admin_restore_nom(p_admin text, p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  update mmba_noms set deleted_at = null where id = p_id;
end $$;

create or replace function mmba_admin_set_username(p_admin text, p_id uuid, p_user text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u text := lower(trim(p_user));
begin
  perform mmba_require_admin(p_admin);
  if u !~ '^[a-z0-9._-]{3,40}$' then raise exception 'bad_user'; end if;
  update mmba_voters set username = u where id = p_id;
end $$;

create or replace function mmba_admin_set_log(p_admin text, p_url text, p_token text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  if coalesce(p_url,'') <> '' and p_url !~ '^https://script\.google\.com/' then raise exception 'bad_url'; end if;
  update mmba_settings set log_url = coalesce(p_url,''), log_token = left(coalesce(p_token,''),80) where id = 1;
end $$;

create or replace function mmba_admin_add_voter(p_admin text, p_name text, p_user text, p_pass text, p_dept text, p_role text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid;
begin
  perform mmba_require_admin(p_admin);
  if length(coalesce(p_pass,'')) < 4 then raise exception 'weak_pass'; end if;
  if lower(trim(p_user)) !~ '^[a-z0-9._-]{3,40}$' then raise exception 'bad_user'; end if;
  insert into mmba_voters (name, username, hash, dept, role)
  values (trim(p_name), lower(trim(p_user)), extensions.crypt(p_pass, extensions.gen_salt('bf')), p_dept, coalesce(p_role,'emp'))
  returning id into v_id;
  return v_id;
end $$;

create or replace function mmba_admin_set_pass(p_admin text, p_id uuid, p_pass text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  if length(coalesce(p_pass,'')) < 4 then raise exception 'weak_pass'; end if;
  update mmba_voters set hash = extensions.crypt(p_pass, extensions.gen_salt('bf')) where id = p_id;
end $$;

create or replace function mmba_admin_delete_voter(p_admin text, p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  delete from mmba_voters where id = p_id;
end $$;

create or replace function mmba_admin_save_hof(p_admin text, p jsonb) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid := nullif(p->>'id','')::uuid;
begin
  perform mmba_require_admin(p_admin);
  if v_id is null then
    insert into mmba_hof (year, cat, dept, title, imgs, ord)
    values ((p->>'year')::int, p->>'cat', p->>'dept', p->>'title', coalesce(p->'imgs','[]'::jsonb), mmba_now())
    returning id into v_id;
  else
    update mmba_hof set year = (p->>'year')::int, cat = p->>'cat', dept = p->>'dept', title = p->>'title',
                        imgs = coalesce(p->'imgs','[]'::jsonb)
     where id = v_id;
  end if;
  return v_id;
end $$;

create or replace function mmba_admin_delete_hof(p_admin text, p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  delete from mmba_hof where id = p_id;
end $$;

create or replace function mmba_admin_reopen_ballot(p_admin text, p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  update mmba_ballots set confirmed = false, confirmed_at = null where voter_id = p_id;
end $$;

create or replace function mmba_admin_settings(p_admin text, p_sub boolean, p_vote boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  update mmba_settings set sub_open = p_sub, vote_open = p_vote where id = 1;
end $$;

create or replace function mmba_admin_save_content(p_admin text, p_texts jsonb, p_label text) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare v_ts bigint := mmba_now();
begin
  perform mmba_require_admin(p_admin);
  update mmba_content set texts = coalesce(p_texts,'{}'::jsonb), ts = v_ts where id = 1;
  insert into mmba_history (texts, ts, label) values (coalesce(p_texts,'{}'::jsonb), v_ts, p_label);
  return v_ts;
end $$;

create or replace function mmba_admin_reset(p_admin text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform mmba_require_admin(p_admin);
  delete from mmba_noms where true;
  delete from mmba_voters where true;
end $$;

-- ---------- מי רשאי להריץ מה ----------
revoke all on function mmba_check(text,text), mmba_require_admin(text), mmba_find_voter(text,text) from public;
revoke all on function mmba_check(text,text), mmba_require_admin(text), mmba_find_voter(text,text) from anon, authenticated;
grant execute on function
  mmba_check_code(text), mmba_taken(text), mmba_submit(text,jsonb), mmba_login(text,text), mmba_vote(text,text,jsonb,boolean), mmba_admin_reopen_ballot(text,uuid), mmba_admin_restore_nom(text,uuid), mmba_admin_set_username(text,uuid,text), mmba_admin_set_log(text,text,text),
  mmba_admin_dump(text), mmba_admin_nom_status(text,uuid,text), mmba_admin_delete_nom(text,uuid),
  mmba_admin_add_voter(text,text,text,text,text,text), mmba_admin_set_pass(text,uuid,text), mmba_admin_delete_voter(text,uuid),
  mmba_admin_save_hof(text,jsonb), mmba_admin_delete_hof(text,uuid), mmba_admin_settings(text,boolean,boolean),
  mmba_admin_save_content(text,jsonb,text), mmba_admin_reset(text)
to anon, authenticated;

-- ---------- זוכי 2025 ----------
insert into mmba_hof (year, cat, dept, title, ord)
select * from (values
  (2025,'Diamond Kapa','מחלקת צרכנות ומשפיענים','סיקס סנסס — גל גדות במסוק דו־מנועי',0),
  (2025,'Lord of Creativity','מחלקה ציבורית','עמותת אנוש — קמפיין R U OK?',1),
  (2025,'Golden MMBA','מחלקת אסטרטגיה ודיגיטל','אות זיכרון',2),
  (2025,'smART','מחלקת סושיאל ווידאו','כשרות צהר — מתיחת פנים לשפה הגרפית',3),
  (2025,'Social Move','מחלקת אימפקט','איגוד נפגעות תקיפה מינית — זמר מפורסם פגע בך?',4),
  (2025,'SWAG Award','מחלקה עסקית','שטראוס — המהלך שהחזיר לקהילת הצליאק את הביטחון לאכול',5),
  (2025,'Strategic','מחלקה עסקית','שטראוס — השקת קאו פריי',6),
  (2025,'CollaBHA','מחלקה עסקית','מזרחי טפחות × כלכליסט — כנס מדד הצמיחה',7)
) as v(year,cat,dept,title,ord)
where not exists (select 1 from mmba_hof);

-- ---------- זוכי 2024 ----------
insert into mmba_hof (year, cat, dept, title, ord)
select * from (values
  (2024,'Diamond Item','צוות אייל','JFNA',0),
  (2024,'Lord of Creativity','מחלקה עסקית','לובי המיליון',1),
  (2024,'Golden MMBA','צוות נועה','מרכזי סיוע לנפגעות תקיפה מינית',2),
  (2024,'Strategic','מחלקת אסטרטגיה ודיגיטל','מטה המילואימניקים',3),
  (2024,'Iron Swords','מחלקה ציבורית','קול החטופות מול התקשורת העולמית',4),
  (2024,'Social Move','מחלקת סושיאל','טוטו',5)
) as v(year,cat,dept,title,ord)
where not exists (select 1 from mmba_hof where year = 2024);

-- ---------- זוכי 2021 ו־2022 ----------
insert into mmba_hof (year, cat, dept, title, ord)
select v.year, v.cat, v.dept, v.title, v.ord from (values
  (2022,'Golden MMBA','מחלקה ציבורית','תנו לחיות לחיות — פרשת הכלבים בחברון',0),
  (2022,'Lord of Creativity','מחלקת צרכנות ומשפיענים','מגדלי הים התיכון — חתונה בסופר',1),
  (2022,'Social Move','מחלקת סושיאל','רשות העתיקות — מטבעות זהב עתיקים שוברים את הרשת',2),
  (2021,'Golden MMBA','מחלקה ציבורית','ארגון נכי צה״ל — יום ההוקרה לפצועי צה״ל',0),
  (2021,'Diamond Kapa','מחלקה ציבורית','מכון אדלר — כך מתמודדים האסירים שהם אבות עם המרחק',1),
  (2021,'Social Move','מחלקת סושיאל','אבוט — מנכ״ל אבוט שובר את הלינקדאין',2)
) as v(year,cat,dept,title,ord)
where not exists (select 1 from mmba_hof h where h.year = v.year and h.title = v.title);

-- ---------- אחסון תמונות וסרטונים ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mmba-images', 'mmba-images', true, 10485760, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
update storage.buckets
   set file_size_limit = 20971520,
       allowed_mime_types = array['image/jpeg','image/png','image/webp','video/mp4','video/quicktime','video/webm']
 where id = 'mmba-images';

drop policy if exists "mmba upload images" on storage.objects;
create policy "mmba upload images" on storage.objects
  for insert to anon, authenticated with check (bucket_id = 'mmba-images');

-- ---------- עדכון 03.12: עריכת מועמדויות ע״י המנהל + הסתרת שם המגיש/ה מהקריאה הציבורית ----------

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

