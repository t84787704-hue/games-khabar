// ============================================================================
// SUPABASE EDGE FUNCTION: send-push-notification
// File: supabase/functions/send-push-notification/index.ts
//
// Triggered on INSERT into `public.direct_messages` (via `notify_on_direct_message()`),
// `public.messages`, or `public.notifications` (via `trigger_send_push_notification()`),
// or invoked directly from the client.
//
// Sends BOTH a visible FCM `notification` payload (`title` + `body`) AND a
// full `data` payload (`type`, `sender_id`, `receiver_id`, `message_id`, etc.)
// via Firebase Cloud Messaging (FCM) HTTP v1 API, automatically cleans up
// invalid/unregistered tokens, and logs clear delivery results.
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

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-push-webhook-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "application/json",
    },
  });
}

function timingSafeEqual(a: string, b: string): boolean {
  const aBytes = new TextEncoder().encode(a);
  const bBytes = new TextEncoder().encode(b);
  const maxLen = Math.max(aBytes.length, bBytes.length);
  let diff = aBytes.length ^ bBytes.length;
  for (let i = 0; i < maxLen; i++) {
    diff |= (aBytes[i] ?? 0) ^ (bBytes[i] ?? 0);
  }
  return diff === 0;
}

// Short-lived in-memory deduplication maps to avoid double-sending when both a
// Postgres trigger / Database Webhook and client fallback invoke this function
// for the same row ID — WITHOUT suppressing a second call if the first call
// fails or finds zero tokens.
const recentlySentNotificationIds = new Map<string, number>();
const inFlightNotificationDeliveries = new Map<string, Promise<boolean>>();
const DEDUP_TTL_MS = 60_000;

function pruneExpiredDedupEntries(now = Date.now()): void {
  for (const [k, ts] of recentlySentNotificationIds.entries()) {
    if (now - ts > DEDUP_TTL_MS) {
      recentlySentNotificationIds.delete(k);
    }
  }
}

function hasRecentlyDelivered(key: string): boolean {
  if (!key) return false;
  pruneExpiredDedupEntries();
  return recentlySentNotificationIds.has(key);
}

function markDelivered(key: string): void {
  if (!key) return;
  pruneExpiredDedupEntries();
  recentlySentNotificationIds.set(key, Date.now());
}

const UUID_REGEX =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SAFE_ID_REGEX = /^[a-zA-Z0-9._:@-]+$/;
const DB_WEBHOOK_OPS = new Set(["INSERT", "UPDATE", "DELETE"]);

function isUuid(val: string): boolean {
  return UUID_REGEX.test(val.trim());
}

function isSafeFilterId(val: string): boolean {
  const s = val.trim();
  return s.length > 0 && s.length <= 128 && SAFE_ID_REGEX.test(s);
}

// Decodes Gamers ID's embedded chat metadata suffix:
// `\u200B\u2063[[GM_META:<base64-utf8-json>]]\u2063\u200B`
interface DecodedChatMeta {
  cleanMessage: string;
  meta: Record<string, unknown>;
}

function decodeEmbeddedChatMetadata(rawInput: string): DecodedChatMeta {
  const raw = rawInput ?? "";
  if (!raw) return { cleanMessage: "", meta: {} };

  const markerRegex =
    /(?:\u200B\u2063)?\[\[GM_META:([A-Za-z0-9+/=_-]+)\]\](?:\u2063\u200B)?/;
  const match = raw.match(markerRegex);
  if (!match) {
    return { cleanMessage: raw.trim(), meta: {} };
  }

  const cleanMessage = raw.replace(markerRegex, "").trim();
  let meta: Record<string, unknown> = {};
  try {
    const b64 = match[1].replace(/-/g, "+").replace(/_/g, "/");
    const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
    const binary = atob(padded);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    const jsonStr = new TextDecoder().decode(bytes);
    const parsed = JSON.parse(jsonStr);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      meta = parsed as Record<string, unknown>;
    }
  } catch (_) {
    meta = {};
  }
  return { cleanMessage, meta };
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
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(rawJson) as Record<string, unknown>;
    } catch (_) {
      throw new Error(
        "FIREBASE_SERVICE_ACCOUNT is set but contains invalid JSON.",
      );
    }
    const projectId = nonEmptyString(parsed.project_id);
    const clientEmail = nonEmptyString(parsed.client_email);
    const privateKey = nonEmptyString(parsed.private_key).replace(/\\n/g, "\n");
    if (!projectId || !clientEmail || !privateKey) {
      throw new Error(
        "FIREBASE_SERVICE_ACCOUNT JSON is missing required project_id, client_email, or private_key fields.",
      );
    }
    return {
      project_id: projectId,
      client_email: clientEmail,
      private_key: privateKey,
    };
  }

  const projectId = Deno.env.get("FIREBASE_PROJECT_ID")?.trim() ?? "";
  const clientEmail = Deno.env.get("FIREBASE_CLIENT_EMAIL")?.trim() ?? "";
  const privateKey = (Deno.env.get("FIREBASE_PRIVATE_KEY") ?? "")
    .trim()
    .replace(/\\n/g, "\n");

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
    out[key] = typeof value === "string" ? value : JSON.stringify(value);
  }
  return out;
}

