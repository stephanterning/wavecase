import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { after, test } from "node:test";
import { eq, inArray } from "drizzle-orm";
import { loginDestination } from "../app/domain/login-destination";
import { loader as association } from "../app/routes/native-association";
import { db, pool } from "../app/server/db";
import {
  authorizeNative,
  browserAuthorization,
  nativeAuth,
  nativeRequest,
} from "../app/server/native-auth";
import { challenges, sessions, users } from "../app/server/schema";
import {
  hash,
  nativeSessionId,
  origin,
  sameOrigin,
  token,
  viewer,
} from "../app/server/security";
import { enabled } from "./database";

after(() => pool.end());

const failed = (status: number) => (error: unknown) =>
  error instanceof Response && error.status === status;

test("domain association requires explicit app identity and keeps previews in the browser", async (t) => {
  const previous = process.env.APPLE_APP_ID;
  t.after(() => {
    if (previous === undefined) delete process.env.APPLE_APP_ID;
    else process.env.APPLE_APP_ID = previous;
  });
  delete process.env.APPLE_APP_ID;
  assert.throws(association, failed(404));
  process.env.APPLE_APP_ID = "ABCDE12345.com.example.wavecase";
  const result = await association().json();
  assert.deepEqual(result.webcredentials.apps, [process.env.APPLE_APP_ID]);
  const rules = result.applinks.details[0].components;
  const preview = rules.findIndex(
    (rule: { exclude?: boolean; "?"?: { preview?: string } }) =>
      rule.exclude && rule["?"]?.preview === "1",
  );
  const share = rules.findIndex(
    (rule: { "/": string }) => rule["/"] === "/s/*",
  );
  assert.ok(preview >= 0 && preview < share);
  assert.ok(
    rules.some(
      (rule: { "/": string; "?"?: { recovery?: string } }) =>
        rule["/"] === "/" && rule["?"]?.recovery,
    ),
  );
  assert.equal(
    rules.some(
      (rule: { "/": string; "?"?: object }) => rule["/"] === "/" && !rule["?"],
    ),
    false,
  );
});

test("native authentication destinations are limited to exact local paths", () => {
  const flow = token();
  assert.equal(
    loginDestination(`/native-auth/${flow}`),
    `/native-auth/${flow}`,
  );
  for (const path of [
    `/native-auth/${flow}/next`,
    `/native-auth/${flow}?next=https://other.example`,
    `//other.example/native-auth/${flow}`,
    `/native-auth/${flow}%2f`,
  ]) {
    assert.equal(loginDestination(path), "/dashboard");
  }
});

test("only native API requests can ignore browser cookies and Origin", async () => {
  const bearer = token();
  const scoped = nativeRequest(
    new Request(`${origin}/api/native/v1/demos`, {
      method: "POST",
      headers: {
        Cookie: `session=${token()}`,
        Authorization: `Bearer ${bearer}`,
      },
      body: "ready",
    }),
  );
  assert.equal(scoped.headers.has("cookie"), false);
  assert.equal(scoped.headers.has("authorization"), false);
  assert.doesNotThrow(() => sameOrigin(scoped));
  assert.equal(await scoped.text(), "ready");
  assert.throws(
    () =>
      sameOrigin(
        new Request(`${origin}/library`, {
          headers: { Authorization: `Bearer ${bearer}` },
        }),
      ),
    failed(403),
  );
  assert.throws(
    () =>
      nativeRequest(
        new Request(`${origin}/api/native/v1/demos`, {
          headers: { Origin: "https://different.example" },
        }),
      ),
    failed(403),
  );
  assert.throws(
    () =>
      nativeRequest(
        new Request(`${origin}/api/native/v1/demos`, {
          headers: { Authorization: "Bearer invalid" },
        }),
      ),
    failed(401),
  );
  assert.equal(
    await viewer(
      nativeRequest(
        new Request(`${origin}/api/native/v1/demos`, {
          headers: { Cookie: `session=${token()}` },
        }),
      ),
    ),
    null,
  );
});

