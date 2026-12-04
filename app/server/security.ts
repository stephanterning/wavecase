import { randomBytes, createHash } from "node:crypto";
import { and, eq, gt, lt } from "drizzle-orm";
import { db } from "./db";
import {
  artistInvitations,
  challenges,
  invitations,
  recoveries,
  sessions,
  users,
} from "./schema";
import { appUrl } from "./config";
export const origin = new URL(appUrl()).origin;
export const rpID = new URL(origin).hostname;
export const token = () => randomBytes(32).toString("base64url");
export const hash = (value: string) =>
  createHash("sha256").update(value).digest("hex");
export const opaqueToken = /^[A-Za-z0-9_-]{43}$/;
// Distinct storage namespaces prevent using a browser credential as a bearer or vice versa.
export const nativeSessionId = (value: string) =>
  hash("wavecase-native:" + value);
export const accountLifecycleLock = 827264;
type DatabaseTransaction = Parameters<Parameters<typeof db.transaction>[0]>[0];
const nativeRequests = new WeakMap<Request, string | null>();

export function nativeBearer(request: Request) {
  const authorization = request.headers.get("authorization");
  if (authorization === null) return null;
  const match = /^Bearer ([A-Za-z0-9_-]{43})$/i.exec(authorization);
  if (!match) throw new Response("Authentication required", { status: 401 });
  return match[1];
}

export function requireNativeOrigin(request: Request) {
  const source = request.headers.get("origin");
  if (source !== null && source !== origin)
    throw new Response("This request must come from Wavecase", { status: 403 });
}

export function nativeRequest(request: Request) {
  requireNativeOrigin(request);
  const bearer = nativeBearer(request);
  const headers = new Headers(request.headers);
  headers.delete("cookie");
  headers.delete("authorization");
  const wrapped = new Request(request, { headers });
  nativeRequests.set(wrapped, bearer);
  return wrapped;
}

export function cookie(request: Request, name: string) {
  return request.headers
    .get("cookie")
    ?.split(";")
    .map((s) => s.trim())
    .find((s) => s.startsWith(name + "="))
    ?.slice(name.length + 1);
}
export function setCookie(name: string, value: string, maxAge: number) {
  return `${name}=${value}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${maxAge}${origin.startsWith("https:") ? "; Secure" : ""}`;
}
export function sameOrigin(request: Request) {
  // Only the native API can adopt this request, after discarding ambient cookies.
  if (nativeRequests.has(request)) return;
  if (request.headers.get("origin") !== origin)
    throw new Response(
      `Wavecase only accepts forms sent from ${origin}. Open Wavecase at that address and try again.`,
      { status: 403 },
    );
}
export async function viewer(
  request: Request,
  database: typeof db | DatabaseTransaction = db,
) {
  const native = nativeRequests.has(request);
  const value = native
    ? nativeRequests.get(request)
    : cookie(request, "session");
  if (!value) return null;
  const [row] = await database
    .select({ user: users })
    .from(sessions)
    .innerJoin(users, eq(users.id, sessions.userId))
    .where(
      and(
        eq(sessions.id, native ? nativeSessionId(value) : hash(value)),
        gt(sessions.expires, new Date()),
        eq(users.disabled, false),
      ),
    );
  if (native && !row)
    throw new Response("Your session has ended. Sign in again.", {
      status: 401,
    });
  return row?.user || null;
}
export async function requireUser(request: Request) {
  const user = await viewer(request);
  if (!user) throw new Response("Authentication required", { status: 401 });
  return user;
}
export async function newSession(
  database: DatabaseTransaction,
  userId: string,
) {
  const value = token();
  await database.insert(sessions).values({
    id: hash(value),
    userId,
    expires: new Date(Date.now() + 30 * 86400000),
  });
  return setCookie("session", value, 30 * 86400);
}
export async function deleteExpiredTokens() {
  const now = new Date();
  for (const table of [
    challenges,
    sessions,
    recoveries,
    invitations,
    artistInvitations,
  ])
    await db.delete(table).where(lt(table.expires, now));
}
