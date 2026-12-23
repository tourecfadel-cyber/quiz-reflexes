-- Toutes les fonctions sont SECURITY DEFINER : le navigateur n'a aucun accès direct aux tables.

create or replace function public._calculer(p_session uuid, p_statut text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  update sessions s set statut = p_statut, fin = now(),
    score = (select count(*) from reponses r where r.session_id = s.id and r.correct),
    erreurs_critiques = (
      select count(*) from jsonb_array_elements(s.ordre) with ordinality o(e, n)
      join questions q on q.id = o.e->>'q'
      left join reponses r on r.session_id = s.id and r.idx = o.n - 1
      where q.critique and coalesce(r.correct, false) = false)
  where s.id = p_session and s.statut = 'en_cours';
  update sessions set niveau = case
      when statut = 'cloture' then 'À renforcer'
      when erreurs_critiques = 0 and score >= nb - 1 then 'Maîtrise'
      when erreurs_critiques = 0 and score >= nb - 2 then 'Acquis'
      else 'À renforcer' end
  where id = p_session and niveau is null and statut in ('termine','cloture');
end $$;

create or replace function public._questions(p_ordre jsonb) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_agg(jsonb_build_object('e', q.enonce, 'o',
      (select jsonb_agg(q.opts[x.v::int + 1] order by x.n) from jsonb_array_elements_text(o.e->'p') with ordinality x(v, n)))
    order by o.n)
  from jsonb_array_elements(p_ordre) with ordinality o(e, n) join questions q on q.id = o.e->>'q'
$$;

create or replace function public.quiz_start(p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare a agents; r reglages; s sessions; v_ordre jsonb;
begin
  select * into a from agents where code = upper(regexp_replace(coalesce(p_code,''), '\s', '', 'g')) and actif;
  if not found then perform pg_sleep(0.5); return jsonb_build_object('ok', false, 'erreur', 'code_inconnu'); end if;
  select * into r from reglages where id = 1;
  if not a.demo then
    select * into s from sessions where agent_id = a.id and campagne = r.campagne and not demo and statut <> 'annule';
    if found and s.statut <> 'en_cours' then
      return jsonb_build_object('ok', false, 'erreur', 'deja_fait', 'nom', a.nom, 'score', s.score, 'nb', s.nb,
                                'niveau', s.niveau, 'statut', s.statut, 'campagne', s.campagne);
    end if;
  end if;
  if s.id is null then
    select jsonb_agg(jsonb_build_object('q', t.question_id, 'p', t.p) order by t.rnd) into v_ordre from (
      select v.question_id, random() as rnd,
             (select jsonb_agg(i order by random()) from generate_series(0, 3) i where v.ordre is not null) as p
      from variantes v where v.variante = r.variante_active and (not v.boutique_seulement or a.site = 'Boutique')) t;
    if v_ordre is null then return jsonb_build_object('ok', false, 'erreur', 'pas_de_quiz'); end if;
    insert into sessions (agent_id, campagne, variante, ordre, nb, demo)
    values (a.id, r.campagne, r.variante_active, v_ordre, jsonb_array_length(v_ordre), a.demo) returning * into s;
  else
    update sessions set reprises = reprises + 1 where id = s.id returning * into s;
    insert into evenements (session_id, type) values (s.id, 'reprise');
  end if;
  return jsonb_build_object('ok', true, 'session', s.id, 'nom', a.nom, 'site', a.site, 'demo', a.demo,
    'campagne', s.campagne, 'secondes', r.secondes_par_question, 'sorties_max', r.sorties_max, 'sorties', s.sorties,
    'questions', _questions(s.ordre),
    'repondues', coalesce((select jsonb_agg(idx order by idx) from reponses where session_id = s.id), '[]'::jsonb));
end $$;

create or replace function public.quiz_answer(p_session uuid, p_idx int, p_pos int, p_ms int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare s sessions; r reglages; e jsonb; q questions; v_rep reponses; v_bonne_pos int;
begin
  select * into s from sessions where id = p_session;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'session_inconnue'); end if;
  if p_idx is null or p_idx < 0 or p_idx >= s.nb or p_pos is null or p_pos < -1 or p_pos > 3 then
    return jsonb_build_object('ok', false, 'erreur', 'invalide');
  end if;
  select * into r from reglages where id = 1;
  e := s.ordre->p_idx;
  select * into q from questions where id = e->>'q';
  if s.statut = 'en_cours' then
    insert into reponses (session_id, idx, question_id, position, correct, hors_delai, duree_ms)
    values (s.id, p_idx, q.id, p_pos, p_pos >= 0 and (e->'p'->>p_pos)::int = q.bonne, p_pos = -1,
            least(greatest(coalesce(p_ms, 0), 0), 600000))
    on conflict (session_id, idx) do nothing;
  end if;
  select * into v_rep from reponses where session_id = s.id and idx = p_idx;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'cloture'); end if;
  select x.n - 1 into v_bonne_pos from jsonb_array_elements_text(e->'p') with ordinality x(v, n) where x.v::int = q.bonne;
  return jsonb_build_object('ok', true, 'correct', v_rep.correct, 'choisi', v_rep.position,
                            'bonne_pos', v_bonne_pos, 'pourquoi', q.pourquoi);
end $$;

create or replace function public.quiz_exit(p_session uuid, p_type text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare s sessions; r reglages;
begin
  select * into s from sessions where id = p_session for update;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'session_inconnue'); end if;
  select * into r from reglages where id = 1;
  if s.statut = 'en_cours' then
    insert into evenements (session_id, type) values (s.id, case when p_type = 'cloture_locale' then 'cloture_locale' else 'sortie' end);
    update sessions set sorties = sorties + 1 where id = s.id returning * into s;
    if s.sorties >= r.sorties_max or p_type = 'cloture_locale' then
      perform _calculer(s.id, 'cloture');
      select * into s from sessions where id = s.id;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'statut', s.statut, 'sorties', s.sorties, 'sorties_max', r.sorties_max);
