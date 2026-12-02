// Spectrum — push notifications.
//
// Called by the `notify_push` trigger (Supabase_migration_push_notifications.sql) on every new
// follow, like, comment, share and log. Works out who should hear about it, respects their
// switches in `notification_prefs` and any block between the two people, then sends through
// APNs. Tokens Apple says are dead are deleted.
//
// Deploy:
//   supabase functions deploy push --no-verify-jwt
// Secrets (supabase secrets set ...):
//   PUSH_SECRET        same value as the vault secret `push_webhook_secret`
//   APNS_TEAM_ID       8ZCY68284F
//   APNS_PROD_KEY_ID   6YY2836FJH   (production, topic berkay.Spectrum)
//   APNS_PROD_KEY      contents of AuthKey_6YY2836FJH.p8
//   APNS_DEV_KEY_ID    JXPMVJ5KVY   (sandbox, Xcode builds)
//   APNS_DEV_KEY       contents of AuthKey_JXPMVJ5KVY.p8

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const TOPIC = "berkay.Spectrum";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

type Lang = "tr" | "en";
type Kind = "follows" | "likes" | "comments" | "replies" | "comment_likes" | "shares" | "friend_logs";
type Msg = { title: string; body: string };
type Note = {
  kind: Kind;
  to: string[];
  actor: string;
  dedupe?: string; // skip if this key was sent in the last day
  route: string;
  comment?: string; // comment id to scroll to and highlight on the log screen
  text: (lang: Lang, name: string) => Msg;
};

Deno.serve(async (req) => {
  if (req.headers.get("x-push-secret") !== Deno.env.get("PUSH_SECRET")) {
    return new Response("forbidden", { status: 403 });
  }
  try {
    const { table, record } = await req.json();
    const notes = await build(table, record);
    let sent = 0;
    for (const n of notes) sent += await deliver(n);
    return Response.json({ sent });
  } catch (e) {
    console.error(e);
    return Response.json({ error: String(e) }, { status: 500 });
  }
});

// ---------------------------------------------------------------- who hears about what

