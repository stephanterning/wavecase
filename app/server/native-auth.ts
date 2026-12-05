import { createHash, timingSafeEqual } from "node:crypto";
import { generateAuthenticationOptions } from "@simplewebauthn/server";
import { and, eq, gt, sql } from "drizzle-orm";
import { z } from "zod";
import { appleAppID } from "./associated-domains";
import {
  activeInvitation,
  auth,
  recoverableAccount,
  verifyPasskeyUser,
} from "./auth";
import { db } from "./db";
import { limitedBody } from "./request";
import { challenges, sessions, users } from "./schema";
import {
  accountLifecycleLock,
  cookie,
  hash,
  nativeBearer,
  nativeRequest,
  nativeSessionId,
  opaqueToken,
  requireNativeOrigin,
  rpID,
  sameOrigin,
  token,
  viewer,
} from "./security";

export { nativeRequest } from "./security";

const pendingLifetime = 10 * 60 * 1000;
const codeLifetime = 60 * 1000;
const sessionLifetime = 30 * 24 * 60 * 60 * 1000;
const authorizationFlow = "native-start";
const authorizationCode = "native-code";
const nativePasskey = "native-passkey";
const callbackURL = "wavecase://auth/callback";

export const authorizationHeaders = {
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
  "X-Robots-Tag": "noindex",
};

const encodedToken = z.string().regex(opaqueToken);
const startInput = z
  .object({
    state: encodedToken,
    codeChallenge: encodedToken,
    purpose: z.enum(["register", "recover", "add-passkey"]).optional(),
    invitation: encodedToken.optional(),
    recovery: encodedToken.optional(),
  })
  .refine(
    ({ purpose, invitation, recovery }) =>
      (invitation === undefined || purpose === "register") &&
      (purpose === "recover") === (recovery !== undefined),
  );
const exchangeInput = z.object({
  code: encodedToken,
  codeVerifier: encodedToken,
  state: encodedToken,
});
const credentialData = z
  .string()
  .regex(/^[A-Za-z0-9_-]+$/)
  .max(8192);
const passkeyInput = z.object({
  requestId: encodedToken,
  assertion: z.object({
    id: credentialData,
    rawId: credentialData,
    type: z.literal("public-key"),
    clientExtensionResults: z.object({}),
    response: z.object({
      clientDataJSON: credentialData,
      authenticatorData: credentialData,
      signature: credentialData,
      userHandle: credentialData.optional(),
    }),
  }),
});

function expiry(lifetime: number) {
  return new Date(Date.now() + lifetime);
}

function liveChallenge(kind: string, value: string) {
  return and(
    eq(challenges.id, hash(`${kind}:${value}`)),
    eq(challenges.kind, kind),
    gt(challenges.expires, new Date()),
  );
}

function unexpiredBrowserSession(id: string) {
  return and(eq(sessions.id, id), gt(sessions.expires, new Date()));
}

function unavailable() {
  return new Response("This sign-in has expired. Start again in Wavecase.", {
    status: 410,
    headers: authorizationHeaders,
  });
}

function digest(value: string) {
  return createHash("sha256").update(value).digest("base64url");
}

function equalToken(expected: string, supplied: unknown) {
  return (
    typeof supplied === "string" &&
    opaqueToken.test(supplied) &&
    timingSafeEqual(Buffer.from(expected), Buffer.from(supplied))
  );
}

function account(user: typeof users.$inferSelect) {
  return { id: user.id, name: user.name, email: user.email, admin: user.admin };
}

type DatabaseTransaction = Parameters<Parameters<typeof db.transaction>[0]>[0];

async function newNativeSession(
  database: DatabaseTransaction,
  user: typeof users.$inferSelect,
) {
  const value = token();
  const expiresAt = expiry(sessionLifetime);
  await database.insert(sessions).values({
    id: nativeSessionId(value),
    userId: user.id,
    expires: expiresAt,
  });
  return { token: value, expiresAt, account: account(user) };
}

function authorizationPath(flow: string) {
  return `/native-auth/${flow}`;
}

function sessionConfirmation(flow: string, browserCookie: string) {
  return digest(`wavecase-native-confirm:${flow}:${browserCookie}`);
}

async function jsonInput(request: Request, limit = 2048) {
  if (request.headers.get("content-type")?.split(";")[0] !== "application/json")
    throw new Response("Use a JSON request body", { status: 415 });
  const body = await limitedBody(request, limit);
  try {
    return await body.json();
  } catch {
    throw new Response("Enter a valid request", { status: 400 });
  }
}

