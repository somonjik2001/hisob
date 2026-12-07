// Ҳисоб — фиристодани push-паём ба телефонҳо (Web Push).
// Танҳо аз базаи худи Ҳисоб (pg_net) бо калиди махфӣ даъват мешавад.
import webpush from "npm:web-push@3.6.7";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
webpush.setVapidDetails("mailto:hisob@example.com", Deno.env.get("VAPID_PUBLIC")!, Deno.env.get("VAPID_PRIVATE")!);

const rest = (path: string, init: RequestInit = {}) =>
  fetch(`${URL_}/rest/v1/${path}`, { ...init, headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json", ...(init.headers || {}) } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("no", { status: 405 });
  const b = await req.json().catch(() => ({}));
  if (!b.secret || b.secret !== Deno.env.get("PUSH_SECRET")) return new Response("forbidden", { status: 403 });

  const staff = await (await rest("shop_staff?select=email,role")).json();
  const emails = staff.filter((s: any) => b.to === "all" || s.role === b.to).map((s: any) => s.email);
  if (!emails.length) return Response.json({ sent: 0 });
  const subs = await (await rest(`shop_push?select=id,sub&email=in.(${emails.map(encodeURIComponent).join(",")})`)).json();

  const payload = JSON.stringify({ title: b.title || "Ҳисоб", body: b.body || "", tag: b.tag || "hisob" });
  let sent = 0;
  await Promise.all(subs.map(async (s: any) => {
    try { await webpush.sendNotification(s.sub, payload, { TTL: 6 * 3600, urgency: "high" }); sent++; }
    catch (e: any) { if (e?.statusCode === 404 || e?.statusCode === 410) await rest(`shop_push?id=eq.${s.id}`, { method: "DELETE" }); }
  }));
  return Response.json({ sent, total: subs.length });
});
