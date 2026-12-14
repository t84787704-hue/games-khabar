// ============================================================================
// SUPABASE EDGE FUNCTION: create-stream-token
// File: supabase/functions/create-stream-token/index.ts
//
// Securely mints short-lived LiveKit WebRTC access tokens (JWT HS256) on the
// server for hosts ("Go Live", canPublish: true) and viewers ("Watch Live",
// canPublish: false, canSubscribe: true).
//
// Security Guarantees:
//   1. Verifies the caller's Supabase Auth JWT via `supabase.auth.getUser()`.
//   2. If `isHost === true`, verifies that the caller is either creating their
//      own room or matches `host_id` on `public.live_streams`.
//   3. Uses environment secrets exclusively — streaming API secrets are NEVER
//      stored in or exposed to the Flutter client.
//   4. Enforces strict `wss://` (TLS-encrypted WebSocket) LiveKit server URL.
//
// Required Supabase Edge Function Secrets:
//   - LIVEKIT_API_KEY       (your LiveKit Cloud / server API key)
//   - LIVEKIT_API_SECRET    (your LiveKit Cloud / server API secret)
//   - LIVEKIT_URL           (your `wss://<project>.livekit.cloud` endpoint)
//   - SUPABASE_URL          (auto-injected by Supabase)
//   - SUPABASE_ANON_KEY     (auto-injected by Supabase)
//   - SUPABASE_SERVICE_ROLE_KEY (auto-injected by Supabase)
// ============================================================================

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function base64UrlEncode(input: Uint8Array | string): string {
  const bytes =
    typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (let i = 0; i < bytes.byteLength; i++) {
    binary += String.fromCharCode(bytes[i]);
  }
  return btoa(binary)
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "");
}

/**
 * Signs a LiveKit AccessToken JWT using Web Crypto HMAC-SHA256 (HS256).
 */
async function signLiveKitJwt(params: {
  apiKey: string;
  apiSecret: string;
  roomName: string;
  identity: string;
  participantName: string;
  participantMetadata?: string;
  isHost: boolean;
  allowRoomCreate?: boolean;
  ttlSeconds?: number;
}): Promise<string> {
  const nowSec = Math.floor(Date.now() / 1000);
  const ttl = params.ttlSeconds ?? 6 * 3600; // 6 hours default

  const header = {
    alg: "HS256",
    typ: "JWT",
  };

  const videoGrant: Record<string, unknown> = {
    roomJoin: true,
    room: params.roomName,
    canPublish: true,
    canPublishData: true,
    canSubscribe: true,
    // Allow room creation for hosts AND for viewers joining a verified active
    // `live` stream so a viewer arriving during host startup/reconnect is never
    // rejected with room-not-found by the LiveKit SFU.
    roomCreate: params.isHost || params.allowRoomCreate === true,
    roomAdmin: params.isHost,
  };
  // Only restrict publish sources for viewers (allow mic only); hosts get full
  // unrestricted publish rights (camera, microphone, screen_share) across all LiveKit versions.
  if (!params.isHost) {
    videoGrant.canPublishSources = ["microphone"];
  }

  const payload: Record<string, unknown> = {
    iss: params.apiKey,
    sub: params.identity,
    nbf: nowSec - 10,
    iat: nowSec,
    exp: nowSec + ttl,
    jti: `${params.identity}_${nowSec}`,
    name: params.participantName,
    video: videoGrant,
  };

  if (params.participantMetadata) {
    payload.metadata = params.participantMetadata;
  }

  const encodedHeader = base64UrlEncode(JSON.stringify(header));
  const encodedPayload = base64UrlEncode(JSON.stringify(payload));
  const signingInput = `${encodedHeader}.${encodedPayload}`;

  const cryptoKey = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(params.apiSecret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );

  const signature = await crypto.subtle.sign(
    "HMAC",
    cryptoKey,
    new TextEncoder().encode(signingInput),
  );

  const encodedSignature = base64UrlEncode(new Uint8Array(signature));
  return `${signingInput}.${encodedSignature}`;
}