async function nativePasskeyAuth(request: Request, operation: string) {
  if (!appleAppID())
    throw new Response("This installation uses web passkey sign-in", {
      status: 404,
    });

  if (operation === "passkey-options") {
    const requestId = token();
    const options = await generateAuthenticationOptions({
      rpID,
      userVerification: "required",
    });
    await db.insert(challenges).values({
      id: hash(`${nativePasskey}:${requestId}`),
      kind: nativePasskey,
      value: options.challenge,
      payload: {},
      expires: expiry(5 * 60 * 1000),
    });
    return Response.json(
      { requestId, ...options },
      { headers: authorizationHeaders },
    );
  }

  const parsed = passkeyInput.safeParse(await jsonInput(request, 65536));
  if (!parsed.success)
    throw new Response("Invalid passkey response", { status: 400 });

  const [challenge] = await db
    .delete(challenges)
    .where(liveChallenge(nativePasskey, parsed.data.requestId))
    .returning();
  if (!challenge) throw unavailable();
  const session = await db.transaction(async (tx) => {
    await tx.execute(
      sql`select pg_advisory_xact_lock(${accountLifecycleLock})`,
    );
    const user = await verifyPasskeyUser(
      tx,
      parsed.data.assertion,
      challenge.value,
    );
    return newNativeSession(tx, user);
  });
  return Response.json(session, { headers: authorizationHeaders });
}

export async function nativeAuth(request: Request, operation: string) {
  requireNativeOrigin(request);
  if (operation === "passkey-options" || operation === "passkey-verify")
    return nativePasskeyAuth(request, operation);
  if (operation === "start") {
    const scoped = nativeRequest(request);
    const body = startInput.safeParse(await jsonInput(scoped));
    if (!body.success)
      throw new Response("Invalid sign-in request", { status: 400 });
    const flow = token();
    const { state, purpose, invitation, recovery, codeChallenge } = body.data;
    const source = purpose === "add-passkey" ? await viewer(scoped) : null;
    if (purpose === "add-passkey" && !source)
      throw new Response("Sign in again before adding a passkey", {
        status: 401,
      });
    const invitationId = invitation ? hash(invitation) : undefined;
    if (invitationId && !(await activeInvitation(invitationId)))
      throw new Response("This account invitation is no longer available", {
        status: 410,
      });
    const recoveryId = recovery ? hash(recovery) : undefined;
    if (recoveryId && !(await recoverableAccount(recoveryId)))
      throw new Response("This recovery link is no longer available", {
        status: 410,
      });
    await db.insert(challenges).values({
      id: hash(`${authorizationFlow}:${flow}`),
      kind: authorizationFlow,
      value: codeChallenge,
      payload: {
        native: {
          state,
          purpose,
          invitationId,
          recoveryId,
          accountId: source?.id,
          replaceSession: source
            ? nativeSessionId(nativeBearer(request)!)
            : undefined,
        },
      },
      expires: expiry(pendingLifetime),
    });
    return Response.json(
      { authorizationPath: authorizationPath(flow) },
      { status: 201, headers: authorizationHeaders },
    );
  }

  if (operation === "exchange") {
    const body = exchangeInput.safeParse(await jsonInput(request));
    if (!body.success)
      throw new Response("Invalid sign-in request", { status: 400 });
    const { code, codeVerifier, state } = body.data;
    const session = await db.transaction(async (tx) => {
      // Recovery takes the same lock before ending all of the account's sessions.
      await tx.execute(
        sql`select pg_advisory_xact_lock(${accountLifecycleLock})`,
      );
      const [grant] = await tx
        .delete(challenges)
        .where(
          and(
            liveChallenge(authorizationCode, code),
            eq(challenges.value, digest(codeVerifier)),
            sql`${challenges.payload}->'native'->>'state' = ${state}`,
          ),
        )
        .returning();
      const browserSession = grant?.payload.native?.browserSession;
      if (!browserSession) throw unavailable();

      const [source] = await tx
        .select({ user: users })
        .from(sessions)
        .innerJoin(users, eq(users.id, sessions.userId))
        .where(
          and(
            unexpiredBrowserSession(browserSession),
            eq(users.disabled, false),
          ),
        )
        .for("update", { of: sessions });
      if (!source) throw unavailable();
      const replaceSession = grant.payload.native?.replaceSession;
      if (replaceSession) {
        const [replaced] = await tx
          .delete(sessions)
          .where(
            and(
              unexpiredBrowserSession(replaceSession),
              eq(sessions.userId, source.user.id),
            ),
          )
          .returning({ id: sessions.id });
        if (!replaced) throw unavailable();
      }

      return newNativeSession(tx, source.user);
    });
    return Response.json(session, { headers: authorizationHeaders });
  }

  if (operation === "logout") {
    const value = nativeBearer(request);
    if (!value) throw new Response("Authentication required", { status: 401 });
    await db.delete(sessions).where(eq(sessions.id, nativeSessionId(value)));
    return new Response(null, { status: 204, headers: authorizationHeaders });
  }

  throw new Response("Not found", { status: 404 });
}

async function pendingAuthorization(flow: string) {
  if (!opaqueToken.test(flow)) throw unavailable();
  const pending = await db.query.challenges.findFirst({
    where: liveChallenge(authorizationFlow, flow),
  });
  if (!pending?.payload.native) throw unavailable();
  return pending.payload.native;
}

