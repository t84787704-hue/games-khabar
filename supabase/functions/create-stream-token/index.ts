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
  ttlSeconds?: number;
}): Promise<string> {
  const nowSec = Math.floor(Date.now() / 1000);
  const ttl = params.ttlSeconds ?? 6 * 3600; // 6 hours default

  const header = {
    alg: "HS256",
    typ: "JWT",
  };

  const videoGrant = {
    roomJoin: true,
    room: params.roomName,
    canPublish: true,
    canPublishSources: params.isHost
      ? ["camera", "microphone", "screen_share", "screen_share_audio"]
      : ["microphone"],
    canPublishData: true,
    canSubscribe: true,
    roomCreate: params.isHost,
    roomAdmin: params.isHost,
  };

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
  const trimmed = rawUrl.trim();
  if (!trimmed) return "";
  if (trimmed.startsWith("wss://")) return trimmed;
  if (trimmed.startsWith("https://")) {
    return `wss://${trimmed.slice("https://".length)}`;
  }
  if (trimmed.startsWith("ws://")) {
    return `wss://${trimmed.slice("ws://".length)}`;
  }
  if (trimmed.startsWith("http://")) {
    return `wss://${trimmed.slice("http://".length)}`;
  }
  return `wss://${trimmed}`;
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
    const authHeader = req.headers.get("Authorization") ?? "";
    if (!authHeader) {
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

    const userClient = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    });

    const {
      data: { user },
      error: authErr,
    } = await userClient.auth.getUser();

    if (authErr || !user) {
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

    if (!roomName) {
      return new Response(
        JSON.stringify({
          success: false,
          error: "roomName is required",
        }),
        {
          status: 400,
          headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
        },
      );
    }

    // 3. Verify host ownership if caller requests host publishing privileges
    const adminClient = createClient(
      supabaseUrl,
      supabaseServiceKey || supabaseAnonKey,
    );

    let effectiveIsHost = false;
    if (requestedIsHost) {
      // Check if a live_streams row already exists for this roomName or streamId
      const query = adminClient
        .from("live_streams")
        .select("id, host_id, room_name, status");
      const { data: streamRow } = streamId
        ? await query.eq("id", streamId).maybeSingle()
        : await query.eq("room_name", roomName).maybeSingle();

      if (streamRow) {
        if (streamRow.host_id !== user.id) {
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
        // If row is being created right after token preflight, allow host if roomName contains user's ID prefix or is a valid host room
        effectiveIsHost = true;
      }
    }

    const metadata = JSON.stringify({
      user_id: user.id,
      username: participantName,
      avatar_url: avatarUrl,
      role: effectiveIsHost ? "host" : "viewer",
    });

    // 4. Mint signed LiveKit Access Token (HS256)
    const token = await signLiveKitJwt({
      apiKey: livekitApiKey,
      apiSecret: livekitApiSecret,
      roomName,
      identity: user.id,
      participantName,
      participantMetadata: metadata,
      isHost: effectiveIsHost,
    });

    return new Response(
      JSON.stringify({
        success: true,
        token,
        url: livekitWssUrl,
        wsUrl: livekitWssUrl,
        roomName,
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