async function build(table: string, r: any): Promise<Note[]> {
  switch (table) {
    case "follows":
      return [{
        kind: "follows", to: [r.following_id], actor: r.follower_id,
        dedupe: `follow:${r.follower_id}:${r.following_id}`,
        route: `user:${r.follower_id}`,
        text: (l, n) => l === "tr"
          ? { title: "Yeni takipçi", body: `${n} seni takip etmeye başladı` }
          : { title: "New follower", body: `${n} started following you` },
      }];

    case "review_likes": {
      if (r.content_type === "comment") {
        const { data: c } = await db.from("review_comments").select("user_id, body, content_type, content_id").eq("id", r.content_id).maybeSingle();
        if (!c) return [];
        const log = await logInfo(c.content_type, c.content_id);
        return [{
          kind: "comment_likes", to: [c.user_id], actor: r.user_id,
          dedupe: `clike:${r.user_id}:${r.content_id}`,
          route: log?.route ?? `user:${r.user_id}`,
          comment: r.content_id,
          text: (l, n) => l === "tr"
            ? { title: `${n} yorumunu beğendi`, body: quote(c.body) }
            : { title: `${n} liked your comment`, body: quote(c.body) },
        }];
      }
      const log = await logInfo(r.content_type, r.content_id);
      if (!log) return [];
      return [{
        kind: "likes", to: [log.owner], actor: r.user_id,
        dedupe: `like:${r.user_id}:${r.content_id}`,
        route: log.route,
        text: (l, n) => l === "tr"
          ? { title: "Yeni beğeni", body: `${n}, ${log.name} logunu beğendi ❤️` }
          : { title: "New like", body: `${n} liked your log of ${log.name} ❤️` },
      }];
    }

    case "review_comments": {
      const log = await logInfo(r.content_type, r.content_id);
      if (!log) return [];
      const notes: Note[] = [{
        kind: "comments", to: [log.owner], actor: r.user_id, route: log.route, comment: r.id,
        text: (l, n) => l === "tr"
          ? { title: `${n}, ${log.name} loguna yorum yaptı`, body: quote(r.body) }
          : { title: `${n} commented on your ${log.name} log`, body: quote(r.body) },
      }];
      // Everyone else who commented on the same log.
      const { data: others } = await db.from("review_comments").select("user_id")
        .eq("content_type", r.content_type).eq("content_id", r.content_id);
      const thread = [...new Set((others ?? []).map((o: any) => o.user_id))]
        .filter((u) => u !== r.user_id && u !== log.owner);
      if (thread.length) {
        notes.push({
          kind: "replies", to: thread, actor: r.user_id, route: log.route, comment: r.id,
          text: (l, n) => l === "tr"
            ? { title: `Yorum yaptığın ${log.name} loguna yeni yorum`, body: `${n}: ${quote(r.body)}` }
            : { title: `${n} also commented`, body: `${log.name}: ${quote(r.body)}` },
        });
      }
      return notes;
    }

    case "shares": {
      const name = await itunesName(r.content_ref, r.kind);
      return [{
        kind: "shares", to: [r.recipient_id], actor: r.sender_id, route: "shares",
        text: (l, n) => {
          const what = name ?? (l === "tr" ? (r.kind === "album" ? "bir albüm" : "bir şarkı") : (r.kind === "album" ? "an album" : "a song"));
          const note = r.note ? ` — “${trim(r.note, 80)}”` : "";
          return l === "tr"
            ? { title: `${n} sana ${r.kind === "album" ? "albüm" : "şarkı"} gönderdi 🎧`, body: `${what}${note}` }
            : { title: `${n} sent you ${r.kind === "album" ? "an album" : "a song"} 🎧`, body: `${what}${note}` };
        },
      }];
    }

    case "reviews":
    case "album_reviews": {
      const isAlbum = table === "album_reviews";
      const { data: fans } = await db.from("follows").select("follower_id").eq("following_id", r.user_id).limit(1000);
      const to = (fans ?? []).map((f: any) => f.follower_id);
      if (!to.length) return [];
      const name = await itunesName(String(isAlbum ? r.itunes_collection_id : r.itunes_track_id), isAlbum ? "album" : "song");
      if (!name) return [];
      const stars = r.rating != null ? ` · ${(Number(r.rating) / 2).toFixed(1)}★` : "";
      return [{
        kind: "friend_logs", to, actor: r.user_id,
        route: isAlbum ? `album:${r.itunes_collection_id}` : `log:${r.id}:${r.itunes_track_id}`,
        text: (l, n) => l === "tr"
          ? { title: `${n} yeni bir log attı`, body: `${name}${stars}` }
          : { title: `${n} logged something new`, body: `${name}${stars}` },
      }];
    }
  }
  return [];
}

/** Owner, a display name and the in-app route for a song, album or artist log. */
async function logInfo(type: string, id: string): Promise<{ owner: string; name: string; route: string } | null> {
  if (type === "song_review") {
    const { data } = await db.from("reviews").select("user_id, itunes_track_id").eq("id", id).maybeSingle();
    if (!data) return null;
    const name = (await itunesName(String(data.itunes_track_id), "song")) ?? "song";
    return { owner: data.user_id, name, route: `log:${id}:${data.itunes_track_id}` };
  }
  if (type === "album_review") {
    const { data } = await db.from("album_reviews").select("user_id, itunes_collection_id").eq("id", id).maybeSingle();
    if (!data) return null;
    const name = (await itunesName(String(data.itunes_collection_id), "album")) ?? "album";
    return { owner: data.user_id, name, route: `album:${data.itunes_collection_id}` };
  }
  if (type === "artist_review") {
    const { data } = await db.from("artist_reviews").select("user_id, artist_name").eq("id", id).maybeSingle();
    if (!data) return null;
    return { owner: data.user_id, name: data.artist_name, route: `artist:${encodeURIComponent(data.artist_name)}` };
  }
  return null;
}

async function itunesName(id: string, kind: string): Promise<string | null> {
  if (!/^[0-9]+$/.test(id)) return null;
  try {
    const res = await fetch(`https://itunes.apple.com/lookup?id=${id}`, { signal: AbortSignal.timeout(3000) });
    const r = (await res.json()).results?.[0];
    if (!r) return null;
    const title = kind === "album" ? r.collectionName : r.trackName;
    return title ? `${title} – ${r.artistName}` : null;
  } catch {
    return null;
  }
}

const trim = (s: string, n: number) => (s.length > n ? s.slice(0, n - 1) + "…" : s);
const quote = (s: string) => `“${trim(s ?? "", 120)}”`;

// ---------------------------------------------------------------- filtering and sending

