-- Spectrum — usernames unique regardless of case, 2 Dec 2026
--
-- `profiles_username_key` compares bytes, so "Berkay" and "berkay" could both exist: an easy
-- impersonation. The app now checks availability case-insensitively and lowercases new
-- names; this index makes the database agree. Existing names keep their case.
-- Checked before applying: no two existing usernames differ only in case.
create unique index if not exists profiles_username_lower_key
    on public.profiles (lower(username))
    where username is not null;