export async function browserAuthorization(request: Request, flow: string) {
  const pending = await pendingAuthorization(flow);
  const path = authorizationPath(flow);
  const user = await viewer(request);
  const browserCookie = cookie(request, "session");
  if (pending.purpose && !pending.browserSession) {
    if (pending.purpose === "register") {
      const settings = await db.query.settings.findFirst();
      if (pending.invitationId) {
        if (!(await activeInvitation(pending.invitationId)))
          throw new Response("This account invitation is no longer available", {
            status: 410,
          });
      } else if (settings && !settings.openRegistration) {
        throw new Response(
          "An account invitation is required on this installation",
          { status: 403 },
        );
      }
      return {
        kind: "register" as const,
        path,
        setup: !settings,
        signedIn: !!user,
      };
    }
    if (pending.purpose === "recover") {
      const target = await recoverableAccount(pending.recoveryId!);
      if (!target)
        throw new Response("This recovery link is no longer available", {
          status: 410,
        });
      return { kind: "recover" as const, path, account: target };
    }
    if (user)
      return {
        kind: "add-passkey" as const,
        path,
        account: account(user),
        wrongAccount: user.id !== pending.accountId,
      };
  }
  if (!user || !browserCookie)
    return new Response(null, {
      status: 302,
      headers: {
        ...authorizationHeaders,
        Location: `/?returnTo=${encodeURIComponent(path)}`,
      },
    });

  if (pending.browserSession && hash(browserCookie) !== pending.browserSession)
    throw unavailable();
  return {
    kind: "continue" as const,
    path,
    account: account(user),
    confirmation: sessionConfirmation(flow, browserCookie),
    switchAllowed: !pending.purpose,
  };
}

export async function enrollNativePasskey(
  request: Request,
  flow: string,
  step: string,
) {
  sameOrigin(request);
  const pending = await pendingAuthorization(flow);
  if (!pending.purpose || pending.browserSession)
    throw new Response("This passkey request has ended", { status: 409 });
  const user = await viewer(request);
  if (pending.purpose === "register" && user)
    throw new Response("Sign out before creating a new account", {
      status: 409,
    });
  if (
    pending.purpose === "add-passkey" &&
    (!user || user.id !== pending.accountId)
  )
    throw new Response("Sign in using the same account as Wavecase", {
      status: 403,
    });

  const binding = {
    binding: hash(`wavecase-native-enrollment:${flow}`),
    invitationId: pending.invitationId,
    recoveryId: pending.recoveryId,
    boundSession: pending.replaceSession,
  };
  if (step === "options") {
    const submitted = z
      .object({
        name: z.string().optional(),
        email: z.string().optional(),
        open: z.boolean().optional(),
      })
      .parse(await jsonInput(request));
    const headers = new Headers(request.headers);
    headers.delete("content-length");
    return auth(
      new Request(request.url, {
        method: "POST",
        headers,
        body: JSON.stringify(submitted),
      }),
      "register-options",
      binding,
    );
  }

  if (step !== "verify") throw new Response("Not found", { status: 404 });
  const response = await auth(request, "register-verify", binding);
  const sessionCookie = response.headers.get("set-cookie")?.split(";")[0];
  const credential = sessionCookie?.startsWith("session=")
    ? sessionCookie.slice(8)
    : "";
  if (!opaqueToken.test(credential))
    throw new Error("Missing enrollment session");
  const [updated] = await db
    .update(challenges)
    .set({
      payload: {
        native: {
          state: pending.state,
          purpose: pending.purpose,
          browserSession: hash(credential),
          replaceSession: pending.replaceSession,
        },
      },
    })
    .where(
      and(
        liveChallenge(authorizationFlow, flow),
        sql`${challenges.payload}->'native'->>'browserSession' is null`,
      ),
    )
    .returning({ id: challenges.id });
  if (!updated) throw unavailable();
  return response;
}

export async function authorizeNative(request: Request, flow: string) {
  sameOrigin(request);
  if (!opaqueToken.test(flow)) throw unavailable();
  const browserCookie = cookie(request, "session");
  const user = await viewer(request);
  const form = await (await limitedBody(request, 2048)).formData();
  if (
    !browserCookie ||
    !user ||
    !equalToken(
      sessionConfirmation(flow, browserCookie),
      form.get("confirmation"),
    )
  )
    throw new Response("Your signed-in account changed. Reload to continue.", {
      status: 409,
      headers: authorizationHeaders,
    });

  const browserSession = hash(browserCookie);
  const code = token();
  const state = await db.transaction(async (tx) => {
    const [grant] = await tx
      .delete(challenges)
      .where(liveChallenge(authorizationFlow, flow))
      .returning();
    if (!grant?.payload.native) throw unavailable();
    const {
      state,
      purpose,
      browserSession: completedSession,
      replaceSession,
    } = grant.payload.native;
    if (purpose && completedSession !== browserSession)
      throw new Response("Complete passkey setup before continuing", {
        status: 409,
      });
    await tx.insert(challenges).values({
      id: hash(`${authorizationCode}:${code}`),
      kind: authorizationCode,
      value: grant.value,
      payload: { native: { state, browserSession, replaceSession } },
      expires: expiry(codeLifetime),
    });
    return state;
  });

  const callback = new URL(callbackURL);
  callback.searchParams.set("code", code);
  callback.searchParams.set("state", state);
  return new Response(null, {
    status: 303,
    headers: { ...authorizationHeaders, Location: callback.href },
  });
}
