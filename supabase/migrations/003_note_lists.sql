-- Keep-style notes: checklists (with nested items encoded in body), colors and labels.
begin;
alter table public.todo_notes
  add column kind text not null default 'text' check (kind in ('text','list')),
  add column color smallint not null default 0 check (color between 0 and 11),
  add column labels text not null default '' check (length(labels) <= 2000);

-- The 002 put_note stays so not-yet-updated devices keep syncing; it leaves
-- kind, color and labels untouched.
create function public.put_note(p_owner uuid,p_id uuid,p_title text,p_body text,p_pinned boolean,
  p_archived boolean,p_updated timestamptz,p_deleted boolean,p_revision bigint,p_writer uuid,
  p_kind text,p_color smallint,p_labels text)
returns void language sql security definer set search_path = '' as $$
  insert into public.todo_notes as n(owner,id,title,body,pinned,archived,updated,deleted,revision,writer,kind,color,labels)
  select auth.uid(),p_id,p_title,p_body,p_pinned,p_archived,p_updated,p_deleted,p_revision,p_writer,p_kind,p_color,p_labels
  where p_owner=auth.uid()
  on conflict(owner,id) do update set title=excluded.title,body=excluded.body,pinned=excluded.pinned,
    archived=excluded.archived,updated=excluded.updated,deleted=excluded.deleted,
    revision=excluded.revision,writer=excluded.writer,kind=excluded.kind,color=excluded.color,labels=excluded.labels
  where (excluded.revision,excluded.writer) > (n.revision,n.writer);
$$;
revoke all on function public.put_note(uuid,uuid,text,text,boolean,boolean,timestamptz,boolean,bigint,uuid,text,smallint,text) from public,anon;
grant execute on function public.put_note(uuid,uuid,text,text,boolean,boolean,timestamptz,boolean,bigint,uuid,text,smallint,text) to authenticated;
commit;
