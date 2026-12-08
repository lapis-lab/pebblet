-- Pebblet 同步用的数据表。在 Supabase 的 SQL Editor 里粘贴，点 Run 运行一次就行。
-- 每个人一行，整包存他的记录；开启行级安全（RLS），每个人只能读写自己的那一行。

create table if not exists public.pebblet (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  data       jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.pebblet enable row level security;

-- 只允许登录用户通过 API 访问这张表（再由下面的规则限制成只能碰自己的那一行）
grant select, insert, update, delete on public.pebblet to authenticated;
revoke all on public.pebblet from anon;

create policy "read own"   on public.pebblet for select using (auth.uid() = user_id);
create policy "insert own" on public.pebblet for insert with check (auth.uid() = user_id);
create policy "update own" on public.pebblet for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "delete own" on public.pebblet for delete using (auth.uid() = user_id);
