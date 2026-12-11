// ============================================================================
// SUPABASE EDGE FUNCTION: send-push-notification
// File: supabase/functions/send-push-notification/index.ts
//
// Triggered on INSERT into `public.notifications` (or `public.direct_messages` /
// `public.messages`) via Database Webhook or direct `supabase.functions.invoke`.
// Sends high-priority background/terminated push notifications via Firebase
// Cloud Messaging (FCM) HTTP v1 API.
//
// Required Supabase Secrets:
//   - SUPABASE_URL (auto-injected by Supabase)
//   - SUPABASE_SERVICE_ROLE_KEY (auto-injected by Supabase)
//   - FIREBASE_SERVICE_ACCOUNT (full JSON string of Firebase Service Account key)
//     OR individual secrets:
//     FIREBASE_PROJECT_ID, FIREBASE_CLIENT_EMAIL, FIREBASE_PRIVATE_KEY
// ============================================================================

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.39.7";

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

// Short-lived in-memory deduplication set to avoid double-sending if both a
// Database Webhook and client fallback invoke the function for the same row ID.
const recentlySentNotificationIds = new Map<string, number>();
const DEDUP_TTL_MS = 60_000;

function isDuplicateInvocation(key: string): boolean {
  if (!key) return false;
  const now = Date.now();
  for (const [k, ts] of recentlySentNotificationIds.entries()) {
    if (now - ts > DEDUP_TTL_MS) {
      recentlySentNotificationIds.delete(k);
    }
  }
  if (recentlySentNotificationIds.has(key)) {
    return true;
  }
  recentlySentNotificationIds.set(key, now);
  return false;
}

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

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const b64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\\n/g, "")
    .replace(/\s+/g, "");
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

async function getGoogleAccessToken(sa: ServiceAccount): Promise<string> {
  const nowSec = Math.floor(Date.now() / 1000);
  const header = { alg: "RS256", typ: "JWT" };
  const claimSet = {
    iss: sa.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: nowSec,
    exp: nowSec + 3600,
  };

  const unsignedJwt = `${base64UrlEncode(JSON.stringify(header))}.${base64UrlEncode(
    JSON.stringify(claimSet),
  )}`;

  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );

  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    cryptoKey,
    new TextEncoder().encode(unsignedJwt),
  );

  const signedJwt = `${unsignedJwt}.${base64UrlEncode(new Uint8Array(signature))}`;

  const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: signedJwt,
    }),
  });

  if (!tokenRes.ok) {
    const errText = await tokenRes.text();
    throw new Error(`Failed to fetch Google OAuth2 access token: ${errText}`);
  }

  const tokenJson = await tokenRes.json();
  return tokenJson.access_token as string;
}

function loadServiceAccount(): ServiceAccount {
  const rawJson = Deno.env.get("FIREBASE_SERVICE_ACCOUNT");
  if (rawJson && rawJson.trim().length > 0) {
    const parsed = JSON.parse(rawJson);
    return {
      project_id: parsed.project_id,
      client_email: parsed.client_email,
      private_key: parsed.private_key,
    };
  }

  const projectId = Deno.env.get("FIREBASE_PROJECT_ID") ?? "";
  const clientEmail = Deno.env.get("FIREBASE_CLIENT_EMAIL") ?? "";
  const privateKey = (Deno.env.get("FIREBASE_PRIVATE_KEY") ?? "").replace(
    /\\n/g,
    "\n",
  );

  if (!projectId || !clientEmail || !privateKey) {
    throw new Error(
      "Missing FIREBASE_SERVICE_ACCOUNT or FIREBASE_PROJECT_ID/FIREBASE_CLIENT_EMAIL/FIREBASE_PRIVATE_KEY environment variables.",
    );
  }

  return {
    project_id: projectId,
    client_email: clientEmail,
    private_key: privateKey,
  };
}

