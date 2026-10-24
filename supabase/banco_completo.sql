
-- ================= supabase/migrations/0001_init.sql =================
-- Rotas — schema inicial
-- Rode no Supabase: SQL Editor > New query > cole > Run

-- ---------------------------------------------------------------- profiles
create table if not exists public.profiles (
  id                 uuid primary key references auth.users (id) on delete cascade,
  email              text not null,
  nome               text not null default '',
  tipo               text not null default 'user' check (tipo in ('user', 'admin')),
  assinatura_inicio  date not null default current_date,
  assinatura_fim     date not null default (current_date + 30),
  created_at         timestamptz not null default now()
);

-- ------------------------------------------------------------------- rotas
create table if not exists public.rotas (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid not null references auth.users (id) on delete cascade,
  nome           text not null,
  qtd_esperada   integer not null check (qtd_esperada > 0),
  data_rota      date not null default current_date,
  status         text not null default 'em_conferencia'
                 check (status in ('em_conferencia', 'finalizada')),
  finalizada_em  timestamptz,
  created_at     timestamptz not null default now()
);

create index if not exists rotas_user_data_idx on public.rotas (user_id, data_rota desc);

-- ----------------------------------------------------------------- pacotes
create table if not exists public.pacotes (
  id          uuid primary key default gen_random_uuid(),
  rota_id     uuid not null references public.rotas (id) on delete cascade,
  user_id     uuid not null references auth.users (id) on delete cascade,
  codigo      text not null,
  parada      text,
  excedente   boolean not null default false,
  created_at  timestamptz not null default now(),
  unique (rota_id, codigo)
);

create index if not exists pacotes_rota_idx on public.pacotes (rota_id, created_at desc);

-- -------------------------------------------------------------- app_config
-- Linha única com as regras de validação do código do pacote.
create table if not exists public.app_config (
  id                  boolean primary key default true check (id),
  codigo_min_digitos  integer not null default 4  check (codigo_min_digitos >= 1),
  codigo_max_digitos  integer not null default 20 check (codigo_max_digitos >= 1),
  updated_at          timestamptz not null default now(),
  constraint app_config_digitos_ok check (codigo_max_digitos >= codigo_min_digitos)
);

insert into public.app_config (id) values (true) on conflict (id) do nothing;

-- ------------------------------------------------------ helpers e triggers
-- security definer: lê profiles sem passar por RLS, evitando recursão nas policies.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.tipo = 'admin'
  );
$$;

-- Todo usuário criado no Auth ganha um profile com 30 dias de assinatura.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, email, nome)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'nome', split_part(new.email, '@', 1))
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ----------------------------------------------------------------- RLS
alter table public.profiles   enable row level security;
alter table public.rotas      enable row level security;
alter table public.pacotes    enable row level security;
alter table public.app_config enable row level security;

-- profiles: cada um vê e edita o seu; admin vê e edita todos.
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.is_admin());

drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles
  for update to authenticated
  using (id = auth.uid() or public.is_admin())
  with check (id = auth.uid() or public.is_admin());

drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles
  for delete to authenticated
  using (public.is_admin());

-- rotas: dono ou admin.
drop policy if exists rotas_select on public.rotas;
create policy rotas_select on public.rotas
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists rotas_insert on public.rotas;
create policy rotas_insert on public.rotas
  for insert to authenticated
  with check (user_id = auth.uid());

drop policy if exists rotas_update on public.rotas;
create policy rotas_update on public.rotas
  for update to authenticated
  using (user_id = auth.uid() or public.is_admin())
  with check (user_id = auth.uid() or public.is_admin());

drop policy if exists rotas_delete on public.rotas;
create policy rotas_delete on public.rotas
  for delete to authenticated
  using (user_id = auth.uid() or public.is_admin());

-- pacotes: dono ou admin.
drop policy if exists pacotes_select on public.pacotes;
create policy pacotes_select on public.pacotes
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists pacotes_insert on public.pacotes;
create policy pacotes_insert on public.pacotes
  for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.rotas r
      where r.id = rota_id and r.user_id = auth.uid() and r.status = 'em_conferencia'
    )
  );

drop policy if exists pacotes_delete on public.pacotes;
create policy pacotes_delete on public.pacotes
  for delete to authenticated
  using (user_id = auth.uid() or public.is_admin());

-- app_config: todo mundo lê, só admin escreve.
drop policy if exists app_config_select on public.app_config;
create policy app_config_select on public.app_config
  for select to authenticated using (true);

drop policy if exists app_config_update on public.app_config;
create policy app_config_update on public.app_config
  for update to authenticated
  using (public.is_admin()) with check (public.is_admin());


-- ================= supabase/migrations/0002_pagamentos_status.sql =================
-- Rotas — pagamentos e situação da conta
-- Rode depois da 0001_init.sql: SQL Editor > New query > cole > Run

-- ------------------------------------------------- situação da conta
-- ativo: usa o app normalmente
-- suspenso: acesso pausado (inadimplência, férias) — reversível
-- bloqueado: acesso cortado pelo administrador
alter table public.profiles
  add column if not exists status text not null default 'ativo';

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'profiles_status_ok'
  ) then
    alter table public.profiles
      add constraint profiles_status_ok
      check (status in ('ativo', 'suspenso', 'bloqueado'));
  end if;
end $$;