function nonEmptyString(val: unknown): string {
  if (val === undefined || val === null) return "";
  return String(val).trim();
}

function extractFcmErrorCode(resJson: Record<string, unknown>): string {
  const errObj =
    resJson?.error && typeof resJson.error === "object"
      ? (resJson.error as Record<string, unknown>)
      : null;
  if (!errObj) return "";

  const details = Array.isArray(errObj.details) ? errObj.details : [];
  for (const entry of details) {
    if (entry && typeof entry === "object") {
      const code = nonEmptyString(
        (entry as Record<string, unknown>).errorCode,
      );
      if (code) return code;
    }
  }
  return nonEmptyString(errObj.status);
}

// Only classify confirmed unregistered/missing FCM tokens as stale — NEVER
// treat generic payload INVALID_ARGUMENT errors as stale tokens.
function isInvalidOrUnregisteredFcmError(
  httpStatus: number,
  errCode: string,
  errMessage: string,
): boolean {
  const upperCode = errCode.toUpperCase();
  const lowerMsg = errMessage.toLowerCase();
  if (upperCode === "UNREGISTERED" || upperCode === "NOT_FOUND") {
    return true;
  }
  if (
    httpStatus === 404 ||
    lowerMsg.includes("requested entity was not found")
  ) {
    return true;
  }
  if (
    lowerMsg.includes("not a valid fcm registration token") ||
    lowerMsg.includes("registration token is not a valid")
  ) {
    return true;
  }
  return false;
}

serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }

  let dedupKey = "";
  let resolveInFlight: ((delivered: boolean) => void) | null = null;
  let ownsInFlight = false;

  const finishInFlight = (delivered: boolean): void => {
    if (!ownsInFlight) return;
    ownsInFlight = false;
    if (dedupKey) {
      if (delivered) {
        markDelivered(dedupKey);
      }
      inFlightNotificationDeliveries.delete(dedupKey);
    }
    if (resolveInFlight) {
      const fn = resolveInFlight;
      resolveInFlight = null;
      fn(delivered);
    }
  };

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL")?.trim() ?? "";
    const supabaseServiceKey =
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim() ?? "";
    if (!supabaseUrl || !supabaseServiceKey) {
      return jsonResponse(
        {
          success: false,
          error: "Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY secret",
        },
        500,
      );
    }
    const supabase = createClient(supabaseUrl, supabaseServiceKey);

    // Authenticate caller: accept either
    //  (a) matching internal webhook secret (`x-push-webhook-secret`),
    //  (b) matching `SUPABASE_SERVICE_ROLE_KEY` bearer token, or
    //  (c) valid authenticated Supabase user JWT (`supabase.auth.getUser`).
    const expectedWebhookSecret =
      Deno.env.get("PUSH_WEBHOOK_SECRET")?.trim() ?? "";
    const providedWebhookSecret =
      req.headers.get("x-push-webhook-secret")?.trim() ?? "";
    const rawAuthHeader = req.headers.get("authorization")?.trim() ?? "";
    const bearerToken = rawAuthHeader.toLowerCase().startsWith("bearer ")
      ? rawAuthHeader.slice(7).trim()
      : "";

    const isWebhookAuthorized =
      expectedWebhookSecret.length > 0 &&
      providedWebhookSecret.length > 0 &&
      timingSafeEqual(providedWebhookSecret, expectedWebhookSecret);
    const isServiceRoleAuthorized =
      bearerToken.length > 0 &&
      timingSafeEqual(bearerToken, supabaseServiceKey);

    let authenticatedUserId = "";
    if (!isWebhookAuthorized && !isServiceRoleAuthorized) {
      if (!bearerToken || bearerToken.startsWith("sb_publishable_")) {
        console.warn(
          "[send-push-notification] Unauthorized request: missing valid JWT or webhook secret",
        );
        return jsonResponse(
          {
            success: false,
            error: "Unauthorized: missing valid user JWT or webhook secret",
          },
          401,
        );
      }
      const { data: authData, error: authErr } =
        await supabase.auth.getUser(bearerToken);
      if (authErr || !authData?.user?.id) {
        console.warn("[send-push-notification] Invalid caller JWT:", {
          error: authErr?.message ?? "No user in token",
        });
        return jsonResponse(
          { success: false, error: "Unauthorized: invalid caller JWT" },
          401,
        );
      }
      authenticatedUserId = authData.user.id;
    }

    const payload = await req.json();
    const record: Record<string, unknown> =
      payload?.record && typeof payload.record === "object"
        ? (payload.record as Record<string, unknown>)
        : (payload as Record<string, unknown>);

    if (!record || typeof record !== "object") {
      console.warn("[send-push-notification] Empty record payload rejected");
      return jsonResponse(
        { success: false, error: "Empty record payload" },
        400,
      );
    }

    const explicitTable = nonEmptyString(payload?.table).toLowerCase();
    const payloadTopType = nonEmptyString(payload?.type);
    const payloadNotifType = nonEmptyString(
      payload?.notification_type ??
        (!DB_WEBHOOK_OPS.has(payloadTopType.toUpperCase())
          ? payloadTopType
          : ""),
    );
    const recordType = nonEmptyString(record.type);
    const effectiveExplicitType = (recordType || payloadNotifType).toLowerCase();

    const looksLikeDirectMessageRow =
      effectiveExplicitType === "direct_message" ||
      effectiveExplicitType === "group_message" ||
      ((nonEmptyString(record.receiver_id).length > 0 ||
        nonEmptyString(payload?.receiver_id).length > 0) &&
        (nonEmptyString(record.sender_id).length > 0 ||
          nonEmptyString(payload?.sender_id).length > 0) &&
        nonEmptyString(record.user_id).length === 0 &&
        nonEmptyString(record.title).length === 0);

    const isDirectMessageTable =
      explicitTable === "direct_messages" ||
      explicitTable === "messages" ||
      looksLikeDirectMessageRow;

    const table = isDirectMessageTable
      ? "direct_messages"
      : (explicitTable || "notifications");

    const recordId = isDirectMessageTable
      ? nonEmptyString(
          record.message_id ??
            payload?.message_id ??
            record.id ??
            payload?.id,
        )
      : nonEmptyString(
          record.id ??
            payload?.id ??
            record.message_id ??
            payload?.message_id,
        );
    const targetUserId = nonEmptyString(
      isDirectMessageTable
        ? (record.receiver_id ??
            payload?.receiver_id ??
            record.user_id ??
            payload?.user_id ??
            record.userId)
        : (record.user_id ??
            record.receiver_id ??
            payload?.user_id ??
            payload?.receiver_id ??
            record.userId),
    );

    if (!targetUserId) {
      console.warn(
        "[send-push-notification] Skipped: missing user_id/receiver_id",
        { table, recordId },
      );
      return jsonResponse({
        success: false,
        skipped: true,
        reason: "No target user_id / receiver_id on record",
      });
    }

    const senderId = nonEmptyString(
      record.sender_id ??
        payload?.sender_id ??
        (record.data && typeof record.data === "object"
          ? (record.data as Record<string, unknown>).sender_id
          : "") ??
        (payload?.data && typeof payload.data === "object"
          ? (payload.data as Record<string, unknown>).sender_id
          : ""),
    );

    // For client-originated DM/group pushes, verify caller owns senderId (or is admin)
    if (authenticatedUserId && isDirectMessageTable && senderId) {
      const callerAliases = new Set<string>([
        authenticatedUserId.toLowerCase(),
      ]);
      let callerIsAdmin = false;
      if (!callerAliases.has(senderId.toLowerCase())) {
        try {
          const { data: callerRows } = await supabase
            .from("users")
            .select("id, uid, is_admin")
            .or(`id.eq.${authenticatedUserId},uid.eq.${authenticatedUserId}`)
            .limit(3);
          if (Array.isArray(callerRows)) {
            for (const row of callerRows) {
              const rId = nonEmptyString(row?.id).toLowerCase();
              const rUid = nonEmptyString(row?.uid).toLowerCase();
              if (rId) callerAliases.add(rId);
              if (rUid) callerAliases.add(rUid);
              if (row?.is_admin === true) callerIsAdmin = true;
            }
          }
        } catch (_) {}
      }
      if (!callerIsAdmin && !callerAliases.has(senderId.toLowerCase())) {
        console.warn("[send-push-notification] Sender mismatch rejected", {
          authenticatedUserId,
          senderId,
        });
        return jsonResponse(
          { success: false, error: "Forbidden: sender_id does not match caller" },
          403,
        );
      }
    }

    if (senderId && senderId.toLowerCase() === targetUserId.toLowerCase()) {
      console.log("[send-push-notification] Skipped self-message", {
        table,
        recordId,
        senderId,
      });
      return jsonResponse({
        success: true,
        skipped: true,
        reason: "Sender equals target recipient",
      });
    }

    // Decode any embedded [[GM_META:...]] metadata from raw direct_messages rows
    const rawMessageField = nonEmptyString(
      record.body ??
        payload?.body ??
        record.message ??
        payload?.message ??
        record.text ??
        record.content,
    );
    const decodedMeta = decodeEmbeddedChatMetadata(rawMessageField);
    const cleanDecodedText = decodedMeta.cleanMessage;
    const embeddedMeta = decodedMeta.meta;

    // Skip silent group metadata sync packets
    if (
      cleanDecodedText === "[[DM_GROUP_SYNC]]" ||
      cleanDecodedText.includes("[[DM_GROUP_SYNC]]") ||
      (embeddedMeta.grp_sync &&
        typeof embeddedMeta.grp_sync === "object" &&
        cleanDecodedText.length === 0)
    ) {
      console.log("[send-push-notification] Skipped silent group sync row", {
        recordId,
      });
      return jsonResponse({
        success: true,
        skipped: true,
        reason: "Silent group sync packet skipped",
      });
    }

    // Deduplicate concurrent DB trigger + client fallback invocations for the same row.
    // Wait for any in-flight delivery on the same key and only suppress if that delivery
    // actually succeeded (sentCount > 0) — so a 0-token or failed first call never drops
    // a valid second call carrying richer recipient_aliases / group_name.
    dedupKey = recordId
      ? `${table}:${recordId}:${targetUserId.toLowerCase()}`
      : "";
    if (dedupKey) {
      if (hasRecentlyDelivered(dedupKey)) {
        console.log("[send-push-notification] Duplicate invocation suppressed", {
          dedupKey,
        });
        return jsonResponse({
          success: true,
          skipped: true,
          reason: "Duplicate invocation suppressed",
        });
      }
      const existingInFlight = inFlightNotificationDeliveries.get(dedupKey);
      if (existingInFlight) {
        const priorDelivered = await existingInFlight.catch(() => false);
        if (priorDelivered || hasRecentlyDelivered(dedupKey)) {
          console.log(
            "[send-push-notification] Duplicate invocation suppressed after in-flight delivery",
            { dedupKey },
          );
          return jsonResponse({
            success: true,
            skipped: true,
            reason: "Duplicate invocation suppressed",
          });
        }
      }
      const deliveryPromise = new Promise<boolean>((resolve) => {
        resolveInFlight = resolve;
      });
      inFlightNotificationDeliveries.set(dedupKey, deliveryPromise);
      ownsInFlight = true;
    }

    // 1. Resolve all recipient alias IDs (users.id, users.uid, profiles.id, plus
    //    any caller-supplied recipient_aliases) so FCM tokens are found even if
    //    direct_messages.receiver_id uses users.id while user_fcm_tokens uses auth.uid().
    const candidateTargetIds = new Set<string>([targetUserId]);
    const rawAliases = [
      ...(Array.isArray(payload?.recipient_aliases)
        ? payload.recipient_aliases
        : []),
      ...(Array.isArray(record.recipient_aliases)
        ? record.recipient_aliases
        : []),
    ];
    for (const alias of rawAliases) {
      const s = nonEmptyString(alias);
      if (s) candidateTargetIds.add(s);
    }

    const tokensSet = new Set<string>();

    // 1a. Resolve aliases & fcm_token from `public.users`
    try {
      const orFilters: string[] = [];
      for (const id of candidateTargetIds) {
        if (!isSafeFilterId(id)) continue;
        if (isUuid(id)) {
          orFilters.push(`id.eq.${id}`, `uid.eq.${id}`);
        } else {
          orFilters.push(`uid.eq.${id}`);
        }
      }
      if (orFilters.length > 0) {
        let { data: userRows, error: userErr } = await supabase
          .from("users")
          .select("id, uid, fcm_token")
          .or(orFilters.join(","));
        if (userErr) {
          const uuidOnly = Array.from(candidateTargetIds).filter(isUuid);
          if (uuidOnly.length > 0) {
            const fallbackRes = await supabase
              .from("users")
              .select("id, fcm_token")
              .in("id", uuidOnly);
            userRows = fallbackRes.data;
          }
        }
        if (Array.isArray(userRows)) {
          for (const row of userRows) {
            const rowId = nonEmptyString(row?.id);
            const rowUid = nonEmptyString(row?.uid);
            const tok = nonEmptyString(row?.fcm_token);
            if (rowId) candidateTargetIds.add(rowId);
            if (rowUid) candidateTargetIds.add(rowUid);
            if (tok) tokensSet.add(tok);
          }
        }
      }
    } catch (e) {
      console.warn("[send-push-notification] users token lookup note:", e);
    }

    // Guard against cross-alias self-messages (e.g. sender auth.uid() == recipient users.uid)
    if (senderId) {
      const senderLower = senderId.toLowerCase();
      for (const candidateId of candidateTargetIds) {
        if (candidateId.toLowerCase() === senderLower) {
          console.log(
            "[send-push-notification] Skipped cross-alias self-message",
            { senderId, targetUserId },
          );
          finishInFlight(false);
          return jsonResponse({
            success: true,
            skipped: true,
            reason: "Sender alias matches target recipient",
          });
        }
      }
    }

    const allCandidateIds = Array.from(candidateTargetIds);
    const uuidCandidateIds = allCandidateIds.filter(isUuid);

    // 1b. Collect multi-device tokens from `public.user_fcm_tokens`
    try {
      if (uuidCandidateIds.length > 0) {
        const { data: tokenRows } = await supabase
          .from("user_fcm_tokens")
          .select("fcm_token")
          .in("user_id", uuidCandidateIds);
        if (Array.isArray(tokenRows)) {
          for (const r of tokenRows) {
            const t = nonEmptyString(r?.fcm_token);
            if (t) tokensSet.add(t);
          }
        }
      }
    } catch (e) {
      console.warn(
        "[send-push-notification] user_fcm_tokens lookup note:",
        e,
      );
    }

    // 1c. Collect fallback token from `public.profiles`
    try {
      if (uuidCandidateIds.length > 0) {
        const { data: profileRows } = await supabase
          .from("profiles")
          .select("id, fcm_token")
          .in("id", uuidCandidateIds);
        if (Array.isArray(profileRows)) {
          for (const r of profileRows) {
            const t = nonEmptyString(r?.fcm_token);
            if (t) tokensSet.add(t);
          }
        }
      }
    } catch (e) {
      console.warn("[send-push-notification] profiles token lookup note:", e);
    }

    const tokens = Array.from(tokensSet);
    console.log("[send-push-notification] Token lookup complete", {
      table,
      recordId,
      senderId,
      receiverId: targetUserId,
      checkedUserIds: allCandidateIds,
      tokenCount: tokens.length,
    });

    if (tokens.length === 0) {
      finishInFlight(false);
      return jsonResponse({
        success: true,
        sent: 0,
        reason: `No FCM token registered for user ${targetUserId}`,
        checkedUserIds: allCandidateIds,
      });
    }

    // 2. Build notification title, body, and data payload
    const extraData =
      record.data && typeof record.data === "object"
        ? (record.data as Record<string, unknown>)
        : payload?.data && typeof payload.data === "object"
          ? (payload.data as Record<string, unknown>)
          : {};

    const groupId = nonEmptyString(
      record.group_id ??
        payload?.group_id ??
        extraData.group_id ??
        extraData.groupId ??
        embeddedMeta.grp_id,
    );
    const groupMessageId = nonEmptyString(
      record.group_message_id ??
        payload?.group_message_id ??
        extraData.group_message_id ??
        extraData.groupMessageId ??
        embeddedMeta.grp_msg_id,
    );
    const groupName = nonEmptyString(
      record.group_name ??
        payload?.group_name ??
        extraData.group_name ??
        extraData.groupName ??
        embeddedMeta.grp_name,
    );
    const isGroupChat = groupId.length > 0;
    const isSystemMessage =
      Boolean(record.is_system_message) ||
      Boolean(payload?.is_system_message) ||
      Boolean(embeddedMeta.sys);

    const isPlaceholderUserName = (value: unknown): boolean => {
      const s = nonEmptyString(value);
      if (!s) return true;
      const lower = s.toLowerCase();
      if (
        lower === "gamer" ||
        lower === "player" ||
        lower === "user" ||
        lower === "unknown" ||
        lower === "someone" ||
        lower === "null" ||
        lower === "undefined"
      ) {
        return true;
      }
      if (/^user[_-]?[a-f0-9]{4,}$/i.test(s)) return true;
      if (/^gamer[_-]?[a-f0-9]{4,}$/i.test(s)) return true;
      if (isUuid(s)) return true;
      return false;
    };

    const pickRealName = (...candidates: unknown[]): string => {
      for (const candidate of candidates) {
        const clean = nonEmptyString(candidate);
        if (clean && !isPlaceholderUserName(clean)) {
          return clean;
        }
      }
      return "";
    };

    let senderName = pickRealName(
      record.sender_name,
      payload?.sender_name,
      extraData.sender_name,
      embeddedMeta.s_name,
    );
    let senderAvatar = nonEmptyString(
      record.sender_avatar ??
        extraData.sender_avatar ??
        embeddedMeta.s_avt,
    );

    // Always resolve sender's real display name / username & avatar from
    // `profiles` FIRST, then `users`, then `auth.users` metadata whenever
    // `senderId` is present and the provided name is empty or a generated
    // placeholder like "User_bb2b0".
    if (senderId && (!senderName || !senderAvatar)) {
      const senderCandidateUuids = new Set<string>();
      if (isUuid(senderId)) senderCandidateUuids.add(senderId);

      // Step A: Look up `public.profiles` first (authoritative real profile names)
      // Uses select("*") so missing optional columns (e.g. full_name vs display_name)
      // never fail the PostgREST query.
      if (isUuid(senderId)) {
        try {
          const { data: senderProfileRow } = await supabase
            .from("profiles")
            .select("*")
            .eq("id", senderId)
            .maybeSingle();
          if (senderProfileRow) {
            const pRow = senderProfileRow as Record<string, unknown>;
            const lookedUpName = pickRealName(
              pRow.display_name,
              pRow.full_name,
              pRow.username,
              pRow.name,
            );
            const lookedUpAvatar = nonEmptyString(
              pRow.avatar_url ?? pRow.photo_url,
            );
            if (!senderName && lookedUpName) senderName = lookedUpName;
            if (!senderAvatar && lookedUpAvatar) senderAvatar = lookedUpAvatar;
          }
        } catch (_) {}
      }

      // Step B: Look up `public.users` (and discover linked auth/profile UUIDs)
      if ((!senderName || !senderAvatar) && isSafeFilterId(senderId)) {
        try {
          const senderFilter = isUuid(senderId)
            ? `id.eq.${senderId},uid.eq.${senderId}`
            : `uid.eq.${senderId}`;
          const { data: senderUserRow } = await supabase
            .from("users")
            .select("*")
            .or(senderFilter)
            .limit(1)
            .maybeSingle();
          if (senderUserRow) {
            const uRow = senderUserRow as Record<string, unknown>;
            const uId = nonEmptyString(uRow.id);
            const uUid = nonEmptyString(uRow.uid);
            if (isUuid(uId)) senderCandidateUuids.add(uId);
            if (isUuid(uUid)) senderCandidateUuids.add(uUid);

            const lookedUpName = pickRealName(
              uRow.display_name,
              uRow.full_name,
              uRow.username,
              uRow.name,
            );
            const lookedUpAvatar = nonEmptyString(
              uRow.avatar_url ?? uRow.photo_url,
            );
            if (!senderName && lookedUpName) senderName = lookedUpName;
            if (!senderAvatar && lookedUpAvatar) senderAvatar = lookedUpAvatar;
          }
        } catch (_) {}
      }

      // Step C: If `users` revealed an alternate UUID, re-check `public.profiles`
      if ((!senderName || !senderAvatar) && senderCandidateUuids.size > 0) {
        try {
          const { data: altProfiles } = await supabase
            .from("profiles")
            .select("*")
            .in("id", Array.from(senderCandidateUuids))
            .limit(3);
          if (Array.isArray(altProfiles)) {
            for (const rawProfile of altProfiles) {
              const p = (rawProfile ?? {}) as Record<string, unknown>;
              const lookedUpName = pickRealName(
                p.display_name,
                p.full_name,
                p.username,
                p.name,
              );
              const lookedUpAvatar = nonEmptyString(
                p.avatar_url ?? p.photo_url,
              );
              if (!senderName && lookedUpName) senderName = lookedUpName;
              if (!senderAvatar && lookedUpAvatar) senderAvatar = lookedUpAvatar;
              if (senderName && senderAvatar) break;
            }
          }
        } catch (_) {}
      }

      // Step D: Final fallback to Supabase Auth user metadata (never falls back to "User_xxxxx")
      if (!senderName && senderCandidateUuids.size > 0) {
        for (const candidateUuid of senderCandidateUuids) {
          try {
            const { data: authRes } =
              await supabase.auth.admin.getUserById(candidateUuid);
            const meta = authRes?.user?.user_metadata ?? {};
            const authName = pickRealName(
              meta.display_name,
              meta.username,
              meta.full_name,
              meta.name,
            );
            if (authName) {
              senderName = authName;
              break;
            }
          } catch (_) {}
        }
      }
    }

    if (!senderName) {
      senderName = "Gamer";
    }

    const notifType = nonEmptyString(
      isGroupChat
        ? "group_message"
        : isDirectMessageTable
          ? "direct_message"
          : (recordType || payloadNotifType || "general"),
    );

    const explicitBodyProvided =
      nonEmptyString(record.body ?? payload?.body).length > 0;
    const messageType = nonEmptyString(
      record.message_type ?? embeddedMeta.type,
    ).toLowerCase();
    const hasAudio =
      messageType === "audio" ||
      nonEmptyString(record.audio_url).length > 0 ||
      nonEmptyString(embeddedMeta.aud).length > 0;
    const hasImage =
      messageType === "image" ||
      nonEmptyString(record.image_url).length > 0 ||
      nonEmptyString(embeddedMeta.img).length > 0;

    let cleanBody = cleanDecodedText;
    if (isDirectMessageTable && !explicitBodyProvided) {
      if (hasAudio) {
        cleanBody = "🎤 Voice message";
      } else if (hasImage) {
        cleanBody =
          !cleanBody ||
          cleanBody === "📷 Photo" ||
          cleanBody.startsWith("http://") ||
          cleanBody.startsWith("https://")
            ? "📷 Photo"
            : `📷 ${cleanBody}`;
      } else if (!cleanBody) {
        cleanBody = "Sent you a message";
      }
      if (
        isGroupChat &&
        !isSystemMessage &&
        !cleanBody.startsWith(`${senderName}: `)
      ) {
        cleanBody = `${senderName}: ${cleanBody}`;
      }
    } else if (!cleanBody) {
      cleanBody = isDirectMessageTable
        ? "Sent you a message"
        : "You have a new notification";
    }

    const rawTitleCandidate = nonEmptyString(record.title ?? payload?.title);
    const title = isGroupChat
      ? (rawTitleCandidate && !isPlaceholderUserName(rawTitleCandidate)
          ? rawTitleCandidate
          : groupName || "Group Chat")
      : (isDirectMessageTable || notifType === "direct_message")
        ? (!isPlaceholderUserName(rawTitleCandidate)
            ? rawTitleCandidate
            : senderName)
        : (rawTitleCandidate && !isPlaceholderUserName(rawTitleCandidate)
            ? rawTitleCandidate
            : senderName !== "Gamer"
              ? senderName
              : "Gamers ID");
    const body = cleanBody;

    const isReactionAlert =
      notifType === "message_reaction" ||
      notifType === "group_message_reaction" ||
      extraData.is_reaction === true ||
      extraData.is_reaction === "true";

    const isChatAlert =
      isDirectMessageTable ||
      isGroupChat ||
      isReactionAlert ||
      notifType === "direct_message" ||
      notifType === "group_message";

    const dataPayload = stringifyDataMap({
      ...extraData,
      id: recordId,
      notification_id: recordId,
      user_id: targetUserId,
      sender_id: senderId || extraData.sender_id || "",
      sender_name: senderName,
      sender_avatar: senderAvatar,
      ...(isChatAlert
        ? {
            message_id: recordId,
            receiver_id: targetUserId,
          }
        : {}),
      ...(isGroupChat
        ? {
            group_id: groupId,
            group_name: groupName || title,
            ...(groupMessageId ? { group_message_id: groupMessageId } : {}),
          }
        : {}),
      type: notifType,
      title,
      body,
      click_action: "FLUTTER_NOTIFICATION_CLICK",
    });

    // Reaction alerts intentionally use a unique per-event tag so Android shows
    // a separate new notification instead of collapsing onto the last SMS alert.
    const androidTag = isReactionAlert
      ? `dm_react_${recordId || Date.now()}`
      : isGroupChat
        ? `group_${groupId}`
        : isChatAlert && senderId
          ? `dm_${senderId}`
          : undefined;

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
          // Visible notification payload ensures Android/iOS OS displays the alert
          // reliably in background and completely terminated states.
          notification: {
            title,
            body,
          },
          // Data payload carries type="direct_message", sender_id, receiver_id,
          // and message_id for foreground handling & exact chat deep-linking on tap.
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
              "apns-push-type": "alert",
            },
            payload: {
              aps: {
                alert: {
                  title,
                  body,
                },
                sound: "default",
                badge: 1,
                "mutable-content": 1,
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
      const maskedToken = `${token.slice(0, 12)}...`;
      if (res.ok) {
        sentCount++;
        const fcmMessageName = nonEmptyString(resJson?.name);
        results.push({
          token: maskedToken,
          status: "sent",
          fcmMessageName,
        });
        console.log("[send-push-notification] FCM sent", {
          type: notifType,
          messageId: recordId,
          senderId,
          receiverId: targetUserId,
          token: maskedToken,
          fcmMessageName,
        });
      } else {
        const errCode = extractFcmErrorCode(
          (resJson ?? {}) as Record<string, unknown>,
        );
        const errMessage = nonEmptyString(resJson?.error?.message);
        const shouldRemove = isInvalidOrUnregisteredFcmError(
          res.status,
          errCode,
          errMessage,
        );
        results.push({
          token: maskedToken,
          status: "failed",
          httpStatus: res.status,
          error: errCode || errMessage || resJson,
          cleanedUp: shouldRemove,
        });
        console.error("[send-push-notification] FCM delivery failed", {
          type: notifType,
          messageId: recordId,
          senderId,
          receiverId: targetUserId,
          token: maskedToken,
          httpStatus: res.status,
          errCode,
          errMessage,
          willDeleteToken: shouldRemove,
        });
        if (shouldRemove) {
          staleTokens.push(token);
        }
      }
    }

    // 4. Clean up confirmed invalid/unregistered FCM tokens from all token stores
    //    checking PostgREST `{ error }` on each mutation.
    let cleanedUpTokensCount = 0;
    if (staleTokens.length > 0) {
      for (const badToken of staleTokens) {
        const maskedBad = `${badToken.slice(0, 12)}...`;
        let anyStoreCleaned = false;
        try {
          const { error: tokErr } = await supabase
            .from("user_fcm_tokens")
            .delete()
            .eq("fcm_token", badToken);
          if (tokErr) {
            console.warn(
              "[send-push-notification] user_fcm_tokens cleanup error:",
              { token: maskedBad, error: tokErr.message },
            );
          } else {
            anyStoreCleaned = true;
          }

          const { error: usersErr } = await supabase
            .from("users")
            .update({ fcm_token: null })
            .eq("fcm_token", badToken);
          if (usersErr) {
            console.warn("[send-push-notification] users cleanup error:", {
              token: maskedBad,
              error: usersErr.message,
            });
          } else {
            anyStoreCleaned = true;
          }

          const { error: profilesErr } = await supabase
            .from("profiles")
            .update({ fcm_token: null })
            .eq("fcm_token", badToken);
          if (profilesErr) {
            console.warn("[send-push-notification] profiles cleanup error:", {
              token: maskedBad,
              error: profilesErr.message,
            });
          } else {
            anyStoreCleaned = true;
          }

          if (anyStoreCleaned) {
            cleanedUpTokensCount++;
          }
        } catch (cleanupErr) {
          console.warn(
            "[send-push-notification] Token cleanup exception:",
            cleanupErr,
          );
        }
      }
      console.log("[send-push-notification] Cleaned up stale FCM tokens", {
        cleanedUpTokensCount,
      });
    }

    finishInFlight(sentCount > 0);

    console.log("[send-push-notification] Delivery summary", {
      type: notifType,
      messageId: recordId,
      senderId,
      receiverId: targetUserId,
      sent: sentCount,
      failed: tokens.length - sentCount,
      totalTokens: tokens.length,
      cleanedUpTokens: cleanedUpTokensCount,
    });

    return jsonResponse({
      success: true,
      type: notifType,
      sender_id: senderId,
      receiver_id: targetUserId,
      message_id: recordId,
      sent: sentCount,
      failed: tokens.length - sentCount,
      totalTokens: tokens.length,
      cleanedUpTokens: cleanedUpTokensCount,
      results,
    });
  } catch (err) {
    finishInFlight(false);
    const message = err instanceof Error ? err.message : String(err);
    console.error("[send-push-notification] Unhandled error:", message);
    return jsonResponse({ success: false, error: message }, 500);
  }
});
