import { test, after } from "node:test";
import assert from "node:assert/strict";
import {
  generateKeyPairSync,
  randomBytes,
  createHash,
  randomUUID,
  sign,
} from "node:crypto";
import { encodeCBOR } from "@levischuck/tiny-cbor";
import { RouterContextProvider } from "react-router";
import { auth } from "../app/server/auth";
import {
  authorizeNative,
  browserAuthorization,
  enrollNativePasskey,
  nativeAuth,
  nativeRequest,
} from "../app/server/native-auth";
import { eq } from "drizzle-orm";
import { db, pool } from "../app/server/db";
import {
  invitations,
  passkeys,
  recoveries,
  sessions,
  settings,
  users,
} from "../app/server/schema";
import {
  hash,
  nativeSessionId,
  origin,
  rpID,
  token,
  viewer,
} from "../app/server/security";
import { enabled } from "./database";
after(() => pool.end());
function post(action: string, body: unknown, cookie = "") {
  return auth(
    new Request(origin + "/auth/" + action, {
      method: "POST",
      headers: { origin, cookie, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    }),
    action,
  );
}
function credential(challenge: string) {
  const { publicKey, privateKey } = generateKeyPairSync("ec", {
    namedCurve: "prime256v1",
  });
  const jwk = publicKey.export({ format: "jwk" });
  const id = randomBytes(32);
  const cose = new Map<number, number | Uint8Array>([
    [1, 2],
    [3, -7],
    [-1, 1],
    [-2, Buffer.from(jwk.x!, "base64url")],
    [-3, Buffer.from(jwk.y!, "base64url")],
  ]);
  const data = Buffer.concat([
    createHash("sha256").update(rpID).digest(),
    Buffer.from([0x45]),
    Buffer.alloc(4),
    Buffer.alloc(16),
    Buffer.from([0, 32]),
    id,
    encodeCBOR(cose),
  ]);
  const client = Buffer.from(
    JSON.stringify({ type: "webauthn.create", challenge, origin }),
  );
  const attestation = encodeCBOR(
    new Map<string, unknown>([
      ["fmt", "none"],
      ["attStmt", new Map()],
      ["authData", data],
    ]) as Parameters<typeof encodeCBOR>[0],
  );
  return {
    privateKey,
    id: id.toString("base64url"),
    storedPublicKey: Buffer.from(encodeCBOR(cose)).toString("base64"),
    response: {
      id: id.toString("base64url"),
      rawId: id.toString("base64url"),
      type: "public-key",
      response: {
        clientDataJSON: client.toString("base64url"),
        attestationObject: Buffer.from(attestation).toString("base64url"),
        transports: ["internal"],
      },
      clientExtensionResults: {},
      authenticatorAttachment: "platform",
    },
  };
}
const cookieOf = (r: Response) => r.headers.get("set-cookie")!.split(";")[0];

function browserAssertion(
  key: ReturnType<typeof credential>,
  challenge: string,
) {
  const client = Buffer.from(
    JSON.stringify({ type: "webauthn.get", challenge, origin }),
  );
  const authenticator = Buffer.concat([
    createHash("sha256").update(rpID).digest(),
    Buffer.from([0x05, 0, 0, 0, 1]),
  ]);
  const signature = sign(
    "sha256",
    Buffer.concat([
      authenticator,
      createHash("sha256").update(client).digest(),
    ]),
    key.privateKey,
  );
  return {
    id: key.id,
    rawId: key.id,
    type: "public-key",
    response: {
      clientDataJSON: client.toString("base64url"),
      authenticatorData: authenticator.toString("base64url"),
      signature: signature.toString("base64url"),
    },
    clientExtensionResults: {},
  };
}

test(
  "direct native passkey sign-in verifies a signed assertion on configured installations",
  { skip: !enabled },
  async (t) => {
    const priorAppID = process.env.APPLE_APP_ID;
    const [user] = await db
      .insert(users)
      .values({
        name: "Associated native account",
        email: `${randomUUID()}@test.invalid`,
      })
      .returning();
    const key = credential("unused-registration-challenge");
    await db.insert(passkeys).values({
      id: key.id,
      userId: user.id,
      publicKey: key.storedPublicKey,
      counter: 0,
    });
    t.after(async () => {
      if (priorAppID === undefined) delete process.env.APPLE_APP_ID;
      else process.env.APPLE_APP_ID = priorAppID;
      await db.delete(sessions).where(eq(sessions.userId, user.id));
      await db.delete(passkeys).where(eq(passkeys.userId, user.id));
      await db.delete(users).where(eq(users.id, user.id));
    });

    function api(operation: string, value: unknown) {
      return nativeAuth(
        new Request(`${origin}/api/native/v1/auth/${operation}`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify(value),
        }),
        operation,
      );
    }

    async function assertion(count: number, claimedOrigin = origin) {
      const options = await api("passkey-options", {});
      const { requestId, challenge, rpId } = await options.json();
      assert.equal(rpId, rpID);
      const client = Buffer.from(
        JSON.stringify({
          type: "webauthn.get",
          challenge,
          origin: claimedOrigin,
        }),
      );
      const authenticator = Buffer.concat([
        createHash("sha256").update(rpID).digest(),
        Buffer.from([0x05, 0, 0, 0, count]),
      ]);
      const signature = sign(
        "sha256",
        Buffer.concat([
          authenticator,
          createHash("sha256").update(client).digest(),
        ]),
        key.privateKey,
      );
      return {
        requestId,
        assertion: {
          id: key.id,
          rawId: key.id,
          type: "public-key",
          response: {
            clientDataJSON: client.toString("base64url"),
            authenticatorData: authenticator.toString("base64url"),
            signature: signature.toString("base64url"),
          },
          clientExtensionResults: {},
        },
      };
    }
    const failed = (status: number) => (error: unknown) =>
      error instanceof Response && error.status === status;

    delete process.env.APPLE_APP_ID;
    await assert.rejects(api("passkey-options", {}), failed(404));
    process.env.APPLE_APP_ID = "ABCDE12345.com.example.wavecase";
    const wrongOrigin = await assertion(1, "https://different.example");
    await assert.rejects(api("passkey-verify", wrongOrigin), failed(400));
    await assert.rejects(api("passkey-verify", wrongOrigin), failed(410));

    const correct = await assertion(1);
    const response = await api("passkey-verify", correct);
    assert.equal(response.headers.has("set-cookie"), false);
    const session = await response.json();
    assert.equal(session.account.id, user.id);
    const auth = await viewer(
      nativeRequest(
        new Request(`${origin}/api/native/v1/me`, {
          headers: { authorization: `Bearer ${session.token}` },
        }),
      ),
    );
    assert.equal(auth?.id, user.id);
    assert.equal(
      (await db.query.passkeys.findFirst({ where: eq(passkeys.id, key.id) }))
        ?.counter,
      1,
    );
    await assert.rejects(api("passkey-verify", correct), failed(410));

    await db.update(users).set({ disabled: true }).where(eq(users.id, user.id));
    await assert.rejects(
      api("passkey-verify", await assertion(2)),
      failed(403),
    );
  },
);

