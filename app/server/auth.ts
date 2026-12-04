import { recoveries, sessions } from "./schema";
import { viewer } from "./security";
import { limitedBody } from "./request";
import {
  generateRegistrationOptions,
  verifyRegistrationResponse,
  generateAuthenticationOptions,
  verifyAuthenticationResponse,
  type AuthenticationResponseJSON,
} from "@simplewebauthn/server";
import { and, eq, gt, sql } from "drizzle-orm";
import { z } from "zod";
import { db } from "./db";
import { challenges, invitations, passkeys, settings, users } from "./schema";
import {
  accountLifecycleLock,
  cookie,
  hash,
  newSession,
  origin,
  rpID,
  sameOrigin,
  setCookie,
  token,
} from "./security";
export const accountDetails = z.object({
  name: z.string().trim().min(1, "Enter a display name.").max(100),
  email: z
    .email("Enter a valid email address.")
    .max(254)
    .transform((v) => v.toLowerCase()),
});
const enrollment = accountDetails.extend({
  invitation: z.string().max(100).optional(),
  open: z.boolean().optional(),
});
export async function validInvitation(value: string) {
  if (value.length > 100) return false;
  return activeInvitation(hash(value));
}
export async function activeInvitation(id: string) {
  return !!(await db.query.invitations.findFirst({
    where: and(
      eq(invitations.id, id),
      eq(invitations.used, false),
      gt(invitations.expires, new Date()),
    ),
  }));
}
export async function recoveryAccount(value: string) {
  if (value.length > 100) return null;
  return recoverableAccount(hash(value));
}
export async function recoverableAccount(id: string) {
  const [account] = await db
    .select({ id: users.id, name: users.name, email: users.email })
    .from(recoveries)
    .innerJoin(users, eq(recoveries.userId, users.id))
    .where(
      and(
        eq(recoveries.id, id),
        gt(recoveries.expires, new Date()),
        eq(users.disabled, false),
      ),
    );
  return account || null;
}

type DatabaseTransaction = Parameters<Parameters<typeof db.transaction>[0]>[0];

export async function verifyPasskeyUser(
  database: DatabaseTransaction,
  body: AuthenticationResponseJSON,
  challenge: string,
) {
  const key = await database.query.passkeys.findFirst({
    where: eq(passkeys.id, body.id),
  });
  if (!key)
    throw new Response(
      "This passkey no longer belongs to a Wavecase account. Sign in with another passkey, or ask an administrator for a recovery link.",
      { status: 404 },
    );
  const verification = await verifyAuthenticationResponse({
    response: body,
    expectedChallenge: challenge,
    expectedOrigin: origin,
    expectedRPID: rpID,
    requireUserVerification: true,
    credential: {
      id: key.id,
      publicKey: Buffer.from(key.publicKey, "base64"),
      counter: key.counter,
    },
  }).catch(() => {
    throw new Response("Passkey verification failed", { status: 400 });
  });
  if (!verification.verified)
    throw new Response("Passkey verification failed", { status: 400 });
  const user = await database.query.users.findFirst({
    where: and(eq(users.id, key.userId), eq(users.disabled, false)),
  });
  if (!user) throw new Response("Account unavailable", { status: 403 });
  const [updated] = await database
    .update(passkeys)
    .set({
      counter: verification.authenticationInfo.newCounter,
      lastUsedAt: new Date(),
    })
    .where(and(eq(passkeys.id, key.id), eq(passkeys.counter, key.counter)))
    .returning({ id: passkeys.id });
  if (!updated)
    throw new Response("This passkey changed. Sign in again.", { status: 409 });
  return user;
}

