-- Source review for the original five multiple-choice FPL/Premier League questions.
begin;

update public.fpl_question_sources
set source_title = case question_id
      when 'f0000000-0000-4000-8000-000000000001' then 'Official Fantasy Premier League rules'
      when 'f0000000-0000-4000-8000-000000000002' then 'Official Fantasy Premier League rules'
      when 'f0000000-0000-4000-8000-000000000003' then 'Official Fantasy Premier League rules'
      when 'f0000000-0000-4000-8000-000000000004' then 'Premier League records'
      when 'f0000000-0000-4000-8000-000000000005' then 'Premier League all-time player statistics'
    end,
    source_url = case question_id
      when 'f0000000-0000-4000-8000-000000000001' then 'https://fantasy.premierleague.com/help/rules'
      when 'f0000000-0000-4000-8000-000000000002' then 'https://fantasy.premierleague.com/help/rules'
      when 'f0000000-0000-4000-8000-000000000003' then 'https://fantasy.premierleague.com/help/rules'
      when 'f0000000-0000-4000-8000-000000000004' then 'https://www.premierleague.com/en/stats/records'
      when 'f0000000-0000-4000-8000-000000000005' then 'https://www.premierleague.com/en/stats/all-time?se=274'
    end,
    source_type = case when question_id in (
      'f0000000-0000-4000-8000-000000000001',
      'f0000000-0000-4000-8000-000000000002',
      'f0000000-0000-4000-8000-000000000003'
    ) then 'official_fpl_rules' else 'official_statistics' end,
    evidence_notes = case question_id
      when 'f0000000-0000-4000-8000-000000000001' then 'The official FPL rules award goalkeepers four points for a clean sheet.'
      when 'f0000000-0000-4000-8000-000000000002' then 'The official FPL rules use a £100.0m initial squad budget.'
      when 'f0000000-0000-4000-8000-000000000003' then 'The official FPL rules limit a squad to three players from any one Premier League club.'
      when 'f0000000-0000-4000-8000-000000000004' then 'Premier League records list Erling Haaland with 36 goals in 2022/23.'
      when 'f0000000-0000-4000-8000-000000000005' then 'The Premier League all-time statistics list Alan Shearer first with 260 goals.'
    end,
    verification_status = 'verified', verified_at = now(), source_date = current_date
where question_id in (
  'f0000000-0000-4000-8000-000000000001',
  'f0000000-0000-4000-8000-000000000002',
  'f0000000-0000-4000-8000-000000000003',
  'f0000000-0000-4000-8000-000000000004',
  'f0000000-0000-4000-8000-000000000005'
);

update public.fpl_questions
set status = 'approved', verified_at = now(), updated_at = now()
where id in (
  'f0000000-0000-4000-8000-000000000001',
  'f0000000-0000-4000-8000-000000000002',
  'f0000000-0000-4000-8000-000000000003',
  'f0000000-0000-4000-8000-000000000004',
  'f0000000-0000-4000-8000-000000000005'
);

insert into public.fpl_admin_audit_logs (admin_id, action, entity_type, entity_id, details)
select null, 'approved', 'question', q.id,
       jsonb_build_object('note', 'Checked against the cited official FPL rules or Premier League records.', 'source_verified', true, 'migration', 'fpl_question_bank_review')
from public.fpl_questions q
where q.id in (
  'f0000000-0000-4000-8000-000000000001',
  'f0000000-0000-4000-8000-000000000002',
  'f0000000-0000-4000-8000-000000000003',
  'f0000000-0000-4000-8000-000000000004',
  'f0000000-0000-4000-8000-000000000005'
)
and not exists (
  select 1 from public.fpl_admin_audit_logs a
  where a.entity_id = q.id and a.details ->> 'migration' = 'fpl_question_bank_review'
);

commit;