-- --------------------------------------------------------- pagamentos
create table if not exists public.pagamentos (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references auth.users (id) on delete cascade,
  valor           numeric(10, 2) not null check (valor > 0),
  data_pagamento  date not null default current_date,
  -- primeiro dia do mês de referência, para agrupar o faturamento
  competencia     date not null,
  metodo          text not null default 'pix'
                  check (metodo in ('pix', 'cartao', 'boleto', 'dinheiro', 'outro')),
  observacao      text,
  registrado_por  uuid references auth.users (id) on delete set null,
  created_at      timestamptz not null default now()
);

create index if not exists pagamentos_competencia_idx
  on public.pagamentos (competencia desc);

create index if not exists pagamentos_user_idx
  on public.pagamentos (user_id, data_pagamento desc);

alter table public.pagamentos enable row level security;

-- Usuário vê os próprios pagamentos; só admin registra, corrige e apaga.
drop policy if exists pagamentos_select on public.pagamentos;
create policy pagamentos_select on public.pagamentos
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists pagamentos_insert on public.pagamentos;
create policy pagamentos_insert on public.pagamentos
  for insert to authenticated
  with check (public.is_admin());

drop policy if exists pagamentos_update on public.pagamentos;
create policy pagamentos_update on public.pagamentos
  for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists pagamentos_delete on public.pagamentos;
create policy pagamentos_delete on public.pagamentos
  for delete to authenticated
  using (public.is_admin());

-- ------------------------------------------- faturamento por competência
-- Agregado pronto para o dashboard: total e quantidade por mês.
create or replace view public.faturamento_mensal
with (security_invoker = true) as
  select competencia,
         sum(valor)::numeric(12, 2) as total,
         count(*)::int              as quantidade,
         count(distinct user_id)::int as usuarios
    from public.pagamentos
   group by competencia
   order by competencia desc;


-- ================= supabase/migrations/0003_retencao_rotas.sql =================
-- Rotas — expurgo automático de rotas antigas
-- Rode depois da 0002: SQL Editor > New query > cole > Run

-- ------------------------------------------------- janela de retenção
alter table public.app_config
  add column if not exists dias_retencao_rotas integer not null default 60;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'app_config_retencao_ok') then
    alter table public.app_config
      add constraint app_config_retencao_ok
      check (dias_retencao_rotas >= 7 and dias_retencao_rotas <= 3650);
  end if;
end $$;

-- ------------------------------------------------------ registro das faxinas
create table if not exists public.manutencao_log (
  id               bigserial primary key,
  executado_em     timestamptz not null default now(),
  rotas_removidas  integer not null,
  dias_retencao    integer not null
);

alter table public.manutencao_log enable row level security;

drop policy if exists manutencao_log_select on public.manutencao_log;
create policy manutencao_log_select on public.manutencao_log
  for select to authenticated using (public.is_admin());

-- ------------------------------------------------------------- a limpeza
-- Apaga rotas criadas há mais de N dias. Os pacotes vão junto pelo
-- "on delete cascade" da própria tabela.
create or replace function public.limpar_rotas_antigas()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  dias      integer;
  removidas integer;
begin
  select dias_retencao_rotas into dias from public.app_config where id = true;
  dias := coalesce(dias, 60);

  with apagadas as (
    delete from public.rotas
     where created_at < now() - make_interval(days => dias)
    returning 1
  )
  select count(*)::int into removidas from apagadas;

  -- Só registra quando houve o que apagar, para o log não virar ruído diário.
  if removidas > 0 then
    insert into public.manutencao_log (rotas_removidas, dias_retencao)
    values (removidas, dias);
  end if;

  return removidas;
end;
$$;

revoke all on function public.limpar_rotas_antigas() from public, anon, authenticated;
grant execute on function public.limpar_rotas_antigas() to service_role;

-- ------------------------------------------------------------ agendamento
-- Todo dia às 04:00 UTC (01:00 em Brasília), fora do horário de operação.
create extension if not exists pg_cron;

do $$
begin
  perform cron.unschedule('limpar-rotas-antigas')
   where exists (select 1 from cron.job where jobname = 'limpar-rotas-antigas');

  perform cron.schedule(
    'limpar-rotas-antigas',
    '0 4 * * *',
    $cron$ select public.limpar_rotas_antigas(); $cron$
  );
exception
  when others then
    -- Sem pg_cron o app ainda tem a rota /api/cron/limpeza como rede de
    -- segurança; a limpeza não fica dependendo só daqui.
    raise notice 'pg_cron indisponível (%), use o cron da Vercel', sqlerrm;
end $$;


-- ================= supabase/migrations/0004_quantidade_no_fim.sql =================
-- Rotas — quantidade esperada deixa de ser exigida na criação
-- Rode depois da 0003: SQL Editor > New query > cole > Run

-- Na operação real ninguém sabe quantos pacotes são quando a rota começa: o
-- número aparece depois da conferência. A rota nasce sem quantidade e recebe
-- o valor ao ser finalizada, que é quando falta e excedente fazem sentido.
alter table public.rotas
  alter column qtd_esperada drop not null;

-- A checagem antiga (> 0) segue valendo para quando o valor existir: em SQL,
-- comparação com null dá "desconhecido" e a linha passa.


-- ================= supabase/seed.sql =================
-- Rode uma vez, depois da migration 0001_init.sql.

-- 1. Quem já existia no Auth antes do trigger não ganhou profile. Cria agora.
insert into public.profiles (id, email, nome)
select u.id,
       u.email,
       coalesce(u.raw_user_meta_data ->> 'nome', split_part(u.email, '@', 1))
  from auth.users u
 where u.email is not null
    on conflict (id) do nothing;

-- 2. Promove a conta do dono a administrador.
update public.profiles
   set tipo = 'admin',
       assinatura_fim = current_date + 3650
 where email = 'riquelmetat@gmail.com';

