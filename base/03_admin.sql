create or replace function public.admin_etat() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object('configure', admin_hash is not null) from reglages where id = 1
$$;

create or replace function public.admin_configurer(p_code text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if length(coalesce(p_code, '')) < 10 then return jsonb_build_object('ok', false, 'erreur', 'trop_court'); end if;
  update reglages set admin_hash = crypt(p_code, gen_salt('bf', 10)) where id = 1 and admin_hash is null;
  if not found then return jsonb_build_object('ok', false, 'erreur', 'deja_configure'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public._code_agent() returns text
language plpgsql security definer set search_path = public, extensions as $$
declare alpha constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; c text; b bytea; i int;
begin
  loop
    b := gen_random_bytes(6); c := '';
    for i in 0..5 loop c := c || substr(alpha, (get_byte(b, i) % 32) + 1, 1); end loop;
    exit when not exists (select 1 from agents where code = c);
  end loop;
  return c;
end $$;

create or replace function public.admin_tableau(p_code text, p_demo boolean default false) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r reglages; res jsonb;
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  select * into r from reglages where id = 1;
  with s as (
    select se.*, a.nom, a.site, a.code from sessions se join agents a on a.id = se.agent_id
    where se.demo = p_demo and se.statut <> 'annule'),
  sc as (select * from s where campagne = r.campagne),
  tf as (select * from sc where statut in ('termine', 'cloture')),
  ag as (select * from agents where demo = p_demo and actif)
  select jsonb_build_object('ok', true,
    'reglages', jsonb_build_object('campagne', r.campagne, 'variante', r.variante_active,
                                   'secondes', r.secondes_par_question, 'sorties_max', r.sorties_max),
    'kpi', jsonb_build_object(
      'inscrits', (select count(*) from ag),
      'participants', (select count(distinct agent_id) from tf),
      'en_cours', (select count(*) from sc where statut = 'en_cours'),
      'maitrise', (select count(*) from tf where niveau = 'Maîtrise'),
      'acquis', (select count(*) from tf where niveau = 'Acquis'),
      'a_renforcer', (select count(*) from tf where niveau = 'À renforcer'),
      'clotures', (select count(*) from tf where statut = 'cloture'),
      'score_moyen', (select round(avg(score::numeric * 100 / nb), 1) from tf),
      'duree_mediane_s', (select round(percentile_cont(0.5) within group (order by extract(epoch from tf.fin - tf.debut))::numeric) from tf where statut = 'termine')),
    'sites', (select coalesce(jsonb_agg(x order by x->>'site'), '[]'::jsonb) from (
      select jsonb_build_object('site', st.site,
        'inscrits', (select count(*) from ag where ag.site = st.site),
        'participants', (select count(distinct agent_id) from tf where tf.site = st.site),
        'maitrise', (select count(*) from tf where tf.site = st.site and niveau = 'Maîtrise'),
        'acquis', (select count(*) from tf where tf.site = st.site and niveau = 'Acquis'),
        'a_renforcer', (select count(*) from tf where tf.site = st.site and niveau = 'À renforcer')) x
      from (values ('Boutique'), ('ADKontact'), ('ISON')) st(site)) t),
    'campagnes', (select coalesce(jsonb_agg(x order by x->>'premier'), '[]'::jsonb) from (
      select jsonb_build_object('campagne', campagne, 'variante', min(variante), 'premier', min(debut),
        'participants', count(*), 'reussite', count(*) filter (where niveau in ('Maîtrise', 'Acquis')),
        'score_moyen', round(avg(score::numeric * 100 / nb), 1)) x
      from s where statut in ('termine', 'cloture') group by campagne) t),
    'questions', (select coalesce(jsonb_agg(x order by (x->>'taux_echec')::numeric desc, x->>'id'), '[]'::jsonb) from (
      select jsonb_build_object('id', q.id, 'theme', q.theme, 'enonce', q.enonce, 'critique', q.critique,
        'reponses', count(*), 'echecs', count(*) filter (where not rp.correct),
        'hors_delai', count(*) filter (where rp.hors_delai),
        'taux_echec', round(count(*) filter (where not rp.correct)::numeric * 100 / count(*), 1)) x
      from reponses rp join tf on tf.id = rp.session_id join questions q on q.id = rp.question_id
      group by q.id) t),
    'a_rebriefer', (select coalesce(jsonb_agg(x order by x->>'site', x->>'nom'), '[]'::jsonb) from (
      select jsonb_build_object('nom', tf.nom, 'site', tf.site, 'score', tf.score, 'nb', tf.nb,
        'erreurs_critiques', tf.erreurs_critiques, 'statut', tf.statut,
        'critiques_ratees', (select coalesce(jsonb_agg(distinct q.theme), '[]'::jsonb)
           from jsonb_array_elements(tf.ordre) with ordinality o(e, n) join questions q on q.id = o.e->>'q'
           left join reponses rp on rp.session_id = tf.id and rp.idx = o.n - 1
           where q.critique and coalesce(rp.correct, false) = false)) x
      from tf where niveau = 'À renforcer') t),
    'signalements', (select coalesce(jsonb_agg(x order by x->>'debut' desc), '[]'::jsonb) from (
      select jsonb_build_object('session', sc.id, 'nom', sc.nom, 'site', sc.site, 'statut', sc.statut,
        'sorties', sc.sorties, 'reprises', sc.reprises, 'debut', sc.debut,
        'duree_s', round(extract(epoch from coalesce(sc.fin, now()) - sc.debut))) x
      from sc where sc.sorties > 0 or sc.reprises > 0 or sc.statut = 'cloture') t),
    'resultats', (select coalesce(jsonb_agg(x order by x->>'debut' desc), '[]'::jsonb) from (
      select jsonb_build_object('session', sc.id, 'nom', sc.nom, 'site', sc.site, 'statut', sc.statut, 'score', sc.score,
        'nb', sc.nb, 'niveau', sc.niveau, 'erreurs_critiques', sc.erreurs_critiques, 'sorties', sc.sorties,
        'debut', sc.debut, 'duree_s', round(extract(epoch from sc.fin - sc.debut))) x
      from sc) t)
  ) into res;
  return res;
end $$;

create or replace function public.admin_agents(p_code text, p_demo boolean default false) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r reglages;
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  select * into r from reglages where id = 1;
  return jsonb_build_object('ok', true, 'agents', (select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id, 'code', a.code, 'nom', a.nom, 'site', a.site, 'actif', a.actif,
      'fait', exists (select 1 from sessions s where s.agent_id = a.id and s.campagne = r.campagne
                      and s.statut in ('termine', 'cloture'))) order by a.site, a.nom), '[]'::jsonb)
    from agents a where a.demo = p_demo));