test(
  "native sign-in binds consent, state and verifier, expires and revokes sessions",
  { skip: !enabled },
  async (t) => {
    const ownerId = randomUUID();
    const browser = token();
    const changedBrowser = token();
    const pendingIds: string[] = [];
    const account = {
      id: ownerId,
      name: "Native test",
      email: `${ownerId}@example.invalid`,
      admin: false,
    };
    t.after(async () => {
      if (pendingIds.length)
        await db.delete(challenges).where(inArray(challenges.id, pendingIds));
      await db.delete(sessions).where(eq(sessions.userId, ownerId));
      await db.delete(users).where(eq(users.id, ownerId));
    });
    await db.insert(users).values(account);
    await db.insert(sessions).values(
      [browser, changedBrowser].map((value) => ({
        id: hash(value),
        userId: ownerId,
        expires: new Date(Date.now() + 600000),
      })),
    );

    const post = (operation: string, value: unknown, bearer?: string) =>
      new Request(`${origin}/api/native/v1/auth/${operation}`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          ...(bearer ? { Authorization: `Bearer ${bearer}` } : {}),
        },
        body: JSON.stringify(value),
      });

    async function begin() {
      const state = token();
      const codeVerifier = token();
      const codeChallenge = createHash("sha256")
        .update(codeVerifier)
        .digest("base64url");
      const started = await nativeAuth(
        post("start", { state, codeChallenge }),
        "start",
      );
      assert.equal(started.status, 201);
      const { authorizationPath } = await started.json();
      const flow = authorizationPath.split("/").at(-1);
      pendingIds.push(hash(`native-start:${flow}`));
      assert.equal(loginDestination(authorizationPath), authorizationPath);
      const url = `${origin}${authorizationPath}`;
      const signedOut = await browserAuthorization(new Request(url), flow);
      assert.ok(signedOut instanceof Response);
      assert.equal(
        signedOut.headers.get("location"),
        `/?returnTo=${encodeURIComponent(authorizationPath)}`,
      );
      const review = await browserAuthorization(
        new Request(url, {
          headers: { Cookie: `session=${browser}` },
        }),
        flow,
      );
      assert.ok(!(review instanceof Response) && review.kind === "continue");
      assert.deepEqual(review.account, account);
      const approve = (session: string) =>
        authorizeNative(
          new Request(url, {
            method: "POST",
            headers: { Cookie: `session=${session}`, Origin: origin },
            body: new URLSearchParams({ confirmation: review.confirmation }),
          }),
          flow,
        );
      await assert.rejects(approve(changedBrowser), failed(409));
      const callback = await approve(browser);
      await assert.rejects(approve(browser), failed(410));
      assert.equal(callback.status, 303);
      assert.equal(callback.headers.get("cache-control"), "no-store");
      const parsed = new URL(callback.headers.get("location")!);
      assert.equal(
        `${parsed.protocol}//${parsed.hostname}${parsed.pathname}`,
        "wavecase://auth/callback",
      );
      assert.equal(parsed.searchParams.get("state"), state);
      const code = parsed.searchParams.get("code")!;
      pendingIds.push(hash(`native-code:${code}`));
      return { code, codeVerifier, state };
    }

    const grant = await begin();
    const exchange = (value: typeof grant) =>
      nativeAuth(post("exchange", value), "exchange");
    await assert.rejects(exchange({ ...grant, state: token() }), failed(410));
    await assert.rejects(
      exchange({ ...grant, codeVerifier: token() }),
      failed(410),
    );
    const attempts = await Promise.allSettled([
      exchange(grant),
      exchange(grant),
    ]);
    const successes = attempts.filter(
      (result) => result.status === "fulfilled",
    );
    assert.equal(successes.length, 1);
    assert.ok(
      attempts.some(
        (result) => result.status === "rejected" && failed(410)(result.reason),
      ),
    );
    const {
      token: credential,
      expiresAt,
      account: authenticated,
    } = await successes[0].value.json();
    assert.deepEqual(authenticated, account);
    assert.ok(Date.parse(expiresAt) > Date.now());

    const nativeViewer = (credential: string) =>
      viewer(
        nativeRequest(
          new Request(`${origin}/api/native/v1/demos`, {
            headers: { Authorization: `Bearer ${credential}` },
          }),
        ),
      );
    assert.equal((await nativeViewer(credential))?.id, ownerId);
    assert.equal(
      await viewer(
        new Request(`${origin}/library`, {
          headers: {
            Cookie: `session=${credential}`,
            Authorization: `Bearer ${credential}`,
          },
        }),
      ),
      null,
    );
    await assert.rejects(nativeViewer(browser), failed(401));

    await db.update(users).set({ disabled: true }).where(eq(users.id, ownerId));
    await assert.rejects(nativeViewer(credential), failed(401));
    await db
      .update(users)
      .set({ disabled: false })
      .where(eq(users.id, ownerId));
    assert.equal(
      (await nativeAuth(post("logout", {}, credential), "logout")).status,
      204,
    );
    await assert.rejects(nativeViewer(credential), failed(401));

    const expiredGrant = await begin();
    await db
      .update(challenges)
      .set({ expires: new Date(0) })
      .where(eq(challenges.id, hash(`native-code:${expiredGrant.code}`)));
    await assert.rejects(exchange(expiredGrant), failed(410));
    const revokedGrant = await begin();
    await db.delete(sessions).where(eq(sessions.id, hash(browser)));
    await assert.rejects(exchange(revokedGrant), failed(410));
    assert.equal(
      await db.query.sessions.findFirst({
        where: eq(sessions.id, nativeSessionId(credential)),
      }),
      undefined,
    );
  },
);