function stringifyDataMap(
  input: Record<string, unknown>,
): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(input)) {
    if (value === undefined || value === null) continue;
    out[key] =
      typeof value === "string" ? value : JSON.stringify(value);
  }
  return out;
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", {
      headers: {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Headers":
          "authorization, x-client-info, apikey, content-type",
      },
    });
  }

  try {
    const payload = await req.json();
    const table: string = (payload.table ?? "notifications").toString();
    const record: Record<string, unknown> =
      (payload.record as Record<string, unknown>) ?? payload;

    if (!record || typeof record !== "object") {
      return new Response(
        JSON.stringify({ success: false, error: "Empty record payload" }),
        { status: 400, headers: { "Content-Type": "application/json" } },
      );
    }

    const recordId = (record.id ?? "").toString().trim();
    const targetUserId = (
      record.user_id ??
      record.receiver_id ??
      record.recipientUid ??
      record.userId ??
      ""
    )
      .toString()
      .trim();

    if (!targetUserId) {
      return new Response(
        JSON.stringify({
          success: false,
          skipped: true,
          reason: "No target user_id / receiver_id on record",
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }

    const dedupKey = recordId
      ? `${table}:${recordId}:${targetUserId}`
      : "";
    if (dedupKey && isDuplicateInvocation(dedupKey)) {
      return new Response(
        JSON.stringify({
          success: true,
          skipped: true,
          reason: "Duplicate invocation suppressed",
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    const supabase = createClient(supabaseUrl, supabaseServiceKey);

    // 1. Collect all active FCM tokens for targetUserId from:
    //    - public.user_fcm_tokens
    //    - public.users.fcm_token
    //    - public.profiles.fcm_token
    const tokensSet = new Set<string>();

    try {
      const { data: tokenRows } = await supabase
        .from("user_fcm_tokens")
        .select("fcm_token")
        .eq("user_id", targetUserId);
      if (Array.isArray(tokenRows)) {
        for (const r of tokenRows) {
          const t = (r?.fcm_token ?? "").toString().trim();
          if (t) tokensSet.add(t);
        }
      }
    } catch (_) {}

    try {
      const { data: userRow } = await supabase
        .from("users")
        .select("fcm_token")
        .or(`id.eq.${targetUserId},uid.eq.${targetUserId}`)
        .maybeSingle();
      const t = (userRow?.fcm_token ?? "").toString().trim();
      if (t) tokensSet.add(t);
    } catch (_) {}

    try {
      const { data: profileRow } = await supabase
        .from("profiles")
        .select("fcm_token")
        .eq("id", targetUserId)
        .maybeSingle();
      const t = (profileRow?.fcm_token ?? "").toString().trim();
      if (t) tokensSet.add(t);
    } catch (_) {}

    const tokens = Array.from(tokensSet);
    if (tokens.length === 0) {
      return new Response(
        JSON.stringify({
          success: true,
          sent: 0,
          reason: `No FCM token registered for user ${targetUserId}`,
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }

    // 2. Build notification title, body, and data payload
    const senderId = (
      record.sender_id ??
      payload.sender_id ??
      ""
    )
      .toString()
      .trim();
    if (senderId && senderId.toLowerCase() === targetUserId.toLowerCase()) {
      return new Response(
        JSON.stringify({
          success: true,
          skipped: true,
          reason: "Sender equals target recipient",
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }

    const isDirectMessageTable =
      table === "direct_messages" || table === "messages";
    const extraData =
      record.data && typeof record.data === "object"
        ? (record.data as Record<string, unknown>)
        : (payload.data && typeof payload.data === "object"
          ? (payload.data as Record<string, unknown>)
          : {});

    const groupId = (
      record.group_id ??
      extraData.group_id ??
      extraData.groupId ??
      ""
    )
      .toString()
      .trim();
    const groupName = (
      record.group_name ??
      extraData.group_name ??
      extraData.groupName ??
      ""
    )
      .toString()
      .trim();
    const isGroupChat = groupId.length > 0;

    const notifType = (
      record.type ??
      payload.notification_type ??
      (isGroupChat
        ? "group_message"
        : (isDirectMessageTable ? "direct_message" : "general"))
    )
      .toString()
      .trim();

    const senderName = (
      record.sender_name ??
      payload.sender_name ??
      extraData.sender_name ??
      "Gamer"
    )
      .toString()
      .trim();

    const rawBody = (
      record.body ??
      payload.body ??
      record.message ??
      record.text ??
      record.content ??
      "You have a new notification"
    )
      .toString()
      .trim();

    if (
      rawBody === "[[DM_GROUP_SYNC]]" ||
      rawBody.includes("[[DM_GROUP_SYNC]]")
    ) {
      return new Response(
        JSON.stringify({
          success: true,
          skipped: true,
          reason: "Silent group sync packet skipped",
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      );
    }

    const title = (
      record.title ??
      payload.title ??
      (isGroupChat
        ? (groupName || "Group Chat")
        : (isDirectMessageTable ? senderName : "Gamers ID"))
    )
      .toString()
      .trim();
    const body = rawBody;

    const dataPayload = stringifyDataMap({
      ...extraData,
      id: recordId,
      notification_id: recordId,
      user_id: targetUserId,
      sender_id: senderId || extraData.sender_id || "",
      sender_name: senderName,
      sender_avatar: record.sender_avatar ?? extraData.sender_avatar ?? "",
      ...(isGroupChat ? { group_id: groupId, group_name: groupName || title } : {}),
      type: notifType,
      title,
      body,
      click_action: "FLUTTER_NOTIFICATION_CLICK",
    });

    const isChatAlert =
      isDirectMessageTable ||
      isGroupChat ||
      notifType === "direct_message" ||
      notifType === "group_message";
    const androidTag = isGroupChat
      ? `group_${groupId}`
      : (isChatAlert && senderId ? `dm_${senderId}` : undefined);

    // 3. Authenticate with Firebase Cloud Messaging HTTP v1 API
    const serviceAccount = loadServiceAccount();
    const accessToken = await getGoogleAccessToken(serviceAccount);
    const fcmEndpoint = `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;

    let sentCount = 0;
    const staleTokens: string[] = [];
    const results: unknown[] = [];

    for (const token of tokens) {
      const fcmBody = {
        message: {
          token,
          notification: {
            title,
            body,
          },
          data: dataPayload,
          android: {
            priority: "HIGH",
            notification: {
              channel_id: isChatAlert
                ? "chat_messages_channel"
                : "high_importance_channel",
              ...(androidTag ? { tag: androidTag } : {}),
              sound: "default",
              default_vibrate_timings: true,
              default_light_settings: true,
              notification_priority: "PRIORITY_MAX",
              visibility: "PUBLIC",
              click_action: "FLUTTER_NOTIFICATION_CLICK",
            },
          },
          apns: {
            headers: {
              "apns-priority": "10",
            },
            payload: {
              aps: {
                alert: {
                  title,
                  body,
                },
                sound: "default",
                badge: 1,
              },
            },
          },
        },
      };

      const res = await fetch(fcmEndpoint, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${accessToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(fcmBody),
      });

      const resJson = await res.json().catch(() => ({}));
      if (res.ok) {
        sentCount++;
        results.push({ token: `${token.slice(0, 12)}...`, status: "sent" });
      } else {
        const errCode =
          resJson?.error?.details?.[0]?.errorCode ??
          resJson?.error?.status ??
          "";
        results.push({
          token: `${token.slice(0, 12)}...`,
          status: "failed",
          error: errCode || resJson,
        });
        if (errCode === "UNREGISTERED" || errCode === "INVALID_ARGUMENT") {
          staleTokens.push(token);
        }
      }
    }

    // 4. Clean up any unregistered/expired FCM tokens automatically
    if (staleTokens.length > 0) {
      for (const badToken of staleTokens) {
        try {
          await supabase
            .from("user_fcm_tokens")
            .delete()
            .eq("fcm_token", badToken);
        } catch (_) {}
      }
    }

    return new Response(
      JSON.stringify({
        success: true,
        sent: sentCount,
        totalTokens: tokens.length,
        results,
      }),
      { status: 200, headers: { "Content-Type": "application/json" } },
    );
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return new Response(
      JSON.stringify({ success: false, error: message }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }
});
