import assert from "node:assert/strict";
import { test } from "node:test";
import { createRequestHandler } from "react-router";

// CI tests the production bundle in the application image. Local test runs
// can precede the build, so never use a stale local bundle implicitly.
if (process.env.CI) {
  test("the built server offers discovery and routes protected native v1 requests", async () => {
    const entry = "../build/server/index.js";
    const handle = createRequestHandler(await import(entry), "production");
    const get = (path: string) =>
      handle(new Request("http://localhost:3000" + path));

    const response = await get("/api/native");
    assert.equal(response.status, 200);
    const info = await response.json();
    assert.equal(info.product, "wavecase");
    assert.ok(info.apiVersions.includes(1));
    assert.ok(info.maxUploadBytes > 0);
    assert.ok(info.capabilities.includes("demos"));
    assert.ok(info.capabilities.includes("releases"));

    const account = await get("/api/native/v1/me");
    assert.equal(account.status, 401);
    assert.match(
      account.headers.get("content-type") ?? "",
      /application\/json/,
    );
  });
}
