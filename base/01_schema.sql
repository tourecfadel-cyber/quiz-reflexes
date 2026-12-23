create extension if not exists pgcrypto with schema extensions;

create table public.questions (
  id text primary key, enonce text not null, opts text[] not null, bonne int check (bonne between 0 and 3),
  pourquoi text, critique boolean not null default false, objectif text, competence text, theme text,
  canal text, niveau text, statut text
);
create table public.variantes (
  variante int not null, ordre int not null, question_id text not null references public.questions(id),
  boutique_seulement boolean not null default false, primary key (variante, ordre)
);
create table public.reglages (
  id int primary key default 1 check (id = 1), variante_active int not null default 1,
  campagne text not null default 'Semaine 1', secondes_par_question int not null default 45,
  sorties_max int not null default 2, admin_hash text, admin_echecs int not null default 0,
  admin_bloque_jusqua timestamptz
);
insert into public.reglages (id) values (1);
create table public.agents (
  id uuid primary key default gen_random_uuid(), code text not null unique, nom text not null,
  site text not null check (site in ('Boutique','ADKontact','ISON')), actif boolean not null default true,
  demo boolean not null default false, cree_le timestamptz not null default now()
);
create table public.sessions (
  id uuid primary key default gen_random_uuid(), agent_id uuid not null references public.agents(id),
  campagne text not null, variante int not null, ordre jsonb not null, nb int not null,
  statut text not null default 'en_cours' check (statut in ('en_cours','termine','cloture','annule')),
  demo boolean not null default false, sorties int not null default 0, reprises int not null default 0,
  score int, erreurs_critiques int, niveau text, debut timestamptz not null default now(), fin timestamptz
);
create unique index sessions_une_tentative on public.sessions (agent_id, campagne) where (not demo and statut <> 'annule');
create index sessions_campagne on public.sessions (campagne);
create index sessions_agent on public.sessions (agent_id);
create table public.reponses (
  session_id uuid not null references public.sessions(id) on delete cascade, idx int not null,
  question_id text not null references public.questions(id), position int not null, correct boolean not null,
  hors_delai boolean not null default false, duree_ms int, repondu_le timestamptz not null default now(),
  primary key (session_id, idx)
);
create index reponses_question on public.reponses (question_id);
create table public.evenements (
  id bigint generated always as identity primary key, session_id uuid not null references public.sessions(id) on delete cascade,
  type text not null, le timestamptz not null default now()
);
create index evenements_session on public.evenements (session_id);

alter table public.questions enable row level security;
alter table public.variantes enable row level security;
alter table public.reglages enable row level security;
alter table public.agents enable row level security;
alter table public.sessions enable row level security;
alter table public.reponses enable row level security;
alter table public.evenements enable row level security;
revoke all on all tables in schema public from anon, authenticated;