end $$;

create or replace function public.quiz_finish(p_session uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare s sessions; v_manquantes jsonb;
begin
  select * into s from sessions where id = p_session for update;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'session_inconnue'); end if;
  if s.statut = 'en_cours' then
    select jsonb_agg(g) into v_manquantes from generate_series(0, s.nb - 1) g
      where not exists (select 1 from reponses where session_id = s.id and idx = g);
    if v_manquantes is not null then
      return jsonb_build_object('ok', false, 'erreur', 'incomplet', 'manquantes', v_manquantes);
    end if;
    perform _calculer(s.id, 'termine');
    select * into s from sessions where id = s.id;
  end if;
  return jsonb_build_object('ok', true, 'statut', s.statut, 'score', s.score, 'nb', s.nb, 'niveau', s.niveau,
    'erreurs_critiques', s.erreurs_critiques, 'sorties', s.sorties,
    'revue', (select jsonb_agg(jsonb_build_object(
        'e', q.enonce, 'ok', coalesce(r.correct, false), 'critique', q.critique, 'theme', q.theme,
        'bonne', q.opts[q.bonne + 1], 'pourquoi', q.pourquoi,
        'choisi', case when r.position >= 0 then q.opts[(o.e->'p'->>r.position)::int + 1] end) order by o.n)
      from jsonb_array_elements(s.ordre) with ordinality o(e, n)
      join questions q on q.id = o.e->>'q'
      left join reponses r on r.session_id = s.id and r.idx = o.n - 1));
end $$;

-- ---------- Espace responsable ----------
create or replace function public._admin_ok(p_code text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare r reglages;
begin
  select * into r from reglages where id = 1 for update;
  if r.admin_hash is null or coalesce(p_code, '') = '' then return false; end if;
  if r.admin_bloque_jusqua is not null and r.admin_bloque_jusqua > now() then return false; end if;
  if crypt(p_code, r.admin_hash) = r.admin_hash then
    if r.admin_echecs > 0 then update reglages set admin_echecs = 0, admin_bloque_jusqua = null where id = 1; end if;
    return true;
  end if;
  update reglages set admin_echecs = case when admin_echecs + 1 >= 5 then 0 else admin_echecs + 1 end,
    admin_bloque_jusqua = case when admin_echecs + 1 >= 5 then now() + interval '10 minutes' else admin_bloque_jusqua end
  where id = 1;
  perform pg_sleep(0.5);
  return false;
end $$;
