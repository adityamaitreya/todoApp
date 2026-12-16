begin;
create table public.todo_notes (
  owner uuid not null references auth.users(id) on delete cascade,
  id uuid not null,
  title text not null check (length(title) <= 240),
  body text not null check (length(body) <= 100000),
  pinned boolean not null,
  archived boolean not null,
  updated timestamptz not null,
  deleted boolean not null,
  revision bigint not null check (revision > 0),
  writer uuid not null,
  primary key (owner,id)
);
alter table public.todo_notes enable row level security;
revoke all on public.todo_notes from public, anon, authenticated;
grant select on public.todo_notes to authenticated;
create policy read_own_notes on public.todo_notes for select to authenticated using (owner = (select auth.uid()));

-- Same rule as put_todo: the larger (revision, writer) pair wins, tombstones included.
create function public.put_note(p_owner uuid,p_id uuid,p_title text,p_body text,p_pinned boolean,
  p_archived boolean,p_updated timestamptz,p_deleted boolean,p_revision bigint,p_writer uuid)
returns void language sql security definer set search_path = '' as $$
  insert into public.todo_notes as n(owner,id,title,body,pinned,archived,updated,deleted,revision,writer)
  select auth.uid(),p_id,p_title,p_body,p_pinned,p_archived,p_updated,p_deleted,p_revision,p_writer
  where p_owner=auth.uid()
  on conflict(owner,id) do update set title=excluded.title,body=excluded.body,pinned=excluded.pinned,
    archived=excluded.archived,updated=excluded.updated,deleted=excluded.deleted,
    revision=excluded.revision,writer=excluded.writer
  where (excluded.revision,excluded.writer) > (n.revision,n.writer);
$$;
revoke all on function public.put_note(uuid,uuid,text,text,boolean,boolean,timestamptz,boolean,bigint,uuid) from public,anon;
grant execute on function public.put_note(uuid,uuid,text,text,boolean,boolean,timestamptz,boolean,bigint,uuid) to authenticated;
alter publication supabase_realtime add table public.todo_notes;
commit;
