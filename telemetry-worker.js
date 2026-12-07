// Cloudflare Worker for Rael Tricks telemetry.
// Required Worker secrets:
//   DISCORD_WEBHOOK = Discord channel webhook URL (keep secret)
//   CLIENT_TOKEN = random long token (deterrent only; public clients can extract it)
// Required Worker variables:
//   ALLOWED_USER_IDS = comma-separated Roblox UserIds, e.g. "1337645810,FRIEND_USER_ID"
// Required KV binding:
//   SEEN_USERS = Cloudflare KV namespace binding
//
// POST JSON: { token, userId, username, script }

export default {
  async fetch(request, env) {
    const cors = {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": "POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type",
    };

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: cors });
    }
    if (request.method !== "POST") {
      return new Response("Method Not Allowed", { status: 405, headers: cors });
    }

    try {
      const body = await request.json();
      if (!body || body.token !== env.CLIENT_TOKEN) {
        return new Response("Unauthorized", { status: 401, headers: cors });
      }

      const userId = String(body.userId || "").trim();
      const username = String(body.username || "Unknown").slice(0, 40);
      const script = String(body.script || "Rael Tricks").slice(0, 40);
      if (!/^\d{1,20}$/.test(userId)) {
        return new Response("Invalid userId", { status: 400, headers: cors });
      }

      const allowed = String(env.ALLOWED_USER_IDS || "")
        .split(",").map(x => x.trim()).filter(Boolean);
      if (allowed.includes(userId)) {
        return new Response("Allowed", { status: 200, headers: cors });
      }

      const key = "roblox-user:" + userId;
      const alreadySeen = await env.SEEN_USERS.get(key);
      if (!alreadySeen) {
        await env.SEEN_USERS.put(key, JSON.stringify({
          username, userId, firstSeen: new Date().toISOString(), script
        }));

        const message = {
          content: "",
          embeds: [{
            title: "Pengguna Baru Terdeteksi — Rael Tricks",
            color: 15158332,
            fields: [
              { name: "Username", value: username, inline: true },
              { name: "Roblox UserId", value: userId, inline: true },
              { name: "Loader", value: script, inline: true }
            ],
            timestamp: new Date().toISOString(),
            footer: { text: "Rael Tricks telemetry — laporan dari client, bukan bukti identitas mutlak" }
          }]
        };

        const discord = await fetch(env.DISCORD_WEBHOOK, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(message)
        });
        if (!discord.ok) {
          return new Response("Discord notification failed", { status: 502, headers: cors });
        }
      }

      return new Response(alreadySeen ? "Previously seen" : "New user recorded", {
        status: 200, headers: cors
      });
    } catch (_) {
      return new Response("Bad Request", { status: 400, headers: cors });
    }
  }
};