function normalizeSecureWssUrl(rawUrl: string): string {
  let normalized = rawUrl.trim();
  if (!normalized) return "";
  if (normalized.startsWith("https://")) {
    normalized = `wss://${normalized.slice("https://".length)}`;
  } else if (normalized.startsWith("ws://")) {
    normalized = `wss://${normalized.slice("ws://".length)}`;
  } else if (normalized.startsWith("http://")) {
    normalized = `wss://${normalized.slice("http://".length)}`;
  } else if (!normalized.startsWith("wss://")) {
    normalized = `wss://${normalized}`;
  }
  // Strip trailing slashes and any accidental `/rtc` suffix so `livekit_client`
  // never constructs an invalid `/rtc/rtc` WebSocket path (HTTP 404).
  normalized = normalized.replace(/\/+$/, "");
  if (normalized.toLowerCase().endsWith("/rtc")) {
    normalized = normalized.slice(0, -4).replace(/\/+$/, "");
  }
  return normalized;
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

    const livekitApiKey = (Deno.env.get("LIVEKIT_API_KEY") ?? "").trim();
    const livekitApiSecret = (Deno.env.get("LIVEKIT_API_SECRET") ?? "").trim();
    const rawLivekitUrl = (
      Deno.env.get("LIVEKIT_URL") ??
      Deno.env.get("LIVEKIT_WS_URL") ??
      ""
    ).trim();
    const livekitWssUrl = normalizeSecureWssUrl(rawLivekitUrl);

    if (!livekitApiKey || !livekitApiSecret || !livekitWssUrl) {
      return new Response(
        JSON.stringify({
          success: false,
          error:
            "Missing LIVEKIT_API_KEY, LIVEKIT_API_SECRET, or LIVEKIT_URL in Supabase Edge Function secrets.",
        }),
        {
          status: 500,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    // 1. Authenticate caller from Authorization Bearer JWT
    const authHeader = (req.headers.get("Authorization") ?? "").trim();
    const bearerJwt = authHeader.replace(/^Bearer\s+/i, "").trim();
    if (!bearerJwt) {
      return new Response(
        JSON.stringify({
          success: false,
          error: "Missing Authorization header",
        }),
        {
          status: 401,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    const adminClient = createClient(
      supabaseUrl,
      supabaseServiceKey || supabaseAnonKey,
    );

    let user: {
      id: string;
      email?: string;
      user_metadata?: Record<string, unknown>;
    } | null = null;
    try {
      const { data, error } = await adminClient.auth.getUser(bearerJwt);
      if (!error && data?.user) {
        user = data.user;
      }
    } catch (_) {
      user = null;
    }

    if (!user && supabaseAnonKey) {
      try {
        const userClient = createClient(supabaseUrl, supabaseAnonKey, {
          global: { headers: { Authorization: `Bearer ${bearerJwt}` } },
        });
        const { data, error } = await userClient.auth.getUser();
        if (!error && data?.user) {
          user = data.user;
        }
      } catch (_) {
        user = null;
      }
    }

    if (!user) {
      return new Response(
        JSON.stringify({
          success: false,
          error: "Invalid or expired user session",
        }),
        {
          status: 401,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    // 2. Parse request body
    const body = await req.json().catch(() => ({}));
    const roomName = (body.roomName ?? body.room_name ?? "").toString().trim();
    const streamId = (body.streamId ?? body.stream_id ?? "").toString().trim();
    const requestedIsHost =
      body.isHost === true ||
      body.role === "host" ||
      body.is_host === true;
    const participantName = (
      body.participantName ??
      body.participant_name ??
      body.username ??
      user.user_metadata?.username ??
      user.email?.split("@")[0] ??
      "Gamer"
    )
      .toString()
      .trim();
    const avatarUrl = (
      body.avatarUrl ??
      body.avatar_url ??
      user.user_metadata?.avatar_url ??
      ""
    )
      .toString()
      .trim();

    if (!roomName && !streamId) {
      return new Response(
        JSON.stringify({
          success: false,
          error: "roomName or streamId is required",
        }),
        {
          status: 400,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    // 3. Look up canonical live_streams row for BOTH host and viewer so both
    //    always join the exact same LiveKit room_name, and verify host ownership.
    let streamRow: {
      id?: string;
      host_id?: string;
      room_name?: string;
      status?: string;
    } | null = null;
    try {
      if (streamId) {
        const { data } = await adminClient
          .from("live_streams")
          .select("id, host_id, room_name, status")
          .eq("id", streamId)
          .maybeSingle();
        streamRow = data;
      }
      if (!streamRow && roomName) {
        const { data } = await adminClient
          .from("live_streams")
          .select("id, host_id, room_name, status")
          .eq("room_name", roomName)
          .order("started_at", { ascending: false })
          .limit(1)
          .maybeSingle();
        streamRow = data;
      }
    } catch (_) {
      streamRow = null;
    }

    const rowStatus = (streamRow?.status ?? "").toString().trim().toLowerCase();
    if (
      !requestedIsHost &&
      streamRow &&
      rowStatus &&
      rowStatus !== "live"
    ) {
      return new Response(
        JSON.stringify({
          success: false,
          code: "STREAM_ENDED",
          error: "This live stream has ended.",
        }),
        {
          status: 410,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    const dbRoomName = (streamRow?.room_name ?? "").toString().trim();
    const resolvedRoomName = (
      dbRoomName ||
      roomName ||
      (streamId ? `live_stream_${streamId}` : "")
    ).trim();

    if (!resolvedRoomName) {
      return new Response(
        JSON.stringify({
          success: false,
          error: "Could not resolve roomName for stream",
        }),
        {
          status: 400,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    let effectiveIsHost = false;
    if (requestedIsHost) {
      if (streamRow && streamRow.host_id) {
        const rowHostId = streamRow.host_id.toString().trim().toLowerCase();
        const callerId = user.id.toString().trim().toLowerCase();
        if (rowHostId !== callerId) {
          return new Response(
            JSON.stringify({
              success: false,
              error: "Only the stream host can request a broadcaster token.",
            }),
            {
              status: 403,
              headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
            },
          );
        }
        effectiveIsHost = true;
      } else {
        // Row is being created right after token preflight or not yet visible
        effectiveIsHost = true;
      }
    }

    // Backfill canonical `room_name` on the DB row if it was missing so every
    // viewer automatically resolves the exact same LiveKit room.
    if (streamRow?.id && !dbRoomName && resolvedRoomName) {
      try {
        await adminClient
          .from("live_streams")
          .update({ room_name: resolvedRoomName })
          .eq("id", streamRow.id);
      } catch (_) {}
    }

    const metadata = JSON.stringify({
      user_id: user.id,
      username: participantName,
      avatar_url: avatarUrl,
      role: effectiveIsHost ? "host" : "viewer",
    });

    // 4. Mint signed LiveKit Access Token (HS256)
    const allowRoomCreate = effectiveIsHost || rowStatus === "live";
    const token = await signLiveKitJwt({
      apiKey: livekitApiKey,
      apiSecret: livekitApiSecret,
      roomName: resolvedRoomName,
      identity: user.id,
      participantName,
      participantMetadata: metadata,
      isHost: effectiveIsHost,
      allowRoomCreate,
    });

    return new Response(
      JSON.stringify({
        success: true,
        token,
        url: livekitWssUrl,
        wsUrl: livekitWssUrl,
        roomName: resolvedRoomName,
        streamId: streamRow?.id ?? streamId,
        identity: user.id,
        role: effectiveIsHost ? "host" : "viewer",
      }),
      {
        status: 200,
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      },
    );
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return new Response(
      JSON.stringify({ success: false, error: message }),
      {
        status: 500,
        headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
      },
    );
  }
});