async function deliver(n: Note): Promise<number> {
  let to = [...new Set(n.to)].filter((u) => u && u !== n.actor);
  if (!to.length) return 0;

  if (n.dedupe) {
    const { data: seen } = await db.from("push_log").select("sent_at").eq("key", n.dedupe).maybeSingle();
    if (seen && Date.now() - Date.parse(seen.sent_at) < 24 * 3600 * 1000) return 0;
    await db.from("push_log").upsert({ key: n.dedupe, sent_at: new Date().toISOString() });
  }

  // Switches: a missing row means defaults (everything on except friend_logs).
  const { data: prefs } = await db.from("notification_prefs").select("*").in("user_id", to);
  const pref = new Map((prefs ?? []).map((p: any) => [p.user_id, p]));
  to = to.filter((u) => {
    const p = pref.get(u);
    return p ? p[n.kind] !== false : n.kind !== "friend_logs";
  });
  if (!to.length) return 0;

  // Blocks either way.
  const { data: blocks } = await db.from("user_blocks").select("blocker_id, blocked_id")
    .or(`and(blocker_id.eq.${n.actor},blocked_id.in.(${to.join(",")})),and(blocked_id.eq.${n.actor},blocker_id.in.(${to.join(",")}))`);
  const blocked = new Set((blocks ?? []).map((b: any) => (b.blocker_id === n.actor ? b.blocked_id : b.blocker_id)));
  to = to.filter((u) => !blocked.has(u));
  if (!to.length) return 0;

  const { data: actor } = await db.from("profiles").select("username").eq("id", n.actor).maybeSingle();
  const name = actor?.username ?? "Someone";
  const { data: tokens } = await db.from("device_tokens").select("token, environment, lang").in("user_id", to);

  let sent = 0;
  await Promise.all((tokens ?? []).map(async (t: any) => {
    const lang: Lang = String(t.lang ?? "").startsWith("tr") ? "tr" : "en";
    const msg = n.text(lang, name);
    const status = await apns(t.token, t.environment === "development", {
      aps: { alert: msg, sound: "default", "thread-id": n.kind, "mutable-content": 1 },
      route: n.route,
      kind: n.kind,
      ...(n.comment ? { comment: n.comment } : {}),
    });
    if (status === 200) sent++;
    if (status === 410 || status === -1) await db.from("device_tokens").delete().eq("token", t.token);
  }));
  return sent;
}

// ---------------------------------------------------------------- APNs

const jwtCache: Record<string, { token: string; at: number }> = {};

async function providerToken(dev: boolean): Promise<string> {
  const kid = Deno.env.get(dev ? "APNS_DEV_KEY_ID" : "APNS_PROD_KEY_ID")!;
  const cached = jwtCache[kid];
  if (cached && Date.now() - cached.at < 40 * 60 * 1000) return cached.token;
  const pem = Deno.env.get(dev ? "APNS_DEV_KEY" : "APNS_PROD_KEY")!;
  const der = Uint8Array.from(atob(pem.replace(/-----[^-]+-----/g, "").replace(/\s/g, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const b64 = (b: Uint8Array | string) =>
    btoa(typeof b === "string" ? b : String.fromCharCode(...b)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
  const head = b64(JSON.stringify({ alg: "ES256", kid }));
  const claims = b64(JSON.stringify({ iss: Deno.env.get("APNS_TEAM_ID"), iat: Math.floor(Date.now() / 1000) }));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(`${head}.${claims}`)));
  const token = `${head}.${claims}.${b64(sig)}`;
  jwtCache[kid] = { token, at: Date.now() };
  return token;
}

async function apns(device: string, dev: boolean, payload: unknown): Promise<number> {
  const host = dev ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  try {
    const res = await fetch(`https://${host}/3/device/${device}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${await providerToken(dev)}`,
        "apns-topic": TOPIC,
        "apns-push-type": "alert",
        "apns-priority": "10",
      },
      body: JSON.stringify(payload),
    });
    if (res.status === 200) return 200;
    const reason = (await res.text().catch(() => "")) || "";
    console.warn("apns", res.status, reason);
    // Only a token Apple calls bad is dropped; other 400s (topic, environment) are our fault.
    if (res.status === 400 && reason.includes("BadDeviceToken")) return -1;
    return res.status;
  } catch (e) {
    console.error("apns fetch", e);
    return 0;
  }
}