test(
  "native add-passkey and recovery require bound enrollment and update native sessions",
  { skip: !enabled },
  async (t) => {
    const [user] = await db
      .insert(users)
      .values({
        name: "Native enrollment",
        email: `${randomUUID()}@test.invalid`,
      })
      .returning();
    const originalNative = token();
    const browser = token();
    const recovery = token();
    const expires = new Date(Date.now() + 600000);
    t.after(async () => {
      await db.delete(sessions).where(eq(sessions.userId, user.id));
      await db.delete(passkeys).where(eq(passkeys.userId, user.id));
      await db.delete(recoveries).where(eq(recoveries.userId, user.id));
      await db.delete(users).where(eq(users.id, user.id));
    });
    await db.insert(sessions).values([
      { id: nativeSessionId(originalNative), userId: user.id, expires },
      { id: hash(browser), userId: user.id, expires },
    ]);
    await db
      .insert(recoveries)
      .values({ id: hash(recovery), userId: user.id, expires });

    function api(operation: string, value: unknown, bearer?: string) {
      const request = new Request(`${origin}/api/native/v1/auth/${operation}`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          ...(bearer ? { authorization: `Bearer ${bearer}` } : {}),
        },
        body: JSON.stringify(value),
      });
      return nativeAuth(request, operation);
    }

    function nativeViewer(value: string) {
      return viewer(
        nativeRequest(
          new Request(`${origin}/api/native/v1/me`, {
            headers: { authorization: `Bearer ${value}` },
          }),
        ),
      );
    }

    async function enroll(
      purpose: "add-passkey" | "recover",
      sessionCookie: string,
      bearer?: string,
    ) {
      const state = token();
      const codeVerifier = token();
      const codeChallenge = createHash("sha256")
        .update(codeVerifier)
        .digest("base64url");
      const started = await api(
        "start",
        {
          state,
          codeChallenge,
          purpose,
          ...(purpose === "recover" ? { recovery } : {}),
        },
        bearer,
      );
      const { authorizationPath } = await started.json();
      const flow = authorizationPath.split("/").at(-1);
      const url = `${origin}${authorizationPath}`;
      const get = (cookie: string) => new Request(url, { headers: { cookie } });
      const enrollRequest = (step: string, value: unknown, cookie: string) =>
        enrollNativePasskey(
          new Request(`${url}?step=${step}`, {
            method: "POST",
            headers: { origin, cookie, "content-type": "application/json" },
            body: JSON.stringify(value),
          }),
          flow,
          step,
        );

      const initial = await browserAuthorization(get(sessionCookie), flow);
      assert.ok(!(initial instanceof Response));
      assert.equal(initial.kind, purpose);
      const options = await enrollRequest("options", {}, sessionCookie);
      const passkey = credential((await options.json()).challenge);
      const challenge = cookieOf(options);
      // A native enrollment challenge cannot be accepted by the login site's generic route.
      await assert.rejects(
        post(
          "register-verify",
          passkey.response,
          `${sessionCookie}; ${challenge}`,
        ),
        (error) => error instanceof Response && error.status === 400,
      );
      const verified = await enrollRequest(
        "verify",
        passkey.response,
        `${sessionCookie}; ${challenge}`,
      );
      const newCookie = cookieOf(verified);
      const confirmed = await browserAuthorization(get(newCookie), flow);
      assert.ok(
        !(confirmed instanceof Response) && confirmed.kind === "continue",
      );
      const completed = await authorizeNative(
        new Request(url, {
          method: "POST",
          headers: { origin, cookie: newCookie },
          body: new URLSearchParams({ confirmation: confirmed.confirmation }),
        }),
        flow,
      );
      const callback = new URL(completed.headers.get("location")!);
      const session = await api("exchange", {
        state,
        codeVerifier,
        code: callback.searchParams.get("code"),
      });
      return { session: (await session.json()).token, key: passkey.id };
    }

    const added = await enroll(
      "add-passkey",
      `session=${browser}`,
      originalNative,
    );
    await assert.rejects(
      nativeViewer(originalNative),
      (error) => error instanceof Response && error.status === 401,
    );
    assert.equal((await nativeViewer(added.session))?.id, user.id);
    const recovered = await enroll("recover", "");
    await assert.rejects(
      nativeViewer(added.session),
      (error) => error instanceof Response && error.status === 401,
    );
    assert.equal((await nativeViewer(recovered.session))?.id, user.id);
    assert.deepEqual(
      (
        await db.query.passkeys.findMany({
          where: eq(passkeys.userId, user.id),
        })
      ).map(({ id }) => id),
      [recovered.key],
    );
  },
);