end $$;

create or replace function public.admin_ajouter_agents(p_code text, p_liste jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare e jsonb; v_nom text; v_site text; v_n int := 0; v_rejets jsonb := '[]'::jsonb;
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  if jsonb_typeof(p_liste) <> 'array' or jsonb_array_length(p_liste) > 500 then
    return jsonb_build_object('ok', false, 'erreur', 'liste_invalide');
  end if;
  for e in select * from jsonb_array_elements(p_liste) loop
    v_nom := left(trim(coalesce(e->>'nom', '')), 80);
    v_site := case lower(trim(coalesce(e->>'site', '')))
      when 'boutique' then 'Boutique' when 'adkontact' then 'ADKontact' when 'ison' then 'ISON' end;
    if v_nom = '' or v_site is null then v_rejets := v_rejets || jsonb_build_array(e); continue; end if;
    insert into agents (code, nom, site) values (_code_agent(), v_nom, v_site);
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'ajoutes', v_n, 'rejets', v_rejets);
end $$;

create or replace function public.admin_activer_agent(p_code text, p_agent uuid, p_actif boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  update agents set actif = p_actif where id = p_agent and not demo;
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_reglages(p_code text, p_campagne text, p_variante int) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  if trim(coalesce(p_campagne, '')) = '' or not exists (select 1 from variantes where variante = p_variante) then
    return jsonb_build_object('ok', false, 'erreur', 'invalide');
  end if;
  update reglages set campagne = left(trim(p_campagne), 40), variante_active = p_variante where id = 1;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_autoriser_reprise(p_code text, p_session uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  update sessions set statut = 'annule' where id = p_session and statut <> 'annule';
  return jsonb_build_object('ok', found);
end $$;

create or replace function public.admin_export(p_code text, p_demo boolean default false) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not _admin_ok(p_code) then return jsonb_build_object('ok', false, 'erreur', 'refuse'); end if;
  return jsonb_build_object('ok', true,
    'resultats', (select coalesce(jsonb_agg(jsonb_build_object('campagne', s.campagne, 'variante', s.variante,
        'nom', a.nom, 'site', a.site, 'code', a.code, 'statut', s.statut, 'score', s.score, 'nb', s.nb,
        'niveau', s.niveau, 'erreurs_critiques', s.erreurs_critiques, 'sorties', s.sorties, 'reprises', s.reprises,
        'debut', s.debut, 'fin', s.fin, 'duree_s', round(extract(epoch from s.fin - s.debut)))
        order by s.debut), '[]'::jsonb)
      from sessions s join agents a on a.id = s.agent_id where s.demo = p_demo and s.statut <> 'annule'),
    'reponses', (select coalesce(jsonb_agg(jsonb_build_object('campagne', s.campagne, 'nom', a.nom, 'site', a.site,
        'question', q.id, 'theme', q.theme, 'critique', q.critique, 'correct', rp.correct,
        'hors_delai', rp.hors_delai, 'duree_s', round(rp.duree_ms / 1000.0, 1),
        'reponse_choisie', case when rp.position >= 0 then q.opts[(s.ordre->rp.idx->'p'->>rp.position)::int + 1] end,
        'bonne_reponse', q.opts[q.bonne + 1]) order by s.debut, rp.idx), '[]'::jsonb)
      from reponses rp join sessions s on s.id = rp.session_id join agents a on a.id = s.agent_id
      join questions q on q.id = rp.question_id where s.demo = p_demo and s.statut <> 'annule'),
    'questions', (select coalesce(jsonb_agg(jsonb_build_object('question', q.id, 'theme', q.theme, 'critique', q.critique,
        'enonce', q.enonce, 'reponses', t.n, 'echecs', t.ko,
        'taux_echec', round(t.ko::numeric * 100 / t.n, 1)) order by t.ko::numeric / t.n desc), '[]'::jsonb)
      from (select rp.question_id, count(*) n, count(*) filter (where not rp.correct) ko
            from reponses rp join sessions s on s.id = rp.session_id
            where s.demo = p_demo and s.statut in ('termine', 'cloture') group by rp.question_id) t
      join questions q on q.id = t.question_id));
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.quiz_start(text), public.quiz_answer(uuid, int, int, int), public.quiz_exit(uuid, text),
  public.quiz_finish(uuid), public.admin_etat(), public.admin_configurer(text), public.admin_tableau(text, boolean),
  public.admin_agents(text, boolean), public.admin_ajouter_agents(text, jsonb), public.admin_activer_agent(text, uuid, boolean),
  public.admin_reglages(text, text, int), public.admin_autoriser_reprise(text, uuid), public.admin_export(text, boolean)
  to anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
