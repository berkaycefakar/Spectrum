-- Push notifications, server side.
--
-- Inserts into the social tables call the `push` Edge Function through pg_net. The function
-- decides who to tell, checks their preferences and blocks, and talks to APNs. The trigger
-- never fails the insert: a missing secret or a network error only loses the notification.
--
-- Before running: store the shared secret the function checks, once:
--   select vault.create_secret('<random>', 'push_webhook_secret');

create extension if not exists pg_net with schema extensions;

-- Per-user switches. No row means every default below.
create table if not exists public.notification_prefs (
    user_id       uuid primary key references auth.users(id) on delete cascade,
    follows       boolean not null default true,
    likes         boolean not null default true,
    comments      boolean not null default true,
    replies       boolean not null default true,
    comment_likes boolean not null default true,
    shares        boolean not null default true,
    friend_logs   boolean not null default false,
    updated_at    timestamptz not null default now()
);
alter table public.notification_prefs enable row level security;
revoke all on public.notification_prefs from anon;
drop policy if exists "own prefs select" on public.notification_prefs;
create policy "own prefs select" on public.notification_prefs for select to authenticated using (user_id = auth.uid());
drop policy if exists "own prefs insert" on public.notification_prefs;
create policy "own prefs insert" on public.notification_prefs for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "own prefs update" on public.notification_prefs;
create policy "own prefs update" on public.notification_prefs for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- The phone's language, so the text arrives in Turkish or English.
alter table public.device_tokens add column if not exists lang text not null default 'en';

-- What was sent recently, so like/unlike/like or follow/unfollow/follow doesn't buzz twice.
-- Only the function (service role) touches it.
create table if not exists public.push_log (
    key     text primary key,
    sent_at timestamptz not null default now()
);
alter table public.push_log enable row level security;
revoke all on public.push_log from anon, authenticated;

create or replace function public.notify_push()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
    secret text;
begin
    select decrypted_secret into secret from vault.decrypted_secrets where name = 'push_webhook_secret' limit 1;
    if secret is null then
        return new;
    end if;
    perform net.http_post(
        url := 'https://ysgbqlltzdhgsezukxxm.supabase.co/functions/v1/push',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', secret),
        body := jsonb_build_object('table', tg_table_name, 'record', to_jsonb(new)),
        timeout_milliseconds := 5000
    );
    return new;
exception when others then
    return new;
end;
$$;
revoke all on function public.notify_push() from public, anon, authenticated;

drop trigger if exists push_follows on public.follows;
create trigger push_follows after insert on public.follows for each row execute function public.notify_push();
drop trigger if exists push_review_likes on public.review_likes;
create trigger push_review_likes after insert on public.review_likes for each row execute function public.notify_push();
drop trigger if exists push_review_comments on public.review_comments;
create trigger push_review_comments after insert on public.review_comments for each row execute function public.notify_push();
drop trigger if exists push_shares on public.shares;
create trigger push_shares after insert on public.shares for each row execute function public.notify_push();
drop trigger if exists push_reviews on public.reviews;
create trigger push_reviews after insert on public.reviews for each row execute function public.notify_push();
drop trigger if exists push_album_reviews on public.album_reviews;
create trigger push_album_reviews after insert on public.album_reviews for each row execute function public.notify_push();
