begin;
create table public.todo_tasks (
  owner uuid not null references auth.users(id) on delete cascade,
  id uuid not null,
  title text not null check (length(trim(title)) between 1 and 240),
  due date not null,
  done boolean not null,
  deleted boolean not null,
  revision bigint not null check (revision > 0),
  writer uuid not null,
  primary key (owner,id)
);
alter table public.todo_tasks enable row level security;
revoke all on public.todo_tasks from public, anon, authenticated;
grant select on public.todo_tasks to authenticated;
create policy read_own on public.todo_tasks for select to authenticated using (owner = (select auth.uid()));

-- Changes from offline devices arrive in arbitrary order. The larger
-- (revision, writer) pair wins, including for deletion tombstones.
create function public.put_todo(p_owner uuid,p_id uuid,p_title text,p_due date,p_done boolean,
  p_deleted boolean,p_revision bigint,p_writer uuid)
returns void language sql security definer set search_path = '' as $$
  insert into public.todo_tasks as t(owner,id,title,due,done,deleted,revision,writer)
  select auth.uid(),p_id,p_title,p_due,p_done,p_deleted,p_revision,p_writer
  where p_owner=auth.uid()
  on conflict(owner,id) do update set title=excluded.title,due=excluded.due,
    done=excluded.done,deleted=excluded.deleted,revision=excluded.revision,writer=excluded.writer
  where (excluded.revision,excluded.writer) > (t.revision,t.writer);
$$;
revoke all on function public.put_todo(uuid,uuid,text,date,boolean,boolean,bigint,uuid) from public,anon;
grant execute on function public.put_todo(uuid,uuid,text,date,boolean,boolean,bigint,uuid) to authenticated;
alter publication supabase_realtime add table public.todo_tasks;
create table public.todo_events (
  owner uuid not null references auth.users(id) on delete cascade,id text not null,
  title text not null,action text not null,at text not null,primary key(owner,id)
);
alter table public.todo_events enable row level security;
revoke all on public.todo_events from public,anon,authenticated;
grant select,insert on public.todo_events to authenticated;
create policy read_events on public.todo_events for select to authenticated using (owner=(select auth.uid()));
create policy add_events on public.todo_events for insert to authenticated with check (owner=(select auth.uid()));
commit;