export async function auth(
  request: Request,
  action: string,
  nativeEnrollment?: {
    binding: string;
    invitationId?: string;
    recoveryId?: string;
    boundSession?: string;
  },
) {
  sameOrigin(request);
  if (Number(request.headers.get("content-length")) > 65536)
    throw new Response("Request too large", { status: 413 });
  const body = await (await limitedBody(request, 65536)).json();
  if (action.endsWith("-options")) {
    const register = action === "register-options";
    const configured = await db.query.settings.findFirst();
    let target: { id: string; name: string; email: string } | null = register
      ? await viewer(request)
      : null;
    let recovery = nativeEnrollment?.recoveryId;
    if (register && (body.recovery || recovery)) {
      recovery ??= hash(z.string().max(100).parse(body.recovery));
      target = await recoverableAccount(recovery);
      if (!target)
        throw new Response("This recovery link is no longer valid", {
          status: 403,
        });
    }
    const payload: Partial<z.infer<typeof enrollment>> = !register
      ? {}
      : target
        ? { name: target.name, email: target.email }
        : enrollment.parse(body);
    const invitationId =
      nativeEnrollment?.invitationId ??
      (payload.invitation ? hash(payload.invitation) : undefined);
    if (
      register &&
      !target &&
      (invitationId || (configured && !configured.openRegistration)) &&
      (!invitationId || !(await activeInvitation(invitationId)))
    )
      throw new Response("A valid invitation is required", { status: 403 });
    const options = register
      ? await generateRegistrationOptions({
          rpName: "Wavecase",
          rpID,
          userName: payload.email!,
          userDisplayName: payload.name!,
          authenticatorSelection: {
            residentKey: "required",
            userVerification: "required",
          },
        })
      : await generateAuthenticationOptions({
          rpID,
          userVerification: "required",
        });
    const value = token();
    await db.insert(challenges).values({
      id: hash(value),
      kind: register ? "register" : "login",
      value: options.challenge,
      payload: {
        name: payload.name,
        email: payload.email,
        open: payload.open,
        invitationId,
        bootstrap: !configured,
        targetId: target?.id,
        recovery,
        enrollmentBinding: nativeEnrollment?.binding,
      },
      expires: new Date(Date.now() + 300000),
    });
    return Response.json(options, {
      headers: { "Set-Cookie": setCookie("challenge", value, 300) },
    });
  }
  const key = hash(cookie(request, "challenge") || "");
  const [challenge] = await db
    .delete(challenges)
    .where(
      and(
        eq(challenges.id, key),
        gt(challenges.expires, new Date()),
        sql`coalesce(${challenges.payload}->>'enrollmentBinding', '') = ${nativeEnrollment?.binding ?? ""}`,
      ),
    )
    .returning();
  if (!challenge)
    throw new Response("Challenge expired. Please try again.", { status: 400 });
  let session: string;
  if (action === "register-verify" && challenge.kind === "register") {
    const verified = await verifyRegistrationResponse({
      response: body,
      expectedChallenge: challenge.value,
      expectedOrigin: origin,
      expectedRPID: rpID,
      requireUserVerification: true,
    });
    if (!verified.verified || !verified.registrationInfo)
      throw new Response("Passkey verification failed", { status: 400 });
    const credential = verified.registrationInfo.credential;
    session = await db.transaction(async (tx) => {
      // Serialize setup and invitation consumption, including parallel verification requests.
      await tx.execute(
        sql`select pg_advisory_xact_lock(${accountLifecycleLock})`,
      );
      const configured = await tx.query.settings.findFirst();
      const p = challenge.payload;
      if (p.targetId) {
        const target = await tx.query.users.findFirst({
          where: and(eq(users.id, p.targetId), eq(users.disabled, false)),
        });
        if (!target) throw new Response("Account unavailable", { status: 403 });
        if (nativeEnrollment?.boundSession) {
          const [active] = await tx
            .select({ id: sessions.id })
            .from(sessions)
            .where(
              and(
                eq(sessions.id, nativeEnrollment.boundSession),
                eq(sessions.userId, target.id),
                gt(sessions.expires, new Date()),
              ),
            )
            .for("update");
          if (!active)
            throw new Response("Your session has ended. Sign in again.", {
              status: 401,
            });
        }
        if (p.recovery) {
          const [entry] = await tx
            .delete(recoveries)
            .where(
              and(
                eq(recoveries.id, p.recovery),
                eq(recoveries.userId, target.id),
                gt(recoveries.expires, new Date()),
              ),
            )
            .returning();
          if (!entry)
            throw new Response("Recovery link expired", { status: 403 });
          await tx.delete(passkeys).where(eq(passkeys.userId, target.id));
          await tx.delete(sessions).where(eq(sessions.userId, target.id));
        } else {
          const current = await viewer(request, tx);
          if (current?.id !== target.id)
            throw new Response("Sign in again to add a passkey", {
              status: 403,
            });
        }
        await tx.insert(passkeys).values({
          id: credential.id,
          userId: target.id,
          publicKey: Buffer.from(credential.publicKey).toString("base64"),
          counter: credential.counter,
          transports: credential.transports || [],
        });
        return newSession(tx, target.id);
      }
      if (p.bootstrap && configured)
        throw new Response("Setup has already completed", { status: 409 });
      const invitationId =
        p.invitationId ?? (p.invitation ? hash(p.invitation) : undefined);
      if (invitationId || (configured && !configured.openRegistration)) {
        const [invite] = await tx
          .update(invitations)
          .set({ used: true })
          .where(
            and(
              eq(invitations.id, invitationId ?? ""),
              eq(invitations.used, false),
              gt(invitations.expires, new Date()),
            ),
          )
          .returning();
        if (!invite)
          throw new Response("Invitation is no longer valid", { status: 403 });
      }
      const [user] = await tx
        .insert(users)
        .values({ name: p.name!, email: p.email!, admin: !configured })
        .returning();
      await tx.insert(passkeys).values({
        id: credential.id,
        userId: user.id,
        publicKey: Buffer.from(credential.publicKey).toString("base64"),
        counter: credential.counter,
        transports: credential.transports || [],
      });
      if (!configured)
        await tx
          .insert(settings)
          .values({ id: 1, openRegistration: p.open || false });
      return newSession(tx, user.id);
    });
  } else if (action === "login-verify" && challenge.kind === "login") {
    session = await db.transaction(async (tx) => {
      // Recovery revokes sessions under this same lock.
      await tx.execute(
        sql`select pg_advisory_xact_lock(${accountLifecycleLock})`,
      );
      const user = await verifyPasskeyUser(tx, body, challenge.value);
      return newSession(tx, user.id);
    });
  } else throw new Response("Invalid authentication flow", { status: 400 });
  return Response.json({ ok: true }, { headers: { "Set-Cookie": session } });
}