test(
  "real signed passkey registration/login, atomic setup and single-use invitations",
  { skip: !enabled },
  async () => {
    await db.delete(settings);
    const identity = {
      name: "Test owner",
      email: randomBytes(8).toString("hex") + "@test.invalid",
    };
    const a = await post("register-options", identity);
    const b = await post("register-options", {
      ...identity,
      email: "b" + identity.email,
    });
    let first = credential((await a.json()).challenge);
    const other = credential((await b.json()).challenge);
    const setup = await Promise.allSettled([
      post("register-verify", first.response, cookieOf(a)),
      post("register-verify", other.response, cookieOf(b)),
    ]);
    assert.equal(setup.filter((r) => r.status === "fulfilled").length, 1);
    const rejected = setup.find(
      (r) => r.status === "rejected",
    ) as PromiseRejectedResult;
    assert.equal(rejected.reason.status, 409);
    if (setup[1].status === "fulfilled") {
      first = other;
      identity.email = "b" + identity.email;
    }
    await assert.rejects(post("register-verify", first.response, cookieOf(a)));
    const options = await post("login-options", {});
    const login = await post(
      "login-verify",
      browserAssertion(first, (await options.json()).challenge),
      cookieOf(options),
    );
    assert.equal(
      (
        await viewer(
          new Request(origin, { headers: { cookie: cookieOf(login) } }),
        )
      )?.email,
      identity.email,
    );
    const used = await db.query.passkeys.findFirst({
      where: eq(passkeys.id, first.id),
    });
    assert.ok(used?.createdAt && used.lastUsedAt);
    assert.ok(used.lastUsedAt >= used.createdAt);
    const unknownOptions = await post("login-options", {});
    await assert.rejects(
      post(
        "login-verify",
        { id: randomBytes(32).toString("base64url") },
        cookieOf(unknownOptions),
      ),
      (error) => error instanceof Response && error.status === 404,
    );
    const invitation = randomBytes(32).toString("base64url");
    await db
      .insert(invitations)
      .values({ id: hash(invitation), expires: new Date(Date.now() + 60000) });
    const invited = await post("register-options", {
      name: "Invited",
      email: "c" + identity.email,
      invitation,
    });
    const invitedCredential = credential((await invited.json()).challenge);
    await post(
      "register-verify",
      invitedCredential.response,
      cookieOf(invited),
    );
    await assert.rejects(
      post("register-options", {
        name: "Again",
        email: "d" + identity.email,
        invitation,
      }),
    );
    await db
      .update(settings)
      .set({ openRegistration: true })
      .where(eq(settings.id, 1));
    const openInvite = randomBytes(32).toString("base64url");
    await db
      .insert(invitations)
      .values({ id: hash(openInvite), expires: new Date(Date.now() + 60000) });
    const enroll = {
      name: "Open invitation",
      email: "open" + identity.email,
      invitation: openInvite,
    };
    const invalid = await post("register-options", enroll);
    const invalidCredential = credential("incorrect-challenge");
    await assert.rejects(
      post("register-verify", invalidCredential.response, cookieOf(invalid)),
    );
    assert.equal(
      (await db.query.invitations.findFirst({
        where: eq(invitations.id, hash(openInvite)),
      }))!.used,
      false,
    );
    const openOptions = await post("register-options", enroll);
    await post(
      "register-verify",
      credential((await openOptions.json()).challenge).response,
      cookieOf(openOptions),
    );
    assert.equal(
      (await db.query.invitations.findFirst({
        where: eq(invitations.id, hash(openInvite)),
      }))!.used,
      true,
    );
    await assert.rejects(
      post("register-options", { ...enroll, email: "again" + identity.email }),
    );
    const expired = randomBytes(32).toString("base64url");
    await db
      .insert(invitations)
      .values({ id: hash(expired), expires: new Date(Date.now() - 1000) });
    await assert.rejects(
      post("register-options", { ...enroll, invitation: expired }),
    );
    await db.delete(invitations).where(eq(invitations.id, hash(expired)));
    await assert.rejects(
      post("register-options", { ...enroll, invitation: expired }),
    );
  },
);
const home = async (query: string) => {
  const { loader } = await import("../app/routes/home");
  const request = new Request(origin + "/?" + query);
  const result = await loader({
    request,
    params: {},
    url: new URL(request.url),
    pattern: "/",
    context: new RouterContextProvider(),
  });
  assert.ok(!(result instanceof Response));
  return result;
};
test(
  "link states are shown on page load without consuming the links",
  { skip: !enabled },
  async () => {
    const used = randomBytes(32).toString("base64url");
    const open = randomBytes(32).toString("base64url");
    await db.insert(invitations).values([
      { id: hash(used), used: true, expires: new Date(Date.now() + 60000) },
      { id: hash(open), expires: new Date(Date.now() + 60000) },
    ]);
    const usedPage = await home("invitation=" + used);
    assert.equal(usedPage.invitation, undefined);
    assert.equal(usedPage.invitationUnavailable, true);
    const openPage = await home("invitation=" + open);
    assert.equal(openPage.invitation, open);
    assert.equal(openPage.invitationUnavailable, false);
    assert.equal(
      (await db.query.invitations.findFirst({
        where: eq(invitations.id, hash(open)),
      }))!.used,
      false,
    );

    const [user, disabled] = await db
      .insert(users)
      .values([
        { name: "Recovered", email: randomUUID() + "@test.invalid" },
        {
          name: "Disabled",
          email: randomUUID() + "@test.invalid",
          disabled: true,
        },
      ])
      .returning();
    const [valid, expired, blocked] = ["valid", "expired", "blocked"].map(() =>
      randomBytes(32).toString("base64url"),
    );
    await db.insert(recoveries).values([
      {
        id: hash(valid),
        userId: user.id,
        expires: new Date(Date.now() + 60000),
      },
      {
        id: hash(expired),
        userId: user.id,
        expires: new Date(Date.now() - 1000),
      },
      {
        id: hash(blocked),
        userId: disabled.id,
        expires: new Date(Date.now() + 60000),
      },
    ]);
    for (const value of [expired, blocked, "unknown"]) {
      const page = await home("recovery=" + value);
      assert.deepEqual(page.recovery, { id: value, account: null });
    }
    for (let i = 0; i < 2; i++)
      assert.deepEqual((await home("recovery=" + valid)).recovery, {
        id: valid,
        account: { name: user.name, email: user.email },
      });

    const oldKey = credential("original-passkey");
    await db.insert(passkeys).values({
      id: oldKey.id,
      userId: user.id,
      publicKey: oldKey.storedPublicKey,
      counter: 0,
      transports: [],
    });
    const oldSession = randomUUID();
    await db.insert(sessions).values({
      id: hash(oldSession),
      userId: user.id,
      expires: new Date(Date.now() + 60000),
    });
    const options = await post("register-options", { recovery: valid });
    const replacement = credential((await options.json()).challenge);
    const loginOptions = await post("login-options", {});
    const assertion = browserAssertion(
      oldKey,
      (await loginOptions.json()).challenge,
    );
    const [loginResult, recoveryResult] = await Promise.allSettled([
      post("login-verify", assertion, cookieOf(loginOptions)),
      post("register-verify", replacement.response, cookieOf(options)),
    ]);
    assert.equal(recoveryResult.status, "fulfilled");
    const recovered = recoveryResult.value;
    if (loginResult.status === "fulfilled") {
      assert.equal(
        await viewer(
          new Request(origin, {
            headers: { cookie: cookieOf(loginResult.value) },
          }),
        ),
        null,
      );
    } else {
      assert.ok(loginResult.reason instanceof Response);
      assert.equal(loginResult.reason.status, 404);
    }
    assert.deepEqual(
      (
        await db.query.sessions.findMany({
          where: eq(sessions.userId, user.id),
        })
      ).map(({ id }) => id),
      [hash(cookieOf(recovered).slice("session=".length))],
    );
    assert.deepEqual(
      (
        await db.query.passkeys.findMany({
          where: eq(passkeys.userId, user.id),
        })
      ).map((key) => key.id),
      [replacement.id],
    );
    assert.equal(
      await viewer(
        new Request(origin, { headers: { cookie: "session=" + oldSession } }),
      ),
      null,
    );
    assert.equal(
      (
        await viewer(
          new Request(origin, { headers: { cookie: cookieOf(recovered) } }),
        )
      )?.id,
      user.id,
    );
    const replacementLoginOptions = await post("login-options", {});
    const replacementLogin = await post(
      "login-verify",
      browserAssertion(
        replacement,
        (await replacementLoginOptions.json()).challenge,
      ),
      cookieOf(replacementLoginOptions),
    );
    assert.equal(
      (
        await viewer(
          new Request(origin, {
            headers: { cookie: cookieOf(replacementLogin) },
          }),
        )
      )?.id,
      user.id,
    );
    assert.deepEqual((await home("recovery=" + valid)).recovery, {
      id: valid,
      account: null,
    });
    await assert.rejects(post("register-options", { recovery: valid }));
    await assert.rejects(post("register-options", { recovery: blocked }));
  },
);
